import Foundation

/// Turns raw diarization output into a stable speaker partition.
///
/// FluidAudio's `DiarizerManager` clusters **greedily**: every new turn either
/// joins the nearest existing speaker or *creates a new one*, and nothing ever
/// merges back afterwards. So one short turn whose embedding lands just past the
/// distance threshold becomes a permanent extra speaker — that is exactly the
/// "same person, two colours" the user sees. Raising `clusteringThreshold` to
/// suppress it brings back the opposite bug (two voices collapsed into one), so
/// the threshold is not the place to fix this.
///
/// Instead: split generously inside the diarizer, clean up globally here.
///
/// 1. group turns by the diarizer's speaker id, take duration-weighted centroids
/// 2. merge clusters whose centroids are near-identical (hard merge)
/// 3. absorb weak clusters — one turn, or under 2.5s of speech — when they are
///    still similar to another cluster, which is the usual shape of a phantom
/// 4. only then honour a user-chosen speaker count, by merging or splitting
///
/// Everything is deterministic: the same input yields the same labels, so 화자 1/2
/// never swap between runs and the colour tags stay put.
enum SpeakerRefiner {

    // MARK: - Tuning

    /// Cosine similarity at which two clusters are the same voice, whatever their size.
    static let hardMergeSimilarity: Float = 0.80

    /// Lower bar, applied only to weak clusters (see `weakClusterSpeech`).
    /// A genuinely different person speaking for two seconds still sits far below
    /// this; a mis-assigned short turn sits just under the hard threshold.
    static let softMergeSimilarity: Float = 0.72

    /// A single turn shorter than this is not evidence of a voice. Real recordings
    /// produce these constantly — the diarizer cuts the tail of a sentence into its
    /// own turn ("시작할게요", 0.96s) and its embedding lands nowhere near anyone,
    /// so a similarity gate can never absorb it. Time proximity is the only signal
    /// worth trusting at this length.
    static let fragmentSpeech: TimeInterval = 1.2

    /// …and only when it butts right up against another voice. A short turn after a
    /// real pause may be a different person saying "네"; a short turn starting the
    /// instant the previous one ends is the same sentence being cut in two.
    static let fragmentJoinGap: TimeInterval = 0.5

    /// A turn this much quieter than the recording's typical speech has an
    /// embedding made of noise, so it cannot justify a new speaker either.
    ///
    /// Duration alone cannot separate these: the measured phantom was 1.96s while
    /// the real turn before it was 1.81s, so any duration cut that caught the
    /// phantom also swallowed legitimate short remarks. Loudness is the axis that
    /// actually distinguishes "mumbled into the pause" from "someone else spoke".
    static let quietTurnRatio: Float = 0.6

    /// Less speech than this makes a cluster "weak"…
    static let weakClusterSpeech: TimeInterval = 2.5

    /// …as does fewer turns than this.
    static let weakClusterTurnCount = 2

    /// A 40s monologue should not outvote six 2s turns by 40:1.
    static let maxTurnWeight: Float = 6.0
    static let minTurnWeight: Float = 0.25

    // MARK: - Diagnostics

    #if DEBUG
    /// `-whispeep.debug-speakers` prints every decision to stderr, so the merge
    /// thresholds can be tuned against real recordings instead of guessed at.
    /// `xcrun simctl launch --console booted com.whispeep.app -whispeep.debug-speakers`
    private static let isLogging = ProcessInfo.processInfo.arguments.contains("-whispeep.debug-speakers")
    private static func log(_ message: @autoclosure () -> String) {
        guard isLogging else { return }
        let line = "refiner: \(message())"
        FileHandle.standardError.write(Data((line + "\n").utf8))
        DebugLog.write(line)
    }
    #else
    private static func log(_ message: @autoclosure () -> String) {}
    #endif

    // MARK: - Public

