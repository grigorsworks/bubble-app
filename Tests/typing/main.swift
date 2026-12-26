import Foundation

// Bubble waits for someone who is typing to it. No app, no window, no keyboard.   Tests/typing/run.sh <work folder>
@MainActor func all() async {
    var bad = 0, good = 0
    func check(_ ok: Bool, _ what: String) { ok ? (good += 1) : (bad += 1); if !ok { print("FAIL", what) } }
    func after(_ s: Double, _ work: @escaping @MainActor () -> Void) { Task { @MainActor in try? await Task.sleep(for: .seconds(s)); work() } }
    /// How long it waited, and what it said.
    func wait(_ t: Typing, _ patience: Double = 10, _ stopped: () -> Bool = { false }) async -> (Double, String?) {
        let begin = ProcessInfo.processInfo.systemUptime, said = await t.finish(patience: patience, stopped)
        return (ProcessInfo.processInfo.systemUptime - begin, said)
    }
    func fresh() -> Typing { let t = Typing(); t.here = { true }; return t }

    var t = fresh(), r = await wait(t)
    check(r.0 < 0.1 && r.1 == nil, "nobody types: no waiting")
    t.key(sent: false); t.key(sent: true); r = await wait(t)
    check(r.0 < 0.1 && r.1 == nil, "Enter: no waiting")
    t = fresh(); t.key(sent: false); r = await wait(t)
    check(r.0 > 1.9 && r.0 < 3 && r.1 == nil, "one letter: waits for a pause of 2 seconds (\(r.0))")
    t = fresh(); t.key(sent: false); for i in 1...4 { after(0.3 * Double(i)) { [t] in t.key(sent: false) } }; r = await wait(t)
    check(r.0 > 3.1 && r.1 == nil, "still typing: waits for the last letter (\(r.0))")
    t = fresh(); t.key(sent: false); after(0.4) { [t] in t.key(sent: true) }; r = await wait(t)
    check(r.0 > 0.3 && r.0 < 1.5 && r.1 == nil, "the message is sent while Bubble waits: goes on at once (\(r.0))")
    t = fresh(); t.key(sent: false); r = await wait(t, 0.5)
    check(r.0 > 0.4 && r.0 < 1.5 && r.1 == Typing.why, "types on and on: nothing is done, and it says why")
    t = fresh(); t.key(sent: false); var stop = false; after(0.2) { stop = true }; r = await wait(t) { stop }
    check(r.0 < 1.5 && r.1 == "Stopped.", "stop works while it waits")
    t = fresh(); t.key(sent: false); t.here = { false }; check(!t.busy, "typing in another app is none of this")
    t = fresh(); t.held = { true }; check(t.busy, "a held mouse button counts"); t.here = { false }; check(!t.busy, "but only with the keyboard in Bubble")
    print("\(good) passed, \(bad) failed"); exit(bad == 0 ? 0 : 1)
}
await all()
