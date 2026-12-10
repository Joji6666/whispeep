import Foundation
import FluidAudioCore
import os
import WhisperKit

enum ProcessingStage: Equatable {
    case idle
    case preparing
    case diarizing
    case transcribing
    case assembling
    case done
    case failed(String)

    var title: String {
        switch self {
        case .idle: return "대기 중"
        case .preparing: return "오디오 정리 중"
        case .diarizing: return "목소리 구분 중"
        case .transcribing: return "받아쓰기 중"
        case .assembling: return "정리 중"
        case .done: return "완료"
        case .failed: return "실패"
        }
    }

    var detail: String {
        switch self {
        case .idle: return ""
        case .preparing: return "16kHz 모노로 변환하고 음량을 재는 중"
        case .diarizing: return "누가 언제 말했는지 찾는 중"
        case .transcribing: return "기기 안에서 문장을 받아쓰는 중"
        case .assembling: return "침묵과 말속도를 계산하는 중"
        case .done: return ""
        case .failed(let message): return message
        }
    }

    var isActive: Bool {
        switch self {
        case .preparing, .diarizing, .transcribing, .assembling: return true
        default: return false
        }
    }

    /// 잠금화면 카드용 짧은 이름. 카드에서는 "분석 중 · 받아쓰기"처럼 붙으므로
    /// `title`의 "~ 중"을 떼고 쓴다.
    var shortTitle: String {
        switch self {
        case .idle: return "대기"
        case .preparing: return "준비"
        case .diarizing: return "목소리 구분"
        case .transcribing: return "받아쓰기"
        case .assembling: return "정리"
        case .done: return "완료"
        case .failed: return "실패"
        }
    }
}

/// Runs the whole on-device pipeline: preprocess → diarize → transcribe → merge.
///
/// Diarization and transcription run **sequentially** and models are released in
/// between, so peak memory stays at one model instead of two (the TDD's memory
/// strategy). Whisper stays warm afterwards so repeat jobs start instantly.
@MainActor
final class ProcessingService: ObservableObject {
    @Published private(set) var stage: ProcessingStage = .idle
    @Published private(set) var progress: Double = 0
    @Published private(set) var isRunning = false
    /// When the current stage began. The transcription stage has no trustworthy
    /// progress signal (WhisperKit resets its counters per chunk), so the card
    /// shows a running clock for it instead of a frozen percentage.
    @Published private(set) var stageStartedAt = Date()

    private var whisper: WhisperKit?
    private var whisperFolder: URL?
    private var diarizer: DiarizerManager?
    private var diarizerModels: DiarizerModels?

    /// 단계가 바뀔 때마다 알린다. 잠금화면 카드가 이걸 받아 문구를 갱신한다.
    /// `ProcessingService`가 ActivityKit을 직접 알지 않게 하려고 클로저로 둔다.
    var onStageChange: ((ProcessingStage) -> Void)?

    /// Stage changes always restamp the clock, so the UI can never show a timer
    /// left over from the previous stage.
    private func setStage(_ newStage: ProcessingStage) {
        stage = newStage
        stageStartedAt = Date()
        onStageChange?(newStage)
    }

    // MARK: - Public

    func process(
        audioURL: URL,
        languageCode: String?,
        expectedSpeakers: Int?,
        modelManager: ModelManager
    ) async throws -> TranscriptDocument {
        guard !isRunning else { throw PipelineError.busy }
        isRunning = true

        // 분석이 도는 동안 오디오 세션을 살려둔다. 이게 없으면 화면을 잠그는 순간
        // 앱이 서스펜드되고, 모델 로드(콜드 172초)가 그 자리에서 멈춘다.
        BackgroundKeepAlive.shared.begin("분석")

        defer {
            isRunning = false
            BackgroundKeepAlive.shared.end("분석")
        }

        do {
            return try await run(
                audioURL: audioURL,
                languageCode: languageCode,
                expectedSpeakers: expectedSpeakers,
                modelManager: modelManager
            )
        } catch {
            setStage(.failed(error.localizedDescription))
            progress = 0
            throw error
        }
    }

    func unload() {
        whisper = nil
        whisperFolder = nil
        diarizer = nil
        diarizerModels = nil
        stage = .idle
        progress = 0
    }

    // MARK: - Pipeline

