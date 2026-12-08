# Whispeep iOS 온디바이스 화자 분리 파이프라인 구현 가이드 (Swift)

본 문서는 **WhisperKit**(`whisper-large-v3-turbo`, MIT)과 **FluidAudio**(`pyannote community-1`, Apache-2.0 / CC-BY-4.0)를 결합하여 iPhone 15 이상 환경에서 100% 로컬로 음성 인식 및 화자 분리를 수행하는 핵심 Swift 가이드입니다. 추가 무거운 모델 없이 **로컬 목소리 지문(Voiceprint) 기반 화자 이름 자동 제안, 침묵 구간 계산, 말속도 변화 감지, 특정 화자 필터링/재생 구간 추출** 로직을 포함합니다.

## 1. Xcode 프로젝트 사전 설정

### 1.1 Swift Package Manager (SPM) 의존성 추가

Xcode 상단 메뉴 `File > Add Package Dependencies...`에서 아래 두 패키지를 추가합니다.

1. **WhisperKit:** `https://github.com/argmaxinc/WhisperKit.git`
2. **FluidAudio:** `https://github.com/FluidInference/FluidAudio.git`

### 1.2 `Info.plist` 권한 및 백그라운드 설정

* `NSMicrophoneUsageDescription`: `"회의 및 대화 녹음을 위해 마이크 접근 권한이 필요합니다."`
* `Signing & Capabilities > Background Modes`: **Audio, AirPlay, and Picture in Picture** 체크 (화면 잠금 시에도 녹음 및 재생 유지)

## 2. 데이터 모델 정의 (`TranscriptModels.swift`)

STT 결과, 화자 분리 구간(임베딩 벡터 포함), 침묵 마커, 말속도 지표, 그리고 로컬 목소리 지문 프로필 모델입니다.

```swift
import Foundation

/// WhisperKit에서 추출한 세그먼트 단위 타임스탬프
struct STTSegment: Sendable {
    let text: String
    let startTime: TimeInterval
    let endTime: TimeInterval
}

/// FluidAudio에서 추출한 화자 구간 타임스탬프 및 임베딩
struct SpeakerTurn: Sendable {
    let speakerId: String
    let startTime: TimeInterval
    let endTime: TimeInterval
    let embedding: [Float]? // L2 정규화 전/후 화자 임베딩 벡터(선택)
}

/// 이전 발화와의 사이에 감지된 침묵/뜸 들이기 구간
struct SilenceMarker: Codable, Sendable, Equatable {
    let duration: TimeInterval
    let startTime: TimeInterval
    let endTime: TimeInterval
    let isLongSilence: Bool // 예: 4.0초 이상 긴 침묵 여부
}

/// 말속도 지표 (음절/초 및 분당 단어 수)
struct SpeakingPaceMetrics: Codable, Sendable, Equatable {
    let syllablesPerSecond: Double // 공백·구두점 제외 글자 수 / 발화 시간(초)
    let wordsPerMinute: Double     // 분당 단어 수 (WPM)
    let isFastPace: Bool           // 해당 녹음 평균 대비 빠른 발화 여부
}

/// 최종 UI에 표시될 화자별 발화 블록
struct DiarizedUtterance: Identifiable, Codable, Sendable {
    let id: UUID
    var speakerId: String                  // 원본 ID (예: "SPEAKER_00")
    var speakerName: String                // 표시 이름 (예: "화자 1" -> "김 팀장" 또는 Voiceprint 자동 제안)
    var suggestedName: String?             // 목소리 지문 매칭으로 제안된 이름
    var text: String
    let startTime: TimeInterval
    var endTime: TimeInterval
    var silenceBefore: SilenceMarker?      // 직전 발화와의 공백/침묵 정보
    var pace: SpeakingPaceMetrics?         // 말속도 분석 결과
    
    init(
        id: UUID = UUID(),
        speakerId: String,
        speakerName: String? = nil,
        suggestedName: String? = nil,
        text: String,
        startTime: TimeInterval,
        endTime: TimeInterval,
        silenceBefore: SilenceMarker? = nil,
        pace: SpeakingPaceMetrics? = nil
    ) {
        self.id = id
        self.speakerId = speakerId
        self.speakerName = speakerName ?? suggestedName ?? Self.defaultDisplayName(for: speakerId)
        self.suggestedName = suggestedName
        self.text = text
        self.startTime = startTime
        self.endTime = endTime
        self.silenceBefore = silenceBefore
        self.pace = pace
    }
    
    static func defaultDisplayName(for speakerId: String) -> String {
        if let numberPart = speakerId.split(separator: "_").last,
           let index = Int(numberPart) {
            return "화자 \(index + 1)"
        }
        return speakerId
    }
}

/// 기기 로컬 저장소에 보관되는 화자 목소리 지문(Voiceprint) 프로필
struct SpeakerVoiceprintProfile: Identifiable, Codable, Sendable {
    let id: UUID
    var name: String
    var normalizedEmbedding: [Float] // L2 정규화된 평균 임베딩 벡터
    var sampleCount: Int
    var updatedAt: Date
}
```

