import AppKit
import ApplicationServices
import os
import simd

let log = Logger(subsystem: "dev.tapestry.Tapestry", category: "gesture")

// MARK: - Actions

@MainActor
enum Performer {
    /// Holds: a key stays down until `end`. Other actions run once when the hold starts.
    static func begin(_ action: Action) {
        switch action {
        case .key(let combo): post(combo, down: true)
        case .shortcut(let name): runShortcut(name)
        case .open(let target): open(target)
        }
    }

    static func end(_ action: Action) {
        if case .key(let combo) = action { post(combo, down: false) }
    }

    private static func post(_ combo: KeyCombo, down: Bool) {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: combo.keyCode, keyDown: down) else { return }
        var flags = combo.eventFlags
        if let own = combo.modifierFlag {
            event.type = .flagsChanged
            if down { flags.insert(own) } else { flags = [] }
        }
        event.flags = flags
        event.post(tap: .cghidEventTap)
    }

    private static func runShortcut(_ name: String) {
        guard !name.isEmpty else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
        process.arguments = ["run", name]
        try? process.run()
    }

    private static func open(_ target: String) {
        if target.hasPrefix("/") {
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: target), configuration: .init())
        } else if let url = URL(string: target), url.scheme != nil {
            NSWorkspace.shared.open(url)
        }
    }
}

// MARK: - Gesture detection

/// Normalized x spans the trackpad's width, which is about 1.5 times its height. Scaling x by
/// this makes a 45° finger movement come out at 45°.
private let aspect: Float = 1.5

/// Whether the fingers of a gesture travel as one. A thumb that lands along with two scrolling
/// fingers stays put, and must not turn the scroll into a three-finger swipe.
enum ContactMotion: Sendable {
    case undecided, allMoving, someResting
}

/// Follows each contact on the trackpad and picks out the ones that are a gesture's fingers.
/// Two kinds of contact stay down without taking part:
/// - one that lands on the very edge, like a palm, arm or belly brushing the trackpad, until it
///   moves in from the edge;
/// - one that has sat still while new fingers land, like a resting thumb, until it moves again.
struct ContactTracker: Sendable {
    static let shared = OSAllocatedUnfairLock(initialState: ContactTracker())

    struct Touch: Sendable {
        var position: SIMD2<Float>
        var majorAxis: Float
    }

    struct Frame: Sendable {
        /// Contacts on the trackpad proper: the gesture's fingers plus parked ones.
        var touching: Int
        /// The contacts taking part in the gesture.
        var fingers: Int
        var centroid: SIMD2<Float>
        var motion: ContactMotion
        /// Contacts were parked on this frame. Whatever gesture they were part of is over.
        var parked: Bool
    }

    private struct Contact {
        /// Where the contact was when the gesture's set of fingers last changed, so a finger that
        /// lands late is compared from the moment it joined.
        var start: SIMD2<Float>
        var stillAt: SIMD2<Float>
        var stillSince: Double
        var onEdge: Bool
        var parked = false
        var isFinger: Bool { !onEdge && !parked }
    }

    /// Longer than the longest tap, so fingers resting for a tap are never parked mid-tap.
    private let parkAfter = 0.7
    private let stillTolerance: Float = 0.03
    /// Width of the edge band, about 3 mm, as a share of the trackpad's height.
    private let edgeBand: Float = 0.035
    /// A contact broader than a fingertip is taken for a palm or arm in a wider band.
    private let palmBand: Float = 0.1
    private let palmMajorAxis: Float = 11.5
    private var contacts: [Int32: Contact] = [:]
    private var fingers: Set<Int32> = []

    private func isOnEdge(_ touch: Touch) -> Bool {
        let p = touch.position
        let fromEdge = min(min(p.x, 1 - p.x) * aspect, min(p.y, 1 - p.y))
        return fromEdge < (touch.majorAxis >= palmMajorAxis ? palmBand : edgeBand)
    }

