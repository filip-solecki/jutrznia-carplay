import Foundation
import ActivityKit

@MainActor
final class JutrzniaLiveActivityManager {
    private var currentActivity: Activity<JutrzniaActivityAttributes>?

    func startOrUpdate(
        liturgicalTitle: String,
        date: String,
        section: String,
        text: String,
        activeLineIndex: Int,
        segmentIndex: Int,
        totalSegments: Int,
        isPlaying: Bool
    ) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }

        let state = JutrzniaActivityAttributes.ContentState(
            section: section,
            text: text,
            activeLineIndex: activeLineIndex,
            segmentIndex: segmentIndex,
            totalSegments: totalSegments,
            isPlaying: isPlaying
        )

        if let activity = currentActivity {
            Task {
                await activity.update(ActivityContent(state: state, staleDate: nil))
            }
        } else {
            let attributes = JutrzniaActivityAttributes(
                liturgicalTitle: liturgicalTitle,
                date: date
            )
            do {
                currentActivity = try Activity.request(
                    attributes: attributes,
                    content: ActivityContent(state: state, staleDate: nil),
                    pushType: nil
                )
            } catch {
                print("Live Activity request failed: \(error)")
            }
        }
    }

    func end() {
        guard let activity = currentActivity else { return }
        Task {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        currentActivity = nil
    }
}
