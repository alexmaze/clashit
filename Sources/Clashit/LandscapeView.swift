import ClashCore
import SwiftUI

/// A fixed illustration in an 800 x 248 coordinate space. The seeded geometry
/// is independent of traffic updates, screen resolution and window resizing.
struct LandscapeView: View, Equatable {
    let scene: Landscape
    let night: Bool

    var body: some View {
        Canvas { context, size in
            guard size.width > 0, size.height > 0 else { return }
            context.scaleBy(x: size.width / 800, y: size.height / 248)
            var painter = Painter(context: context, night: night)
            painter.paint(scene, aspect: (size.height / 248) / (size.width / 800))
        }
        .mask {
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black.opacity(0.055), location: 0.19),
                    .init(color: .black.opacity(0.78), location: 0.48),
                    .init(color: .black, location: 0.7),
                ], startPoint: .leading, endPoint: .trailing)
        }
        .mask {
            LinearGradient(
                stops: [
                    .init(color: .black, location: 0.62),
                    .init(color: .black.opacity(0.7), location: 0.8),
                    .init(color: .clear, location: 1),
                ], startPoint: .top, endPoint: .bottom)
        }
        .accessibilityHidden(true).allowsHitTesting(false)
    }
}

private struct Painter {
    typealias Point = (CGFloat, CGFloat)
    var context: GraphicsContext
    let night: Bool
    var seed: UInt32 = 120
    var snow: Color { Color(rgb: night ? 0xa9c5de : 0xfafdff) }
    var ice: Color { Color(rgb: night ? 0x6685a5 : 0xc5daec) }
    var mist: Color { Color(rgb: night ? 0x496d98 : 0x88acd4) }
    var ridge: Color { Color(rgb: night ? 0x38587d : 0x567fb2) }
    var deep: Color { Color(rgb: night ? 0x203d60 : 0x416699) }

    mutating func random() -> CGFloat {
        seed = 1_664_525 &* seed &+ 1_013_904_223
        return CGFloat(seed) / 4_294_967_296
    }
    func fill(_ path: Path, _ color: Color, _ opacity: Double = 1) {
        context.fill(path, with: .color(color.opacity(opacity)))
    }
    func wash(_ path: Path, _ top: CGFloat, _ bottom: CGFloat, _ a: Color, _ b: Color) {
        context.fill(
            path,
            with: .linearGradient(
                Gradient(colors: [a, b]), startPoint: .init(x: 0, y: top), endPoint: .init(x: 0, y: bottom)))
    }
    func polygon(_ points: [Point]) -> Path {
        Path { path in
            for (i, p) in points.enumerated() {
                let v = CGPoint(x: p.0, y: p.1)
                if i == 0 { path.move(to: v) } else { path.addLine(to: v) }
            }
            path.closeSubpath()
        }
    }
    mutating func rough(_ points: [Point], amount: CGFloat, depth: Int) -> [Point] {
        guard let first = points.first else { return [] }
        var output = [first]
        func segment(_ a: Point, _ b: Point, _ n: Int, _ amplitude: CGFloat) {
            if n == 0 {
                output.append(b)
                return
            }
            let middle: Point = ((a.0 + b.0) / 2, (a.1 + b.1) / 2 + (random() - 0.5) * amplitude)
            segment(a, middle, n - 1, amplitude * 0.62)
            segment(middle, b, n - 1, amplitude * 0.62)
        }
        for (a, b) in zip(points, points.dropFirst()) { segment(a, b, depth, amount) }
        return output
    }
    mutating func hills(_ points: [Point], _ tint: Color, _ opacity: Double, _ noise: CGFloat) {
        let edge = rough(points, amount: noise, depth: 6)
        fill(polygon(edge + [(820, 260), (0, 260)]), tint, opacity)
    }