    mutating func update(_ touches: [Int32: Touch], time: Double) -> Frame {
        contacts = contacts.filter { touches[$0.key] != nil }

        let fingerLanded = touches.contains { contacts[$0.key] == nil && !isOnEdge($0.value) }
        var parked = false
        for (id, touch) in touches {
            let position = touch.position
            guard var contact = contacts[id] else {
                contacts[id] = Contact(start: position, stillAt: position, stillSince: time, onEdge: isOnEdge(touch))
                continue
            }
            if contact.onEdge, !isOnEdge(touch) { contact.onEdge = false }
            if simd_length((position - contact.stillAt) * SIMD2(aspect, 1)) > stillTolerance {
                contact.stillAt = position
                contact.stillSince = time
                contact.parked = false
            } else if fingerLanded, contact.isFinger, time - contact.stillSince > parkAfter {
                contact.parked = true
                parked = true
            }
            contacts[id] = contact
        }

        let now = Set(contacts.filter { $0.value.isFinger }.keys)
        if now != fingers {
            fingers = now
            for id in now { contacts[id]?.start = touches[id]?.position ?? .zero }
        }
        let travels = now.compactMap { id in
            contacts[id].map { ((touches[id]?.position ?? $0.start) - $0.start) * SIMD2(aspect, 1) }
        }
        let sum = now.reduce(SIMD2<Float>.zero) { $0 + (touches[$1]?.position ?? .zero) }
        return Frame(
            touching: contacts.values.count { !$0.onEdge }, fingers: now.count,
            centroid: now.isEmpty ? sum : sum / Float(now.count),
            motion: Self.motion(of: travels), parked: parked
        )
    }

    private static func motion(of travels: [SIMD2<Float>]) -> ContactMotion {
        guard let lead = travels.max(by: { simd_length($0) < simd_length($1) }) else { return .undecided }
        let leadLength = simd_length(lead)
        guard leadLength >= 0.01 else { return .undecided }
        if travels.allSatisfy({ simd_dot($0, lead) >= 0.25 * leadLength * leadLength }) { return .allMoving }
        return leadLength >= 0.03 ? .someResting : .undecided
    }
}

@MainActor
final class Detector {
    static let shared = Detector(
        store: .shared,
        frontmostApp: { NSWorkspace.shared.frontmostApplication?.bundleIdentifier },
        begin: Performer.begin, end: Performer.end
    )

    private let store: Store
    private let frontmostApp: @MainActor () -> String?
    private let begin: @MainActor (Action) -> Void
    private let end: @MainActor (Action) -> Void

    init(
        store: Store, frontmostApp: @escaping @MainActor () -> String?,
        begin: @escaping @MainActor (Action) -> Void, end: @escaping @MainActor (Action) -> Void
    ) {
        self.store = store
        self.frontmostApp = frontmostApp
        self.begin = begin
        self.end = end
    }

    private let maxTapDuration = 0.6     // seconds from first touch to last lift
    /// Seconds of resting fingers before a hold starts. Above the minimum tap, so a tap still fits
    /// before a hold on the same finger count takes over.
    private var holdDelay: Double { Store.shared.minTapDuration + 0.15 }
    private let maxSwipeDuration = 1.0   // slower movements are drags, not swipes
    private let moveTolerance: Float = 0.03  // normalized trackpad units

    private var sessionStart: Double?
    private var maxFingers = 0
    private var anchor: SIMD2<Float>?
    private var last: SIMD2<Float>?
    private var reachedAt: Double?
    private var moved = false
    /// Every finger of the gesture travelled the same way, so the movement can be a swipe.
    private var together = false
    private var holding: Mapping?
    private var held = false
    /// A swipe already fired mid-gesture, so lifting the fingers does nothing more.
    private var swiped = false

    /// A tracked frame from the trackpad. Parking contacts first ends the gesture they were part of.
    func track(_ frame: ContactTracker.Frame, time: Double) {
        if frame.parked {
            self.frame(fingers: 0, touching: frame.touching, contacts: .undecided, centroid: .zero, time: time)
        }
        self.frame(fingers: frame.fingers, touching: frame.touching, contacts: frame.motion, centroid: frame.centroid, time: time)
    }

    /// Taps and swipes: run once.
    private func run(_ action: Action) {
        begin(action)
        end(action)
    }