## 3. 오디오 전처리기 & RMS 에너지 추출 (`AudioPreprocessor.swift`)

WhisperKit과 FluidAudio 표준 포맷인 **16kHz, Mono, 16-bit PCM WAV**로 변환하면서, 침묵 구간 검증에 활용할 수 있도록 프레임별 RMS 에너지를 함께 계산합니다.

```swift
import AVFoundation

enum AudioPreprocessorError: Error {
    case formatCreationFailed
    case converterCreationFailed
    case bufferReadFailed
}

struct PreprocessedAudio: Sendable {
    let wavURL: URL
    let rmsFrameDuration: TimeInterval
    let rmsEnergies: [Float]
}

struct AudioPreprocessor {
    
    /// 오디오 파일을 16kHz Mono 16-bit PCM WAV로 변환하고 프레임별 RMS 에너지를 반환
    static func prepareAudio(inputURL: URL) async throws -> PreprocessedAudio {
        let asset = AVURLAsset(url: inputURL)
        let audioFile = try AVAudioFile(forReading: inputURL)
        let sourceFormat = audioFile.processingFormat
        
        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 16000.0,
            channels: 1,
            interleaved: true
        ) else {
            throw AudioPreprocessorError.formatCreationFailed
        }
        
        guard let converter = AVAudioConverter(from: sourceFormat, to: targetFormat) else {
            throw AudioPreprocessorError.converterCreationFailed
        }
        
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("wav")
        
        let outputFile = try AVAudioFile(
            forWriting: outputURL,
            settings: targetFormat.settings,
            commonFormat: .pcmFormatInt16,
            interleaved: true
        )
        
        // 1600샘플 = 0.1초(100ms) 단위 RMS 계산
        let rmsWindowSamples = 1600
        let rmsFrameDuration: TimeInterval = Double(rmsWindowSamples) / 16000.0
        var rmsEnergies: [Float] = []
        var sampleAccumulator: [Float] = []
        
        let inputFrameCapacity: AVAudioFrameCount = 4096
        guard let inputBuffer = AVAudioPCMBuffer(
            pcmFormat: sourceFormat,
            frameCapacity: inputFrameCapacity
        ) else {
            throw AudioPreprocessorError.bufferReadFailed
        }
        
        let ratio = targetFormat.sampleRate / sourceFormat.sampleRate
        let outputFrameCapacity = AVAudioFrameCount(Double(inputFrameCapacity) * ratio) + 1
        
        while audioFile.framePosition < audioFile.length {
            try audioFile.read(into: inputBuffer)
            if inputBuffer.frameLength == 0 { break }
            
            guard let outputBuffer = AVAudioPCMBuffer(
                pcmFormat: targetFormat,
                frameCapacity: outputFrameCapacity
            ) else {
                throw AudioPreprocessorError.bufferReadFailed
            }
            
            var error: NSError?
            var hasProvidedData = false
            
            converter.convert(to: outputBuffer, error: &error) { _, outStatus in
                if hasProvidedData {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                hasProvidedData = true
                outStatus.pointee = .haveData
                return inputBuffer
            }
            
            if let error = error { throw error }
            if outputBuffer.frameLength > 0 {
                try outputFile.write(from: outputBuffer)
                
                if let channelData = outputBuffer.int16ChannelData?[0] {
                    let count = Int(outputBuffer.frameLength)
                    for i in 0..<count {
                        let normalized = Float(channelData[i]) / Float(Int16.max)
                        sampleAccumulator.append(normalized)
                        
                        if sampleAccumulator.count == rmsWindowSamples {
                            let sumSquares = sampleAccumulator.reduce(0.0) { $0 + ($1 * $1) }
                            let rms = sqrt(sumSquares / Float(rmsWindowSamples))
                            rmsEnergies.append(rms)
                            sampleAccumulator.removeAll(keepingCapacity: true)
                        }
                    }
                }
            }
        }
        
        if !sampleAccumulator.isEmpty {
            let sumSquares = sampleAccumulator.reduce(0.0) { $0 + ($1 * $1) }
            let rms = sqrt(sumSquares / Float(sampleAccumulator.count))
            rmsEnergies.append(rms)
        }
        
        _ = try await asset.load(.duration)
        return PreprocessedAudio(
            wavURL: outputURL,
            rmsFrameDuration: rmsFrameDuration,
            rmsEnergies: rmsEnergies
        )
    }
}
```

