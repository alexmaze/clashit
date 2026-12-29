import ClashL10n
import CryptoKit
import Foundation
import Security

public struct Quota: Codable, Sendable, Equatable {
    public var used: Int64
    public var total: Int64
    public var expiry: Date?
    public init?(_ header: String?) {
        guard let header else { return nil }
        var fields = [String: Int64]()
        for pair in header.lowercased().split(separator: ";") {
            let parts = pair.split(separator: "=").map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, let n = Int64(parts[1]), n >= 0 { fields[parts[0]] = n }
        }
        let sum = (fields["download"] ?? 0).addingReportingOverflow(fields["upload"] ?? 0)
        guard !sum.overflow else { return nil }
        used = sum.partialValue
        total = fields["total"] ?? 0
        if let epoch = fields["expire"], epoch > 0, epoch < 253_402_300_800 {
            expiry = Date(timeIntervalSince1970: TimeInterval(epoch))
        }
        if total == 0 && expiry == nil { return nil }
    }
}

public enum SubscriptionLoader {
    private final class RedirectGuard: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(request.url?.scheme?.lowercased() == "https" ? request : nil)
        }
    }

    static func filename(from contentDisposition: String?) -> String? {
        guard let header = contentDisposition, !header.isEmpty else { return nil }
        for part in header.split(separator: ";") {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            let lower = trimmed.lowercased()
            if lower.hasPrefix("filename*=") {
                let raw = String(trimmed.dropFirst(10)).trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
                let value: String
                if let marker = raw.range(of: "''") {
                    value = String(raw[marker.upperBound...]).removingPercentEncoding ?? ""
                } else {
                    value = raw.removingPercentEncoding ?? ""
                }
                if let cleaned = cleanName(value) { return cleaned }
            }
        }
        for part in header.split(separator: ";") {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            if trimmed.lowercased().hasPrefix("filename=") {
                let raw = String(trimmed.dropFirst(9)).trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
                let decoded = raw.removingPercentEncoding ?? raw
                if let cleaned = cleanName(decoded) { return cleaned }
            }
        }
        return nil
    }

    private static func cleanName(_ raw: String) -> String? {
        let leaf =
            raw.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .filter { !$0.isNewline && $0 != "\0" } ?? ""
        guard !leaf.isEmpty, leaf != ".", leaf != ".." else { return nil }
        var base = leaf
        for ext in [".yaml", ".yml", ".conf", ".txt"] {
            if base.lowercased().hasSuffix(ext) {
                base = String(base.dropLast(ext.count))
                break
            }
        }
        base = base.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty, base != ".", base != ".." else { return nil }
        return String(base.prefix(80))
    }

    static func refreshInterval(from header: String?) -> Int? {
        guard let raw = header?.trimmingCharacters(in: .whitespacesAndNewlines), let hours = Int(raw), hours > 0
        else { return nil }
        return [1, 6, 12, 24].first { $0 >= hours } ?? 24
    }

    public static func fetch(_ url: URL, replacing old: Profile? = nil) async throws -> Profile {
        guard url.scheme?.lowercased() == "https", let host = url.host else {
            throw Problem(L10n.t("error.profile.httpsRequired"))
        }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("Clash.Meta/1.19 Clashit", forHTTPHeaderField: "User-Agent")
        let session = URLSession(configuration: .ephemeral, delegate: RedirectGuard(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (stream, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.url?.scheme?.lowercased() == "https" else {
            throw Problem(L10n.t("error.profile.downloadFailed"))
        }
        guard (200..<300).contains(http.statusCode) else {
            throw Problem(L10n.t("error.profile.httpStatus", http.statusCode))
        }
        guard response.expectedContentLength <= Configuration.maxSize else {
            throw Problem(L10n.t("error.profile.subTooLarge"))
        }
        var content = Data()
        if response.expectedContentLength > 0 {
            content.reserveCapacity(min(Int(response.expectedContentLength), Configuration.maxSize))
        }
        let deadline = ContinuousClock.now + .seconds(60)
        for try await byte in stream {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw Problem(L10n.t("error.profile.subTimeout")) }
            guard content.count < Configuration.maxSize else { throw Problem(L10n.t("error.profile.subTooLarge")) }
            content.append(byte)
        }
        let source = try validatedBody(content, mimeType: http.mimeType)
        let suggestedName = filename(from: http.value(forHTTPHeaderField: "Content-Disposition")) ?? host
        var profile = old ?? Profile(name: suggestedName, subscription: url, yaml: source)
        if old == nil,
            let interval = refreshInterval(from: http.value(forHTTPHeaderField: "profile-update-interval"))
        {
            profile.refreshHours = interval
        }
        profile.subscription = url
        profile.yaml = source
        profile.updated = Date()
        profile.quota = Quota(http.value(forHTTPHeaderField: "Subscription-Userinfo"))
        return profile
    }
    // Some subscription servers serve YAML as text/html. Check the bounded
    // response itself. Never render markup, execute scripts, or extract embedded YAML.
    static func validatedBody(_ content: Data, mimeType: String?) throws -> String {
        guard content.count <= Configuration.maxSize else { throw Problem(L10n.t("error.profile.subTooLarge")) }
        guard var source = String(data: content, encoding: .utf8) else {
            throw Problem(L10n.t("error.profile.notUTF8"))
        }
        if source.hasPrefix("\u{FEFF}") { source.removeFirst() }
        do { try Configuration.checkSource(source) } catch {
            if mimeType?.lowercased() == "text/html" {
                throw Problem(L10n.t("error.profile.htmlResponse"))
            }
            throw error
        }
        return source
    }

    public static func read(_ url: URL) throws -> String {
        guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) <= Configuration.maxSize
        else { throw Problem(L10n.t("error.profile.fileTooLarge")) }
        var text = try String(contentsOf: url, encoding: .utf8)
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        return text
    }
}

