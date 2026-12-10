import CarPlay
import Combine
import UIKit

@objc(CarPlaySceneDelegate)
@MainActor
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var interfaceController: CPInterfaceController?
    private var listTemplate: CPListTemplate?
    private var cancellables = Set<AnyCancellable>()
    private var lastSectionKey: String = ""
    private var lastIsPlaying: Bool = false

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

        // Clean, stationary table of contents of Jutrznia sections (Wezwanie, Hymn, Psalmy, Czytanie, ...)
        let tocList = CPListTemplate(title: "Jutrznia", sections: buildTableOfContents())
        self.listTemplate = tocList
        updateNavigationButtons()
        configureNowPlayingButtons()

        interfaceController.setRootTemplate(tocList, animated: true, completion: nil)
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

        let playPauseButton = CPBarButton(title: player.isPlaying ? "Pauza" : "Graj") { [weak self] _ in
            Task { @MainActor in
                player.togglePlayPause()
                if player.isPlaying {
                    self?.openNowPlaying()
                }
            }
        }
        let nowPlayingButton = CPBarButton(title: "Tekst") { [weak self] _ in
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
        Publishers.CombineLatest3(
            player.$manifest,
            player.$currentSegmentIndex,
            player.$isPlaying
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] manifest, segIdx, playing in
            guard let self else { return }
            let sectionKey = manifest?.segments.indices.contains(segIdx) == true
                ? manifest!.segments[segIdx].displayHeader
                : ""
            if sectionKey != self.lastSectionKey || playing != self.lastIsPlaying {
                self.lastSectionKey = sectionKey
                self.lastIsPlaying = playing
                self.updateNavigationButtons()
                self.listTemplate?.updateSections(self.buildTableOfContents())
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

    private func buildTableOfContents() -> [CPListSection] {
        let player = JutrzniaAudioPlayer.shared
        guard let manifest = player.manifest, !manifest.segments.isEmpty else {
            let loadingItem = CPListItem(
                text: player.isLoading ? "Ładowanie Jutrzni…" : "Dotknij, aby załadować Jutrznię",
                detailText: player.errorMessage
            )
            loadingItem.handler = { [weak self] _, completion in
                let saved = UserDefaults.standard.string(forKey: "feedBaseURL") ?? ""
                let feedURL = saved.isEmpty ? JutrzniaRepository.defaultFeedBaseURL : saved
                Task { @MainActor in
                    await player.loadJutrznia(feedBaseURL: feedURL, autoPlay: true)
                    self?.openNowPlaying()
                    completion()
                }
            }
            return [CPListSection(items: [loadingItem])]
        }

        // Group segments into clean, stationary liturgical chapters
        // (Wezwanie, Hymn, Psalm 1, Pieśń, Psalm 2, Czytanie, Responsorium, Pieśń Zachariasza, Prośby, Ojcze nasz, Modlitwa)
        var chapters: [(title: String, firstSegmentIndex: Int)] = []
        for (idx, seg) in manifest.segments.enumerated() {
            let key = seg.displayHeader
            if chapters.last?.title != key {
                chapters.append((title: key, firstSegmentIndex: idx))
            }
        }

        let currentHeader = manifest.segments.indices.contains(player.currentSegmentIndex)
            ? manifest.segments[player.currentSegmentIndex].displayHeader
            : ""

        let items: [CPListItem] = chapters.map { chapter in
            let isCurrent = (chapter.title == currentHeader)
            let item = CPListItem(text: chapter.title, detailText: nil)
            item.isPlaying = isCurrent && player.isPlaying
            item.playingIndicatorLocation = .trailing
            item.handler = { [weak self] _, completion in
                Task { @MainActor in
                    player.jumpToSegment(index: chapter.firstSegmentIndex)
                    if !player.isPlaying { player.play() }
                    self?.openNowPlaying()
                    completion()
                }
            }
            return item
        }

        return [CPListSection(items: items, header: manifest.date, sectionIndexTitle: nil)]
    }
}
