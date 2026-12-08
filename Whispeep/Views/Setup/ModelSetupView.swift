import SwiftUI

/// First-run setup. Two model packs, one button, no account, no sign-in.
struct ModelSetupView: View {
    @EnvironmentObject private var env: AppEnvironment
    @EnvironmentObject private var models: ModelManager
    @Environment(\.dismiss) private var dismiss

    var allowSkip: Bool = false
    var onSkip: (() -> Void)? = nil

    var body: some View {
        ZStack {
            Ink.paper.ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header
                        .padding(.top, 56)

                    points
                        .padding(.top, 34)

                    VStack(spacing: 12) {
                        modelRow(
                            title: ModelManager.whisperDisplayName,
                            subtitle: "받아쓰기 · 99개 언어",
                            size: ModelManager.whisperApproxSize,
                            status: models.whisperStatus
                        )
                        modelRow(
                            title: ModelManager.diarizerDisplayName,
                            subtitle: "화자 분리 · 목소리 지문",
                            size: ModelManager.diarizerApproxSize,
                            status: models.diarizerStatus
                        )
                    }
                    .padding(.top, 30)

                    actionArea
                        .padding(.top, 28)

                    Text("모델은 이 기기에만 저장되고 어디로도 전송되지 않습니다.\nWi-Fi 연결에서 내려받는 것을 권장합니다.")
                        .font(WType.caption)
                        .foregroundStyle(Ink.inkTertiary)
                        .lineSpacing(3)
                        .padding(.top, 16)
                }
                .padding(.horizontal, 26)
                .padding(.bottom, 40)
            }
        }
        .task {
            #if DEBUG
            // Lets automated runs (and Xcode scheme args) exercise the real
            // download path: `-autodownload-models`.
            if ProcessInfo.processInfo.arguments.contains("-autodownload-models"),
               !models.isReady {
                await models.downloadAll()
            }
            #endif
        }
    }

    // MARK: - Sections

    private var header: some View {
        VStack(alignment: .leading, spacing: 16) {
            ChickMark(size: 54, animated: true)

            VStack(alignment: .leading, spacing: 10) {
                Text("Whispeep")
                    .font(WType.display(34))
                    .foregroundStyle(Ink.ink)
                Text("듣고, 나누고, 남깁니다.\n모든 계산은 이 기기 안에서 끝납니다.")
                    .font(WType.body)
                    .foregroundStyle(Ink.inkSecondary)
                    .lineSpacing(5)
            }
        }
    }

    private var points: some View {
        VStack(alignment: .leading, spacing: 14) {
            point(icon: "lock.fill", title: "100% 온디바이스", detail: "서버 전송 없이 기기 안에서 화자 분리와 받아쓰기를 끝냅니다.")
            point(icon: "infinity", title: "구독 없음", detail: "서버 비용이 없으니 월 결제도 없습니다.")
            point(icon: "leaf.fill", title: "조용한 화면", detail: "녹음 · 확인 · 정리 · 공유. 그 네 가지만 남겼습니다.")
        }
    }

    private func point(icon: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Ink.accent)
                .frame(width: 26, height: 26)
                .background(Circle().fill(Ink.accentSoft))

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(WType.label(13.5, weight: .semibold))
                    .foregroundStyle(Ink.ink)
                Text(detail)
                    .font(WType.caption)
                    .foregroundStyle(Ink.inkSecondary)
                    .lineSpacing(2)
            }
        }
    }

    private func modelRow(
        title: String,
        subtitle: String,
        size: String,
        status: ModelManager.Status
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(WType.label(13.5, weight: .semibold))
                        .foregroundStyle(Ink.ink)
                    Text("\(subtitle) · \(size)")
                        .font(WType.caption)
                        .foregroundStyle(Ink.inkSecondary)
                }
                Spacer(minLength: 8)
                statusGlyph(status)
            }

            if case .downloading(let fraction, _) = status {
                ThinProgressBar(value: fraction)
            }
        }
        .card(padding: 14, radius: 16)
    }

    @ViewBuilder
    private func statusGlyph(_ status: ModelManager.Status) -> some View {
        switch status {
        case .ready:
            HStack(spacing: 5) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 12, weight: .semibold))
                Text("준비됨")
                    .font(WType.label(11.5, weight: .semibold))
            }
            .foregroundStyle(Ink.mint)
        case .missing:
            Text("필요")
                .font(WType.label(11.5, weight: .semibold))
                .foregroundStyle(Ink.inkTertiary)
        case .checking:
            ProgressView().controlSize(.small)
        case .downloading(let fraction, _):
            Text("\(Int(fraction * 100))%")
                .font(WType.numeral(12, weight: .semibold))
                .foregroundStyle(Ink.accent)
        case .failed:
            Text("오류")
                .font(WType.label(11.5, weight: .semibold))
                .foregroundStyle(Ink.danger)
        }
    }

    private var actionArea: some View {
        VStack(spacing: 10) {
            if let failure = failureMessage {
                Text(failure)
                    .font(WType.caption)
                    .foregroundStyle(Ink.danger)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if models.isReady {
                Button("시작하기") {
                    if let onSkip { onSkip() } else { dismiss() }
                }
                .buttonStyle(PrimaryButtonStyle())
            } else {
                Button {
                    Task { await models.downloadAll() }
                } label: {
                    HStack(spacing: 8) {
                        if models.isBusy {
                            ProgressView().tint(Ink.paper).controlSize(.small)
                        }
                        Text(primaryLabel)
                    }
                }
                .buttonStyle(PrimaryButtonStyle(enabled: !models.isBusy))
                .disabled(models.isBusy)

                if allowSkip {
                    Button("나중에 할게요") {
                        if let onSkip { onSkip() } else { dismiss() }
                    }
                    .font(WType.label(13, weight: .medium))
                    .foregroundStyle(Ink.inkTertiary)
                    .padding(.top, 4)
                }
            }
        }
    }

    private var primaryLabel: String {
        if case .downloading = models.whisperStatus { return "Whisper 내려받는 중…" }
        if case .downloading = models.diarizerStatus { return "화자 모델 내려받는 중…" }
        if models.whisperStatus == .ready && models.diarizerStatus == .ready { return "모두 준비됐어요" }
        return "모델 내려받기"
    }

    private var failureMessage: String? {
        if case .failed(let message) = models.whisperStatus { return "Whisper: \(message)" }
        if case .failed(let message) = models.diarizerStatus { return "화자 분리: \(message)" }
        return nil
    }
}
