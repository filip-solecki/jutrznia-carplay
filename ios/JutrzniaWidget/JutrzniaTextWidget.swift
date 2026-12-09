import WidgetKit
import SwiftUI

struct JutrzniaWidgetEntry: TimelineEntry {
    let date: Date
    let section: String
    let text: String
    let activeLineIndex: Int
    let segmentIndex: Int
    let totalSegments: Int
    let isPlaying: Bool
    let isEmpty: Bool
}

struct JutrzniaTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> JutrzniaWidgetEntry {
        JutrzniaWidgetEntry(
            date: Date(),
            section: "Psalm 63",
            text: "Boże, mój Boże, szukam Ciebie\ni pragnie Ciebie moja dusza.\nCiało moje tęskni za Tobą,\njak zeschła ziemia łaknąca wody.",
            activeLineIndex: 0,
            segmentIndex: 8,
            totalSegments: 49,
            isPlaying: true,
            isEmpty: false
        )
    }

    func getSnapshot(in context: Context, completion: @escaping (JutrzniaWidgetEntry) -> Void) {
        if let snap = JutrzniaSharedStore.load(),
           snap.segments.indices.contains(snap.currentSegmentIndex) {
            let seg = snap.segments[snap.currentSegmentIndex]
            completion(JutrzniaWidgetEntry(
                date: Date(),
                section: seg.displayHeader,
                text: seg.text,
                activeLineIndex: snap.currentLineIndex,
                segmentIndex: snap.currentSegmentIndex,
                totalSegments: snap.segments.count,
                isPlaying: snap.isPlaying,
                isEmpty: false
            ))
        } else {
            completion(placeholder(in: context))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<JutrzniaWidgetEntry>) -> Void) {
        let now = Date()
        guard let snap = JutrzniaSharedStore.load(), !snap.segments.isEmpty else {
            let empty = JutrzniaWidgetEntry(
                date: now,
                section: "Jutrznia",
                text: "Otwórz aplikację Jutrznia i naciśnij Play, aby wyświetlić tekst modlitwy.",
                activeLineIndex: 0,
                segmentIndex: 0,
                totalSegments: 0,
                isPlaying: false,
                isEmpty: true
            )
            completion(Timeline(entries: [empty], policy: .never))
            return
        }

        // If paused, show the current stanza statically
        guard snap.isPlaying else {
            let idx = max(0, min(snap.currentSegmentIndex, snap.segments.count - 1))
            let seg = snap.segments[idx]
            let entry = JutrzniaWidgetEntry(
                date: now,
                section: seg.displayHeader,
                text: seg.text,
                activeLineIndex: snap.currentLineIndex,
                segmentIndex: idx,
                totalSegments: snap.segments.count,
                isPlaying: false,
                isEmpty: false
            )
            completion(Timeline(entries: [entry], policy: .never))
            return
        }

        // Build a complete forward-looking karaoke timeline so iOS & CarPlay
        // flip every line and stanza automatically without background throttling!
        let rate = max(0.5, snap.playbackRate)
        let currentMediaSec = snap.playbackAnchorMediaSec + now.timeIntervalSince(snap.playbackAnchorDate) * rate

        var entries: [JutrzniaWidgetEntry] = []
        let total = snap.segments.count

        for (segIdx, seg) in snap.segments.enumerated() {
            if seg.endSec < currentMediaSec { continue }

            let lines = seg.text
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let lineCount = max(1, lines.count)
            let segDur = max(0.5, seg.endSec - seg.startSec)
            let totalChars = Double(lines.reduce(0) { $0 + max(1, $1.count) })

            var acc = 0.0
            for lineIdx in 0..<lineCount {
                let lineStartSec = seg.startSec + segDur * acc
                let lineChars = lineIdx < lines.count ? Double(max(1, lines[lineIdx].count)) : 1.0
                let lineEndSec = seg.startSec + segDur * (acc + lineChars / max(1.0, totalChars))
                acc += lineChars / max(1.0, totalChars)

                if lineEndSec < currentMediaSec { continue }

                let wallOffset = (lineStartSec - snap.playbackAnchorMediaSec) / rate
                let entryDate = max(now, snap.playbackAnchorDate.addingTimeInterval(wallOffset))

                entries.append(JutrzniaWidgetEntry(
                    date: entryDate,
                    section: seg.displayHeader,
                    text: seg.text,
                    activeLineIndex: lineIdx,
                    segmentIndex: segIdx,
                    totalSegments: total,
                    isPlaying: true,
                    isEmpty: false
                ))

                if entries.count >= 180 { break }
            }
            if entries.count >= 180 { break }
        }

        if entries.isEmpty {
            let last = snap.segments[total - 1]
            entries.append(JutrzniaWidgetEntry(
                date: now,
                section: last.displayHeader,
                text: last.text,
                activeLineIndex: 0,
                segmentIndex: total - 1,
                totalSegments: total,
                isPlaying: false,
                isEmpty: false
            ))
        } else if let lastSeg = snap.segments.last {
            let endWall = snap.playbackAnchorDate.addingTimeInterval(
                (lastSeg.endSec - snap.playbackAnchorMediaSec) / rate + 2.0
            )
            if endWall > now {
                entries.append(JutrzniaWidgetEntry(
                    date: endWall,
                    section: "Jutrznia zakończona",
                    text: "Bogu niech będą dzięki.\nAmen.",
                    activeLineIndex: 0,
                    segmentIndex: total - 1,
                    totalSegments: total,
                    isPlaying: false,
                    isEmpty: false
                ))
            }
        }

        completion(Timeline(entries: entries, policy: .never))
    }
}

