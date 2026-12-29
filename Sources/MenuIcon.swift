import AppKit

/// The menu bar icon: a square Caps Lock key with its light cut out at the top
/// left and its symbol at the bottom left. Every straight edge is on a whole
/// pixel of a Retina screen (half a point), so none of them blur.
@MainActor
enum MenuIcon {
    // Made once, because the icon can change many times a second.
    static let dark = make(lit: false)
    static let lit = make(lit: true)        // green, like the light itself

    private static func make(lit: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { bounds in
            let key = NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4)
            key.append(NSBezierPath(ovalIn: NSRect(x: 2, y: 11, width: 3, height: 3)))      // light
            key.append(arrow)
            key.append(NSBezierPath(roundedRect: NSRect(x: 3.5, y: 2, width: 4, height: 2),
                                    xRadius: 0.5, yRadius: 0.5))                            // bar
            key.windingRule = .evenOdd
            (lit ? NSColor.systemGreen : .black).setFill()
            key.fill()
            return true
        }
        image.isTemplate = !lit         // macOS colors the dark one to suit the menu bar
        image.accessibilityDescription = "Caps Pulse"
        return image
    }

    /// The slopes are exactly 45 degrees, the cleanest angle on a pixel grid.
    /// Rounding pulls the side points in by half a point, so the left one starts
    /// at 1.5 to end up at 2, right below the edge of the light.
    nonisolated private static var arrow: NSBezierPath {
        let corners: [(x: CGFloat, y: CGFloat, radius: CGFloat)] = [
            (5.5, 9.5, 0.7), (9.5, 5.5, 0.35), (7.5, 5.5, 0), (7.5, 4.5, 0.4),
            (3.5, 4.5, 0.4), (3.5, 5.5, 0), (1.5, 5.5, 0.35),
        ]
        let path = NSBezierPath()
        path.move(to: NSPoint(x: 3.5, y: 7.5))      // halfway up the left slope
        for (index, corner) in corners.enumerated() {
            let after = corners[(index + 1) % corners.count]
            let point = NSPoint(x: corner.x, y: corner.y)
            if corner.radius > 0 {
                path.appendArc(from: point, to: NSPoint(x: after.x, y: after.y), radius: corner.radius)
            } else {
                path.line(to: point)
            }
        }
        path.close()
        return path
    }
}
