import SwiftData
import SwiftUI

struct RecordView: View {
    @EnvironmentObject private var env: AppEnvironment
    @EnvironmentObject private var models: ModelManager
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    @StateObject private var recorder = AudioRecorder()
    @State private var errorMessage: String?
    @State private var startedAt = Date()
    /// 녹음을 **마쳐서** 시트를 떠났는지. 마친 경우엔 잠금화면 카드를 지우지 않고
    /// 분석 단계로 넘겨준다 — 지웠다가 곧바로 다시 만들면 카드가 깜빡이고,
    /// 그 사이에 폰을 잠그면 분석이 도는데도 잠금화면이 비어 있게 된다.
    @State private var handedOffToProcessing = false

    /// Smoothed microphone level, 0...1. Drives the orb and the chick.
    @State private var level: Double = 0
    @State private var captions: [CaptionLine] = []
    @State private var pulse = false

    #if DEBUG
    @State private var demoActive = false
    @State private var demoElapsed: TimeInterval = 0
    #endif

    var onFinish: (UUID) -> Void

    // MARK: - Body

    var body: some View {
        ZStack {
            backdrop

            VStack(spacing: 0) {
                topBar

                Spacer(minLength: 8)

                ListeningStage(level: level, isListening: isLive, isPaused: isPausedNow)

                Spacer(minLength: 10)

                statusPill

                Spacer(minLength: 18)

                if isLive {
                    ticker
                } else {
                    idleHint
                }

                if seemsSilent {
                    HStack(spacing: 6) {
                        Image(systemName: "mic.slash")
                            .font(.system(size: 11, weight: .semibold))
                        Text("소리가 거의 잡히지 않아요. 마이크 가까이에서 말해 주세요.")
                            .font(WType.caption)
                    }
                    .foregroundStyle(Ink.danger)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
                    .padding(.top, 12)
                    .transition(.opacity)
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(WType.caption)
                        .foregroundStyle(Ink.danger)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                        .padding(.top, 14)
                }

                Spacer(minLength: 18)

                controls
                    .padding(.bottom, 30)
            }
            .padding(.top, 44)
        }
        .interactiveDismissDisabled(isLive)
        .task {
            startedAt = Date()
            if !models.isReady { models.refresh() }
            #if DEBUG
            await runDemoIfRequested()
            await startRecordingIfRequested()
            #endif
        }
        .onChange(of: recorder.levels) { _, newLevels in
            updateLevel(newLevels)
        }
        .onDisappear {
            if recorder.isRecording { recorder.cancel() }
            // 시트가 닫히면 녹음이 끝난 것이다. 액티비티를 남기면 잠금화면에
            // "녹음 중"이 계속 떠서 거짓말이 된다. 단, 분석으로 넘긴 경우는
            // `ProcessingService`가 같은 카드를 이어받는다.
            if !handedOffToProcessing {
                RecordingLiveActivity.shared.end()
            }
        }
    }

    // MARK: - Chrome

    private var backdrop: some View {
        AuraBackdrop()
    }

    private var topBar: some View {
        HStack {
            Button {
                if recorder.isRecording { recorder.cancel() }
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Ink.inkSecondary)
                    .frame(width: 38, height: 38)
                    .glassPanel(radius: 19, tint: Aura.glassTint.opacity(0.55), interactive: true)
            }
            .buttonStyle(.plain)

            Spacer()

            HStack(spacing: 5) {
                Image(systemName: "waveform")
                    .font(.system(size: 10, weight: .semibold))
                Text(languageLabel)
                    .font(WType.label(11.5, weight: .medium))
            }
            .foregroundStyle(Ink.inkSecondary)
            .padding(.horizontal, 13)
            .padding(.vertical, 9)
            .glassPanel(radius: 19, tint: Aura.glassTint.opacity(0.50))
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
    }

    private var statusPill: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(dotColor)
                .frame(width: 7, height: 7)
                .opacity(pulse && isLive && !isPausedNow ? 0.40 : 1)
                .animation(
                    isLive && !isPausedNow
                        ? .easeInOut(duration: 0.95).repeatForever(autoreverses: true)
                        : .default,
                    value: pulse
                )
                .onAppear { pulse = true }

            Text(statusText)
                .font(WType.label(12, weight: .medium))
                .foregroundStyle(Ink.inkSecondary)

            Rectangle()
                .fill(Ink.hairline)
                .frame(width: 1, height: 13)

