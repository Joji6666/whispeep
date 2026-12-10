import SwiftData
import SwiftUI

struct TranscriptView: View {
    @EnvironmentObject private var env: AppEnvironment
    @EnvironmentObject private var processing: ProcessingService
    @EnvironmentObject private var models: ModelManager
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    @Bindable var recording: Recording

    @StateObject private var playback = PlaybackController()

    @State private var isProcessing = false
    @State private var errorText: String?
    @State private var renameTarget: SpeakerTarget?
    @State private var linkTarget: SpeakerTarget?
    @State private var showShare = false
    @State private var shareItems: [Any] = []
    @State private var showDeleteConfirm = false

    private var document: TranscriptDocument? { recording.document }

    var body: some View {
        ZStack {
            Ink.paper.ignoresSafeArea()

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        header
                            .padding(.horizontal, 20)
                            .padding(.top, 6)
                            .padding(.bottom, 18)

                        if isProcessing {
                            ProcessingCard(
                                stage: processing.stage,
                                progress: processing.progress,
                                startedAt: processing.stageStartedAt
                            )
                            .padding(.horizontal, 20)
                        } else if let errorText {
                            failureCard(errorText)
                                .padding(.horizontal, 20)
                        } else if let document {
                            speakerStrip(document)
                                .padding(.bottom, 6)

                            transcriptBody(document)
                                .padding(.horizontal, 20)
                        }
                    }
                    .padding(.bottom, 28)
                }
                .onChange(of: playback.activeUtteranceId) { _, newValue in
                    guard playback.isPlaying, let newValue else { return }
                    withAnimation(.easeInOut(duration: 0.35)) {
                        proxy.scrollTo(newValue, anchor: .center)
                    }
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        share()
                    } label: {
                        Label("텍스트 공유", systemImage: "square.and.arrow.up")
                    }
                    Button {
                        UIPasteboard.general.string = document?.plainText ?? ""
                    } label: {
                        Label("전체 복사", systemImage: "doc.on.doc")
                    }
                    if let document {
                        Button {
                            copySpeaker(document, filter: playback.filterSpeakerId)
                        } label: {
                            Label(playback.filterSpeakerId == nil ? "화자별로 복사" : "이 화자만 복사", systemImage: "person.text.rectangle")
                        }
                    }
                    Divider()
                    Button(role: .destructive) {
                        showDeleteConfirm = true
                    } label: {
                        Label("녹음 삭제", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Ink.inkSecondary)
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if document != nil && !isProcessing {
                PlayerBar(
                    playback: playback,
                    document: document,
                    onClearFilter: { playback.filterSpeakerId = nil }
                )
            }
        }
        .sheet(item: $renameTarget) { target in
            SpeakerRenameSheet(
                currentName: document?.displayName(for: target.speakerId) ?? "",
                suggestion: document?.utterances.first(where: { $0.speakerId == target.speakerId })?.suggestedName,
                onSave: { newName in
                    applyRename(speakerId: target.speakerId, name: newName)
                }
            )
            .presentationDetents([.height(260)])
        }
        .sheet(item: $linkTarget) { target in
            SpeakerLinkSheet(
                mode: .merge,
                current: target,
                others: otherSpeakers(excluding: target.speakerId),
                document: document,
                onPick: { otherId, mode in
                    if mode == .merge {
                        applyMerge(source: target.speakerId, target: otherId)
                    } else {
                        applySwap(first: target.speakerId, second: otherId)
                    }
                }
            )
            .presentationDetents([.medium])
        }
        .sheet(isPresented: $showShare) {
            ShareSheet(items: shareItems)
        }
        .alert("녹음을 삭제할까요?", isPresented: $showDeleteConfirm) {
            Button("삭제", role: .destructive) { deleteRecording() }
            Button("취소", role: .cancel) {}
        } message: {
            Text("오디오와 받아쓰기 기록이 기기에서 함께 지워집니다.")
        }
        .task {
            if recording.status == .processing, !isProcessing {
                await runPipeline()
            } else if let document {
                // Recordings analysed before the no-speech guard existed can hold an
                // empty document marked ready. Show the reason instead of a blank page.
                if document.utterances.isEmpty {
                    errorText = PipelineError.noSpeech.errorDescription
                } else {
                    attachPlayback(document)
                }
            } else if recording.status == .failed {
                errorText = recording.errorMessage ?? "분석하지 못했어요."
            }
        }
        .onDisappear {
            playback.unload()
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("제목", text: Binding(
                get: { recording.title },
                set: { newValue in
                    recording.title = newValue
                }
            ))
            .font(WType.display(25))
            .foregroundStyle(Ink.ink)
            .textFieldStyle(.plain)
            .submitLabel(.done)

            HStack(spacing: 7) {
                Text(TimeText.dayLabel(recording.createdAt))
                Text("·")
                Text(TimeText.timeOfDay(recording.createdAt))
                Text("·")
                Text(TimeText.clock(recording.duration))
                if let label = recording.languageLabel {
                    Text("·")
                    Text(label)
                }
            }
            .font(WType.caption)
            .foregroundStyle(Ink.inkTertiary)

            if let document, document.utterances.count > 0 {
                HStack(spacing: 6) {
                    ForEach(document.speakerIds, id: \.self) { speakerId in
                        SpeakerDot(speakerId: speakerId, size: 6)
                    }
                    Text("화자 \(document.speakerIds.count)명")
                        .font(WType.numeral(11))
                        .foregroundStyle(Ink.inkTertiary)
                }
                .padding(.top, 2)
            }
        }
    }

    // MARK: - Speaker strip

    private func speakerStrip(_ document: TranscriptDocument) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                SpeakerPill(
                    name: "전체",
                    speakerId: "all",
                    isSelected: playback.filterSpeakerId == nil
                ) {
                    playback.filterSpeakerId = nil
                }

                ForEach(document.speakerIds, id: \.self) { speakerId in
                    SpeakerPill(
                        name: document.displayName(for: speakerId),
                        speakerId: speakerId,
                        isSelected: playback.filterSpeakerId == speakerId
                    ) {
                        playback.filterSpeakerId = playback.filterSpeakerId == speakerId ? nil : speakerId
                    }
                    .onLongPressGesture(minimumDuration: 0.3) {
                        renameTarget = SpeakerTarget(speakerId: speakerId)
                    }
                    .contextMenu {
                        Button {
                            renameTarget = SpeakerTarget(speakerId: speakerId)
                        } label: {
                            Label("이름 변경", systemImage: "pencil")
                        }
                        Button {
                            linkTarget = SpeakerTarget(speakerId: speakerId)
                        } label: {
                            Label("병합 / 순서 바꾸기", systemImage: "arrow.triangle.merge")
                        }
                        Button {
                            playback.filterSpeakerId = speakerId
                        } label: {
                            Label("이 화자만 듣기", systemImage: "headphones")
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 4)
        }
    }

    // MARK: - Transcript

    private func transcriptBody(_ document: TranscriptDocument) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(document.utterances) { utterance in
                if let marker = utterance.silenceBefore {
                    SilenceRow(marker: marker)
                        .padding(.vertical, 8)
                }

                UtteranceRow(
                    utterance: utterance,
                    isActive: playback.activeUtteranceId == utterance.id,
                    isDimmed: playback.filterSpeakerId != nil
                        && playback.filterSpeakerId != utterance.speakerId
                ) {
                    playback.play(utterance: utterance)
                }
                .id(utterance.id)
                .contextMenu {
                    Button {
                        playback.play(utterance: utterance)
                    } label: {
                        Label("이 지점부터 재생", systemImage: "play.fill")
                    }
                    Button {
                        playback.filterSpeakerId = utterance.speakerId
                    } label: {
                        Label("\(document.displayName(for: utterance.speakerId))만 듣기", systemImage: "headphones")
                    }
                    Divider()
                    Button {
                        renameTarget = SpeakerTarget(speakerId: utterance.speakerId)
                    } label: {
                        Label("화자 이름 변경", systemImage: "pencil")
                    }
                    Button {
                        linkTarget = SpeakerTarget(speakerId: utterance.speakerId)
                    } label: {
                        Label("병합 / 순서 바꾸기", systemImage: "arrow.triangle.merge")
                    }
                    Button {
                        UIPasteboard.general.string = "\(utterance.speakerName): \(utterance.text)"
                    } label: {
                        Label("이 발화 복사", systemImage: "doc.on.doc")
                    }
                }
            }
        }
    }

    private func failureCard(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Ink.danger)
                Text("분석하지 못했어요")
                    .font(WType.label(14, weight: .semibold))
                    .foregroundStyle(Ink.ink)
            }
            Text(message)
                .font(WType.caption)
                .foregroundStyle(Ink.inkSecondary)
                .lineSpacing(3)

            Button {
                Task { await runPipeline() }
            } label: {
                Text("다시 시도")
            }
            .buttonStyle(QuietButtonStyle())
        }
        .card(padding: 16, radius: 18)
    }

    // MARK: - Processing

    private func runPipeline() async {
        guard !isProcessing else { return }
        isProcessing = true
        errorText = nil
        recording.status = .processing
        try? context.save()

        let languageCode = UserDefaults.standard.string(forKey: "whispeep.language") ?? "auto"
        let option = LanguageOption.all.first(where: { $0.code == languageCode }) ?? .auto
        let expectedSpeakers = UserDefaults.standard.integer(forKey: "whispeep.speakers")

        do {
            let knownDuration = recording.duration
            let result = try await processing.process(
                audioURL: recording.audioURL,
                languageCode: option.whisperCode,
                expectedSpeakers: expectedSpeakers > 1 ? expectedSpeakers : nil,
                modelManager: models
            )
            recording.document = result
            // The file length is the truth. Whisper pads its last window with zeros
            // and can report an end time past the end of the file, which used to
            // stretch a 12s clip to 29s. Only fall back to it when the probe failed.
            if knownDuration <= 0, let last = result.utterances.last {
                recording.duration = last.endTime
            }
            recording.status = .ready
            try? context.save()
            attachPlayback(result)
            #if DEBUG
            logTranscriptSummary(result)
            #endif
        } catch {
            recording.status = .failed
            recording.errorMessage = error.localizedDescription
            errorText = error.localizedDescription
            try? context.save()
        }

        isProcessing = false
    }

    #if DEBUG
    /// One line with the finished transcript, so a run on a real device can be
    /// checked from the console — `devicectl` cannot take a screenshot.
    private func logTranscriptSummary(_ document: TranscriptDocument) {
        guard ProcessInfo.processInfo.arguments.contains("-whispeep.debug-timing") else { return }

        var counts: [String: Int] = [:]
        for utterance in document.utterances { counts[utterance.speakerId, default: 0] += 1 }
        let speakers = document.speakerIds.map { id in
            let name = document.utterances.first { $0.speakerId == id }?.speakerName ?? id
            return "\(name)=\(counts[id] ?? 0)"
        }.joined(separator: " ")

        FileHandle.standardError.write(Data(
            "transcript: \(document.utterances.count)발화 · \(document.speakerIds.count)명 · \(speakers)\n".utf8
        ))
    }
    #endif

    private func attachPlayback(_ document: TranscriptDocument) {
        guard FileManager.default.fileExists(atPath: recording.audioURL.path) else { return }
        playback.load(
            url: recording.audioURL,
            utterances: document.utterances,
            gains: TranscriptEditor.gains(for: document)
        )
    }

    // MARK: - Edits

    private func applyRename(speakerId: String, name: String) {
        guard var updated = document else { return }
        updated = TranscriptEditor.rename(document: updated, speakerId: speakerId, to: name)
        commit(updated)
        // Remember this voice locally so the name gets suggested next time.
        env.voiceprints.enrollOrUpdate(name: name, embedding: updated.speakerEmbeddings[speakerId])
    }

    private func applyMerge(source: String, target: String) {
        guard var updated = document else { return }
        updated = TranscriptEditor.merge(document: updated, sourceId: source, targetId: target)
        if playback.filterSpeakerId == source {
            playback.filterSpeakerId = target
        }
        commit(updated)
    }

    private func applySwap(first: String, second: String) {
        guard var updated = document else { return }
        updated = TranscriptEditor.swap(document: updated, first: first, second: second)
        commit(updated)
    }

    private func commit(_ updated: TranscriptDocument) {
        recording.document = updated
        try? context.save()
        playback.attach(utterances: updated.utterances)
        if let filter = playback.filterSpeakerId,
           !updated.speakerIds.contains(filter) {
            playback.filterSpeakerId = nil
        }
    }

    private func otherSpeakers(excluding speakerId: String) -> [String] {
        document?.speakerIds.filter { $0 != speakerId } ?? []
    }

    private func share() {
        guard let document else { return }
        shareItems = [TranscriptEditor.plainText(document: document, title: recording.title)]
        showShare = true
    }

    private func copySpeaker(_ document: TranscriptDocument, filter: String?) {
        let lines = document.utterances
            .filter { filter == nil || $0.speakerId == filter }
            .map { "\($0.speakerName) [\(TimeText.clock($0.startTime))] \($0.text)" }
        UIPasteboard.general.string = lines.joined(separator: "\n")
    }

    private func deleteRecording() {
        playback.unload()
        RecordingStorage.deleteAudio(named: recording.audioFileName)
        context.delete(recording)
        try? context.save()
        dismiss()
    }
}