    /// `n` counts the gesture's fingers, `touching` every contact including parked ones.
    private func frame(fingers n: Int, touching: Int, contacts: ContactMotion, centroid: SIMD2<Float>, time t: Double) {

        if n > 0, sessionStart == nil {
            sessionStart = t
        }
        if n > maxFingers {
            maxFingers = n
            anchor = centroid
            reachedAt = t
        }
        if n == maxFingers, let anchor {
            last = centroid
            together = contacts == .allMoving
            if simd_distance(centroid, anchor) > moveTolerance { moved = true }
        }

        // Swipes fire as soon as the fingers travel far enough, without waiting for them to lift.
        if store.teaching == nil, !held, !swiped, moved, together, n == maxFingers, let anchor, let reachedAt,
           t - reachedAt <= maxSwipeDuration,
           let motion = Motion.swipe([(centroid.x - anchor.x) * aspect, centroid.y - anchor.y]),
           let mapping = store.mapping(for: Trigger(fingers: n, motion: motion), app: frontmostApp()) {
            log.info("swipe matched: \(mapping.trigger.title, privacy: .public)")
            swiped = true
            run(mapping.action)
            store.didFire(mapping)
        }

        if store.teaching == nil, holding == nil, !held, n == maxFingers, !moved, let reachedAt, t - reachedAt >= holdDelay,
           let mapping = store.mapping(for: Trigger(fingers: n, motion: .hold), app: frontmostApp()) {
            log.info("hold matched: \(mapping.trigger.title, privacy: .public)")
            holding = mapping
            held = true
            begin(mapping.action)
            store.didFire(mapping)
        } else if let mapping = holding, touching < mapping.trigger.fingers {  // held fingers may be parked by now
            holding = nil
            end(mapping.action)
        }

        guard n == 0, let start = sessionStart else { return }
        defer { endSession() }
        let duration = t - start
        let delta = (last ?? .zero) - (anchor ?? .zero)
        log.info("touch ended: fingers=\(self.maxFingers) duration=\(duration, format: .fixed(precision: 2)) dx=\(delta.x, format: .fixed(precision: 3)) dy=\(delta.y, format: .fixed(precision: 3))")
        if store.teaching != nil {
            teach(duration: duration, delta: delta)
            return
        }
        guard !held, !swiped else { return }

        let motion: Motion?
        if !moved {
            motion = (store.minTapDuration...maxTapDuration).contains(duration) ? .tap : nil
        } else {
            motion = duration <= maxSwipeDuration && together ? Motion.swipe([delta.x * aspect, delta.y]) : nil
        }
        guard let motion, let mapping = store.mapping(for: Trigger(fingers: maxFingers, motion: motion), app: frontmostApp()) else { return }
        log.info("matched: \(mapping.trigger.title, privacy: .public) (accessibility=\(AXIsProcessTrusted()))")
        run(mapping.action)
        store.didFire(mapping)
    }

    /// Turns the gesture just made into the taught mapping's trigger, or says why it did not count.
    /// A still rest past the longest tap teaches a hold.
    private func teach(duration: Double, delta: SIMD2<Float>) {
        guard Trigger.fingerChoices.contains(maxFingers) else { return }  // clicks and scrolls
        let motion: Motion?
        if !moved {
            motion = duration > maxTapDuration ? .hold : duration >= store.minTapDuration ? .tap : nil
            if motion == nil { store.teachHint = "Too quick for a tap. Rest the fingers a moment, then lift." }
        } else if duration > maxSwipeDuration {
            motion = nil
            store.teachHint = "Too slow for a swipe. Finish within a second."
        } else {
            motion = Motion.swipe([delta.x * aspect, delta.y])
            if motion == nil { store.teachHint = "Swipe farther, about a third of the trackpad, straight or on a true diagonal." }
        }
        guard let motion else { return }
        let trigger = Trigger(fingers: maxFingers, motion: motion)
        log.info("taught: \(trigger.title, privacy: .public)")
        store.learn(trigger)
    }

    func reset() {
        if let holding { end(holding.action) }
        holding = nil
        endSession()
    }

    /// A hold outlives the session: its fingers stay down, parked, while other fingers come and go.
    private func endSession() {
        sessionStart = nil
        maxFingers = 0
        anchor = nil
        last = nil
        reachedAt = nil
        moved = false
        together = false
        held = false
        swiped = false
    }
}

