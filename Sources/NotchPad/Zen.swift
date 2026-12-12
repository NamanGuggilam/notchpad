import AppKit
import Combine
import SwiftUI

/// Zen: one switch for the whole desktop, shared by the Ledge dock, the Lumen browser and NotchPad. Any of the three
/// can flip it; all three follow. NotchPad's part: the closed notch shows only the Zen clock, the open panel keeps
/// only the tabs for working, music and hourly-reminder peeks stay quiet, a focus timer here starts Zen everywhere,
/// and when Zen ends the notch says how long it lasted and how many pulls away were turned back.
///
/// The shared contract (v3):
/// - `~/Library/Application Support/DeskZen/state.json`:
///   `{"on": true, "since": <epoch ms>, "task": "ACT prep", "until": <epoch ms>, "allow": [...], "music": true}`
///   (missing = off; everything but `on` is optional; `until` is when a timed session ends).
/// - `~/Library/Application Support/DeskZen/pulls.jsonl`: one line per distraction turned back while Zen was on,
///   `{"t": <epoch ms>, "app": "Lumen", "what": "youtube.com"}`, appended by whichever app turned it back.
/// - Distributed notification `com.naman.zen.changed` whenever the state changes (no payload: re-read the file).
final class ZenState: ObservableObject {
    static let shared = ZenState()
    static let name = Notification.Name("com.naman.zen.changed")
    static let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("DeskZen", isDirectory: true)
    static let file = folder.appendingPathComponent("state.json")
    static let pullsFile = folder.appendingPathComponent("pulls.jsonl")
    /// The tabs kept while Zen is on, in the usual order.
    static let tabs: [NotchTab] = [.clock, .notes, .tasks, .code]

    struct Info: Equatable {
        var on = false
        var task = ""
        var since: Date?
        var until: Date?
    }

    @Published private(set) var on = false
    @Published private(set) var info = Info()
    private var bag = Set<AnyCancellable>()
    private var clock: Timer?

    private init() {
        apply(ZenState.read(ZenState.file))
        DistributedNotificationCenter.default().publisher(for: ZenState.name).receive(on: RunLoop.main).sink { [weak self] _ in
            self?.apply(ZenState.read(ZenState.file))
        }.store(in: &bag)
    }

