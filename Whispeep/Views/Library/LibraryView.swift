import AVFoundation
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @EnvironmentObject private var env: AppEnvironment
    @EnvironmentObject private var models: ModelManager
    @Environment(\.modelContext) private var context

    @Query(sort: \Recording.createdAt, order: .reverse) private var recordings: [Recording]

    @State private var path: [UUID] = []
    @State private var showRecorder = false
    @State private var showSettings = false
    @State private var showSetup = false
    @State private var showImporter = false
    @State private var pendingRecordingID: UUID?
    @State private var shareItems: [Any] = []
    @State private var showShare = false
    @State private var importError: String?

    var body: some View {
        NavigationStack(path: $path) {
            ZStack {
                Ink.paper.ignoresSafeArea()

                if recordings.isEmpty {
                    EmptyLibraryView(
                        onRecord: startRecording,
                        onImport: { showImporter = true }
                    )
                } else {
                    recordingList
                }
            }
            .safeAreaInset(edge: .bottom) {
                if !recordings.isEmpty {
                    recordBar
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: UUID.self) { id in
                if let recording = recordings.first(where: { $0.id == id }) {
                    TranscriptView(recording: recording)
                        .whispeepEnvironment(env)
                } else {
                    Text("녹음을 찾을 수 없습니다.")
                        .foregroundStyle(Ink.inkSecondary)
                }
            }
        }
        .sheet(isPresented: $showRecorder, onDismiss: pushPendingRecording) {
            RecordView { recordingID in
                pendingRecordingID = recordingID
                showRecorder = false
            }
            .whispeepEnvironment(env)
        }
        .sheet(isPresented: $showSettings) {
            SettingsView()
                .whispeepEnvironment(env)
        }
        .sheet(isPresented: $showSetup) {
            ModelSetupView(allowSkip: true) { showSetup = false }
                .whispeepEnvironment(env)
        }
        .sheet(isPresented: $showShare) {
            ShareSheet(items: shareItems)
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.audio, .movie, .mpeg4Audio, .wav, .mp3],
            allowsMultipleSelection: false
        ) { result in
            handleImport(result)
        }
        .alert("가져오기 실패", isPresented: Binding(
            get: { importError != nil },
            set: { if !$0 { importError = nil } }
        )) {
            Button("확인", role: .cancel) { importError = nil }
        } message: {
            Text(importError ?? "")
        }
        .task {
            models.refresh()
            #if DEBUG
            seedDemoIfRequested()
            presentDebugScreenIfRequested()
            openLatestIfRequested()
            #endif
        }
    }

    #if DEBUG
    /// Opens a sheet without tapping, for screenshot-based checks.
    private func presentDebugScreenIfRequested() {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-show-settings") { showSettings = true }
        if args.contains("-show-recorder") { showRecorder = true }
        if args.contains("-show-setup") { showSetup = true }
    }

    /// Debug-only hook that lands on the newest recording's transcript:
    /// `-open-latest`. `devicectl` can launch an app on a real device but cannot
    /// tap it, so this is how a recording that already exists on the phone gets
    /// opened (and measured) without touching the screen.
    ///
    /// Add `-reprocess` to re-run the pipeline on that audio. It duplicates the
    /// recording instead of resetting it, so a failed run cannot destroy the
    /// transcript the user already has.
    private func openLatestIfRequested() {
        let args = ProcessInfo.processInfo.arguments
        // Skip the copies this hook makes itself, otherwise a second run would
        // duplicate "(재분석) (재분석)" and measure the copy instead of the source.
        let candidates = recordings.filter { !$0.title.hasSuffix("(재분석)") }
        guard args.contains("-open-latest"), let latest = candidates.first else { return }

        var target = latest
        if args.contains("-reprocess") {
            let title = "\(latest.title) (재분석)"
            if let existing = recordings.first(where: { $0.title == title }) {
                // Reuse the copy from the previous run: resetting it keeps the
                // library from filling up with duplicates on every measurement.
                existing.status = .processing
                existing.transcriptData = nil
                existing.errorMessage = nil
                try? context.save()
                target = existing
            } else {
                let fileName = RecordingStorage.newAudioFileName(ext: latest.audioURL.pathExtension)
                let destination = RecordingStorage.audioDirectory.appendingPathComponent(fileName)
                guard (try? FileManager.default.copyItem(at: latest.audioURL, to: destination)) != nil else {
                    return
                }
                let copy = Recording(
                    title: title,
                    duration: latest.duration,
                    audioFileName: fileName,
                    speakerCount: latest.speakerCount,
                    languageLabel: latest.languageLabel
                )
                context.insert(copy)
                try? context.save()
                target = copy
            }
        }

        FileHandle.standardError.write(Data(String(
            format: "debug: open-latest → %@ %.1fs (%@)\n",
            latest.title, latest.duration, latest.status.rawValue
        ).utf8))

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            path.append(target.id)
        }
    }

    /// Debug-only hook so automated runs can push a sample recording in and land
    /// on the transcript: launch with `-demo-audio <file-in-Documents>`.
    private func seedDemoIfRequested() {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "-demo-audio"), index + 1 < args.count else { return }
        guard recordings.isEmpty else { return }

        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let source = docs.appendingPathComponent(args[index + 1])
        guard FileManager.default.fileExists(atPath: source.path) else { return }

        let fileName = RecordingStorage.newAudioFileName(ext: source.pathExtension)
        let destination = RecordingStorage.audioDirectory.appendingPathComponent(fileName)
        try? FileManager.default.copyItem(at: source, to: destination)

        let recording = Recording(
            title: "회의 — 화자 분리 테스트",
            createdAt: Date(),
            duration: AudioDurationProbe.duration(of: destination),
            audioFileName: fileName
        )
        context.insert(recording)
        try? context.save()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            path.append(recording.id)
        }
    }
    #endif

    // MARK: - List

    private var recordingList: some View {
        List {
            Section {
                ForEach(recordings) { recording in
                    Button {
                        path.append(recording.id)
                    } label: {
                        RecordingRow(recording: recording)
                    }
                    .buttonStyle(.plain)
                    .listRowInsets(EdgeInsets(top: 2, leading: 20, bottom: 2, trailing: 20))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) {
                            delete(recording)
                        } label: {
                            Label("삭제", systemImage: "trash")
                        }
                        Button {
                            share(recording)
                        } label: {
                            Label("공유", systemImage: "square.and.arrow.up")
                        }
                        .tint(Ink.inkSecondary)
                    }
                    .contextMenu {
                        Button {
                            share(recording)
                        } label: {
                            Label("텍스트 공유", systemImage: "square.and.arrow.up")
                        }
                        Button(role: .destructive) {
                            delete(recording)
                        } label: {
                            Label("삭제", systemImage: "trash")
                        }
                    }
                }
            } header: {
                header
                    .textCase(nil)
                    .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 10, trailing: 20))
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Ink.paper)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 9) {
                ChickMark(size: 24)
                Text("Whispeep")
                    .font(WType.display(25))
                    .foregroundStyle(Ink.ink)
                Spacer()
                Button {
                    showSettings = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Ink.inkSecondary)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(Ink.surface))
                        .overlay(Circle().strokeBorder(Ink.hairline, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 6) {
                Text("\(recordings.count)개의 기록")
                    .font(WType.caption)
                    .foregroundStyle(Ink.inkSecondary)
                Text("·")
                    .font(WType.caption)
                    .foregroundStyle(Ink.inkTertiary)
                Text("기기 안에서만")
                    .font(WType.caption)
                    .foregroundStyle(Ink.inkTertiary)
            }
            .padding(.bottom, 2)
        }
        .padding(.top, 8)
    }

    private var recordBar: some View {
        VStack(spacing: 0) {
            LinearGradient(
                colors: [Ink.paper.opacity(0), Ink.paper],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 18)

            HStack(spacing: 12) {
                Button {
                    showImporter = true
                } label: {
                    Image(systemName: "square.and.arrow.down")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(Ink.inkSecondary)
                        .frame(width: 46, height: 46)
                        .background(Circle().fill(Ink.surface))
                        .overlay(Circle().strokeBorder(Ink.hairline, lineWidth: 1))
                }
                .buttonStyle(.plain)

                Button(action: startRecording) {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(Ink.beak)
                            .frame(width: 9, height: 9)
                        Text("녹음")
                            .font(WType.label(15, weight: .semibold))
                            .foregroundStyle(Ink.paper)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 15)
                    .background(
                        Capsule().fill(Ink.ink)
                    )
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 10)
            .background(Ink.paper)
        }
    }

    // MARK: - Actions

    private func startRecording() {
        guard models.isReady else {
            showSetup = true
            return
        }
        showRecorder = true
    }

    private func pushPendingRecording() {
        guard let id = pendingRecordingID else { return }
        pendingRecordingID = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            path.append(id)
        }
    }

    private func delete(_ recording: Recording) {
        RecordingStorage.deleteAudio(named: recording.audioFileName)
        context.delete(recording)
        try? context.save()
    }

    private func share(_ recording: Recording) {
        guard let document = recording.document else { return }
        let text = TranscriptEditor.plainText(document: document, title: recording.title)
        shareItems = [text]
        showShare = true
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            importError = error.localizedDescription
        case .success(let urls):
            guard let url = urls.first else { return }
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }

            let ext = url.pathExtension.isEmpty ? "m4a" : url.pathExtension
            let fileName = RecordingStorage.newAudioFileName(ext: ext)
            let destination = RecordingStorage.audioDirectory.appendingPathComponent(fileName)
            do {
                if FileManager.default.fileExists(atPath: destination.path) {
                    try FileManager.default.removeItem(at: destination)
                }
                try FileManager.default.copyItem(at: url, to: destination)
            } catch {
                importError = error.localizedDescription
                return
            }

            let duration = AudioDurationProbe.duration(of: destination)
            let title = url.deletingPathExtension().lastPathComponent
            let recording = Recording(
                title: title.isEmpty ? "가져온 오디오" : title,
                duration: duration,
                audioFileName: fileName
            )
            context.insert(recording)
            try? context.save()

            guard models.isReady else {
                showSetup = true
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                path.append(recording.id)
            }
        }
    }
}