    private func run(
        audioURL: URL,
        languageCode: String?,
        expectedSpeakers: Int?,
        modelManager: ModelManager
    ) async throws -> TranscriptDocument {
        // Core ML writes a specialized copy of the model to disk the first time it
        // loads. With no space left that compile fails and iOS kills the process
        // with SIGKILL — no error, no crash report, the app just vanishes at the
        // 62% mark. Verified on an iPhone 17 with ~7MB free.
        try ensureDiskSpace()

        let clock = StageClock()

        // 1. Preprocess
        setStage(.preparing)
        progress = 0.04

        var prepared = try await offMain {
            try AudioPreprocessor.prepare(inputURL: audioURL)
        }
        defer { try? FileManager.default.removeItem(at: prepared.wavURL) }
        clock.mark("전처리", duration: prepared.duration)

        guard !prepared.samples.isEmpty else { throw PipelineError.emptyAudio }
        progress = 0.16

        // Whisper hallucinates text on silence ("Thank you.", "[Music]" …), and the
        // incremental loader zero-pads the last 30s window, so a silent file can
        // even come back with timestamps past its own length. If nothing in the
        // file ever crossed the audible line, say so instead of transcribing.
        let peak = prepared.rmsEnergies.max() ?? 0
        guard peak >= TranscriptMerger.silenceRMSThreshold else {
            throw PipelineError.noSpeech
        }

        // 2. Speaker diarization (ANE / CPU), released before Whisper loads.
        setStage(.diarizing)
        progress = 0.2

        let diarization = try await diarize(
            prepared: prepared,
            expectedSpeakers: expectedSpeakers,
            modelManager: modelManager
        )

        clock.mark("화자 분리")

        // Diarization is done with the samples; drop them before Whisper loads.
        prepared.samples = []

        let canonical = TranscriptMerger.canonicalize(diarization.turns)
        progress = 0.58

        // 3. Speech to text
        setStage(.transcribing)
        progress = 0.62

        let segments = try await transcribe(
            wavURL: prepared.wavURL,
            languageCode: languageCode,
            modelManager: modelManager
        )
        clock.mark("받아쓰기")
        progress = 0.88

        // 4. Merge + derive annotations
        setStage(.assembling)

        var suggestions: [String: String] = [:]
        for (speakerId, embedding) in canonical.embeddings {
            if let name = VoiceprintBridge.shared.suggestName(for: embedding) {
                suggestions[speakerId] = name
            }
        }

        var utterances = TranscriptMerger.merge(
            sttSegments: segments,
            speakerTurns: canonical.turns,
            rmsEnergies: prepared.rmsEnergies,
            rmsFrameDuration: prepared.rmsFrameDuration,
            suggestedNamesBySpeakerId: suggestions,
            audioDuration: prepared.duration
        )

        // Silence, or audio Whisper cannot read, yields no text at all. Without
        // this the run "succeeds" with zero utterances: the recording is marked
        // ready and the user is left staring at a blank transcript.
        guard !utterances.isEmpty else { throw PipelineError.noSpeech }

        // Keep only speakers that actually produced text.
        let activeSpeakers = Set(utterances.map(\.speakerId))
        var embeddings = canonical.embeddings.filter { activeSpeakers.contains($0.key) }
        embeddings = embeddings.mapValues { VoiceprintStore.l2Normalize($0) }

        let levels = TranscriptMerger.speakerLevels(
            utterances: utterances,
            rmsEnergies: prepared.rmsEnergies,
            frameDuration: prepared.rmsFrameDuration
        )

        // Re-key speakers so labels read 화자 1, 화자 2 … without gaps.
        let rekeyed = rekey(utterances: utterances, embeddings: embeddings, levels: levels)
        utterances = rekeyed.utterances
        embeddings = rekeyed.embeddings

        clock.mark("병합·정리")

        progress = 1.0
        setStage(.done)

        return TranscriptDocument(
            utterances: utterances,
            speakerEmbeddings: embeddings,
            speakerLevels: rekeyed.levels,
            languageCode: languageCode,
            modelVariant: ModelManager.whisperVariant,
            processedAt: Date()
        )
    }

    // MARK: - Diarization

    private struct DiarizationOutput {
        let turns: [SpeakerTurn]
    }

