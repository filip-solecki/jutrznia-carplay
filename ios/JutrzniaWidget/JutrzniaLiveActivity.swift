import WidgetKit
import SwiftUI

struct JutrzniaLiveActivity: Widget {
    private let gold = Color(red: 0.98, green: 0.80, blue: 0.36)

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: JutrzniaActivityAttributes.self) { context in
            // Lock Screen & CarPlay Dashboard (iOS 26+ uses .small supplemental family)
            let lines = parsedLines(from: context.state.text)
            let activeIdx = max(0, min(context.state.activeLineIndex, max(0, lines.count - 1)))

            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Image(systemName: "sun.horizon.fill")
                        .foregroundStyle(gold)
                    Text(context.state.section.uppercased())
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(gold)
                        .lineLimit(1)
                    Spacer()
                    Text("\(context.state.segmentIndex + 1)/\(max(1, context.state.totalSegments))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { idx, line in
                        let isActive = idx == activeIdx
                        let isPast = idx < activeIdx
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            if isActive {
                                Text("▸")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(gold)
                            }
                            Text(line)
                                .font(isActive ? .subheadline.weight(.bold) : .footnote.weight(.medium))
                                .foregroundStyle(
                                    isActive ? gold : (isPast ? .white.opacity(0.38) : .white.opacity(0.68))
                                )
                                .lineLimit(2)
                                .minimumScaleFactor(0.85)
                        }
                    }
                }
            }
            .padding(14)
            .activityBackgroundTint(Color(red: 0.05, green: 0.06, blue: 0.10))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let lines = parsedLines(from: context.state.text)
            let activeIdx = max(0, min(context.state.activeLineIndex, max(0, lines.count - 1)))
            let activeLine = lines.indices.contains(activeIdx) ? lines[activeIdx] : context.state.text

            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(context.state.section, systemImage: "sun.horizon.fill")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(gold)
                        .lineLimit(1)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text("\(context.state.segmentIndex + 1)/\(max(1, context.state.totalSegments))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text("▸ " + activeLine)
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(gold)
                        .lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } compactLeading: {
                Image(systemName: "sun.horizon.fill")
                    .foregroundStyle(gold)
            } compactTrailing: {
                Text("\(context.state.segmentIndex + 1)/\(max(1, context.state.totalSegments))")
                    .font(.caption2.monospacedDigit())
            } minimal: {
                Image(systemName: "sun.horizon.fill")
                    .foregroundStyle(gold)
            }
        }
        .supplementalActivityFamilies([.small])
    }

    private func parsedLines(from text: String) -> [String] {
        let raw = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return raw.isEmpty ? [text] : raw
    }
}