## 4. 로컬 목소리 지문(Voiceprint) 저장소 (`VoiceprintStore.swift`)

화자 임베딩 벡터를 L2 정규화하여 기기 로컬 JSON 파일에 저장하고, 코사인 유사도로 기존 인물 이름을 자동 제안합니다.

```swift
import Foundation

final class VoiceprintStore {
    private let fileURL: URL
    private var profiles: [SpeakerVoiceprintProfile] = []
    
    /// 이름 자동 제안에 사용할 코사인 유사도 임계값
    let similarityThreshold: Float = 0.78
    
    init(fileName: String = "whispeep_voiceprints.json") {
        let docsURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        self.fileURL = docsURL.appendingPathComponent(fileName)
        load()
    }
    
    func allProfiles() -> [SpeakerVoiceprintProfile] {
        profiles
    }
    
    /// 새 화자 임베딩과 가장 유사한 프로필 이름을 제안
    func suggestName(for embedding: [Float]?) -> String? {
        guard let embedding, !embedding.isEmpty else { return nil }
        let query = Self.l2Normalize(embedding)
        guard !query.isEmpty else { return nil }
        
        var bestScore: Float = -1.0
        var bestProfile: SpeakerVoiceprintProfile?
        
        for profile in profiles where profile.normalizedEmbedding.count == query.count {
            let score = Self.cosineSimilarity(query, profile.normalizedEmbedding)
            if score > bestScore {
                bestScore = score
                bestProfile = profile
            }
        }
        
        if bestScore >= similarityThreshold {
            return bestProfile?.name
        }
        return nil
    }
    
    /// 사용자가 화자 이름을 확정했을 때 로컬 목소리 지문 등록 또는 EMA 업데이트
    func enrollOrUpdate(name: String, embedding: [Float]?) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, let embedding, !embedding.isEmpty else { return }
        
        let normalizedNew = Self.l2Normalize(embedding)
        guard !normalizedNew.isEmpty else { return }
        
        if let index = profiles.firstIndex(where: { $0.name.caseInsensitiveCompare(trimmedName) == .orderedSame }),
           profiles[index].normalizedEmbedding.count == normalizedNew.count {
            // 이동 평균(EMA)으로 임베딩 갱신 후 재정규화
            let alpha: Float = 0.35
            var updated = [Float](repeating: 0, count: normalizedNew.count)
            for i in 0..<normalizedNew.count {
                updated[i] = (1.0 - alpha) * profiles[index].normalizedEmbedding[i] + alpha * normalizedNew[i]
            }
            profiles[index].normalizedEmbedding = Self.l2Normalize(updated)
            profiles[index].sampleCount += 1
            profiles[index].updatedAt = Date()
        } else {
            let newProfile = SpeakerVoiceprintProfile(
                id: UUID(),
                name: trimmedName,
                normalizedEmbedding: normalizedNew,
                sampleCount: 1,
                updatedAt: Date()
            )
            profiles.append(newProfile)
        }
        
        save()
    }
    
    private func load() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            let data = try Data(contentsOf: fileURL)
            profiles = try JSONDecoder().decode([SpeakerVoiceprintProfile].self, from: data)
        } catch {
            profiles = []
        }
    }
    
    private func save() {
        do {
            let data = try JSONEncoder().encode(profiles)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            // 로컬 저장 실패 처리
        }
    }
    
    static func l2Normalize(_ vector: [Float]) -> [Float] {
        let normSq = vector.reduce(0.0) { $0 + ($1 * $1) }
        let norm = sqrt(normSq)
        guard norm > 1e-8 else { return [] }
        return vector.map { $0 / norm }
    }
    
    static func cosineSimilarity(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return -1.0 }
        var dot: Float = 0.0
        for i in 0..<a.count {
            dot += a[i] * b[i]
        }
        return dot
    }
}
```