    /// - Parameters:
    ///   - turns: diarization output; only turns with an embedding take part in
    ///     clustering, the rest inherit a neighbour in time.
    ///   - targetCount: user-chosen speaker count, or `nil` for automatic.
    /// - Returns: the same turns, sorted by time, with ids rewritten to
    ///   `SPEAKER_00…` numbered by first appearance.
    static func refine(
        _ turns: [SpeakerTurn],
        targetCount: Int? = nil,
        rmsEnergies: [Float] = [],
        frameDuration: TimeInterval = 0.1
    ) -> [SpeakerTurn] {
        guard !turns.isEmpty else { return [] }

        // Stable order: equal start times keep their input order, otherwise the
        // labels could swap between two runs on the same file.
        let ordered = turns.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.startTime != rhs.element.startTime {
                    return lhs.element.startTime < rhs.element.startTime
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)

        var points = [[Float]?](repeating: nil, count: ordered.count)
        var weights = [Float](repeating: 0, count: ordered.count)
        var durations = [TimeInterval](repeating: 0, count: ordered.count)
        for (index, turn) in ordered.enumerated() {
            let duration = max(turn.endTime - turn.startTime, 0)
            durations[index] = duration
            weights[index] = min(max(Float(duration), minTurnWeight), maxTurnWeight)
            guard let embedding = turn.embedding else { continue }
            let normalized = VoiceprintStore.l2Normalize(embedding)
            points[index] = normalized.isEmpty ? nil : normalized
        }

        // Per-turn loudness. A turn recorded well below the recording's own speech
        // level carries an embedding we should not trust (see `quietTurnRatio`).
        let levels = ordered.map { meanEnergy(of: $0, rms: rmsEnergies, frameDuration: frameDuration) }
        let reference = referenceLevel(levels: levels, durations: durations)

        var clusters = initialClusters(
            turns: ordered, points: points, weights: weights, durations: durations
        )

        // Nothing to cluster (no embeddings at all) — keep the diarizer's answer.
        guard !clusters.isEmpty else { return ordered }

        if clusters.count > 1, clusters.count <= 8 {
            var shape = "초기 \(clusters.count)개:"
            var similarities = "  유사도:"
            for (index, cluster) in clusters.enumerated() {
                let ratio = reference > 0 ? level(of: cluster, levels: levels, durations: durations) / reference : 0
                shape += String(format: " [%d턴 %.2fs ×%.2f]", cluster.members.count, cluster.speech, ratio)
                for j in (index + 1)..<clusters.count {
                    similarities += String(format: " %.3f", dot(cluster.centroid, clusters[j].centroid))
                }
            }
            log(shape)
            log(similarities)
        } else {
            log("초기 \(clusters.count)개")
        }

        clusters = mergeSimilar(clusters, points: points, weights: weights, durations: durations)
        clusters = absorbUnreliable(
            clusters, turns: ordered, levels: levels, reference: reference,
            points: points, weights: weights, durations: durations
        )
        clusters = absorbWeak(clusters, points: points, weights: weights, durations: durations)

        if let targetCount, targetCount >= 2 {
            clusters = match(
                clusters, target: targetCount,
                points: points, weights: weights, durations: durations
            )
        }

        log("\(turns.count)턴 → \(clusters.count)명 (지정 \(targetCount.map(String.init) ?? "자동"))")
        return relabel(ordered, clusters: clusters)
    }

    // MARK: - Cluster

    private struct Cluster {
        var members: [Int]
        var centroid: [Float]
        var speech: TimeInterval
        /// Weighted mean of `1 - cos(turn, centroid)`. Used to pick what to split.
        var variance: Float
    }

    /// One cluster per speaker id the diarizer produced, in first-appearance order.
    private static func initialClusters(
        turns: [SpeakerTurn],
        points: [[Float]?],
        weights: [Float],
        durations: [TimeInterval]
    ) -> [Cluster] {
        var slotBySpeaker: [String: Int] = [:]
        var members: [[Int]] = []

        for (index, turn) in turns.enumerated() {
            guard points[index] != nil else { continue }
            if let slot = slotBySpeaker[turn.speakerId] {
                members[slot].append(index)
            } else {
                slotBySpeaker[turn.speakerId] = members.count
                members.append([index])
            }
        }

        return members.map {
            makeCluster(members: $0, points: points, weights: weights, durations: durations)
        }
    }

