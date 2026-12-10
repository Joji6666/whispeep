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
            }
    }
}
