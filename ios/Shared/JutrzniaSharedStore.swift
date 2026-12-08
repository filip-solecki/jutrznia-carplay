import Foundation

struct JutrzniaWidgetSnapshot: Codable {
    let manifestTitle: String
    let date: String
    let isPlaying: Bool
    let playbackAnchorDate: Date
    let playbackAnchorMediaSec: Double
    let playbackRate: Double
    let currentSegmentIndex: Int
    let currentLineIndex: Int
    let segments: [JutrzniaSegment]
}

enum JutrzniaSharedStore {
    static let appGroupID = "group.pl.filipsolecki.jutrznia"
    private static let fileName = "widget_snapshot.json"

    private static var containerFileURL: URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: appGroupID)?
            .appendingPathComponent(fileName)
    }

    static func save(_ snapshot: JutrzniaWidgetSnapshot) {
        guard let url = containerFileURL else { return }
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(snapshot)
            try data.write(to: url, options: .atomic)
        } catch {
            print("SharedStore save error: \(error)")
        }
    }

    static func load() -> JutrzniaWidgetSnapshot? {
        guard let url = containerFileURL,
              let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(JutrzniaWidgetSnapshot.self, from: data)
    }
}
