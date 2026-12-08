import SwiftUI

/// The only persistent chrome in the transcript: a thin transport bar.
struct PlayerBar: View {
    @ObservedObject var playback: PlaybackController
    var document: TranscriptDocument?
    var onClearFilter: () -> Void

    @State private var isScrubbing = false
    @State private var scrubFraction: Double = 0

    private var filterName: String? {
        guard let id = playback.filterSpeakerId else { return nil }
        return document?.displayName(for: id)
    }

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(Ink.hairline)
                .frame(height: 0.5)

            VStack(spacing: 10) {
                if let filterName, let id = playback.filterSpeakerId {
                    HStack(spacing: 6) {
                        SpeakerDot(speakerId: id, size: 6)
                        Text("\(filterName)만 듣는 중")
                            .font(WType.label(11.5, weight: .medium))
                            .foregroundStyle(Ink.inkSecondary)
                        Spacer()
                        Button {
                            onClearFilter()
                        } label: {
                            HStack(spacing: 3) {
                                Text("전체")
                                    .font(WType.label(11, weight: .semibold))
                                Image(systemName: "xmark")
                                    .font(.system(size: 8, weight: .bold))
                            }
                            .foregroundStyle(Ink.inkTertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }

                HStack(spacing: 14) {
                    Button {
                        playback.toggle()
                    } label: {
                        ZStack {
                            Circle()
                                .fill(Ink.ink)
                                .frame(width: 38, height: 38)
                            Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(Ink.paper)
                                .offset(x: playback.isPlaying ? 0 : 1)
                        }
                    }
                    .buttonStyle(.plain)

                    Text(TimeText.clock(isScrubbing ? scrubFraction * playback.duration : playback.currentTime))
                        .font(WType.numeral(11))
                        .foregroundStyle(Ink.inkSecondary)
                        .frame(width: 38, alignment: .leading)

                    scrubBar

                    Text(TimeText.clock(playback.duration))
                        .font(WType.numeral(11))
                        .foregroundStyle(Ink.inkTertiary)
                        .frame(width: 38, alignment: .trailing)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .padding(.bottom, 8)
            .background(Ink.paper)
        }
    }

    private var scrubBar: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let fraction = isScrubbing
                ? scrubFraction
                : (playback.duration > 0 ? playback.currentTime / playback.duration : 0)

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Ink.hairline)
                    .frame(height: 3)
                Capsule()
                    .fill(Ink.ink.opacity(0.75))
                    .frame(width: max(0, min(1, fraction)) * width, height: 3)
                Circle()
                    .fill(Ink.ink)
                    .frame(width: 9, height: 9)
                    .offset(x: max(0, min(1, fraction)) * width - 4.5)
            }
            .frame(height: 20)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        isScrubbing = true
                        scrubFraction = min(max(value.location.x / max(width, 1), 0), 1)
                    }
                    .onEnded { value in
                        let target = min(max(value.location.x / max(width, 1), 0), 1) * playback.duration
                        playback.seek(to: target, autoplay: playback.isPlaying)
                        isScrubbing = false
                    }
            )
        }
        .frame(height: 20)
    }
}

// MARK: - Rename

struct SpeakerRenameSheet: View {
    var currentName: String
    var suggestion: String?
    var onSave: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text: String = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("화자 이름")
                .font(WType.display(19))
                .foregroundStyle(Ink.ink)
                .padding(.top, 22)

            Text("이름을 정하면 목소리 지문이 기기에 저장되어\n다음 녹음에서 같은 목소리를 자동으로 제안합니다.")
                .font(WType.caption)
                .foregroundStyle(Ink.inkSecondary)
                .lineSpacing(3)

            TextField("이름 입력", text: $text)
                .font(WType.body)
                .textFieldStyle(.plain)
                .padding(.horizontal, 14)
                .padding(.vertical, 13)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Ink.surface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Ink.hairline, lineWidth: 1)
                )
                .focused($focused)
                .submitLabel(.done)
                .onSubmit(save)

            if let suggestion, !suggestion.isEmpty, suggestion != text {
                Button {
                    text = suggestion
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "waveform.badge.mic")
                            .font(.system(size: 10, weight: .semibold))
                        Text("지문 제안: \(suggestion)")
                            .font(WType.label(11.5, weight: .medium))
                    }
                    .foregroundStyle(Ink.accent)
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 10) {
                Button("취소") { dismiss() }
                    .buttonStyle(QuietButtonStyle())
                Button("저장", action: save)
                    .buttonStyle(PrimaryButtonStyle(enabled: !text.trimmingCharacters(in: .whitespaces).isEmpty))
                    .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.top, 4)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 24)
        .background(Ink.paper)
        .onAppear {
            text = currentName
            focused = true
        }
    }

    private func save() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onSave(trimmed)
        dismiss()
    }
}

// MARK: - Merge / swap

struct SpeakerLinkSheet: View {
    enum Mode: String, CaseIterable {
        case merge = "병합"
        case swap = "순서 바꾸기"
    }

    var mode: Mode
    var current: SpeakerTarget
    var others: [String]
    var document: TranscriptDocument?
    var onPick: (String, Mode) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedMode: Mode

    init(
        mode: Mode,
        current: SpeakerTarget,
        others: [String],
        document: TranscriptDocument?,
        onPick: @escaping (String, Mode) -> Void
    ) {
        self.mode = mode
        self.current = current
        self.others = others
        self.document = document
        self.onPick = onPick
        _selectedMode = State(initialValue: mode)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("\(displayName(current.speakerId)) 처리")
                .font(WType.display(19))
                .foregroundStyle(Ink.ink)
                .padding(.top, 22)

            Picker("", selection: $selectedMode) {
                ForEach(Mode.allCases, id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            Text(selectedMode == .merge
                 ? "두 화자가 사실 같은 사람일 때 하나로 합칩니다. 발화 순서와 타임스탬프는 그대로 유지돼요."
                 : "두 화자의 이름과 발화가 서로 자리를 바꿉니다. 화자 분리가 뒤집혔을 때 한 번에 고칠 수 있어요.")
                .font(WType.caption)
                .foregroundStyle(Ink.inkSecondary)
                .lineSpacing(3)

            ScrollView {
                VStack(spacing: 8) {
                    if others.isEmpty {
                        Text("함께 묶을 다른 화자가 없습니다.")
                            .font(WType.caption)
                            .foregroundStyle(Ink.inkTertiary)
                            .padding(.vertical, 24)
                    }
                    ForEach(others, id: \.self) { speakerId in
                        Button {
                            onPick(speakerId, selectedMode)
                            dismiss()
                        } label: {
                            HStack(spacing: 10) {
                                SpeakerDot(speakerId: speakerId, size: 8)
                                Text(displayName(speakerId))
                                    .font(WType.label(14, weight: .medium))
                                    .foregroundStyle(Ink.ink)
                                Spacer()
                                Image(systemName: "arrow.left.arrow.right")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Ink.inkTertiary)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 13)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(Ink.surface)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(Ink.hairline, lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 20)
        .background(Ink.paper)
    }

    private func displayName(_ speakerId: String) -> String {
        document?.displayName(for: speakerId) ?? DiarizedUtterance.defaultDisplayName(for: speakerId)
    }
}