    /// Step 2 + 3, repeated until nothing changes. Every merge removes a cluster,
    /// so this terminates in at most `clusters.count - 1` rounds.
    private static func mergeSimilar(
        _ input: [Cluster],
        points: [[Float]?],
        weights: [Float],
        durations: [TimeInterval]
    ) -> [Cluster] {
        var clusters = input

        while clusters.count > 1 {
            guard let pair = bestPair(clusters) else { break }

            let isWeakPair = isWeak(clusters[pair.first]) || isWeak(clusters[pair.second])
            let shouldMerge = pair.similarity >= hardMergeSimilarity
                || (isWeakPair && pair.similarity >= softMergeSimilarity)

            guard shouldMerge else { break }
            log(String(
                format: "병합 %.3f (%d턴/%.1fs + %d턴/%.1fs)",
                pair.similarity,
                clusters[pair.first].members.count, clusters[pair.first].speech,
                clusters[pair.second].members.count, clusters[pair.second].speech
            ))
            clusters = merging(clusters, first: pair.first, second: pair.second,
                               points: points, weights: weights, durations: durations)
        }
        return clusters
    }

    /// Folds clusters that carry no usable voice evidence into whichever voice was
    /// speaking closest to them in time.
    ///
    /// Two things make a single turn worthless as evidence: it is very short
    /// (`fragmentSpeech`), or it was spoken well below the recording's own speech
    /// level (`quietTurnRatio`). Both mean the embedding is mostly noise, so
    /// "how similar is this to 화자 1" has no answer — the measured failure had a
    /// 1.96s quiet tail sitting 0.1 away from every other cluster. No similarity
    /// check here on purpose; time proximity is the only trustworthy signal.
    ///
    /// The gap requirement keeps a genuinely different person who speaks briefly
    /// after a real pause.
    private static func absorbUnreliable(
        _ input: [Cluster],
        turns: [SpeakerTurn],
        levels: [Float],
        reference: Float,
        points: [[Float]?],
        weights: [Float],
        durations: [TimeInterval]
    ) -> [Cluster] {
        var clusters = input

        while clusters.count > 1 {
            // Smallest first: the less a turn said, the less it can claim.
            var choice: (index: Int, neighbour: Int, gap: TimeInterval)?
            for index in clusters.indices where clusters[index].members.count == 1 {
                let cluster = clusters[index]
                let ratio = reference > 0 ? level(of: cluster, levels: levels, durations: durations) / reference : 1
                let isShort = cluster.speech < fragmentSpeech
                let isQuiet = ratio < quietTurnRatio
                guard isShort || isQuiet else { continue }

                guard let (neighbour, gap) = nearestCluster(to: index, among: clusters, turns: turns),
                      gap <= fragmentJoinGap
                else { continue }

                if choice == nil || cluster.speech < clusters[choice!.index].speech {
                    choice = (index, neighbour, gap)
                }
            }

            guard let choice else { break }

            let absorbed = clusters[choice.index]
            let ratio = reference > 0 ? level(of: absorbed, levels: levels, durations: durations) / reference : 0
            log(String(
                format: "근거 없음 흡수 %.2fs ×%.2f (간격 %.2fs)",
                absorbed.speech, ratio, choice.gap
            ))
            clusters = merging(clusters, first: choice.index, second: choice.neighbour,
                               points: points, weights: weights, durations: durations)
        }
        return clusters
    }

    // MARK: - Loudness

