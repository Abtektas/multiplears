import AppKit
import SwiftUI

/// The five sound bars of the logo, on a 24 point grid. `assets/icon.svg` holds the same shape.
enum Logo {
    static let width: CGFloat = 2.6
    /// Position and vertical extent of each bar, seen from the top.
    static let bars: [(x: CGFloat, top: CGFloat, bottom: CGFloat)] = [
        (3.5, 5, 19), (7.75, 6.5, 12.5), (12, 10.5, 16.5), (16.25, 6.5, 12.5), (20.5, 5, 19),
    ]
    static let colors: [Color] = [coral, coral, .white, teal, teal]
    static let coral = Color(red: 1, green: 0.48, blue: 0.4)
    static let teal = Color(red: 0.25, green: 0.84, blue: 0.76)
    static let ink = Color(red: 0.13, green: 0.15, blue: 0.27)

    /// Bar `index` as a capsule inside a square of the given size.
    static func rect(_ index: Int, in size: CGFloat) -> CGRect {
        let bar = bars[index], scale = size / 24
        return CGRect(x: (bar.x - width / 2) * scale, y: (bar.top - width / 2) * scale,
                      width: width * scale, height: (bar.bottom - bar.top + width) * scale)
    }

    /// Menu bar icons. While sharing, the bars are cut out of a filled tile. The image is 2 points wider
    /// than the bar grid, so the tile has the same margin on all sides.
    static let idleIcon = menuBarIcon(filled: false)
    static let sharingIcon = menuBarIcon(filled: true)

    private static func menuBarIcon(filled: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 20, height: 18), flipped: true) { bounds in
            NSColor.black.setFill()
            if filled {
                NSBezierPath(roundedRect: bounds, xRadius: 4.5, yRadius: 4.5).fill()
                NSGraphicsContext.current?.compositingOperation = .destinationOut
            }
            for index in bars.indices {
                // Whole points keep the thin bars sharp on every display.
                let bar = NSIntegralRectWithOptions(rect(index, in: 18).offsetBy(dx: 1, dy: 0), .alignAllEdgesNearest)
                NSBezierPath(roundedRect: bar, xRadius: bar.width / 2, yRadius: bar.width / 2).fill()
            }
            return true
        }
        // macOS colors a template image to match the menu bar.
        image.isTemplate = true
        return image
    }
}

/// The colored logo tile inside the menu.
struct LogoTile: View {
    let size: CGFloat

    var body: some View {
        Canvas { context, area in
            let tile = CGRect(origin: .zero, size: area)
            context.fill(Path(roundedRect: tile, cornerRadius: size * 0.24, style: .continuous), with: .color(Logo.ink))
            let glyph = size * 0.7, inset = (size - glyph) / 2
            for index in Logo.bars.indices {
                let bar = Logo.rect(index, in: glyph).offsetBy(dx: inset, dy: inset)
                context.fill(Path(roundedRect: bar, cornerRadius: bar.width / 2), with: .color(Logo.colors[index]))
            }
        }
        // Keeps the edge visible on a dark menu.
        .overlay(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous).strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
