import Foundation
import ActivityKit

struct JutrzniaActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        var section: String
        var text: String
        var activeLineIndex: Int
        var segmentIndex: Int
        var totalSegments: Int
        var isPlaying: Bool
    }

    var liturgicalTitle: String
    var date: String
}