## 5. 타임스탬프 병합, 침묵 마킹 & 말속도 분석 엔진 (`TranscriptMerger.swift`)

STT 세그먼트와 화자 구간을 병합하면서 **침묵 구간 마커**와 **말속도(CPS & WPM)**를 산출합니다.

```swift
import Foundation

struct TranscriptMerger {
    
    /// 침묵으로 마킹할 최소 공백 시간(초)
    static let minSilenceThreshold: TimeInterval = 1.5
    /// 긴 침묵으로 분류할 기준 시간(초)
    static let longSilenceThreshold: TimeInterval = 4.0
    /// 실제 무음으로 판정할 RMS 에너지 임계값
    static let silenceRMSTreshold: Float = 0.015
    /// 평균 말속도 대비 빠른 발화로 표시할 배율
    static let fastPaceMultiplier: Double = 1.35
    
    static func merge(
        sttSegments: [STTSegment],
        speakerTurns: [SpeakerTurn],
        rmsEnergies: [Float] = [],
        rmsFrameDuration: TimeInterval = 0.1,
        suggestedNamesBySpeakerId: [String: String] = [:],
        maxPauseGap: TimeInterval = 1.2
    ) -> [DiarizedUtterance] {
        guard !sttSegments.isEmpty else { return [] }
        
        var rawItems: [DiarizedUtterance] = []
        
        for segment in sttSegments {
            let trimmedText = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedText.isEmpty else { continue }
            
            let matchedSpeakerId = findBestSpeaker(
                forStart: segment.startTime,
                end: segment.endTime,
                in: speakerTurns
            )
            
            let suggested = suggestedNamesBySpeakerId[matchedSpeakerId]
            
            rawItems.append(
                DiarizedUtterance(
                    speakerId: matchedSpeakerId,
                    speakerName: suggested ?? DiarizedUtterance.defaultDisplayName(for: matchedSpeakerId),
                    suggestedName: suggested,
                    text: trimmedText,
                    startTime: segment.startTime,
                    endTime: segment.endTime
                )
            )
        }
        
        // 1. 연속된 동일 화자 블록 병합 (말속도·침묵 왜곡 방지를 위해 먼저 문장 단위로 묶음)
        var merged: [DiarizedUtterance] = []
        for current in rawItems {
            if var last = merged.last,
               last.speakerId == current.speakerId,
               (current.startTime - last.endTime) <= maxPauseGap {
                last.text += " " + current.text
                last.endTime = max(last.endTime, current.endTime)
                merged[merged.count - 1] = last
            } else {
                merged.append(current)
            }
        }
        
        // 2. 침묵 구간 마커 계산
        for i in merged.indices where i > 0 {
            let prevEnd = merged[i - 1].endTime
            let currStart = merged[i].startTime
            let gap = currStart - prevEnd
            
            if gap >= minSilenceThreshold && isQuietInterval(
                start: prevEnd,
                end: currStart,
                rmsEnergies: rmsEnergies,
                frameDuration: rmsFrameDuration
            ) {
                merged[i].silenceBefore = SilenceMarker(
                    duration: gap,
                    startTime: prevEnd,
                    endTime: currStart,
                    isLongSilence: gap >= longSilenceThreshold
                )
            }
        }
        
        // 3. 발화별 말속도(CPS / WPM) 계산 및 빠른 발화 구간 마킹
        let rawRates: [Double] = merged.map { utterance in
            let duration = max(utterance.endTime - utterance.startTime, 0.2)
            let syllableCount = countSyllables(in: utterance.text)
            return Double(syllableCount) / duration
        }
        
        let averageCPS: Double = {
            guard !rawRates.isEmpty else { return 0 }
            return rawRates.reduce(0, +) / Double(rawRates.count)
        }()
        
        for i in merged.indices {
            let duration = max(merged[i].endTime - merged[i].startTime, 0.2)
            let syllables = countSyllables(in: merged[i].text)
            let words = countWords(in: merged[i].text)
            
            let cps = Double(syllables) / duration
            let wpm = (Double(words) / duration) * 60.0
            let isFast = averageCPS > 0 && cps >= (averageCPS * fastPaceMultiplier)
            
            merged[i].pace = SpeakingPaceMetrics(
                syllablesPerSecond: cps,
                wordsPerMinute: wpm,
                isFastPace: isFast
            )
        }
        
        return merged
    }
    
    private static func isQuietInterval(
        start: TimeInterval,
        end: TimeInterval,
        rmsEnergies: [Float],
        frameDuration: TimeInterval
    ) -> Bool {
        guard !rmsEnergies.isEmpty, frameDuration > 0 else { return true }
        let startIdx = max(0, Int(start / frameDuration))
        let endIdx = min(rmsEnergies.count - 1, Int(end / frameDuration))
        guard startIdx <= endIdx else { return true }
        
        let slice = rmsEnergies[startIdx...endIdx]
        let avgRMS = slice.reduce(0.0, +) / Float(slice.count)
        return avgRMS <= silenceRMSTreshold
    }
    
    private static func countSyllables(in text: String) -> Int {
        text.unicodeScalars.filter { scalar in
            !CharacterSet.whitespacesAndNewlines.contains(scalar) &&
            !CharacterSet.punctuationCharacters.contains(scalar)
        }.count
    }
    
    private static func countWords(in text: String) -> Int {
        text.split { $0.isWhitespace }.count
    }
    
    private static func findBestSpeaker(
        forStart start: TimeInterval,
        end: TimeInterval,
        in turns: [SpeakerTurn]
    ) -> String {
        guard !turns.isEmpty else { return "SPEAKER_00" }
        
        var maxOverlap: TimeInterval = 0.0
        var bestSpeakerId: String?
        
        for turn in turns {
            let overlapStart = max(start, turn.startTime)
            let overlapEnd = min(end, turn.endTime)
            let overlapDuration = overlapEnd - overlapStart
            
            if overlapDuration > maxOverlap {
                maxOverlap = overlapDuration
                bestSpeakerId = turn.speakerId
            }
        }
        
        if let best = bestSpeakerId, maxOverlap > 0 {
            return best
        }
        
        let midPoint = (start + end) / 2.0
        let nearestTurn = turns.min { lhs, rhs in
            let distL = min(abs(lhs.startTime - midPoint), abs(lhs.endTime - midPoint))
            let distR = min(abs(rhs.startTime - midPoint), abs(rhs.endTime - midPoint))
            return distL < distR
        }
        
        return nearestTurn?.speakerId ?? "SPEAKER_00"
    }
}
```

