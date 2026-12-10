import Foundation

/// Merges Whisper segments with diarization turns and derives the two
/// zero-model annotations Whispeep is built around: silence markers and pace.
enum TranscriptMerger {
    /// 침묵으로 마킹할 최소 공백(초)
    static let minSilenceThreshold: TimeInterval = 1.5
    /// 긴 침묵으로 분류할 기준(초)
    static let longSilenceThreshold: TimeInterval = 4.0
    /// 실제 무음으로 판정할 RMS 임계값
    static let silenceRMSThreshold: Float = 0.015
    /// 평균 말속도 대비 빠른 발화 배율
    static let fastPaceMultiplier: Double = 1.35
    /// 같은 화자의 연속 발화를 한 블록으로 묶는 최대 간격(초)
    static let maxPauseGap: TimeInterval = 1.2

    // MARK: - Speaker id normalization

    /// FluidAudio's cluster ids are arbitrary. Re-key them as SPEAKER_00… in order
    /// of first appearance so labels, colors, and "화자 N" names stay stable.
    static func canonicalize(_ turns: [SpeakerTurn]) -> (
        turns: [SpeakerTurn],
        embeddings: [String: [Float]],
        idMap: [String: String]
    ) {
        var idMap: [String: String] = [:]
        var vectors: [String: [[Float]]] = [:]
        var ordered: [SpeakerTurn] = []

        for turn in turns.sorted(by: { $0.startTime < $1.startTime }) {
            let canonical: String
            if let existing = idMap[turn.speakerId] {
                canonical = existing
            } else {
                canonical = String(format: "SPEAKER_%02d", idMap.count)
                idMap[turn.speakerId] = canonical
            }
            if let embedding = turn.embedding, !embedding.isEmpty {
                vectors[canonical, default: []].append(embedding)
            }
            ordered.append(
                SpeakerTurn(
                    speakerId: canonical,
                    startTime: turn.startTime,
                    endTime: turn.endTime,
                    embedding: turn.embedding
                )
            )
        }

        var embeddings: [String: [Float]] = [:]
        for (speakerId, list) in vectors {
            embeddings[speakerId] = VoiceprintStore.average(list)
        }
        return (ordered, embeddings, idMap)
    }

    // MARK: - Merge

