import AppKit
import EventKit
import SwiftUI

/// The day plan the Ledge dock makes each morning (its file, shared): shown here, and to-dos can be ticked here.
struct SharedPlan: Codable, Equatable {
    struct Block: Codable, Equatable, Identifiable {
        var id = ""
        var title = ""
        var start = 0
        var end = 0
        var kind = "focus"
        var links: [String] = []
    }
    struct Todo: Codable, Equatable, Identifiable {
        var id = ""
        var title = ""
        var done = false
        var from = "you"
    }
    struct Draft: Codable, Equatable {
        var id = ""
        var to = ""
        var subject = ""
        var body = ""
    }
    var day = ""
    var said = ""
    var note = ""
    var blocks: [Block] = []
    var todos: [Todo] = []
    var drafts: [Draft] = []
    var applied = false

    static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    static func clock(_ minutes: Int) -> String {
        let h = minutes / 60 % 24, m = minutes % 60
        return String(format: "%d:%02d %@", h % 12 == 0 ? 12 : h % 12, m, h < 12 ? "AM" : "PM")
    }

    func current(at minute: Int) -> Block? {
        blocks.first { $0.start <= minute && minute < $0.end } ?? blocks.first { $0.start > minute }
    }

    /// The block to announce at this minute: one that has just begun (within its first three minutes) and has not
    /// been announced yet. A block you are already well into (the app opened late) is not announced.
    func starting(at minute: Int, announced: String?) -> Block? {
        guard let b = blocks.first(where: { $0.start <= minute && minute < $0.end }), minute - b.start < 3, b.id != announced else { return nil }
        return b
    }
}

final class PlanStore: ObservableObject {
    static let shared = PlanStore()
    static let changed = Notification.Name("com.naman.plan.changed")
    static let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Ledge/plan.json")

    @Published var plan: SharedPlan?
    private let file: URL

