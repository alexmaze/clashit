import AppKit

// Standalone optical check for the packaged ICNS and the actual NSImage templates.
@main @MainActor
struct IconPreview {
    static func bitmap(_ w: Int, _ h: Int) -> NSBitmapImageRep {
        NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
            bitsPerPixel: 0)!
    }

    static func coverage(_ image: NSImage, scale: Int) -> CGFloat {
        precondition(image.isTemplate && image.size == NSSize(width: 18, height: 18))
        let rep = bitmap(18 * scale, 18 * scale)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current!.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        image.draw(at: .zero, from: .zero, operation: .sourceOver, fraction: 1)
        var pixels: CGFloat = 0
        var box = CGRect.null
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide {
                let alpha = rep.colorAt(x: x, y: y)!.alphaComponent
                pixels += alpha
                if alpha > 0.3 { box = box.union(CGRect(x: x, y: y, width: 1, height: 1)) }
            }
        }
        let pt = CGFloat(scale)
        precondition((15...18).contains(box.width / pt) && (13...16).contains(box.height / pt))
        print("Menu @\(scale)x, bounds \(box), ink \(Int(pixels/(pt*pt))) pt²")
        return pixels / (pt * pt)
    }

    static func main() throws {
        for scale in [1, 2] {
            let idle = coverage(StatusMark.idle, scale: scale)
            let active = coverage(StatusMark.active, scale: scale)
            precondition(active > idle * 1.15)
        }
        let app = NSImage(contentsOfFile: "dist/Clashit.app/Contents/Resources/Clashit.icns")!
        let sizes = Set(app.representations.map(\.pixelsWide))
        precondition(sizes.isSuperset(of: [16, 32, 64, 128, 256, 512, 1024]))
        let rep = bitmap(1320, 544)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let ctx = NSGraphicsContext(bitmapImageRep: rep)!
        NSGraphicsContext.current = ctx
        let g = ctx.cgContext
        g.scaleBy(x: 2, y: 2)
        ctx.imageInterpolation = .high
        func ink(_ hex: Int) -> NSColor {
            NSColor(
                srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: 1)
        }
        func label(_ title: String, _ x: CGFloat, _ y: CGFloat, _ font: NSFont, _ color: NSColor) {
            let values: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            let height = title.size(withAttributes: values).height
            title.draw(at: .init(x: x, y: round(y - height * 0.5)), withAttributes: values)
        }
        func icon(_ image: NSImage, _ x: CGFloat, _ y: CGFloat, _ color: NSColor) {
            g.beginTransparencyLayer(auxiliaryInfo: nil)
            let frame = NSRect(
                x: round(x - image.size.width / 2), y: y - image.size.height / 2, width: image.size.width,
                height: image.size.height)
            image.draw(in: frame)
            color.setFill()
            frame.fill(using: .sourceIn)
            g.endTransparencyLayer()
        }
        let page = NSRect(x: 0, y: 0, width: 660, height: 272)
        NSGradient(starting: ink(0xd4e3f7), ending: ink(0xf0f4fb))!.draw(in: page, angle: 20)
        app.draw(in: NSRect(x: 11, y: 7, width: 258, height: 258))
        label("Clashit", 292, 209, .systemFont(ofSize: 26, weight: .semibold), ink(0x182334))
        for running in [false, true] {
            let center: CGFloat = running ? 71 : 135
            label(running ? "运行中" : "已停止", 293, center, .systemFont(ofSize: 13, weight: .medium), ink(0x455778))
            let bar = NSRect(x: 361, y: center - 21, width: 257, height: 42)
            let shape = NSBezierPath(roundedRect: bar, xRadius: 12, yRadius: 12)
            (running ? ink(0x232e42) : ink(0xfcfdff)).setFill()
            shape.fill()
            let fg = running ? ink(0xf6f9ff) : ink(0x182331)
            icon(running ? StatusMark.active : StatusMark.idle, 389, center, fg)
            for (x, name) in [
                (428.0, "battery.75percent"), (466, "wifi"), (500, "magnifyingglass"), (532, "switch.2"),
            ] {
                icon(NSImage(systemSymbolName: name, accessibilityDescription: nil)!, x, center, fg)
            }
            label("9:41", 562, center, .monospacedDigitSystemFont(ofSize: 13, weight: .medium), fg)
        }
        try rep.representation(using: .png, properties: [:])!.write(
            to: URL(fileURLWithPath: "dist/Clashit-Icons.png"))
    }
}
