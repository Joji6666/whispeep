import Foundation

/// On-device voiceprint book. Embeddings never leave the phone — this file lives
/// in Application Support and is only ever compared locally with cosine distance.
@MainActor
final class VoiceprintStore: ObservableObject {
    @Published private(set) var profiles: [SpeakerVoiceprintProfile] = []

    /// 이름 자동 제안 임계값. 이보다 낮으면 제안하지 않는다.
    let similarityThreshold: Float = 0.78

    private let fileURL: URL

    init(fileName: String = "voiceprints.json") {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Whispeep", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent(fileName)
        load()
    }

    // MARK: - Lookup

    func suggestName(for embedding: [Float]?) -> String? {
        guard let match = bestMatch(for: embedding) else { return nil }
        return match.score >= similarityThreshold ? match.profile.name : nil
    }

    func bestMatch(for embedding: [Float]?) -> (profile: SpeakerVoiceprintProfile, score: Float)? {
        guard let embedding, !embedding.isEmpty else { return nil }
        let query = Self.l2Normalize(embedding)
        guard !query.isEmpty else { return nil }

        var bestScore: Float = -1
        var bestProfile: SpeakerVoiceprintProfile?

        for profile in profiles where profile.normalizedEmbedding.count == query.count {
            let score = Self.cosineSimilarity(query, profile.normalizedEmbedding)
            if score > bestScore {
                bestScore = score
                bestProfile = profile
            }
        }
        guard let bestProfile else { return nil }
        return (bestProfile, bestScore)
    }

    // MARK: - Enroll

    /// 사용자가 이름을 확정하면 지문을 등록하거나 EMA로 천천히 갱신한다.
    func enrollOrUpdate(name: String, embedding: [Float]?) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let embedding, !embedding.isEmpty else { return }

        let normalizedNew = Self.l2Normalize(embedding)
        guard !normalizedNew.isEmpty else { return }

        if let index = profiles.firstIndex(where: {
            $0.name.caseInsensitiveCompare(trimmed) == .orderedSame
                && $0.normalizedEmbedding.count == normalizedNew.count
        }) {
            let alpha: Float = 0.35
            var updated = [Float](repeating: 0, count: normalizedNew.count)
            for i in 0..<normalizedNew.count {
                updated[i] = (1 - alpha) * profiles[index].normalizedEmbedding[i] + alpha * normalizedNew[i]
            }
            profiles[index].normalizedEmbedding = Self.l2Normalize(updated)
            profiles[index].sampleCount += 1
            profiles[index].updatedAt = Date()
        } else {
            profiles.append(
                SpeakerVoiceprintProfile(
                    id: UUID(),
                    name: trimmed,
                    normalizedEmbedding: normalizedNew,
                    sampleCount: 1,
                    updatedAt: Date()
                )
            )
        }
        profiles.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        save()
    }

    func rename(id: UUID, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles[index].name = trimmed
        profiles[index].updatedAt = Date()
        save()
    }

    func delete(id: UUID) {
        profiles.removeAll { $0.id == id }
        save()
    }

    func deleteAll() {
        profiles.removeAll()
        save()
    }

    // MARK: - Persistence

    private func load() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            let data = try Data(contentsOf: fileURL)
            profiles = try JSONDecoder().decode([SpeakerVoiceprintProfile].self, from: data)
            profiles.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        } catch {
            profiles = []
        }
    }

    private func save() {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .withoutEscapingSlashes
            let data = try encoder.encode(profiles)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            // Local write failures are non-fatal: worst case a name isn't remembered.
        }
    }

    // MARK: - Vector math

    nonisolated static func l2Normalize(_ vector: [Float]) -> [Float] {
        var normSquared: Float = 0
        for value in vector { normSquared += value * value }
        let norm = sqrt(normSquared)
        guard norm > 1e-8 else { return [] }
        return vector.map { $0 / norm }
    }

    nonisolated static func cosineSimilarity(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return -1 }
        var dot: Float = 0
        for i in 0..<a.count { dot += a[i] * b[i] }
        return dot
    }

    nonisolated static func average(_ vectors: [[Float]]) -> [Float] {
        let valid = vectors.filter { !$0.isEmpty }
        guard let first = valid.first else { return [] }
        let dim = first.count
        let sameDim = valid.filter { $0.count == dim }
        guard !sameDim.isEmpty else { return [] }
        var sum = [Float](repeating: 0, count: dim)
        for vector in sameDim {
            for i in 0..<dim { sum[i] += vector[i] }
        }
        let count = Float(sameDim.count)
        return sum.map { $0 / count }
    }
}