    init(file: URL = PlanStore.file, watch: Bool = true) {
        self.file = file
        load()
        if watch {
            // The plan runs the day: each block is announced as it begins.
            Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in self?.announce() }
            DistributedNotificationCenter.default().addObserver(forName: PlanStore.changed, object: nil, queue: .main) { [weak self] note in
                if note.object as? String != "NotchPad" { self?.load() }
            }
        }
    }

    /// Today's plan only: yesterday's is not shown.
    func load(now: Date = Date()) {
        guard let data = try? Data(contentsOf: file), let p = try? JSONDecoder().decode(SharedPlan.self, from: data), p.day == SharedPlan.dayKey(now) else {
            plan = nil
            return
        }
        plan = p
    }

    private var announced: String?

    /// A glass message as a block begins: "Now: Kerr-Newman until 10:30 AM". Clicking it on a work block starts
    /// Zen for that block, until the block ends, and opens the block's pages; on any other block it opens the plan.
    private func announce(now: Date = Date()) {
        if plan?.day != SharedPlan.dayKey(now) { load(now: now) }
        let c = Calendar.current.dateComponents([.hour, .minute], from: now)
        let minute = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        guard let b = plan?.starting(at: minute, announced: announced) else { return }
        announced = b.id
        let focus = b.kind == "focus"
        let ends = Calendar.current.startOfDay(for: now).addingTimeInterval(TimeInterval(b.end * 60))
        NotchController.shared.peek(Peek(text: "Now: \(b.title) until \(SharedPlan.clock(b.end))" + (focus && !ZenState.shared.on ? "  ·  click for Zen" : ""),
                                         symbol: focus ? "leaf" : b.kind == "break" ? "cup.and.saucer" : "calendar", sound: "Tink", seconds: 12) {
            if focus, !ZenState.shared.on {
                ZenState.shared.start(task: b.title, until: ends)
                for link in b.links { if let u = PlanStore.address(link) { NSWorkspace.shared.open(u) } }
            } else {
                NotchController.shared.open(tab: .tasks, focus: false)
            }
        })
    }

    /// A block's link: an address as it is, anything else as a search (opens in the default browser, Lumen).
    static func address(_ t: String) -> URL? {
        let lower = t.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") { return URL(string: t) }
        if !t.contains(" "), t.range(of: "^[a-z0-9.-]+\\.[a-z]{2,}(/.*)?$", options: [.regularExpression, .caseInsensitive]) != nil { return URL(string: "https://" + t) }
        var c = URLComponents(string: "https://www.google.com/search")
        c?.queryItems = [URLQueryItem(name: "q", value: t)]
        return c?.url
    }

    func toggle(_ id: String) {
        guard var p = plan, let i = p.todos.firstIndex(where: { $0.id == id }) else { return }
        p.todos[i].done.toggle()
        plan = p
        guard let data = try? JSONEncoder().encode(p) else { return }
        try? data.write(to: file, options: .atomic)
        DistributedNotificationCenter.default().postNotificationName(PlanStore.changed, object: "NotchPad", userInfo: nil, deliverImmediately: true)
    }

    /// Ask the dock for its plan panel (to make the plan or change it).
    static func openPlanner() {
        NotchController.shared.close()
        DistributedNotificationCenter.default().postNotificationName(.init("com.naman.ledge.plan"), object: nil, userInfo: nil, deliverImmediately: true)
    }

    static func selfTest() -> Bool {
        var ok = true
        func check(_ name: String, _ pass: Bool) { print("\(pass ? "ok  " : "FAIL") \(name)"); if !pass { ok = false } }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("notchpad-plan-\(UUID().uuidString.prefix(8))")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let f = dir.appendingPathComponent("plan.json")
        let today = SharedPlan.dayKey(Date())
        // The dock's own JSON shape, with a field this app does not know.
        let json = #"{"day":"\#(today)","said":"x","note":"n","applied":true,"extra":1,"blocks":[{"id":"a","title":"Physics","start":540,"end":630,"kind":"focus","links":["x"]},{"id":"b","title":"Lunch","start":720,"end":765,"kind":"break","links":[]}],"todos":[{"id":"t1","title":"ISCO","done":false,"from":"you"}],"drafts":[]}"#
        try? Data(json.utf8).write(to: f)
        let s = PlanStore(file: f, watch: false)
        check("plan: the dock's file is read", s.plan?.blocks.count == 2 && s.plan?.todos.first?.title == "ISCO")
        check("plan: the block under way, else the next", s.plan?.current(at: 600)?.title == "Physics" && s.plan?.current(at: 700)?.title == "Lunch" && s.plan?.current(at: 900) == nil)
        s.toggle("t1")
        let again = PlanStore(file: f, watch: false)
        check("plan: ticking a to-do is saved and the rest is kept", again.plan?.todos.first?.done == true && again.plan?.blocks.count == 2 && again.plan?.applied == true)
        try? Data(json.replacingOccurrences(of: today, with: "2001-01-01").utf8).write(to: f)
        again.load()
        check("plan: another day's plan is not shown", again.plan == nil)
        check("plan: a block is announced once as it begins, not when joined late", s.plan?.starting(at: 540, announced: nil)?.title == "Physics" && s.plan?.starting(at: 542, announced: "a") == nil && s.plan?.starting(at: 560, announced: nil) == nil && s.plan?.starting(at: 300, announced: nil) == nil)
        check("plan: a block's link is an address or a search", PlanStore.address("arxiv.org/abs/1")?.absoluteString == "https://arxiv.org/abs/1" && PlanStore.address("kerr newman isco")?.host == "www.google.com")
        check("plan: times read as a clock", SharedPlan.clock(570) == "9:30 AM" && SharedPlan.clock(0) == "12:00 AM" && SharedPlan.clock(765) == "12:45 PM")
        check("pages: the clock is first; Focus and Calendar are gone", NotchTab.pages.first == .clock && !NotchTab.pages.contains(.timer) && !NotchTab.pages.contains(.calendar))
        check("pages: scrolling steps and stops at the ends", NotchTab.step(from: .clock, by: 1, in: NotchTab.pages) == .notes && NotchTab.step(from: .clock, by: -1, in: NotchTab.pages) == .clock && NotchTab.step(from: NotchTab.pages.last!, by: 1, in: NotchTab.pages) == NotchTab.pages.last!)
        check("scroll: a gesture is a page turn on the clock, or when clearly sideways", NotchController.scrollMode(onClock: true, x: 0, y: -8) == .page && NotchController.scrollMode(onClock: false, x: -12, y: 2) == .page && NotchController.scrollMode(onClock: false, x: 2, y: -12) == .pass && NotchController.scrollMode(onClock: false, x: 2, y: 1) == .undecided)
        check("window: only grows while open", NotchController.grown(CGSize(width: 1100, height: 700), toFit: CGSize(width: 400, height: 460)) == CGSize(width: 1100, height: 700) && NotchController.grown(CGSize(width: 400, height: 460), toFit: CGSize(width: 800, height: 400)) == CGSize(width: 800, height: 460))
        let st = NotchState()
        st.tab = .code
        st.codeExpanded = true
        check("claude page: opens at its full size, on a card of its own", st.openSize == st.codeFullSize && st.openSize.width > NotchState.normalSize.width && OpenContent.slot(.code) == .code && OpenContent.slot(.clock) == .clock && OpenContent.slot(.notes) == .page && OpenContent.slot(.tasks) == .page)
        check("clicks: the menu bar beside the notch is not part of the open notch; the card and side buttons are", {
            let open = NSRect(x: 380, y: 470, width: 680, height: 430), notch = NSRect(x: 620, y: 868, width: 200, height: 32)
            let at = { (x: CGFloat, y: CGFloat) in NotchController.openRegion(contains: NSPoint(x: x, y: y), open: open, notch: notch, reach: 66) }
            return at(720, 880) && !at(450, 880) && !at(1000, 890) && at(450, 700) && at(340, 800) && !at(200, 700) && !at(720, 400)
        }())
        check("other notch app: the cutout is its button, the ears beside it are ours", {
            let screen = NSRect(x: 0, y: 0, width: 1440, height: 900), notch = CGSize(width: 180, height: 32)
            let on = { (x: CGFloat, y: CGFloat) in NotchController.onCutout(NSPoint(x: x, y: y), screen: screen, notch: notch) }
            return on(720, 890) && on(640, 899) && !on(620, 890) && !on(830, 890) && !on(720, 850)
        }())
        check("other notch app: its open panel is told from its resting notch", NotchController.isOpenPanel(owner: "another notch app", layer: 26, width: 520, height: 180) && !NotchController.isOpenPanel(owner: "another notch app", layer: 26, width: 179, height: 34) && !NotchController.isOpenPanel(owner: "another notch app", layer: 0, width: 1100, height: 832) && !NotchController.isOpenPanel(owner: "Lumen", layer: 26, width: 520, height: 180))
        check("pages: the clock page is the small one", NotchState.clockSize.width < NotchState.normalSize.width / 2 && NotchState.clockSize.height < NotchState.normalSize.height * 0.6)
        return ok
    }
}

