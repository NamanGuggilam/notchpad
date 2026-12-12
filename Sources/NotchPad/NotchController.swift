import AppKit
import Combine
import SwiftUI

enum NotchTab: String, CaseIterable, Identifiable {
    case clock, home, calendar, notes, tasks, code, clipboard, timer, shelf
    var id: String { rawValue }

    /// The pages you scroll through, in order. The clock is where the notch opens. (Focus and Calendar are no
    /// longer pages: today's calendar and plan are on Tasks.)
    static let pages: [NotchTab] = [.clock, .notes, .tasks, .code, .home, .shelf, .clipboard]

    /// The page `by` steps along; stays put at either end.
    static func step(from tab: NotchTab, by: Int, in pages: [NotchTab]) -> NotchTab {
        guard let i = pages.firstIndex(of: tab) else { return pages.first ?? tab }
        return pages[min(max(i + by, 0), pages.count - 1)]
    }

    var title: String {
        switch self {
        case .clock: "Clock"
        case .home: "Ask"
        case .calendar: "Calendar"
        case .notes: "Notes"
        case .tasks: "Tasks"
        case .code: "Claude"
        case .clipboard: "Clipboard"
        case .timer: "Focus"
        case .shelf: "Shelf"
        }
    }

    var icon: String {
        switch self {
        case .clock: "clock"
        case .home: "sparkles"
        case .calendar: "calendar"
        case .notes: "note.text"
        case .tasks: "checklist"
        case .code: "terminal"
        case .clipboard: "doc.on.clipboard"
        case .timer: "timer"
        case .shelf: "tray"
        }
    }
}

/// UI state shared between the panel controller and SwiftUI.
final class NotchState: ObservableObject {
    @Published var isOpen = false
    @Published var tab: NotchTab = .clock
    @Published var pinned = false
    @Published var peek: Peek?
    /// Another notch app (another notch app) has the notch right now: the pointer is on the notch itself, or its panel
    /// is out. NotchPad's closed shape fades away so that app's own animation is seen whole.
    @Published var yielding = false
    /// The pointer is coming up to the notch: the open view is built now (unseen), so opening does not have to
    /// build it and animate in the same instant.
    @Published var warm = false
    @Published var notchSize = CGSize(width: 200, height: 32)
    /// Current size of the closed shape (grows with the "ears"); drives the hover hit-area.
    @Published var closedSize = CGSize(width: 200, height: 32)
    /// A file drag (from Finder etc.) is in progress; the open panel shows drop zones.
    @Published var fileDragActive = false
    /// Bumped to ask Home to focus the Ask bar (⌥⌘N).
    @Published var askFocusRequest = 0

    /// Claude tab uses a big panel (toggle in its toolbar).
    /// The Claude page always grows to its big size by itself (the button to shrink it is gone).
    @Published var codeExpanded = true
    @Published var screenSize = CGSize(width: 1440, height: 900)

    static let normalSize = CGSize(width: 680, height: 430)
    /// The clock page: small, just the time and the date.
    static let clockSize = CGSize(width: 300, height: 218)
    /// The glass card starts this far under the notch's own height.
    static let cardGap: CGFloat = 8
    /// The row of floating buttons under the notch, and the gap between it and the page's card.
    static let barHeight: CGFloat = 34
    static let barGap: CGFloat = 8
    static var barSpace: CGFloat { barHeight + barGap }

    /// Size of the open panel for the current tab; it grows evenly around the notch.
    var openSize: CGSize { size(for: tab, expanded: codeExpanded) }

    /// The Claude page arrives at the same size as the other pages and then grows to its big size by itself, so
    /// turning to it is the same small step as any other page turn. False while it is still the ordinary size.
    @Published var codeGrown = false
    /// The Claude page at the size it grows to.
    var codeFullSize: CGSize { size(for: .code, expanded: codeExpanded) }

    func size(for tab: NotchTab, expanded: Bool) -> CGSize {
        if tab == .clock { return Self.clockSize }
        guard tab == .code, expanded else { return Self.normalSize }
        return CGSize(width: min(1100, screenSize.width - 60), height: min(700, screenSize.height - 40))
    }
}