    static func read(_ file: URL) -> Info {
        guard let data = try? Data(contentsOf: file), let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              obj["on"] as? Bool == true else { return Info() }
        func date(_ key: String) -> Date? { (obj[key] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) } }
        return Info(on: true, task: obj["task"] as? String ?? "", since: date("since"), until: date("until"))
    }

    /// What goes in the file for a state (the fields NotchPad does not own, `allow` and `music`, are left out).
    static func json(_ i: Info) -> [String: Any] {
        var o: [String: Any] = ["on": i.on, "since": Int((i.since ?? Date()).timeIntervalSince1970 * 1000)]
        if i.on, !i.task.isEmpty { o["task"] = i.task }
        if i.on, let until = i.until { o["until"] = Int(until.timeIntervalSince1970 * 1000) }
        return o
    }

    /// Turn Zen on for the whole desktop. `until` makes it a timed session that ends by itself.
    func start(task: String, until: Date? = nil) {
        publish(Info(on: true, task: task.trimmingCharacters(in: .whitespacesAndNewlines), since: Date(), until: until))
    }

    func stop() {
        guard on else { return }
        publish(Info())
    }

    private func publish(_ i: Info) {
        try? FileManager.default.createDirectory(at: ZenState.folder, withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: ZenState.json(i)) { try? data.write(to: ZenState.file, options: .atomic) }
        DistributedNotificationCenter.default().postNotificationName(ZenState.name, object: nil, userInfo: nil, deliverImmediately: true)
        apply(i)
    }

    private func apply(_ new: Info) {
        guard new != info else { return }
        let old = info
        info = new
        if on != new.on { on = new.on }
        clock?.invalidate()
        clock = nil
        if new.on, let until = new.until {
            // A timed session ends itself (Ledge does the same; whichever gets there first).
            let t = Timer(fire: until, interval: 0, repeats: false) { [weak self] _ in
                if let self, self.info.until == until { self.stop() }
            }
            RunLoop.main.add(t, forMode: .common)
            clock = t
        }
        if old.on, !new.on, let since = old.since {
            let line = ZenState.summary(task: old.task, seconds: Date().timeIntervalSince(since), pulls: ZenState.pulls(since: since, in: ZenState.pullsFile))
            if let line { NotchController.shared.peek(Peek(text: line, symbol: "leaf.fill", tint: .green, sound: "Glass", seconds: 8)) }
        }
    }

    /// How many distractions were turned back since a moment (lines of the shared log).
    static func pulls(since: Date, in file: URL) -> Int {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return 0 }
        let floor = since.timeIntervalSince1970 * 1000
        return text.split(separator: "\n").reduce(0) { n, line in
            guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any], let t = o["t"] as? Double, t >= floor else { return n }
            return n + 1
        }
    }

    /// The line shown when Zen ends; nothing for a session under a minute.
    static func summary(task: String, seconds: TimeInterval, pulls: Int) -> String? {
        guard seconds >= 60 else { return nil }
        var parts = ["Zen done: \(span(seconds))"]
        if !task.isEmpty { parts.append(task) }
        if pulls > 0 { parts.append(pulls == 1 ? "1 pull turned back" : "\(pulls) pulls turned back") }
        return parts.joined(separator: " · ")
    }

    /// "48 min", "1 h 05".
    static func span(_ seconds: TimeInterval) -> String {
        let m = Int(seconds / 60)
        return m < 60 ? "\(m) min" : String(format: "%d h %02d", m / 60, m % 60)
    }

    /// The Zen clock: time left in a timed session ("31:12"), else time in ("12m").
    static func clockText(_ i: Info, now: Date) -> String {
        if let until = i.until {
            let s = max(0, Int(until.timeIntervalSince(now).rounded(.up)))
            return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
        }
        let m = Int(now.timeIntervalSince(i.since ?? now) / 60)
        return m < 60 ? "\(m)m" : String(format: "%dh%02d", m / 60, m % 60)
    }

    /// `NotchPad --zen-test`: checks on a scratch folder; the real state file is never touched.
    static func selfTest() -> Never {
        var fails = 0
        func check(_ name: String, _ ok: Bool) { print(ok ? "ok   \(name)" : "FAIL \(name)"); if !ok { fails += 1 } }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("zen-test-\(UUID().uuidString.prefix(6))")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let f = dir.appendingPathComponent("state.json")
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        func write(_ i: Info) { try? JSONSerialization.data(withJSONObject: json(i)).write(to: f) }
        write(Info(on: true, task: "ACT prep", since: t0, until: t0.addingTimeInterval(1500)))
        let r = read(f)
        check("zen: a timed session round-trips (task, since, until)", r == Info(on: true, task: "ACT prep", since: t0, until: t0.addingTimeInterval(1500)))
        write(Info())
        check("zen: off reads as off", read(f) == Info())
        check("zen: a missing file is off", read(dir.appendingPathComponent("none.json")) == Info())
        try? #"{"on":true,"since":1800000000000,"task":"x","allow":["a.com"],"music":true}"#.write(to: f, atomically: true, encoding: .utf8)
        check("zen: Ledge's fields are tolerated", read(f).on && read(f).until == nil && read(f).task == "x")
        let p = dir.appendingPathComponent("pulls.jsonl")
        try? "{\"t\":1799999999000,\"app\":\"Lumen\",\"what\":\"old\"}\n{\"t\":1800000001000,\"app\":\"Lumen\",\"what\":\"youtube.com\"}\nnot json\n{\"t\":1800000002000,\"app\":\"Ledge\",\"what\":\"Netflix\"}\n".write(to: p, atomically: true, encoding: .utf8)
        check("zen: pulls are counted from the session's start only", pulls(since: t0, in: p) == 2)
        check("zen: the summary names the time, the task and the pulls", summary(task: "ACT prep", seconds: 48 * 60, pulls: 3) == "Zen done: 48 min · ACT prep · 3 pulls turned back")
        check("zen: no summary for a session under a minute", summary(task: "", seconds: 40, pulls: 0) == nil)
        check("zen: the clock counts down a timed session", clockText(Info(on: true, since: t0, until: t0.addingTimeInterval(1500)), now: t0.addingTimeInterval(60)) == "24:00")
        check("zen: the clock counts up an open one", clockText(Info(on: true, since: t0), now: t0.addingTimeInterval(12 * 60 + 5)) == "12m")
        check("side buttons: the open window has room for them", SideButtons.reach * 2 + 680 <= NotchController.windowWidth(open: 680))
        exit(fails == 0 ? 0 : 1)
    }
}

/// The Zen clock beside the notch and in the open panel's top strip.
struct ZenClock: View {
    @ObservedObject var zen = ZenState.shared
    var showTask = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            HStack(spacing: 4) {
                Image(systemName: "leaf.fill").foregroundStyle(.green)
                if showTask, !zen.info.task.isEmpty { Text(zen.info.task).lineLimit(1) }
                Text(ZenState.clockText(zen.info, now: ctx.date)).monospacedDigit()
                if showTask, zen.info.until != nil { Text("left") }
            }
        }
    }
}

