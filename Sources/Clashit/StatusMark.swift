import AppKit

/// Redrawn for the menu bar. Native template rendering handles dark, light,
/// inactive and selected backgrounds independently of the window theme.
@MainActor enum StatusMark {
    static let idle = make(running: false)
    static let active = make(running: true)

    private static func make(running: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            draw(in: context, running: running)
            return true
        }
        image.isTemplate = true
        return image
    }
    nonisolated private static func draw(in context: CGContext, running: Bool) {
        // Keep the same optical bounds in both states. The lower edge of the
        // triangle sits just above the baseline to compensate for its weight.
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: 0.90, y: 0.74)
        context.scaleBy(x: 0.90, y: 0.90)
        let mark = CGMutablePath()
        mark.move(to: .init(x: 0.65, y: 11.9))
        mark.addLine(to: .init(x: 6.63, y: 2.42))
        mark.addCurve(
            to: .init(x: 11.37, y: 2.42), control1: .init(x: 7.74, y: 0.63), control2: .init(x: 10.26, y: 0.63))
        mark.addLine(to: .init(x: 13.8, y: 6.27))
        mark.addCurve(
            to: .init(x: 13.69, y: 7.12), control1: .init(x: 14.02, y: 6.61), control2: .init(x: 13.97, y: 6.87))
        mark.addCurve(
            to: .init(x: 2.22, y: 14.86), control1: .init(x: 10.54, y: 10.12), control2: .init(x: 4.8, y: 8.23))
        mark.addCurve(
            to: .init(x: 0.65, y: 11.9), control1: .init(x: 2.06, y: 15.42), control2: .init(x: -0.75, y: 14.19))
        mark.closeSubpath()
        if !running {
            mark.move(to: .init(x: 3.40, y: 10.56))
            mark.addLine(to: .init(x: 8.00, y: 3.35))
            mark.addCurve(
                to: .init(x: 10, y: 3.35), control1: .init(x: 8.47, y: 2.59), control2: .init(x: 9.53, y: 2.59))
            mark.addLine(to: .init(x: 12.00, y: 6.52))
            mark.addCurve(
                to: .init(x: 3.61, y: 10.72), control1: .init(x: 9.53, y: 8.12), control2: .init(x: 6.0, y: 7.67))
            mark.addQuadCurve(to: .init(x: 3.40, y: 10.56), control: .init(x: 3.19, y: 11.09))
            mark.closeSubpath()
        }
        mark.move(to: .init(x: 3.87, y: 15.18))
        mark.addCurve(
            to: .init(x: 14.74, y: 8.54), control1: .init(x: 5.77, y: 10.65), control2: .init(x: 11.45, y: 11.82))
        mark.addCurve(
            to: .init(x: 15.38, y: 8.62), control1: .init(x: 14.94, y: 8.34), control2: .init(x: 15.21, y: 8.37))
        mark.addLine(to: .init(x: 17.35, y: 11.9))
        mark.addCurve(
            to: .init(x: 15.18, y: 15.85), control1: .init(x: 18.47, y: 13.72), control2: .init(x: 17.21, y: 15.85))
        mark.addLine(to: .init(x: 4.26, y: 15.85))
        mark.addCurve(
            to: .init(x: 3.87, y: 15.18), control1: .init(x: 3.88, y: 15.85), control2: .init(x: 3.7, y: 15.54))
        mark.closeSubpath()
        context.setFillColor(gray: 0, alpha: 1)
        context.addPath(mark)
        context.drawPath(using: .eoFill)
    }
}