/// A short message that drops out of the closed notch. Hovering it opens the notch and runs `action`.
struct Peek: Equatable {
    let id = UUID()
    var text: String
    var symbol: String? = nil
    var image: NSImage? = nil
    var tint: Color = .white
    var sound: String? = nil
    var seconds: Double = 5
    var action: (() -> Void)? = nil

    static func == (a: Peek, b: Peek) -> Bool { a.id == b.id }
}

/// Owns the borderless panel that sits over the notch and decides when it opens/closes.
final class NotchKeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class NotchController {
    static let shared = NotchController()

    let state = NotchState()
    private var panel: NotchKeyPanel!
    private var monitors: [Any] = []
    private var closeWork: DispatchWorkItem?
    /// How long the Claude page rests at the ordinary size before it grows.
    static let growDelay = 0.38
    private var peekWork: DispatchWorkItem?
    /// Hover-close only applies once the pointer has actually been inside the open panel
    /// (so ⌥⌘N or a notification can open it without it snapping shut).
    private var hoverArmed = false
    /// After closing, hover-open waits until the pointer has left the notch once (no close→reopen flicker).
    private var reopenArmed = true
    private var closedAt = Date.distantPast
    private var pointerTimer: Timer?
    private var lastPointer = NSPoint(x: -1, y: -1)
    private let dragPasteboard = NSPasteboard(name: .drag)
    private lazy var lastDragCount = dragPasteboard.changeCount
    private var dragging = false

    /// A new drag writes the drag pasteboard while the mouse is held; that's our cue that files are in
    /// flight, so hovering the notch opens it with drop zones (the hover-close already waits for mouse-up).
    private func trackFileDrag() {
        let held = NSEvent.pressedMouseButtons & 1 != 0
        if held {
            if !dragging, dragPasteboard.changeCount != lastDragCount {
                lastDragCount = dragPasteboard.changeCount
                dragging = true
            }
        } else {
            dragging = false
            lastDragCount = dragPasteboard.changeCount
        }
        let fileDrag = dragging && DropReader.canRead(dragPasteboard)
        if fileDrag != state.fileDragActive {
            withAnimation(.easeOut(duration: 0.15)) { state.fileDragActive = fileDrag }
        }
    }
    /// Set while a system sheet (folder picker) is up so hover-out doesn't close us.
    var suppressAutoClose = false

    private var cancellables = Set<AnyCancellable>()

    /// The window hugs the open panel (plus room for its shadow) so it never blocks clicks elsewhere.
    private func windowSize(for open: CGSize) -> CGSize {
        CGSize(width: Self.windowWidth(open: open.width), height: max(460, open.height + 40))
    }
    /// The biggest any page gets. The window is always this size, so it is never resized while a page is turning
    /// (resizing it was one of the hitches); the pointer decides where it takes clicks (see `mouseMoved`).
    private var largestOpenSize: CGSize {
        let code = state.codeFullSize
        return CGSize(width: max(code.width, NotchState.normalSize.width), height: max(code.height, NotchState.normalSize.height))
    }
    /// The window size that fits both what it is now and what is needed: never smaller in either direction.
    static func grown(_ now: CGSize, toFit target: CGSize) -> CGSize {
        CGSize(width: max(now.width, target.width), height: max(now.height, target.height))
    }
    /// Room for the panel, the round buttons on both sides, and the shadow.
    static func windowWidth(open: CGFloat) -> CGFloat { open + SideButtons.reach * 2 + 40 }

    func start() {
        panel = NotchKeyPanel(contentRect: .zero,
                              styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .mainMenu + 3
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.isMovable = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false

        let host = NSHostingView(rootView: RootView().environmentObject(state))
        host.frame = NSRect(origin: .zero, size: windowSize(for: largestOpenSize))
        panel.contentView = host

        layout()
        panel.orderFrontRegardless()

        // Switching to/from the big Claude panel: grow the window first, shrink it after the animation,
        // and don't hover-close just because the panel moved out from under the pointer.
        // @Published emits in willSet, so resize on the next turn of the run loop: resizing synchronously
        // makes SwiftUI redraw with the old value and then miss the change until the panel reopens.
        state.$tab.combineLatest(state.$codeExpanded, state.$codeGrown).dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _, _, _ in
                guard let self else { return }
                self.hoverArmed = false
                // While open the window only ever grows: shrinking it under a page that is on screen moved the
                // card off-centre for a moment (or left it there). It goes back to size after the notch closes.
                let target = self.windowSize(for: self.largestOpenSize)
                let now = self.panel.frame.size
                let grown = Self.grown(now, toFit: target)
                if grown != now { self.layout(windowSize: grown) }
                else if !self.state.isOpen { self.layout() }
            }
            .store(in: &cancellables)

        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in self?.layout() }

