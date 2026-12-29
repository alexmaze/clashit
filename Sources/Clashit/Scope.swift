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
            let w = max(10, geo.size.width - (compact ? 5 : 53))
            let h = max(10, geo.size.height - (compact ? 6 : 32))
            let end = points.last?.id ?? Date()
            let samples = points.filter { end.timeIntervalSince($0.id) <= Double(seconds) }
            let peak = max(1024, samples.map { max($0.down, $0.up) }.max() ?? 0)
            let ceiling = pow(2.0, ceil(log2(peak)))
            let selected = hover.flatMap { x -> Reading? in
                guard let start = samples.first, x >= position(start, end, w) - 4 else { return nil }
                return samples.min { abs(position($0, end, w) - x) < abs(position($1, end, w) - x) }
            }
            let downloadColor = Ink.down
            let uploadColor = Ink.up
            Canvas { context, size in
                context.translateBy(x: 0, y: compact ? 3 : 7)
                if !compact {
                    for step in 0...4 {
                        let y = h * CGFloat(step) / 4
                        var line = Path()
                        line.move(to: .init(x: 0, y: y))
                        line.addLine(to: .init(x: w, y: y))
                        context.stroke(
                            line, with: .color(Ink.line), style: .init(lineWidth: 0.7, dash: [3, 4]))
                        let label = bytes(Int(ceiling * (4 - Double(step)) / 4))
                        context.draw(
                            Text(label).font(.system(size: 10.5)).foregroundColor(
                                Ink.quiet),
                            at: .init(x: size.width, y: y + 1), anchor: .trailing)
                    }
                    for step in 0...5 {
                        let time = end.addingTimeInterval(-Double(seconds) * Double(5 - step) / 5)
                        let label = time.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute().second())
                        let x = w * CGFloat(step) / 5
                        context.draw(
                            Text(label).font(.system(size: 10.5)).foregroundColor(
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
                    var line = Path()
                    var start: CGPoint?
                    var prev: CGPoint?
                    var marker: CGPoint?
                    for item in samples {
                        let p = CGPoint(
                            x: position(item, end, w), y: h * (1 - (down ? item.down : item.up) / ceiling))
                        if let prev {
                            let mid = (p.x + prev.x) / 2
                            line.addCurve(
                                to: p, control1: .init(x: mid, y: prev.y), control2: .init(x: mid, y: p.y))
                        } else {
                            line.move(to: p)
                            start = p
                        }
                        if item.id == selected?.id { marker = p }
                        prev = p
                    }
                    guard let start, let prev else { continue }
                    var area = line
                    area.addLine(to: .init(x: prev.x, y: h))
                    area.addLine(to: .init(x: start.x, y: h))
                    area.closeSubpath()
                    context.fill(
                        area,
                        with: .linearGradient(
                            Gradient(colors: [color.opacity(0.10), color.opacity(0.014)]),
                            startPoint: .zero, endPoint: .init(x: 0, y: h)))
                    context.stroke(line, with: .color(color), lineWidth: compact ? 1.25 : 1.5)
                    let p = marker ?? prev
                    context.fill(
                        Path(ellipseIn: CGRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12)),
                        with: .color(color.opacity(0.2)))
                    context.fill(
                        Path(ellipseIn: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)), with: .color(color))
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case .active(let p) = phase, !compact, p.x <= w { hover = p.x } else { hover = nil }
            }
            if let item = selected {
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.id, style: .time).foregroundStyle(.secondary)
                    Text("↓ " + rate(item.down)).foregroundStyle(Ink.down)
                    Text("↑ " + rate(item.up)).foregroundStyle(Ink.up)
                }.font(.callout.monospacedDigit()).padding(10).frame(width: 123)
                    .background {
                        RoundedRectangle(cornerRadius: 8).fill(Ink.rail).shadow(
                            color: .black.opacity(0.18), radius: 7, y: 3)
                    }
                    .position(x: min(w - 62, max(62, position(item, end, w) + 75)), y: h / 2).allowsHitTesting(
                        false)
            }
        }
    }
    func position(_ item: Reading, _ end: Date, _ w: CGFloat) -> CGFloat {
        w * (1 - end.timeIntervalSince(item.id) / Double(seconds))
    }
}
