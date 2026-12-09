import AppKit
import ApplicationServices
import Observation
import simd

// MARK: - Gestures

enum Motion: String, Codable, CaseIterable, Identifiable {
    case tap, hold, upRight, upLeft, downRight, downLeft, up, down, left, right

    var id: String { rawValue }

    var isSwipe: Bool { direction != nil }

    /// Swipes clockwise from up, for the direction picker.
    static let directions: [Motion] = [.up, .upRight, .right, .downRight, .down, .downLeft, .left, .upLeft]

    /// Short label for the gesture picker.
    var short: String {
        switch self {
        case .tap: "Tap"
        case .hold: "Hold"
        case .upRight: "↗"
        case .upLeft: "↖"
        case .downRight: "↘"
        case .downLeft: "↙"
        case .up: "↑"
        case .down: "↓"
        case .left: "←"
        case .right: "→"
        }
    }

    var phrase: String {
        switch self {
        case .tap: "tap"
        case .hold: "hold"
        case .upRight: "swipe up-right"
        case .upLeft: "swipe up-left"
        case .downRight: "swipe down-right"
        case .downLeft: "swipe down-left"
        case .up: "swipe up"
        case .down: "swipe down"
        case .left: "swipe left"
        case .right: "swipe right"
        }
    }

    /// Unit direction on the trackpad, y up.
    var direction: SIMD2<Float>? {
        let d: Float = 0.7071
        switch self {
        case .tap, .hold: return nil
        case .upRight: return [d, d]
        case .upLeft: return [-d, d]
        case .downRight: return [d, -d]
        case .downLeft: return [-d, -d]
        case .up: return [0, 1]
        case .down: return [0, -1]
        case .left: return [-1, 0]
        case .right: return [1, 0]
        }
    }

    /// The swipe a movement matches. A swipe must be deliberate: long (about a sixth of the
    /// trackpad's height, roughly 1.5 cm) and close to its direction. Diagonals must be within 12° of a
    /// true diagonal, so a quick straight swipe that drifts 20-30° does not count as one. Straight
    /// swipes may drift 20°. Movements between the two match nothing.
    static func swipe(_ delta: SIMD2<Float>) -> Motion? {
        let minLength: Float = 0.15
        guard simd_length(delta) >= minLength else { return nil }
        let degrees = atan2(delta.y, delta.x) * 180 / .pi
        let octant = Int((degrees / 45).rounded())
        let maxAngleError: Float = octant.isMultiple(of: 2) ? 20 : 12
        guard abs(degrees - Float(octant) * 45) <= maxAngleError else { return nil }
        switch octant {
        case 0: return .right
        case 1: return .upRight
        case 2: return .up
        case 3: return .upLeft
        case 4, -4: return .left
        case -1: return .downRight
        case -2: return .down
        case -3: return .downLeft
        default: return nil
        }
    }
}

struct Trigger: Codable, Hashable {
    var fingers: Int
    var motion: Motion

    static let fingerChoices = [3, 4, 5]

    var title: String {
        let count = [3: "Three", 4: "Four", 5: "Five"][fingers] ?? "\(fingers)"
        return "\(count)-finger \(motion.phrase)"
    }
}

// MARK: - Actions

struct KeyCombo: Codable, Hashable {
    var keyCode: UInt16
    /// `NSEvent.ModifierFlags` raw value, limited to Command, Option, Control, and Shift.
    var modifiers: UInt
    var key: String

    static let relevant: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
    static let returnKey = KeyCombo(keyCode: 36, modifiers: 0, key: "Return")
    static let option = KeyCombo(keyCode: 58, modifiers: 0, key: "Option")

