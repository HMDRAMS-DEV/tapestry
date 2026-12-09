import AppKit
import simd

@MainActor
@main
enum Tests {
    private static var failures = 0
    private static var current = ""

    static func main() {
        motionTests()
        mappingTests()
        storeTests()
        trackerTests()
        detectorTests()
        scrollTests()
        UserDefaults.standard.removePersistentDomain(forName: Rig.defaultsName)
        print(failures == 0 ? "all tests passed" : "\(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }

    static func test(_ name: String, _ body: () throws -> Void) {
        current = name
        let before = failures
        do { try body() } catch { fail("threw \(error)", line: #line) }
        print("\(failures == before ? "ok  " : "FAIL") \(name)")
    }

    static func expectEqual<T: Equatable>(_ actual: T, _ expected: T, line: UInt = #line) {
        if actual != expected { fail("got \(actual), expected \(expected)", line: line) }
    }

    private static func fail(_ message: String, line: UInt) {
        failures += 1
        print("     \(current), line \(line): \(message)")
    }
}

/// A made-up trackpad wired to a tracker and a detector the way the app wires the real one.
@MainActor
final class Rig {
    static let defaultsName = "dev.tapestry.tests"
    static let browser = "com.test.browser"

    let store: Store
    /// "down A", "up A" for every key a gesture pressed and released.
    private(set) var keys: [String] = []
    var app: String? = Rig.browser
    private var tracker = ContactTracker()
    private var touches: [Int32: ContactTracker.Touch] = [:]
    private(set) var frame: ContactTracker.Frame
    private var time = 0.0
    private var detector: Detector!

    init(_ mappings: [Mapping]) {
        UserDefaults.standard.removePersistentDomain(forName: Rig.defaultsName)
        store = Store(defaults: UserDefaults(suiteName: Rig.defaultsName)!)
        store.mappings = mappings
        frame = tracker.update([:], time: 0)
        detector = Detector(
            store: store, frontmostApp: { [unowned self] in app },
            begin: { [unowned self] in if case .key(let combo) = $0 { keys.append("down \(combo.key)") } },
            end: { [unowned self] in if case .key(let combo) = $0 { keys.append("up \(combo.key)") } }
        )
    }

    func rest(_ seconds: Double) {
        for _ in 0..<max(1, Int((seconds / 0.01).rounded())) {
            time += 0.01
            frame = tracker.update(touches, time: time)
            detector.track(frame, time: time)
        }
    }

    func land(_ id: Int32, x: Float, y: Float, majorAxis: Float = 8.5) {
        touches[id] = .init(position: [x, y], majorAxis: majorAxis)
        rest(0.01)
    }

    /// Three fingertips side by side in the middle of the trackpad, ids 1, 2 and 3.
    func landThree() {
        for (id, x) in [(Int32(1), Float(0.4)), (2, 0.5), (3, 0.6)] {
            touches[id] = .init(position: [x, 0.4], majorAxis: 8.5)
        }
        rest(0.01)
    }

    func move(_ ids: [Int32], dx: Float = 0, dy: Float = 0, over seconds: Double = 0.2) {
        let steps = max(1, Int((seconds / 0.01).rounded()))
        for _ in 0..<steps {
            for id in ids { touches[id]?.position += SIMD2(dx, dy) / Float(steps) }
            rest(0.01)
        }
    }

    func lift(_ ids: [Int32]) {
        for id in ids { touches[id] = nil }
        rest(0.01)
    }
}

private func key(_ name: String) -> Action {
    .key(KeyCombo(keyCode: 0, modifiers: 0, key: name))
}

private func gesture(_ fingers: Int, _ motion: Motion, _ name: String, apps: [String] = []) -> Mapping {
    Mapping(trigger: Trigger(fingers: fingers, motion: motion), action: key(name), apps: apps)
}

// MARK: - Motion

extension Tests {
    static func motionTests() {
        test("a swipe needs 0.15 of travel") {
            expectEqual(Motion.swipe([0, 0.16]), .up)
            expectEqual(Motion.swipe([0, 0.14]), nil)
        }
        test("straight swipes may drift 20 degrees, no more") {
            let length: Float = 0.3
            func at(_ degrees: Float) -> Motion? {
                Motion.swipe([length * cos(degrees * .pi / 180), length * sin(degrees * .pi / 180)])
            }
            expectEqual(at(90 + 18), .up)
            expectEqual(at(90 + 25), nil)
            expectEqual(at(-90), .down)
            expectEqual(at(180), .left)
            expectEqual(at(0), .right)
        }
        test("diagonals must be within 12 degrees") {
            expectEqual(Motion.swipe([0.2, 0.2]), .upRight)
            expectEqual(Motion.swipe([-0.2, -0.2]), .downLeft)
            let off = Float(45 + 15) * .pi / 180
            expectEqual(Motion.swipe([0.3 * cos(off), 0.3 * sin(off)]), nil)
        }
    }
}

// MARK: - Mappings and the store

extension Tests {
    static func mappingTests() {
        test("a gesture saved before per-app scoping runs everywhere") {
            let json = #"{"id":"B89AF11A-0000-4000-8000-000000000000","trigger":{"fingers":3,"motion":"up"},"action":{"shortcut":{"_0":"Hi"}},"enabled":true}"#
            let mapping = try JSONDecoder().decode(Mapping.self, from: Data(json.utf8))
            expectEqual(mapping.apps, [])
            expectEqual(mapping.runs(in: "any.app"), true)
            expectEqual(mapping.runs(in: nil), true)
        }
        test("apps survive saving and loading") {
            let mapping = gesture(3, .up, "A", apps: ["a.app", "b.app"])
            let loaded = try JSONDecoder().decode(Mapping.self, from: JSONEncoder().encode(mapping))
            expectEqual(loaded, mapping)
        }
        test("a scoped gesture only runs in its apps") {
            let mapping = gesture(3, .up, "A", apps: ["a.app"])
            expectEqual(mapping.runs(in: "a.app"), true)
            expectEqual(mapping.runs(in: "b.app"), false)
            expectEqual(mapping.runs(in: nil), false)
        }
        test("gestures overlap when some app runs both") {
            let a = gesture(3, .up, "A", apps: ["a.app"])
            expectEqual(a.overlaps(gesture(3, .up, "B", apps: ["b.app"])), false)
            expectEqual(a.overlaps(gesture(3, .up, "B", apps: ["a.app", "b.app"])), true)
            expectEqual(a.overlaps(gesture(3, .up, "B")), true)
        }
    }

    static func storeTests() {
        let up = Trigger(fingers: 3, motion: .up)
        test("the front app's gesture wins over one for all apps") {
            let rig = Rig([gesture(3, .up, "everywhere"), gesture(3, .up, "browser", apps: [Rig.browser])])
            expectEqual(rig.store.mapping(for: up, app: Rig.browser)?.action, key("browser"))
            expectEqual(rig.store.mapping(for: up, app: "other.app")?.action, key("everywhere"))
            expectEqual(rig.store.mapping(for: up, app: nil)?.action, key("everywhere"))
        }
        test("no gesture for an app that has none") {
            let rig = Rig([gesture(3, .up, "browser", apps: [Rig.browser])])
            expectEqual(rig.store.mapping(for: up, app: "other.app"), nil)
            expectEqual(rig.store.mapping(for: Trigger(fingers: 4, motion: .up), app: Rig.browser), nil)
        }
        test("disabled gestures are skipped") {
            var off = gesture(3, .up, "browser", apps: [Rig.browser])
            off.enabled = false
            let rig = Rig([off, gesture(3, .up, "everywhere")])
            expectEqual(rig.store.mapping(for: up, app: Rig.browser)?.action, key("everywhere"))
        }
        test("the clash note only counts gestures that can run together") {
            let a = gesture(3, .up, "A", apps: ["a.app"])
            let b = gesture(3, .up, "B", apps: ["b.app"])
            let everywhere = gesture(3, .up, "C")
            let rig = Rig([a, b, everywhere])
            expectEqual(rig.store.isShared(a), false)
            expectEqual(rig.store.isShared(everywhere), false)
            rig.store.mappings.append(gesture(3, .up, "D", apps: ["a.app"]))
            expectEqual(rig.store.isShared(a), true)
            expectEqual(rig.store.isShared(b), false)
        }
        test("gestures are saved and loaded again") {
            let rig = Rig([gesture(4, .tap, "A", apps: ["a.app"])])
            let reloaded = Store(defaults: UserDefaults(suiteName: Rig.defaultsName)!)
            expectEqual(reloaded.mappings, rig.store.mappings)
        }
    }
}

// MARK: - Contact tracking

extension Tests {
    static func trackerTests() {
        test("three fingers moving together are one gesture") {
            let rig = Rig([])
            rig.landThree()
            expectEqual(rig.frame.motion, .undecided)
            rig.move([1, 2, 3], dy: 0.1)
            expectEqual(rig.frame.fingers, 3)
            expectEqual(rig.frame.motion, .allMoving)
        }
        test("a contact that stays put while the others move is resting") {
            let rig = Rig([])
            rig.landThree()
            rig.move([1, 2], dy: 0.1)
            expectEqual(rig.frame.fingers, 3)
            expectEqual(rig.frame.motion, .someResting)
        }
        test("fingers moving opposite ways are not together") {
            let rig = Rig([])
            rig.landThree()
            rig.move([1, 2], dy: 0.1, over: 0.1)
            rig.move([3], dy: -0.1, over: 0.1)
            expectEqual(rig.frame.motion, .someResting)
        }
        test("a thumb resting before the fingers land is parked") {
            let rig = Rig([])
            rig.land(9, x: 0.5, y: 0.2)
            rig.rest(1)
            expectEqual(rig.frame.fingers, 1)
            rig.landThree()
            expectEqual(rig.frame.fingers, 3)
            expectEqual(rig.frame.touching, 4)
        }
        test("a finger that just landed is not parked") {
            let rig = Rig([])
            rig.land(1, x: 0.4, y: 0.4)
            rig.rest(0.3)
            rig.land(2, x: 0.5, y: 0.4)
            expectEqual(rig.frame.fingers, 2)
        }
        test("a parked contact that starts moving is a finger again") {
            let rig = Rig([])
            rig.land(9, x: 0.5, y: 0.2)
            rig.rest(1)
            rig.land(1, x: 0.4, y: 0.4)
            expectEqual(rig.frame.fingers, 1)
            rig.move([9], dy: 0.1)
            expectEqual(rig.frame.fingers, 2)
        }
        test("a touch on the very edge is ignored, on any side") {
            for (x, y) in [(Float(0.995), Float(0.1)), (0.45, 0.005), (0.005, 0.5), (0.9, 0.99)] {
                let rig = Rig([])
                rig.land(9, x: x, y: y)
                rig.landThree()
                expectEqual(rig.frame.fingers, 3)
                expectEqual(rig.frame.touching, 3)
            }
        }
        test("a fingertip near the edge, but not on it, counts") {
            let rig = Rig([])
            rig.land(1, x: 0.5, y: 0.94)
            expectEqual(rig.frame.fingers, 1)
        }
        test("a broad contact is ignored further in from the edge") {
            let rig = Rig([])
            rig.land(9, x: 0.95, y: 0.3, majorAxis: 13)
            expectEqual(rig.frame.fingers, 0)
            rig.land(1, x: 0.95, y: 0.5, majorAxis: 8.5)
            expectEqual(rig.frame.fingers, 1)
        }
        test("an edge touch that moves in becomes a finger") {
            let rig = Rig([])
            rig.land(1, x: 0.5, y: 0.01)
            expectEqual(rig.frame.fingers, 0)
            rig.move([1], dy: 0.2)
            expectEqual(rig.frame.fingers, 1)
        }
        test("an edge touch landing does not park resting fingers") {
            let rig = Rig([])
            rig.landThree()
            rig.rest(1)
            rig.land(9, x: 0.995, y: 0.1)
            expectEqual(rig.frame.fingers, 3)
        }
    }
}

// MARK: - Gestures

extension Tests {
    static func detectorTests() {
        let swipes = [gesture(3, .up, "up"), gesture(3, .down, "down")]

        test("a swipe fires while the fingers are still down, once") {
            let rig = Rig(swipes)
            rig.landThree()
            rig.move([1, 2, 3], dy: 0.25)
            expectEqual(rig.keys, ["down up", "up up"])
            rig.move([1, 2, 3], dy: 0.1)
            rig.lift([1, 2, 3])
            expectEqual(rig.keys, ["down up", "up up"])
        }
        test("a short swipe does nothing") {
            let rig = Rig(swipes)
            rig.landThree()
            rig.move([1, 2, 3], dy: 0.1)
            rig.lift([1, 2, 3])
            expectEqual(rig.keys, [])
        }
        test("a slow drag is not a swipe") {
            let rig = Rig(swipes)
            rig.landThree()
            rig.move([1, 2, 3], dy: 0.1, over: 1.2)
            rig.move([1, 2, 3], dy: 0.2, over: 0.2)
            rig.lift([1, 2, 3])
            expectEqual(rig.keys, [])
        }
        test("the same swipe presses each app's own key") {
            let rig = Rig([gesture(3, .up, "everywhere"), gesture(3, .up, "browser", apps: [Rig.browser])])
            rig.landThree()
            rig.move([1, 2, 3], dy: 0.25)
            rig.lift([1, 2, 3])
            rig.app = "other.app"
            rig.landThree()
            rig.move([1, 2, 3], dy: 0.25)
            rig.lift([1, 2, 3])
            expectEqual(rig.keys, ["down browser", "up browser", "down everywhere", "up everywhere"])
        }
        test("a swipe does nothing in an app without that gesture") {
            let rig = Rig([gesture(3, .up, "browser", apps: [Rig.browser])])
            rig.app = "other.app"
            rig.landThree()
            rig.move([1, 2, 3], dy: 0.25)
            rig.lift([1, 2, 3])
            expectEqual(rig.keys, [])
        }
        test("a tap fires when the fingers lift") {
            let rig = Rig([gesture(3, .tap, "tap")])
            rig.landThree()
            rig.rest(0.3)
            expectEqual(rig.keys, [])
            rig.lift([1, 2, 3])
            expectEqual(rig.keys, ["down tap", "up tap"])
        }
        test("a touch too quick or too long is not a tap") {
            let rig = Rig([gesture(3, .tap, "tap")])
            rig.landThree()
            rig.rest(0.05)
            rig.lift([1, 2, 3])
            rig.landThree()
            rig.rest(0.9)
            rig.lift([1, 2, 3])
            expectEqual(rig.keys, [])
        }
        test("two fingers scrolling beside a thumb that landed with them is not a swipe") {
            let rig = Rig(swipes)
            rig.landThree()
            rig.move([1, 2], dy: 0.4)
            rig.lift([1, 2, 3])
            expectEqual(rig.keys, [])
        }
        test("two fingers scrolling beside a resting thumb is not a swipe") {
            let rig = Rig(swipes + [gesture(3, .tap, "tap")])
            rig.land(9, x: 0.5, y: 0.2)
            rig.rest(1)
            rig.land(1, x: 0.4, y: 0.5)
            rig.land(2, x: 0.5, y: 0.5)
            rig.move([1, 2], dy: 0.3)
            rig.lift([1, 2])
            expectEqual(rig.keys, [])
        }
        test("swipes keep working while a thumb rests on the trackpad") {
            let rig = Rig(swipes)
            rig.land(9, x: 0.5, y: 0.2)
            rig.rest(2)
            for _ in 0..<2 {
                rig.landThree()
                rig.move([1, 2, 3], dy: 0.25)
                rig.lift([1, 2, 3])
                rig.rest(0.3)
            }
            expectEqual(rig.keys, ["down up", "up up", "down up", "up up"])
        }
        test("swipes and taps keep working while something touches the edge") {
            let rig = Rig(swipes + [gesture(3, .tap, "tap")])
            rig.land(9, x: 0.995, y: 0.1, majorAxis: 12)
            rig.rest(2)
            rig.landThree()
            rig.move([1, 2, 3], dy: -0.25)
            rig.lift([1, 2, 3])
            rig.landThree()
            rig.rest(0.3)
            rig.lift([1, 2, 3])
            expectEqual(rig.keys, ["down down", "up down", "down tap", "up tap"])
        }
        test("an edge touch landing mid-swipe does not stop the swipe") {
            let rig = Rig(swipes)
            rig.landThree()
            rig.move([1, 2, 3], dy: 0.05, over: 0.05)
            rig.land(9, x: 0.995, y: 0.1)
            rig.move([1, 2, 3], dy: 0.2)
            expectEqual(rig.keys, ["down up", "up up"])
        }
        test("a hold keeps its key down until the fingers lift") {
            let rig = Rig([gesture(3, .hold, "hold")])
            rig.landThree()
            rig.rest(0.5)
            expectEqual(rig.keys, ["down hold"])
            rig.rest(1)
            expectEqual(rig.keys, ["down hold"])
            rig.lift([1])
            expectEqual(rig.keys, ["down hold", "up hold"])
        }
        test("a hold survives another finger tapping beside it") {
            let rig = Rig([gesture(3, .hold, "hold")])
            rig.landThree()
            rig.rest(1)
            rig.land(4, x: 0.7, y: 0.6)
            rig.rest(0.2)
            rig.lift([4])
            expectEqual(rig.keys, ["down hold"])
            rig.lift([1, 2, 3])
            expectEqual(rig.keys, ["down hold", "up hold"])
        }
        test("while teaching, a swipe sets the gesture and presses nothing") {
            let taught = gesture(4, .tap, "taught")
            let rig = Rig([taught] + swipes)
            rig.store.teaching = taught.id
            rig.landThree()
            rig.move([1, 2, 3], dx: -0.3)
            rig.lift([1, 2, 3])
            expectEqual(rig.keys, [])
            expectEqual(rig.store.mappings[0].trigger, Trigger(fingers: 3, motion: .left))
            expectEqual(rig.store.teaching, nil)
        }
    }
}

// MARK: - Scroll blocking

extension Tests {
    static func scrollTests() {
        typealias Scroll = ScrollBlocker.Scroll

        test("a scroll made by a swipe is dropped, with its momentum") {
            var scroll = Scroll()
            expectEqual(scroll.verdict(for: .began, swipeFingers: .allMoving), .drop)
            expectEqual(scroll.verdict(for: .changed, swipeFingers: .allMoving), .drop)
            expectEqual(scroll.verdict(for: .ended, swipeFingers: nil), .drop)
            expectEqual(scroll.dropsMomentum, true)
        }
        test("an ordinary scroll passes, with its momentum") {
            var scroll = Scroll()
            expectEqual(scroll.verdict(for: .began, swipeFingers: nil), .pass)
            expectEqual(scroll.verdict(for: .changed, swipeFingers: nil), .pass)
            expectEqual(scroll.verdict(for: .ended, swipeFingers: nil), .pass)
            expectEqual(scroll.dropsMomentum, false)
        }
        test("a scroll held back until a contact proves to be resting restarts as began") {
            var scroll = Scroll()
            expectEqual(scroll.verdict(for: .began, swipeFingers: .undecided), .drop)
            expectEqual(scroll.verdict(for: .changed, swipeFingers: .undecided), .drop)
            expectEqual(scroll.verdict(for: .changed, swipeFingers: .someResting), .passAsBegan)
            expectEqual(scroll.verdict(for: .changed, swipeFingers: .someResting), .pass)
            expectEqual(scroll.verdict(for: .ended, swipeFingers: nil), .pass)
            expectEqual(scroll.dropsMomentum, false)
        }
        test("a scroll that turns into a swipe is closed with ended, then dropped") {
            var scroll = Scroll()
            expectEqual(scroll.verdict(for: .began, swipeFingers: nil), .pass)
            expectEqual(scroll.verdict(for: .changed, swipeFingers: .allMoving), .passAsEnded)
            expectEqual(scroll.verdict(for: .changed, swipeFingers: .allMoving), .drop)
            expectEqual(scroll.verdict(for: .ended, swipeFingers: nil), .drop)
            expectEqual(scroll.dropsMomentum, true)
        }
        test("lifting one finger at the end of a swipe does not release the scroll") {
            var scroll = Scroll()
            expectEqual(scroll.verdict(for: .began, swipeFingers: .allMoving), .drop)
            expectEqual(scroll.verdict(for: .changed, swipeFingers: nil), .drop)
        }
        test("a contact lifting before it was judged releases the scroll") {
            var scroll = Scroll()
            expectEqual(scroll.verdict(for: .began, swipeFingers: .undecided), .drop)
            expectEqual(scroll.verdict(for: .changed, swipeFingers: nil), .passAsBegan)
        }
        test("the scroll after a dropped one starts fresh") {
            var scroll = Scroll()
            _ = scroll.verdict(for: .began, swipeFingers: .allMoving)
            _ = scroll.verdict(for: .ended, swipeFingers: nil)
            expectEqual(scroll.verdict(for: .began, swipeFingers: nil), .pass)
            expectEqual(scroll.verdict(for: .changed, swipeFingers: nil), .pass)
            expectEqual(scroll.verdict(for: .ended, swipeFingers: nil), .pass)
            expectEqual(scroll.dropsMomentum, false)
        }
    }
}
