import AppKit

private typealias Point = (CGFloat, CGFloat)
private func pt(_ p: Point) -> CGPoint { .init(x: p.0, y: p.1) }
private func color(_ hex: Int, _ a: CGFloat = 1) -> CGColor {
    CGColor(
        srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
        blue: CGFloat(hex & 255) / 255, alpha: a)
}
extension CGMutablePath {
    fileprivate func m(_ x: CGFloat, _ y: CGFloat) { move(to: CGPoint(x: x, y: y)) }
    fileprivate func l(_ x: CGFloat, _ y: CGFloat) { addLine(to: CGPoint(x: x, y: y)) }
    fileprivate func c(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat, _ x: CGFloat, _ y: CGFloat) {
        addCurve(to: CGPoint(x: x, y: y), control1: CGPoint(x: x1, y: y1), control2: CGPoint(x: x2, y: y2))
    }
}
private func path(_ body: (CGMutablePath) -> Void) -> CGPath {
    let p = CGMutablePath()
    body(p)
    p.closeSubpath()
    return p
}

private let space = CGColorSpace(name: CGColorSpace.sRGB)!

/// Shared sRGB artwork for the app icon and the transparent profile switcher.
struct IconArtwork {
    static let deepBlue = 0x1952ff
    static let brightBlue = 0x4692ff

    @MainActor static let profileMark = NSImage(
        cgImage: render(pixels: 128, markOnly: true), size: NSSize(width: 23, height: 23))

