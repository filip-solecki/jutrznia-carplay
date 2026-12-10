import CarPlay
import Combine
import UIKit

@objc(CarPlaySceneDelegate)
@MainActor
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var interfaceController: CPInterfaceController?
    private var listTemplate: CPListTemplate?
    private var cancellables = Set<AnyCancellable>()
    private var lastSyncedSegmentIndex: Int = -1
    private var lastSyncedLineIndex: Int = -1
    private var lastSyncedPlaying: Bool = false

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController
    ) {
        self.interfaceController = interfaceController

        let player = JutrzniaAudioPlayer.shared
        if player.manifest == nil || player.manifest?.date != JutrzniaRepository.todayISOString {
            let saved = UserDefaults.standard.string(forKey: "feedBaseURL") ?? ""
            let feedURL = saved.isEmpty ? JutrzniaRepository.defaultFeedBaseURL : saved
            Task { await player.loadJutrznia(feedBaseURL: feedURL) }
        }

        let textList = CPListTemplate(title: "Jutrznia", sections: buildSections())
        self.listTemplate = textList
        updateNavigationButtons()

        configureNowPlayingButtons()
        interfaceController.setRootTemplate(textList, animated: true, completion: nil)

        observePlayer()
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnectInterfaceController interfaceController: CPInterfaceController
    ) {
        cancellables.removeAll()
        self.interfaceController = nil
        self.listTemplate = nil
    }

    private func updateNavigationButtons() {
        guard let listTemplate else { return }
        let player = JutrzniaAudioPlayer.shared

        let playPauseButton = CPBarButton(title: player.isPlaying ? "Pauza" : "Graj") { _ in
            Task { @MainActor in
                player.togglePlayPause()
            }
        }
        let nowPlayingButton = CPBarButton(title: "Odtwarzacz") { [weak self] _ in
            Task { @MainActor in
                self?.openNowPlaying()
            }
        }
        listTemplate.leadingNavigationBarButtons = [playPauseButton]
        listTemplate.trailingNavigationBarButtons = [nowPlayingButton]
    }

    private func openNowPlaying() {
        guard let interfaceController else { return }
        if interfaceController.topTemplate !== CPNowPlayingTemplate.shared {
            configureNowPlayingButtons()
            interfaceController.pushTemplate(CPNowPlayingTemplate.shared, animated: true, completion: nil)
        }
    }

    private func observePlayer() {
        let player = JutrzniaAudioPlayer.shared
        Publishers.CombineLatest4(
            player.$manifest,
            player.$currentSegmentIndex,
            player.$currentLineIndex,
            player.$isPlaying
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _, segIdx, lineIdx, playing in
            guard let self else { return }
            if segIdx != self.lastSyncedSegmentIndex
                || lineIdx != self.lastSyncedLineIndex
                || playing != self.lastSyncedPlaying {
                self.lastSyncedSegmentIndex = segIdx
                self.lastSyncedLineIndex = lineIdx
                self.lastSyncedPlaying = playing
                self.updateNavigationButtons()
                self.listTemplate?.updateSections(self.buildSections())
                self.configureNowPlayingButtons()
            }
        }
        .store(in: &cancellables)
    }

    private func configureNowPlayingButtons() {
        let player = JutrzniaAudioPlayer.shared
        let speedButton = CPNowPlayingPlaybackRateButton { _ in
            Task { @MainActor in
                player.cyclePlaybackRate()
            }
        }
        CPNowPlayingTemplate.shared.updateNowPlayingButtons([speedButton])
    }

    /// Word-wraps Polish prayer text strictly to `maxChars` per visual line
    /// so CarPlay's single-line CPListItem fields NEVER truncate with "...".
    private func wrapLines(_ text: String, maxChars: Int = 34) -> [String] {
        var result: [String] = []
        let rawLines = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        for rawLine in rawLines {
            let words = rawLine.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            var current = ""
            for word in words {
                if current.isEmpty {
                    current = word
                } else if current.count + 1 + word.count <= maxChars {
                    current += " " + word
                } else {
                    result.append(current)
                    current = word
                }
            }
            if !current.isEmpty {
                result.append(current)
            }
        }
        return result
    }

    private func buildSections() -> [CPListSection] {
        let player = JutrzniaAudioPlayer.shared
        guard let manifest = player.manifest, !manifest.segments.isEmpty else {
            let loadingItem = CPListItem(
                text: player.isLoading ? "Ładowanie Jutrzni…" : "Dotknij, aby załadować",
                detailText: player.errorMessage
            )
            loadingItem.handler = { _, completion in
                let saved = UserDefaults.standard.string(forKey: "feedBaseURL") ?? ""
                let feedURL = saved.isEmpty ? JutrzniaRepository.defaultFeedBaseURL : saved
                Task { @MainActor in
                    await player.loadJutrznia(feedBaseURL: feedURL, autoPlay: true)
                    completion()
                }
            }
            return [CPListSection(items: [loadingItem])]
        }

        let total = manifest.segments.count
        let activeIdx = max(0, min(player.currentSegmentIndex, total - 1))
        let activeSeg = manifest.segments[activeIdx]

        // Build a rolling teleprompter of word-wrapped 2-line CPListItems
        // starting right at the currently spoken line of the active stanza!
        var items: [CPListItem] = []
        let maxItems = 10

        for idx in activeIdx..<min(total, activeIdx + 5) {
            let seg = manifest.segments[idx]
            let rawLines = seg.text
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }

            // For the active stanza, start from the currently spoken line so it's always at the top
            let visibleRawLines: [String]
            if idx == activeIdx && !rawLines.isEmpty {
                let startLine = max(0, min(player.currentLineIndex, rawLines.count - 1))
                visibleRawLines = Array(rawLines[startLine...])
            } else {
                visibleRawLines = rawLines
            }

            let wrapped = wrapLines(visibleRawLines.joined(separator: "\n"), maxChars: 34)
            var i = 0
            var isFirstChunkOfActive = (idx == activeIdx)

            while i < wrapped.count && items.count < maxItems {
                let line1 = wrapped[i]
                let line2 = (i + 1 < wrapped.count) ? wrapped[i + 1] : nil
                let prefix = isFirstChunkOfActive ? "▸ " : ""

                let item = CPListItem(text: prefix + line1, detailText: line2)
                if isFirstChunkOfActive {
                    item.isPlaying = player.isPlaying
                    item.playingIndicatorLocation = .leading
                    isFirstChunkOfActive = false
                }
                item.handler = { _, completion in
                    Task { @MainActor in
                        if idx == activeIdx {
                            player.togglePlayPause()
                        } else {
                            player.jumpToSegment(index: idx)
                            if !player.isPlaying { player.play() }
                        }
                        completion()
                    }
                }
                items.append(item)
                i += 2
            }

            if items.count >= maxItems { break }
        }

        let headerTitle = "\(activeSeg.displayHeader)  (\(activeIdx + 1)/\(total))"
        return [CPListSection(items: items, header: headerTitle, sectionIndexTitle: nil)]
    }
}
