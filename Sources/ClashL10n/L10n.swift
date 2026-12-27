import Foundation
import Observation
import os

public enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case system
    case zhHans = "zh-Hans"
    case en

    public var id: String { rawValue }

    /// Concrete localization folder name under Resources (e.g. `en.lproj`, `zh-Hans.lproj`).
    public var lprojName: String? {
        switch self {
        case .system: nil
        case .zhHans: "zh-Hans"
        case .en: "en"
        }
    }

    public var localeIdentifier: String? {
        switch self {
        case .system: nil
        case .zhHans: "zh-Hans"
        case .en: "en"
        }
    }

    /// Endonym shown in pickers so users can always navigate back regardless of current language.
    public var nativeTitle: String {
        switch self {
        case .system: L10n.t("settings.language.system")
        case .zhHans: "简体中文"
        case .en: "English"
        }
    }

    /// Resolve `.system` against a preferred-language list.
    /// Chinese variants (`zh-*`, including `zh-Hant`/`zh-HK`/`zh-TW`) resolve to `.zhHans`;
    /// English (`en*`) resolves to `.en`; all other languages fall back to `.en`.
    public static func resolve(
        selection: AppLanguage,
        preferredLanguages: [String] = systemPreferredLanguages()
    ) -> AppLanguage {
        if selection != .system { return selection }
        for raw in preferredLanguages {
            let code = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if code.hasPrefix("zh") { return .zhHans }
            if code.hasPrefix("en") { return .en }
        }
        return .en
    }

    /// Reads macOS global preferred languages without being masked by this app's own AppleLanguages override.
    public static func systemPreferredLanguages() -> [String] {
        if let global = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain),
            let langs = global["AppleLanguages"] as? [String], !langs.isEmpty
        {
            return langs
        }
        return Locale.preferredLanguages
    }
}

/// Thread-safe, SwiftUI-observable localization store.
/// Reading `resolved` or calling `L10n.t(...)` inside a SwiftUI view body registers an Observation
/// dependency automatically so switching languages updates every open view in place.
public final class Localization: @unchecked Sendable, Observable {
    public static let shared = Localization()
    public static let defaultsKey = "appLanguage"
    @TaskLocal private static var taskOverride: AppLanguage?

    private struct Storage {
        var selection: AppLanguage
        var resolved: AppLanguage
        var override: AppLanguage?
        var bundles: [AppLanguage: Bundle] = [:]
        var pluralKeys: Set<String> = []
    }

    private let registrar = ObservationRegistrar()
    private let lock: OSAllocatedUnfairLock<Storage>
    private let resourceRoot: Bundle

    private init() {
        let root = Self.discoverResourceRoot()
        resourceRoot = root
        let saved = UserDefaults.standard.string(forKey: Self.defaultsKey)
            .flatMap(AppLanguage.init(rawValue:)) ?? .system
        let resolved = AppLanguage.resolve(selection: saved)
        var initial = Storage(selection: saved, resolved: resolved, override: nil)
        initial.bundles[.en] = Self.loadLproj("en", in: root)
        initial.bundles[.zhHans] = Self.loadLproj("zh-Hans", in: root)
        initial.pluralKeys = Self.loadPluralKeys(in: root)
        lock = OSAllocatedUnfairLock(initialState: initial)
    }

