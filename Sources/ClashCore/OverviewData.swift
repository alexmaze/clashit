import ClashL10n
import Foundation

/// In rule mode, present the actual fallback path. Individual requests may use other policies.
public struct Outlet: Sendable {
    public var name: String {
        switch destination {
        case "DIRECT": L10n.t("outlet.direct")
        case "REJECT", "REJECT-DROP": L10n.t("outlet.reject")
        default: destination
        }
    }
    public let group: String?
    public let destination: String
    public let route: [String]

    public init(mode: Mode, rules: [RouteRule], proxies: [String: Proxy], fallback: String?) {
        let root: String
        switch mode {
        case .direct: root = "DIRECT"
        case .global: root = "GLOBAL"
        case .rule:
            root =
                rules.first { $0.type.lowercased() == "match" && $0.extra?.disabled != true }?.proxy ?? fallback
                ?? "DIRECT"
        }
        var visited = Set<String>()
        var path = [String]()
        var next = root
        var selector: String?
        while visited.insert(next).inserted {
            path.append(next)
            guard let item = proxies[next] else { break }
            if selector == nil, item.type == "Selector" { selector = item.name }
            guard let target = item.now, !target.isEmpty else { break }
            next = target
        }
        route = path
        destination = path.last ?? root
        group = selector
    }
}

public struct AppActivity: Identifiable, Sendable {
    public let id: String
    public var path: String?
    public var policies: Set<String> = []
    public var bytesPerSecond: Double = 0
    public var samples: [Double] = []
    public var connections = 0
}

extension Ledger {
    /// Keep only live process series, with at most 40 points per series.
    mutating func updateApps(_ items: [Statistics.Connection], at time: Date) {
        let interval = time.timeIntervalSince(lastSample ?? time)
        let continuous = interval > 0 && interval < 10
        var next = [String: AppActivity]()
        for c in items {
            let key = c.process
            if next[key] == nil {
                var app = AppActivity(id: key, path: c.metadata.processPath)
                if continuous { app.samples = apps[key]?.samples ?? [] }
                next[key] = app
            }
            next[key]?.connections += 1
            next[key]?.policies.insert(c.chains?.first ?? c.policy)
            if continuous {
                let prior = live[c.id]?.connection
                let down = max(0, c.download - (prior?.download ?? 0))
                let up = max(0, c.upload - (prior?.upload ?? 0))
                next[key]?.bytesPerSecond += (Double(down) + Double(up)) / interval
            }
        }
        for (key, var app) in next {
            app.samples = Array(app.samples.suffix(39)) + [app.bytesPerSecond]
            next[key] = app
        }
        lastSample = time
        apps = next
    }
}