## 6. 통합 온디바이스 파이프라인 & 특정 화자 필터링 (`LocalTranscriptionPipeline.swift`)

순차 추론으로 메모리 부담을 줄이고, 목소리 지문 저장/추천과 특정 화자만 보기·재생 구간 추출 기능을 제공합니다.

```swift
import Foundation
import WhisperKit
import FluidAudio

@MainActor
final class LocalTranscriptionPipeline: ObservableObject {
    
    enum PipelineState: Equatable {
        case idle
        case preprocessing
        case diarizing(progress: String)
        case transcribing(progress: String)
        case completed
        case failed(String)
    }
    
    @Published var state: PipelineState = .idle
    @Published var utterances: [DiarizedUtterance] = []
    @Published var selectedSpeakerFilterId: String? = nil // nil이면 전체 화자 표시
    
    private let voiceprintStore = VoiceprintStore()
    private var latestSpeakerEmbeddings: [String: [Float]] = [:]
    private var latestRMS: (energies: [Float], frameDuration: TimeInterval) = ([], 0.1)
    
    /// 필터링된 발화 목록 (특정 화자 선택 시 해당 화자만 반환)
    var visibleUtterances: [DiarizedUtterance] {
        guard let filterId = selectedSpeakerFilterId else { return utterances }
        return utterances.filter { $0.speakerId == filterId }
    }
    
    /// 특정 화자만 골라 듣기 위한 (시작, 종료) 시간 구간 목록
    func playbackRanges(for speakerId: String?) -> [(start: TimeInterval, end: TimeInterval)] {
        let targets = speakerId == nil
            ? utterances
            : utterances.filter { $0.speakerId == speakerId }
        return targets.map { ($0.startTime, $0.endTime) }
    }
    
    func processAudio(
        at audioURL: URL,
        languageCode: String? = "ko",
        expectedSpeakers: Int? = nil
    ) async {
        do {
            state = .preprocessing
            let prepared = try await AudioPreprocessor.prepareAudio(inputURL: audioURL)
            defer { try? FileManager.default.removeItem(at: prepared.wavURL) }
            latestRMS = (prepared.rmsEnergies, prepared.rmsFrameDuration)
            
            state = .diarizing(progress: "목소리 특징 및 화자 구간 분석 중...")
            let diarizationOutput = try await runSpeakerDiarization(
                wavURL: prepared.wavURL,
                expectedSpeakers: expectedSpeakers
            )
            latestSpeakerEmbeddings = diarizationOutput.embeddingsBySpeaker
            
            var suggestedBySpeaker: [String: String] = [:]
            for (speakerId, embedding) in diarizationOutput.embeddingsBySpeaker {
                if let suggested = voiceprintStore.suggestName(for: embedding) {
                    suggestedBySpeaker[speakerId] = suggested
                }
            }
            
            state = .transcribing(progress: "온디바이스 음성 인식 중...")
            let sttSegments = try await runSpeechToText(
                wavURL: prepared.wavURL,
                languageCode: languageCode
            )
            
            utterances = TranscriptMerger.merge(
                sttSegments: sttSegments,
                speakerTurns: diarizationOutput.turns,
                rmsEnergies: prepared.rmsEnergies,
                rmsFrameDuration: prepared.rmsFrameDuration,
                suggestedNamesBySpeakerId: suggestedBySpeaker
            )
            selectedSpeakerFilterId = nil
            state = .completed
        } catch {
            state = .failed(error.localizedDescription)
        }
    }
    
    private struct DiarizationOutput {
        let turns: [SpeakerTurn]
        let embeddingsBySpeaker: [String: [Float]]
    }
    
    private func runSpeakerDiarization(
        wavURL: URL,
        expectedSpeakers: Int?
    ) async throws -> DiarizationOutput {
        let config = DiarizerConfig(
            numClusters: expectedSpeakers,
            minSegmentDuration: 0.4
        )
        let diarizer = try await DiarizerManager.loadDefault(config: config)
        let result = try await diarizer.process(audioURL: wavURL)
        
        var turns: [SpeakerTurn] = []
        var speakerVectors: [String: [[Float]]] = [:]
        
        for segment in result.segments {
            let embedding = segment.embedding
            turns.append(
                SpeakerTurn(
                    speakerId: segment.speakerId,
                    startTime: segment.startTime,
                    endTime: segment.endTime,
                    embedding: embedding
                )
            )
            if let embedding, !embedding.isEmpty {
                speakerVectors[segment.speakerId, default: []].append(embedding)
            }
        }
        
        // 화자별 평균 임베딩 계산
        var averageEmbeddings: [String: [Float]] = [:]
        for (speakerId, vectors) in speakerVectors where !vectors.isEmpty {
            let dim = vectors[0].count
            var sum = [Float](repeating: 0, count: dim)
            for vec in vectors where vec.count == dim {
                for i in 0..<dim { sum[i] += vec[i] }
            }
            let count = Float(vectors.count)
            averageEmbeddings[speakerId] = sum.map { $0 / count }
        }
        
        return DiarizationOutput(turns: turns, embeddingsBySpeaker: averageEmbeddings)
    }
    
    private func runSpeechToText(
        wavURL: URL,
        languageCode: String?
    ) async throws -> [STTSegment] {
        let whisperConfig = WhisperKitConfig(
            model: "openai_whisper-large-v3-turbo",
            computeOptions: ModelComputeOptions(
                audioEncoderCompute: .cpuAndNeuralEngine,
                textDecoderCompute: .cpuAndNeuralEngine
            )
        )
        let whisper = try await WhisperKit(whisperConfig)
        
        let decodingOptions = DecodingOptions(
            task: .transcribe,
            language: languageCode,
            wordTimestamps: true,
            chunkingStrategy: .vad
        )
        
        let transcriptionResults = try await whisper.transcribe(
            audioPath: wavURL.path,
            decodeOptions: decodingOptions
        )
        
        var segments: [STTSegment] = []
        for result in transcriptionResults {
            for seg in result.segments {
                segments.append(
                    STTSegment(
                        text: seg.text,
                        startTime: TimeInterval(seg.start),
                        endTime: TimeInterval(seg.end)
                    )
                )
            }
        }
        return segments
    }
    
    // MARK: - 화자 이름 변경, Voiceprint 저장 및 병합
    
    /// 화자 이름을 변경하고 로컬 목소리 지문(Voiceprint)에 저장
    func renameSpeaker(speakerId: String, newName: String, saveVoiceprint: Bool = true) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        
        for index in utterances.indices where utterances[index].speakerId == speakerId {
            utterances[index].speakerName = trimmed
        }
        
        if saveVoiceprint {
            voiceprintStore.enrollOrUpdate(name: trimmed, embedding: latestSpeakerEmbeddings[speakerId])
        }
    }
    
    /// 잘못 나뉜 sourceId 화자를 targetId 화자로 즉시 병합
    func mergeSpeakers(sourceId: String, targetId: String) {
        guard sourceId != targetId else { return }
        let targetName = utterances.first(where: { $0.speakerId == targetId })?.speakerName
            ?? DiarizedUtterance.defaultDisplayName(for: targetId)
        
        if let sourceEmb = latestSpeakerEmbeddings[sourceId] {
            if let targetEmb = latestSpeakerEmbeddings[targetId], sourceEmb.count == targetEmb.count {
                latestSpeakerEmbeddings[targetId] = zip(targetEmb, sourceEmb).map { ($0 + $1) / 2.0 }
            } else {
                latestSpeakerEmbeddings[targetId] = sourceEmb
            }
            latestSpeakerEmbeddings.removeValue(forKey: sourceId)
        }
        
        let updatedSegments = utterances.map { item -> STTSegment in
            STTSegment(text: item.text, startTime: item.startTime, endTime: item.endTime)
        }
        let updatedTurns = utterances.map { item -> SpeakerTurn in
            let mappedId = (item.speakerId == sourceId) ? targetId : item.speakerId
            return SpeakerTurn(
                speakerId: mappedId,
                startTime: item.startTime,
                endTime: item.endTime,
                embedding: latestSpeakerEmbeddings[mappedId]
            )
        }
        
        utterances = TranscriptMerger.merge(
            sttSegments: updatedSegments,
            speakerTurns: updatedTurns,
            rmsEnergies: latestRMS.energies,
            rmsFrameDuration: latestRMS.frameDuration
        )
        
        for index in utterances.indices where utterances[index].speakerId == targetId {
            utterances[index].speakerName = targetName
        }
        
        if selectedSpeakerFilterId == sourceId {
            selectedSpeakerFilterId = targetId
        }
    }
}
```