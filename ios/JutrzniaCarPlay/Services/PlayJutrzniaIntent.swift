import AppIntents

struct PlayJutrzniaIntent: AppIntent {
    static var title: LocalizedStringResource = "Odtwórz dzisiejszą Jutrznię"
    static var description = IntentDescription("Uruchamia dzisiejszą Jutrznię z tekstem na ekranie CarPlay.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        let saved = UserDefaults.standard.string(forKey: "feedBaseURL") ?? ""
        let feedURL = saved.isEmpty ? JutrzniaRepository.defaultFeedBaseURL : saved
        await JutrzniaAudioPlayer.shared.loadJutrznia(feedBaseURL: feedURL, autoPlay: true)
        return .result()
    }
}

struct JutrzniaShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: PlayJutrzniaIntent(),
            phrases: [
                "Odtwórz Jutrznię w \(.applicationName)",
                "Włącz Jutrznię w \(.applicationName)",
                "Modlitwa poranna w \(.applicationName)"
            ],
            shortTitle: "Odtwórz Jutrznię",
            systemImageName: "sun.horizon.fill"
        )
    }
}
