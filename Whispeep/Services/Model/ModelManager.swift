import Foundation
import WhisperKit
import FluidAudioCore

/// Owns the two on-device model packs (Whisper + pyannote/WeSpeaker) and
/// downloads them once. Everything is stored in Application Support so the
/// app works fully offline afterwards.
@MainActor
final class ModelManager: ObservableObject {
    enum Status: Equatable {
        case checking
        case missing
        case downloading(fraction: Double, detail: String)
        case ready
        case failed(String)

        var isReady: Bool { self == .ready }
        var isBusy: Bool {
            if case .downloading = self { return true }
            return self == .checking
        }
    }

    /// WhisperKit CoreML variant used for transcription (ANE friendly turbo build).
    static let whisperVariant = "openai_whisper-large-v3-v20240930_turbo_632MB"
    static let whisperDisplayName = "Whisper large-v3 turbo"
    static let whisperApproxSize = "약 632MB"

    static let diarizerDisplayName = "pyannote community-1 + WeSpeaker"
    static let diarizerApproxSize = "약 40MB"

    @Published private(set) var whisperStatus: Status = .checking
    @Published private(set) var diarizerStatus: Status = .checking

    let root: URL
    var whisperRoot: URL { root.appendingPathComponent("whisper", isDirectory: true) }
    var diarizerRoot: URL { root.appendingPathComponent("diarizer", isDirectory: true) }

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        root = base.appendingPathComponent("WhispeepModels", isDirectory: true)
        try? FileManager.default.createDirectory(at: whisperRoot, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: diarizerRoot, withIntermediateDirectories: true)
    }

    var isReady: Bool { whisperStatus.isReady && diarizerStatus.isReady }
    var isBusy: Bool { whisperStatus.isBusy || diarizerStatus.isBusy }

    // MARK: - Detection

    func refresh() {
        whisperStatus = locateWhisperModelFolder() != nil ? .ready : .missing
        diarizerStatus = locateDiarizerModels() ? .ready : .missing
    }

    /// WhisperKit's downloaded folder is the one holding AudioEncoder.mlmodelc.
    /// Only returned when every bundle inside is complete — an interrupted download
    /// leaves a folder that Core ML refuses to load, so we treat it as missing and
    /// let the UI offer a repair.
    func locateWhisperModelFolder() -> URL? {
        let candidate = findDirectory(named: "AudioEncoder.mlmodelc", under: whisperRoot)
            ?? findDirectory(named: "AudioEncoder.mlmodelc", under: root)
        guard let candidate, isCompleteWhisperBundle(candidate) else { return nil }
        return candidate
    }

    /// A Core ML bundle is only loadable when its compiled payload is present.
    private func isCompleteWhisperBundle(_ folder: URL) -> Bool {
        let required = ["MelSpectrogram", "AudioEncoder", "TextDecoder"]
        for name in required {
            let bundle = folder.appendingPathComponent("\(name).mlmodelc")
            guard FileManager.default.fileExists(atPath: bundle.path) else { return false }
            guard isCompleteModelBundle(bundle) else { return false }
        }
        return true
    }

    private func isCompleteModelBundle(_ bundle: URL) -> Bool {
        let coremlData = bundle.appendingPathComponent("coremldata.bin")
        let weights = bundle.appendingPathComponent("weights/weight.bin")
        let mil = bundle.appendingPathComponent("model.mil")
        let hasCoreMLData = FileManager.default.fileExists(atPath: coremlData.path)
        let hasPayload = FileManager.default.fileExists(atPath: weights.path)
            || FileManager.default.fileExists(atPath: mil.path)
        return hasCoreMLData && hasPayload
    }

    private func locateDiarizerModels() -> Bool {
        guard let segmentation = findDirectory(named: "pyannote_segmentation.mlmodelc", under: root),
              let embedding = findDirectory(named: "wespeaker_v2.mlmodelc", under: root) else {
            return false
        }
        return isCompleteModelBundle(segmentation.appendingPathComponent("pyannote_segmentation.mlmodelc"))
            && isCompleteModelBundle(embedding.appendingPathComponent("wespeaker_v2.mlmodelc"))
    }

    private func findDirectory(named name: String, under base: URL) -> URL? {
        guard let enumerator = FileManager.default.enumerator(
            at: base,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }

        for case let url as URL in enumerator where url.lastPathComponent == name {
            return url.deletingLastPathComponent()
        }
        return nil
    }

    // MARK: - Download

    func downloadAll() async {
        if !whisperStatus.isReady { await downloadWhisper() }
        if !diarizerStatus.isReady { await downloadDiarizer() }
    }

    func downloadWhisper() async {
        guard !whisperStatus.isBusy else { return }
        whisperStatus = .downloading(fraction: 0, detail: "Whisper 모델 준비 중")

        // A half-finished bundle confuses the hub cache (it thinks the files are
        // already there), so clear it before retrying.
        if locateWhisperModelFolder() == nil {
            try? FileManager.default.removeItem(at: whisperRoot)
            try? FileManager.default.createDirectory(at: whisperRoot, withIntermediateDirectories: true)
        }

        do {
            _ = try await WhisperKit.download(
                variant: Self.whisperVariant,
                downloadBase: whisperRoot,
                progressCallback: { [weak self] progress in
                    let fraction = progress.fractionCompleted
                    Task { @MainActor in self?.updateWhisperProgress(fraction) }
                }
            )
            whisperStatus = locateWhisperModelFolder() != nil
                ? .ready
                : .failed("모델 파일이 불완전합니다. 다시 내려받아 주세요.")
        } catch {
            whisperStatus = .failed(error.localizedDescription)
        }
    }

    func downloadDiarizer() async {
        guard !diarizerStatus.isBusy else { return }
        diarizerStatus = .downloading(fraction: 0, detail: "화자 분리 모델 준비 중")

        do {
            _ = try await DiarizerModels.download(
                to: diarizerRoot,
                configuration: nil,
                progressHandler: { [weak self] progress in
                    let fraction = progress.fractionCompleted
                    Task { @MainActor in self?.updateDiarizerProgress(fraction) }
                }
            )
            diarizerStatus = locateDiarizerModels() ? .ready : .failed("모델 파일을 찾을 수 없습니다.")
        } catch {
            diarizerStatus = .failed(error.localizedDescription)
        }
    }

    private func updateWhisperProgress(_ fraction: Double) {
        guard case .downloading = whisperStatus else { return }
        whisperStatus = .downloading(
            fraction: min(max(fraction, 0), 1),
            detail: "Whisper 모델 내려받는 중"
        )
    }

    private func updateDiarizerProgress(_ fraction: Double) {
        guard case .downloading = diarizerStatus else { return }
        diarizerStatus = .downloading(
            fraction: min(max(fraction, 0), 1),
            detail: "화자 분리 모델 내려받는 중"
        )
    }

    // MARK: - Maintenance

    func deleteModels() {
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.createDirectory(at: whisperRoot, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: diarizerRoot, withIntermediateDirectories: true)
        refresh()
    }

    func diskUsage() -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.fileSizeKey]
        ) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            total += Int64(size)
        }
        return total
    }
}
