import AVFoundation
import Foundation
import Observation

/// Records to AAC/m4a while publishing a rolling level meter for the waveform.
@MainActor
final class AudioRecorder: NSObject, ObservableObject {
    @Published private(set) var isRecording = false
    @Published private(set) var isPaused = false
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var levels: [Float] = Array(repeating: 0, count: 44)
    @Published private(set) var permissionDenied = false
    /// Loudest dBFS seen since `start()`. The pipeline calls a file silent when its
    /// RMS never reaches 0.015 (≈ -36 dBFS), so this is the same line, measured at
    /// the microphone instead of after conversion.
    @Published private(set) var loudestPower: Float = -160

    /// -36 dBFS ≈ RMS 0.015, the threshold `TranscriptMerger` uses for silence.
    static let audiblePowerThreshold: Float = -36

    private var recorder: AVAudioRecorder?
    private var meterTimer: Timer?
    private var accumulated: TimeInterval = 0
    private var segmentStartedAt: Date?
    private(set) var outputURL: URL?

    /// 44 bars, newest at the right edge.
    func pushLevel(_ value: Float) {
        var next = levels
        next.removeFirst()
        next.append(value)
        levels = next
    }

    func requestPermission() async -> Bool {
        let granted = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            AVAudioApplication.requestRecordPermission { allowed in
                continuation.resume(returning: allowed)
            }
        }
        permissionDenied = !granted
        return granted
    }

    func start() async throws {
        if !(await requestPermission()) {
            throw RecorderError.permissionDenied
        }

        let session = AVAudioSession.sharedInstance()
        try session.setCategory(
            .playAndRecord,
            mode: .spokenAudio,
            options: [.defaultToSpeaker, .allowBluetoothHFP]
        )
        try session.setActive(true, options: [])

        let fileName = RecordingStorage.newAudioFileName()
        let url = RecordingStorage.audioDirectory.appendingPathComponent(fileName)

        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
            AVEncoderBitRateKey: 96_000,
        ]

        let recorder = try AVAudioRecorder(url: url, settings: settings)
        recorder.isMeteringEnabled = true
        recorder.prepareToRecord()
        guard recorder.record() else {
            throw RecorderError.couldNotStart
        }

        self.recorder = recorder
        outputURL = url
        accumulated = 0
        elapsed = 0
        segmentStartedAt = Date()
        isRecording = true
        isPaused = false
        levels = Array(repeating: 0, count: 44)
        loudestPower = -160
        startMetering()
    }

    func pause() {
        guard isRecording, !isPaused, let recorder else { return }
        recorder.pause()
        accumulated += Date().timeIntervalSince(segmentStartedAt ?? Date())
        segmentStartedAt = nil
        isPaused = true
        stopMetering()
    }

    func resume() {
        guard isRecording, isPaused, let recorder else { return }
        recorder.record()
        segmentStartedAt = Date()
        isPaused = false
        startMetering()
    }

    /// Stops and returns (fileURL, duration). Returns nil if nothing was captured.
    func stop() -> (url: URL, duration: TimeInterval)? {
        guard let recorder, let url = outputURL else {
            reset()
            return nil
        }
        let total = currentElapsed
        recorder.stop()
        stopMetering()
        reset()
        guard total > 0.4 else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return (url, total)
    }

    func cancel() {
        guard let recorder, let url = outputURL else {
            reset()
            return
        }
        recorder.stop()
        stopMetering()
        try? FileManager.default.removeItem(at: url)
        reset()
    }

    private var currentElapsed: TimeInterval {
        if let started = segmentStartedAt, isRecording, !isPaused {
            return accumulated + Date().timeIntervalSince(started)
        }
        return accumulated
    }

    private func reset() {
        recorder = nil
        loudestPower = -160
        outputURL = nil
        isRecording = false
        isPaused = false
        accumulated = 0
        segmentStartedAt = nil
        elapsed = 0
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    private func startMetering() {
        stopMetering()
        let timer = Timer(timeInterval: 1.0 / 16.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        meterTimer = timer
    }

    private func stopMetering() {
        meterTimer?.invalidate()
        meterTimer = nil
    }

    private func tick() {
        guard let recorder, isRecording, !isPaused else { return }
        recorder.updateMeters()
        elapsed = currentElapsed

        // averagePower is dBFS in -160...0. Map to 0...1 with a gentle curve.
        let db = recorder.averagePower(forChannel: 0)
        loudestPower = max(loudestPower, db)
        let clamped = max(db, -58)
        let normalized = pow(10.0, clamped / 42.0)
        pushLevel(min(max(normalized, 0), 1))
    }
}

enum RecorderError: LocalizedError {
    case permissionDenied
    case couldNotStart

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "마이크 권한이 필요합니다. 설정 앱에서 Whispeep의 마이크 접근을 허용해 주세요."
        case .couldNotStart:
            return "녹음을 시작할 수 없습니다. 다른 앱이 마이크를 사용 중인지 확인해 주세요."
        }
    }
}