    mutating func paint(_ scene: Landscape, aspect: CGFloat) {
        wash(
            Path(CGRect(x: 0, y: 0, width: 800, height: 248)), 0, 248,
            Color(rgb: night ? 0x27384e : 0xdbe9f8), Color(rgb: night ? 0x222c3a : 0xfaf8f8))
        let sun: CGFloat = scene == .bay || scene == .harbour ? 447 : scene == .pacific ? 599 : 676
        let radius: CGFloat = 28
        let ratio = aspect
        wash(
            Path(ellipseIn: CGRect(x: sun - radius * ratio, y: 76, width: radius * 2 * ratio, height: radius * 2)),
            76, 132,
            Color(rgb: night ? 0xf5ceaa : 0xf2906c), Color(rgb: night ? 0xd1a699 : 0xf6c69f))
        for _ in 0..<27 {
            let rect = CGRect(
                x: 220 + random() * 555, y: 99 + random() * 68, width: 30 + random() * 170,
                height: 0.5 + random() * 3)
            fill(Path(ellipseIn: rect), snow, 0.09 + random() * 0.27)
        }
        hills(
            [
                (0, 188), (208, 150), (300, 135), (358, 147), (480, 132), (550, 145), (630, 144), (690, 132),
                (716, 125), (759, 129), (805, 114),
            ], mist, 0.24, 10)
        hills(
            [
                (0, 185), (214, 168), (263, 154), (345, 158), (455, 151), (540, 148), (619, 157), (692, 143),
                (748, 150), (803, 131),
            ], mist, 0.36, 8)
        switch scene {
        case .summit, .alps:
            if scene == .summit { summit() } else { alps() }
            hills(
                [
                    (0, 200), (138, 149), (230, 165), (311, 154), (377, 170), (418, 168), (494, 180), (579, 163),
                    (646, 173), (725, 155), (805, 139),
                ], ridge, 0.40, 9)
            wash(
                Path(CGRect(x: 0, y: 129, width: 800, height: 76)), 129, 205, Ink.sheet.opacity(0),
                Ink.sheet.opacity(0.88))
            hills(
                [
                    (0, 224), (206, 174), (290, 172), (367, 194), (409, 187), (463, 198), (545, 178), (624, 184),
                    (698, 163), (740, 166), (814, 148),
                ], deep, 0.58, 10)
            hills(
                [
                    (0, 225), (238, 187), (291, 196), (405, 208), (477, 201), (559, 193), (611, 200), (692, 183),
                    (735, 185), (810, 157),
                ], deep, 0.82, 7)
            for _ in 0..<135 {
                let x = 663 + random() * 150
                let y = 203 - (x - 670) * 0.22 + random() * 8
                let h = 3 + random() * 18
                fill(
                    polygon([
                        (x, y - h), (x - 2, y - 0.35 * h), (x - 1, y - 0.35 * h), (x - 4, y + 2), (x + 4, y + 2),
                        (x + 1, y - 0.35 * h), (x + 2, y - 0.35 * h),
                    ]), deep, 0.58)
            }
        case .harbour, .bay, .pacific:
            waterfront(scene, ratio: ratio)
        }
        for (x, y, w) in [(385.0, 85.0, 5.0), (399, 77, 4), (410, 88, 3), (372, 82, 2.8)] {
            var bird = Path()
            bird.move(to: .init(x: x - w, y: y - 2))
            bird.addQuadCurve(to: .init(x: x, y: y), control: .init(x: x - 1, y: y - 2))
            bird.addQuadCurve(to: .init(x: x + w, y: y - 3), control: .init(x: x + 1, y: y - 3))
            context.stroke(bird, with: .color(night ? snow.opacity(0.68) : deep.opacity(0.85)), lineWidth: 0.95)
        }
    }

