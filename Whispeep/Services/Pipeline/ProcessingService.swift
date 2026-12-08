import Foundation
import FluidAudioCore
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

    private var whisper: WhisperKit?
    private var whisperFolder: URL?
    private var diarizer: DiarizerManager?
    private var diarizerModels: DiarizerModels?

    // MARK: - Public

    func process(
        audioURL: URL,
        languageCode: String?,
        expectedSpeakers: Int?,
        modelManager: ModelManager
    ) async throws -> TranscriptDocument {
        guard !isRunning else { throw PipelineError.busy }
        isRunning = true
        defer { isRunning = false }

        do {
            return try await run(
                audioURL: audioURL,
                languageCode: languageCode,
                expectedSpeakers: expectedSpeakers,
                modelManager: modelManager
            )
        } catch {
            stage = .failed(error.localizedDescription)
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
        // 1. Preprocess
        stage = .preparing
        progress = 0.04

        var prepared = try await offMain {
            try AudioPreprocessor.prepare(inputURL: audioURL)
        }
        defer { try? FileManager.default.removeItem(at: prepared.wavURL) }

        guard !prepared.samples.isEmpty else { throw PipelineError.emptyAudio }
        progress = 0.16

        // 2. Speaker diarization (ANE / CPU), released before Whisper loads.
        stage = .diarizing
        progress = 0.2

        let diarization = try await diarize(
            prepared: prepared,
            expectedSpeakers: expectedSpeakers,
            modelManager: modelManager
        )

        // Diarization is done with the samples; drop them before Whisper loads.
        prepared.samples = []

        let canonical = TranscriptMerger.canonicalize(diarization.turns)
        progress = 0.58

        // 3. Speech to text
        stage = .transcribing
        progress = 0.62

        let segments = try await transcribe(
            wavURL: prepared.wavURL,
            languageCode: languageCode,
            modelManager: modelManager
        )
        progress = 0.88

        // 4. Merge + derive annotations
        stage = .assembling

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
            suggestedNamesBySpeakerId: suggestions
        )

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

        progress = 1.0
        stage = .done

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

        // FluidAudio ignores `numClusters` on this pipeline, so a user-chosen
        // speaker count is enforced by re-clustering the turn embeddings.
        if let expectedSpeakers {
            turns = SpeakerReclusterer.recluster(turns, targetCount: expectedSpeakers)
        }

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
        let whisper = try await ensureWhisper(folder: folder)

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

        let results = try await whisper.transcribe(
            audioPath: wavURL.path,
            audioInputOptions: AudioInputOptions(
                channelMode: .sumChannels(nil),
                audioLoadingMode: .incremental
            ),
            decodeOptions: options
        )

        var segments: [STTSegment] = []
        for result in results {
            for segment in result.segments {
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
            prewarm: false,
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

    var errorDescription: String? {
        switch self {
        case .busy: return "이미 다른 녹음을 분석하고 있습니다."
        case .emptyAudio: return "오디오에서 소리를 찾지 못했습니다."
        case .modelsMissing: return "온디바이스 모델이 준비되지 않았습니다."
        }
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
