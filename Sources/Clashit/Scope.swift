import ClashCore
import SwiftUI

// A single path per series keeps invalidations cheap at the 10 minute range.
struct Scope: View {
    let points: [Reading]
    let seconds: Int
    var compact = false
    @LocalState private var hover: CGFloat?
    var body: some View {
        GeometryReader { geo in
            let w = max(10, geo.size.width - (compact ? 6 : 66))
            let h = max(10, geo.size.height - (compact ? 12 : 32))
            let end = points.last?.id ?? Date()
            let samples = points.filter { end.timeIntervalSince($0.id) <= Double(seconds) }
            let peak = samples.reduce(0.0) { max($0, $1.down, $1.up) }
            let (ceiling, ticks) = Self.verticalScale(peak: peak)
            let selected = hover.flatMap { x -> Reading? in
                guard let start = samples.first, x >= position(start, end, w) - 4 else { return nil }
                return samples.min { abs(position($0, end, w) - x) < abs(position($1, end, w) - x) }
            }
            let downloadColor = Ink.downloadStroke
            let uploadColor = Ink.uploadStroke
            Canvas { context, size in
                context.translateBy(x: 0, y: compact ? 6 : 7)
                if !compact {
                    for step in 0...ticks {
                        let y = h * CGFloat(step) / CGFloat(ticks)
                        var line = Path()
                        line.move(to: .init(x: 0, y: y))
                        line.addLine(to: .init(x: w, y: y))
                        context.stroke(
                            line, with: .color(Ink.line), style: .init(lineWidth: 0.6, dash: [2, 4]))
                        let label = rate(ceiling * Double(ticks - step) / Double(ticks))
                        context.draw(
                            Text(label).font(.system(size: 11)).foregroundColor(
                                Ink.quiet),
                            at: .init(x: size.width, y: y + 1), anchor: .trailing)
                    }
                    for step in 0...5 {
                        let time = end.addingTimeInterval(-Double(seconds) * Double(5 - step) / 5)
                        let label = time.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute().second())
                        let x = w * CGFloat(step) / 5
                        context.draw(
                            Text(label).font(.system(size: 11)).foregroundColor(
                                Ink.quiet),
                            at: .init(x: x, y: h + 18),
                            anchor: step == 0 ? .leading : (step == 5 ? .trailing : .center))
                    }
                }
                if let selected {
                    let x = position(selected, end, w)
                    context.fill(Path(CGRect(x: x, y: 0, width: 1, height: h)), with: .color(Ink.sub.opacity(0.46)))
                }
                for down in [true, false] {
                    let color = down ? downloadColor : uploadColor
                    let vertices = samples.map { item in
                        CGPoint(x: position(item, end, w), y: h * (1 - (down ? item.down : item.up) / ceiling))
                    }
                    guard let start = vertices.first, let prev = vertices.last else { continue }
                    let line = Self.curve(vertices)
                    var area = line
                    area.addLine(to: .init(x: prev.x, y: h))
                    area.addLine(to: .init(x: start.x, y: h))
                    area.closeSubpath()
                    context.fill(
                        area,
                        with: .linearGradient(
                            Gradient(colors: [color.opacity(0.28), color.opacity(0.014)]),
                            startPoint: .init(x: 0, y: area.boundingRect.minY), endPoint: .init(x: 0, y: h + 1)))
                    context.stroke(
                        line, with: .color(color),
                        style: .init(lineWidth: compact ? 1.5 : 2, lineCap: .round, lineJoin: .round))
                    let p =
                        selected.map {
                            CGPoint(x: position($0, end, w), y: h * (1 - (down ? $0.down : $0.up) / ceiling))
                        } ?? prev
                    context.fill(
                        Path(ellipseIn: CGRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12)),
                        with: .color(color.opacity(0.2)))
                    let dot = Path(ellipseIn: CGRect(x: p.x - 3.5, y: p.y - 3.5, width: 7, height: 7))
                    context.fill(dot, with: .color(color))
                    context.stroke(dot, with: .color(Ink.sheet), lineWidth: 1.25)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case .active(let p) = phase, !compact, p.x <= w { hover = p.x } else { hover = nil }
            }
            if let item = selected {
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.id.formatted(date: .omitted, time: .standard)).foregroundStyle(.secondary)
                    Text("↓ " + rate(item.down)).foregroundStyle(Ink.down)
                    Text("↑ " + rate(item.up)).foregroundStyle(Ink.up)
                }.font(.callout.monospacedDigit()).padding(10).frame(width: 123)
                    .controlSurface(radius: 10)
                    .position(
                        x: position(item, end, w) + (position(item, end, w) > w - 145 ? -79 : 79), y: h / 2 + 7
                    ).allowsHitTesting(
                        false)
            }
        }
    }
    // Keep binary-friendly tick spacing without doubling the axis just above a power of two.
    static func verticalScale(peak: Double) -> (ceiling: Double, ticks: Int) {
        let target = max(1024, peak * 1.06)
        let upper = pow(2.0, ceil(log2(target)))
        if target <= upper * 0.625 { return (upper * 0.625, 5) }
        if target <= upper * 0.75 { return (upper * 0.75, 3) }
        return (upper, 4)
    }

    // Limit each tangent to its gentler adjacent slope. Each segment passes
    // through both samples and cannot invent an extremum between them.
    static func curve(_ points: [CGPoint]) -> Path {
        guard let start = points.first else { return Path() }
        var line = Path()
        line.move(to: start)
        var tangent: CGFloat = 0
        for i in points.indices.dropFirst() {
            let a = points[i - 1]
            let b = points[i]
            let width = b.x - a.x
            guard width > 1 else {
                line.addLine(to: b)
                tangent = 0
                continue
            }
            let slope = (b.y - a.y) / width
            var next: CGFloat = 0
            if i + 1 < points.count {
                let c = points[i + 1]
                if c.x > b.x + 1 {
                    let following = (c.y - b.y) / (c.x - b.x)
                    if following * slope > 0 {
                        next = slope.sign == .minus ? max(slope, following) : min(slope, following)
                    }
                }
            }
            line.addCurve(
                to: b, control1: CGPoint(x: a.x + width / 3, y: a.y + tangent * width / 3),
                control2: CGPoint(x: b.x - width / 3, y: b.y - next * width / 3))
            tangent = next
        }
        return line
    }

    func position(_ item: Reading, _ end: Date, _ w: CGFloat) -> CGFloat {
        w * (1 - end.timeIntervalSince(item.id) / Double(seconds))
    }
}