    static func merge(
        sttSegments: [STTSegment],
        speakerTurns: [SpeakerTurn],
        rmsEnergies: [Float] = [],
        rmsFrameDuration: TimeInterval = 0.1,
        suggestedNamesBySpeakerId: [String: String] = [:],
        maxPauseGap: TimeInterval = TranscriptMerger.maxPauseGap,
        audioDuration: TimeInterval? = nil
    ) -> [DiarizedUtterance] {
        guard !sttSegments.isEmpty else { return [] }

        var rawItems: [DiarizedUtterance] = []
        rawItems.reserveCapacity(sttSegments.count)

        for segment in sttSegments {
            guard segment.endTime > segment.startTime else { continue }

            // Whisper segments are often 20+ seconds long and can contain several
            // speakers. Word timings let us cut the segment exactly where the
            // speaker changes instead of dumping everyone into one bubble.
            for piece in splitBySpeaker(segment: segment, turns: speakerTurns) {
                let trimmed = cleanText(piece.text)
                guard !trimmed.isEmpty else { continue }

                // WhisperKit의 증분 로더는 마지막 30초 윈도우를 0으로 채우고, Whisper는
                // 그 무음 위에 문장을 지어낸다. 실측: 38.03초 파일에서 50.88초에 끝나는
                // 발화가 나왔다. 오디오 길이를 넘는 구간은 존재하지 않는 소리다.
                var start = piece.startTime
                var end = piece.endTime
                if let audioDuration, audioDuration > 0 {
                    guard start < audioDuration - 0.05 else { continue }
                    end = min(end, audioDuration)
                    start = min(start, end)
                }
                guard end > start else { continue }

                let suggested = suggestedNamesBySpeakerId[piece.speakerId]
                rawItems.append(
                    DiarizedUtterance(
                        speakerId: piece.speakerId,
                        speakerName: suggested ?? DiarizedUtterance.defaultDisplayName(for: piece.speakerId),
                        suggestedName: suggested,
                        text: trimmed,
                        startTime: start,
                        endTime: end
                    )
                )
            }
        }

        guard !rawItems.isEmpty else { return [] }

        // 1. 같은 화자의 연속 발화를 문장 단위로 묶는다.
        var merged: [DiarizedUtterance] = []
        for item in rawItems {
            if var last = merged.last,
               last.speakerId == item.speakerId,
               (item.startTime - last.endTime) <= maxPauseGap {
                last.text += " " + item.text
                last.endTime = max(last.endTime, item.endTime)
                merged[merged.count - 1] = last
            } else {
                merged.append(item)
            }
        }

        // 2. 침묵 마커 (RMS로 실제 정적 여부 검증)
        for index in merged.indices where index > 0 {
            let previousEnd = merged[index - 1].endTime
            let currentStart = merged[index].startTime
            let gap = currentStart - previousEnd
            guard gap >= minSilenceThreshold else { continue }
            guard isQuiet(
                start: previousEnd,
                end: currentStart,
                rmsEnergies: rmsEnergies,
                frameDuration: rmsFrameDuration
            ) else { continue }

            merged[index].silenceBefore = SilenceMarker(
                duration: gap,
                startTime: previousEnd,
                endTime: currentStart,
                isLongSilence: gap >= longSilenceThreshold
            )
        }

        // 3. 말속도 계산 + 빠른 구간 플래그
        let rates: [Double] = merged.map { utterance in
            let duration = max(utterance.duration, 0.2)
            return Double(countSyllables(in: utterance.text)) / duration
        }
        let averageCPS = rates.isEmpty ? 0 : rates.reduce(0, +) / Double(rates.count)

        for index in merged.indices {
            let duration = max(merged[index].duration, 0.2)
            let syllables = Double(countSyllables(in: merged[index].text))
            let words = Double(countWords(in: merged[index].text))
            let cps = syllables / duration
            let wpm = (words / duration) * 60
            let isFast = averageCPS > 0 && cps >= averageCPS * fastPaceMultiplier

            merged[index].pace = SpeakingPaceMetrics(
                syllablesPerSecond: cps,
                wordsPerMinute: wpm,
                isFastPace: isFast
            )
        }

        return merged
    }

    // MARK: - Speaker re-assignment (swap / merge)

    /// Rewrites speaker ids then re-merges so consecutive blocks stay consistent.
    static func remap(
        utterances: [DiarizedUtterance],
        mapping: [String: String],
        names: [String: String]
    ) -> [DiarizedUtterance] {
        var remapped: [DiarizedUtterance] = []
        remapped.reserveCapacity(utterances.count)

        for utterance in utterances {
            let newId = mapping[utterance.speakerId] ?? utterance.speakerId
            var copy = utterance
            copy.speakerId = newId
            copy.speakerName = names[newId] ?? DiarizedUtterance.defaultDisplayName(for: newId)
            remapped.append(copy)
        }

        // Re-join neighbors that became the same speaker.
        var joined: [DiarizedUtterance] = []
        for item in remapped {
            if var last = joined.last,
               last.speakerId == item.speakerId,
               (item.startTime - last.endTime) <= maxPauseGap {
                last.text += " " + item.text
                last.endTime = max(last.endTime, item.endTime)
                last.silenceBefore = nil
                joined[joined.count - 1] = last
            } else {
                joined.append(item)
            }
        }

        // Pace must be recalculated after re-joining.
        let rates: [Double] = joined.map { utterance in
            Double(countSyllables(in: utterance.text)) / max(utterance.duration, 0.2)
        }
        let averageCPS = rates.isEmpty ? 0 : rates.reduce(0, +) / Double(rates.count)

        for index in joined.indices {
            let duration = max(joined[index].duration, 0.2)
            let syllables = Double(countSyllables(in: joined[index].text))
            let words = Double(countWords(in: joined[index].text))
            let cps = syllables / duration
            joined[index].pace = SpeakingPaceMetrics(
                syllablesPerSecond: cps,
                wordsPerMinute: (words / duration) * 60,
                isFastPace: averageCPS > 0 && cps >= averageCPS * fastPaceMultiplier
            )
        }
        return joined
    }