public struct ProfileStore {
    private let directory: URL
    private let key: (Bool) throws -> SymmetricKey
    private var vault: URL { directory.appendingPathComponent("profiles.sealed") }
    private var legacy: URL { directory.appendingPathComponent("profiles.json") }

    public init(directory: URL) {
        self.init(directory: directory, key: Self.keychain)
    }
    init(directory: URL, key: @escaping (Bool) throws -> SymmetricKey) {
        self.directory = directory
        self.key = key
    }
    public func load() throws -> [Profile] {
        if FileManager.default.fileExists(atPath: vault.path) {
            return try open(Data(contentsOf: vault), with: key(false))
        }
        guard FileManager.default.fileExists(atPath: legacy.path) else { return [] }
        let list = try JSONDecoder().decode([Profile].self, from: Data(contentsOf: legacy))
        if !list.isEmpty {
            try save(list)
            guard try load() == list else { throw Problem(L10n.t("error.profile.migrationVerifyFailed")) }
            try FileManager.default.removeItem(at: legacy)
        }
        return list
    }
    private func open(_ data: Data, with secret: SymmetricKey) throws -> [Profile] {
        let box = try AES.GCM.SealedBox(combined: data)
        let source = try AES.GCM.open(box, using: secret)
        return try JSONDecoder().decode([Profile].self, from: source)
    }
    public func save(_ profiles: [Profile]) throws {
        let fm = FileManager.default
        try Engine.directory(directory)
        let secret = try key(!fm.fileExists(atPath: vault.path))
        let data = try JSONEncoder().encode(profiles)
        guard let sealed = try AES.GCM.seal(data, using: secret).combined else {
            throw Problem(L10n.t("error.profile.encryptFailed"))
        }
        let temp = directory.appendingPathComponent(".profiles-" + UUID().uuidString)
        defer { try? fm.removeItem(at: temp) }
        guard fm.createFile(atPath: temp.path, contents: sealed, attributes: [.posixPermissions: 0o600]),
            rename(temp.path, vault.path) == 0
        else { throw Problem(L10n.t("error.profile.writeFailed")) }
    }
    private var archive: URL { directory.appendingPathComponent("library.sealed") }

