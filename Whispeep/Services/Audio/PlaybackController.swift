import AVFoundation
import Foundation

/// Plays a recording and can restrict playback to one speaker's ranges.
///
/// When a filter is active the player jumps over everyone else's turns, so you
/// hear only the selected person. Volume is nudged per speaker (never above 1.0)
/// to soften the level differences a phone mic picks up in a room.
@MainActor
final class PlaybackController: NSObject, ObservableObject {
    struct Range {
        let utteranceId: UUID
        let speakerId: String
        let start: TimeInterval
        let end: TimeInterval
    }

    @Published private(set) var isPlaying = false
    @Published private(set) var currentTime: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var activeSpeakerId: String?
    @Published private(set) var activeUtteranceId: UUID?
    @Published var filterSpeakerId: String? {
        didSet { rebuildRanges() }
    }

    private var player: AVAudioPlayer?
    private var timer: Timer?
    private var allRanges: [Range] = []
    private var activeRanges: [Range] = []
    private var rangeIndex = 0
    private var gains: [String: Float] = [:]

    func load(url: URL, utterances: [DiarizedUtterance], gains: [String: Float]) {
        stop()
        guard let player = try? AVAudioPlayer(contentsOf: url) else { return }
        player.delegate = self
        player.prepareToPlay()
        self.player = player
        duration = player.duration
        currentTime = 0
        self.gains = gains
        allRanges = utterances
            .map { Range(utteranceId: $0.id, speakerId: $0.speakerId, start: $0.startTime, end: $0.endTime) }
            .sorted { $0.start < $1.start }
        rebuildRanges()
    }

    func unload() {
        stop()
        player = nil
        allRanges = []
        activeRanges = []
        duration = 0
        currentTime = 0
        activeSpeakerId = nil
        activeUtteranceId = nil
    }

    private func rebuildRanges() {
        if let filterSpeakerId {
            activeRanges = allRanges.filter { $0.speakerId == filterSpeakerId }
        } else {
            activeRanges = allRanges
        }
        rangeIndex = 0
    }

    // MARK: - Transport

    func toggle() {
        isPlaying ? pause() : play()
    }

    func play() {
        guard let player else { return }
        activateSession()
        if player.currentTime >= player.duration - 0.05 {
            player.currentTime = 0
        }
        if filterSpeakerId != nil {
            // Snap to the nearest selected range that starts at or after now.
            syncToFilter(from: player.currentTime)
        }
        applyGain(at: player.currentTime)
        player.play()
        isPlaying = true
        startTimer()
    }

    func pause() {
        player?.pause()
        isPlaying = false
        stopTimer()
    }

    func stop() {
        player?.stop()
        player?.currentTime = 0
        isPlaying = false
        stopTimer()
        currentTime = 0
        activeSpeakerId = nil
        activeUtteranceId = nil
    }

    /// Seek and keep playing if we were playing.
    func seek(to time: TimeInterval, autoplay: Bool = true) {
        guard let player else { return }
        let clamped = min(max(time, 0), max(player.duration - 0.02, 0))
        player.currentTime = clamped
        currentTime = clamped
        if filterSpeakerId != nil {
            syncToFilter(from: clamped)
        }
        applyGain(at: player.currentTime)
        if autoplay {
            if !isPlaying { play() } else { player.play() }
        }
    }

    func play(utterance: DiarizedUtterance) {
        if filterSpeakerId != nil && filterSpeakerId != utterance.speakerId {
            filterSpeakerId = utterance.speakerId
        }
        seek(to: utterance.startTime)
    }

    // MARK: - Internals

    private func syncToFilter(from time: TimeInterval) {
        guard !activeRanges.isEmpty else { return }
        if let index = activeRanges.firstIndex(where: { time >= $0.start - 0.05 && time <= $0.end }) {
            rangeIndex = index
            return
        }
        if let next = activeRanges.firstIndex(where: { $0.start > time }) {
            rangeIndex = next
            player?.currentTime = activeRanges[next].start
            currentTime = activeRanges[next].start
        } else {
            rangeIndex = 0
            player?.currentTime = activeRanges[0].start
            currentTime = activeRanges[0].start
        }
    }

    private func applyGain(at time: TimeInterval) {
        guard let player else { return }
        guard let speakerId = speakerId(at: time) else { return }
        let level = gains[speakerId] ?? 1
        // Louder speakers get pulled down slightly; quiet ones stay at unity.
        let volume = min(max(level, 0.78), 1.0)
        player.volume = volume
        activeSpeakerId = speakerId
    }

    private func speakerId(at time: TimeInterval) -> String? {
        if let filterSpeakerId { return filterSpeakerId }
        return allRanges.last(where: { $0.start <= time })?.speakerId
    }

    private func startTimer() {
        stopTimer()
        let timer = Timer(timeInterval: 1.0 / 20.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        guard let player else { return }
        currentTime = player.currentTime

        if let filterSpeakerId {
            guard !activeRanges.isEmpty else { return }
            if rangeIndex >= activeRanges.count { rangeIndex = 0 }
            let range = activeRanges[rangeIndex]
            if player.currentTime >= range.end - 0.02 {
                rangeIndex += 1
                if rangeIndex >= activeRanges.count {
                    // Finished the last selected range.
                    player.pause()
                    player.currentTime = 0
                    currentTime = 0
                    isPlaying = false
                    stopTimer()
                    return
                }
                player.currentTime = activeRanges[rangeIndex].start
                currentTime = player.currentTime
            } else if player.currentTime < range.start - 0.15 {
                player.currentTime = range.start
                currentTime = range.start
            }
            activeSpeakerId = filterSpeakerId
            updateActiveUtterance(at: player.currentTime)
        } else {
            applyGain(at: player.currentTime)
            updateActiveUtterance(at: player.currentTime)
        }
    }

    private func activateSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [])
        try? session.setActive(true, options: [])
    }

    func attach(utterances: [DiarizedUtterance]) {
        allRanges = utterances
            .map { Range(utteranceId: $0.id, speakerId: $0.speakerId, start: $0.startTime, end: $0.endTime) }
            .sorted { $0.start < $1.start }
        rebuildRanges()
        updateActiveUtterance(at: currentTime)
    }

    /// Keeps the highlighted bubble and the auto-scroll in sync with the playhead.
    private func updateActiveUtterance(at time: TimeInterval) {
        if let range = allRanges.last(where: { $0.start <= time + 0.02 && time <= $0.end + 0.35 }) {
            activeUtteranceId = range.utteranceId
        } else {
            activeUtteranceId = nil
        }
    }
}

extension PlaybackController: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            self.isPlaying = false
            self.currentTime = 0
            self.stopTimer()
        }
    }
}