    /// 화자 1-클릭 스왑: 두 화자의 id를 서로 맞바꾼다.
    static func swapped(
        utterances: [DiarizedUtterance],
        first: String,
        second: String,
        names: [String: String]
    ) -> [DiarizedUtterance] {
        remap(utterances: utterances, mapping: [first: second, second: first], names: names)
    }

    // MARK: - Levels

    /// 화자별 평균 RMS. 재생 시 볼륨 보정 계수로 쓰인다.
    static func speakerLevels(
        utterances: [DiarizedUtterance],
        rmsEnergies: [Float],
        frameDuration: TimeInterval
    ) -> [String: Float] {
        guard !rmsEnergies.isEmpty, frameDuration > 0 else { return [:] }
        var sums: [String: (total: Float, count: Float)] = [:]

        for utterance in utterances {
            let startIndex = max(0, Int(utterance.startTime / frameDuration))
            let endIndex = min(rmsEnergies.count - 1, Int(utterance.endTime / frameDuration))
            guard startIndex <= endIndex else { continue }
            var sum: Float = 0
            for i in startIndex...endIndex { sum += rmsEnergies[i] }
            let average = sum / Float(endIndex - startIndex + 1)
            var entry = sums[utterance.speakerId] ?? (0, 0)
            entry.total += average
            entry.count += 1
            sums[utterance.speakerId] = entry
        }

        var levels: [String: Float] = [:]
        for (speakerId, entry) in sums where entry.count > 0 {
            levels[speakerId] = entry.total / entry.count
        }
        return levels
    }

    /// 상대 레벨 → 재생 게인(0.78...1.0). 작은 목소리는 1.0으로 두고 큰 목소리만 낮춘다.
    static func playbackGains(from levels: [String: Float]) -> [String: Float] {
        guard let loudest = levels.values.max(), loudest > 0 else { return [:] }
        var gains: [String: Float] = [:]
        for (speakerId, level) in levels {
            let ratio = level / loudest
            gains[speakerId] = min(max(ratio, 0.78), 1.0)
        }
        return gains
    }

    // MARK: - Speaker-aware splitting

    struct Piece {
        let speakerId: String
        let text: String
        let startTime: TimeInterval
        let endTime: TimeInterval
    }

    /// Cuts one STT segment into per-speaker runs.
    ///
    /// Falls back to whole-segment assignment when word timings are unavailable
    /// (very short clips, or a decode that skipped them).
    static func splitBySpeaker(segment: STTSegment, turns: [SpeakerTurn]) -> [Piece] {
        guard segment.words.count > 1, !turns.isEmpty else {
            let speakerId = findBestSpeaker(
                forStart: segment.startTime,
                end: segment.endTime,
                in: turns
            )
            return [Piece(
                speakerId: speakerId,
                text: segment.text,
                startTime: segment.startTime,
                endTime: segment.endTime
            )]
        }

        var runs: [(speakerId: String, text: String, start: TimeInterval, end: TimeInterval)] = []

        for word in segment.words {
            let midpoint = (word.startTime + word.endTime) / 2
            let speakerId = speakerId(at: midpoint, in: turns)

            if var last = runs.last, last.speakerId == speakerId {
                last.text += word.text
                last.end = max(last.end, word.endTime)
                runs[runs.count - 1] = last
            } else {
                runs.append((speakerId, word.text, word.startTime, word.endTime))
            }
        }

        // A single stray word flipping speaker is almost always a diarization
        // blip — fold it back into the surrounding run.
        if runs.count > 2 {
            var smoothed = runs
            for index in 1..<(smoothed.count - 1) {
                let duration = smoothed[index].end - smoothed[index].start
                let wordCount = smoothed[index].text.split(whereSeparator: { $0.isWhitespace }).count
                if duration < 0.45,
                   wordCount <= 1,
                   smoothed[index - 1].speakerId == smoothed[index + 1].speakerId {
                    smoothed[index].speakerId = smoothed[index - 1].speakerId
                }
            }
            runs = smoothed
        }

        // Re-join neighbors that smoothing made identical.
        var joined: [(speakerId: String, text: String, start: TimeInterval, end: TimeInterval)] = []
        for run in runs {
            if var last = joined.last, last.speakerId == run.speakerId {
                last.text += run.text
                last.end = max(last.end, run.end)
                joined[joined.count - 1] = last
            } else {
                joined.append(run)
            }
        }

        return joined.compactMap { run in
            let text = run.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return Piece(
                speakerId: run.speakerId,
                text: text,
                startTime: run.start,
                endTime: run.end
            )
        }
    }