/// The round buttons beside the open panel: apps (Ledge's launcher), focus, settings, sound.
struct SideButtons: View {
    /// How far a column reaches beyond the panel's edge (gap + button + gap).
    static let reach: CGFloat = 66
    let panelWidth: CGFloat
    @EnvironmentObject var state: NotchState
    @ObservedObject var zen = ZenState.shared
    @ViewState private var muted = SideButtons.isMuted()

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(spacing: 10) {
                RoundButton(icon: "square.grid.2x2", help: "All apps") { SideButtons.allApps() }
                RoundButton(icon: zen.on ? "leaf.fill" : "leaf", tint: zen.on ? .green : .white, help: zen.on ? "End Zen" : "Start Zen") {
                    if zen.on { ZenState.shared.stop() } else { ZenState.shared.start(task: PlanStore.shared.plan?.current(at: Calendar.current.component(.hour, from: Date()) * 60 + Calendar.current.component(.minute, from: Date()))?.title ?? "", until: nil) }
                }
                if SideButtons.otherNotchInstalled {
                    RoundButton(icon: "sparkles", help: "Ask OtherNotch") { SideButtons.callOtherNotch() }
                }
            }
            .frame(width: Self.reach)
            Spacer().frame(width: panelWidth)
            VStack(spacing: 10) {
                RoundButton(icon: "gearshape", help: "Settings") { SideButtons.settingsMenu() }
                RoundButton(icon: muted ? "speaker.slash" : "speaker.wave.2", help: muted ? "Unmute" : "Mute") {
                    SideButtons.setMuted(!muted)
                    muted = SideButtons.isMuted()
                }
            }
            .frame(width: Self.reach)
        }
        .padding(.top, 40)
        .onChange(of: state.isOpen) { _, open in if open { muted = SideButtons.isMuted() } }
    }

    static let otherNotchPath = "/Applications/another notch app.app"
    static var otherNotchInstalled: Bool { FileManager.default.fileExists(atPath: otherNotchPath) }

    /// Hand over to another notch app: close NotchPad and tap right Command, the key OtherNotch listens for. If NotchPad may
    /// not press keys (no Accessibility), or OtherNotch is not running, open the app instead.
    static func callOtherNotch() {
        NotchController.shared.close()
        let running = NSWorkspace.shared.runningApplications.contains { $0.bundleURL?.path == otherNotchPath }
        guard running, AXIsProcessTrusted() else {
            NSWorkspace.shared.open(URL(fileURLWithPath: otherNotchPath))
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            let source = CGEventSource(stateID: .hidSystemState)
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: source, virtualKey: 54, keyDown: down) // 54 = right Command
                e?.type = .flagsChanged
                e?.flags = down ? [.maskCommand, CGEventFlags(rawValue: 0x10)] : [] // 0x10: the right-hand Command
                e?.post(tap: .cghidEventTap)
                usleep(40_000)
            }
        }
    }

    /// Ledge's launcher when Ledge is running, else NotchPad's Home.
    static func allApps() {
        if NSWorkspace.shared.runningApplications.contains(where: { $0.bundleIdentifier == "com.naman.ledge" }) {
            NotchController.shared.close()
            DistributedNotificationCenter.default().postNotificationName(.init("com.naman.ledge.launcher"), object: nil, userInfo: nil, deliverImmediately: true)
        } else {
            NotchController.shared.state.tab = .home
        }
    }

    static func settingsMenu() {
        guard let menu = (NSApp.delegate as? AppDelegate)?.menu else { return }
        NotchController.shared.suppressAutoClose = true
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil) // returns when the menu closes
        NotchController.shared.suppressAutoClose = false
    }

    static func isMuted() -> Bool {
        NSAppleScript(source: "output muted of (get volume settings)")?.executeAndReturnError(nil).booleanValue ?? false
    }
    static func setMuted(_ on: Bool) {
        _ = NSAppleScript(source: "set volume output muted \(on)")?.executeAndReturnError(nil)
    }
}

private struct RoundButton: View {
    let icon: String
    var tint: Color = .white
    let help: String
    let action: () -> Void
    @ViewState private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 44, height: 44)
                .background(Circle().fill(Color.black))
                .overlay(Circle().strokeBorder(Color.white.opacity(hover ? 0.4 : 0.16), lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .scaleEffect(hover ? 1.06 : 1)
        .animation(.easeOut(duration: 0.12), value: hover)
        .onHover { hover = $0 }
        .help(help)
    }
}