// MARK: - Target wrapper

struct SpeakerTarget: Identifiable, Hashable {
    let speakerId: String
    var id: String { speakerId }
}

// MARK: - Utterance row

struct UtteranceRow: View {
    var utterance: DiarizedUtterance
    var isActive: Bool
    var isDimmed: Bool
    var onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(alignment: .top, spacing: 12) {
                // Left rail: time + connector
                VStack(spacing: 4) {
                    Text(TimeText.clock(utterance.startTime))
                        .font(WType.mono)
                        .foregroundStyle(isActive ? Ink.accent : Ink.inkTertiary)
                    Circle()
                        .fill(SpeakerPalette.color(for: utterance.speakerId))
                        .frame(width: 6, height: 6)
                        .opacity(isActive ? 1 : 0.55)
                }
                .frame(width: 44, alignment: .leading)
                .padding(.top, 3)

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(utterance.speakerName)
                            .font(WType.label(12, weight: .semibold))
                            .foregroundStyle(SpeakerPalette.color(for: utterance.speakerId))
                        if utterance.suggestedName != nil {
                            Text("지문 제안")
                                .font(WType.label(9.5, weight: .semibold))
                                .foregroundStyle(Ink.accent)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Ink.accentSoft))
                        }
                        if let pace = utterance.pace, pace.isFastPace {
                            PaceBadge(metrics: pace)
                        }
                    }

                    Text(utterance.text)
                        .font(WType.body)
                        .foregroundStyle(Ink.ink)
                        .lineSpacing(5)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 0)
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 12)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(isActive ? Ink.accentSoft.opacity(0.55) : Color.clear)
            )
            .opacity(isDimmed ? 0.32 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.2), value: isActive)
    }
}

