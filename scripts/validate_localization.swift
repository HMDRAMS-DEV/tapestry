import Foundation

// Checks the language packs statically: key parity, duplicates, empty values, format
// placeholders, and that every key used in Swift code exists in the English baseline.
// Run from the repository root: `swift scripts/validate_localization.swift`

struct Failure: Error {
    let message: String
}

func check(_ condition: Bool, _ message: String) throws {
    if !condition { throw Failure(message: message) }
}

func packURL(_ id: String) -> URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // scripts/
        .deletingLastPathComponent()  // repository root
        .appendingPathComponent("Tapestry/Localization/\(id).lproj/Localizable.strings")
}

/// Raw "key" = "value"; pairs, in file order. Comments and blank lines are skipped.
func rawPairs(_ text: String) -> [(key: String, value: String)] {
    var pairs: [(String, String)] = []
    for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("\"") else { continue }
        var key = ""
        var value = ""
        var escaped = false
        var part = 0  // 0 = key, 1 = value
        for scalar in trimmed.dropFirst() {
            if escaped {
                switch scalar {
                case "n": part == 0 ? key.append("\n") : value.append("\n")
                default: part == 0 ? key.append(Character(String(scalar))) : value.append(Character(String(scalar)))
                }
                escaped = false
                continue
            }
            switch scalar {
            case "\\": escaped = true
            case "\"":
                part += 1
                if part > 1 { break }
            default:
                if part == 0 { key.append(scalar) } else if part == 1 { value.append(scalar) }
            }
            if part > 1 { break }
        }
        pairs.append((key, value))
    }
    return pairs
}

/// Placeholders such as %@, %d, %1$@, ignoring %%.
func placeholders(_ format: String) -> [String] {
    var found: [String] = []
    let scalars = Array(format)
    var i = 0
    while i < scalars.count {
        if scalars[i] == "%" {
            if i + 1 < scalars.count, scalars[i + 1] == "%" { i += 2; continue }
            var token = "%"
            var j = i + 1
            while j < scalars.count, "0123456789$".contains(scalars[j]) { token.append(scalars[j]); j += 1 }
            if j < scalars.count, "@d".contains(scalars[j]) {
                token.append(scalars[j])
                found.append(token)
                i = j + 1
                continue
            }
        }
        i += 1
    }
    return found
}

func main() throws {
    let english = packURL("en")
    let chinese = packURL("zh-Hans")
    let enText = try String(contentsOf: english, encoding: .utf8)
    let zhText = try String(contentsOf: chinese, encoding: .utf8)

    for (name, text) in [("en", enText), ("zh-Hans", zhText)] {
        let keys = rawPairs(text).map(\.key)
        try check(Set(keys).count == keys.count, "\(name): duplicate keys")
        try check(rawPairs(text).allSatisfy { !$0.value.trimmingCharacters(in: .whitespaces).isEmpty },
                  "\(name): empty values")
    }

    let enPairs = rawPairs(enText)
    let zhPairs = rawPairs(zhText)
    let enKeys = Set(enPairs.map(\.key))
    let zhKeys = Set(zhPairs.map(\.key))
    try check(enKeys == zhKeys, "key mismatch: en-only \(enKeys.subtracting(zhKeys)), zh-Hans-only \(zhKeys.subtracting(enKeys))")

    let zh = Dictionary(zhPairs, uniquingKeysWith: { first, _ in first })
    for pair in enPairs {
        let zhValue = zh[pair.key] ?? ""
        try check(placeholders(pair.value).sorted() == placeholders(zhValue).sorted(),
                  "placeholder mismatch for \(pair.key): en \(placeholders(pair.value)) vs zh \(placeholders(zhValue))")
    }

    // Every key referenced in Swift code must exist in the English baseline. Keys are
    // localized through `t("...")` or looked up in dictionaries such as Motion.phrase.
    var missing: Set<String> = []
    let root = english
        .deletingLastPathComponent()  // en.lproj
        .deletingLastPathComponent()  // Localization
        .deletingLastPathComponent()  // Tapestry
    let pattern = try NSRegularExpression(
        pattern: #""(language|window|main|card|editor|motion|trigger|notes|teach|key|open|popover|accessibility|settings|format|action)\.[a-z0-9_.]+""#
    )
    let source = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!
        .compactMap { $0 as? URL }
        .filter { $0.pathExtension == "swift" }
    for file in source {
        let text = try String(contentsOf: file, encoding: .utf8)
        let range = NSRange(text.startIndex..., in: text)
        for match in pattern.matches(in: text, range: range) {
            let key = (text as NSString).substring(with: match.range)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            if !enKeys.contains(key) { missing.insert(key) }
        }
    }
    try check(missing.isEmpty, "keys used in Swift but missing from en: \(missing.sorted())")

    print("localization validation passed: \(enKeys.count) keys across en and zh-Hans")
}

do {
    try main()
} catch let failure as Failure {
    print("FAIL: \(failure.message)")
    exit(1)
} catch {
    print("FAIL: \(error)")
    exit(1)
}
