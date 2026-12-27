import ClashL10n
import Darwin
import Foundation
import SystemConfiguration

public struct Adapter: Sendable, Equatable {
    public var name = ""
    public var label = ""
    public var displayLabel: String {
        name.isEmpty ? L10n.t("common.disconnected") : (label.isEmpty ? name : label)
    }
    public var ip = ""
    public var router = ""
    public var dns = [String]()
    public var received: UInt64 = 0
    public var sent: UInt64 = 0

    public init() {}
    public static func current() -> Adapter {
        var result = Adapter()
        guard let store = SCDynamicStoreCreate(nil, "Clashit" as CFString, nil, nil) else { return result }
        func read(_ key: String) -> [String: Any] {
            SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any] ?? [:]
        }
        for family in ["IPv4", "IPv6"] {
            let global = read("State:/Network/Global/" + family)
            guard let name = global["PrimaryInterface"] as? String else { continue }
            result.name = name
            result.label = name
            result.router = global["Router"] as? String ?? ""
            let addresses = read("State:/Network/Interface/\(name)/\(family)")["Addresses"] as? [String]
            result.ip = addresses?.first ?? ""
            if let id = global["PrimaryService"] as? String {
                result.label = read("Setup:/Network/Service/\(id)")["UserDefinedName"] as? String ?? name
            }
            result.dns = read("State:/Network/Global/DNS")["ServerAddresses"] as? [String] ?? []
            break
        }
        guard !result.name.isEmpty else { return result }
        // NET_RT_IFLIST2 supplies 64-bit counters even on interfaces that wrap if_data at 4 GiB.
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var size = 0
        guard sysctl(&mib, 6, nil, &size, nil, 0) == 0, size > 0 else { return result }
        var bytes = Data(count: size)
        let index = if_nametoindex(result.name)
        bytes.withUnsafeMutableBytes { buffer in
            guard sysctl(&mib, 6, buffer.baseAddress, &size, nil, 0) == 0 else { return }
            var position = 0
            while position + 4 <= size {
                let length = Int(buffer.loadUnaligned(fromByteOffset: position, as: UInt16.self))
                guard length > 0, position + length <= size else { break }
                if buffer[position + 3] == RTM_IFINFO2, length >= MemoryLayout<if_msghdr2>.size {
                    let item = buffer.loadUnaligned(fromByteOffset: position, as: if_msghdr2.self)
                    if item.ifm_index == index {
                        result.received = item.ifm_data.ifi_ibytes
                        result.sent = item.ifm_data.ifi_obytes
                        return
                    }
                }
                position += length
            }
        }
        return result
    }
}

public struct Reading: Sendable, Identifiable {
    public let id: Date
    public let down: Double
    public let up: Double
}

public struct Meter: Sendable {
    public private(set) var points: [Reading] = []
    private var last: (Date, UInt64, UInt64)?
    private var source: String?
    public private(set) var download: UInt64 = 0
    public private(set) var upload: UInt64 = 0
    public init() {}
    public mutating func resetBaseline() {
        last = nil
    }
    public mutating func record(time: Date, down: UInt64, up: UInt64, interface: String? = nil) {
        if let interface, let source, source != interface {
            self = Meter()
            self.source = interface
            last = (time, down, up)
            return
        }
        if let interface { source = interface }
        defer { last = (time, down, up) }
        guard let (previous, rx, tx) = last else { return }
        let seconds = time.timeIntervalSince(previous)
        guard seconds > 0, seconds < 10, down >= rx, up >= tx else {
            points.removeAll()
            return
        }
        download += down - rx
        upload += up - tx
        points.append(Reading(id: time, down: Double(down - rx) / seconds, up: Double(up - tx) / seconds))
        if points.count > 600 { points.removeFirst() }
    }
}

extension Statistics.Connection {
    public var host: String {
        if let host = metadata.host, !host.isEmpty { return host }
        return metadata.destinationIP ?? "—"
    }
    public var process: String {
        if let name = metadata.process, !name.isEmpty { return name }
        return metadata.processPath?.split(separator: "/").last.map(String.init) ?? TrafficLabel.unknownProcess
    }
    public var displayProcess: String { TrafficLabel.localized(process) }
    public var policy: String { chains?.last ?? "—" }
    public var route: String { chains?.reversed().joined(separator: "  →  ") ?? "—" }
    public var match: String { [rule, rulePayload].compactMap { $0 }.joined(separator: "  ") }
    public var searchable: String {
        [host, metadata.destinationIP ?? "", process, displayProcess, route, match].joined(separator: " ")
    }
}