// MARK: - Processing card

struct ProcessingCard: View {
    var stage: ProcessingStage
    var progress: Double
    var startedAt: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ChickMark(size: 30, animated: true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(stage.title)
                        .font(WType.label(14, weight: .semibold))
                        .foregroundStyle(Ink.ink)
                    Text(stage.detail)
                        .font(WType.caption)
                        .foregroundStyle(Ink.inkSecondary)
                }
                Spacer()
                trailingReadout
            }

            if stage == .transcribing {
                ProgressView()
                    .progressViewStyle(.linear)
                    .tint(Ink.accent)
            } else {
                ThinProgressBar(value: progress)
            }

            Text(stage == .transcribing
                 ? "받아쓰기는 진행률을 알 수 없어 지난 시간을 보여줘요."
                 : "처음 분석은 모델을 준비하느라 조금 더 걸릴 수 있어요.")
                .font(WType.label(11, weight: .regular))
                .foregroundStyle(Ink.inkTertiary)
        }
        .card(padding: 16, radius: 18)
    }

    /// Transcription has no progress signal, so a running clock replaces the
    /// percentage — a bar frozen at 62% reads as "the app is hung".
    @ViewBuilder
    private var trailingReadout: some View {
        if stage == .transcribing {
            TimelineView(.periodic(from: startedAt, by: 1)) { context in
                Text(TimeText.clock(max(0, context.date.timeIntervalSince(startedAt))))
                    .font(WType.numeral(13, weight: .semibold))
                    .foregroundStyle(Ink.accent)
                    .monospacedDigit()
            }
        } else {
            Text("\(Int(progress * 100))%")
                .font(WType.numeral(13, weight: .semibold))
                .foregroundStyle(Ink.accent)
        }
    }
}
