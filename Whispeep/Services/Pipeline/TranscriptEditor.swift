import Foundation

/// All transcript mutations live here so the UI stays declarative and every edit
/// goes through the same re-merge path (which keeps timestamps and pace honest).
enum TranscriptEditor {

    static func rename(
        document: TranscriptDocument,
        speakerId: String,
        to newName: String
    ) -> TranscriptDocument {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return document }

        var updated = document
        for index in updated.utterances.indices where updated.utterances[index].speakerId == speakerId {
            updated.utterances[index].speakerName = trimmed
            updated.utterances[index].suggestedName = nil
        }
        return updated
    }

    static func merge(
        document: TranscriptDocument,
        sourceId: String,
        targetId: String
    ) -> TranscriptDocument {
        guard sourceId != targetId else { return document }

        var updated = document
        let targetName = updated.displayName(for: targetId)

        updated.utterances = TranscriptMerger.remap(
            utterances: updated.utterances,
            mapping: [sourceId: targetId],
            names: [targetId: targetName]
        )

        // Blend embeddings so the merged identity keeps matching both voices.
        let sourceEmbedding = updated.speakerEmbeddings[sourceId]
        if let sourceEmbedding, let targetEmbedding = updated.speakerEmbeddings[targetId],
           sourceEmbedding.count == targetEmbedding.count {
            let blended = zip(targetEmbedding, sourceEmbedding).map { ($0 + $1) / 2 }
            updated.speakerEmbeddings[targetId] = VoiceprintStore.l2Normalize(blended)
        } else if let sourceEmbedding {
            updated.speakerEmbeddings[targetId] = sourceEmbedding
        }
        updated.speakerEmbeddings.removeValue(forKey: sourceId)

        let sourceLevel = updated.speakerLevels[sourceId]
        if let sourceLevel, let targetLevel = updated.speakerLevels[targetId] {
            updated.speakerLevels[targetId] = (targetLevel + sourceLevel) / 2
        } else if let sourceLevel {
            updated.speakerLevels[targetId] = sourceLevel
        }
        updated.speakerLevels.removeValue(forKey: sourceId)

        updated = compact(document: updated)
        return updated
    }

    /// 화자 1-클릭 스왑 — 두 화자의 이름과 발화가 통째로 자리를 바꾼다.
    static func swap(
        document: TranscriptDocument,
        first: String,
        second: String
    ) -> TranscriptDocument {
        guard first != second else { return document }

        var updated = document
        let firstName = updated.displayName(for: first)
        let secondName = updated.displayName(for: second)

        updated.utterances = TranscriptMerger.remap(
            utterances: updated.utterances,
            mapping: [first: second, second: first],
            names: [first: secondName, second: firstName]
        )

        let firstEmbedding = updated.speakerEmbeddings[first]
        let secondEmbedding = updated.speakerEmbeddings[second]
        updated.speakerEmbeddings[first] = secondEmbedding
        updated.speakerEmbeddings[second] = firstEmbedding

        let firstLevel = updated.speakerLevels[first]
        let secondLevel = updated.speakerLevels[second]
        updated.speakerLevels[first] = secondLevel
        updated.speakerLevels[second] = firstLevel

        return compact(document: updated)
    }

    /// Re-keys speakers to SPEAKER_00… so "화자 N" labels stay contiguous after edits.
    static func compact(document: TranscriptDocument) -> TranscriptDocument {
        var updated = document
        var order: [String] = []
        for utterance in updated.utterances where !order.contains(utterance.speakerId) {
            order.append(utterance.speakerId)
        }
        guard !order.isEmpty else { return updated }

        var mapping: [String: String] = [:]
        var names: [String: String] = [:]
        for (index, speakerId) in order.enumerated() {
            let newId = String(format: "SPEAKER_%02d", index)
            mapping[speakerId] = newId
            names[newId] = updated.displayName(for: speakerId)
        }

        let needsRekey = order.contains { speakerId in mapping[speakerId] != speakerId }
        guard needsRekey else { return updated }

        updated.utterances = TranscriptMerger.remap(
            utterances: updated.utterances,
            mapping: mapping,
            names: names
        )

        var embeddings: [String: [Float]] = [:]
        for (oldId, vector) in updated.speakerEmbeddings {
            if let newId = mapping[oldId] { embeddings[newId] = vector }
        }
        updated.speakerEmbeddings = embeddings

        var levels: [String: Float] = [:]
        for (oldId, level) in updated.speakerLevels {
            if let newId = mapping[oldId] { levels[newId] = level }
        }
        updated.speakerLevels = levels

        return updated
    }

    /// 재생용 게인 맵 (0.78...1.0)
    static func gains(for document: TranscriptDocument) -> [String: Float] {
        TranscriptMerger.playbackGains(from: document.speakerLevels)
    }

    /// 내보내기용 텍스트
    static func plainText(document: TranscriptDocument, title: String) -> String {
        var lines: [String] = ["# \(title)", ""]
        for utterance in document.utterances {
            let stamp = TimeText.clock(utterance.startTime)
            lines.append("\(utterance.speakerName) · \(stamp)")
            lines.append(utterance.text)
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }
}
