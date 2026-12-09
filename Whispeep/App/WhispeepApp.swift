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
