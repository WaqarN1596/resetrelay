import AppKit
import Foundation
import ResetRadarCore

/// Draws a crisp 18x18 vector radar glyph for the macOS menu bar.
/// Uses distinct shapes/badges AND restrained semantic tints so every state
/// is distinguishable by both shape and color in light & dark appearances.
enum RadarIconRenderer {
    static func image(for state: ResetState, size: CGFloat = 18) -> NSImage {
        let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let center = NSPoint(x: rect.midX, y: rect.midY)
            let primaryColor = color(for: state)

            // Outer radar ring
            let outerRadius: CGFloat = 7.0
            let outerPath = NSBezierPath(
                ovalIn: NSRect(
                    x: center.x - outerRadius,
                    y: center.y - outerRadius,
                    width: outerRadius * 2,
                    height: outerRadius * 2
                )
            )
            outerPath.lineWidth = state == .idle ? 1.25 : 1.4
            primaryColor.withAlphaComponent(state == .stale ? 0.35 : (state == .idle ? 0.72 : 0.95)).setStroke()
            outerPath.stroke()

            // Inner radar arc
            let innerRadius: CGFloat = 4.0
            let innerPath = NSBezierPath()
            innerPath.appendArc(withCenter: center, radius: innerRadius, startAngle: 20, endAngle: 250)
            innerPath.lineWidth = 1.2
            innerPath.lineCapStyle = .round
            primaryColor.withAlphaComponent(state == .stale ? 0.3 : 0.85).setStroke()
            innerPath.stroke()

            // Sweep line for active states
            if state == .rollingOut || state == .highLikelihood || state == .announced {
                let sweep = NSBezierPath()
                sweep.move(to: center)
                let angle: CGFloat = state == .rollingOut ? 0.7 : (state == .announced ? 1.2 : 0.35)
                sweep.line(to: NSPoint(
                    x: center.x + cos(angle) * outerRadius,
                    y: center.y + sin(angle) * outerRadius
                ))
                sweep.lineWidth = 1.25
                sweep.lineCapStyle = .round
                primaryColor.setStroke()
                sweep.stroke()
            }

            // Center dot
            let dotRadius: CGFloat = 1.6
            let dot = NSBezierPath(
                ovalIn: NSRect(
                    x: center.x - dotRadius,
                    y: center.y - dotRadius,
                    width: dotRadius * 2,
                    height: dotRadius * 2
                )
            )
            primaryColor.withAlphaComponent(state == .stale ? 0.4 : 1.0).setFill()
            dot.fill()

            // Distinct shape badge in bottom-right corner for quick glanceability & colorblind accessibility
            if let badgeSymbol = badge(for: state) {
                let badgeRect = NSRect(x: rect.maxX - 7.5, y: rect.minY, width: 7.5, height: 7.5)
                NSColor.controlBackgroundColor.withAlphaComponent(0.9).setFill()
                NSBezierPath(ovalIn: badgeRect).fill()

                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 6.2, weight: .bold),
                    .foregroundColor: primaryColor
                ]
                let s = badgeSymbol as NSString
                let sz = s.size(withAttributes: attrs)
                s.draw(
                    at: NSPoint(
                        x: badgeRect.midX - sz.width / 2,
                        y: badgeRect.midY - sz.height / 2 + 0.2
                    ),
                    withAttributes: attrs
                )
            }

            return true
        }
        img.isTemplate = (state == .idle)
        img.accessibilityDescription = state.accessibilityLabel
        return img
    }

    static func color(for state: ResetState) -> NSColor {
        switch state {
        case .idle: return .labelColor
        case .highLikelihood: return NSColor.systemYellow.blended(withFraction: 0.25, of: .systemOrange) ?? .systemYellow
        case .officialHint: return .systemPurple
        case .announced: return .systemBlue
        case .rollingOut: return .systemCyan
        case .confirmed: return .systemGreen
        case .bankedAvailable: return .systemOrange
        case .stale: return .secondaryLabelColor
        }
    }

    private static func badge(for state: ResetState) -> String? {
        switch state {
        case .idle: return nil
        case .highLikelihood: return "!"
        case .officialHint: return "…"
        case .announced: return "◆"
        case .rollingOut: return "↻"
        case .confirmed: return "✓"
        case .bankedAvailable: return "+"
        case .stale: return "⚠"
        }
    }
}