/// The clock page: the time, and the date in small words under it. Nothing else.
struct ClockPage: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            VStack(spacing: 2) {
                Text(ClockPage.time(ctx.date))
                    .font(.system(size: 62, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(LinearGradient(colors: [.white, .white.opacity(0.62)], startPoint: .top, endPoint: .bottom))
                    .shadow(color: .white.opacity(0.35), radius: 10)
                    .shadow(color: .black.opacity(0.25), radius: 1, y: 1)
                Text(ctx.date.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.7))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    static func time(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = (DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current) ?? "").contains("a") ? "h:mm" : "H:mm"
        return f.string(from: date)
    }
}

/// Tasks page: today's plan and calendar on the left, your task list on the right.
struct TodayView: View {
    @ObservedObject var plans = PlanStore.shared
    @ObservedObject var cal = CalendarStore.shared

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Card(title: "Today") {
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 7) {
                        if let plan = plans.plan { planRows(plan) } else { noPlan }
                    }
                }
            }
            .frame(width: 262)
            TasksView()
        }
        .onAppear {
            plans.load()
            cal.requestAccess()
        }
    }

    private var noPlan: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("No plan for today yet.").font(.system(size: 12.5)).foregroundStyle(.secondary)
            PillButton(title: "Plan my day", icon: "list.bullet.clipboard", prominent: true) { PlanStore.openPlanner() }
            let today = cal.upcoming.filter { Calendar.current.isDateInToday($0.startDate) }
            if !today.isEmpty {
                Text("ON THE CALENDAR").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).padding(.top, 6)
                ForEach(today, id: \.eventIdentifier) { e in
                    row(title: e.title ?? "", time: e.isAllDay ? "All day" : e.startDate.formatted(date: .omitted, time: .shortened), tint: Color(nsColor: e.calendar?.color ?? .systemBlue), live: false, past: false)
                }
            }
        }
    }

    @ViewBuilder private func planRows(_ plan: SharedPlan) -> some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            let now = Calendar.current.component(.hour, from: ctx.date) * 60 + Calendar.current.component(.minute, from: ctx.date)
            VStack(alignment: .leading, spacing: 7) {
                ForEach(plan.blocks) { b in
                    row(title: b.title, time: "\(SharedPlan.clock(b.start)) \u{2013} \(SharedPlan.clock(b.end))",
                        tint: b.kind == "break" ? .green : b.kind == "fixed" ? .blue : .white, live: b.start <= now && now < b.end, past: b.end <= now)
                }
                if !plan.todos.isEmpty {
                    Text("TO DO").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).padding(.top, 6)
                    ForEach(plan.todos) { t in
                        Button { plans.toggle(t.id) } label: {
                            HStack(alignment: .top, spacing: 7) {
                                Image(systemName: t.done ? "checkmark.circle.fill" : "circle").font(.system(size: 13)).foregroundStyle(t.done ? Color.green : Color.white.opacity(0.6))
                                Text(t.title).font(.system(size: 12)).strikethrough(t.done).foregroundStyle(t.done ? Color.white.opacity(0.45) : .white)
                                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                PillButton(title: "Change the plan", icon: "arrow.triangle.2.circlepath") { PlanStore.openPlanner() }.padding(.top, 6)
            }
        }
    }

    private func row(title: String, time: String, tint: Color, live: Bool, past: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            RoundedRectangle(cornerRadius: 1.5).fill(tint.opacity(0.75)).frame(width: 3)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(2)
                Text(time).font(.system(size: 10.5)).monospacedDigit().foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(live ? 0.16 : 0.05)))
        .opacity(past ? 0.45 : 1)
    }
}

