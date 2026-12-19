import Foundation
import Observation

// Runtime checks for Localizer and LanguageMatcher, compiled together with
// Localizer.swift by scripts/test_localization.sh. The one argument is the
// Resources folder of a built Tapestry.app.

@main
enum LocalizationTests {
    static func main() throws {
        MainActor.assumeIsolated {
            do {
                try run()
            } catch let failure as Failure {
                print("FAIL: \(failure.message)")
                exit(1)
            } catch {
                print("FAIL: \(error)")
                exit(1)
            }
        }
        print("PASS: localization runtime checks")
    }
}

struct Failure: Error {
    let message: String
}

@MainActor
func run() throws {
    let arguments = CommandLine.arguments
    guard arguments.count > 1 else { throw Failure(message: "pass the Resources folder of a built Tapestry.app") }
    let resources = URL(fileURLWithPath: arguments[1], isDirectory: true)
    let suite = "dev.tapestry.localization-tests"
    guard let defaults = UserDefaults(suiteName: suite) else { throw Failure(message: "no test defaults suite") }
    defaults.removePersistentDomain(forName: suite)
    defer { defaults.removePersistentDomain(forName: suite) }

    func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message: message) }
    }

    // Language matching: order matters, and Traditional Chinese never borrows zh-Hans.
    let matcher = LanguageMatcher.self
    func match(_ preferred: [String]) -> String? {
        matcher.match(preferred: preferred, available: Language.all.map(\.id))
    }
    try check(match(["zh-Hans-CN", "en-US"]) == "zh-Hans", "zh-Hans-CN")
    try check(match(["zh-CN"]) == "zh-Hans", "zh-CN")
    try check(match(["zh-SG"]) == "zh-Hans", "zh-SG")
    try check(match(["zh"]) == "zh-Hans", "plain zh")
    try check(match(["zh-Hant", "en-US"]) == "en", "zh-Hant must not borrow zh-Hans")
    try check(match(["zh-TW", "en-US"]) == "en", "zh-TW must not borrow zh-Hans")
    try check(match(["zh-HK", "en-US"]) == "en", "zh-HK must not borrow zh-Hans")
    try check(match(["en-GB"]) == "en", "en-GB")
    try check(match(["fr-FR", "zh-Hans-CN"]) == "zh-Hans", "later preferred language still counts")
    try check(match(["fr-FR"]) == nil, "fr has no pack")
    try check(match(["en_US"]) == "en", "underscore form")

    // A fresh localizer follows macOS when nothing is pinned.
    try check(Localizer(resources: resources, defaults: defaults, preferred: ["en-US"]).language.id == "en", "system en")
    let chinese = Localizer(resources: resources, defaults: defaults, preferred: ["zh-Hans-CN", "en-US"])
    try check(chinese.language.id == "zh-Hans", "system zh-Hans")
    try check(chinese.t("main.title") == "手势", "Chinese main.title")
    try check(chinese.t("motion.phrase.up_right") == "向右上轻扫", "Chinese phrase")

    // Pinned packs ignore the system language, and the choice persists.
    let pinned = Localizer(resources: resources, defaults: defaults, preferred: ["en-US"])
    pinned.select("zh-Hans")
    try check(pinned.language.id == "zh-Hans", "pin zh-Hans")
    try check(Localizer(resources: resources, defaults: defaults, preferred: ["en-US"]).selection == "zh-Hans", "pinned selection persists")
    let system = Localizer(resources: resources, defaults: defaults, preferred: ["zh-Hans-CN"])
    system.select(Localizer.systemSelection)
    try check(system.language.id == "zh-Hans", "back to system")

    // A removed or corrupt pin falls back to English instead of a blank UI.
    defaults.set("pt-BR", forKey: Localizer.selectionKey)
    try check(Localizer(resources: resources, defaults: defaults, preferred: ["en-US"]).language.id == "en", "unknown pin")

    // Per-key fallback and formatting.
    try check(chinese.t("no.such.key") == "no.such.key", "missing key returns itself")
    try check(chinese.t("popover.gestures.other", 3) == "3 个手势", "plural format")
    try check(chinese.t("main.last_gesture", "三指轻点", "刚刚") == "上次手势：三指轻点，刚刚", "ordered format")
    let english = Localizer(resources: resources, defaults: defaults, preferred: ["en-US"])
    try check(english.t("main.last_gesture", "Three-finger tap", "just now") == "Last gesture: Three-finger tap, just now", "English format")
    try check(english.t("trigger.title", "Three", "tap") == "Three-finger tap", "English trigger title")
    try check(chinese.t("trigger.title", "三", "轻点") == "三指轻点", "Chinese trigger title")
}
