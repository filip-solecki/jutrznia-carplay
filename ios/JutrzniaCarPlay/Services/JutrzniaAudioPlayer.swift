import Foundation
import AVFoundation
import MediaPlayer
import UIKit
import WidgetKit

@MainActor
final class JutrzniaAudioPlayer: ObservableObject {
    static let shared = JutrzniaAudioPlayer()

    @Published var manifest: JutrzniaManifest?
    @Published var currentSegmentIndex: Int = 0
    @Published var currentLineIndex: Int = 0
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
    @Published var isPlaying: Bool = false
    @Published var didFinishPlayback: Bool = false
    @Published var isLoading: Bool = false
    @Published var errorMessage: String?
    @Published var currentArtworkPreview: UIImage?
    @Published var playbackRate: Float {
        didSet {
            UserDefaults.standard.set(playbackRate, forKey: Self.playbackRateKey)
            if isPlaying {
                player?.rate = playbackRate
                updateElapsedTimeOnly()
                publishWidgetTimeline()
            }
        }
    }

    static let availableRates: [Float] = [1.0, 1.25, 1.5, 1.75, 2.0]
    private static let playbackRateKey = "defaultPlaybackRate"
    private static let highlightLeadWallSec: Double = 0.5

    private let repository = JutrzniaRepository()
    private let liveActivityManager = JutrzniaLiveActivityManager()
    private var player: AVPlayer?
    private var timeObserver: Any?
    private var boundaryObserver: Any?
    private var lastRenderedSegmentIndex: Int = -1
    private var lastRenderedLineIndex: Int = -1
    private var lastWidgetReloadDate: Date = .distantPast

    private init() {
        let saved = UserDefaults.standard.float(forKey: Self.playbackRateKey)
        self.playbackRate = saved > 0 ? saved : 1.5
        configureAudioSession()
        configureRemoteCommands()
    }

    var currentSegment: JutrzniaSegment? {
        guard let segments = manifest?.segments,
              currentSegmentIndex >= 0,
              currentSegmentIndex < segments.count else { return nil }
        return segments[currentSegmentIndex]
    }

    func loadJutrznia(feedBaseURL: String, autoPlay: Bool = false) async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let loaded = try await repository.load(feedBaseURLString: feedBaseURL)
            setupPlayer(with: loaded)
            if autoPlay {
                play()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func setupPlayer(with loaded: LoadedJutrznia) {
        if let observer = timeObserver {
            player?.removeTimeObserver(observer)
            timeObserver = nil
        }
        if let bObserver = boundaryObserver {
            player?.removeTimeObserver(bObserver)
            boundaryObserver = nil
        }

        manifest = loaded.manifest
        duration = loaded.manifest.durationSec
        currentSegmentIndex = 0
        currentLineIndex = 0
        lastRenderedSegmentIndex = -1
        lastRenderedLineIndex = -1

        let item = AVPlayerItem(url: loaded.localAudioURL)
        item.audioTimePitchAlgorithm = .timeDomain
        let newPlayer = AVPlayer(playerItem: item)
        player = newPlayer

        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        timeObserver = newPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor in
                self?.handleTimeUpdate(time.seconds)
            }
        }

        // Boundary observer fires reliably in the background even when the screen is locked
        // Trigger slightly early (0.5s wall-clock lead) so highlights appear just before the voice.
        let leadMediaSec = Self.highlightLeadWallSec * Double(playbackRate)
        var boundaryTimes: [NSValue] = []
        for seg in loaded.manifest.segments {
            let segTrigger = max(0.05, seg.startSec - leadMediaSec + 0.02)
            boundaryTimes.append(NSValue(time: CMTime(seconds: segTrigger, preferredTimescale: 600)))
            let lines = seg.text
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if lines.count > 1 {
                let segDur = max(0.5, seg.endSec - seg.startSec)
                let totalChars = Double(lines.reduce(0) { $0 + max(1, $1.count) })
                var acc = 0.0
                for line in lines.dropLast() {
                    acc += Double(max(1, line.count)) / totalChars
                    let t = max(0.05, seg.startSec + segDur * acc - leadMediaSec + 0.02)
                    boundaryTimes.append(NSValue(time: CMTime(seconds: t, preferredTimescale: 600)))
                }
            }
        }
        if !boundaryTimes.isEmpty {
            boundaryObserver = newPlayer.addBoundaryTimeObserver(forTimes: boundaryTimes, queue: .main) { [weak self] in
                Task { @MainActor in
                    guard let self, let sec = self.player?.currentTime().seconds else { return }
                    self.handleTimeUpdate(sec)
                }
            }
        }

        NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.isPlaying = false
                self?.didFinishPlayback = true
                self?.liveActivityManager.end()
                self?.publishWidgetTimeline()
            }
        }

        syncDisplay(forceArtwork: true)
        publishWidgetTimeline()
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .spokenAudio, options: [.allowBluetoothA2DP, .allowAirPlay])
            try session.setActive(true)
        } catch {
            print("AudioSession error: \(error)")
        }
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.isEnabled = true
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.play() }
            return .success
        }

        center.pauseCommand.isEnabled = true
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }

        center.togglePlayPauseCommand.isEnabled = true
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        }

        center.nextTrackCommand.isEnabled = true
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.nextSegment() }
            return .success
        }

        center.previousTrackCommand.isEnabled = true
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previousSegment() }
            return .success
        }

        center.changePlaybackPositionCommand.isEnabled = true
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let posEvent = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            Task { @MainActor in self?.seek(to: posEvent.positionTime) }
            return .success
        }
    }

    func play() {
        guard let player else { return }
        didFinishPlayback = false
        configureAudioSession()
        player.playImmediately(atRate: playbackRate)
        isPlaying = true
        syncDisplay(forceArtwork: lastRenderedSegmentIndex != currentSegmentIndex)
        publishWidgetTimeline()
    }

    func cyclePlaybackRate() {
        if let idx = Self.availableRates.firstIndex(of: playbackRate) {
            playbackRate = Self.availableRates[(idx + 1) % Self.availableRates.count]
        } else {
            playbackRate = 1.5
        }
    }

    func pause() {
        player?.pause()
        isPlaying = false
        syncDisplay(forceArtwork: false)
        publishWidgetTimeline()
    }

    func togglePlayPause() {
        if isPlaying { pause() } else { play() }
    }

    func seek(to seconds: Double) {
        guard let player else { return }
        let clamped = max(0, min(seconds, duration))
        player.seek(to: CMTime(seconds: clamped, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        handleTimeUpdate(clamped)
        publishWidgetTimeline()
    }

    func jumpToSegment(index: Int) {
        guard let segments = manifest?.segments, index >= 0, index < segments.count else { return }
        currentSegmentIndex = index
        currentLineIndex = 0
        seek(to: segments[index].startSec)
        syncDisplay(forceArtwork: true)
    }

    private func publishWidgetTimeline() {
        guard let manifest else { return }
        lastWidgetReloadDate = Date()
        let snapshot = JutrzniaWidgetSnapshot(
            manifestTitle: manifest.title,
            date: manifest.date,
            isPlaying: isPlaying,
            playbackAnchorDate: Date(),
            playbackAnchorMediaSec: currentTime,
            playbackRate: Double(playbackRate),
            currentSegmentIndex: currentSegmentIndex,
            currentLineIndex: currentLineIndex,
            segments: manifest.segments
        )
        let bgTask = UIApplication.shared.beginBackgroundTask(withName: "ReloadJutrzniaWidget")
        JutrzniaSharedStore.save(snapshot)
        WidgetCenter.shared.reloadTimelines(ofKind: "JutrzniaTextWidget")
        if bgTask != .invalid {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                UIApplication.shared.endBackgroundTask(bgTask)
            }
        }
    }

    func nextSegment() {
        guard let count = manifest?.segments.count else { return }
        jumpToSegment(index: min(currentSegmentIndex + 1, count - 1))
    }

    func previousSegment() {
        jumpToSegment(index: max(currentSegmentIndex - 1, 0))
    }

    private func handleTimeUpdate(_ seconds: Double) {
        guard !seconds.isNaN, seconds.isFinite else { return }
        currentTime = seconds

        guard let segments = manifest?.segments, !segments.isEmpty else { return }
        // Advance visual highlight by 0.5s wall-clock time so the reader sees each line just before it's spoken
        let leadMediaSec = isPlaying ? (Self.highlightLeadWallSec * Double(playbackRate)) : 0.0
        let visualSeconds = min(duration, seconds + leadMediaSec)

        if let idx = segments.lastIndex(where: { visualSeconds >= $0.startSec }) {
            let segment = segments[idx]
            let lineIdx = computeActiveLineIndex(in: segment, at: visualSeconds)

            if idx != currentSegmentIndex || lineIdx != currentLineIndex {
                let segmentChanged = idx != currentSegmentIndex
                currentSegmentIndex = idx
                currentLineIndex = lineIdx
                syncDisplay(forceArtwork: true)
                if segmentChanged || Date().timeIntervalSince(lastWidgetReloadDate) >= 4.0 {
                    publishWidgetTimeline()
                }
            } else {
                updateElapsedTimeOnly()
            }
        }
    }

    private func computeActiveLineIndex(in segment: JutrzniaSegment, at seconds: Double) -> Int {
        let lines = segment.text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard lines.count > 1 else { return 0 }

        let segDur = max(0.5, segment.endSec - segment.startSec)
        let progress = max(0.0, min(0.999, (seconds - segment.startSec) / segDur))

        let totalChars = Double(lines.reduce(0) { $0 + max(1, $1.count) })
        var accumulated = 0.0
        for (idx, line) in lines.enumerated() {
            accumulated += Double(max(1, line.count)) / totalChars
            if progress < accumulated {
                return idx
            }
        }
        return lines.count - 1
    }

    private func updateElapsedTimeOnly() {
        var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime
        info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = Double(playbackRate)
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? Double(playbackRate) : 0.0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func cleanAlbumTitle(for manifest: JutrzniaManifest) -> String {
        "Jutrznia • \(manifest.date)"
    }

    private func syncDisplay(forceArtwork: Bool) {
        guard let manifest, let segment = currentSegment else { return }

        let total = manifest.segments.count
        let lines = segment.text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let activeLine = lines.indices.contains(currentLineIndex) ? lines[currentLineIndex] : segment.firstLine

        var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]

        // CarPlay Now Playing shows Title (exact active line!) + Artist (section)
        info[MPMediaItemPropertyTitle] = activeLine
        info[MPMediaItemPropertyArtist] = "\(segment.displayHeader) (\(currentSegmentIndex + 1)/\(total))"
        info[MPMediaItemPropertyAlbumTitle] = cleanAlbumTitle(for: manifest)
        info[MPMediaItemPropertyPlaybackDuration] = duration
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime
        info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = Double(playbackRate)
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? Double(playbackRate) : 0.0

        if forceArtwork || lastRenderedSegmentIndex != currentSegmentIndex || lastRenderedLineIndex != currentLineIndex {
            let image = NowPlayingArtworkRenderer.render(
                section: segment.displayHeader,
                text: segment.text,
                activeLineIndex: currentLineIndex,
                segmentIndex: currentSegmentIndex,
                totalSegments: total
            )
            currentArtworkPreview = image
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            lastRenderedSegmentIndex = currentSegmentIndex
            lastRenderedLineIndex = currentLineIndex
        }

        MPNowPlayingInfoCenter.default().nowPlayingInfo = info

        // Mirror to iOS 26 CarPlay Dashboard & Lock Screen Live Activity
        liveActivityManager.startOrUpdate(
            liturgicalTitle: manifest.title,
            date: manifest.date,
            section: segment.displayHeader,
            text: segment.text,
            activeLineIndex: currentLineIndex,
            segmentIndex: currentSegmentIndex,
            totalSegments: total,
            isPlaying: isPlaying
        )
    }
}
