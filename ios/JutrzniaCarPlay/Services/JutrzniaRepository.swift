import Foundation

struct LoadedJutrznia {
    let manifest: JutrzniaManifest
    let localAudioURL: URL
}

enum JutrzniaLoadError: LocalizedError {
    case invalidFeedURL
    case missingBundledFiles
    case downloadFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidFeedURL:
            return "Nieprawidłowy adres URL źródła (ustaw go w Ustawieniach)."
        case .missingBundledFiles:
            return "Brak wbudowanego pliku today.json / today.mp3. Wygeneruj pierwszą Jutrznię skryptem Pythona lub podaj adres URL w Ustawieniach."
        case .downloadFailed(let msg):
            return "Błąd pobierania: \(msg)"
        }
    }
}

final class JutrzniaRepository {
    static let defaultFeedBaseURL = "https://filip-solecki.github.io/jutrznia-carplay"
    private let cacheDir: URL

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        cacheDir = base.appendingPathComponent("JutrzniaCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    }

    static var todayISOString: String {
        let fmt = DateFormatter()
        fmt.calendar = Calendar(identifier: .gregorian)
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(identifier: "Europe/Warsaw") ?? .current
        fmt.dateFormat = "yyyy-MM-dd"
        return fmt.string(from: Date())
    }

    func load(feedBaseURLString: String) async throws -> LoadedJutrznia {
        let raw = feedBaseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveURL = raw.isEmpty ? Self.defaultFeedBaseURL : raw

        // 1. Try remote feed first (always prefers today's published Jutrznia)
        do {
            return try await loadRemote(baseURLString: effectiveURL)
        } catch {
            // 2. Fallback to previously cached remote files if offline
            let cachedJSON = cacheDir.appendingPathComponent("today.json")
            let cachedMP3 = cacheDir.appendingPathComponent("today.mp3")
            if FileManager.default.fileExists(atPath: cachedJSON.path),
               FileManager.default.fileExists(atPath: cachedMP3.path),
               let data = try? Data(contentsOf: cachedJSON),
               let manifest = try? JSONDecoder().decode(JutrzniaManifest.self, from: data) {
                return LoadedJutrznia(manifest: manifest, localAudioURL: cachedMP3)
            }

            // 3. Fallback to bundled local today.json + today.mp3
            if let jsonURL = Bundle.main.url(forResource: "today", withExtension: "json"),
               let mp3URL = Bundle.main.url(forResource: "today", withExtension: "mp3") {
                let data = try Data(contentsOf: jsonURL)
                let manifest = try JSONDecoder().decode(JutrzniaManifest.self, from: data)
                return LoadedJutrznia(manifest: manifest, localAudioURL: mp3URL)
            }

            throw error
        }
    }

    private func loadRemote(baseURLString: String) async throws -> LoadedJutrznia {
        let normalized = baseURLString.hasSuffix("/") ? baseURLString : baseURLString + "/"
        guard let manifestURL = URL(string: normalized + "today.json") else {
            throw JutrzniaLoadError.invalidFeedURL
        }

        let cachedJSON = cacheDir.appendingPathComponent("today.json")
        let cachedMP3 = cacheDir.appendingPathComponent("today.mp3")

        var manifestRequest = URLRequest(url: manifestURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        manifestRequest.setValue("no-cache", forHTTPHeaderField: "Cache-Control")

        let (jsonData, response) = try await URLSession.shared.data(for: manifestRequest)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw JutrzniaLoadError.downloadFailed("Serwer zwrócił błąd przy pobieraniu today.json")
        }
        let manifest = try JSONDecoder().decode(JutrzniaManifest.self, from: jsonData)

        // Resolve audioUrl (relative or absolute)
        let audioRemoteURL: URL
        if let direct = URL(string: manifest.audioUrl), direct.scheme != nil {
            audioRemoteURL = direct
        } else if let rel = URL(string: normalized + manifest.audioUrl) {
            audioRemoteURL = rel
        } else {
            throw JutrzniaLoadError.invalidFeedURL
        }

        // Re-download MP3 if date or duration changed, or file missing
        var needsAudioDownload = !FileManager.default.fileExists(atPath: cachedMP3.path)
        if let oldData = try? Data(contentsOf: cachedJSON),
           let oldManifest = try? JSONDecoder().decode(JutrzniaManifest.self, from: oldData),
           (oldManifest.date != manifest.date || oldManifest.durationSec != manifest.durationSec) {
            needsAudioDownload = true
        }

        if needsAudioDownload {
            var audioRequest = URLRequest(url: audioRemoteURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
            audioRequest.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
            let (tmpFile, audioResp) = try await URLSession.shared.download(for: audioRequest)
            guard let httpAudio = audioResp as? HTTPURLResponse, (200...299).contains(httpAudio.statusCode) else {
                throw JutrzniaLoadError.downloadFailed("Nie udało się pobrać pliku audio.")
            }
            if FileManager.default.fileExists(atPath: cachedMP3.path) {
                try FileManager.default.removeItem(at: cachedMP3)
            }
            try FileManager.default.moveItem(at: tmpFile, to: cachedMP3)
        }

        try jsonData.write(to: cachedJSON, options: .atomic)
        return LoadedJutrznia(manifest: manifest, localAudioURL: cachedMP3)
    }
}