    var flags: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: modifiers) }

    var label: String {
        var symbols = ""
        if flags.contains(.control) { symbols += "⌃" }
        if flags.contains(.option) { symbols += "⌥" }
        if flags.contains(.shift) { symbols += "⇧" }
        if flags.contains(.command) { symbols += "⌘" }
        if let symbol = Self.modifierSymbols[keyCode] { symbols += symbol }
        if symbols.isEmpty { return key }
        return key.count > 1 ? "\(symbols) \(key)" : symbols + key
    }

    /// Set for Command, Shift, Option, Control, and fn. These post as modifier changes, not key presses.
    var modifierFlag: CGEventFlags? {
        switch keyCode {
        case 54, 55: .maskCommand
        case 56, 60: .maskShift
        case 58, 61: .maskAlternate
        case 59, 62: .maskControl
        case 63: .maskSecondaryFn
        default: nil
        }
    }

    var eventFlags: CGEventFlags {
        var result: CGEventFlags = []
        if flags.contains(.command) { result.insert(.maskCommand) }
        if flags.contains(.option) { result.insert(.maskAlternate) }
        if flags.contains(.control) { result.insert(.maskControl) }
        if flags.contains(.shift) { result.insert(.maskShift) }
        return result
    }

    private static let modifierSymbols: [UInt16: String] = [54: "⌘", 55: "⌘", 56: "⇧", 60: "⇧", 58: "⌥", 61: "⌥", 59: "⌃", 62: "⌃"]

    private static let names: [UInt16: String] = [
        36: "Return", 76: "Enter", 48: "Tab", 49: "Space", 51: "Delete", 117: "Forward Delete", 53: "Esc",
        123: "←", 124: "→", 125: "↓", 126: "↑", 115: "Home", 119: "End", 116: "Page Up", 121: "Page Down",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9",
        109: "F10", 103: "F11", 111: "F12",
        54: "Right Command", 55: "Command", 56: "Shift", 60: "Right Shift", 58: "Option", 61: "Right Option",
        59: "Control", 62: "Right Control", 63: "fn",
    ]

    static func name(for keyCode: UInt16, characters: String?) -> String {
        names[keyCode] ?? characters?.uppercased() ?? "Key \(keyCode)"
    }
}

enum Action: Codable, Hashable {
    case key(KeyCombo)
    case shortcut(String)
    /// An app's path, or a URL.
    case open(String)

    enum Kind: String, CaseIterable, Identifiable {
        case key, shortcut, open
        var id: String { rawValue }
        var label: String {
            switch self {
            case .key: "Key"
            case .shortcut: "Shortcut"
            case .open: "Open"
            }
        }
    }

    var kind: Kind {
        switch self {
        case .key: .key
        case .shortcut: .shortcut
        case .open: .open
        }
    }

    func summary(holding: Bool) -> String {
        switch self {
        case .key(let combo): "\(holding ? "Hold" : "Press") \(combo.label)"
        case .shortcut(let name): name.isEmpty ? "Run a shortcut" : "Run “\(name)”"
        case .open(let target): target.isEmpty ? "Open an app or link" : "Open \(Self.displayName(target))"
        }
    }

    static func displayName(_ target: String) -> String {
        if target.hasPrefix("/") {
            return FileManager.default.displayName(atPath: target).replacingOccurrences(of: ".app", with: "")
        }
        return URL(string: target)?.host() ?? target
    }
}

struct Mapping: Codable, Identifiable, Hashable {
    var id = UUID()
    var trigger: Trigger
    var action: Action
    /// Bundle IDs of the apps this gesture runs in. Empty runs it in every app.
    var apps: [String]
    var enabled = true

    var summary: String {
        let action = action.summary(holding: trigger.motion == .hold)
        guard !apps.isEmpty else { return action }
        return "\(action) in \(apps.map(AppInfo.name).formatted(.list(type: .and)))"
    }

    /// Whether this gesture runs while `app` is frontmost.
    func runs(in app: String?) -> Bool {
        apps.isEmpty || app.map(apps.contains) == true
    }

    /// Whether this and `other` can both run in some app.
    func overlaps(_ other: Mapping) -> Bool {
        apps.isEmpty || other.apps.isEmpty || !Set(apps).isDisjoint(with: other.apps)
    }
}

extension Mapping {
    private enum CodingKeys: String, CodingKey { case id, trigger, action, apps, enabled }

    /// Gestures saved before per-app scoping have no `apps`, and keep running everywhere.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        trigger = try c.decode(Trigger.self, forKey: .trigger)
        action = try c.decode(Action.self, forKey: .action)
        apps = try c.decodeIfPresent([String].self, forKey: .apps) ?? []
        enabled = try c.decode(Bool.self, forKey: .enabled)
    }
}