/// Liquid Glass behind the open panel (the system material where there is one).
struct GlassCard: ViewModifier {
    let radius: CGFloat
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if #available(macOS 26.0, *) {
            // Dark enough behind the words that grey labels and placeholders stay readable over a bright window.
            content.background(shape.fill(Color.black.opacity(0.22))).glassEffect(.regular.tint(Color.black.opacity(0.5)), in: shape)
        } else {
            content.background(.ultraThinMaterial, in: shape)
        }
    }
}

/// The row of pages: small round glass buttons; the one you are on carries its name.
struct PageBar: View {
    @EnvironmentObject var state: NotchState
    @ObservedObject var zen = ZenState.shared
    var dotsOnly = false

    var body: some View {
        HStack(spacing: dotsOnly ? 6 : 4) {
            ForEach(zen.on ? ZenState.tabs : NotchTab.pages) { tab in
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { state.tab = tab }
                } label: {
                    if dotsOnly {
                        Circle().fill(Color.white.opacity(state.tab == tab ? 0.9 : 0.3)).frame(width: 5, height: 5).padding(3).contentShape(Rectangle())
                    } else {
                        HStack(spacing: 5) {
                            Image(systemName: tab.icon)
                            if state.tab == tab { Text(tab.title).lineLimit(1).fixedSize() }
                        }
                        .font(.system(size: 11.5, weight: .medium))
                        .padding(.horizontal, state.tab == tab ? 11 : 8).padding(.vertical, 6)
                        .background(Capsule().fill(Color.white.opacity(state.tab == tab ? 0.2 : 0.07)))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(state.tab == tab ? 0.28 : 0.1), lineWidth: 0.5))
                        .foregroundStyle(state.tab == tab ? Color.white : Color.white.opacity(0.65))
                        .contentShape(Capsule())
                    }
                }
                .buttonStyle(.plain)
                .help(tab.title)
            }
        }
    }
}

/// `NotchPad --page-shot <out.png> <page>`: a picture of one open page (the glass itself is not drawn offscreen).
enum PageShot {
    static func run(_ args: [String]) -> Never {
        _ = NSApplication.shared
        let state = NotchState()
        state.tab = NotchTab(rawValue: args.count > 1 ? args[1] : "clock") ?? .clock
        state.isOpen = true
        let size = CGSize(width: state.openSize.width, height: state.openSize.height - state.notchSize.height - NotchState.cardGap)
        let view = OpenContent().environmentObject(state)
            .frame(width: size.width, height: size.height, alignment: .top)
            .padding(20).background(Color(red: 0.16, green: 0.24, blue: 0.36))
            .environment(\.colorScheme, .dark).tint(accent)
        let host = NSHostingView(rootView: view)
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: size.width + 40, height: size.height + 40), styleMask: .borderless, backing: .buffered, defer: false)
        w.contentView = host
        host.layoutSubtreeIfNeeded()
        // `live` as a third word: put the window on screen for a moment and photograph it there, so the glass is the
        // real thing (it is not drawn offscreen).
        if args.count > 2, args[2] == "live" {
            w.isOpaque = false
            w.backgroundColor = .clear
            w.level = .floating
            if let f = NSScreen.main?.visibleFrame { w.setFrameOrigin(NSPoint(x: f.midX - w.frame.width / 2, y: f.maxY - w.frame.height - 60)) }
            w.orderFrontRegardless()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                p.arguments = ["-x", "-o", "-l", "\(w.windowNumber)", args[0]]
                try? p.run()
                p.waitUntilExit()
                exit(0)
            }
            RunLoop.main.run(until: Date().addingTimeInterval(10))
            exit(1)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[0]))
            }
            exit(0)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(10))
        exit(1)
    }
}
