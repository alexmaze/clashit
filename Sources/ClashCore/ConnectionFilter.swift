import Foundation

public struct ConnectionFilter: Sendable, Equatable {
    public var network = ""
    public var process = ""
    public var policy = ""
    public init() {}
    public func matches(_ connection: Statistics.Connection) -> Bool {
        (network.isEmpty || connection.metadata.network?.lowercased() == network)
            && (process.isEmpty
                || connection.process.localizedCaseInsensitiveContains(process)
                || connection.displayProcess.localizedCaseInsensitiveContains(process))
            && (policy.isEmpty || connection.policy.localizedCaseInsensitiveContains(policy))
    }

    public static func export(_ rows: [Track]) -> Data {
        // Identifiers are stable only within this export. Never include a raw label or IP.
        var table = [String: Int]()
        func token(_ prefix: String, _ key: String) -> String {
            let id = prefix + ":" + key
            if table[id] == nil { table[id] = table.count + 1 }
            return prefix + String(table[id]!)
        }
        var output = "status,protocol,application,destination,policy,download_bytes,upload_bytes\r\n"
        for row in rows {
            let c = row.connection
            let net = c.metadata.network?.lowercased() ?? ""
            let fields = [
                row.ended == nil ? "live" : "closed", ["tcp", "udp"].contains(net) ? net : "other",
                token("app", c.process), token("host", c.host), token("policy", c.policy), String(c.download),
                String(c.upload),
            ]
            output += fields.joined(separator: ",") + "\r\n"
        }
        return Data(output.utf8)
    }
}