struct JutrzniaTextWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: JutrzniaWidgetEntry
    private let gold = Color(red: 0.98, green: 0.80, blue: 0.36)

    var body: some View {
        let lines = parsedLines(from: entry.text)
        let activeIdx = max(0, min(entry.activeLineIndex, max(0, lines.count - 1)))

        VStack(alignment: .leading, spacing: 6) {
            // Compact top bar: section + progress counter
            HStack(spacing: 4) {
                Image(systemName: entry.isPlaying ? "sun.horizon.fill" : "pause.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(gold)
                Text(entry.section.uppercased())
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(gold)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if entry.totalSegments > 0 {
                    Text("\(entry.segmentIndex + 1)/\(entry.totalSegments)")
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.55))
                }
            }

            if family == .systemSmall {
                // CarPlay-optimized layout: show full wrapped active line (ZERO "..." truncation!)
                // plus a preview of the next line underneath.
                let activeLine = lines.indices.contains(activeIdx) ? lines[activeIdx] : entry.text
                let nextLine: String? = lines.indices.contains(activeIdx + 1) ? lines[activeIdx + 1] : nil

                Spacer(minLength: 2)

                Text((entry.isEmpty ? "" : "▸ ") + activeLine)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(entry.isEmpty ? .white : gold)
                    .multilineTextAlignment(.leading)
                    .lineSpacing(2)
                    .minimumScaleFactor(0.55)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if let nextLine, !entry.isEmpty {
                    Text(nextLine)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white.opacity(0.62))
                        .multilineTextAlignment(.leading)
                        .lineSpacing(1)
                        .minimumScaleFactor(0.65)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                Spacer(minLength: 0)
            } else {
                // Medium / Large iPhone widgets: full stanza wrapped cleanly without ellipsis
                Spacer(minLength: 2)
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { idx, line in
                        let isActive = !entry.isEmpty && idx == activeIdx
                        let isPast = !entry.isEmpty && idx < activeIdx

                        Text((isActive ? "▸ " : "") + line)
                            .font(isActive ? .system(size: 16, weight: .bold) : .system(size: 14, weight: .medium))
                            .foregroundStyle(
                                isActive ? gold : (isPast ? .white.opacity(0.38) : .white.opacity(0.75))
                            )
                            .multilineTextAlignment(.leading)
                            .minimumScaleFactor(0.6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .padding(family == .systemSmall ? 11 : 14)
        .containerBackground(for: .widget) {
            Color(red: 0.04, green: 0.05, blue: 0.09)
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

struct JutrzniaTextWidget: Widget {
    let kind: String = "JutrzniaTextWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: JutrzniaTimelineProvider()) { entry in
            JutrzniaTextWidgetView(entry: entry)
        }
        .configurationDisplayName("Tekst Jutrzni")
        .description("Wyświetla bieżącą strofę Jutrzni z podświetlaniem aktualnej linijki (idealny do CarPlay).")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}