    /// Mean RMS over the turn, in the same units as `AudioPreprocessor`'s 100ms
    /// frames (0…0.5 for speech).
    private static func meanEnergy(
        of turn: SpeakerTurn,
        rms: [Float],
        frameDuration: TimeInterval
    ) -> Float {
        guard !rms.isEmpty, frameDuration > 0 else { return 0 }

        let first = max(Int((turn.startTime / frameDuration).rounded(.down)), 0)
        let last = min(Int((turn.endTime / frameDuration).rounded(.up)), rms.count)
        guard first < last else { return 0 }

        var sum: Float = 0
        for index in first..<last { sum += rms[index] }
        return sum / Float(last - first)
    }

    /// Duration-weighted median of the turn levels, so one loud cough cannot set
    /// the bar for the whole recording.
    private static func referenceLevel(levels: [Float], durations: [TimeInterval]) -> Float {
        let samples = zip(levels, durations)
            .filter { $0.0 > 0 && $0.1 >= 0.5 }
            .map { (level: $0.0, duration: Float($0.1)) }
            .sorted { $0.level < $1.level }
        guard !samples.isEmpty else { return 0 }

        let total = samples.reduce(Float(0)) { $0 + $1.duration }
        var running: Float = 0
        for sample in samples {
            running += sample.duration
            if running >= total / 2 { return sample.level }
        }
        return samples[samples.count - 1].level
    }

    private static func level(
        of cluster: Cluster,
        levels: [Float],
        durations: [TimeInterval]
    ) -> Float {
        var sum: Float = 0
        var weight: Float = 0
        for member in cluster.members
        where levels.indices.contains(member) && durations.indices.contains(member) {
            let duration = Float(max(durations[member], 0.1))
            sum += levels[member] * duration
            weight += duration
        }
        return weight > 0 ? sum / weight : 0
    }

    /// The cluster whose turns sit closest in time to `index`'s turns, plus the gap
    /// between them.
    ///
    /// Measured between turn *edges*, not midpoints: a 2s turn's midpoint is a
    /// second away from its own start, which made every longer fragment look like
    /// it followed a long pause.
    private static func nearestCluster(
        to index: Int,
        among clusters: [Cluster],
        turns: [SpeakerTurn]
    ) -> (index: Int, gap: TimeInterval)? {
        var bestIndex = -1
        var bestGap = TimeInterval.greatestFiniteMagnitude

        for other in clusters.indices where other != index {
            for member in clusters[index].members {
                for candidate in clusters[other].members {
                    let gap = gapBetween(turns[member], turns[candidate])
                    if gap < bestGap {
                        bestGap = gap
                        bestIndex = other
                    }
                }
            }
        }
        return bestIndex >= 0 ? (bestIndex, bestGap) : nil
    }

    /// Silence between two turns; 0 when they touch or overlap.
    private static func gapBetween(_ a: SpeakerTurn, _ b: SpeakerTurn) -> TimeInterval {
        max(0, max(a.startTime - b.endTime, b.startTime - a.endTime))
    }

    /// Absorbs leftover weak clusters even when they are not the closest pair
    /// overall — a phantom speaker usually sits next to one real voice, and the
    /// two loudest voices may be more similar to each other than to it.
    private static func absorbWeak(
        _ input: [Cluster],
        points: [[Float]?],
        weights: [Float],
        durations: [TimeInterval]
    ) -> [Cluster] {
        var clusters = input

        var didMerge = true
        while didMerge, clusters.count > 1 {
            didMerge = false
            for index in clusters.indices where isWeak(clusters[index]) {
                var bestIndex = -1
                var bestSimilarity: Float = -2
                for other in clusters.indices where other != index {
                    let similarity = dot(clusters[index].centroid, clusters[other].centroid)
                    if similarity > bestSimilarity {
                        bestSimilarity = similarity
                        bestIndex = other
                    }
                }
                if bestIndex >= 0, bestSimilarity >= softMergeSimilarity {
                    log(String(
                        format: "약한 클러스터 흡수 %.3f (%d턴/%.1fs)",
                        bestSimilarity,
                        clusters[index].members.count, clusters[index].speech
                    ))
                    clusters = merging(clusters, first: index, second: bestIndex,
                                       points: points, weights: weights, durations: durations)
                    didMerge = true
                    break
                }
            }
        }
        return clusters
    }

