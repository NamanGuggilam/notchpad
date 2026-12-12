import AppKit

// `NotchPad --hook <event>`: invoked by Claude Code hooks in notch chats; forwards and exits.
if CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "--hook" {
    ClaudeHooks.relay(event: CommandLine.arguments[2])
}

// `NotchPad --sidekick-mcp`: the helper Claude talks to during a Sidekick run; it only relays to the running app.
if CommandLine.arguments.contains("--sidekick-mcp") { SidekickRelay.run() }
if CommandLine.arguments.contains("--sidekick-test") { exit(Sidekick.selfTest() ? 0 : 1) }
if CommandLine.arguments.contains("--drop-test") { DropReader.selfTest() }
if CommandLine.arguments.contains("--zen-test") { ZenState.selfTest() }
if CommandLine.arguments.contains("--plan-test") { exit(PlanStore.selfTest() ? 0 : 1) }
if let i = CommandLine.arguments.firstIndex(of: "--page-shot"), CommandLine.arguments.count > i + 1 { PageShot.run(Array(CommandLine.arguments[(i + 1)...])) }
if let i = CommandLine.arguments.firstIndex(of: "--shelf-shot"), CommandLine.arguments.count > i + 1 {
    ShelfStore.snapshot(arguments: Array(CommandLine.arguments[(i + 1)...]))
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