    /// The turn covering this instant, or the closest one when sitting in a gap.
    static func speakerId(at time: TimeInterval, in turns: [SpeakerTurn]) -> String {
        if let containing = turns.first(where: { time >= $0.startTime && time <= $0.endTime }) {
            return containing.speakerId
        }
        let nearest = turns.min { lhs, rhs in
            let left = min(abs(lhs.startTime - time), abs(lhs.endTime - time))
            let right = min(abs(rhs.startTime - time), abs(rhs.endTime - time))
            return left < right
        }
        return nearest?.speakerId ?? "SPEAKER_00"
    }

    // MARK: - Helpers

    static func findBestSpeaker(
        forStart start: TimeInterval,
        end: TimeInterval,
        in turns: [SpeakerTurn]
    ) -> String {
        guard !turns.isEmpty else { return "SPEAKER_00" }

        var maxOverlap: TimeInterval = 0
        var bestSpeakerId: String?

        for turn in turns {
            let overlapStart = max(start, turn.startTime)
            let overlapEnd = min(end, turn.endTime)
            let overlap = overlapEnd - overlapStart
            if overlap > maxOverlap {
                maxOverlap = overlap
                bestSpeakerId = turn.speakerId
            }
        }
        if let bestSpeakerId, maxOverlap > 0 {
            return bestSpeakerId
        }

        let midpoint = (start + end) / 2
        let nearest = turns.min { lhs, rhs in
            let left = min(abs(lhs.startTime - midpoint), abs(lhs.endTime - midpoint))
            let right = min(abs(rhs.startTime - midpoint), abs(rhs.endTime - midpoint))
            return left < right
        }
        return nearest?.speakerId ?? "SPEAKER_00"
    }

    private static func isQuiet(
        start: TimeInterval,
        end: TimeInterval,
        rmsEnergies: [Float],
        frameDuration: TimeInterval
    ) -> Bool {
        guard !rmsEnergies.isEmpty, frameDuration > 0 else { return true }
        let startIndex = max(0, Int(start / frameDuration))
        let endIndex = min(rmsEnergies.count - 1, Int(end / frameDuration))
        guard startIndex <= endIndex else { return true }

        var sum: Float = 0
        for index in startIndex...endIndex { sum += rmsEnergies[index] }
        let average = sum / Float(endIndex - startIndex + 1)
        return average <= silenceRMSThreshold
    }

    /// 공백·구두점을 제외한 글자 수 (한국어 음절 기준)
    static func countSyllables(in text: String) -> Int {
        text.unicodeScalars.filter { scalar in
            !CharacterSet.whitespacesAndNewlines.contains(scalar)
                && !CharacterSet.punctuationCharacters.contains(scalar)
                && !CharacterSet.symbols.contains(scalar)
        }.count
    }

    static func countWords(in text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace }).count
    }

    /// Whisper sometimes emits pure annotations like "(박수)" or "[음악]" — drop them.
    static func cleanText(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let stripped = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "()[]{}<>-–—.·…\"' "))
        let letters = stripped.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) }
            || stripped.unicodeScalars.contains { $0.value >= 0xAC00 && $0.value <= 0xD7A3 }
        guard letters else { return "" }
        return trimmed
    }
}