    /// Forces the cluster count to the user's choice: merge the most similar
    /// pairs when there are too many, split the least coherent cluster when there
    /// are too few.
    private static func match(
        _ input: [Cluster],
        target: Int,
        points: [[Float]?],
        weights: [Float],
        durations: [TimeInterval]
    ) -> [Cluster] {
        var clusters = input

        while clusters.count > target, let pair = bestPair(clusters) {
            clusters = merging(clusters, first: pair.first, second: pair.second,
                               points: points, weights: weights, durations: durations)
        }

        while clusters.count < target {
            // Split the cluster that fits its own centroid worst, weighted by how
            // much speech it holds — that is where two voices are hiding.
            var candidate = -1
            var worstScore: Float = -1
            for (index, cluster) in clusters.enumerated() {
                let score = cluster.variance * Float(max(cluster.speech, 1))
                if score > worstScore {
                    worstScore = score
                    candidate = index
                }
            }
            guard candidate >= 0,
                  let halves = split(clusters[candidate], points: points,
                                     weights: weights, durations: durations)
            else { break }
            clusters[candidate] = halves.0
            clusters.append(halves.1)
        }
        return clusters
    }

    /// Deterministic 2-means, seeded with the least similar pair of turns.
    private static func split(
        _ cluster: Cluster,
        points: [[Float]?],
        weights: [Float],
        durations: [TimeInterval]
    ) -> (Cluster, Cluster)? {
        let members = cluster.members.filter { points[$0] != nil }
        guard members.count >= 2 else { return nil }

        var first = members[0]
        var second = members[1]
        var leastSimilarity: Float = 2
        for i in members.indices {
            for j in (i + 1)..<members.count {
                guard let a = points[members[i]], let b = points[members[j]] else { continue }
                let similarity = dot(a, b)
                if similarity < leastSimilarity {
                    leastSimilarity = similarity
                    first = members[i]
                    second = members[j]
                }
            }
        }
        guard first != second else { return nil }

        var left = [first]
        var right = [second]
        for _ in 0..<8 {
            let leftCentroid = centroid(of: left, points: points, weights: weights)
            let rightCentroid = centroid(of: right, points: points, weights: weights)
            guard !leftCentroid.isEmpty, !rightCentroid.isEmpty else { break }

            var nextLeft: [Int] = []
            var nextRight: [Int] = []
            for member in members {
                guard let point = points[member] else { continue }
                if dot(point, leftCentroid) >= dot(point, rightCentroid) {
                    nextLeft.append(member)
                } else {
                    nextRight.append(member)
                }
            }
            if nextLeft.isEmpty || nextRight.isEmpty { break }
            if nextLeft == left && nextRight == right { break }
            left = nextLeft
            right = nextRight
        }
        guard !left.isEmpty, !right.isEmpty else { return nil }

        return (
            makeCluster(members: left, points: points, weights: weights, durations: durations),
            makeCluster(members: right, points: points, weights: weights, durations: durations)
        )
    }

    // MARK: - Labelling

    private static func relabel(
        _ turns: [SpeakerTurn],
        clusters: [Cluster]
    ) -> [SpeakerTurn] {
        // 화자 1, 화자 2 … follow the order in which each voice first appears.
        let numbered = clusters.sorted { ($0.members.min() ?? 0) < ($1.members.min() ?? 0) }

        var labelForTurn = [String?](repeating: nil, count: turns.count)
        for (offset, cluster) in numbered.enumerated() {
            let newId = String(format: "SPEAKER_%02d", offset)
            for member in cluster.members {
                labelForTurn[member] = newId
            }
        }

        let labelled = labelForTurn.indices.filter { labelForTurn[$0] != nil }

        var result: [SpeakerTurn] = []
        result.reserveCapacity(turns.count)
        for (index, turn) in turns.enumerated() {
            let speakerId: String
            if let assigned = labelForTurn[index] {
                speakerId = assigned
            } else if labelled.isEmpty {
                speakerId = "SPEAKER_00"
            } else {
                // A turn without an embedding belongs to whichever voice was
                // speaking closest to it in time.
                let midpoint = (turn.startTime + turn.endTime) / 2
                let nearest = labelled.min { lhs, rhs in
                    distanceTo(index: lhs, midpoint: midpoint, in: turns)
                        < distanceTo(index: rhs, midpoint: midpoint, in: turns)
                }
                speakerId = nearest.flatMap { labelForTurn[$0] } ?? "SPEAKER_00"
            }
            result.append(
                SpeakerTurn(
                    speakerId: speakerId,
                    startTime: turn.startTime,
                    endTime: turn.endTime,
                    embedding: turn.embedding
                )
            )
        }
        return result
    }