    private func diarize(
        prepared: PreprocessedAudio,
        expectedSpeakers: Int?,
        modelManager: ModelManager
    ) async throws -> DiarizationOutput {
        let manager = try await ensureDiarizer(modelManager: modelManager)
        let samples = prepared.samples

        let result = try await offMain { [weak self] in
            try manager.performCompleteDiarization(
                samples,
                sampleRate: Int(AudioPreprocessor.targetSampleRate),
                progressHandler: { fraction in
                    Task { @MainActor in
                        self?.progress = 0.2 + (0.34 * min(max(fraction, 0), 1))
                    }
                }
            )
        }

        var turns: [SpeakerTurn] = []
        turns.reserveCapacity(result.segments.count)
        for segment in result.segments {
            turns.append(
                SpeakerTurn(
                    speakerId: segment.speakerId,
                    startTime: TimeInterval(segment.startTimeSeconds),
                    endTime: TimeInterval(segment.endTimeSeconds),
                    embedding: segment.embedding.isEmpty ? nil : segment.embedding
                )
            )
        }

        // A silent file yields no turns — fall back to a single speaker so the
        // transcript still renders instead of failing outright.
        if turns.isEmpty {
            turns = [SpeakerTurn(speakerId: "SPEAKER_00", startTime: 0, endTime: prepared.duration, embedding: nil)]
        }

        // FluidAudio's greedy clustering only ever *adds* speakers, so the raw
        // turns over-segment: one short turn landing past the distance threshold
        // stays a separate 화자 forever. Merge globally first, then honour a
        // user-chosen count on the cleaned-up clusters.
        turns = SpeakerRefiner.refine(
            turns,
            targetCount: expectedSpeakers,
            rmsEnergies: prepared.rmsEnergies,
            frameDuration: prepared.rmsFrameDuration
        )

        // Free the heavy models right away; Whisper needs the memory more.
        self.diarizer = nil
        self.diarizerModels = nil

        return DiarizationOutput(turns: turns)
    }

    private func ensureDiarizer(modelManager: ModelManager) async throws -> DiarizerManager {
        if let diarizer { return diarizer }

        let models = try await DiarizerModels.load(
            from: modelManager.diarizerRoot,
            configuration: nil,
            progressHandler: nil
        )
        let manager = DiarizerManager(
            config: DiarizerConfig(
                // DiarizerManager turns this into a cosine-DISTANCE threshold of
                // `clusteringThreshold * 1.2` for "same speaker?" decisions, so a
                // lower value separates more speakers. 0.65 (→ 0.78) splits real
                // meeting audio well; FluidAudio's 0.7 default (→ 0.84) collapses
                // quieter or similar voices into one cluster.
                clusteringThreshold: 0.65,
                minSpeechDuration: 0.6,
                minSilenceGap: 0.4
            )
        )
        manager.initialize(models: models)
        diarizerModels = models
        diarizer = manager
        return manager
    }

    // MARK: - Transcription

