import SwiftUI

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
