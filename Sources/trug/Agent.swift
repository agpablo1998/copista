import AppKit
import Carbon.HIToolbox

// MARK: - Actions and configuration

enum Action: String, CaseIterable {
    case ocr
    case regionToClipboard
    case regionToClipboardAndFile
    case screenToClipboard
    case screenToClipboardAndFile

    var title: String {
        switch self {
        case .ocr: return "Text / table → clipboard (Markdown)"
        case .regionToClipboard: return "Region → clipboard"
        case .regionToClipboardAndFile: return "Region → clipboard + saved file"
        case .screenToClipboard: return "Whole screen → clipboard"
        case .screenToClipboardAndFile: return "Whole screen → clipboard + saved file"
        }
    }

    var defaultHotkey: String {
        switch self {
        // The keys people already use for screenshots. The installer turns off the three
        // built-in macOS shortcuts on ⇧⌘3, ⇧⌘4 and ⇧⌘5 so that these reach Trug.
        case .regionToClipboardAndFile: return "cmd+shift+2"
        case .screenToClipboardAndFile: return "cmd+shift+3"
        case .regionToClipboard: return "cmd+shift+4"
        case .ocr: return "cmd+shift+5"
        // No shortcut of its own: macOS already does this on ⌃⇧⌘3. It stays in the menu.
        case .screenToClipboard: return ""
        }
    }
}

struct Config {
    var hotkeys: [Action: String] = [:]
    var saveFolder: String? = nil

    static var url: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/trug/config.json")
    }

    static func load() -> Config {
        var c = Config()
        for a in Action.allCases { c.hotkeys[a] = a.defaultHotkey }
        guard let data = try? Data(contentsOf: url),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            c.writeDefaultsIfMissing()
            return c
        }
        if let h = json["hotkeys"] as? [String: String] {
            for a in Action.allCases { if let v = h[a.rawValue] { c.hotkeys[a] = v } }
        }
        if let f = json["saveFolder"] as? String, !f.isEmpty { c.saveFolder = f }
        return c
    }

    func writeDefaultsIfMissing() {
        guard !FileManager.default.fileExists(atPath: Config.url.path) else { return }
        try? FileManager.default.createDirectory(at: Config.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let json: [String: Any] = [
            "hotkeys": Dictionary(uniqueKeysWithValues: Action.allCases.map { ($0.rawValue, $0.defaultHotkey) }),
            "saveFolder": "",
        ]
        if let data = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
            try? data.write(to: Config.url)
        }
    }

    /// Where "saved file" screenshots go: the configured folder, else macOS's own screenshot folder, else Desktop.
    var resolvedSaveFolder: URL {
        let fm = FileManager.default
        if let f = saveFolder {
            return URL(fileURLWithPath: (f as NSString).expandingTildeInPath)
        }
        if let loc = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location") {
            let u = URL(fileURLWithPath: (loc as NSString).expandingTildeInPath)
            if fm.fileExists(atPath: u.path) { return u }
        }
        return fm.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
    }
}

// MARK: - Hotkey parsing

private let keyCodes: [String: Int] = [
    "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E, "f": kVK_ANSI_F,
    "g": kVK_ANSI_G, "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L,
    "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O, "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R,
    "s": kVK_ANSI_S, "t": kVK_ANSI_T, "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X,
    "y": kVK_ANSI_Y, "z": kVK_ANSI_Z,
    "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4, "5": kVK_ANSI_5,
    "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9,
    "f1": kVK_F1, "f2": kVK_F2, "f3": kVK_F3, "f4": kVK_F4, "f5": kVK_F5, "f6": kVK_F6, "f7": kVK_F7,
    "f8": kVK_F8, "f9": kVK_F9, "f10": kVK_F10, "f11": kVK_F11, "f12": kVK_F12, "f13": kVK_F13,
    "f14": kVK_F14, "f15": kVK_F15, "f16": kVK_F16, "f17": kVK_F17, "f18": kVK_F18, "f19": kVK_F19,
    "space": kVK_Space, "return": kVK_Return, "tab": kVK_Tab, "escape": kVK_Escape,
]

struct Hotkey {
    var keyCode: UInt32
    var modifiers: UInt32
    var display: String

