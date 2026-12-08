import Foundation

/// Forces a diarization result to a user-chosen speaker count.
///
/// FluidAudio's `DiarizerConfig.numClusters` is only honoured by its offline
/// pipeline; `DiarizerManager.performCompleteDiarization` clusters incrementally
/// with a cosine-distance threshold and never reads the field. So when the user
/// says "이 녹음은 3명이야" we re-cluster the per-turn embeddings ourselves.
///
/// Cosine k-means with a deterministic farthest-first init — the same input must
/// always produce the same labels, otherwise 화자 1/2 swap between runs and the
/// colour tags look random.
enum SpeakerReclusterer {

    /// - Parameters:
    ///   - turns: diarization output, each turn optionally carrying an embedding
    ///   - targetCount: desired number of speakers (>= 2)
    /// - Returns: turns with speaker ids rewritten to `SPEAKER_00…`
    static func recluster(_ turns: [SpeakerTurn], targetCount: Int) -> [SpeakerTurn] {
        guard targetCount >= 2, !turns.isEmpty else { return turns }

        let ordered = turns.sorted { $0.startTime < $1.startTime }
        let vectors: [(index: Int, vector: [Float])] = ordered.enumerated().compactMap { index, turn in
            guard let embedding = turn.embedding, !embedding.isEmpty else { return nil }
            let normalized = VoiceprintStore.l2Normalize(embedding)
            return normalized.isEmpty ? nil : (index, normalized)
        }

        // Not enough voiced turns to split — keep what diarization produced.
        guard vectors.count >= targetCount else { return ordered }

        let labels = kMeans(points: vectors.map(\.vector), k: min(targetCount, vectors.count))

        // Cluster index → speaker id, numbered by first appearance in time.
        var assignment: [Int: String] = [:]
        var nextIndex = 0
        for slot in vectors.indices {
            let cluster = labels[slot]
            if assignment[cluster] == nil {
                assignment[cluster] = String(format: "SPEAKER_%02d", nextIndex)
                nextIndex += 1
            }
        }

        // Turns without an embedding inherit the nearest labelled turn in time.
        var labelledByTurnIndex: [Int: String] = [:]
        for (slot, entry) in vectors.enumerated() {
            labelledByTurnIndex[entry.index] = assignment[labels[slot]]
        }

        var result: [SpeakerTurn] = []
        result.reserveCapacity(ordered.count)

        for (index, turn) in ordered.enumerated() {
            let speakerId: String
            if let assigned = labelledByTurnIndex[index] {
                speakerId = assigned
            } else {
                let midpoint = (turn.startTime + turn.endTime) / 2
                let nearest = labelledByTurnIndex.min { lhs, rhs in
                    distanceTo(index: lhs.key, midpoint: midpoint, in: ordered)
                        < distanceTo(index: rhs.key, midpoint: midpoint, in: ordered)
                }
                speakerId = nearest?.value ?? "SPEAKER_00"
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

    // MARK: - k-means (cosine)

    /// Deterministic cosine k-means. Points are already L2-normalised, so the
    /// dot product is the cosine similarity and `1 - dot` is the distance.
    static func kMeans(points: [[Float]], k: Int, iterations: Int = 40) -> [Int] {
        guard !points.isEmpty, k > 0 else { return Array(repeating: 0, count: points.count) }
        let k = min(k, points.count)

        // Farthest-first init: start from the longest vector's owner (the first
        // point) then repeatedly take the point least similar to what we have.
        var centroids: [[Float]] = [points[0]]
        while centroids.count < k {
            var bestIndex = 0
            var bestDistance: Float = -1
            for (index, point) in points.enumerated() {
                let similarity = centroids.map { dot(point, $0) }.max() ?? -1
                let distance = 1 - similarity
                if distance > bestDistance {
                    bestDistance = distance
                    bestIndex = index
                }
            }
            centroids.append(points[bestIndex])
        }

        var labels = Array(repeating: 0, count: points.count)

        for _ in 0..<iterations {
            var changed = false
            for (index, point) in points.enumerated() {
                var bestLabel = 0
                var bestSimilarity: Float = -.greatestFiniteMagnitude
                for (cluster, centroid) in centroids.enumerated() {
                    let similarity = dot(point, centroid)
                    if similarity > bestSimilarity {
                        bestSimilarity = similarity
                        bestLabel = cluster
                    }
                }
                if labels[index] != bestLabel {
                    labels[index] = bestLabel
                    changed = true
                }
            }
            if !changed { break }

            // Recompute centroids; empty clusters are re-seeded with the point
            // farthest from its own centroid so `k` stays intact.
            var sums = Array(repeating: [Float](repeating: 0, count: points[0].count), count: k)
            var counts = Array(repeating: 0, count: k)
            for (index, point) in points.enumerated() {
                let cluster = labels[index]
                counts[cluster] += 1
                for dimension in point.indices { sums[cluster][dimension] += point[dimension] }
            }

            for cluster in 0..<k {
                if counts[cluster] > 0 {
                    let inverse = 1 / Float(counts[cluster])
                    centroids[cluster] = VoiceprintStore.l2Normalize(sums[cluster].map { $0 * inverse })
                } else {
                    // Re-seed from the worst-fitting point.
                    var worstIndex = 0
                    var worstSimilarity: Float = .greatestFiniteMagnitude
                    for (index, point) in points.enumerated() {
                        let similarity = dot(point, centroids[labels[index]])
                        if similarity < worstSimilarity {
                            worstSimilarity = similarity
                            worstIndex = index
                        }
                    }
                    centroids[cluster] = points[worstIndex]
                    labels[worstIndex] = cluster
                }
            }
        }

        return labels
    }

    private static func dot(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count else { return -.greatestFiniteMagnitude }
        var sum: Float = 0
        for index in a.indices { sum += a[index] * b[index] }
        return sum
    }
}
