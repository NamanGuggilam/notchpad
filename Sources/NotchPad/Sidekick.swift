import AppKit
import ApplicationServices
import Combine
import SwiftUI

// Sidekick: say a task in words and Claude works the Mac for you, with a cursor of its own that you can watch.
//
// How it fits together:
//   NotchPad (this app) ── starts ──> `claude -p <task>` with one MCP server: this same binary, `--sidekick-mcp`
//   that helper only relays each tool call back to the running app (a request file + a distributed notification),
//   so every screenshot, click and keystroke is made by NotchPad itself, under NotchPad's own Accessibility and
//   Screen Recording permission, where its cursor is drawn and where Stop lives.
//
// Rules: `confirm` must be called (and you must allow it) before anything that sends, buys, deletes or cannot be
// undone; it never types passwords; Esc or the Stop button ends it at once.

// MARK: - The tools Claude gets

enum SidekickTools {
    static func tool(_ name: String, _ about: String, _ props: [String: Any] = [:], required: [String] = []) -> [String: Any] {
        ["name": name, "description": about, "inputSchema": ["type": "object", "properties": props, "required": required]]
    }
    static let int: [String: Any] = ["type": "integer"]
    static let str: [String: Any] = ["type": "string"]

    static let list: [[String: Any]] = [
        tool("screenshot", "Take a picture of the main screen. Returns the image; x and y for other tools are pixels in the most recent screenshot. Take one before acting and after each action to check what happened."),
        tool("click", "Click at a point of the latest screenshot.", ["x": int, "y": int, "button": ["type": "string", "enum": ["left", "right"]], "count": ["type": "integer", "description": "2 for a double click"]], required: ["x", "y"]),
        tool("type", "Type text into whatever has keyboard focus. A newline in the text presses Return.", ["text": str], required: ["text"]),
        tool("key", "Press a key or shortcut, e.g. \"return\", \"escape\", \"tab\", \"cmd+t\", \"cmd+shift+]\", \"down\".", ["keys": str], required: ["keys"]),
        tool("scroll", "Scroll at a point of the latest screenshot. amount: lines, positive scrolls down.", ["x": int, "y": int, "amount": int], required: ["x", "y", "amount"]),
        tool("open", "Open an app by name (\"Notes\") or a web address in the default browser. Faster and surer than clicking icons.", ["target": str], required: ["target"]),
        tool("wait", "Wait for something to load.", ["seconds": ["type": "number"]], required: ["seconds"]),
        tool("confirm", "Ask the person to allow one action. REQUIRED before anything that sends, posts, submits, pays, buys, deletes, or cannot be undone. Say exactly what will happen. Returns whether they allowed it.", ["action": str], required: ["action"]),
    ]

    /// What Claude is told about the job.
    static let rules = """
    You are Sidekick: you operate this person's Mac for them through the sidekick tools, while they watch. \
    Work in small steps: take a screenshot, do one thing, take another to check. Coordinates are pixels in the latest screenshot. \
    Prefer `open` for apps and web addresses and keyboard shortcuts over hunting for small buttons. \
    Before any action that sends, posts, submits, pays, buys, deletes, or cannot be undone, call `confirm` saying exactly what will happen, and go on only if it is allowed. Drafting is fine; sending is not, without that. \
    Never type a password, passcode or card number, and never try to get past a CAPTCHA or sign-in challenge: stop and say the person has to do that part. \
    Leave the NotchPad panel at the top of the screen alone. \
    If a tool says Sidekick was stopped, end at once. If you are stuck after a few tries, stop and say why. \
    When finished, answer in one or two plain sentences: what you did and anything left for them.
    """
}

// MARK: - Keys