    init?(_ spec: String) {
        var mods: UInt32 = 0
        var key: Int? = nil
        var keyName = ""
        for part in spec.lowercased().split(separator: "+").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            switch part {
            case "cmd", "command", "⌘": mods |= UInt32(cmdKey)
            case "shift", "⇧": mods |= UInt32(shiftKey)
            case "alt", "opt", "option", "⌥": mods |= UInt32(optionKey)
            case "ctrl", "control", "⌃": mods |= UInt32(controlKey)
            default:
                key = keyCodes[part]
                keyName = part.uppercased()
            }
        }
        guard let k = key else { return nil }
        keyCode = UInt32(k)
        modifiers = mods
        display =
            (mods & UInt32(controlKey) != 0 ? "⌃" : "") + (mods & UInt32(optionKey) != 0 ? "⌥" : "")
            + (mods & UInt32(shiftKey) != 0 ? "⇧" : "") + (mods & UInt32(cmdKey) != 0 ? "⌘" : "") + keyName
    }
}

// MARK: - Toast

/// A small confirmation bubble near the top of the screen; never takes focus.
enum Toast {
    private static var panel: NSPanel?
    private static var generation = 0

    static func show(_ text: String, symbol: String = "checkmark.circle.fill") {
        panel?.orderOut(nil)
        generation += 1
        let mine = generation

        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 14, weight: .medium)
        label.textColor = .white
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.contentTintColor = .white
        icon.symbolConfiguration = .init(pointSize: 15, weight: .medium)
        let stack = NSStackView(views: [icon, label])
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 16, bottom: 10, right: 18)

        let blur = NSVisualEffectView()
        blur.material = .hudWindow
        blur.state = .active
        blur.blendingMode = .behindWindow
        blur.wantsLayer = true
        blur.layer?.cornerRadius = 12
        blur.layer?.masksToBounds = true
        blur.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: blur.leadingAnchor), stack.trailingAnchor.constraint(equalTo: blur.trailingAnchor),
            stack.topAnchor.constraint(equalTo: blur.topAnchor), stack.bottomAnchor.constraint(equalTo: blur.bottomAnchor),
        ])
        let size = stack.fittingSize
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens[0]
        let frame = NSRect(
            x: screen.frame.midX - size.width / 2, y: screen.visibleFrame.maxY - size.height - 24,
            width: size.width, height: size.height)
        let p = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.level = .statusBar
        p.hasShadow = true
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        p.contentView = blur
        p.appearance = NSAppearance(named: .vibrantDark)
        p.orderFrontRegardless()
        panel = p

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
            guard mine == generation else { return }
            NSAnimationContext.runAnimationGroup(
                { ctx in
                    ctx.duration = 0.25
                    p.animator().alphaValue = 0
                }, completionHandler: { if mine == generation { p.orderOut(nil) } })
        }
    }
}

// MARK: - Agent