    mutating func summit() {
        let rim: [Point] = [
            (125, 204), (260, 180), (335, 163), (399, 145), (445, 127), (485, 108), (507, 96), (527, 84), (534, 83),
            (539, 84), (544, 82.5), (554, 83), (560, 87), (595, 107), (632, 127), (684, 149), (729, 162),
            (800, 177), (855, 183),
        ]
        let mountain = polygon(rough(rim, amount: 2.7, depth: 4) + [(855, 221), (125, 221)])
        let saved = context
        context.clip(to: mountain)
        wash(mountain, 84, 202, ridge, ice)
        wash(
            polygon([(100, 60), (541, 60), (546, 90), (521, 123), (512, 140), (467, 200), (100, 200)]), 82, 202,
            mist, ice)
        for _ in 0..<136 {
            let u = random() * 2 - 1
            let x = 542 + u * 10
            let y = 82 + random() * 11
            let xx = 540 + u * (135 + random() * 183)
            let yy = 145 + random() * 58
            let midX = x + (xx - x) * 0.41
            let midY = y + (yy - y) * 0.54
            var edge = rough([(x, y), (midX, midY), (xx, yy)], amount: 5, depth: 4)
            edge += [(xx + random() * 21 - 10, yy), (midX + random() * 15 - 8, midY + random() * 9 - 5)]
            fill(polygon(edge), random() > 0.48 ? deep : snow, 0.055 + random() * 0.18)
        }
        let cap: [Point] = [
            (670, 137), (613, 117), (576, 104), (591, 118), (572, 109), (565, 109), (586, 129), (562, 112),
            (555, 103), (552, 109), (558, 120), (544, 102), (540, 116), (537, 108), (520, 130), (529, 111),
            (521, 118), (525, 103), (510, 118), (505, 119), (482, 137), (503, 113), (483, 127), (492, 114),
            (478, 120), (465, 122), (438, 139), (450, 123), (406, 132),
        ]
        fill(polygon([(406, 49), (670, 49)] + rough(cap, amount: 3.4, depth: 3)), snow)
        fill(
            polygon([
                (545, 82), (557, 83), (603, 104), (630, 125), (581, 107), (563, 99), (571, 112), (556, 97),
                (562, 112), (548, 94), (540, 100),
            ]), ice, 0.9)
        for _ in 0..<105 {
            let u = random() * 2 - 1
            let x = 540 + u * 14
            let y = 86 + random() * 16
            let w = u * (0.35 + random() * 2.25)
            let z = 9 + random() * 34
            let edge = rough([(x, y), (x + w * z * 0.38, y + z * 0.54), (x + w * z, y + z)], amount: 3, depth: 3)
            var streak = Path()
            streak.addLines(edge.map { CGPoint(x: $0.0, y: $0.1) })
            context.stroke(
                streak, with: .color((random() > 0.4 ? snow : ridge).opacity(0.14 + random() * 0.5)),
                lineWidth: 0.45 + random() * 0.85)
        }
        context = saved
    }

    mutating func alps() {
        for (x, y): Point in [(405, 109), (595, 94), (715, 112), (515, 73)] {
            let edge = rough(
                [
                    (x - 135, 190), (x - 62, y + 53), (x - 41, y + 43), (x, y), (x + 42, y + 39), (x + 69, y + 48),
                    (x + 144, 182),
                ], amount: 10, depth: 5)
            let peak = polygon(edge + [(x + 140, 213), (x - 135, 213)])
            wash(peak, y, 190, ice, mist)
            let saved = context
            context.clip(to: peak)
            fill(polygon([(x, y), (x + 150, y), (x + 150, 200), (x - 30, 200), (x + 11, y + 29)]), ridge, 0.72)
            for _ in 0..<40 {
                let t = random() * 2 - 1
                let dy = random() * 52 + 17
                let opacity = Double(random() * 0.45)
                fill(polygon([(x, y - 8), (x + t * 75, y + dy), (x + t * 36, y + 17)]), snow, opacity)
            }
            context = saved
        }
    }

    var lamps: Color { Color(rgb: night ? 0xffd4a5 : 0xfff6e8) }
    var steel: Color { night ? mist : deep }
    func stroke(_ points: [Point], _ color: Color, _ width: CGFloat = 1) {
        var path = Path()
        path.addLines(points.map { CGPoint(x: $0.0, y: $0.1) })
        context.stroke(path, with: .color(color), lineWidth: width)
    }

