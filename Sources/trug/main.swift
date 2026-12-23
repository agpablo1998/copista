import AppKit
import Foundation

let usage = """
    Trug \(trugVersion): screenshots to the clipboard, and on-screen text and tables to Markdown.

    USAGE
      trug                     Run the menu-bar app (normally started by Trug.app or at login).
      trug ocr <image>         Print the text of an image file as Markdown. Tables become Markdown
                                  tables; bold, italic and key symbols are kept. Runs on-device.
      trug ocr-clip <image>    Ask the running app to read an image file to the clipboard.
      trug status              Print the running app's state as JSON.
                                  Exit code: 0 ready, 1 not running, 2 Screen Recording not allowed.
      trug setup [seconds]     Finish a new install: open the Screen Recording settings, wait
                                  (5 minutes by default) for the person at the Mac to turn Trug
                                  on, restart the app and report. Same exit codes as status.
      trug reload              Tell the running app to re-read ~/.config/trug/config.json.
      trug login-item on|off   Start, or stop starting, the app at login.
      trug macos-shortcuts status|off|on
                               macOS's own screenshot shortcuts use some of the same keys.
                               "off" turns off the ones that clash with Trug's shortcuts (the
                               installer does this); "on" turns those back on.
      trug --version
      trug --help

    FILES
      ~/.config/trug/config.json   Shortcuts and save folder.
      ~/.config/trug/status.json   What the running app last reported.
    """

func post(_ name: String, object: String? = nil) {
    DistributedNotificationCenter.default().postNotificationName(
        Notification.Name("\(trugBundleID).\(name)"), object: object, userInfo: nil, deliverImmediately: true)
}

/// Asks the running app to refresh status.json and reads it back. The app answering is the
/// proof that it is running.
func queryApp() -> (running: Bool, allowed: Bool, report: [String: Any]) {
    let file = Config.url.deletingLastPathComponent().appendingPathComponent("status.json")
    let asked = Date()
    post("status")
    var report: [String: Any] = [:]
    var running = false
    for _ in 0..<15 {
        Thread.sleep(forTimeInterval: 0.1)
        guard let data = try? Data(contentsOf: file),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let updated = (json["updated"] as? String).flatMap({ ISO8601DateFormatter().date(from: $0) })
        else { continue }
        report = json
        if updated >= asked.addingTimeInterval(-1) { running = true; break }
    }
    return (running, running && (report["screenRecordingAllowed"] as? Bool ?? false), report)
}

let permissionHelp =
    "Turn on Trug under System Settings > Privacy & Security > Screen & System Audio Recording. Only the person at the Mac can do this."

func printStatus(_ state: (running: Bool, allowed: Bool, report: [String: Any])) -> Int32 {
    var out: [String: Any] = [
        "cliVersion": trugVersion,
        "running": state.running,
        "screenRecordingAllowed": state.allowed,
        "startsAtLogin": LoginItem.isEnabled,
        "configPath": Config.url.path,
    ]
    if state.running {
        for key in ["version", "pid", "hotkeysRegistered", "hotkeysUnavailable"] { out[key] = state.report[key] }
    } else {
        out["hint"] = "Start it with: open -a Trug"
    }
    out["needsHuman"] = state.running && !state.allowed ? [permissionHelp] : []
    // Built-in macOS shortcuts still on the same keys: those key presses never reach Trug.
    out["macosShortcutClashes"] = SystemShortcuts.clashes(with: configuredHotkeys()).map(\.name)
    if let data = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
        print(String(decoding: data, as: UTF8.self))
    }
    return !state.running ? 1 : state.allowed ? 0 : 2
}

/// Restarts the app so that it notices a permission granted while it was running.
func restartApp() {
    let kick = Process()
    kick.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    kick.arguments = ["kickstart", "-k", "gui/\(getuid())/\(trugBundleID)"]
    kick.standardOutput = FileHandle.nullDevice
    kick.standardError = FileHandle.nullDevice
    if (try? kick.run()) != nil {
        kick.waitUntilExit()
        if kick.terminationStatus == 0 { return }
    }
    // Not started by the login item: quit and reopen it as an ordinary app.
    let me = ProcessInfo.processInfo.processIdentifier
    for app in NSRunningApplication.runningApplications(withBundleIdentifier: trugBundleID) where app.processIdentifier != me {
        let bundle = app.bundleURL
        app.terminate()
        Thread.sleep(forTimeInterval: 1)
        if let bundle {
            let open = Process()
            open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            open.arguments = [bundle.path]
            try? open.run()
        }
    }
}