    private func transcribe(
        wavURL: URL,
        languageCode: String?,
        modelManager: ModelManager
    ) async throws -> [STTSegment] {
        guard let folder = modelManager.locateWhisperModelFolder() else {
            throw PipelineError.modelsMissing
        }
        #if DEBUG
        // 모델 로드(specialize)와 디코딩을 나눠 찍는다. 이 둘은 실패 방식이 다르다 —
        // 로드에서 죽으면 캐시/디스크/ANE 문제, 디코딩에서 죽으면 메모리다.
        DebugLog.write("whisper: 로드 시작 \(memoryLine())")
        #endif
        let whisper = try await ensureWhisper(folder: folder)
        #if DEBUG
        DebugLog.write("whisper: 로드 완료 \(memoryLine())")
        #endif

        let options = DecodingOptions(
            task: .transcribe,
            language: languageCode,
            temperature: 0,
            temperatureFallbackCount: 3,
            usePrefillPrompt: true,
            detectLanguage: languageCode == nil,
            skipSpecialTokens: true,
            withoutTimestamps: false,
            wordTimestamps: true,
            concurrentWorkerCount: 1,
            chunkingStrategy: nil
        )

        #if DEBUG
        DebugLog.write("whisper: 디코딩 시작 \(memoryLine())")
        #endif
        let results = try await whisper.transcribe(
            audioPath: wavURL.path,
            audioInputOptions: AudioInputOptions(
                channelMode: .sumChannels(nil),
                audioLoadingMode: .incremental
            ),
            decodeOptions: options
        )

        var segments: [STTSegment] = []
        for result in results {            for segment in result.segments {
                let words: [STTWord] = (segment.words ?? []).compactMap { timing in
                    let trimmed = timing.word.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return nil }
                    return STTWord(
                        text: timing.word,
                        startTime: TimeInterval(timing.start),
                        endTime: TimeInterval(timing.end)
                    )
                }
                segments.append(
                    STTSegment(
                        text: segment.text,
                        startTime: TimeInterval(segment.start),
                        endTime: TimeInterval(segment.end),
                        words: words
                    )
                )
            }
        }
        return segments
    }

    private func ensureWhisper(folder: URL) async throws -> WhisperKit {
        if let whisper, whisperFolder == folder { return whisper }

        let config = WhisperKitConfig(
            modelFolder: folder.path,
            computeOptions: ModelComputeOptions(
                audioEncoderCompute: .cpuAndNeuralEngine,
                textDecoderCompute: .cpuAndNeuralEngine
            ),
            verbose: false,
            logLevel: .error,
            // Core ML specializes a model the first time it is loaded, and the
            // peak for that pass is *higher* than the weights themselves. Loading
            // MelSpectrogram + AudioEncoder + TextDecoder in one go (prewarm:
            // false) stacks all three plus their compile buffers. Prewarm loads one
            // bundle at a time and releases it before the next, trading a second
            // load for a much lower peak. The 62% kill turned out to be disk space
            // (see ensureDiskSpace), but the headroom is worth keeping on older
            // phones. See Docs/TROUBLESHOOTING.md.
            prewarm: true,
            load: true,
            download: false
        )
        let instance = try await WhisperKit(config)
        whisper = instance
        whisperFolder = folder
        return instance
    }

    // MARK: - Speaker re-keying

    private func rekey(
        utterances: [DiarizedUtterance],
        embeddings: [String: [Float]],
        levels: [String: Float]
    ) -> (utterances: [DiarizedUtterance], embeddings: [String: [Float]], levels: [String: Float]) {
        var order: [String] = []
        for utterance in utterances where !order.contains(utterance.speakerId) {
            order.append(utterance.speakerId)
        }

        var mapping: [String: String] = [:]
        var names: [String: String] = [:]
        for (index, speakerId) in order.enumerated() {
            let newId = String(format: "SPEAKER_%02d", index)
            mapping[speakerId] = newId
            let existingName = utterances.first(where: { $0.speakerId == speakerId })?.speakerName
            names[newId] = existingName ?? DiarizedUtterance.defaultDisplayName(for: newId)
        }

        let remapped = TranscriptMerger.remap(utterances: utterances, mapping: mapping, names: names)
        var newEmbeddings: [String: [Float]] = [:]
        for (oldId, vector) in embeddings {
            if let newId = mapping[oldId] { newEmbeddings[newId] = vector }
        }
        var newLevels: [String: Float] = [:]
        for (oldId, level) in levels {
            if let newId = mapping[oldId] { newLevels[newId] = level }
        }
        return (remapped, newEmbeddings, newLevels)
    }

    // MARK: - Disk space

    #if DEBUG
    /// 남은 메모리 예산. 0에 가까워지면 다음 큰 할당에서 jetsam이 프로세스를 죽인다.
    /// SIGKILL은 흔적을 남기지 않으므로, 죽기 직전 숫자를 미리 남겨 두는 수밖에 없다.
    private func memoryLine() -> String {
        let available = os_proc_available_memory()
        guard available > 0 else { return "메모리 여유 ?" }
        return "메모리 여유 \(available / 1_000_000)MB"
    }
    #endif

    /// Free bytes required before a run. Covers the Core ML specialization cache
    /// for the 632MB Whisper bundle plus the 16kHz WAV and slack.
    static let requiredFreeBytes: Int64 = 1_000_000_000

    /// Refuses to start when the device is nearly full, so the user gets a message
    /// instead of a silent SIGKILL during the model load.
    private func ensureDiskSpace() throws {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        let keys: Set<URLResourceKey> = [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
        ]
        guard let values = try? url.resourceValues(forKeys: keys) else { return }

        // `forImportantUsage` counts space iOS would *purge* to satisfy a request it
        // deems important. Core ML's cache writes are not important usage, so that
        // number over-reports and is exactly how a run got past this guard and then
        // died at 5 minutes with SIGKILL and no crash log. The plain figure is what
        // new writes can actually use, so that is the one we gate on; the inflated
        // one is kept only for diagnostics.
        let plain = values.volumeAvailableCapacity.map(Int64.init)
        let important = values.volumeAvailableCapacityForImportantUsage

        #if DEBUG
        let spaceLine = String(
            format: "space: 가용 %@MB (important %@MB)",
            plain.map { String($0 / 1_000_000) } ?? "?",
            important.map { String($0 / 1_000_000) } ?? "?"
        )
        FileHandle.standardError.write(Data((spaceLine + "\n").utf8))
        DebugLog.write(spaceLine)
        #endif

        guard let available = plain ?? important else { return }
        guard available >= Self.requiredFreeBytes else {
            #if DEBUG
            // 테스트용 탈출구. 1GB라는 숫자는 실측이 아니라 추정이었다. 실제로 얼마가
            // 필요한지 재려면 가드를 일부러 통과시켜야 하고, 그건 DEBUG에서만 한다.
            if ProcessInfo.processInfo.arguments.contains("-whispeep.allow-low-space") {
                DebugLog.write("space: 가드 무시하고 진행 (가용 \(available / 1_000_000)MB)")
                return
            }
            #endif
            throw PipelineError.notEnoughSpace(available: available)
        }
    }

    // MARK: - Off-main helper

    /// Runs blocking work off the main actor without starving the cooperative pool.
    private func offMain<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    continuation.resume(returning: try work())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}