/// Stable storage tokens kept compatible with existing traffic.sqlite3 databases,
/// translated dynamically on display via `localized(_:)`.
public enum TrafficLabel {
    public static let unknownProcess = "未知进程"
    public static let unknownDomain = "未知域名"
    public static let other = "其他"
    public static let unknown = "未知"

    public static func localized(_ stored: String) -> String {
        switch stored {
        case unknownProcess: L10n.t("common.unknownProcess")
        case unknownDomain: L10n.t("common.unknownDomain")
        case other: L10n.t("common.other")
        case unknown: L10n.t("common.unknown")
        default: stored
        }
    }
}

public enum TrafficDimension: String, CaseIterable, Sendable {
    // Keep rawValues unchanged so existing traffic.sqlite3 rows remain queryable.
    case host = "域名"
    case process = "进程"
    case policy = "策略"
    public var title: String {
        switch self {
        case .host: L10n.t("dimension.host")
        case .process: L10n.t("dimension.process")
        case .policy: L10n.t("dimension.policy")
        }
    }
    public func key(_ c: Statistics.Connection) -> String {
        switch self {
        case .host: c.host
        case .process: c.process
        case .policy: c.policy
        }
    }
}

public struct Usage: Identifiable, Sendable {
    public let id: String
    public var download: Int64 = 0
    public var upload: Int64 = 0
    public var count = 0
    public var total: Int64 { download + upload }
}

public struct Track: Identifiable, Sendable {
    public var id: String { connection.id }
    public var connection: Statistics.Connection
    public let firstSeen: Date
    public var ended: Date?
}

// Attribution uses deltas, never the sum of successive snapshots.
public struct Ledger: Sendable {
    public private(set) var live: [String: Track] = [:]
    public private(set) var recent: [Track] = []
    var lastSample: Date?
    var apps = [String: AppActivity]()
    public var activeApps: [AppActivity] {
        apps.values.sorted {
            $0.bytesPerSecond == $1.bytesPerSecond ? $0.id < $1.id : $0.bytesPerSecond > $1.bytesPerSecond
        }
    }
    private var buckets: [TrafficDimension: [String: Usage]] = [:]
    public init() {}
    public func ranking(_ dimension: TrafficDimension) -> [Usage] {
        (buckets[dimension] ?? [:]).values.sorted { a, b in a.total == b.total ? a.id < b.id : a.total > b.total }
    }
    private var totals: (Int64, Int64)?
    @discardableResult public mutating func record(_ snapshot: Statistics, time: Date = Date()) -> [UsageDelta] {
        let down = max(0, snapshot.downloadTotal)
        let up = max(0, snapshot.uploadTotal)
        let previous = totals ?? (0, 0)
        let rx = down >= previous.0 ? down - previous.0 : down
        let tx = up >= previous.1 ? up - previous.1 : up
        var changes = [UsageDelta]()
        if rx > 0 || tx > 0 {
            changes.append(UsageDelta(dimension: "total", key: "", down: rx, up: tx, count: 0))
        }
        totals = (down, up)
        updateApps(snapshot.connections ?? [], at: time)
        var next = [String: Track]()
        for item in snapshot.connections ?? [] {
            let old = live[item.id]
            next[item.id] = Track(connection: item, firstSeen: old?.firstSeen ?? time)
            for dimension in TrafficDimension.allCases {
                var key = dimension.key(item)
                if buckets[dimension, default: [:]].count >= 5000 && buckets[dimension]?[key] == nil {
                    key = TrafficLabel.other
                }
                var usage = buckets[dimension]?[key] ?? Usage(id: key)
                let rx = max(0, item.download - (old?.connection.download ?? 0))
                let tx = max(0, item.upload - (old?.connection.upload ?? 0))
                if old == nil || rx > 0 || tx > 0 {
                    changes.append(
                        UsageDelta(
                            dimension: dimension.rawValue,
                            key: key == TrafficLabel.other ? key : dimension.archiveKey(item),
                            down: rx, up: tx, count: old == nil ? 1 : 0))
                }
                usage.download += rx
                usage.upload += tx
                if old == nil { usage.count += 1 }
                buckets[dimension, default: [:]][key] = usage
            }
        }
        for (id, var track) in live where next[id] == nil {
            track.ended = time
            recent.append(track)
        }
        if recent.count > 500 { recent.removeFirst(recent.count - 500) }
        live = next
        return changes
    }
}