enum SidekickKeys {
    static let codes: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15,
        "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29,
        "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "return": 36, "enter": 36, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41,
        "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "tab": 48, "space": 49, "`": 50, "delete": 51, "backspace": 51,
        "escape": 53, "esc": 53, "left": 123, "right": 124, "down": 125, "up": 126, "home": 115, "end": 119, "pageup": 116,
        "pagedown": 121, "forwarddelete": 117,
    ]

    /// "cmd+shift+t" → the key and the modifiers held. Nil when a part is not known.
    static func parse(_ text: String) -> (code: CGKeyCode, flags: CGEventFlags)? {
        var flags: CGEventFlags = []
        var code: CGKeyCode?
        // "cmd++" would be the plus key; nobody needs it, so a plain split is enough.
        for part in text.lowercased().split(separator: "+").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            switch part {
            case "cmd", "command", "meta", "super": flags.insert(.maskCommand)
            case "shift": flags.insert(.maskShift)
            case "alt", "option", "opt": flags.insert(.maskAlternate)
            case "ctrl", "control": flags.insert(.maskControl)
            default:
                guard code == nil, let c = codes[part] else { return nil }
                code = c
            }
        }
        return code.map { ($0, flags) }
    }
}

// MARK: - The helper Claude talks to (`NotchPad --sidekick-mcp`)

enum SidekickRelay {
    static let request = Notification.Name("com.naman.notchpad.sidekick.request")
    static var folder: URL { Storage.dir.appendingPathComponent("sidekick", isDirectory: true) }

    /// One MCP message → the reply to print (nil for notifications). `call` runs a tool.
    static func respond(to msg: [String: Any], call: (String, [String: Any]) -> [String: Any]) -> [String: Any]? {
        guard let id = msg["id"], !(id is NSNull) else { return nil } // a notification: nothing to answer
        func ok(_ result: [String: Any]) -> [String: Any] { ["jsonrpc": "2.0", "id": id, "result": result] }
        let params = msg["params"] as? [String: Any] ?? [:]
        switch msg["method"] as? String {
        case "initialize":
            return ok(["protocolVersion": params["protocolVersion"] as? String ?? "2024-11-05", "capabilities": ["tools": [String: Any]()],
                       "serverInfo": ["name": "sidekick", "version": "1"]])
        case "ping": return ok([:])
        case "tools/list": return ok(["tools": SidekickTools.list])
        case "tools/call": return ok(call(params["name"] as? String ?? "", params["arguments"] as? [String: Any] ?? [:]))
        default: return ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Unknown method"]]
        }
    }

    /// A tool's answer from the app → what MCP wants back.
    static func content(text: String, imageAt path: String?, isError: Bool) -> [String: Any] {
        var blocks: [[String: Any]] = [["type": "text", "text": text]]
        if let path, let data = try? Data(contentsOf: URL(fileURLWithPath: path)) {
            blocks.append(["type": "image", "data": data.base64EncodedString(), "mimeType": "image/jpeg"])
            try? FileManager.default.removeItem(atPath: path)
        }
        return ["content": blocks, "isError": isError]
    }

    /// Hand the call to the running app and wait for its answer.
    static func forward(_ name: String, _ args: [String: Any]) -> [String: Any] {
        if ProcessInfo.processInfo.environment["SIDEKICK_FAKE"] != nil { // wiring test: no app, no screen
            return content(text: "FAKE \(name) ok", imageAt: nil, isError: false)
        }
        let id = UUID().uuidString
        let dir = folder
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let req = dir.appendingPathComponent("req-\(id).json"), res = dir.appendingPathComponent("res-\(id).json")
        guard let data = try? JSONSerialization.data(withJSONObject: ["tool": name, "args": args]), (try? data.write(to: req, options: .atomic)) != nil else {
            return content(text: "Sidekick could not pass the call on.", imageAt: nil, isError: true)
        }
        DistributedNotificationCenter.default().postNotificationName(request, object: id, userInfo: nil, deliverImmediately: true)
        let deadline = Date().addingTimeInterval(900) // a confirm waits for the person
        while Date() < deadline {
            if let d = try? Data(contentsOf: res), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                try? FileManager.default.removeItem(at: res)
                return content(text: o["text"] as? String ?? "", imageAt: o["image"] as? String, isError: o["error"] as? Bool ?? false)
            }
            usleep(40_000)
        }
        try? FileManager.default.removeItem(at: req)
        return content(text: "NotchPad did not answer. Sidekick is stopped: end now.", imageAt: nil, isError: true)
    }

    static func run() -> Never {
        while let line = readLine(strippingNewline: true) {
            guard let msg = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let reply = respond(to: msg, call: forward),
                  let out = try? JSONSerialization.data(withJSONObject: reply) else { continue }
            FileHandle.standardOutput.write(out + Data("\n".utf8))
        }
        exit(0)
    }
}

// MARK: - Sidekick's own cursor

final class SidekickCursorModel: ObservableObject {
    @Published var point = CGPoint(x: 200, y: 200)
    @Published var label = ""
    @Published var pressed = false
}

struct SidekickCursorView: View {
    @ObservedObject var model: SidekickCursorModel
    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            HStack(alignment: .top, spacing: 4) {
                Image(systemName: "cursorarrow")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(accent)
                    .shadow(color: .black.opacity(0.6), radius: 2, y: 1)
                    .scaleEffect(model.pressed ? 0.8 : 1, anchor: .topLeading)
                if !model.label.isEmpty {
                    Text(model.label)
                        .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.black.opacity(0.85)).lineLimit(1)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Capsule().fill(accent))
                        .padding(.top, 14)
                }
            }
            .fixedSize()
            .offset(x: model.point.x - 4, y: model.point.y - 2)
        }
        .ignoresSafeArea()
    }
}

final class SidekickCursor {
    static let shared = SidekickCursor()
    let model = SidekickCursorModel()
    private var panel: NSPanel?

    func show() {
        guard let screen = NSScreen.screens.first else { return }
        if panel == nil {
            let p = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.level = .screenSaver
            p.ignoresMouseEvents = true
            p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            p.contentView = NSHostingView(rootView: SidekickCursorView(model: model))
            panel = p
        }
        panel?.setFrame(screen.frame, display: true)
        panel?.orderFrontRegardless()
    }

    func hide() { panel?.orderOut(nil) }

    func move(to p: CGPoint, label: String) {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { model.point = p }
        model.label = label
    }

    func press() {
        withAnimation(.easeOut(duration: 0.08)) { model.pressed = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { withAnimation(.easeOut(duration: 0.12)) { self.model.pressed = false } }
    }
}

// MARK: - Hands: screenshots, clicks, keys

enum SidekickHands {
    /// Marks the events Sidekick makes, so its own Esc presses do not stop it.
    static let marker: Int64 = 0x51DE_C1C4
    private static let source = CGEventSource(stateID: .hidSystemState)

    /// Screen points per screenshot pixel (set by the latest screenshot).
    static var scale: CGFloat = 1

    /// A screenshot pixel → a point on the main screen.
    static func point(x: Int, y: Int, scale: CGFloat) -> CGPoint { CGPoint(x: CGFloat(x) * scale, y: CGFloat(y) * scale) }

    /// The size a screenshot is sent at: at most `limit` on its longer side.
    static func sentSize(pixels: CGSize, limit: CGFloat = 1400) -> CGSize {
        let k = min(1, limit / max(pixels.width, pixels.height, 1))
        return CGSize(width: (pixels.width * k).rounded(), height: (pixels.height * k).rounded())
    }

    /// The main screen as a JPEG file. Nil when the picture could not be taken (no Screen Recording permission).
    static func screenshot() -> (path: String, size: CGSize)? {
        let dir = SidekickRelay.folder
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let raw = dir.appendingPathComponent("shot-raw.jpg"), out = dir.appendingPathComponent("shot-\(UUID().uuidString.prefix(8)).jpg")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-x", "-m", "-t", "jpg", raw.path]
        guard (try? p.run()) != nil else { return nil }
        p.waitUntilExit()
        guard let src = CGImageSourceCreateWithURL(raw as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? CGFloat, let h = props[kCGImagePropertyPixelHeight] as? CGFloat else { return nil }
        let size = sentSize(pixels: CGSize(width: w, height: h))
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: max(size.width, size.height)]
        guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary),
              let dest = CGImageDestinationCreateWithURL(out as CFURL, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: 0.6] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        try? FileManager.default.removeItem(at: raw)
        let points = NSScreen.screens.first?.frame.width ?? CGFloat(img.width)
        scale = points / CGFloat(img.width)
        return (out.path, CGSize(width: img.width, height: img.height))
    }

    private static func post(_ e: CGEvent?) {
        e?.setIntegerValueField(.eventSourceUserData, value: marker)
        e?.post(tap: .cghidEventTap)
    }

    /// Click, then put the person's own pointer back where it was.
    static func click(at p: CGPoint, right: Bool, count: Int) {
        let home = CGEvent(source: nil)?.location
        let button: CGMouseButton = right ? .right : .left
        post(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left))
        usleep(60_000)
        for i in 1...max(1, min(count, 3)) {
            for type in [right ? CGEventType.rightMouseDown : .leftMouseDown, right ? .rightMouseUp : .leftMouseUp] {
                let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: button)
                e?.setIntegerValueField(.mouseEventClickState, value: Int64(i))
                post(e)
                usleep(35_000)
            }
        }
        usleep(120_000)
        if let home { CGWarpMouseCursorPosition(home) }
    }

    static func scroll(at p: CGPoint, lines: Int) {
        let home = CGEvent(source: nil)?.location
        post(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left))
        usleep(60_000)
        post(CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 1, wheel1: Int32(-max(-40, min(lines, 40))), wheel2: 0, wheel3: 0))
        usleep(120_000)
        if let home { CGWarpMouseCursorPosition(home) }
    }

    static func press(_ code: CGKeyCode, flags: CGEventFlags) {
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            e?.flags = flags
            post(e)
            usleep(25_000)
        }
    }

    static func type(_ text: String) {
        for piece in text.components(separatedBy: "\n").enumerated() {
            if piece.offset > 0 { press(36, flags: []) }
            let units = Array(piece.element.utf16)
            var i = 0
            while i < units.count {
                var end = min(i + 16, units.count)
                // Do not cut a character that takes two units in half.
                if end < units.count, UTF16.isLeadSurrogate(units[end - 1]) { end -= 1 }
                let chunk = Array(units[i..<end])
                for down in [true, false] {
                    let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                    e?.flags = []
                    e?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                    post(e)
                }
                usleep(18_000)
                i = end
            }
        }
    }
}

// MARK: - The run

final class Sidekick: ObservableObject {
    static let shared = Sidekick()

    struct Step: Identifiable, Equatable {
        let id = UUID()
        var symbol: String
        var text: String
    }

    @Published var running = false
    @Published var task = ""
    @Published var steps: [Step] = []
    @Published var result: String?
    /// An action waiting for a yes or no.
    @Published var pending: String?
    @Published var canControl = AXIsProcessTrusted()
    @Published var canSee = CGPreflightScreenCaptureAccess()

    static let stepLimit = 150
    private var process: Process?
    private var buffer = Data()
    private var answer: DispatchSemaphore?
    private var allowed = false
    private var count = 0
    private var escMonitor: Any?
    private let work = DispatchQueue(label: "sidekick.hands")

    private init() {
        DistributedNotificationCenter.default().addObserver(forName: SidekickRelay.request, object: nil, queue: nil) { [weak self] note in
            guard let self, let id = note.object as? String else { return }
            self.work.async { self.serve(id) }
        }
    }

    func checkPermissions() {
        canControl = AXIsProcessTrusted()
        canSee = CGPreflightScreenCaptureAccess()
    }

    /// Ask macOS for what is missing (it shows its own prompts, once) and open the right settings page.
    func askPermissions() {
        if !AXIsProcessTrusted() {
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        } else if !CGPreflightScreenCaptureAccess() {
            if !CGRequestScreenCaptureAccess(), let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") { NSWorkspace.shared.open(u) }
        }
        checkPermissions()
    }

    /// The command line for one run.
    static func arguments(task: String, config: String) -> [String] {
        ["-p", task, "--output-format", "stream-json", "--verbose", "--tools", "", "--mcp-config", config, "--strict-mcp-config",
         "--allowedTools", "mcp__sidekick", "--append-system-prompt", SidekickTools.rules]
    }

    static func config(binary: String) -> [String: Any] {
        ["mcpServers": ["sidekick": ["command": binary, "args": ["--sidekick-mcp"]]]]
    }

    func start(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        checkPermissions()
        guard !running, !text.isEmpty, canControl, canSee else { return }
        guard let claude = AskStore.claudePath else {
            result = "Couldn't find the claude command."
            return
        }
        let dir = SidekickRelay.folder
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let config = dir.appendingPathComponent("mcp.json")
        let binary = Bundle.main.executablePath ?? CommandLine.arguments[0]
        guard let data = try? JSONSerialization.data(withJSONObject: Sidekick.config(binary: binary)), (try? data.write(to: config)) != nil else { return }

        task = text
        steps = [Step(symbol: "text.bubble", text: text)]
        result = nil
        pending = nil
        count = 0
        buffer = Data()
        running = true

        let p = Process()
        p.executableURL = URL(fileURLWithPath: claude)
        p.arguments = Sidekick.arguments(task: text, config: config.path)
        p.currentDirectoryURL = AskStore.workDir
        var env = ProcessInfo.processInfo.environment
        for key in env.keys where key == "CLAUDECODE" || key.hasPrefix("CLAUDE_CODE_")
            || ["CLAUDE_PID", "CLAUDE_EFFORT", "ANTHROPIC_API_KEY", ClaudeHooks.sessionEnvKey].contains(key) { env.removeValue(forKey: key) }
        p.environment = env
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let chunk = h.availableData
            guard !chunk.isEmpty else { return }
            DispatchQueue.main.async { self?.consume(chunk) }
        }
        p.terminationHandler = { [weak self] _ in
            out.fileHandleForReading.readabilityHandler = nil
            DispatchQueue.main.async { self?.finished() }
        }
        guard (try? p.run()) != nil else {
            running = false
            result = "Couldn't start Claude."
            return
        }
        process = p
        SidekickCursor.shared.show()
        SidekickCursor.shared.move(to: CGPoint(x: (NSScreen.screens.first?.frame.width ?? 800) / 2, y: 120), label: "Sidekick: starting")
        // Esc anywhere stops it (its own Esc presses are marked and ignored).
        escMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard e.keyCode == 53, e.cgEvent?.getIntegerValueField(.eventSourceUserData) != SidekickHands.marker else { return }
            DispatchQueue.main.async { self?.stop() }
        }
        NotchController.shared.close()
    }

    func stop() {
        guard running else { return }
        steps.append(Step(symbol: "stop.circle", text: "Stopped"))
        running = false // tool calls after this are refused
        allowed = false
        answer?.signal()
        process?.terminate()
    }

    func decide(_ allow: Bool) {
        allowed = allow
        pending = nil
        answer?.signal()
    }

    private func finished() {
        process = nil
        running = false
        pending = nil
        answer?.signal()
        if let escMonitor { NSEvent.removeMonitor(escMonitor) }
        escMonitor = nil
        SidekickCursor.shared.hide()
        if result == nil { result = steps.last?.symbol == "stop.circle" ? "Stopped." : "Sidekick ended without an answer." }
        NotchController.shared.peek(Peek(text: "Sidekick: " + String((result ?? "done").prefix(60)), symbol: "cursorarrow.rays", sound: "Glass", seconds: 6) {
            NotchController.shared.state.tab = .sidekick
        })
    }

    /// Claude's stream → the final answer and its remarks along the way.
    static func read(line: String) -> (note: String?, result: String?) {
        guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { return (nil, nil) }
        switch o["type"] as? String {
        case "result": return (nil, o["result"] as? String ?? "")
        case "assistant":
            let blocks = (o["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
            let text = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            return (text.isEmpty ? nil : String(text.prefix(220)), nil)
        default: return (nil, nil)
        }
    }

    private func consume(_ chunk: Data) {
        buffer.append(chunk)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = String(data: buffer[buffer.startIndex..<nl], encoding: .utf8) ?? ""
            buffer.removeSubrange(buffer.startIndex...nl)
            let (note, final) = Sidekick.read(line: line)
            if let note, running { steps.append(Step(symbol: "sparkle", text: note)) }
            if let final { result = final.isEmpty ? "Done." : final }
        }
    }

    // MARK: Serving one tool call (on the hands queue)

    private func serve(_ id: String) {
        let dir = SidekickRelay.folder
        let req = dir.appendingPathComponent("req-\(id).json"), res = dir.appendingPathComponent("res-\(id).json")
        guard let data = try? Data(contentsOf: req), let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        try? FileManager.default.removeItem(at: req)
        let (text, image, error) = perform(o["tool"] as? String ?? "", o["args"] as? [String: Any] ?? [:])
        var reply: [String: Any] = ["text": text, "error": error]
        if let image { reply["image"] = image }
        if let out = try? JSONSerialization.data(withJSONObject: reply) { try? out.write(to: res, options: .atomic) }
    }

    private func note(_ symbol: String, _ text: String, at p: CGPoint? = nil) {
        DispatchQueue.main.sync {
            steps.append(Step(symbol: symbol, text: text))
            SidekickCursor.shared.move(to: p ?? SidekickCursor.shared.model.point, label: "Sidekick: " + text)
        }
    }

    /// What a step is called in the list and beside the cursor.
    static func label(_ tool: String, _ a: [String: Any]) -> String {
        switch tool {
        case "screenshot": "looking"
        case "click": (a["count"] as? Int ?? 1) > 1 ? "double-clicking" : a["button"] as? String == "right" ? "right-clicking" : "clicking"
        case "type": "typing \u{201C}" + String((a["text"] as? String ?? "").prefix(28)) + "\u{201D}"
        case "key": "pressing " + (a["keys"] as? String ?? "")
        case "scroll": "scrolling"
        case "open": "opening " + (a["target"] as? String ?? "")
        case "wait": "waiting"
        case "confirm": "asking you"
        default: tool
        }
    }

    private func perform(_ tool: String, _ a: [String: Any]) -> (String, String?, Bool) {
        let stopped = ("Sidekick was stopped by the person. End now.", nil as String?, true)
        guard running else { return stopped }
        count += 1
        guard count <= Sidekick.stepLimit else { return ("Step limit reached. Stop and say what is left.", nil, true) }
        func int(_ k: String) -> Int? { (a[k] as? NSNumber)?.intValue }
        let label = Sidekick.label(tool, a)

        switch tool {
        case "screenshot":
            note("eye", label)
            usleep(250_000)
            guard let shot = SidekickHands.screenshot() else { return ("Could not take a screenshot (Screen Recording is not allowed for NotchPad).", nil, true) }
            let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? "unknown"
            return ("Screenshot \(Int(shot.size.width))x\(Int(shot.size.height)). Frontmost app: \(front).", shot.path, false)
        case "click":
            guard let x = int("x"), let y = int("y") else { return ("click needs x and y.", nil, true) }
            let p = SidekickHands.point(x: x, y: y, scale: SidekickHands.scale)
            note("cursorarrow.click", label, at: p)
            usleep(380_000) // let the drawn cursor arrive first
            guard running else { return stopped }
            DispatchQueue.main.sync { SidekickCursor.shared.press() }
            SidekickHands.click(at: p, right: a["button"] as? String == "right", count: int("count") ?? 1)
            return ("Clicked.", nil, false)
        case "type":
            let text = a["text"] as? String ?? ""
            note("keyboard", label)
            SidekickHands.type(String(text.prefix(4000)))
            return ("Typed.", nil, false)
        case "key":
            guard let k = SidekickKeys.parse(a["keys"] as? String ?? "") else { return ("Unknown key. Use names like return, escape, tab, cmd+t, down.", nil, true) }
            note("command", label)
            SidekickHands.press(k.code, flags: k.flags)
            return ("Pressed.", nil, false)
        case "scroll":
            guard let x = int("x"), let y = int("y"), let n = int("amount") else { return ("scroll needs x, y and amount.", nil, true) }
            let p = SidekickHands.point(x: x, y: y, scale: SidekickHands.scale)
            note("arrow.up.and.down", label, at: p)
            usleep(300_000)
            SidekickHands.scroll(at: p, lines: n)
            return ("Scrolled.", nil, false)
        case "open":
            let target = (a["target"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            note("arrow.up.forward.app", label)
            let ok = Sidekick.open(target)
            usleep(900_000)
            return (ok ? "Opened \(target)." : "Could not open \(target).", nil, !ok)
        case "wait":
            note("hourglass", label)
            usleep(UInt32(max(0.1, min((a["seconds"] as? NSNumber)?.doubleValue ?? 1, 10)) * 1_000_000))
            return ("Waited.", nil, false)
        case "confirm":
            let action = String((a["action"] as? String ?? "").prefix(300))
            note("questionmark.circle", label)
            let wait = DispatchSemaphore(value: 0)
            DispatchQueue.main.sync {
                allowed = false
                answer = wait
                pending = action
                NotchController.shared.open(tab: .sidekick, focus: false)
                NSSound(named: "Glass")?.play()
            }
            wait.wait()
            DispatchQueue.main.sync { answer = nil; pending = nil }
            guard running else { return stopped }
            DispatchQueue.main.sync { steps.append(Step(symbol: allowed ? "checkmark.circle" : "xmark.circle", text: (allowed ? "Allowed: " : "Not allowed: ") + action)) }
            return (allowed ? "Allowed. Go ahead with exactly that." : "NOT allowed. Do not do it; carry on with the rest or stop.", nil, false)
        default:
            return ("Unknown tool.", nil, true)
        }
    }

    /// An app by name, or a web address.
    static func open(_ target: String) -> Bool {
        guard !target.isEmpty else { return false }
        if let url = webAddress(target) { return NSWorkspace.shared.open(url) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-a", target]
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    /// Only web addresses open as addresses: no file paths or other schemes.
    static func webAddress(_ t: String) -> URL? {
        let lower = t.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") { return URL(string: t) }
        if !t.contains(" "), !t.contains("/") || t.contains("."), t.contains("."), !lower.hasSuffix(".app"), t.range(of: "^[a-z0-9.-]+\\.[a-z]{2,}(/.*)?$", options: [.regularExpression, .caseInsensitive]) != nil {
            return URL(string: "https://" + t)
        }
        return nil
    }

    // MARK: Checks

    static func selfTest() -> Bool {
        var ok = true
        func check(_ name: String, _ pass: Bool) { print("\(pass ? "ok  " : "FAIL") \(name)"); if !pass { ok = false } }
        let none: (String, [String: Any]) -> [String: Any] = { _, _ in [:] }
        let initReply = SidekickRelay.respond(to: ["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-06-18"]], call: none)
        check("mcp: initialize answers with the caller's protocol version", ((initReply?["result"] as? [String: Any])?["protocolVersion"] as? String) == "2025-06-18" && initReply?["id"] as? Int == 1)
        check("mcp: notifications get no answer", SidekickRelay.respond(to: ["jsonrpc": "2.0", "method": "notifications/initialized"], call: none) == nil)
        let tools = (SidekickRelay.respond(to: ["id": 2, "method": "tools/list"], call: none)?["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []
        check("mcp: the eight tools are listed, each with a schema", tools.count == 8 && tools.allSatisfy { $0["inputSchema"] != nil } && tools.contains { $0["name"] as? String == "confirm" })
        var seen: (String, [String: Any])?
        let called = SidekickRelay.respond(to: ["id": "x", "method": "tools/call", "params": ["name": "click", "arguments": ["x": 10, "y": 20]]], call: { n, a in
            seen = (n, a)
            return SidekickRelay.content(text: "Clicked.", imageAt: nil, isError: false)
        })
        check("mcp: a call reaches the tool with its arguments and its text comes back", seen?.0 == "click" && seen?.1["y"] as? Int == 20 && (((called?["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String) == "Clicked.")
        check("mcp: an unknown method is an error, not a crash", (SidekickRelay.respond(to: ["id": 3, "method": "nope"], call: none)?["error"]) != nil)
        check("mcp: every reply is valid JSON", [initReply, called].allSatisfy { $0.map { JSONSerialization.isValidJSONObject($0) } == true })
        let k = SidekickKeys.parse("cmd+shift+t")
        check("keys: shortcuts are read", k?.code == 17 && k?.flags == [.maskCommand, .maskShift] && SidekickKeys.parse("Return")?.code == 36 && SidekickKeys.parse("ctrl+alt+down")?.code == 125)
        check("keys: an unknown key is refused", SidekickKeys.parse("cmd+banana") == nil && SidekickKeys.parse("cmd") == nil)
        check("screen: a screenshot pixel maps to a screen point", SidekickHands.point(x: 700, y: 100, scale: 1.08) == CGPoint(x: 756, y: 108))
        check("screen: pictures are sent at most 1400 wide, never enlarged", SidekickHands.sentSize(pixels: CGSize(width: 3024, height: 1964)).width == 1400 && SidekickHands.sentSize(pixels: CGSize(width: 1000, height: 600)) == CGSize(width: 1000, height: 600))
        let args = Sidekick.arguments(task: "do it", config: "/tmp/mcp.json")
        check("run: Claude gets only the sidekick tools", args.contains("--strict-mcp-config") && args[args.firstIndex(of: "--tools")! + 1] == "" && args[args.firstIndex(of: "--allowedTools")! + 1] == "mcp__sidekick" && args[1] == "do it")
        check("run: the rules ask before sending, buying or deleting and refuse passwords", SidekickTools.rules.contains("call `confirm`") && SidekickTools.rules.contains("Never type a password") && SidekickTools.rules.contains("CAPTCHA"))
        let cfg = Sidekick.config(binary: "/A/NotchPad")
        check("run: the helper is this same app", ((cfg["mcpServers"] as? [String: Any])?["sidekick"] as? [String: Any])?["command"] as? String == "/A/NotchPad")
        check("stream: the final answer and remarks are read", Sidekick.read(line: #"{"type":"result","result":"Done it."}"#).result == "Done it." && Sidekick.read(line: #"{"type":"assistant","message":{"content":[{"type":"text","text":"Opening Notes"},{"type":"tool_use","name":"x"}]}}"#).note == "Opening Notes" && Sidekick.read(line: "junk").result == nil)
        check("open: only web addresses open as addresses", Sidekick.webAddress("https://arxiv.org/abs/1")?.host == "arxiv.org" && Sidekick.webAddress("arxiv.org")?.absoluteString == "https://arxiv.org" && Sidekick.webAddress("Notes") == nil && Sidekick.webAddress("file:///etc/passwd") == nil && Sidekick.webAddress("Google Chrome") == nil && Sidekick.webAddress("Safari.app") == nil)
        check("labels: steps read as plain words", Sidekick.label("click", ["count": 2]) == "double-clicking" && Sidekick.label("key", ["keys": "cmd+t"]) == "pressing cmd+t" && Sidekick.label("confirm", [:]) == "asking you")
        check("pages: Sidekick has a page", NotchTab.pages.contains(.sidekick))
        return ok
    }
}

// MARK: - The page

struct SidekickView: View {
    @ObservedObject var kick = Sidekick.shared
    @ViewState private var text = ""
    @FocusState private var typing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !kick.canControl || !kick.canSee { permissions }
            HStack(spacing: 8) {
                Image(systemName: "cursorarrow.rays").foregroundStyle(accent)
                TextField("What should Sidekick do on your Mac?", text: $text)
                    .textFieldStyle(.plain).font(.system(size: 13)).focused($typing)
                    .onSubmit { go() }
                    .disabled(kick.running)
                if kick.running {
                    Button { kick.stop() } label: {
                        Label("Stop", systemImage: "stop.fill").font(.system(size: 11.5, weight: .semibold))
                            .padding(.horizontal, 12).padding(.vertical, 6).background(Capsule().fill(Color.red.opacity(0.85))).foregroundStyle(.white)
                    }
                    .buttonStyle(.plain).help("Stop Sidekick (Esc, anywhere)")
                } else {
                    PillButton(title: "Start", icon: "play.fill", prominent: true) { go() }
                        .opacity(kick.canControl && kick.canSee && !text.trimmingCharacters(in: .whitespaces).isEmpty ? 1 : 0.4)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.08)))

            if let ask = kick.pending {
                VStack(alignment: .leading, spacing: 8) {
                    Text("SIDEKICK WANTS TO").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                    Text(ask).font(.system(size: 13, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        PillButton(title: "Allow", icon: "checkmark", prominent: true) { kick.decide(true) }
                        PillButton(title: "Don't", icon: "xmark") { kick.decide(false) }
                    }
                }
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.yellow.opacity(0.16)))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.yellow.opacity(0.5), lineWidth: 1))
            }

            Card(title: kick.running ? "Working" : kick.steps.isEmpty ? "How it works" : "Last run") {
                if kick.steps.isEmpty {
                    Text("Say a task in plain words. Sidekick looks at the screen, then clicks and types with its own blue cursor while you watch. It asks here before anything that sends, buys or deletes, and it never types passwords. Esc stops it at once.")
                        .font(.system(size: 12.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView(showsIndicators: false) {
                            VStack(alignment: .leading, spacing: 5) {
                                ForEach(kick.steps) { s in
                                    HStack(alignment: .top, spacing: 7) {
                                        Image(systemName: s.symbol).font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 14).padding(.top, 2)
                                        Text(s.text).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                                    }
                                    .id(s.id)
                                }
                                if let r = kick.result, !kick.running {
                                    Text(r).font(.system(size: 12.5, weight: .semibold)).padding(.top, 4).fixedSize(horizontal: false, vertical: true).id("result")
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .onChange(of: kick.steps.count) { _, _ in if let last = kick.steps.last { proxy.scrollTo(last.id, anchor: .bottom) } }
                    }
                }
            }
        }
        .onAppear {
            kick.checkPermissions()
            typing = true
        }
    }

    private func go() {
        kick.checkPermissions()
        guard kick.canControl, kick.canSee else { return }
        kick.start(text)
        if kick.running { text = "" }
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Sidekick needs two permissions, given once in System Settings").font(.system(size: 12.5, weight: .semibold))
            row("Accessibility: to click and type", ok: kick.canControl)
            row("Screen Recording: to see the screen (then quit and reopen NotchPad)", ok: kick.canSee)
            HStack {
                PillButton(title: "Ask macOS", icon: "lock.open", prominent: true) { kick.askPermissions() }
                PillButton(title: "Check again", icon: "arrow.clockwise") { kick.checkPermissions() }
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.07)))
    }

    private func row(_ text: String, ok: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: ok ? "checkmark.circle.fill" : "circle").foregroundStyle(ok ? Color.green : Color.white.opacity(0.5))
            Text(text).font(.system(size: 12)).foregroundStyle(ok ? .secondary : .primary)
        }
    }
}
