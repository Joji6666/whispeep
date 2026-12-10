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

    /// True when the recorder stopped writing before the user stopped it — audio
    /// session interruption, another app taking the microphone, or an encoder
    /// error. The file on disk is then shorter than the elapsed clock.
    @Published private(set) var wasInterrupted = false

    /// -36 dBFS ≈ RMS 0.015, the threshold `TranscriptMerger` uses for silence.
    static let audiblePowerThreshold: Float = -36

    private var recorder: AVAudioRecorder?
    private var meterTimer: Timer?
    private var interruptionObserver: NSObjectProtocol?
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
        recorder.delegate = self
        outputURL = url
        accumulated = 0
        elapsed = 0
        segmentStartedAt = Date()
        isRecording = true
        isPaused = false
        wasInterrupted = false
        levels = Array(repeating: 0, count: 44)
        loudestPower = -160
        startMetering()
        observeInterruptions()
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
    ///
    /// The duration comes from the **file**, not from the wall clock. Those two
    /// diverge whenever the recorder stops writing on its own — and the wall clock
    /// is the wrong answer: a real 9-minute meeting was saved as 38 seconds of
    /// audio with a 590-second duration, because the clock kept running after the
    /// recorder went quiet. Length on screen has to match length in the file.
    func stop() -> (url: URL, duration: TimeInterval)? {
        guard let recorder, let url = outputURL else {
            reset()
            return nil
        }
        let wallClock = currentElapsed
        recorder.stop()
        stopMetering()

        let actual = Self.durationOfAudioFile(at: url) ?? wallClock
        reset()
        guard actual > 0.4 else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        #if DEBUG
        if abs(actual - wallClock) > 1 {
            DebugLog.write(String(
                format: "recorder: 길이 불일치 — 파일 %.1fs, 벽시계 %.1fs (중단됨: %@)",
                actual, wallClock, wasInterrupted ? "예" : "아니오"
            ))
        }
        #endif
        return (url, actual)
    }

    /// Real length of a written audio file. `nil` when the file is unreadable, in
    /// which case the caller falls back to the clock.
    static func durationOfAudioFile(at url: URL) -> TimeInterval? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let rate = file.processingFormat.sampleRate
        guard rate > 0, file.length > 0 else { return nil }
        return Double(file.length) / rate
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
        removeInterruptionObserver()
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

    // MARK: - Interruptions

    /// Watches the audio session and the encoder. Without this the recorder can stop
    /// writing while the UI happily keeps counting — which is how 9 minutes became 38
    /// seconds of audio labelled 590 seconds.
    private func observeInterruptions() {
        removeInterruptionObserver()
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            guard
                let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                let type = AVAudioSession.InterruptionType(rawValue: raw)
            else { return }
            Task { @MainActor in
                switch type {
                case .began: self?.noteInterruption(reason: "오디오 세션 중단")
                case .ended: self?.resumeAfterInterruption()
                @unknown default: break
                }
            }
        }
    }

    private func removeInterruptionObserver() {
        if let interruptionObserver {
            NotificationCenter.default.removeObserver(interruptionObserver)
            self.interruptionObserver = nil
        }
    }

    /// Freezes the clock at the moment the recorder went quiet. If we let it run,
    /// the saved duration describes time that was never recorded.
    private func noteInterruption(reason: String) {
        guard isRecording else { return }
        wasInterrupted = true
        if let started = segmentStartedAt, !isPaused {
            accumulated += Date().timeIntervalSince(started)
            segmentStartedAt = nil
            isPaused = true
        }
        stopMetering()
        #if DEBUG
        DebugLog.write(String(
            format: "recorder: 중단 — %@ (여기까지 %.1fs)", reason, accumulated
        ))
        #endif
    }

    private func resumeAfterInterruption() {
        guard isRecording, wasInterrupted, !isPaused, let recorder else { return }
        do {
            try AVAudioSession.sharedInstance().setActive(true, options: [])
        } catch {
            return
        }
        guard recorder.record() else { return }
        segmentStartedAt = Date()
        isPaused = false
        startMetering()
        #if DEBUG
        DebugLog.write("recorder: 중단 후 재개")
        #endif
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

// MARK: - AVAudioRecorderDelegate

extension AudioRecorder: AVAudioRecorderDelegate {
    /// The encoder gave up mid-recording (disk full, session revoked, hardware
    /// fault). The recorder stops writing; treat it like an interruption so the
    /// saved duration still matches the file.
    nonisolated func audioRecorderEncodeErrorDidOccur(
        _ recorder: AVAudioRecorder, error: Error?
    ) {
        let reason = error?.localizedDescription ?? "알 수 없는 인코딩 오류"
        Task { @MainActor in
            self.noteInterruption(reason: "인코딩 오류: \(reason)")
        }
    }
}

enum RecorderError: LocalizedError {    case permissionDenied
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