            Text(TimeText.clock(elapsedNow))
                .font(WType.numeral(19, weight: .medium))
                .foregroundStyle(Ink.ink)
                .contentTransition(.numericText())
                .animation(.easeOut(duration: 0.15), value: Int(elapsedNow))
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 11)
        .glassPanel(radius: 22, tint: Aura.glassTint.opacity(0.55))
    }

    private var ticker: some View {
        LiveCaptionTicker(
            lines: captions,
            isActive: isLive && !isPausedNow,
            placeholder: isPausedNow ? "일시정지" : "듣는 중"
        )
        .padding(.horizontal, 20)
    }

    private var idleHint: some View {
        VStack(spacing: 6) {
            Text("버튼을 누르면 기기 안에서 바로 분석합니다.")
                .font(WType.caption)
                .foregroundStyle(Ink.inkTertiary)
            Text("음성은 서버로 나가지 않아요.")
                .font(WType.caption)
                .foregroundStyle(Ink.inkTertiary.opacity(0.7))
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 32)
    }

    private var controls: some View {
        HStack(spacing: 24) {
            if isLive {
                Button {
                    togglePause()
                } label: {
                    Image(systemName: isPausedNow ? "play.fill" : "pause.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Ink.ink)
                        .frame(width: 58, height: 58)
                        .glassPanel(radius: 29, tint: Aura.glassTint.opacity(0.55), interactive: true)
                }
                .buttonStyle(.plain)
            }

            Button(action: primaryAction) {
                ZStack {
                    Circle()
                        .fill(Ink.ink)
                        .frame(width: 86, height: 86)

                    if isLive {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Ink.paper)
                            .frame(width: 26, height: 26)
                    } else {
                        Circle()
                            .fill(Ink.chickBeak)
                            .frame(width: 36, height: 36)
                    }
                }
                .shadow(color: Ink.ink.opacity(0.22), radius: 20, y: 10)
            }
            .buttonStyle(.plain)

            if isLive {
                Color.clear.frame(width: 58, height: 58)
            }
        }
    }

    // MARK: - State

    private var isLive: Bool {
        #if DEBUG
        if demoActive { return true }
        #endif
        return recorder.isRecording
    }

    private var isPausedNow: Bool {
        #if DEBUG
        if demoActive { return false }
        #endif
        return recorder.isPaused
    }

    private var elapsedNow: TimeInterval {
        #if DEBUG
        if demoActive { return demoElapsed }
        #endif
        return recorder.elapsed
    }

    private var statusText: String {
        guard isLive else { return "준비됨" }
        return isPausedNow ? "일시정지" : "듣는 중"
    }

    /// Warn while it can still be fixed. A clip whose level never crosses the
    /// silence threshold comes back as "말소리를 찾지 못했습니다" minutes later,
    /// after the user has already stopped and waited.
    private var seemsSilent: Bool {
        #if DEBUG
        if demoActive { return false }
        #endif
        guard isLive, !isPausedNow, elapsedNow >= 5 else { return false }
        return recorder.loudestPower < AudioRecorder.audiblePowerThreshold
    }

    private var dotColor: Color {
        guard isLive else { return Ink.inkTertiary }
        return isPausedNow ? Ink.inkTertiary : Ink.beak
    }

    private var languageLabel: String {
        let code = UserDefaults.standard.string(forKey: "whispeep.language") ?? "auto"
        return LanguageOption.label(for: code)
    }

    // MARK: - Actions

    private func updateLevel(_ levels: [Float]) {
        let peak = levels.suffix(12).max() ?? 0
        let target = Double(min(max(peak, 0), 1))
        withAnimation(.easeOut(duration: 0.18)) {
            level = level * 0.60 + target * 0.40
        }
    }

    private func primaryAction() {
        if isLive {
            finish()
        } else {
            Task { await begin() }
        }
    }

    private func togglePause() {
        if recorder.isPaused {
            recorder.resume()
        } else {
            recorder.pause()
        }
        RecordingLiveActivity.shared.setPaused(recorder.isPaused)
    }

    private func begin() async {
        errorMessage = nil
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        captions.removeAll()
        do {
            try await recorder.start()
            RecordingLiveActivity.shared.start(at: Date())
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func finish() {
        #if DEBUG
        if demoActive {
            demoActive = false
            dismiss()
            return
        }
        #endif

        guard let result = recorder.stop() else {
            dismiss()
            return
        }
        UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
        handedOffToProcessing = true

        let title = "\(TimeText.timeOfDay(Date())) 녹음"
        let recording = Recording(
            title: title,
            createdAt: Date(),
            duration: result.duration,
            audioFileName: result.url.lastPathComponent
        )
        context.insert(recording)
        try? context.save()

        onFinish(recording.id)
    }
}

// MARK: - Debug preview

#if DEBUG
extension RecordView {
    /// `-whispeep.auto-record` starts a real recording without touching the screen.
    ///
    /// It exists for one question that cannot be answered any other way from the
    /// command line: does recording survive the app going to the background? Locking
    /// the screen needs a human, but backgrounding is the same suspension path — so
    /// this hook starts a recording, `devicectl` opens another app, and the audio
    /// file's size tells us whether it kept growing.
    private func startRecordingIfRequested() async {
        guard ProcessInfo.processInfo.arguments.contains("-whispeep.auto-record") else { return }
        guard !recorder.isRecording else { return }
        await begin()
    }

    /// `-recorder-demo` opens the sheet in a fake "listening" state so the layout
    /// can be checked (and screenshotted) without a microphone.
    private func runDemoIfRequested() async {
        guard ProcessInfo.processInfo.arguments.contains("-recorder-demo") else { return }

        let script: [(text: String, speaker: String?)] = [
            ("회의를 시작하겠습니다", "SPEAKER_00"),
            ("이번 회의 안건은 크게 세 가지입니다", "SPEAKER_00"),
            ("먼저 지난주 지표부터 볼까요", "SPEAKER_01"),
            ("자, 김민수 씨부터 의견 말해 주세요", "SPEAKER_00"),
            ("저는 일정을 조금 늦추는 쪽에 찬성합니다", "SPEAKER_01"),
            ("그럼 다음 주까지 초안을 정리하겠습니다", "SPEAKER_02"),
            ("좋습니다, 그렇게 마무리하죠", "SPEAKER_00"),
        ]

        demoActive = true
        demoElapsed = 0
        captions = []
        level = 0

        var index = 0
        var nextCaptionAt: TimeInterval = 0.7

        while !Task.isCancelled, demoActive {
            try? await Task.sleep(for: .seconds(0.1))
            demoElapsed += 0.1
            let t = demoElapsed
            level = min(1, 0.30 + 0.34 * abs(sin(t * 1.9)) + 0.12 * abs(sin(t * 6.7)))

            if t >= nextCaptionAt, index < script.count {
                let entry = script[index]
                captions.append(CaptionLine(text: entry.text, speakerId: entry.speaker))
                index += 1
                nextCaptionAt = t + 2.3
            }
        }
    }
}
#endif
