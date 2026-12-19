import Foundation

/// Starting at login is a per-user LaunchAgent that points at this executable.
/// It needs no helper app and no special entitlement, and removing the file undoes it.
enum LoginItem {
    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(copistaBundleID).plist")
    }

    static var isEnabled: Bool { FileManager.default.fileExists(atPath: plistURL.path) }

    /// A freshly downloaded app that has not been moved yet runs from a random read-only
    /// location that changes on every launch, so a login item pointing there would break.
    static var isTranslocated: Bool { (Bundle.main.executablePath ?? "").contains("/AppTranslocation/") }

    static func enable() throws {
        guard !isTranslocated else {
            throw NSError(
                domain: copistaBundleID, code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Move Copista to the Applications folder and open it from there first."])
        }
        let executable = Bundle.main.executablePath ?? CommandLine.arguments[0]
        let plist: [String: Any] = [
            "Label": copistaBundleID,
            "ProgramArguments": [executable],
            "RunAtLoad": true,
            // Restart after a crash, but not after Quit (exit code 0).
            "KeepAlive": ["SuccessfulExit": false],
            "LimitLoadToSessionType": "Aqua",
            "ProcessType": "Interactive",
            "AssociatedBundleIdentifiers": copistaBundleID,
        ]
        try FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: plistURL)
    }

    static func disable() {
        try? FileManager.default.removeItem(at: plistURL)
    }
}
