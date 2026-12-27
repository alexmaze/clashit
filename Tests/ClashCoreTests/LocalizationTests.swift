import ClashCore
import ClashL10n
import Foundation
import Testing

private func loadStrings(language: AppLanguage) throws -> [String: String] {
    let bundle = Localization.shared.bundle(for: language)
    let url = try #require(bundle.url(forResource: "Localizable", withExtension: "strings"))
    let data = try Data(contentsOf: url)
    return try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String])
}

private func loadStringsDict(language: AppLanguage) throws -> [String: Any] {
    let bundle = Localization.shared.bundle(for: language)
    let url = try #require(bundle.url(forResource: "Localizable", withExtension: "stringsdict"))
    let data = try Data(contentsOf: url)
    return try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
}

/// Extract ordered printf-style argument types (accounting for positional indices like `%2$lld`).
private func placeholderSignature(in format: String) -> [String] {
    let regex = try! NSRegularExpression(pattern: #"%(?:([1-9][0-9]*)\$)?(?:ll|l)?([@dfsu%])"#)
    let range = NSRange(format.startIndex..., in: format)
    var positional = [Int: String]()
    var sequential = [String]()
    for match in regex.matches(in: format, range: range) {
        let spec = String(format[Range(match.range(at: 2), in: format)!])
        if spec == "%" { continue }
        let fullRange = Range(match.range, in: format)!
        let raw = String(format[fullRange])
        let normalized = raw.hasSuffix("lld") ? "lld" : spec
        if match.range(at: 1).location != NSNotFound,
            let pos = Int(format[Range(match.range(at: 1), in: format)!])
        {
            positional[pos] = normalized
        } else {
            sequential.append(normalized)
        }
    }
    if !positional.isEmpty {
        return positional.keys.sorted().compactMap { positional[$0] }
    }
    return sequential
}

@Test func localizationCatalogsHaveCompleteKeyAndPlaceholderParity() throws {
    #expect(Localization.shared.bundle(for: .en).bundleURL != Localization.shared.bundle(for: .zhHans).bundleURL)

    let en = try loadStrings(language: .en)
    let zh = try loadStrings(language: .zhHans)

    let enKeys = Set(en.keys)
    let zhKeys = Set(zh.keys)
    #expect(enKeys == zhKeys, "Missing in zh-Hans: \(enKeys.subtracting(zhKeys).sorted()); Missing in en: \(zhKeys.subtracting(enKeys).sorted())")

    for key in enKeys.sorted() {
        let enVal = try #require(en[key])
        let zhVal = try #require(zh[key])
        #expect(!enVal.isEmpty, "Empty en value for key \(key)")
        #expect(!zhVal.isEmpty, "Empty zh-Hans value for key \(key)")
        let enSig = placeholderSignature(in: enVal)
        let zhSig = placeholderSignature(in: zhVal)
        #expect(enSig == zhSig, "Placeholder mismatch for \(key): en=\(enSig) zh-Hans=\(zhSig)")
    }

    let enDict = try loadStringsDict(language: .en)
    let zhDict = try loadStringsDict(language: .zhHans)
    #expect(Set(enDict.keys) == Set(zhDict.keys))
}

@Test func loadLprojHandlesLowercasedSwiftPMLocalizations() throws {
    let fm = FileManager.default
    let rootURL = URL.temporaryDirectory.appendingPathComponent("lproj-case-\(UUID().uuidString).bundle", isDirectory: true)
    defer { try? fm.removeItem(at: rootURL) }
    try fm.createDirectory(at: rootURL.appendingPathComponent("en.lproj"), withIntermediateDirectories: true)
    try fm.createDirectory(at: rootURL.appendingPathComponent("zh-hans.lproj"), withIntermediateDirectories: true)
    try "\"hello\" = \"Hello\";\n".write(
        to: rootURL.appendingPathComponent("en.lproj/Localizable.strings"), atomically: true, encoding: .utf8)
    try "\"hello\" = \"你好\";\n".write(
        to: rootURL.appendingPathComponent("zh-hans.lproj/Localizable.strings"), atomically: true, encoding: .utf8)

    let root = try #require(Bundle(url: rootURL))
    let zh = try #require(Localization.loadLproj("zh-Hans", in: root))
    #expect(zh.localizedString(forKey: "hello", value: nil, table: "Localizable") == "你好")
}

@Test func languageFallbackResolution() {
    #expect(AppLanguage.resolve(selection: .en, preferredLanguages: ["zh-Hans-CN"]) == .en)
    #expect(AppLanguage.resolve(selection: .zhHans, preferredLanguages: ["en-US"]) == .zhHans)
    #expect(AppLanguage.resolve(selection: .system, preferredLanguages: ["zh-Hans-CN"]) == .zhHans)
    #expect(AppLanguage.resolve(selection: .system, preferredLanguages: ["zh-Hant-TW", "en-US"]) == .zhHans)
    #expect(AppLanguage.resolve(selection: .system, preferredLanguages: ["zh-HK"]) == .zhHans)
    #expect(AppLanguage.resolve(selection: .system, preferredLanguages: ["en-US", "zh-Hans-CN"]) == .en)
    #expect(AppLanguage.resolve(selection: .system, preferredLanguages: ["ja-JP"]) == .en)
    #expect(AppLanguage.resolve(selection: .system, preferredLanguages: ["fr-FR", "de-DE"]) == .en)
    #expect(AppLanguage.resolve(selection: .system, preferredLanguages: ["ja-JP", "zh-Hant-HK"]) == .zhHans)
    #expect(AppLanguage.resolve(selection: .system, preferredLanguages: []) == .en)
}

@Test func pluralizationAndLocalizedFormattingWorkInBothLanguages() {
    Localization.shared.withLanguage(.en) {
        #expect(L10n.t("count.rules", 0) == "0 rules")
        #expect(L10n.t("count.rules", 1) == "1 rule")
        #expect(L10n.t("count.rules", 5) == "5 rules")
        #expect(L10n.t("count.everyHours", 1) == "Every 1 hour")
        #expect(L10n.t("count.everyHours", 6) == "Every 6 hours")
        #expect(L10n.t("count.items", 1) == "1 item")
        #expect(L10n.t("count.items", 3) == "3 items")
        #expect(L10n.t("listener.error.portBusy", "TCP", 5353).contains("TCP"))
        #expect(L10n.t("listener.error.portBusy", "TCP", 5353).contains("5353"))
        #expect(Profile.local.displayName == "Local Direct")
        #expect(TrafficLabel.localized(TrafficLabel.unknownProcess) == "Unknown Process")
        #expect(TrafficLabel.localized(TrafficLabel.unknownDomain) == "Unknown Domain")
        #expect(TrafficLabel.localized(TrafficLabel.other) == "Other")
        #expect(Mode.rule.title == "Rule")
    }

    Localization.shared.withLanguage(.zhHans) {
        #expect(L10n.t("count.rules", 1) == "1 条规则")
        #expect(L10n.t("count.everyHours", 6) == "每 6 小时")
        #expect(L10n.t("count.items", 3) == "3 项")
        #expect(L10n.t("listener.error.portBusy", "TCP", 5353).contains("5353"))
        #expect(L10n.t("listener.error.portBusy", "TCP", 5353).contains("TCP"))
        #expect(Profile.local.displayName == "本地直连")
        #expect(TrafficLabel.localized(TrafficLabel.unknownProcess) == "未知进程")
        #expect(TrafficLabel.localized(TrafficLabel.unknownDomain) == "未知域名")
        #expect(TrafficLabel.localized(TrafficLabel.other) == "其他")
        #expect(Mode.rule.title == "规则")
    }
}