    private let markOnly: Bool
    private let g: CGContext
    private let scale: CGFloat
    private let size: Int
    private func layer(_ p: CGPath? = nil, _ body: () -> Void) {
        g.saveGState()
        if let p {
            g.addPath(p)
            g.clip()
        }
        body()
        g.restoreGState()
    }
    private func fill(_ p: CGPath, _ tint: CGColor) {
        g.addPath(p)
        g.setFillColor(tint)
        g.fillPath()
    }
    private func line(_ p: CGPath, _ tint: CGColor, _ width: CGFloat) {
        g.addPath(p)
        g.setStrokeColor(tint)
        g.setLineWidth(width)
        g.strokePath()
    }
    private func linear(_ from: Point, _ to: Point, _ colors: [CGColor], _ stops: [CGFloat]? = nil) {
        let paint = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: stops)!
        g.drawLinearGradient(
            paint, start: pt(from), end: pt(to), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
    private func glow(_ at: Point, _ radius: CGFloat, _ hex: Int, _ opacity: CGFloat) {
        let paint = CGGradient(
            colorsSpace: space, colors: [color(hex, opacity), color(hex, 0)] as CFArray, locations: nil)!
        g.drawRadialGradient(
            paint, startCenter: pt(at), startRadius: 0, endCenter: pt(at), endRadius: radius, options: [])
    }
    private func shadow(_ p: CGPath, _ dy: CGFloat, _ blur: CGFloat, _ shade: CGColor, _ tint: CGColor) {
        layer {
            g.setShadow(offset: CGSize(width: 0, height: -dy * scale), blur: blur * scale, color: shade)
            fill(p, tint)
        }
    }
    private func inner(_ p: CGPath, _ dy: CGFloat, _ blur: CGFloat, _ shade: CGColor) {
        layer(p) {
            let hole = CGMutablePath()
            hole.addRect(CGRect(x: -1024, y: -1024, width: 3072, height: 3072))
            hole.addPath(p)
            // Keep the opaque source outside the crop to avoid a dark fringe.
            g.setShadow(offset: CGSize(width: 3072 * scale, height: -dy * scale), blur: blur * scale, color: shade)
            g.translateBy(x: -3072, y: 0)
            g.setFillColor(color(0))
            g.addPath(hole)
            g.drawPath(using: .eoFill)
        }
    }
    // 824-unit tile with continuous shoulders. Three cubic spans per corner
    // keep the edges straight and avoid the abrupt join of a circular radius.
    private var plate: CGPath {
        path { p in
            p.m(375, 100)
            p.l(649, 100)
            p.c(739, 100, 782, 109, 824, 133)
            p.c(853, 149, 875, 171, 891, 200)
            p.c(915, 242, 924, 285, 924, 375)
            p.l(924, 649)
            p.c(924, 739, 915, 782, 891, 824)
            p.c(875, 853, 853, 875, 824, 891)
            p.c(782, 915, 739, 924, 649, 924)
            p.l(375, 924)
            p.c(285, 924, 242, 915, 200, 891)
            p.c(171, 875, 149, 853, 133, 824)
            p.c(109, 782, 100, 739, 100, 649)
            p.l(100, 375)
            p.c(100, 285, 109, 242, 133, 200)
            p.c(149, 171, 171, 149, 200, 133)
            p.c(242, 109, 285, 100, 375, 100)
        }
    }
    private func porcelain() {
        let p = plate
        shadow(p, 12, 24, color(0x0c1830, 0.20), color(0xffffff))
        shadow(p, 3, 6, color(0x0c1830, 0.07), color(0xffffff))
        layer(p) {
            linear((512, 110), (512, 918), [color(0xffffff), color(0xf9faff), color(0xedeff5)])
            glow((501, 330), 490, 0xffffff, 0.95)
            inner(p, -9, 33, color(0xffffff, 1))
            line(p, color(0xffffff, 0.86), 9)
        }
    }
    private func gloss(_ p: CGPath) {
        guard size >= 64 else { return }
        inner(p, 1, 9, color(0x1921b6, 0.35))
        inner(p, 8, 5, color(0xf4ffff, 0.80))
        inner(p, -5, 6, color(0xb7ddff, 0.58))
        layer(p) { line(p, color(0x3a50ee, 0.35), 4.5) }
    }
    private func cast(_ p: CGPath) {
        guard !markOnly else { return }
        if size <= 32 {
            fill(p, color(0x3370fe))
            return
        }
        shadow(p, 14, 29, color(0x1c47aa, 0.23), color(Self.brightBlue))
    }

    private func mountain() {
        let top = path { p in
            p.m(210, 599)
            p.l(415, 281)
            p.c(461, 209, 558, 209, 605, 281)
            p.l(693, 417)
            p.c(701, 429, 701, 441, 689, 453)
            p.c(631, 512, 567, 529, 465, 552)
            p.c(364, 575, 292, 620, 261, 695)
            p.c(256, 708, 247, 711, 236, 703)
            p.c(200, 680, 186, 637, 210, 599)
        }
        let low = path { p in
            p.m(307, 713)
            p.c(340, 651, 404, 618, 502, 597)
            p.c(607, 574, 669, 547, 719, 493)
            p.c(729, 482, 738, 484, 746, 496)
            p.l(813, 600)
            p.c(854, 664, 808, 746, 733, 746)
            p.l(326, 746)
            p.c(306, 746, 297, 732, 307, 713)
        }
        // At Finder/list sizes open the channel so a single row of pixels
        // never joins the peak to its reflection.
        let offset: CGFloat = size <= 16 ? 23 : (size <= 32 ? 11 : 0)
        g.translateBy(x: 0, y: -offset)
        cast(top)
        layer(top) {
            linear((405, 205), (525, 670), [color(0x74e1ff), color(0x348bff), color(0x1834f5)])
            glow((257, 457), 285, 0xa9f5ff, 0.53)
            glow((564, 539), 241, 0x3035ea, 0.85)
            glow((557, 291), 200, 0x94cdff, 0.68)
            glow((545, 534), 192, 0x3331e8, 0.65)
            let wing = path { p in
                p.m(179, 671)
                p.c(257, 453, 476, 530, 633, 301)
                p.l(779, 399)
                p.l(522, 703)
                p.l(259, 802)
            }
            layer(wing) { linear((500, 322), (573, 580), [color(0x36b2ff, 0.74), color(0x1b1df7, 0.7)]) }
        }
        gloss(top)
        g.translateBy(x: 0, y: 2 * offset)
        cast(low)
        layer(low) {
            linear((671, 487), (674, 752), [color(0x73e3ff), color(0x168dff), color(Self.deepBlue)])
            glow((395, 717), 364, 0x4220ee, 0.96)
            glow((593, 697), 250, 0x4231ff, 0.33)
            let fold = path { p in
                p.m(327, 747)
                p.c(500, 680, 651, 747, 782, 535)
                p.l(870, 628)
                p.l(765, 789)
            }
            layer(fold) { linear((771, 578), (709, 773), [color(0x08b7ff, 0.8), color(0x131af9, 0.78)]) }
        }
        gloss(low)
    }

    private static func bitmap(_ px: Int) -> CGContext {
        CGContext(
            data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }

    static func render(pixels: Int, markOnly: Bool = false) -> CGImage {
        let output = bitmap(pixels)
        // Supersample the glass edges, then downsample in premultiplied sRGB.
        let side = max(256, pixels * 2)
        let canvas = bitmap(side)
        // Center the blue paths within a tighter, transparent square for the sidebar.
        let units = CGFloat(side) / (markOnly ? 694 : 1024)
        let edge: CGFloat = pixels == 16 ? 1 : (CGFloat(pixels) * 100 / 1024).rounded()
        let tileScale = !markOnly && pixels < 128 ? (CGFloat(pixels) - 2 * edge) / CGFloat(pixels) * 1024 / 824 : 1
        canvas.translateBy(x: CGFloat(side) / 2, y: CGFloat(side) / 2)
        canvas.scaleBy(x: units * tileScale, y: -units * tileScale)
        canvas.translateBy(x: -512, y: markOnly ? -487 : -512)
        let art = IconArtwork(markOnly: markOnly, g: canvas, scale: units * tileScale, size: pixels)
        if !markOnly { art.porcelain() }
        art.mountain()
        output.interpolationQuality = .high
        output.draw(canvas.makeImage()!, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
        return output.makeImage()!
    }
}