enum PipelineError: LocalizedError {
    case busy
    case emptyAudio
    case modelsMissing
    case noSpeech
    case notEnoughSpace(available: Int64)

    var errorDescription: String? {
        switch self {
        case .busy: return "이미 다른 녹음을 분석하고 있습니다."
        case .emptyAudio: return "오디오에서 소리를 찾지 못했습니다."
        case .modelsMissing: return "온디바이스 모델이 준비되지 않았습니다."
        case .noSpeech: return "말소리를 찾지 못했습니다. 무음이거나 인식할 수 없는 오디오예요. 마이크 가까이에서 다시 녹음해 주세요."
        case .notEnoughSpace(let available):
            let free = max(available, 0) / 1_000_000
            return "저장 공간이 부족합니다. 분석하려면 약 1GB가 필요하고 지금은 \(free)MB 남아 있습니다. 사진이나 동영상을 정리한 뒤 다시 시도해 주세요."
        }
    }
}

/// Per-stage wall time, printed when `-whispeep.debug-timing` is passed.
///
/// "화자 구분이 너무 느리다"는 신고는 어느 단계가 느린지를 알려주지 않는다. 분리
/// (13MB 모델)인지 받아쓰기(632MB)인지에 따라 고치는 방법이 완전히 다르므로,
/// 실제 녹음에서 먼저 재고 나서 손댄다. 측정 없이 순서를 바꾸면 엉뚱한 단계를
/// 최적화하게 된다.
///
/// ```bash
/// xcrun simctl launch --console-pty booted com.whispeep.app -whispeep.debug-timing
/// ```
private final class StageClock {
    private let started = Date()
    private var last = Date()

    func mark(_ label: String, duration: TimeInterval? = nil) {
        #if DEBUG
        guard ProcessInfo.processInfo.arguments.contains("-whispeep.debug-timing") else { return }
        let now = Date()
        let stage = now.timeIntervalSince(last)
        last = now

        var line = String(
            format: "timing: %@ %.1fs (누적 %.1fs)",
            label, stage, now.timeIntervalSince(started)
        )
        // 오디오 길이를 알면 배속으로도 보여준다 — 1시간 회의가 5분이면 12배속.
        if let duration, duration > 0, stage > 0 {
            line += String(format: " · %.1f배속", duration / stage)
        }
        FileHandle.standardError.write(Data((line + "\n").utf8))
        DebugLog.write(line)
        #endif
    }
}

/// Lets the (non-isolated) pipeline read the voiceprint book from the main actor.
@MainActor
final class VoiceprintBridge {
    static let shared = VoiceprintBridge()
    weak var store: VoiceprintStore?

    func suggestName(for embedding: [Float]?) -> String? {
        let enabled = UserDefaults.standard.object(forKey: "whispeep.voiceprintEnabled") as? Bool ?? true
        guard enabled else { return nil }
        return store?.suggestName(for: embedding)
    }
}