    mutating func waterfront(_ scene: Landscape, ratio: CGFloat) {
        hills(
            [(0, 182), (263, 143), (350, 168), (490, 158), (595, 173), (694, 153), (773, 150), (825, 125)], ridge,
            0.50, 9)
        if scene == .pacific {
            bridge()
        } else {
            for layer in 0...2 {
                var x: CGFloat = 325
                while x < 810 {
                    let width = 6 + random() * 12
                    let h = 8 + random() * max(0, 60 - abs(x - 629) * 0.18) * (1 - CGFloat(layer) * 0.22)
                    let tone = layer == 0 ? mist : layer == 1 ? ridge : deep
                    let top = 186 - h
                    wash(
                        Path(CGRect(x: x, y: top, width: width, height: h)), top, 186, tone.opacity(0.88),
                        mist.opacity(0.55))
                    fill(Path(CGRect(x: x, y: top, width: width * 0.22, height: h)), snow, 0.16)
                    if h > 26 { fill(Path(CGRect(x: x + 2, y: top - 3, width: width - 5, height: 3)), tone, 0.65) }
                    for _ in 0..<Int(h / 2) {
                        let dx = 1 + floor(random() * (width - 3) / 2) * 2
                        let dy = 2 + floor(random() * (h - 2) / 3) * 3
                        let lit = random()
                        fill(
                            Path(CGRect(x: x + dx, y: top + dy, width: 1.4, height: 0.85)), lamps,
                            lit * (night ? 0.85 : 0.45))
                    }
                    x += width + random() * 4 - 1
                }
            }
            if scene == .bay { marina(ratio) } else { harbour() }
            stroke([(312, 184), (805, 184)], deep.opacity(0.8), 2.5)
            for _ in 0..<115 {
                let x = 310 + random() * 500
                stroke([(x, 183), (x + 2, 183)], lamps.opacity(random()), 1.1)
            }
        }
        wash(Path(CGRect(x: 0, y: 185, width: 800, height: 65)), 185, 250, mist, ice)
        for _ in 0..<175 {
            let rect = CGRect(
                x: 225 + random() * 590, y: 185 + random() * 55, width: 5 + random() * 65, height: random() * 1.55)
            fill(Path(rect), snow, random() * 0.51)
        }
        let highlights: [CGFloat] =
            scene == .bay
            ? [447, 546, 601, 657, 735] : scene == .harbour ? [447, 520, 555, 628, 713] : [480, 599, 654]
        for x in highlights {
            for _ in 0..<42 {
                let dy = random() * 39
                let size = random() * (x == 447 || x == 599 ? 33 : 15)
                let left = x - size / 2 + (random() - 0.5) * (10 + dy)
                let rect = CGRect(x: left, y: 186 + dy, width: size, height: random() * 1.4)
                fill(Path(rect), lamps, random() * (1 - dy / 44) * 0.9)
            }
        }
        for (x, y) in [(489.0, 194.0), (711, 206), (407, 198)] {
            fill(polygon([(x - 9, y), (x + 9, y), (x + 6, y + 2), (x - 8, y + 2)]), deep, 0.82)
            fill(Path(CGRect(x: x - 6, y: y - 2, width: 9, height: 2)), snow, 0.9)
            stroke([(x - 3, y - 2), (x - 3, y - 5)], deep, 0.8)
        }
    }

    mutating func bridge() {
        let cable = night ? ice : deep
        let base: CGFloat = 159
        func cableY(_ x: CGFloat) -> CGFloat {
            if x < 485 { return 93 + 0.46 * (485 - x) }
            if x > 661 { return 93 + 0.46 * (x - 661) }
            let t = (x - 573) / 88
            return 147 - 54 * t * t
        }
        var rail: [Point] = []
        for x in stride(from: 350.0, through: 801.0, by: 4.0) {
            let y = cableY(x)
            rail.append((x, y))
            stroke([(x, y), (x, base)], steel.opacity(0.86), 0.8)
            stroke([(x, base + 1), (x + 2, base + 4), (x + 4, base + 1)], steel.opacity(0.8), 0.8)
        }
        stroke(rail, cable, 1.9)
        for x: CGFloat in [478, 654] {
            for dx: CGFloat in [0, 10] {
                let l = x + dx
                fill(polygon([(l - 1, 185), (l, 88), (l + 3.5, 88), (l + 5, 185)]), steel)
                stroke([(l + 3, 88), (l + 4, 183)], ice, 0.9)
                fill(Path(ellipseIn: CGRect(x: l + 1, y: 86, width: 2, height: 2)), lamps)
            }
            for y: CGFloat in [98, 118, 139, 161] {
                fill(Path(CGRect(x: x, y: y, width: 13, height: 3.3)), steel)
                stroke([(x, y), (x + 13, y)], ice.opacity(0.7), 0.8)
            }
            fill(Path(CGRect(x: x - 4, y: 181, width: 22, height: 5)), deep)
        }
        stroke([(321, base + 1), (805, base + 1)], steel, 3)
        stroke([(321, base + 5), (805, base + 5)], deep, 1.2)
        for x in stride(from: 372.0, through: 801.0, by: 14.0) {
            stroke([(x, base), (x, base - 4)], steel, 0.8)
            fill(Path(ellipseIn: CGRect(x: x - 1, y: base - 5, width: 2, height: 2)), lamps)
        }
        hills(
            [(0, 196), (230, 145), (338, 152), (404, 179), (455, 187), (703, 190), (761, 174), (803, 146)], deep,
            0.75, 6)
    }