enum AppInfo {
    static func url(_ bundleID: String) -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
    }

    static func name(_ bundleID: String) -> String {
        guard let url = url(bundleID) else { return bundleID }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }
}

// MARK: - Store

enum WindowID {
    static let main = "main"
    static let settings = "settings"
}

enum Keys {
    static let mappings = "mappings"
    static let welcomed = "welcomed"
    static let minTapDuration = "minTapDuration"
}

@MainActor
@Observable
final class Store {
    static let shared = Store(defaults: .standard)

    private let defaults: UserDefaults

    struct Fired: Equatable {
        var trigger: Trigger
        var date: Date
    }

    var mappings: [Mapping] {
        didSet { save() }
    }

    /// Seconds the fingers must rest before a lift counts as a tap. Quicker touches are usually the
    /// start of a drag or swipe.
    var minTapDuration: Double {
        didSet { defaults.set(minTapDuration, forKey: Keys.minTapDuration) }
    }

    /// The last gesture that ran an action. The menu bar glyph lights up when it changes.
    private(set) var lastFired: Fired?
    private(set) var trusted = AXIsProcessTrusted()
    /// The card the main window opens on.
    var focus: Mapping.ID?
    /// The mapping waiting for a gesture on the trackpad. While set, gestures teach instead of run.
    var teaching: Mapping.ID? {
        didSet { teachHint = nil }
    }
    /// Why the last gesture did not teach, shown under the Teach button.
    var teachHint: String?

    init(defaults: UserDefaults) {
        self.defaults = defaults
        minTapDuration = defaults.object(forKey: Keys.minTapDuration) as? Double ?? 0.2
        if let data = defaults.data(forKey: Keys.mappings),
           let saved = try? JSONDecoder().decode([Mapping].self, from: data) {
            mappings = saved
        } else {
            mappings = [
                Mapping(trigger: Trigger(fingers: 5, motion: .tap), action: .key(.returnKey), apps: []),
                Mapping(trigger: Trigger(fingers: 3, motion: .tap), action: .key(.option), apps: []),
            ]
        }
    }

    /// The first enabled mapping for a gesture in `app`, preferring one scoped to that app over one
    /// that runs everywhere.
    func mapping(for trigger: Trigger, app: String?) -> Mapping? {
        let candidates = mappings.filter { $0.enabled && $0.trigger == trigger && $0.runs(in: app) }
        return candidates.first { !$0.apps.isEmpty } ?? candidates.first
    }

    func isShared(_ mapping: Mapping) -> Bool {
        mappings.contains {
            $0.id != mapping.id && $0.enabled && $0.trigger == mapping.trigger
                && $0.apps.isEmpty == mapping.apps.isEmpty && $0.overlaps(mapping)
        }
    }

    /// A new mapping on the first gesture nothing uses yet.
    @discardableResult
    func add() -> Mapping {
        let used = Set(mappings.map(\.trigger))
        let trigger = Motion.allCases.lazy
            .flatMap { motion in Trigger.fingerChoices.map { Trigger(fingers: $0, motion: motion) } }
            .first { !used.contains($0) } ?? Trigger(fingers: 4, motion: .tap)
        let mapping = Mapping(trigger: trigger, action: .key(.returnKey), apps: [])
        mappings.append(mapping)
        return mapping
    }

    func remove(_ id: Mapping.ID) {
        mappings.removeAll { $0.id == id }
    }

    /// Sets the taught mapping's gesture and ends teaching.
    func learn(_ trigger: Trigger) {
        guard let id = teaching, let i = mappings.firstIndex(where: { $0.id == id }) else { return }
        mappings[i].trigger = trigger
        teaching = nil
    }

    func didFire(_ mapping: Mapping) {
        lastFired = Fired(trigger: mapping.trigger, date: .now)
    }

    func refreshTrust() {
        trusted = AXIsProcessTrusted()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(mappings) {
            defaults.set(data, forKey: Keys.mappings)
        }
    }
}
