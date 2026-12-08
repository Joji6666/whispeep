import Foundation
import SwiftData

enum RecordingStatus: String, Codable, Sendable {
    case processing
    case ready
    case failed

    var label: String {
        switch self {
        case .processing: return "분석 중"
        case .ready: return "완료"
        case .failed: return "실패"
        }
    }
}

/// One recording: the audio file on disk plus its finished transcript blob.
@Model
final class Recording {
    @Attribute(.unique) var id: UUID
    var title: String
    var createdAt: Date
    var duration: TimeInterval
    /// Application Support/Recordings 안의 파일 이름
    var audioFileName: String
    var statusRaw: String
    var transcriptData: Data?
    var errorMessage: String?
    var speakerCount: Int
    var snippet: String
    var languageLabel: String?

    init(
        id: UUID = UUID(),
        title: String,
        createdAt: Date = Date(),
        duration: TimeInterval = 0,
        audioFileName: String,
        status: RecordingStatus = .processing,
        speakerCount: Int = 0,
        snippet: String = "",
        languageLabel: String? = nil
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.duration = duration
        self.audioFileName = audioFileName
        self.statusRaw = status.rawValue
        self.transcriptData = nil
        self.errorMessage = nil
        self.speakerCount = speakerCount
        self.snippet = snippet
        self.languageLabel = languageLabel
    }

    var status: RecordingStatus {
        get { RecordingStatus(rawValue: statusRaw) ?? .ready }
        set { statusRaw = newValue.rawValue }
    }

    var document: TranscriptDocument? {
        get {
            guard let transcriptData else { return nil }
            return try? JSONDecoder().decode(TranscriptDocument.self, from: transcriptData)
        }
        set {
            transcriptData = newValue.flatMap { try? JSONEncoder().encode($0) }
            guard let newValue else { return }
            speakerCount = newValue.speakerIds.count
            snippet = newValue.utterances.first?.text ?? ""
            languageLabel = newValue.languageCode.map { LanguageOption.label(for: $0) }
        }
    }

    var audioURL: URL {
        RecordingStorage.audioDirectory.appendingPathComponent(audioFileName)
    }
}

enum RecordingStorage {
    static var audioDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Recordings", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    static func newAudioFileName(ext: String = "m4a") -> String {
        "\(UUID().uuidString).\(ext)"
    }

    static func deleteAudio(named name: String) {
        try? FileManager.default.removeItem(at: audioDirectory.appendingPathComponent(name))
    }
}

// MARK: - Language options

struct LanguageOption: Identifiable, Hashable {
    let code: String
    let name: String

    var id: String { code }

    /// Whisper가 언어를 자동 감지하도록 둘 때 사용하는 값.
    static let auto = LanguageOption(code: "auto", name: "자동 감지")

    static let all: [LanguageOption] = [
        .auto,
        LanguageOption(code: "ko", name: "한국어"),
        LanguageOption(code: "en", name: "English"),
        LanguageOption(code: "ja", name: "日本語"),
        LanguageOption(code: "zh", name: "中文"),
        LanguageOption(code: "es", name: "Español"),
        LanguageOption(code: "fr", name: "Français"),
        LanguageOption(code: "de", name: "Deutsch"),
    ]

    static func label(for code: String) -> String {
        all.first(where: { $0.code == code })?.name ?? code.uppercased()
    }

    var whisperCode: String? {
        code == "auto" ? nil : code
    }
}