    public func library() throws -> ProfileLibrary {
        if FileManager.default.fileExists(atPath: archive.path) {
            let box = try AES.GCM.SealedBox(combined: Data(contentsOf: archive))
            let plaintext = try AES.GCM.open(box, using: key(false))
            var result = try ProfileLibrary.openArchive(plaintext)
            if result.schemaVersion == nil {
                let backup = directory.appendingPathComponent("library-before-templates.sealed")
                let original = try Data(contentsOf: archive)
                if !FileManager.default.fileExists(atPath: backup.path) {
                    try original.write(to: backup, options: .atomic)
                    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
                }
                guard try Data(contentsOf: backup) == original else {
                    throw Problem(L10n.t("error.profile.verifyLibraryFailed"))
                }
                result.schemaVersion = 2
                try saveLibrary(result)
            }
            guard result.schemaVersion == 2 else { throw Problem(L10n.t("error.profile.libraryUnreadable")) }
            return result
        }
        var result = ProfileLibrary()
        var migratedLegacyPlaintext = false
        if FileManager.default.fileExists(atPath: vault.path) {
            result.recoverSources(try open(Data(contentsOf: vault), with: key(false)))
        } else if FileManager.default.fileExists(atPath: legacy.path) {
            result.recoverSources(try JSONDecoder().decode([Profile].self, from: Data(contentsOf: legacy)))
            migratedLegacyPlaintext = true
        }
        if !result.pending.isEmpty {
            try saveLibrary(result)
            if migratedLegacyPlaintext {
                try? FileManager.default.removeItem(at: legacy)
            }
        }
        return result
    }

    public func saveLibrary(_ state: ProfileLibrary) throws {
        let fm = FileManager.default
        try Engine.directory(directory)
        let secret = try key(!fm.fileExists(atPath: archive.path) && !fm.fileExists(atPath: vault.path))
        let source = try state.archiveData()
        guard let data = try AES.GCM.seal(source, using: secret).combined else {
            throw Problem(L10n.t("error.profile.encryptLibraryFailed"))
        }
        let url = directory.appendingPathComponent(".library-" + UUID().uuidString)
        defer { try? fm.removeItem(at: url) }
        guard fm.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw Problem(L10n.t("error.profile.writeLibraryFailed"))
        }
        let handle = try FileHandle(forWritingTo: url)
        try handle.synchronize()
        try handle.close()
        let box = try AES.GCM.SealedBox(combined: Data(contentsOf: url))
        let plaintext = try AES.GCM.open(box, using: secret)
        guard plaintext == source, try ProfileLibrary.openArchive(plaintext) == state,
            rename(url.path, archive.path) == 0
        else { throw Problem(L10n.t("error.profile.verifyLibraryFailed")) }
    }
    private static func keychain(create: Bool) throws -> SymmetricKey {
        var attrs: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "app.clashit.macos.profiles",
            kSecAttrAccount as String: "local-v1",
        ]
        var query = attrs
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data, data.count == 32 {
            return SymmetricKey(data: data)
        }
        guard status == errSecItemNotFound, create else {
            throw Problem(L10n.t("error.profile.keychainReadFailed"))
        }
        let secret = SymmetricKey(size: .bits256)
        attrs[kSecValueData as String] = secret.withUnsafeBytes { Data($0) }
        attrs[kSecAttrLabel as String] = L10n.t("error.profile.keychainLabel")
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        guard SecItemAdd(attrs as CFDictionary, nil) == errSecSuccess else {
            throw Problem(L10n.t("error.profile.keychainWriteFailed"))
        }
        return secret
    }
}

extension Profile {
    public func dueForRefresh(at now: Date, lastAttempt: Date?) -> Bool {
        guard subscription != nil, let hours = refreshHours, [1, 6, 12, 24].contains(hours) else { return false }
        guard now.timeIntervalSince(updated) >= Double(hours) * 3600 else { return false }
        if let lastAttempt, now.timeIntervalSince(lastAttempt) < 900 { return false }
        return true
    }
}
