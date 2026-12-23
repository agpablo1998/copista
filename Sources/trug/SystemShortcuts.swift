import Carbon.HIToolbox
import Foundation

/// macOS's own screenshot shortcuts sit on ⇧⌘3, ⇧⌘4 and ⇧⌘5, which are Trug's defaults.
/// While a built-in shortcut is on, macOS handles the key press and Trug never sees it, so
/// the ones that clash with Trug's shortcuts are turned off at install time.
/// Trug remembers which ones it turned off and can turn exactly those back on.
struct SystemShortcut {
    let id: Int
    let name: String
    let character: Int
    let keyCode: Int
    let modifiers: Int  // NSEvent modifier flags, as macOS stores them
}

enum SystemShortcuts {
    private static let command = 1 << 20, shift = 1 << 17, option = 1 << 19, control = 1 << 18

    /// A missing entry in the preferences means "on, with these keys".
    static let known: [SystemShortcut] = [
        SystemShortcut(id: 28, name: "Save picture of screen as a file", character: 51, keyCode: 20, modifiers: command | shift),
        SystemShortcut(
            id: 29, name: "Copy picture of screen to the clipboard", character: 51, keyCode: 20, modifiers: command | shift | control),
        SystemShortcut(id: 30, name: "Save picture of selected area as a file", character: 52, keyCode: 21, modifiers: command | shift),
        SystemShortcut(
            id: 31, name: "Copy picture of selected area to the clipboard", character: 52, keyCode: 21,
            modifiers: command | shift | control),
        SystemShortcut(id: 184, name: "Screenshot and recording options", character: 53, keyCode: 23, modifiers: command | shift),
    ]

    /// Tests point this at a scratch domain so they never touch the real settings.
    private static var domain: CFString {
        (ProcessInfo.processInfo.environment["TRUG_SYMBOLICHOTKEYS_DOMAIN"] ?? "com.apple.symbolichotkeys") as CFString
    }

    private static var rememberedURL: URL {
        Config.url.deletingLastPathComponent().appendingPathComponent("macos-shortcuts-off.json")
    }

    private static func entries() -> [String: Any] {
        CFPreferencesAppSynchronize(domain)
        return CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString, domain) as? [String: Any] ?? [:]
    }

    /// Whether a built-in shortcut is on, and the keys it is currently bound to.
    static func state(of s: SystemShortcut, in all: [String: Any]? = nil) -> (enabled: Bool, keyCode: Int, modifiers: Int) {
        guard let entry = (all ?? entries())[String(s.id)] as? [String: Any] else { return (true, s.keyCode, s.modifiers) }
        let enabled = (entry["enabled"] as? NSNumber)?.boolValue ?? true
        let parameters = ((entry["value"] as? [String: Any])?["parameters"] as? [NSNumber])?.map(\.intValue) ?? []
        guard parameters.count >= 3 else { return (enabled, s.keyCode, s.modifiers) }
        return (enabled, parameters[1], parameters[2])
    }

    private static func systemModifiers(_ carbon: UInt32) -> Int {
        (carbon & UInt32(cmdKey) != 0 ? command : 0) | (carbon & UInt32(shiftKey) != 0 ? shift : 0)
            | (carbon & UInt32(optionKey) != 0 ? option : 0) | (carbon & UInt32(controlKey) != 0 ? control : 0)
    }

    /// Built-in shortcuts that are on and use the same keys as one of Trug's shortcuts.
    static func clashes(with hotkeys: [Hotkey]) -> [SystemShortcut] {
        let all = entries()
        let mask = command | shift | option | control
        return known.filter { s in
            let now = state(of: s, in: all)
            return now.enabled
                && hotkeys.contains { Int($0.keyCode) == now.keyCode && systemModifiers($0.modifiers) == now.modifiers & mask }
        }
    }

    private static func setEnabled(_ ids: [Int], _ on: Bool) {
        var all = entries()
        for s in known where ids.contains(s.id) {
            var entry = all[String(s.id)] as? [String: Any] ?? [:]
            entry["enabled"] = on
            if entry["value"] == nil {
                entry["value"] = ["type": "standard", "parameters": [s.character, s.keyCode, s.modifiers]]
            }
            all[String(s.id)] = entry
        }
        CFPreferencesSetAppValue("AppleSymbolicHotKeys" as CFString, all as CFDictionary, domain)
        CFPreferencesAppSynchronize(domain)
        // Makes the change take effect without logging out.
        let apply = Process()
        apply.executableURL = URL(
            fileURLWithPath: "/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings")
        apply.arguments = ["-u"]
        apply.standardOutput = FileHandle.nullDevice
        apply.standardError = FileHandle.nullDevice
        if (try? apply.run()) != nil { apply.waitUntilExit() }
    }

    private static func remembered() -> [Int] {
        guard let data = try? Data(contentsOf: rememberedURL) else { return [] }
        return (try? JSONSerialization.jsonObject(with: data) as? [Int]) ?? []
    }

    /// Turns off the built-in shortcuts that clash with Trug's. Returns what it turned off.
    static func turnOffClashes(with hotkeys: [Hotkey]) -> [SystemShortcut] {
        let found = clashes(with: hotkeys)
        guard !found.isEmpty else { return [] }
        setEnabled(found.map(\.id), false)
        let ids = Array(Set(remembered() + found.map(\.id))).sorted()
        try? FileManager.default.createDirectory(at: rememberedURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONSerialization.data(withJSONObject: ids).write(to: rememberedURL)
        return found
    }

    /// Turns back on the built-in shortcuts Trug turned off earlier. Returns what it restored.
    static func restore() -> [SystemShortcut] {
        let ids = remembered()
        guard !ids.isEmpty else { return [] }
        setEnabled(ids, true)
        try? FileManager.default.removeItem(at: rememberedURL)
        return known.filter { ids.contains($0.id) }
    }
}
