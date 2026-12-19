import Foundation
import Observation

/// A language Tapestry ships: a BCP-47 identifier and the folder `<id>.lproj` holding its strings.
struct Language: Identifiable, Equatable, Sendable {
    let id: String
    /// The language's own name, shown untranslated in the picker.
    let name: String

    static let english = Language(id: "en", name: "English")
    static let simplifiedChinese = Language(id: "zh-Hans", name: "简体中文")
    static let all: [Language] = [.english, .simplifiedChinese]
}

/// Picks the pack that serves a list of preferred languages, in order.
enum LanguageMatcher {
    /// Returns the matching identifier from `available`, or nil when none fits.
    /// Simplified Chinese regions and scripts map to `zh-Hans`; Traditional Chinese never
    /// borrows `zh-Hans`, so it falls through to the next preferred language.
    static func match(preferred: [String], available: [String]) -> String? {
        for raw in preferred {
            let tag = normalize(raw)
            guard !tag.isEmpty else { continue }
            if let exact = available.first(where: { $0.lowercased() == tag }) {
                return exact
            }
            if tag == "zh" || tag.hasPrefix("zh-") {
                if isSimplifiedChinese(tag), let pack = available.first(where: { $0.lowercased() == "zh-hans" }) {
                    return pack
                }
                continue
            }
            // Drop region and script subtags: en-GB is served by en, fr-CA by fr.
            let base = tag.split(separator: "-").first.map(String.init) ?? tag
            if let pack = available.first(where: { $0.lowercased() == base }) {
                return pack
            }
        }
        return nil
    }

    static func normalize(_ tag: String) -> String {
        tag.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-")
            .lowercased()
    }

    private static func isSimplifiedChinese(_ tag: String) -> Bool {
        if tag.contains("hant") { return false }
        if tag == "zh" || tag.contains("hans") { return true }  // plain "zh" defaults to Simplified
        let region = tag.split(separator: "-").dropFirst().lazy.map(String.init)
        return region.contains { ["cn", "sg", "my"].contains($0) }
    }
}

/// Loads the language pack chosen in Settings and resolves localized strings.
///
/// The selection lives in UserDefaults under `languageSelection`: `system` follows macOS, and
/// any other value pins a pack identifier. Lookups fall back from the selected pack to English
/// and then to the key itself, so a missing translation never blanks the UI.
@MainActor
@Observable
final class Localizer {
    static let shared = Localizer()

    static let selectionKey = "languageSelection"
    static let systemSelection = "system"

    /// `system` or a pack identifier. Change it with `select(_:)`.
    private(set) var selection: String
    /// The pack in use. Views read `t(_:)`, which tracks the loaded strings for redraws.
    private(set) var language: Language

    private let resources: URL
    private let defaults: UserDefaults
    private let preferred: [String]?
    private var english: [String: String] = [:]
    private var pack: [String: String] = [:]

    init(
        resources: URL = Bundle.main.resourceURL ?? URL(fileURLWithPath: "/"),
        defaults: UserDefaults = .standard,
        preferred: [String]? = nil
    ) {
        self.resources = resources
        self.defaults = defaults
        self.preferred = preferred
        let stored = defaults.string(forKey: Self.selectionKey) ?? Self.systemSelection
        let valid = stored == Self.systemSelection || Language.all.contains { $0.id == stored }
        self.selection = valid ? stored : Language.english.id
        self.language = .english
        if !valid {
            defaults.set(selection, forKey: Self.selectionKey)
        }
        reload()
    }

    /// Pins a pack, or passes `systemSelection` to follow macOS again.
    func select(_ selection: String) {
        guard selection == Self.systemSelection || Language.all.contains(where: { $0.id == selection }) else { return }
        guard selection != self.selection else { return }
        self.selection = selection
        defaults.set(selection, forKey: Self.selectionKey)
        reload()
    }

    /// The localized string for `key`.
    func t(_ key: String) -> String {
        pack[key] ?? english[key] ?? key
    }

    /// A localized format string, for example `t("main.last_gesture", name, ago)`.
    func t(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: t(key), arguments: arguments)
    }

    private func reload() {
        english = load(Language.english.id)
        let target = resolve(selection)
        language = target
        pack = target.id == Language.english.id ? english : load(target.id)
    }

    private func resolve(_ selection: String) -> Language {
        if selection != Self.systemSelection, let pinned = Language.all.first(where: { $0.id == selection }) {
            return pinned
        }
        let preferences = preferred ?? defaults.stringArray(forKey: "AppleLanguages") ?? [Language.english.id]
        let id = LanguageMatcher.match(preferred: preferences, available: Language.all.map(\.id)) ?? Language.english.id
        return Language.all.first { $0.id == id } ?? .english
    }

    private func load(_ id: String) -> [String: String] {
        let url = resources
            .appendingPathComponent("\(id).lproj", isDirectory: true)
            .appendingPathComponent("Localizable.strings")
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let strings = plist as? [String: String]
        else { return [:] }
        return strings
    }
}
