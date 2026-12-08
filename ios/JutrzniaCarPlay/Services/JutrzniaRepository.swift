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
    private let cacheDir: URL

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        cacheDir = base.appendingPathComponent("JutrzniaCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    }

    func load(feedBaseURLString: String) async throws -> LoadedJutrznia {
        let trimmed = feedBaseURLString.trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. Try remote feed if configured
        if !trimmed.isEmpty {
            return try await loadRemote(baseURLString: trimmed)
        }

        // 2. Fallback to bundled local today.json + today.mp3 (great for first TestFlight test!)
        if let jsonURL = Bundle.main.url(forResource: "today", withExtension: "json"),
           let mp3URL = Bundle.main.url(forResource: "today", withExtension: "mp3") {
            let data = try Data(contentsOf: jsonURL)
            let manifest = try JSONDecoder().decode(JutrzniaManifest.self, from: data)
            return LoadedJutrznia(manifest: manifest, localAudioURL: mp3URL)
        }

        // 3. Fallback to previously cached remote files (offline support)
        let cachedJSON = cacheDir.appendingPathComponent("today.json")
        let cachedMP3 = cacheDir.appendingPathComponent("today.mp3")
        if FileManager.default.fileExists(atPath: cachedJSON.path),
           FileManager.default.fileExists(atPath: cachedMP3.path) {
            let data = try Data(contentsOf: cachedJSON)
            let manifest = try JSONDecoder().decode(JutrzniaManifest.self, from: data)
            return LoadedJutrznia(manifest: manifest, localAudioURL: cachedMP3)
        }

        throw JutrzniaLoadError.missingBundledFiles
    }

    private func loadRemote(baseURLString: String) async throws -> LoadedJutrznia {
        let normalized = baseURLString.hasSuffix("/") ? baseURLString : baseURLString + "/"
        guard let manifestURL = URL(string: normalized + "today.json") else {
            throw JutrzniaLoadError.invalidFeedURL
        }

        let cachedJSON = cacheDir.appendingPathComponent("today.json")
        let cachedMP3 = cacheDir.appendingPathComponent("today.mp3")

        do {
            let (jsonData, response) = try await URLSession.shared.data(from: manifestURL)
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

            // Re-download MP3 only if date changed or file missing
            var needsAudioDownload = !FileManager.default.fileExists(atPath: cachedMP3.path)
            if let oldData = try? Data(contentsOf: cachedJSON),
               let oldManifest = try? JSONDecoder().decode(JutrzniaManifest.self, from: oldData),
               oldManifest.date != manifest.date {
                needsAudioDownload = true
            }

            if needsAudioDownload {
                let (tmpFile, audioResp) = try await URLSession.shared.download(from: audioRemoteURL)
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
        } catch {
            // If offline, fall back to cached copy if available
            if FileManager.default.fileExists(atPath: cachedJSON.path),
               FileManager.default.fileExists(atPath: cachedMP3.path),
               let data = try? Data(contentsOf: cachedJSON),
               let manifest = try? JSONDecoder().decode(JutrzniaManifest.self, from: data) {
                return LoadedJutrznia(manifest: manifest, localAudioURL: cachedMP3)
            }
            throw error
        }
    }
}
