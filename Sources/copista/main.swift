import AppKit
import Foundation

let usage = """
    Copista \(copistaVersion): screenshots to the clipboard, and on-screen text and tables to Markdown.

    USAGE
      copista                     Run the menu-bar app (normally started by Copista.app or at login).
      copista ocr <image>         Print the text of an image file as Markdown. Tables become Markdown
                                  tables; bold, italic and key symbols are kept. Runs on-device.
      copista ocr-clip <image>    Ask the running app to read an image file to the clipboard.
      copista status              Print the running app's state as JSON.
                                  Exit code: 0 ready, 1 not running, 2 Screen Recording not allowed.
      copista reload              Tell the running app to re-read ~/.config/copista/config.json.
      copista login-item on|off   Start, or stop starting, the app at login.
      copista --version
      copista --help

    FILES
      ~/.config/copista/config.json   Shortcuts and save folder.
      ~/.config/copista/status.json   What the running app last reported.
    """

func post(_ name: String, object: String? = nil) {
    DistributedNotificationCenter.default().postNotificationName(
        Notification.Name("\(copistaBundleID).\(name)"), object: object, userInfo: nil, deliverImmediately: true)
}

/// Asks the running app to refresh status.json, then reports it. The app answering is the
/// proof that it is running.
func status() -> Never {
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
    let allowed = running && (report["screenRecordingAllowed"] as? Bool ?? false)
    var out: [String: Any] = [
        "cliVersion": copistaVersion,
        "running": running,
        "screenRecordingAllowed": allowed,
        "startsAtLogin": LoginItem.isEnabled,
        "configPath": Config.url.path,
    ]
    if running {
        for key in ["version", "pid", "hotkeysRegistered", "hotkeysUnavailable"] { out[key] = report[key] }
    }
    var needsHuman: [String] = []
    if !running {
        out["hint"] = "Start it with: open -a Copista"
    } else if !allowed {
        needsHuman.append(
            "Allow Copista under System Settings > Privacy & Security > Screen & System Audio Recording, then choose Quit & Reopen. Only the person at the Mac can do this.")
    }
    out["needsHuman"] = needsHuman
    if let data = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
        print(String(decoding: data, as: UTF8.self))
    }
    exit(!running ? 1 : allowed ? 0 : 2)
}

let args = Array(CommandLine.arguments.dropFirst())
switch args.first {
case nil:
    runAgent()
case "--version", "-v":
    print("Copista \(copistaVersion)")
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
    status()
case "reload":
    post("reload")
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
