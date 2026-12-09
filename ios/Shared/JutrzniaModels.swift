import Foundation

struct JutrzniaManifest: Codable, Equatable {
    let date: String
    let title: String
    let sourceUrl: String?
    let audioUrl: String
    let durationSec: Double
    let segments: [JutrzniaSegment]
    let tomorrowOptions: DayOptions?
    let upcomingOptions: [DayOptions]?
}

struct DayOptions: Codable, Identifiable, Equatable {
    var id: String { date }
    let date: String
    let chosenCode: String?
    let variants: [LiturgicalVariant]
}

struct LiturgicalVariant: Codable, Identifiable, Equatable {
    var id: String { code }
    let code: String
    let label: String
    let isKrakow: Bool
    let isFerial: Bool
    let isDefault: Bool
}

struct JutrzniaSegment: Codable, Identifiable, Equatable {
    let id: Int
    let section: String
    let subsection: String
    let text: String
    let startSec: Double
    let endSec: Double

    /// First short line for CarPlay Now Playing title / compact views.
    var firstLine: String {
        text.components(separatedBy: .newlines).first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? text
    }

    var displayHeader: String {
        if subsection != section && !subsection.isEmpty {
            return subsection
        }
        return section
    }
}