// MARK: - Row

struct RecordingRow: View {
    var recording: Recording

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(recording.title)
                    .font(WType.label(15.5, weight: .semibold))
                    .foregroundStyle(Ink.ink)
                    .lineLimit(1)

                HStack(spacing: 7) {
                    Text(TimeText.dayLabel(recording.createdAt))
                    Text("·")
                    Text(TimeText.clock(recording.duration))
                    if recording.status == .ready, recording.speakerCount > 0 {
                        Text("·")
                        Text("화자 \(recording.speakerCount)")
                    }
                }
                .font(WType.caption)
                .foregroundStyle(Ink.inkTertiary)

                if recording.status == .processing {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.mini)
                        Text("정리 중")
                            .font(WType.label(11, weight: .medium))
                    }
                    .foregroundStyle(Ink.accent)
                    .padding(.top, 1)
                } else if recording.status == .failed {
                    Text("분석 실패")
                        .font(WType.label(11, weight: .medium))
                        .foregroundStyle(Ink.danger)
                        .padding(.top, 1)
                } else if !recording.snippet.isEmpty {
                    Text(recording.snippet)
                        .font(WType.caption)
                        .foregroundStyle(Ink.inkSecondary)
                        .lineLimit(1)
                        .padding(.top, 1)
                }
            }

            Spacer(minLength: 8)

            MiniWaveform(seed: UInt64(bitPattern: Int64(recording.id.hashValue)))
                .opacity(recording.status == .ready ? 1 : 0.35)

            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Ink.inkTertiary.opacity(0.7))
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Ink.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Ink.hairline, lineWidth: 1)
        )
        .contentShape(Rectangle())
    }
}

// MARK: - Share sheet

struct ShareSheet: UIViewControllerRepresentable {
    var items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - Duration probe

enum AudioDurationProbe {
    static func duration(of url: URL) -> TimeInterval {
        guard let file = try? AVAudioFile(forReading: url) else { return 0 }
        let sampleRate = file.processingFormat.sampleRate
        guard sampleRate > 0 else { return 0 }
        return Double(file.length) / sampleRate
    }
}