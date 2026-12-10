import SwiftData
import SwiftUI
import UIKit

@main
struct WhispeepApp: App {
    @StateObject private var env = AppEnvironment()

    var body: some Scene {
        WindowGroup {
            RootView()
                .whispeepEnvironment(env)
                .tint(Ink.accent)
        }
        .modelContainer(for: Recording.self)
    }
}

/// Single place that owns the long-lived services.
@MainActor
final class AppEnvironment: ObservableObject {
    let models = ModelManager()
    let voiceprints = VoiceprintStore()
    let processing = ProcessingService()

    init() {
        // Whispeep is Korean-first: pick Korean unless the user changes it.
        UserDefaults.standard.register(defaults: ["whispeep.language": "ko"])
        VoiceprintBridge.shared.store = voiceprints
        models.refresh()
        releaseModelsOnMemoryPressure()
        pruneStaleModelCache()
        // 앱을 새로 켰다는 건 진행 중인 녹음이 없다는 뜻이다. 이전 실행이 남긴
        // 라이브 액티비티가 있으면 잠금화면에 "녹음 중"이 계속 떠 있게 된다.
        RecordingLiveActivity.shared.endLeftovers()
        wireLiveActivity()
    }

    /// 녹음 카드를 분석 단계로 넘긴다. 잠금화면에서 "받아쓰기"까지 보이면, 폰을
    /// 주머니에 넣고 기다리는 동안 진행 중인지 아닌지 확인할 방법이 생긴다.
    private func wireLiveActivity() {
        processing.onStageChange = { stage in
            let activity = RecordingLiveActivity.shared
            switch stage {
            case .preparing:
                // 녹음 카드가 있으면 그대로 넘겨받고, 없으면 새로 만든다.
                activity.beginProcessing()
            case .diarizing, .transcribing, .assembling:
                activity.setStage(stage.shortTitle)
            case .done, .failed:
                activity.end()
            case .idle:
                break
            }
        }
    }

    /// Every install leaves a full compiled copy of Whisper behind (~426MB). Off the
    /// main thread because it walks the whole cache tree, and safe at any time: a
    /// pruned entry only costs one slow model load. See `ModelCachePruner`.
    private func pruneStaleModelCache() {
        DispatchQueue.global(qos: .utility).async {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-whispeep.reset-model-cache") {
                ModelCachePruner.reset()
                return
            }
            #endif
            ModelCachePruner.prune()
        }
    }

    /// Whisper stays loaded between jobs (~630MB on a 6GB phone). If iOS starts
    /// squeezing us while nothing is running, hand that memory back so the *next*
    /// analysis does not begin already close to the jetsam limit.
    private func releaseModelsOnMemoryPressure() {
        // Observer lives for the process lifetime; no token to keep.
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.processing.isRunning else { return }
                self.processing.unload()
            }
        }
    }
}

extension View {
    /// Injects the app services so each screen can observe exactly what it needs.
    func whispeepEnvironment(_ env: AppEnvironment) -> some View {
        self
            .environmentObject(env)
            .environmentObject(env.models)
            .environmentObject(env.voiceprints)
            .environmentObject(env.processing)
    }
}

struct RootView: View {
    @EnvironmentObject private var env: AppEnvironment
    @EnvironmentObject private var models: ModelManager
    @Environment(\.modelContext) private var context
    @AppStorage("whispeep.setupDismissed") private var setupDismissed = false
    @State private var showSetup = false

    var body: some View {
        LibraryView()
            .fullScreenCover(isPresented: $showSetup) {
                ModelSetupView(allowSkip: true) {
                    setupDismissed = true
                    showSetup = false
                }
                .whispeepEnvironment(env)
            }
            .task {
                models.refresh()
                if !models.isReady && !setupDismissed {
                    showSetup = true
                }
                #if DEBUG
                await analyzeNewestIfRequested()
                #endif
            }
    }

    #if DEBUG
    /// `-whispeep.auto-analyze`: 앱을 켜자마자 **가장 최근 녹음**을 분석한다.
    ///
    /// "잠금화면에서도 분석이 도는가"는 사람이 화면을 만지지 않으면 잴 수 없다.
    /// 이 훅으로 분석을 띄워놓고 `devicectl`로 다른 앱을 앞으로 올린 뒤, 로그에
    /// 2초마다 찍히는 하트비트에 구멍이 생기는지 본다. 구멍이 있으면 그 구간에
    /// 프로세스가 서스펜드된 것이다.
    private func analyzeNewestIfRequested() async {
        guard ProcessInfo.processInfo.arguments.contains("-whispeep.auto-analyze") else { return }

        var descriptor = FetchDescriptor<Recording>(
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )
        descriptor.fetchLimit = 1
        guard let recording = try? context.fetch(descriptor).first else {
            DebugLog.write("auto-analyze: 녹음이 없음")
            return
        }

        DebugLog.write(String(
            format: "auto-analyze: 시작 — %@ %.1fs",
            recording.title, recording.duration
        ))
        do {
            let document = try await env.processing.process(
                audioURL: recording.audioURL,
                languageCode: "ko",
                expectedSpeakers: nil,
                modelManager: env.models
            )
            DebugLog.write(
                "auto-analyze: 완료 — \(document.utterances.count)발화 \(document.speakerIds.count)명"
            )
        } catch {
            DebugLog.write("auto-analyze: 실패 — \(error.localizedDescription)")
        }
    }
    #endif
}