    private static func loadPluralKeys(in root: Bundle) -> Set<String> {
        guard let enBundle = loadLproj("en", in: root),
            let url = enBundle.url(forResource: "Localizable", withExtension: "stringsdict"),
            let data = try? Data(contentsOf: url),
            let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return [] }
        return Set(dict.keys)
    }

    private static func hasCatalog(in bundle: Bundle) -> Bool {
        loadLproj("en", in: bundle)?.url(forResource: "Localizable", withExtension: "strings") != nil
    }

    private static func discoverResourceRoot() -> Bundle {
        if hasCatalog(in: Bundle.main) {
            return Bundle.main
        }
        // When running ClashitTunnel inside Clashit.app/Contents/MacOS/ClashitTunnel,
        // locate the enclosing .app bundle without touching Bundle.module.
        if let exec = Bundle.main.executableURL {
            let appURL = exec.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            if appURL.pathExtension == "app",
                let appBundle = Bundle(url: appURL),
                hasCatalog(in: appBundle)
            {
                return appBundle
            }
        }
        return Bundle.module
    }

    public static func loadLproj(_ name: String, in root: Bundle) -> Bundle? {
        // SwiftPM 6.0/6.1 (Xcode 16) lowercases .lproj directory names (e.g. `zh-hans.lproj`),
        // while `Bundle.path(forResource:ofType:)` matches `.lproj` names case-sensitively.
        var candidates = [name]
        let lower = name.lowercased()
        if lower != name { candidates.append(lower) }
        for loc in root.localizations where loc.caseInsensitiveCompare(name) == .orderedSame {
            if !candidates.contains(loc) { candidates.append(loc) }
        }
        for candidate in candidates {
            if let path = root.path(forResource: candidate, ofType: "lproj"),
                let bundle = Bundle(path: path)
            {
                return bundle
            }
        }
        for candidate in candidates {
            if let url = root.url(
                forResource: "Localizable", withExtension: "strings", subdirectory: "\(candidate).lproj"),
                let bundle = Bundle(url: url.deletingLastPathComponent())
            {
                return bundle
            }
        }
        return nil
    }

    /// Expose the resolved root bundle for unit tests verifying parity across `.lproj` catalogs.
    public var bundleRoot: Bundle { resourceRoot }

    public var selection: AppLanguage {
        get {
            registrar.access(self, keyPath: \.selection)
            return lock.withLock { $0.selection }
        }
        set {
            let nextResolved = AppLanguage.resolve(selection: newValue)
            UserDefaults.standard.set(newValue.rawValue, forKey: Self.defaultsKey)
            if let code = newValue.localeIdentifier {
                UserDefaults.standard.set([code], forKey: "AppleLanguages")
            } else {
                UserDefaults.standard.removeObject(forKey: "AppleLanguages")
            }
            registrar.withMutation(of: self, keyPath: \.selection) {
                registrar.withMutation(of: self, keyPath: \.resolved) {
                    lock.withLock { state in
                        state.selection = newValue
                        state.resolved = nextResolved
                    }
                }
            }
        }
    }

    /// Effective concrete language (`.en` or `.zhHans`).
    public var resolved: AppLanguage {
        registrar.access(self, keyPath: \.resolved)
        if let scoped = Self.taskOverride { return scoped }
        return lock.withLock { $0.override ?? $0.resolved }
    }

    public var locale: Locale {
        let lang = resolved
        return Locale(identifier: lang.localeIdentifier ?? "en")
    }

    public var isEnglish: Bool { resolved == .en }
    public var isChinese: Bool { resolved == .zhHans }

    /// Temporarily force a concrete language (for tests / preview renders) without mutating UserDefaults.
    public func setOverride(_ language: AppLanguage?) {
        precondition(language != .system, "Use a concrete language (.en or .zhHans) or nil for override.")
        registrar.withMutation(of: self, keyPath: \.resolved) {
            lock.withLock { $0.override = language }
        }
    }

    public func withLanguage<T>(_ language: AppLanguage, perform body: () throws -> T) rethrows -> T {
        let target = language == .system ? AppLanguage.resolve(selection: .system) : language
        return try Self.$taskOverride.withValue(target, operation: body)
    }

    @MainActor
    public func withMainLanguage<T>(
        _ language: AppLanguage,
        perform body: @MainActor () async throws -> T
    ) async rethrows -> T {
        let previous = lock.withLock { $0.override }
        setOverride(language == .system ? AppLanguage.resolve(selection: .system) : language)
        defer { setOverride(previous) }
        return try await body()
    }

    public func bundle(for language: AppLanguage? = nil) -> Bundle {
        let target = language ?? resolved
        return lock.withLock { state in
            state.bundles[target] ?? state.bundles[.en] ?? resourceRoot
        }
    }

    public func localized(_ key: String, language: AppLanguage? = nil) -> String {
        let b = bundle(for: language)
        let value = b.localizedString(forKey: key, value: "\u{0000}", table: "Localizable")
        if value != "\u{0000}" { return value }
        if let fallback = lock.withLock({ $0.bundles[.en] }) {
            let en = fallback.localizedString(forKey: key, value: "\u{0000}", table: "Localizable")
            if en != "\u{0000}" { return en }
        }
        return key
    }

    public func localized(_ key: String, arguments: [CVarArg], language: AppLanguage? = nil) -> String {
        let format = localized(key, language: language)
        let isPlural = lock.withLock { $0.pluralKeys.contains(key) }
        let loc: Locale? =
            isPlural
            ? (language.map { Locale(identifier: $0.localeIdentifier ?? "en") } ?? locale)
            : nil
        return String(format: format, locale: loc, arguments: arguments)
    }
}

/// Concise facade for all localization lookups across Clashit, ClashCore, and TunnelKit.
public enum L10n {
    public static var locale: Locale { Localization.shared.locale }
    public static var language: AppLanguage { Localization.shared.resolved }

    public static func t(_ key: String) -> String {
        Localization.shared.localized(key)
    }

    public static func t(_ key: String, _ args: CVarArg...) -> String {
        Localization.shared.localized(key, arguments: args)
    }

    /// Format a Date using the currently active in-app locale so live switching updates dates immediately.
    public static func date(
        _ date: Date,
        date dateStyle: Date.FormatStyle.DateStyle = .numeric,
        time timeStyle: Date.FormatStyle.TimeStyle = .shortened
    ) -> String {
        date.formatted(Date.FormatStyle(date: dateStyle, time: timeStyle, locale: Localization.shared.locale))
    }

    public static func monthDay(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(locale: Localization.shared.locale).month().day())
    }

    public static func listJoin(_ items: [String]) -> String {
        items.joined(separator: Localization.shared.isChinese ? "、" : ", ")
    }
}
