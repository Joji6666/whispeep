import AVFoundation
import Foundation

enum AudioPreprocessorError: LocalizedError {
    case formatCreationFailed
    case converterCreationFailed
    case bufferAllocationFailed
    case unsupportedFile
    case tooLong(TimeInterval)

    var errorDescription: String? {
        switch self {
        case .formatCreationFailed:
            return "16kHz 모노 오디오 포맷을 만들 수 없습니다."
        case .converterCreationFailed:
            return "오디오 변환기를 초기화할 수 없습니다."
        case .bufferAllocationFailed:
            return "오디오 버퍼를 할당할 수 없습니다."
        case .unsupportedFile:
            return "이 오디오 파일은 읽을 수 없습니다."
        case .tooLong(let duration):
            return "\(TimeText.summary(duration)) 길이의 오디오는 한 번에 처리할 수 없습니다. 90분 이하로 나눠 주세요."
        }
    }
}

/// 16kHz mono PCM + per-100ms RMS energy.
///
/// The RMS array is reused later to tell real silence apart from room noise,
/// so we never run a second pass over the audio.
struct PreprocessedAudio: Sendable {
    let wavURL: URL
    /// 16kHz mono samples in -1...1. Cleared right after diarization so Whisper
    /// loads into a smaller peak footprint (long files hold hundreds of MB here).
    var samples: [Float]
    let rmsFrameDuration: TimeInterval
    let rmsEnergies: [Float]
    let duration: TimeInterval
}

enum AudioPreprocessor {
    static let targetSampleRate: Double = 16_000
    /// 1600 샘플 = 100ms
    static let rmsWindowSamples = 1_600
    static let maxDuration: TimeInterval = 90 * 60

    /// Converts any readable audio file into the format WhisperKit and FluidAudio expect.
    static func prepare(inputURL: URL) throws -> PreprocessedAudio {
        let file = try AVAudioFile(forReading: inputURL)
        let sourceFormat = file.processingFormat

        guard sourceFormat.sampleRate > 0, sourceFormat.channelCount > 0 else {
            throw AudioPreprocessorError.unsupportedFile
        }

        let duration = Double(file.length) / sourceFormat.sampleRate
        if duration > maxDuration {
            throw AudioPreprocessorError.tooLong(duration)
        }

        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: targetSampleRate,
            channels: 1,
            interleaved: false
        ) else {
            throw AudioPreprocessorError.formatCreationFailed
        }

        guard let converter = AVAudioConverter(from: sourceFormat, to: targetFormat) else {
            throw AudioPreprocessorError.converterCreationFailed
        }
        converter.sampleRateConverterQuality = AVAudioQuality.high.rawValue

        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("whispeep-\(UUID().uuidString)")
            .appendingPathExtension("wav")

        // 16-bit PCM WAV on disk; AVAudioFile converts our float buffers on write.
        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: targetSampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]

        let outputFile = try AVAudioFile(
            forWriting: outputURL,
            settings: outputSettings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )

        let inputCapacity: AVAudioFrameCount = 8_192
        guard let inputBuffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: inputCapacity) else {
            throw AudioPreprocessorError.bufferAllocationFailed
        }

        let ratio = targetSampleRate / sourceFormat.sampleRate
        let outputCapacity = AVAudioFrameCount(Double(inputCapacity) * max(ratio, 0.1)) + 256
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outputCapacity) else {
            throw AudioPreprocessorError.bufferAllocationFailed
        }

        var samples: [Float] = []
        samples.reserveCapacity(Int(duration * targetSampleRate))
        var safety = 0

        while true {
            safety += 1
            if safety > 2_000_000 { break }

            var conversionError: NSError?
            var suppliedInput = false
            var reachedEnd = false

            let status = converter.convert(to: outputBuffer, error: &conversionError) { _, inputStatus in
                if suppliedInput {
                    inputStatus.pointee = .noDataNow
                    return nil
                }
                suppliedInput = true

                if file.framePosition >= file.length {
                    inputStatus.pointee = .endOfStream
                    reachedEnd = true
                    return nil
                }

                do {
                    try file.read(into: inputBuffer, frameCount: inputCapacity)
                } catch {
                    inputStatus.pointee = .endOfStream
                    reachedEnd = true
                    return nil
                }

                if inputBuffer.frameLength == 0 {
                    inputStatus.pointee = .endOfStream
                    reachedEnd = true
                    return nil
                }

                inputStatus.pointee = .haveData
                return inputBuffer
            }

            if status == .error {
                try? FileManager.default.removeItem(at: outputURL)
                throw conversionError ?? AudioPreprocessorError.unsupportedFile
            }

            if outputBuffer.frameLength > 0, let channel = outputBuffer.floatChannelData?[0] {
                try outputFile.write(from: outputBuffer)
                let count = Int(outputBuffer.frameLength)
                samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: count))
            }

            if reachedEnd || status == .endOfStream {
                break
            }
            if status == .haveData && outputBuffer.frameLength == 0 {
                break
            }
        }

        let rmsEnergies = computeRMS(samples: samples)
        let actualDuration = Double(samples.count) / targetSampleRate

        return PreprocessedAudio(
            wavURL: outputURL,
            samples: samples,
            rmsFrameDuration: Double(rmsWindowSamples) / targetSampleRate,
            rmsEnergies: rmsEnergies,
            duration: actualDuration
        )
    }

    /// 100ms 프레임 단위 RMS. 침묵 판별 임계값(0.015)과 비교하는 데 사용한다.
    static func computeRMS(samples: [Float]) -> [Float] {
        guard !samples.isEmpty else { return [] }
        var energies: [Float] = []
        energies.reserveCapacity(samples.count / rmsWindowSamples + 1)

        var index = 0
        while index < samples.count {
            let end = min(index + rmsWindowSamples, samples.count)
            var sumSquares: Float = 0
            for i in index..<end {
                sumSquares += samples[i] * samples[i]
            }
            let count = Float(end - index)
            energies.append(count > 0 ? sqrt(sumSquares / count) : 0)
            index = end
        }
        return energies
    }
}
