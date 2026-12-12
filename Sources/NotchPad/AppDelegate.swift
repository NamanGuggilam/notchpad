import AppKit
import SwiftUI
import Carbon
import ServiceManagement
import UserNotifications
import Combine

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    private var zenWatch: AnyCancellable?
    private var statusItem: NSStatusItem?
    /// The status item's menu, also shown by the gear button beside the open notch.
    private(set) var menu: NSMenu?
    private var hotKeyRef: EventHotKeyRef?

    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }

        TerminalHost.shared.restore()
        NotchController.shared.start()
        // Zen (flipped from the Ledge dock): go to the Focus tab when it turns on.
        zenWatch = ZenState.shared.$on.dropFirst().removeDuplicates().sink { on in
            if on, !ZenState.tabs.contains(NotchController.shared.state.tab) { NotchController.shared.state.tab = .tasks }
        }
        if ZenState.shared.on, !ZenState.tabs.contains(NotchController.shared.state.tab) { NotchController.shared.state.tab = .tasks }
        TasksStore.shared.startReminderLoop()
        ClipboardStore.shared.start()
        NowPlaying.shared.start()
        AudioLevels.shared.follow(NowPlaying.shared)
        setUpStatusItem()
        registerHotKey()
    }

    /// notchpad://open/<tab>, notchpad://close (handy from Raycast/Shortcuts).
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "notchpad" {
            if url.host == "close" {
                NotchController.shared.close()
            } else if url.host == "task" || url.host == "note" { // notchpad://task?title=... , notchpad://note?text=... (the desk tool)
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let text = (items.first { ["title", "text"].contains($0.name) }?.value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                if url.host == "task" {
                    TasksStore.shared.add(String(text.prefix(300)), remind: false)
                    NotchController.shared.peek(Peek(text: "Task added: " + String(text.prefix(50)), symbol: "checklist", seconds: 3))
                } else {
                    _ = NotesStore.shared.save(id: nil, text: String(text.prefix(20_000)))
                    NotchController.shared.peek(Peek(text: "Note saved", symbol: "note.text", seconds: 3))
                }
            } else if url.host == "ask" { // notchpad://ask?q=...
                NotchController.shared.open(tab: .home, focus: true)
                let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value
                if let q { AskStore.shared.ask(q) }
            } else if url.host == "claude", url.lastPathComponent == "popout" { // notchpad://claude/popout
                let host = TerminalHost.shared
                if let s = host.selected { host.popOut(s) } else { host.popOut(host.add()) }
            } else if url.host == "claude", url.lastPathComponent == "toggle-size" { // notchpad://claude/toggle-size
                NotchController.shared.open(tab: .code, focus: true)
                let state = NotchController.shared.state
                withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) { state.codeExpanded.toggle() }
            } else if url.host == "claude" { // notchpad://claude/start
                NotchController.shared.open(tab: .code, focus: true)
                TerminalHost.shared.add()
            } else {
                NotchController.shared.open(tab: NotchTab(rawValue: url.lastPathComponent), focus: true)
            }
        }
    }

    // Show banners even though we're the "active" app.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .list])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        DispatchQueue.main.async { NotchController.shared.open(tab: .tasks, focus: true) }
        completionHandler()
    }

    // MARK: Menu bar item (quit, launch at login)

    private func setUpStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "rectangle.topthird.inset.filled", accessibilityDescription: "NotchPad")
        let menu = NSMenu()
        menu.addItem(withTitle: "Open NotchPad  (⌥⌘N)", action: #selector(openPad), keyEquivalent: "").target = self
        menu.addItem(.separator())
        let ring = menu.addItem(withTitle: "Day Progress Ring", action: #selector(toggleDayRing(_:)), keyEquivalent: "")
        ring.target = self
        ring.state = UserDefaults.standard.object(forKey: "dayRing") as? Bool ?? true ? .on : .off
        let login = menu.addItem(withTitle: "Launch at Login", action: #selector(toggleLogin(_:)), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(withTitle: "Dock Settings…", action: #selector(dockSettings), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit NotchPad", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        self.menu = menu
        statusItem = item
    }

    @objc private func dockSettings() {
        DistributedNotificationCenter.default().postNotificationName(.init("com.naman.ledge.settings"), object: nil, userInfo: nil, deliverImmediately: true)
    }

    @objc private func openPad() { NotchController.shared.open(tab: .home, focus: true) }

    @objc private func toggleDayRing(_ sender: NSMenuItem) {
        let on = !(UserDefaults.standard.object(forKey: "dayRing") as? Bool ?? true)
        UserDefaults.standard.set(on, forKey: "dayRing")
        sender.state = on ? .on : .off
    }

    @objc private func toggleLogin(_ sender: NSMenuItem) {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSLog("Launch at login failed: \(error)")
        }
        sender.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    // MARK: Global hotkeys ⌥⌘N (toggle) and ⌥⌘E (equation snap); Carbon hotkeys need no Accessibility permission

    private var snapHotKeyRef: EventHotKeyRef?

    private func registerHotKey() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            DispatchQueue.main.async {
                if hk.id == 2 { EquationSnap.start() } else { NotchController.shared.toggleFromHotKey() }
            }
            return noErr
        }, 1, &spec, nil, nil)
        let sig = OSType(0x4E504144) // 'NPAD'
        RegisterEventHotKey(UInt32(kVK_ANSI_N), UInt32(cmdKey | optionKey), EventHotKeyID(signature: sig, id: 1),
                            GetApplicationEventTarget(), 0, &hotKeyRef)
        RegisterEventHotKey(UInt32(kVK_ANSI_E), UInt32(cmdKey | optionKey), EventHotKeyID(signature: sig, id: 2),
                            GetApplicationEventTarget(), 0, &snapHotKeyRef)
    }
}