// MARK: - MultitouchSupport (private framework, the same one BetterTouchTool uses)

@MainActor
enum Multitouch {
    typealias Callback = @convention(c) (Int32, UnsafeMutableRawPointer?, Int32, Double, Int32) -> Int32
    private typealias CreateList = @convention(c) () -> Unmanaged<CFArray>
    private typealias Register = @convention(c) (UnsafeMutableRawPointer, Callback) -> Void
    private typealias Start = @convention(c) (UnsafeMutableRawPointer, Int32) -> Void
    private typealias Stop = @convention(c) (UnsafeMutableRawPointer) -> Void

    private static let lib = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW)
    private static func sym<T>(_ name: String, _: T.Type) -> T? {
        guard let lib, let p = dlsym(lib, name) else { return nil }
        return unsafeBitCast(p, to: T.self)
    }

    private static var devices: CFArray?

    // One touch record is 96 bytes. identifier is at offset 16, state at 20, normalized x/y at
    // 32/36 and the major axis at 60.
    private static let callback: Callback = { _, data, count, timestamp, _ in
        var found: [Int32: ContactTracker.Touch] = [:]
        if let data {
            for i in 0..<Int(count) {
                let touch = data + i * 96
                let state = touch.load(fromByteOffset: 20, as: Int32.self)
                guard state == 4 || state == 5 else { continue }  // make-touch, touching
                found[touch.load(fromByteOffset: 16, as: Int32.self)] = ContactTracker.Touch(
                    position: SIMD2(touch.load(fromByteOffset: 32, as: Float.self), touch.load(fromByteOffset: 36, as: Float.self)),
                    majorAxis: touch.load(fromByteOffset: 60, as: Float.self)
                )
            }
        }
        let touches = found
        let frame = ContactTracker.shared.withLock { $0.update(touches, time: timestamp) }
        ScrollBlocker.contacts.withLock { $0 = .init(count: frame.fingers, motion: frame.motion) }
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                Detector.shared.track(frame, time: timestamp)
            }
        }
        return 0
    }

    @discardableResult
    static func start() -> Bool {
        stop()
        guard let createList = sym("MTDeviceCreateList", CreateList.self),
              let register = sym("MTRegisterContactFrameCallback", Register.self),
              let startDevice = sym("MTDeviceStart", Start.self) else { return false }
        let list = createList().takeRetainedValue()
        devices = list
        for i in 0..<CFArrayGetCount(list) {
            guard let device = CFArrayGetValueAtIndex(list, i) else { continue }
            let ptr = UnsafeMutableRawPointer(mutating: device)
            register(ptr, callback)
            startDevice(ptr, 0)
        }
        log.info("multitouch started: devices=\(CFArrayGetCount(list))")
        return CFArrayGetCount(list) > 0
    }

    static func stop() {
        guard let list = devices, let stopDevice = sym("MTDeviceStop", Stop.self) else { return }
        for i in 0..<CFArrayGetCount(list) {
            if let device = CFArrayGetValueAtIndex(list, i) {
                stopDevice(UnsafeMutableRawPointer(mutating: device))
            }
        }
        devices = nil
        Detector.shared.reset()
    }
}

// MARK: - Scroll blocking

/// With the system's three-finger swipes off, macOS turns three-finger movement into scrolling.
/// While that many fingers travel together and the front app has a swipe for that count, the scroll,
/// and the momentum that follows it, is dropped so the swipe doesn't also scroll the page.
enum ScrollBlocker {
    struct Contacts: Sendable {
        var count = 0
        var motion = ContactMotion.undecided
    }

    /// What is on the trackpad right now, written straight from the multitouch thread so a scroll
    /// event never reads a state the main thread hasn't caught up to.
    static let contacts = OSAllocatedUnfairLock(initialState: Contacts())

    /// Decides, event by event, whether the scroll in progress reaches the app. Apps expect a
    /// scroll to open with "began" and close with "ended", so when the decision flips mid-scroll
    /// the event at the flip is let through as the missing one.
    struct Scroll {
        enum Phase: Int64 { case began = 1, changed = 2, ended = 4 }
        enum Verdict { case pass, drop, passAsBegan, passAsEnded }