    private static func distanceTo(index: Int, midpoint: TimeInterval, in turns: [SpeakerTurn]) -> TimeInterval {
        guard turns.indices.contains(index) else { return .greatestFiniteMagnitude }
        let turn = turns[index]
        if midpoint >= turn.startTime && midpoint <= turn.endTime { return 0 }
        return min(abs(turn.startTime - midpoint), abs(turn.endTime - midpoint))
    }

    // MARK: - Geometry

    private static func makeCluster(
        members: [Int],
        points: [[Float]?],
        weights: [Float],
        durations: [TimeInterval]
    ) -> Cluster {
        let centroid = centroid(of: members, points: points, weights: weights)

        var speech: TimeInterval = 0
        var variance: Float = 0
        var totalWeight: Float = 0
        for member in members {
            speech += durations[member]
            guard let point = points[member], !centroid.isEmpty else { continue }
            let weight = weights[member]
            variance += (1 - dot(point, centroid)) * weight
            totalWeight += weight
        }
        if totalWeight > 0 { variance /= totalWeight }

        return Cluster(members: members, centroid: centroid, speech: speech, variance: variance)
    }

    /// Duration-weighted mean, re-normalised so the dot product stays the cosine.
    private static func centroid(
        of members: [Int],
        points: [[Float]?],
        weights: [Float]
    ) -> [Float] {
        guard let seed = members.first(where: { points[$0] != nil }),
              let template = points[seed]
        else { return [] }

        var sum = [Float](repeating: 0, count: template.count)
        for member in members {
            guard let point = points[member], point.count == sum.count else { continue }
            let weight = weights[member]
            for dimension in sum.indices { sum[dimension] += point[dimension] * weight }
        }
        return VoiceprintStore.l2Normalize(sum)
    }

    private static func merging(
        _ clusters: [Cluster],
        first: Int,
        second: Int,
        points: [[Float]?],
        weights: [Float],
        durations: [TimeInterval]
    ) -> [Cluster] {
        var clusters = clusters
        let merged = makeCluster(
            members: clusters[first].members + clusters[second].members,
            points: points,
            weights: weights,
            durations: durations
        )
        // Remove the higher index first so the lower one stays valid.
        clusters.remove(at: max(first, second))
        clusters[min(first, second)] = merged
        return clusters
    }

    private static func bestPair(_ clusters: [Cluster]) -> (first: Int, second: Int, similarity: Float)? {
        guard clusters.count >= 2 else { return nil }

        var best: (first: Int, second: Int, similarity: Float) = (0, 1, -2)
        for i in clusters.indices {
            for j in (i + 1)..<clusters.count {
                let similarity = dot(clusters[i].centroid, clusters[j].centroid)
                if similarity > best.similarity {
                    best = (i, j, similarity)
                }
            }
        }
        return best.similarity == -2 ? nil : best
    }

    private static func isWeak(_ cluster: Cluster) -> Bool {
        cluster.speech < weakClusterSpeech || cluster.members.count < weakClusterTurnCount
    }

    private static func dot(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return -.greatestFiniteMagnitude }
        var sum: Float = 0
        for index in a.indices { sum += a[index] * b[index] }
        return sum
    }
}
