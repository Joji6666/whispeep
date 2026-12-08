import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var env: AppEnvironment
    @EnvironmentObject private var models: ModelManager
    @EnvironmentObject private var voiceprints: VoiceprintStore
    @Environment(\.dismiss) private var dismiss

    @AppStorage("whispeep.language") private var languageCode = "ko"
    @AppStorage("whispeep.speakers") private var speakerCount = 0
    @AppStorage("whispeep.voiceprintEnabled") private var voiceprintEnabled = true
    @State private var showDeleteModels = false
    @State private var modelUsage: String = "—"

    var body: some View {
        NavigationStack {
            ZStack {
                Ink.paper.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 26) {
                        section("받아쓰기 언어") {
                            VStack(alignment: .leading, spacing: 10) {
                                Picker("언어", selection: $languageCode) {
                                    ForEach(LanguageOption.all) { option in
                                        Text(option.name).tag(option.code)
                                    }
                                }
                                .pickerStyle(.menu)
                                .tint(Ink.ink)

                                Text("자동 감지로 두면 첫 30초를 듣고 언어를 판단합니다. 한 언어만 쓰신다면 직접 고르는 편이 더 정확합니다.")
                                    .font(WType.caption)
                                    .foregroundStyle(Ink.inkTertiary)
                                    .lineSpacing(3)
                            }
                            .card(padding: 14, radius: 16)
                        }

                        section("화자 수") {
                            VStack(alignment: .leading, spacing: 10) {
                                Picker("화자 수", selection: $speakerCount) {
                                    Text("자동 감지").tag(0)
                                    ForEach(2...5, id: \.self) { count in
                                        Text("\(count)명").tag(count)
                                    }
                                }
                                .pickerStyle(.segmented)

                                Text("자동 감지는 목소리 특징을 묶어 화자를 나눕니다. 인원을 알고 있다면 직접 지정하는 편이 더 정확합니다. 다음 분석부터 적용됩니다.")
                                    .font(WType.caption)
                                    .foregroundStyle(Ink.inkTertiary)
                                    .lineSpacing(3)
                            }
                            .card(padding: 14, radius: 16)
                        }

                        section("온디바이스 모델") {
                            VStack(spacing: 0) {
                                modelLine(
                                    title: ModelManager.whisperDisplayName,
                                    detail: ModelManager.whisperApproxSize,
                                    status: models.whisperStatus
                                )
                                divider
                                modelLine(
                                    title: ModelManager.diarizerDisplayName,
                                    detail: ModelManager.diarizerApproxSize,
                                    status: models.diarizerStatus
                                )
                                divider
                                HStack {
                                    Text("디스크 사용")
                                        .font(WType.label(13, weight: .medium))
                                        .foregroundStyle(Ink.ink)
                                    Spacer()
                                    Text(modelUsage)
                                        .font(WType.numeral(12))
                                        .foregroundStyle(Ink.inkSecondary)
                                }
                                .padding(.vertical, 12)
                            }
                            .padding(.horizontal, 14)
                            .background(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .fill(Ink.surface)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .strokeBorder(Ink.hairline, lineWidth: 1)
                            )

                            HStack(spacing: 10) {
                                if !models.isReady {
                                    Button {
                                        Task { await models.downloadAll() }
                                    } label: {
                                        Text("모델 내려받기")
                                    }
                                    .buttonStyle(QuietButtonStyle())
                                }

                                Button(role: .destructive) {
                                    showDeleteModels = true
                                } label: {
                                    Text("모델 삭제")
                                        .font(WType.label(14, weight: .medium))
                                        .foregroundStyle(Ink.danger)
                                        .padding(.vertical, 12)
                                        .frame(maxWidth: .infinity)
                                        .background(
                                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                                .fill(Ink.surface)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                                .strokeBorder(Ink.hairline, lineWidth: 1)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        section("목소리 지문") {
                            Toggle(isOn: $voiceprintEnabled) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("이름 자동 제안")
                                        .font(WType.label(13, weight: .medium))
                                        .foregroundStyle(Ink.ink)
                                    Text("저장된 목소리 지문과 비교해 이름을 추천합니다.")
                                        .font(WType.label(10.5, weight: .regular))
                                        .foregroundStyle(Ink.inkTertiary)
                                }
                            }
                            .tint(Ink.accent)
                            .card(padding: 14, radius: 16)

                            if voiceprints.profiles.isEmpty {
                                Text("화자 이름을 한 번 정하면 그 목소리가 기기에 저장되어 다음 녹음에서 자동으로 제안됩니다.")
                                    .font(WType.caption)
                                    .foregroundStyle(Ink.inkTertiary)
                                    .lineSpacing(3)
                                    .card(padding: 14, radius: 16)
                            } else {
                                VStack(spacing: 0) {
                                    ForEach(voiceprints.profiles) { profile in
                                        HStack(spacing: 10) {
                                            Circle()
                                                .fill(Ink.accent.opacity(0.7))
                                                .frame(width: 7, height: 7)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(profile.name)
                                                    .font(WType.label(13, weight: .medium))
                                                    .foregroundStyle(Ink.ink)
                                                Text("\(profile.sampleCount)회 등록 · \(profile.dimension)차원")
                                                    .font(WType.label(10.5, weight: .regular))
                                                    .foregroundStyle(Ink.inkTertiary)
                                            }
                                            Spacer()
                                            Button {
                                                voiceprints.delete(id: profile.id)
                                            } label: {
                                                Image(systemName: "xmark")
                                                    .font(.system(size: 10, weight: .bold))
                                                    .foregroundStyle(Ink.inkTertiary)
                                                    .frame(width: 26, height: 26)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                        .padding(.vertical, 10)
                                        if profile.id != voiceprints.profiles.last?.id {
                                            divider
                                        }
                                    }
                                }
                                .padding(.horizontal, 14)
                                .background(
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .fill(Ink.surface)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .strokeBorder(Ink.hairline, lineWidth: 1)
                                )
                            }
                        }

                        section("정보") {
                            VStack(alignment: .leading, spacing: 10) {
                                infoRow("버전", "1.0 (1)")
                                divider
                                infoRow("처리 방식", "100% 온디바이스")
                                divider
                                infoRow("결제", "1회 구매 · 구독 없음")
                            }
                            .padding(.horizontal, 14)
                            .background(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .fill(Ink.surface)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .strokeBorder(Ink.hairline, lineWidth: 1)
                            )

                            Text("Whisper large-v3 turbo (MIT) · pyannote community-1 / WeSpeaker (Apache-2.0, CC-BY-4.0)를 기기 안에서 실행합니다.")
                                .font(WType.label(10.5, weight: .regular))
                                .foregroundStyle(Ink.inkTertiary)
                                .lineSpacing(3)
                                .padding(.top, 2)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 18)
                }
            }
            .navigationTitle("설정")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("완료") { dismiss() }
                        .font(WType.label(14, weight: .semibold))
                        .foregroundStyle(Ink.ink)
                }
            }
        }
        .alert("모델을 삭제할까요?", isPresented: $showDeleteModels) {
            Button("삭제", role: .destructive) {
                models.deleteModels()
                refreshUsage()
            }
            Button("취소", role: .cancel) {}
        } message: {
            Text("다음 녹음 전에 다시 내려받아야 합니다. 녹음과 받아쓰기 기록은 지워지지 않습니다.")
        }
        .task {
            models.refresh()
            refreshUsage()
        }
    }

    // MARK: - Pieces

    private var divider: some View {
        Rectangle()
            .fill(Ink.hairline)
            .frame(height: 0.5)
    }

    private func section<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).metaLabel()
            content()
        }
    }

    private func modelLine(title: String, detail: String, status: ModelManager.Status) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(WType.label(13, weight: .medium))
                    .foregroundStyle(Ink.ink)
                Text(detail)
                    .font(WType.label(10.5, weight: .regular))
                    .foregroundStyle(Ink.inkTertiary)
            }
            Spacer()
            switch status {
            case .ready:
                Text("준비됨")
                    .font(WType.label(11.5, weight: .semibold))
                    .foregroundStyle(Ink.mint)
            case .downloading(let fraction, _):
                Text("\(Int(fraction * 100))%")
                    .font(WType.numeral(11.5, weight: .semibold))
                    .foregroundStyle(Ink.accent)
            case .failed:
                Text("오류")
                    .font(WType.label(11.5, weight: .semibold))
                    .foregroundStyle(Ink.danger)
            case .missing:
                Text("없음")
                    .font(WType.label(11.5, weight: .semibold))
                    .foregroundStyle(Ink.inkTertiary)
            case .checking:
                ProgressView().controlSize(.mini)
            }
        }
        .padding(.vertical, 12)
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(WType.label(13, weight: .medium))
                .foregroundStyle(Ink.ink)
            Spacer()
            Text(value)
                .font(WType.label(12, weight: .regular))
                .foregroundStyle(Ink.inkSecondary)
        }
        .padding(.vertical, 12)
    }

    private func refreshUsage() {
        let bytes = models.diskUsage()
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useGB]
        formatter.countStyle = .file
        modelUsage = bytes > 0 ? formatter.string(fromByteCount: bytes) : "—"
    }
}
