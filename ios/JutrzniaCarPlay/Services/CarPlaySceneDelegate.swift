import CarPlay
import Combine
import UIKit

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

        // Tab 1: Full-screen live text list (rolling window starting at active stanza)
        let textList = CPListTemplate(title: "Jutrznia", sections: buildSections())
        textList.tabTitle = "Tekst"
        textList.tabImage = UIImage(systemName: "text.alignleft")
        self.listTemplate = textList

        // Tab 2: Native Now Playing with dynamic text artwork + speed button
        let nowPlaying = CPNowPlayingTemplate.shared
        nowPlaying.tabTitle = "Odtwarzacz"
        nowPlaying.tabImage = UIImage(systemName: "play.circle.fill")
        configureNowPlayingButtons()

        let tabBar = CPTabBarTemplate(templates: [textList, nowPlaying])
        interfaceController.setRootTemplate(tabBar, animated: true, completion: nil)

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
                self.listTemplate?.updateSections(self.buildSections())
                self.configureNowPlayingButtons()
            }
        }
        .store(in: &cancellables)
    }

    private func configureNowPlayingButtons() {
        let player = JutrzniaAudioPlayer.shared
        let rateLabel = String(format: "%.2g×", player.playbackRate)
        let speedButton = CPNowPlayingPlaybackRateButton { _ in
            Task { @MainActor in
                player.cyclePlaybackRate()
            }
        }
        _ = rateLabel
        CPNowPlayingTemplate.shared.updateNowPlayingButtons([speedButton])
    }

    private func buildSections() -> [CPListSection] {
        let player = JutrzniaAudioPlayer.shared
        guard let manifest = player.manifest, !manifest.segments.isEmpty else {
            let loadingItem = CPListItem(
                text: player.isLoading ? "Ładowanie dzisiejszej Jutrzni…" : "Dotknij, aby załadować Jutrznię",
                detailText: player.errorMessage
            )
            loadingItem.handler = { _, completion in
                let feedURL = UserDefaults.standard.string(forKey: "feedBaseURL") ?? ""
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

        // Control row at top: Play/Pause + current section + speed
        let playTitle = player.isPlaying
            ? "⏸ Pauza  •  \(activeSeg.displayHeader)"
            : "▶ Odtwórz Jutrznię  •  \(activeSeg.displayHeader)"
        let rateStr = String(format: "%.2g×", player.playbackRate)
        let controlItem = CPListItem(
            text: playTitle,
            detailText: "Strofa \(activeIdx + 1)/\(total)  •  Tempo \(rateStr)"
        )
        controlItem.handler = { _, completion in
            Task { @MainActor in
                player.togglePlayPause()
                completion()
            }
        }

        // Rolling window of stanzas starting from current active stanza (fits CarPlay's 12-item driving limit)
        let windowEnd = min(total, activeIdx + 10)
        var stanzaItems: [CPListItem] = []

        for idx in activeIdx..<windowEnd {
            let seg = manifest.segments[idx]
            let lines = seg.text
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }

            let titleLine: String
            let detailLine: String

            if idx == activeIdx {
                let lineIdx = max(0, min(player.currentLineIndex, max(0, lines.count - 1)))
                titleLine = "▸ " + (lines.indices.contains(lineIdx) ? lines[lineIdx] : seg.firstLine)
                let rest = lines.enumerated().filter { $0.offset != lineIdx }.map(\.element)
                detailLine = rest.isEmpty ? seg.displayHeader : rest.joined(separator: " / ")
            } else {
                titleLine = lines.first ?? seg.text
                let rest = Array(lines.dropFirst())
                detailLine = rest.isEmpty ? seg.displayHeader : rest.joined(separator: " / ")
            }

            let item = CPListItem(text: titleLine, detailText: detailLine)
            item.isPlaying = (idx == activeIdx && player.isPlaying)
            item.playingIndicatorLocation = .leading
            item.handler = { _, completion in
                Task { @MainActor in
                    player.jumpToSegment(index: idx)
                    if !player.isPlaying { player.play() }
                    completion()
                }
            }
            stanzaItems.append(item)
        }

        return [
            CPListSection(items: [controlItem]),
            CPListSection(items: stanzaItems, header: activeSeg.displayHeader, sectionIndexTitle: nil)
        ]
    }
}
