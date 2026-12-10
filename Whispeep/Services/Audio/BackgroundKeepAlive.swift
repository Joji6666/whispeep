import AVFoundation
import Foundation
import UIKit

/// 화면이 잠겨도 **분석이 계속 돌게** 하는 장치.
///
/// 왜 필요한가: `UIBackgroundModes: audio`는 "오디오를 재생하거나 녹음하는 동안"만
/// 프로세스를 살려둔다. 녹음이 끝나면 `AudioRecorder.reset()`이 세션을 비활성화하고,
/// 그 순간부터 앱은 서스펜드 대상이 된다. 그런데 분석은 정확히 그 다음에 시작한다
/// (콜드 스타트 기준 모델 로드만 172초). 잠금화면에서 돌려놓으면 그 구간이 통째로
/// 멈추고, 운이 나쁘면 서스펜드 상태에서 jetsam에 정리돼 `processing`인 채로 남는다.
///
/// 그래서 분석하는 동안만 **무음**을 재생해 세션을 살려둔다. 들리는 소리는 없지만
/// iOS 입장에서는 오디오 I/O가 도는 중이라 프로세스를 정지시키지 않는다.
/// (같은 이유로 `UIBackgroundModes: audio`가 이미 plist에 있어야 한다.)
///
/// 트레이드오프: Apple은 배경 오디오를 "실제로 들리는 오디오"에 쓰라고 안내한다.
/// 이 앱은 배경에서 녹음·재생을 실제로 하므로 설명할 여지는 있지만 회색지대인 것은
/// 사실이다. 그래서 끄는 스위치(`whispeep.backgroundAnalysis`)를 두고, 한계는
/// `Docs/TROUBLESHOOTING.md`에 적어둔다.
@MainActor
final class BackgroundKeepAlive {
    static let shared = BackgroundKeepAlive()

    private var engine: AVAudioEngine?
    private var source: AVAudioSourceNode?
    /// 중첩 호출 대비. 분석이 겹치면 마지막 하나가 끝날 때 세션을 반납한다.
    private var refCount = 0
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var heartbeat: Timer?
    private var engineObserver: NSObjectProtocol?
    private var sceneObserver: NSObjectProtocol?