        private var dropping = false
        /// The fingers travelled together at some point, so lifting one doesn't release the scroll.
        private var sawSwipe = false
        /// The scroll that just ended was dropped, so its momentum is too.
        private(set) var dropsMomentum = false

        /// `swipeFingers` is how the fingers move when the front app has a swipe for that many
        /// fingers, and nil when it has none.
        mutating func verdict(for phase: Phase, swipeFingers: ContactMotion?) -> Verdict {
            let wantsDrop: Bool? = switch swipeFingers {
            case .allMoving: true
            case .someResting: false
            case .undecided: nil
            case nil: sawSwipe ? nil : false
            }
            if wantsDrop == true { sawSwipe = true }

            switch phase {
            case .began:
                dropping = wantsDrop ?? true
                sawSwipe = wantsDrop == true
                return dropping ? .drop : .pass
            case .changed:
                guard let wantsDrop, wantsDrop != dropping else { return dropping ? .drop : .pass }
                dropping = wantsDrop
                return wantsDrop ? .passAsEnded : .passAsBegan
            case .ended:
                defer { self = Scroll(dropsMomentum: dropping) }
                return dropping ? .drop : .pass
            }
        }

        init() {}
        private init(dropsMomentum: Bool) { self.dropsMomentum = dropsMomentum }
    }

    /// Only the tap reads and writes it, on the main run loop.
    nonisolated(unsafe) private static var scroll = Scroll()
    nonisolated(unsafe) private static var tap: CFMachPort?

    private static let callback: CGEventTapCallBack = { _, type, event, _ in
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        return shouldDrop(event) ? nil : Unmanaged.passUnretained(event)
    }

    private static func shouldDrop(_ event: CGEvent) -> Bool {
        if event.getIntegerValueField(.scrollWheelEventMomentumPhase) != 0 { return scroll.dropsMomentum }
        // Mouse wheels have no phase, and may-begin and cancelled carry no scrolling.
        guard let phase = Scroll.Phase(rawValue: event.getIntegerValueField(.scrollWheelEventScrollPhase)) else { return false }

        let now = contacts.withLock { $0 }
        let swipePossible = now.count >= 3 && MainActor.assumeIsolated { frontAppHasSwipe(fingers: now.count) }
        let verdict = scroll.verdict(for: phase, swipeFingers: swipePossible ? now.motion : nil)
        switch verdict {
        case .pass: return false
        case .drop: return true
        case .passAsBegan:
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Scroll.Phase.began.rawValue)
            return false
        case .passAsEnded:
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Scroll.Phase.ended.rawValue)
            for field: CGEventField in [
                .scrollWheelEventDeltaAxis1, .scrollWheelEventDeltaAxis2,
                .scrollWheelEventFixedPtDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis2,
                .scrollWheelEventPointDeltaAxis1, .scrollWheelEventPointDeltaAxis2,
            ] { event.setIntegerValueField(field, value: 0) }
            return false
        }
    }

    /// The tap runs on the main run loop, so the store can be read directly.
    @MainActor
    private static func frontAppHasSwipe(fingers n: Int) -> Bool {
        let app = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        return Store.shared.mappings.contains {
            $0.enabled && $0.trigger.fingers == n && $0.trigger.motion.isSwipe && $0.runs(in: app)
        }
    }

    @MainActor
    static func start() {
        guard tap == nil else { return }
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: CGEventMask(1 << CGEventType.scrollWheel.rawValue),
            callback: callback, userInfo: nil
        ) else {
            log.error("scroll blocker: event tap failed (accessibility=\(AXIsProcessTrusted()))")
            return
        }
        tap = port
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
        log.info("scroll blocker started")
    }
}

// MARK: - Shortcuts.app

enum Shortcuts {
    /// The user's shortcut names, from the `shortcuts` command line tool.
    static func names() async -> [String] {
        await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
            process.arguments = ["list"]
            let pipe = Pipe()
            process.standardOutput = pipe
            guard (try? process.run()) != nil else { return [] }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init).sorted()
        }.value
    }
}