final class Agent: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let firstRun = !FileManager.default.fileExists(atPath: Config.url.path)
    private var config = Config.load()
    private var hotkeyRefs: [EventHotKeyRef] = []
    private var registered: [UInt32: Action] = [:]
    private var failed: Set<Action> = []
    private var busy = false
    /// The last text capture and what was read from it, kept in memory only, so a bad
    /// result can be saved for troubleshooting from the menu.
    private var lastCapture: (png: Data, markdown: String)?
    static var shared: Agent!

    func applicationDidFinishLaunching(_ note: Notification) {
        Agent.shared = self
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "Trug")
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        installHotkeyHandler()
        registerHotkeys()
        if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }
        warmUp()
        // `trug ocr-clip <image>` asks the running agent to OCR a file to the clipboard.
        // (Screen captures are deliberately not triggerable this way.)
        let center = DistributedNotificationCenter.default()
        center.addObserver(forName: Notification.Name("\(trugBundleID).ocr-file"), object: nil, queue: .main) { note in
            guard let path = note.object as? String, !self.busy else { return }
            self.busy = true
            self.runOCR(URL(fileURLWithPath: path), deleteAfter: false)
        }
        // `trug reload` and `trug status`, so the app can be set up and checked without its menu.
        center.addObserver(forName: Notification.Name("\(trugBundleID).reload"), object: nil, queue: .main) { _ in
            self.reloadConfig()
        }
        center.addObserver(forName: Notification.Name("\(trugBundleID).status"), object: nil, queue: .main) { _ in
            self.writeStatus()
        }
        writeStatus()
        if firstRun { Toast.show("Trug is running: see the camera icon in the menu bar", symbol: "camera.viewfinder") }
    }

    /// Records what is working in ~/.config/trug/status.json, for troubleshooting.
    private func writeStatus(lastOCRms: Int? = nil) {
        var status: [String: Any] = [
            "updated": ISO8601DateFormatter().string(from: Date()),
            "version": trugVersion,
            "pid": Int(ProcessInfo.processInfo.processIdentifier),
            "startsAtLogin": LoginItem.isEnabled,
            "screenRecordingAllowed": CGPreflightScreenCaptureAccess(),
            "hotkeysRegistered": Dictionary(
                uniqueKeysWithValues: Action.allCases.filter { !failed.contains($0) }.map { ($0.rawValue, config.hotkeys[$0] ?? "") }),
            "hotkeysUnavailable": failed.map(\.rawValue).sorted(),
        ]
        if let ms = lastOCRms { status["lastOCRms"] = ms }
        let url = Config.url.deletingLastPathComponent().appendingPathComponent("status.json")
        if let data = try? JSONSerialization.data(withJSONObject: status, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
            try? data.write(to: url)
        }
    }

    /// Loads Vision's models once so the first real capture is as fast as the rest.
    private func warmUp() {
        Task.detached(priority: .utility) {
            let size = CGSize(width: 320, height: 60)
            let img = NSImage(size: size, flipped: false) { rect in
                NSColor.white.setFill()
                rect.fill()
                ("Warm up 123" as NSString).draw(
                    at: NSPoint(x: 12, y: 18), withAttributes: [.font: NSFont.systemFont(ofSize: 22), .foregroundColor: NSColor.black])
                return true
            }
            if let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                _ = try? await recognizeMarkdown(image: cg)
            }
        }
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if !CGPreflightScreenCaptureAccess() {
            let item = NSMenuItem(title: "⚠︎ Allow Screen Recording…", action: #selector(openPrivacy), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
            menu.addItem(.separator())
        }
        for a in Action.allCases {
            let spec = config.hotkeys[a] ?? ""
            let shown = failed.contains(a) ? "shortcut unavailable" : (Hotkey(spec)?.display ?? "no shortcut")
            let item = NSMenuItem(title: "\(a.title)    \(shown)", action: #selector(menuAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = a.rawValue
            menu.addItem(item)
        }
        menu.addItem(.separator())
        for (title, sel) in [("Edit shortcuts…", #selector(editConfig)), ("Reload shortcuts", #selector(reloadConfig))] {
            let item = NSMenuItem(title: title, action: sel, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        let login = NSMenuItem(title: "Start at login", action: #selector(toggleLoginItem), keyEquivalent: "")
        login.target = self
        login.state = LoginItem.isEnabled ? .on : .off
        menu.addItem(login)
        if lastCapture != nil {
            let item = NSMenuItem(title: "Save last text capture as a bad example", action: #selector(saveBadExample), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Trug", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        menu.addItem(quit)
    }

    @objc private func menuAction(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let a = Action(rawValue: raw) else { return }
        // Give the menu a moment to close so it is not in the picture.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { self.perform(a) }
    }

    /// Writes the last text capture and its result to ~/.config/trug/reports.
    @objc private func saveBadExample() {
        guard let last = lastCapture else { return }
        let folder = Config.url.deletingLastPathComponent().appendingPathComponent("reports")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        let base = folder.appendingPathComponent(f.string(from: Date()))
        try? last.png.write(to: base.appendingPathExtension("png"))
        try? last.markdown.write(to: base.appendingPathExtension("md"), atomically: true, encoding: .utf8)
        Toast.show("Saved to reports folder", symbol: "tray.and.arrow.down")
        NSWorkspace.shared.activateFileViewerSelecting([base.appendingPathExtension("png")])
    }

    @objc private func openPrivacy() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }

    @objc private func editConfig() {
        config.writeDefaultsIfMissing()
        NSWorkspace.shared.open(Config.url)
    }

    @objc private func toggleLoginItem() {
        if LoginItem.isEnabled {
            LoginItem.disable()
        } else {
            do { try LoginItem.enable() } catch {
                Toast.show(error.localizedDescription, symbol: "exclamationmark.triangle.fill")
            }
        }
        writeStatus()
    }

    @objc private func reloadConfig() {
        config = Config.load()
        registerHotkeys()
        writeStatus()
        Toast.show(failed.isEmpty ? "Shortcuts reloaded" : "Some shortcuts are unavailable", symbol: failed.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
    }

    // MARK: Hotkeys

    private func installHotkeyHandler() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ -> OSStatus in
                var id = EventHotKeyID()
                GetEventParameter(
                    event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                    MemoryLayout<EventHotKeyID>.size, nil, &id)
                let which = id.id
                DispatchQueue.main.async { Agent.shared.hotkeyFired(which) }
                return noErr
            }, 1, &spec, nil, nil)
    }

    private func registerHotkeys() {
        for ref in hotkeyRefs { UnregisterEventHotKey(ref) }
        hotkeyRefs = []
        registered = [:]
        failed = []
        for (i, a) in Action.allCases.enumerated() {
            // An empty shortcut in the config means the action is only reachable from the menu.
            if (config.hotkeys[a] ?? "").trimmingCharacters(in: .whitespaces).isEmpty { continue }
            guard let spec = config.hotkeys[a], let hk = Hotkey(spec) else { failed.insert(a); continue }
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: OSType(0x434C_5053), id: UInt32(i + 1))  // 'CLPS'
            let status = RegisterEventHotKey(hk.keyCode, hk.modifiers, id, GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref {
                hotkeyRefs.append(ref)
                registered[UInt32(i + 1)] = a
            } else {
                failed.insert(a)
            }
        }
    }

    fileprivate func hotkeyFired(_ id: UInt32) {
        if let a = registered[id] { perform(a) }
    }

    // MARK: Captures

    private func perform(_ action: Action) {
        guard !busy else { return }
        guard CGPreflightScreenCaptureAccess() else {
            CGRequestScreenCaptureAccess()
            Toast.show("Allow Screen Recording for Trug first", symbol: "exclamationmark.triangle.fill")
            return
        }
        busy = true
        switch action {
        case .regionToClipboard:
            let before = NSPasteboard.general.changeCount
            screencapture(["-i", "-c"]) {
                if NSPasteboard.general.changeCount != before { Toast.show("Screenshot copied") }
                self.busy = false
            }
        case .screenToClipboard:
            let before = NSPasteboard.general.changeCount
            let mouse = NSEvent.mouseLocation
            let index = (NSScreen.screens.firstIndex { $0.frame.contains(mouse) } ?? 0) + 1
            screencapture(["-c", "-D", "\(index)"]) {
                if NSPasteboard.general.changeCount != before { Toast.show("Screen copied") }
                self.busy = false
            }
        case .regionToClipboardAndFile, .screenToClipboardAndFile:
            let folder = config.resolvedSaveFolder
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let fmt = DateFormatter()
            fmt.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
            let file = folder.appendingPathComponent("Screenshot \(fmt.string(from: Date())).png")
            var args = ["-i", "-t", "png", file.path]
            if action == .screenToClipboardAndFile {
                let mouse = NSEvent.mouseLocation
                let index = (NSScreen.screens.firstIndex { $0.frame.contains(mouse) } ?? 0) + 1
                args = ["-D", "\(index)", "-t", "png", file.path]
            }
            screencapture(args) {
                defer { self.busy = false }
                guard let data = try? Data(contentsOf: file) else { return }
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.declareTypes([.png, .tiff], owner: nil)
                pb.setData(data, forType: .png)
                if let tiff = NSImage(data: data)?.tiffRepresentation { pb.setData(tiff, forType: .tiff) }
                Toast.show("Copied and saved to \(folder.lastPathComponent)")
            }
        case .ocr:
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("trug-\(UUID().uuidString).png")
            screencapture(["-i", "-x", "-t", "png", tmp.path]) {
                guard FileManager.default.fileExists(atPath: tmp.path) else { self.busy = false; return }
                self.runOCR(tmp, deleteAfter: true)
            }
        }
    }

    private func runOCR(_ file: URL, deleteAfter: Bool) {
        let started = Date()
        Task.detached(priority: .userInitiated) {
            let result = try? await recognizeMarkdown(url: file)
            let png = try? Data(contentsOf: file)
            if deleteAfter { try? FileManager.default.removeItem(at: file) }
            await MainActor.run {
                self.busy = false
                if let png { self.lastCapture = (png, result?.markdown ?? "") }
                self.writeStatus(lastOCRms: Int(Date().timeIntervalSince(started) * 1000))
                guard let result, !result.markdown.isEmpty else {
                    Toast.show("No text found", symbol: "text.viewfinder")
                    return
                }
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(result.markdown, forType: .string)
                Toast.show(result.summary, symbol: result.tableShapes.isEmpty ? "text.viewfinder" : "tablecells")
            }
        }
    }

    private func screencapture(_ args: [String], then done: @escaping () -> Void) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = args
        p.terminationHandler = { _ in DispatchQueue.main.async(execute: done) }
        do { try p.run() } catch { DispatchQueue.main.async(execute: done) }
    }
}

func runAgent() -> Never {
    // One copy only: a second one would fight over the shortcuts. Exit code 0, so launchd
    // does not start it again.
    let me = ProcessInfo.processInfo.processIdentifier
    if NSRunningApplication.runningApplications(withBundleIdentifier: trugBundleID).contains(where: { $0.processIdentifier != me }) {
        exit(0)
    }
    let app = NSApplication.shared
    let delegate = Agent()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
    exit(0)
}
