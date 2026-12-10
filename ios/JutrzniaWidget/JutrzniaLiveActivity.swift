import WidgetKit
import SwiftUI

struct JutrzniaLiveActivity: Widget {
    private let gold = Color(red: 0.98, green: 0.80, blue: 0.36)

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: JutrzniaActivityAttributes.self) { context in
            // Lock Screen & CarPlay Dashboard (iOS 26+ uses .small supplemental family)
            let lines = parsedLines(from: context.state.text)
            let activeIdx = max(0, min(context.state.activeLineIndex, max(0, lines.count - 1)))

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Image(systemName: context.state.isPlaying ? "sun.horizon.fill" : "pause.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(gold)
                    Text(context.state.section.uppercased())
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(gold)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text("\(context.state.segmentIndex + 1)/\(max(1, context.state.totalSegments))")
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.55))
                }

                // Single concatenated colored Text block: zero truncation ("...") and stationary layout!
                stanzaText(lines: lines, activeIdx: activeIdx)
                    .font(.system(size: baseFontSize(for: context.state.text.count)))
                    .multilineTextAlignment(.leading)
                    .lineSpacing(1.5)
                    .minimumScaleFactor(0.45)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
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

    private func stanzaText(lines: [String], activeIdx: Int) -> Text {
        var combined = Text("")
        for (idx, line) in lines.enumerated() {
            let isActive = idx == activeIdx
            let isPast = idx < activeIdx
            let color: Color = isActive ? gold : (isPast ? .white.opacity(0.38) : .white.opacity(0.78))
            let weight: Font.Weight = isActive ? .bold : .medium
            let suffix = idx < lines.count - 1 ? "\n" : ""
            combined = Text("\(combined)\(Text(line + suffix).foregroundColor(color).fontWeight(weight))")
        }
        return combined
    }

    private func baseFontSize(for charCount: Int) -> CGFloat {
        switch charCount {
        case ..<95: return 14.0
        case ..<155: return 12.5
        case ..<215: return 11.0
        default: return 10.0
        }
    }

    private func parsedLines(from text: String) -> [String] {
        let raw = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return raw.isEmpty ? [text] : raw
    }
}
