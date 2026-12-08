import Foundation

// MARK: - Pipeline primitives

/// Word-level timing from WhisperKit. Used to split a long segment at the exact
/// moment the speaker changes instead of guessing from character counts.
struct STTWord: Sendable, Equatable {
    let text: String
    let startTime: TimeInterval
    let endTime: TimeInterval
}

/// Segment-level timestamp straight out of WhisperKit.
struct STTSegment: Sendable, Equatable {
    let text: String
    let startTime: TimeInterval
    let endTime: TimeInterval
    var words: [STTWord] = []
}

/// A diarized speaker turn (who spoke when) plus its voice embedding.
struct SpeakerTurn: Sendable, Equatable {
    let speakerId: String
    let startTime: TimeInterval
    let endTime: TimeInterval
    let embedding: [Float]?
}

// MARK: - Derived annotations

/// A pause between two utterances, verified against the audio's RMS energy
/// so background noise is not mistaken for silence.
struct SilenceMarker: Codable, Sendable, Equatable, Hashable {
    let duration: TimeInterval
    let startTime: TimeInterval
    let endTime: TimeInterval
    /// 4.0s 이상이면 "긴 침묵".
    let isLongSilence: Bool
}

/// Lightweight speaking-rate metrics. No model involved — pure text/timing math.
struct SpeakingPaceMetrics: Codable, Sendable, Equatable, Hashable {
    /// 공백·구두점을 제외한 글자 수 / 발화 시간(초)
    let syllablesPerSecond: Double
    /// 분당 단어 수
    let wordsPerMinute: Double
    /// 해당 녹음 평균 대비 1.35배 이상 빠른 구간
    let isFastPace: Bool
}

// MARK: - Utterance

/// One speaker-tagged block in the transcript. This is the unit the UI renders,
/// the player seeks to, and the merger rewrites when speakers are swapped/merged.
struct DiarizedUtterance: Identifiable, Codable, Sendable, Equatable, Hashable {
    let id: UUID
    /// 원본 화자 ID (예: "SPEAKER_00")
    var speakerId: String
    /// 화면에 표시되는 이름
    var speakerName: String
    /// 목소리 지문 매칭으로 제안된 이름 (사용자 확정 전)
    var suggestedName: String?
    var text: String
    let startTime: TimeInterval
    var endTime: TimeInterval
    var silenceBefore: SilenceMarker?
    var pace: SpeakingPaceMetrics?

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
        if let numberPart = speakerId.split(separator: "_").last, let index = Int(numberPart) {
            return "화자 \(index + 1)"
        }
        return speakerId
    }

    var duration: TimeInterval { max(endTime - startTime, 0) }
}

// MARK: - Stored document

/// Everything that makes up one finished transcript. Persisted as a single blob
/// on the `Recording` model so the list view never has to touch heavy payloads.
struct TranscriptDocument: Codable, Sendable, Equatable {
    var utterances: [DiarizedUtterance]
    /// 화자별 평균 임베딩 (이름 저장/병합/지문 매칭에 사용)
    var speakerEmbeddings: [String: [Float]]
    /// 화자별 평균 RMS (재생 시 가벼운 볼륨 보정에 사용)
    var speakerLevels: [String: Float]
    var languageCode: String?
    var modelVariant: String
    var processedAt: Date

    init(
        utterances: [DiarizedUtterance] = [],
        speakerEmbeddings: [String: [Float]] = [:],
        speakerLevels: [String: Float] = [:],
        languageCode: String? = nil,
        modelVariant: String = "",
        processedAt: Date = Date()
    ) {
        self.utterances = utterances
        self.speakerEmbeddings = speakerEmbeddings
        self.speakerLevels = speakerLevels
        self.languageCode = languageCode
        self.modelVariant = modelVariant
        self.processedAt = processedAt
    }

    /// Speakers in order of first appearance — keeps the chip row stable.
    var speakerIds: [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        for utterance in utterances where !seen.contains(utterance.speakerId) {
            seen.insert(utterance.speakerId)
            ordered.append(utterance.speakerId)
        }
        return ordered
    }

    func displayName(for speakerId: String) -> String {
        utterances.first(where: { $0.speakerId == speakerId })?.speakerName
            ?? DiarizedUtterance.defaultDisplayName(for: speakerId)
    }

    func talkTime(for speakerId: String) -> TimeInterval {
        utterances.filter { $0.speakerId == speakerId }.reduce(0) { $0 + $1.duration }
    }

    var totalTalkTime: TimeInterval {
        utterances.reduce(0) { $0 + $1.duration }
    }

    /// 화자별 발화 비중(0...1) — 미니멀한 스피커 바에 사용
    func share(for speakerId: String) -> Double {
        let total = totalTalkTime
        guard total > 0 else { return 0 }
        return talkTime(for: speakerId) / total
    }

    var plainText: String {
        utterances.map { "\($0.speakerName) [\(TimeText.clock($0.startTime))] \($0.text)" }
            .joined(separator: "\n")
    }
}

// MARK: - Voiceprint profile

/// 기기 로컬에만 저장되는 목소리 지문. 서버로 나가지 않는다.
struct SpeakerVoiceprintProfile: Identifiable, Codable, Sendable, Equatable {
    let id: UUID
    var name: String
    /// L2 정규화된 평균 임베딩 벡터
    var normalizedEmbedding: [Float]
    var sampleCount: Int
    var updatedAt: Date

    var dimension: Int { normalizedEmbedding.count }
}