    /// 기본은 켬. 앱 밖에서 끌 수 있게 남겨둔다.
    var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "whispeep.backgroundAnalysis") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "whispeep.backgroundAnalysis") }
    }

    var isRunning: Bool { engine != nil }

    // MARK: - Public

    func begin(_ reason: String) {
        refCount += 1
        guard refCount == 1 else { return }

        // 오디오 세션이 어떤 이유로 못 열려도 30초쯤은 벌어준다. 그 사이에 대부분의
        // 웜 분석은 끝난다. 실패해도 손해가 없으므로 먼저 건다.
        beginBackgroundTask(reason)
        observeScene()

        guard isEnabled else {
            log("keepalive: 설정에서 꺼져 있음 — 무음 재생 없이 진행")
            return
        }
        activate()
        startHeartbeat()
    }

    func end(_ reason: String) {
        refCount = max(refCount - 1, 0)
        guard refCount == 0 else { return }
        stopHeartbeat()
        removeSceneObserver()
        endBackgroundTask()
        deactivate()
        log("keepalive: 반납 (\(reason))")
    }

    // MARK: - Silent playback

    /// 무음을 흘려 세션을 활성 상태로 유지한다.
    ///
    /// `.mixWithOthers`가 핵심이다 — 사용자가 음악을 듣고 있어도 끊지 않는다.
    /// 무음이라 섞여도 들리지 않는다.
    private func activate() {
        guard engine == nil else { return }

        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true, options: [])
        } catch {
            log("keepalive: 세션 활성 실패 — \(error.localizedDescription)")
            return
        }

        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        let engine = AVAudioEngine()
        let source = AVAudioSourceNode(format: format) { _, _, _, audioBufferList in
            // 0으로 채운 버퍼. 이 블록이 실시간 스레드에서 불린다는 것 자체가
            // "앱이 오디오를 재생 중"이라는 신호다.
            let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)
            for buffer in buffers {
                guard let data = buffer.mData else { continue }
                memset(data, 0, Int(buffer.mDataByteSize))
            }
            return noErr
        }

        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: format)

        do {
            try engine.start()
        } catch {
            engine.detach(source)
            log("keepalive: 엔진 시작 실패 — \(error.localizedDescription)")
            return
        }

        self.engine = engine
        self.source = source
        observeEngineConfiguration()
        log("keepalive: 무음 재생 시작 \(backgroundTimeLine())")
    }

    private func deactivate() {
        removeEngineObserver()
        engine?.stop()
        engine = nil
        source = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    /// 이어폰을 빼거나 경로가 바뀌면 엔진이 멈춘다. 멈춘 채로 두면 조용히
    /// 서스펜드 대상이 되므로 다시 켠다.
    private func observeEngineConfiguration() {
        removeEngineObserver()
        engineObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, let engine = self.engine, !engine.isRunning else { return }
                do {
                    try engine.start()
                    self.log("keepalive: 경로 변경 후 재시작")
                } catch {
                    self.log("keepalive: 재시작 실패 — \(error.localizedDescription)")
                }
            }
        }
    }

    private func removeEngineObserver() {
        if let engineObserver {
            NotificationCenter.default.removeObserver(engineObserver)
            self.engineObserver = nil
        }
    }

    // MARK: - Background task

    private func beginBackgroundTask(_ reason: String) {
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "whispeep.\(reason)") {
            [weak self] in
            Task { @MainActor in
                self?.log("keepalive: 백그라운드 작업 만료 — 남은 시간 \(Self.remainingText())")
                self?.endBackgroundTask()
            }
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    // MARK: - Instrumentation

    private func observeScene() {
        removeSceneObserver()
        sceneObserver = NotificationCenter.default.addObserver(
            forName: UIScene.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.log("keepalive: 백그라운드 진입 \(Self.backgroundTimeLine())")
            }
        }
    }

    private func removeSceneObserver() {
        if let sceneObserver {
            NotificationCenter.default.removeObserver(sceneObserver)
            self.sceneObserver = nil
        }
    }

    /// 2초마다 한 줄. **서스펜드되면 이 줄이 끊긴다** — 그 구멍이 곧 증거다.
    /// 로그는 DEBUG에서만 켜지므로(디버그 훅이 없으면 `DebugLog.isEnabled`가 false)
    /// 릴리스에서는 타이머 자체가 돌지 않는다.
    private func startHeartbeat() {
        #if DEBUG
        guard DebugLog.isEnabled else { return }
        let timer = Timer(timeInterval: 2, repeats: true) { _ in
            DebugLog.write("keepalive: 살아 있음 \(Self.backgroundTimeLine())")
        }
        RunLoop.main.add(timer, forMode: .common)
        heartbeat = timer
        #endif
    }

    private func stopHeartbeat() {
        heartbeat?.invalidate()
        heartbeat = nil
    }

    /// `backgroundTimeRemaining`이 `greatestFiniteMagnitude`면 "무제한" — 즉 iOS가
    /// 30초 예산을 적용하지 않고 있다는 뜻이다. 배경 모드가 실제로 먹었는지 보는 지표.
    static func remainingText() -> String {
        let remaining = UIApplication.shared.backgroundTimeRemaining
        if remaining >= Double.greatestFiniteMagnitude { return "무제한" }
        return String(format: "%.0fs", remaining)
    }

    private static func backgroundTimeLine() -> String {
        "남은 백그라운드 시간 \(remainingText())"
    }

    private func backgroundTimeLine() -> String { Self.backgroundTimeLine() }

    private func log(_ message: String) {
        #if DEBUG
        FileHandle.standardError.write(Data(("\(message)\n").utf8))
        DebugLog.write(message)
        #endif
    }
}
