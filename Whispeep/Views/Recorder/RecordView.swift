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

    var onFinish: (UUID) -> Void

    var body: some View {
        ZStack {
            Ink.paper.ignoresSafeArea()

            VStack(spacing: 0) {
                topBar

                Spacer(minLength: 0)

                timerBlock

                Spacer(minLength: 0)

                if let errorMessage {
                    Text(errorMessage)
                        .font(WType.caption)
                        .foregroundStyle(Ink.danger)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                        .padding(.bottom, 16)
                }

                controls
                    .padding(.bottom, 34)
            }
        }
        .interactiveDismissDisabled(recorder.isRecording)
        .task {
            startedAt = Date()
            if !models.isReady { models.refresh() }
        }
        .onDisappear {
            if recorder.isRecording { recorder.cancel() }
        }
    }

    // MARK: - Sections

    private var topBar: some View {
        HStack {
            Button {
                if recorder.isRecording {
                    recorder.cancel()
                }
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Ink.inkSecondary)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Ink.surface))
                    .overlay(Circle().strokeBorder(Ink.hairline, lineWidth: 1))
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
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Capsule().fill(Ink.surface))
            .overlay(Capsule().strokeBorder(Ink.hairline, lineWidth: 1))
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
    }

    private var timerBlock: some View {
        VStack(spacing: 26) {
            HStack(spacing: 7) {
                Circle()
                    .fill(recorder.isPaused ? Ink.inkTertiary : Ink.beak)
                    .frame(width: 7, height: 7)
                    .opacity(recorder.isPaused ? 1 : 0.9)
                Text(recorder.isRecording
                     ? (recorder.isPaused ? "일시정지" : "듣는 중")
                     : "준비됨")
                    .font(WType.label(12, weight: .medium))
                    .foregroundStyle(Ink.inkSecondary)
            }

            Text(TimeText.clock(recorder.elapsed))
                .font(WType.numeral(58, weight: .light))
                .foregroundStyle(Ink.ink)
                .contentTransition(.numericText())
                .animation(.easeOut(duration: 0.15), value: Int(recorder.elapsed))

            WaveformView(levels: recorder.levels, color: Ink.accent, barWidth: 3, spacing: 4, maxHeight: 76)
                .padding(.horizontal, 34)

            Text(recorder.isRecording ? "말이 끝나면 정지 버튼을 눌러 주세요." : "버튼을 누르면 기기 안에서 바로 분석합니다.")
                .font(WType.caption)
                .foregroundStyle(Ink.inkTertiary)
        }
    }

    private var controls: some View {
        HStack(spacing: 26) {
            if recorder.isRecording {
                Button {
                    recorder.isPaused ? recorder.resume() : recorder.pause()
                } label: {
                    Image(systemName: recorder.isPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Ink.ink)
                        .frame(width: 56, height: 56)
                        .background(Circle().fill(Ink.surface))
                        .overlay(Circle().strokeBorder(Ink.hairline, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }

            Button(action: primaryAction) {
                ZStack {
                    Circle()
                        .fill(Ink.ink)
                        .frame(width: 84, height: 84)
                    if recorder.isRecording {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(Ink.paper)
                            .frame(width: 26, height: 26)
                    } else {
                        Circle()
                            .fill(Ink.beak)
                            .frame(width: 34, height: 34)
                    }
                }
                .shadow(color: Ink.ink.opacity(0.14), radius: 18, y: 8)
            }
            .buttonStyle(.plain)

            if recorder.isRecording {
                Color.clear.frame(width: 56, height: 56)
            }
        }
    }

    private var languageLabel: String {
        let code = UserDefaults.standard.string(forKey: "whispeep.language") ?? "auto"
        return LanguageOption.label(for: code)
    }

    // MARK: - Actions

    private func primaryAction() {
        if recorder.isRecording {
            finish()
        } else {
            Task { await begin() }
        }
    }

    private func begin() async {
        errorMessage = nil
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        do {
            try await recorder.start()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func finish() {
        guard let result = recorder.stop() else {
            dismiss()
            return
        }
        UIImpactFeedbackGenerator(style: .rigid).impactOccurred()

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
