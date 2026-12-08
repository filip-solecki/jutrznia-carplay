import Foundation
import ActivityKit
import UIKit

@MainActor
final class JutrzniaLiveActivityManager {
    private var currentActivity: Activity<JutrzniaActivityAttributes>?
    private var lastSegmentIndex: Int = -1
    private var lastLineIndex: Int = -1
    private var lastIsPlaying: Bool?

    func startOrUpdate(
        liturgicalTitle: String,
        date: String,
        section: String,
        text: String,
        activeLineIndex: Int,
        segmentIndex: Int,
        totalSegments: Int,
        isPlaying: Bool,
        force: Bool = false
    ) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }

        if !force && currentActivity != nil
            && segmentIndex == lastSegmentIndex
            && activeLineIndex == lastLineIndex
            && isPlaying == lastIsPlaying {
            return
        }
        lastSegmentIndex = segmentIndex
        lastLineIndex = activeLineIndex
        lastIsPlaying = isPlaying

        let state = JutrzniaActivityAttributes.ContentState(
            section: section,
            text: text,
            activeLineIndex: activeLineIndex,
            segmentIndex: segmentIndex,
            totalSegments: totalSegments,
            isPlaying: isPlaying
        )

        // Reuse an existing activity if the app relaunched while one was still on the Lock Screen
        if currentActivity == nil {
            let existing = Activity<JutrzniaActivityAttributes>.activities
            if let first = existing.first {
                currentActivity = first
                // Clean up any duplicate stale activities
                for extra in existing.dropFirst() {
                    Task { await extra.end(nil, dismissalPolicy: .immediate) }
                }
            }
        }

        if let activity = currentActivity {
            let bgTask = UIApplication.shared.beginBackgroundTask(withName: "UpdateJutrzniaLiveActivity")
            Task {
                await activity.update(ActivityContent(state: state, staleDate: nil))
                if bgTask != .invalid {
                    UIApplication.shared.endBackgroundTask(bgTask)
                }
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
        lastSegmentIndex = -1
        lastLineIndex = -1
        lastIsPlaying = nil
        let all = Activity<JutrzniaActivityAttributes>.activities
        for activity in all {
            Task {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
        currentActivity = nil
    }
}