    mutating func harbour() {
        let tower = polygon([
            (507, 185), (509, 108), (512, 93), (516, 89), (516, 84), (525, 84), (525, 89), (530, 93), (532, 108),
            (534, 185),
        ])
        wash(tower, 84, 185, steel, deep)
        fill(polygon([(520, 84), (525, 84), (525, 89), (530, 93), (532, 108), (534, 185), (520, 185)]), ice, 0.26)
        for x in stride(from: 512.0, through: 530.0, by: 2.5) {
            stroke([(x, 94), (x, 184)], ice.opacity(0.5), 0.75)
            for _ in 0..<13 {
                let y = 99 + random() * 80
                stroke([(x, y), (x, y + 1.5)], lamps.opacity(random() * 0.92), 1.2)
            }
        }
        fill(polygon([(544, 185), (544, 124), (557, 118), (568, 126), (568, 185)]), steel, 0.94)
        stroke([(557, 118), (557, 184)], ice.opacity(0.75), 2)
        for y in stride(from: 128.0, through: 183.0, by: 3.0) {
            stroke([(545, y), (557, y - 5), (567, y + 1)], snow.opacity(random() * 0.65), 0.95)
        }
        let bank = polygon([(614, 185), (614, 96), (638, 119), (647, 119), (647, 185)])
        wash(bank, 96, 185, steel, deep)
        stroke([(615, 96), (615, 78)], steel, 1.3)
        stroke([(622, 103), (622, 82)], steel, 1.1)
        stroke([(614, 97), (638, 119), (638, 184)], snow, 1.1)
        fill(Path(CGRect(x: 639, y: 119, width: 8, height: 66)), ice, 0.41)
        for y: CGFloat in [119, 141, 163] {
            stroke([(614, y), (638, y + 22), (646, y + 13)], snow.opacity(0.88), 1.2)
            stroke([(638, y), (614, y + 22)], ice, 1.4)
            stroke([(614, y), (638, y)], ice, 0.8)
        }
        for x in [696.0, 716.0, 734.0] {
            let y = 112 + random() * 25
            fill(Path(CGRect(x: x, y: y, width: 16, height: 185 - y)), steel, 0.76)
            stroke([(x + 2, y), (x + 2, 184)], ice, 1.7)
            stroke([(x + 2, y), (x + 14, y)], lamps, 1.1)
        }
    }

    mutating func marina(_ ratio: CGFloat) {
        for x: CGFloat in [530, 585, 640] {
            let y = 118 - (x - 530) / 16
            wash(polygon([(x, 185), (x + 8, y), (x + 28, y), (x + 37, 185)]), y, 185, steel, deep)
            fill(polygon([(x, 185), (x + 8, y), (x + 15, y), (x + 8, 185)]), ice, 0.5)
            for line in stride(from: y + 5, through: 183, by: 2.6) {
                let start = x + 15 - (line - y) * 0.09
                stroke([(start, line), (start + 18, line - 1)], snow.opacity(0.42), 0.65)
                let dx = random() * 13
                stroke([(start + dx, line), (start + dx + 2, line)], lamps.opacity(random() * 0.92), 0.9)
            }
        }
        var deck = Path()
        deck.move(to: .init(x: 511, y: 114))
        deck.addQuadCurve(to: .init(x: 695, y: 103), control: .init(x: 579, y: 104))
        deck.addQuadCurve(to: .init(x: 676, y: 115), control: .init(x: 692, y: 111))
        deck.addLine(to: .init(x: 541, y: 122))
        deck.closeSubpath()
        wash(deck, 103, 122, ice, deep)
        stroke([(522, 116), (682, 109)], lamps.opacity(0.8), 1.5)
        let cx: CGFloat = 737
        let cy: CGFloat = 150
        let radius: CGFloat = 28
        let color = night ? ice : deep
        stroke([(cx - 11, 184), (cx, cy), (cx + 11, 184)], color, 1.8)
        context.stroke(
            Path(
                ellipseIn: CGRect(
                    x: cx - radius * ratio, y: cy - radius, width: 2 * radius * ratio, height: 2 * radius)),
            with: .color(color), lineWidth: 1.2)
        for i in 0..<24 {
            let t = CGFloat(i) * CGFloat.pi / 12
            let x = cx + cos(t) * radius * ratio
            let y = cy + sin(t) * radius
            stroke([(cx, cy), (x, y)], color.opacity(0.55), 0.65)
            fill(Path(ellipseIn: CGRect(x: x - 1.4, y: y - 1.4, width: 2.8, height: 2.8)), night ? lamps : deep)
        }
        for i in 0...6 {
            let dx = CGFloat(i - 3)
            fill(
                polygon([(500, 184), (497 + dx * 4, 167 + abs(dx) * 1.7), (502 + dx * 5, 163), (507, 184)]), snow,
                0.79)
        }
    }
}