/// The one step a script cannot do is the permission itself. This brings the person to the
/// right switch and waits for them, so that is the only thing they have to do.
func setup(timeout: TimeInterval) -> Never {
    func note(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }
    var state = queryApp()
    if !state.running {
        note("Trug is not running: starting it.")
        restartApp()
        Thread.sleep(forTimeInterval: 3)
        state = queryApp()
    }
    if state.running && !state.allowed {
        let pane = Process()
        pane.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        pane.arguments = ["x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"]
        try? pane.run()
        note("Waiting up to \(Int(timeout)) seconds. \(permissionHelp)")
        let deadline = Date().addingTimeInterval(timeout)
        var checks = 0
        while Date() < deadline && !state.allowed {
            Thread.sleep(forTimeInterval: 4)
            checks += 1
            // The running app only notices the change after a restart. macOS offers
            // "Quit & Reopen"; if the person chose "Later", do it for them.
            if checks % 3 == 0 {
                restartApp()
                Thread.sleep(forTimeInterval: 3)
            }
            state = queryApp()
        }
    }
    exit(printStatus(state))
}

func configuredHotkeys() -> [Hotkey] {
    Config.load().hotkeys.values.compactMap { Hotkey($0) }
}

func macosShortcuts(_ verb: String) -> Never {
    func list(_ shortcuts: [SystemShortcut]) -> String { shortcuts.map { "  - \($0.name)" }.joined(separator: "\n") }
    switch verb {
    case "off":
        let changed = SystemShortcuts.turnOffClashes(with: configuredHotkeys())
        if changed.isEmpty {
            print("No built-in macOS shortcut clashes with Trug's shortcuts. Nothing changed.")
        } else {
            print("Turned off these built-in macOS shortcuts, because Trug uses the same keys:\n\(list(changed))")
            print("Undo with: trug macos-shortcuts on   (or System Settings > Keyboard > Keyboard Shortcuts > Screenshots)")
        }
    case "on":
        let restored = SystemShortcuts.restore()
        print(restored.isEmpty ? "Trug had not turned off any built-in macOS shortcut." : "Turned back on:\n\(list(restored))")
    default:
        let clashing = Set(SystemShortcuts.clashes(with: configuredHotkeys()).map(\.id))
        let rows = SystemShortcuts.known.map { s -> [String: Any] in
            ["name": s.name, "on": SystemShortcuts.state(of: s).enabled, "clashesWithTrug": clashing.contains(s.id)]
        }
        if let data = try? JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys]) {
            print(String(decoding: data, as: UTF8.self))
        }
    }
    exit(0)
}

let args = Array(CommandLine.arguments.dropFirst())
switch args.first {
case nil:
    runAgent()
case "--version", "-v":
    print("Trug \(trugVersion)")
case "--help", "-h", "help":
    print(usage)
case "ocr" where args.count >= 2:
    let url = URL(fileURLWithPath: args[1])
    let debug = args.contains("--debug")
    Task {
        do {
            let out = try await recognizeMarkdown(url: url, debug: debug)
            print(out.markdown)
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("error: \(error)\n".utf8))
            exit(1)
        }
    }
    dispatchMain()
case "ocr-clip" where args.count >= 2:
    post("ocr-file", object: URL(fileURLWithPath: args[1]).standardizedFileURL.path)
case "status":
    exit(printStatus(queryApp()))
case "setup":
    setup(timeout: args.count >= 2 ? (Double(args[1]) ?? 300) : 300)
case "reload":
    post("reload")
case "macos-shortcuts" where args.count >= 2 && ["status", "off", "on"].contains(args[1]):
    macosShortcuts(args[1])
case "login-item" where args.count >= 2 && ["on", "off"].contains(args[1]):
    if args[1] == "on" {
        do { try LoginItem.enable() } catch {
            FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    } else {
        LoginItem.disable()
    }
    print("Start at login: \(LoginItem.isEnabled ? "on" : "off")")
default:
    FileHandle.standardError.write(Data((usage + "\n").utf8))
    exit(64)
}
