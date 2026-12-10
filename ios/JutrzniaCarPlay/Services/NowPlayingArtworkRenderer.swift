import UIKit

/// Renders a high-contrast, dark-mode text card as a 600x600 UIImage
/// for `MPMediaItemPropertyArtwork`, with karaoke-style active line highlighting.
enum NowPlayingArtworkRenderer {
    static func render(
        section: String,
        text: String,
        activeLineIndex: Int,
        segmentIndex: Int,
        totalSegments: Int
    ) -> UIImage {
        let size = CGSize(width: 600, height: 600)
        let renderer = UIGraphicsImageRenderer(size: size)

        return renderer.image { ctx in
            // Deep dark background for glare-free driving visibility
            let bgColors = [
                UIColor(red: 0.06, green: 0.07, blue: 0.11, alpha: 1.0).cgColor,
                UIColor(red: 0.02, green: 0.03, blue: 0.06, alpha: 1.0).cgColor,
            ]
            if let gradient = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: bgColors as CFArray,
                locations: [0.0, 1.0]
            ) {
                ctx.cgContext.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: 0, y: 0),
                    end: CGPoint(x: 0, y: size.height),
                    options: []
                )
            }

            let padding: CGFloat = 36
            let gold = UIColor(red: 0.98, green: 0.80, blue: 0.36, alpha: 1.0)

            // Top gold section header
            let headerAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 22, weight: .bold),
                .foregroundColor: gold,
            ]
            let headerRect = CGRect(x: padding, y: 32, width: size.width - padding * 2, height: 34)
            section.uppercased().draw(in: headerRect, withAttributes: headerAttrs)

            // Subtle divider
            ctx.cgContext.setStrokeColor(UIColor(white: 1.0, alpha: 0.14).cgColor)
            ctx.cgContext.setLineWidth(1.5)
            ctx.cgContext.move(to: CGPoint(x: padding, y: 74))
            ctx.cgContext.addLine(to: CGPoint(x: size.width - padding, y: 74))
            ctx.cgContext.strokePath()

            // Split into lines and build attributed string with karaoke highlighting
            let lines = text
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let clampedActive = max(0, min(activeLineIndex, max(0, lines.count - 1)))

            let bodyRect = CGRect(
                x: padding,
                y: 92,
                width: size.width - padding * 2,
                height: size.height - 162
            )

            func buildAttributed(fontSize: CGFloat) -> NSAttributedString {
                let result = NSMutableAttributedString()
                let paragraphStyle = NSMutableParagraphStyle()
                paragraphStyle.alignment = .left
                paragraphStyle.lineSpacing = 6
                paragraphStyle.paragraphSpacing = 12
                paragraphStyle.lineBreakMode = .byWordWrapping

                for (idx, line) in lines.enumerated() {
                    let isActive = idx == clampedActive
                    let isPast = idx < clampedActive

                    let prefix = isActive ? "▸ " : ""
                    let color: UIColor = isActive
                        ? gold
                        : (isPast ? UIColor(white: 1.0, alpha: 0.38) : UIColor(white: 1.0, alpha: 0.65))
                    let weight: UIFont.Weight = isActive ? .bold : .medium

                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: UIFont.systemFont(ofSize: fontSize, weight: weight),
                        .foregroundColor: color,
                        .paragraphStyle: paragraphStyle,
                    ]
                    let suffix = idx < lines.count - 1 ? "\n" : ""
                    result.append(NSAttributedString(string: prefix + line + suffix, attributes: attrs))
                }
                return result
            }

            // Dynamically scale font to fit cleanly with zero clipping even on 250+ char prayers
            var fontSize: CGFloat = 40
            var attributed = buildAttributed(fontSize: fontSize)
            while fontSize >= 18 {
                attributed = buildAttributed(fontSize: fontSize)
                let bounding = attributed.boundingRect(
                    with: CGSize(width: bodyRect.width, height: .greatestFiniteMagnitude),
                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                    context: nil
                )
                if bounding.height <= bodyRect.height {
                    break
                }
                fontSize -= 2
            }

            let finalHeight = attributed.boundingRect(
                with: CGSize(width: bodyRect.width, height: bodyRect.height),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                context: nil
            ).height
            let centeredY = bodyRect.minY + max(0, (bodyRect.height - finalHeight) / 2)
            let drawRect = CGRect(
                x: bodyRect.minX,
                y: centeredY,
                width: bodyRect.width,
                height: bodyRect.height
            )
            attributed.draw(with: drawRect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)

            // Bottom progress bar + counter
            let barY = size.height - 46
            let barWidth = size.width - padding * 2 - 90
            let progress = totalSegments > 0 ? CGFloat(segmentIndex + 1) / CGFloat(totalSegments) : 0

            let trackPath = UIBezierPath(
                roundedRect: CGRect(x: padding, y: barY, width: barWidth, height: 8),
                cornerRadius: 4
            )
            UIColor(white: 1.0, alpha: 0.16).setFill()
            trackPath.fill()

            let fillPath = UIBezierPath(
                roundedRect: CGRect(x: padding, y: barY, width: max(8, barWidth * progress), height: 8),
                cornerRadius: 4
            )
            gold.setFill()
            fillPath.fill()

            let counter = "\(segmentIndex + 1)/\(max(1, totalSegments))"
            let counterAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedDigitSystemFont(ofSize: 20, weight: .medium),
                .foregroundColor: UIColor(white: 0.75, alpha: 1.0),
            ]
            let counterSize = (counter as NSString).size(withAttributes: counterAttrs)
            (counter as NSString).draw(
                at: CGPoint(x: size.width - padding - counterSize.width, y: barY - 8),
                withAttributes: counterAttrs
            )
        }
    }
}