        // Poll the pointer instead of relying on mouse-moved events, which don't reliably arrive over the
        // menu bar / notch area. Only does work when the pointer actually moved.
        pointerTimer = Timer.scheduledTimer(withTimeInterval: 1 / 30, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.trackFileDrag()
            self.yieldToOtherNotchApp()
            let p = NSEvent.mouseLocation
            self.syncClickThrough(p)
            let warm = !self.state.isOpen && self.closedHotRect(for: p).insetBy(dx: -90, dy: -70).contains(p)
            if self.state.warm != warm { self.state.warm = warm }
            if p != self.lastPointer {
                self.lastPointer = p
                self.mouseMoved()
            }
        }
        if let l = NSEvent.addLocalMonitorForEvents(matching: [.keyDown], handler: { [weak self] e in
            if let self, self.handleShortcut(e) { return nil }
            return e
        }) {
            monitors.append(l)
        }
        if let l = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel], handler: { [weak self] e in
            if let self, self.handleScroll(e) { return nil }
            return e
        }) {
            monitors.append(l)
        }
    }

    /// What one scroll gesture is: not yet known, a page turn (ours), or the page's own scrolling (passed on).
    enum ScrollMode { case undecided, page, pass }
    private var scrollMode = ScrollMode.undecided
    private var scrollX: CGFloat = 0
    private var scrollY: CGFloat = 0
    private var scrollTurned = false
    private var wheelLockedUntil = Date.distantPast

    /// Is this gesture a page turn? Decided once, from its first few points of travel: always on the clock page,
    /// elsewhere only when it is clearly sideways (so lists and the terminal still scroll up and down).
    static func scrollMode(onClock: Bool, x: CGFloat, y: CGFloat) -> ScrollMode {
        guard abs(x) + abs(y) >= 6 else { return .undecided }
        if onClock { return .page }
        return abs(x) > abs(y) * 1.5 ? .page : .pass
    }

    /// Scrolling moves between pages, one page per gesture. A gesture keeps the meaning it started with, and the
    /// glide after the fingers lift (momentum) never turns another page.
    private func handleScroll(_ e: NSEvent) -> Bool {
        guard e.window === panel, state.isOpen else { return false }
        let pages = ZenState.shared.on ? ZenState.tabs : NotchTab.pages
        func turn(_ by: Int) {
            let next = NotchTab.step(from: state.tab, by: by, in: pages)
            if next != state.tab { withAnimation(.easeInOut(duration: 0.15)) { state.tab = next } }
        }
        // A mouse wheel: no gesture phases, one page per notch with a short rest.
        if e.phase.isEmpty && e.momentumPhase.isEmpty {
            let sideways = abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY) * 1.5
            guard state.tab == .clock || sideways else { return false }
            let d = sideways ? -e.scrollingDeltaX : -e.scrollingDeltaY
            if d != 0, Date() > wheelLockedUntil {
                wheelLockedUntil = Date().addingTimeInterval(0.35)
                turn(d > 0 ? 1 : -1)
            }
            return true
        }
        // The glide after a gesture belongs to that gesture.
        if !e.momentumPhase.isEmpty { return scrollMode != .pass }
        if e.phase.contains(.began) || e.phase.contains(.mayBegin) {
            scrollMode = .undecided
            scrollX = 0
            scrollY = 0
            scrollTurned = false
        }
        scrollX += e.scrollingDeltaX
        scrollY += e.scrollingDeltaY
        if scrollMode == .undecided { scrollMode = Self.scrollMode(onClock: state.tab == .clock, x: scrollX, y: scrollY) }
        guard scrollMode != .pass else { return false }
        if scrollMode == .page, !scrollTurned {
            // Swipe left or scroll down = next page.
            let travel = abs(scrollX) > abs(scrollY) ? -scrollX : -scrollY
            if abs(travel) >= 30 {
                scrollTurned = true
                turn(travel > 0 ? 1 : -1)
            }
        }
        return true
    }

    /// Panel-level shortcuts, handled before the terminal or text fields can swallow them.
    private func handleShortcut(_ e: NSEvent) -> Bool {
        let mods = e.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = e.charactersIgnoringModifiers?.lowercased()
        if Self.sendEditCommand(mods: mods, key: key) { return true }
        // Only keys typed into the notch itself; popped-out chat windows keep all their keys.
        guard e.window === panel else { return false }
        if e.keyCode == 53, mods.isEmpty, state.tab != .code { // Esc closes (except in the terminal)
            close()
            return true
        }
        guard state.isOpen else { return false }
        // ⌘← / ⌘→: previous / next chat (arrow keys have no useful characters, so match key codes).
        if mods == [.command], state.tab == .code, e.keyCode == 123 || e.keyCode == 124 {
            TerminalHost.shared.selectNeighbor(e.keyCode == 123 ? -1 : 1)
            return true
        }
        // ⌘1…⌘8: jump to a tab.
        if mods == [.command], let k = key, let n = Int(k), (1...NotchTab.pages.count).contains(n) {
            state.tab = NotchTab.pages[n - 1]
            return true
        }
        switch (mods, key) {
        case ([.command], "t"): // ⌘T: new Claude chat (from any tab)
            state.tab = .code
            TerminalHost.shared.add()
            return true
        case ([.command], "w"): // ⌘W: close the current chat
            guard state.tab == .code, let id = TerminalHost.shared.selectedID else { return false }
            TerminalHost.shared.close(id)
            return true
        case ([.command, .shift], "]"), ([.command, .shift], "}"): // ⌘⇧]: next chat
            guard state.tab == .code else { return false }
            TerminalHost.shared.selectNeighbor(1)
            return true
        case ([.command, .shift], "["), ([.command, .shift], "{"): // ⌘⇧[: previous chat
            guard state.tab == .code else { return false }
            TerminalHost.shared.selectNeighbor(-1)
            return true
        default:
            return false
        }
    }

    /// Menu-bar-only apps have no Edit menu, so ⌘C/⌘V/⌘X/⌘A/⌘Z never reach text fields or the terminal.
    /// Route them to whatever has focus ourselves (in the notch and in popped-out chat windows).
    static func sendEditCommand(mods: NSEvent.ModifierFlags, key: String?) -> Bool {
        let action: Selector? = switch (mods, key) {
        case ([.command], "v"): #selector(NSText.paste(_:))
        case ([.command], "c"): #selector(NSText.copy(_:))
        case ([.command], "x"): #selector(NSText.cut(_:))
        case ([.command], "a"): #selector(NSText.selectAll(_:))
        case ([.command], "z"): Selector(("undo:"))
        case ([.command, .shift], "z"): Selector(("redo:"))
        default: nil
        }
        guard let action else { return false }
        return NSApp.sendAction(action, to: nil, from: nil)
    }

    /// The screen with a notch, else the main screen (then we draw a fake pill).
    private var screen: NSScreen {
        NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main ?? NSScreen.screens[0]
    }

    private func layout(windowSize forced: CGSize? = nil) {
        let s = screen
        let f = s.frame
        state.screenSize = f.size
        if s.safeAreaInsets.top > 0,
           let left = s.auxiliaryTopLeftArea, let right = s.auxiliaryTopRightArea {
            state.notchSize = CGSize(width: f.width - left.width - right.width, height: s.safeAreaInsets.top)
        } else {
            state.notchSize = CGSize(width: 190, height: 26)
        }
        let windowSize = forced ?? self.windowSize(for: largestOpenSize)
        panel.setFrame(NSRect(x: f.midX - windowSize.width / 2, y: f.maxY - windowSize.height,
                              width: windowSize.width, height: windowSize.height), display: true)
    }

    /// Screen-space rect of the visible black shape.
    private func shapeRect(open: Bool) -> NSRect {
        let f = screen.frame
        let size: CGSize
        if open {
            size = state.openSize
        } else {
            // Exactly what's drawn (the day-progress outline), so the pointer next to it doesn't open it.
            size = CGSize(width: max(state.closedSize.width, state.notchSize.width),
                          height: max(state.closedSize.height, state.notchSize.height))
        }
        return NSRect(x: f.midX - size.width / 2, y: f.maxY - size.height, width: size.width, height: size.height)
    }

    /// Hover target for the closed notch: only the drawn shape. NSRect.contains excludes the top edge, but a
    /// fast flick parks the pointer exactly on the screen's top row, so reach a few points above it (off-screen).
    private func closedHotRect(for p: NSPoint) -> NSRect {
        var r = shapeRect(open: false)
        r.size.height += 4
        return r
    }

    /// Another notch app's panel (another notch app: you tap the notch and its panel drops out) is showing right now.
    private(set) var otherPanelShowing = false
    private var otherAppRunning = false

    /// Is the pointer on the camera cutout itself (not the ears beside it)?
    static func onCutout(_ p: NSPoint, screen: NSRect, notch: CGSize) -> Bool {
        abs(p.x - screen.midX) <= notch.width / 2 && p.y >= screen.maxY - notch.height - 2
    }
    private var otherTick = 0

    /// A window from another notch app counts as its open panel when it floats above ordinary windows and is
    /// bigger than a resting notch (OtherNotch's resting window is 179 x 34).
    static func isOpenPanel(owner: String, layer: Int, width: CGFloat, height: CGFloat) -> Bool {
        owner.contains("OtherNotch") && layer >= 20 && (height > 60 || width > 420)
    }

    /// Step aside for it: while its panel is showing, NotchPad closes and does not open on hover, so the two are
    /// never on top of each other. Looked at five times a second, and only while it could matter.
    private func yieldToOtherNotchApp() {
        otherTick += 1
        // Is the other app running at all? Looked up every couple of seconds.
        if otherTick % 60 == 1 {
            otherAppRunning = NSWorkspace.shared.runningApplications.contains { $0.bundleURL?.path == SideButtons.otherNotchPath }
        }
        // The notch itself (the camera cutout) is the other app's button; the ears beside it are NotchPad's.
        let onNotch = otherAppRunning && !state.isOpen && Self.onCutout(NSEvent.mouseLocation, screen: screen.frame, notch: state.notchSize)
        let yielding = !state.isOpen && (onNotch || otherPanelShowing)
        if state.yielding != yielding { state.yielding = yielding }
        guard otherTick % 3 == 0 else { return }
        let near = state.isOpen || otherPanelShowing || closedHotRect(for: lastPointer).insetBy(dx: -40, dy: -40).contains(NSEvent.mouseLocation)
        guard near else { return }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        otherPanelShowing = list.contains { w in
            let b = w[kCGWindowBounds as String] as? [String: Any] ?? [:]
            return Self.isOpenPanel(owner: w[kCGWindowOwnerName as String] as? String ?? "", layer: w[kCGWindowLayer as String] as? Int ?? 0,
                                    width: (b["Width"] as? NSNumber).map { CGFloat($0.doubleValue) } ?? 0, height: (b["Height"] as? NSNumber).map { CGFloat($0.doubleValue) } ?? 0)
        }
        if otherPanelShowing, state.isOpen, !state.pinned { close() }
    }

    /// Is the pointer on the open notch: the notch itself, the floating buttons, the page's card or the round side
    /// buttons? The menu bar on either side of the notch is not part of it, so its icons stay clickable.
    private func openRegionContains(_ p: NSPoint) -> Bool {
        Self.openRegion(contains: p, open: shapeRect(open: true), notch: shapeRect(open: false), reach: SideButtons.reach)
    }

    static func openRegion(contains p: NSPoint, open: NSRect, notch: NSRect, reach: CGFloat) -> Bool {
        // The menu bar's strip (level with the notch): only the notch's own shape counts.
        if p.y >= notch.minY { return p.x >= notch.minX - 4 && p.x <= notch.maxX + 4 && p.y <= notch.maxY + 4 }
        return open.insetBy(dx: -12 - reach, dy: -12).contains(p)
    }

    /// The window is as big as the biggest page, so it takes clicks only while the pointer is on the open notch;
    /// everywhere else they go to whatever is underneath. Kept in step on every tick, moved or not.
    private func syncClickThrough(_ p: NSPoint) {
        guard state.isOpen else {
            if !panel.ignoresMouseEvents { panel.ignoresMouseEvents = true }
            return
        }
        guard NSEvent.pressedMouseButtons == 0 else { return } // not in the middle of a click or a drag
        let inside = openRegionContains(p)
        if panel.ignoresMouseEvents == inside { panel.ignoresMouseEvents = !inside }
    }

    private func mouseMoved() {
        let p = NSEvent.mouseLocation
        if state.isOpen {
            let inside = openRegionContains(p)
            syncClickThrough(p)
            if inside {
                hoverArmed = true
                closeWork?.cancel()
                closeWork = nil
            } else if hoverArmed && !state.pinned && !suppressAutoClose && closeWork == nil
                        && NSEvent.pressedMouseButtons == 0 {
                let work = DispatchWorkItem { [weak self] in self?.close() }
                closeWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: work)
            }
        } else if !closedHotRect(for: p).contains(p) {
            reopenArmed = true
        } else if otherAppRunning, Self.onCutout(p, screen: screen.frame, notch: state.notchSize) {
            // The cutout is the other notch app's: NotchPad opens from the ears beside it.
            reopenArmed = true
        } else if !otherPanelShowing, reopenArmed || Date().timeIntervalSince(closedAt) > 0.6 {
            // Re-arms once the pointer leaves the notch, or if you keep moving on it a moment after it closed.
            open(tab: nil, focus: false)
            hoverArmed = true
        }
    }

    func open(tab: NotchTab?, focus: Bool) {
        if let tab { state.tab = tab }
        // Left alone for a minute, the notch opens on the clock again (unless a chat is waiting on you).
        else if !focus, Date().timeIntervalSince(closedAt) > 60, TerminalHost.shared.summary.needsYou == 0 { state.tab = .clock }
        peekWork?.cancel()
        let action = state.peek?.action
        state.peek = nil
        hoverArmed = false
        // Opening straight onto the Claude page: it is already big (the growing is only for turning to it).
        let fit = Self.grown(panel.frame.size, toFit: windowSize(for: largestOpenSize))
        if fit != panel.frame.size { layout(windowSize: fit) }
        withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) { state.isOpen = true }
        // Opened by a key or a link with the pointer elsewhere: the window must not swallow clicks out there.
        panel.ignoresMouseEvents = focus ? false : !openRegionContains(NSEvent.mouseLocation)
        if focus { panel.makeKey() }
        action?()
    }

    func close() {
        closeWork?.cancel()
        closeWork = nil
        guard state.isOpen else { return }
        reopenArmed = false
        closedAt = Date()
        withAnimation(.spring(response: 0.32, dampingFraction: 1)) { state.isOpen = false }
        panel.ignoresMouseEvents = true
        // Back to the size of the page it will open on, once the closing animation is over.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, !self.state.isOpen else { return }
            self.layout()
        }
        if panel.isKeyWindow {
            panel.resignKey()
            // Hand keyboard focus back to whatever app was in front.
            NSWorkspace.shared.frontmostApplication?.activate()
        }
    }

    func toggleFromHotKey() {
        if state.isOpen {
            close()
        } else {
            open(tab: nil, focus: true)
            if state.tab == .home { state.askFocusRequest += 1 }
        }
    }

    /// Briefly drop a message out of the closed notch (reminders, timer done, Claude status, track changes).
    func peek(_ message: String, seconds: Double = 5) {
        peek(Peek(text: message, sound: "Glass", seconds: seconds))
    }

    func peek(_ p: Peek) {
        guard !state.isOpen else { return }
        peekWork?.cancel()
        withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) { state.peek = p }
        if let sound = p.sound { NSSound(named: sound)?.play() }
        let work = DispatchWorkItem { [weak self] in
            withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) { self?.state.peek = nil }
        }
        peekWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + p.seconds, execute: work)
    }

    /// Used by views that pop a system panel (NSOpenPanel) so we stay open while it's up.
    func withAutoCloseSuppressed(_ body: (@escaping () -> Void) -> Void) {
        suppressAutoClose = true
        body { [weak self] in
            self?.suppressAutoClose = false
            self?.panel.makeKey()
        }
    }
}
