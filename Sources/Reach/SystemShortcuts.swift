import CoreGraphics
import Foundation

// Private SkyLight calls (also used by AltTab). The window server handles system
// shortcuts like ⌘⇥ before any event tap sees the keys, so the only way to forward
// them is to switch them off locally while in control.
@_silgen_name("CGSIsSymbolicHotKeyEnabled")
private func CGSIsSymbolicHotKeyEnabled(_ hotKey: Int32) -> Bool

@_silgen_name("CGSSetSymbolicHotKeyEnabled")
@discardableResult
private func CGSSetSymbolicHotKeyEnabled(_ hotKey: Int32, _ enabled: Bool) -> CGError

/// Turns this Mac's system shortcuts off while it controls the shared Mac, and back on
/// afterwards. Only shortcuts that were on get touched, so ones the user disabled in
/// Keyboard Shortcuts stay disabled. Thread-safe.
enum SystemShortcuts {
    private static let ids: [Int32] = [
        1, 2, 6, 27,                    // ⌘⇥, ⌘⇧⇥, ⌘`, next window
        28, 29, 30, 31, 184,            // screenshots, ⌘⇧5
        32, 33, 34, 35, 36, 37,         // Mission Control, app windows, show desktop
        52,                             // ⌥⌘D Dock
        60, 61,                         // input source
        64, 65,                         // Spotlight, Finder search
        79, 80, 81, 82,                 // move between Spaces
        118, 119, 120, 121, 122, 123, 124, 125, 126, // ⌃1…⌃9 desktops
        160, 163,                       // Launchpad, Notification Center
    ]

    /// Persisted so a crash while in control doesn't leave the shortcuts off.
    private static let defaultsKey = "suspendedShortcuts"
    private static let lock = NSLock()

    /// Off the input thread: ~30 window server round trips would delay the first
    /// forwarded event by tens of milliseconds.
    private static let queue = DispatchQueue(label: "reach.shortcuts", qos: .userInitiated)

    static func suspendSoon() {
        queue.async { suspend() }
    }

    static func restoreSoon() {
        queue.async { restore() }
    }

    static func suspend() {
        lock.lock()
        defer { lock.unlock() }
        guard UserDefaults.standard.array(forKey: defaultsKey) == nil else { return }
        let enabled = ids.filter { CGSIsSymbolicHotKeyEnabled($0) }
        UserDefaults.standard.set(enabled.map(Int.init), forKey: defaultsKey)
        for id in enabled { CGSSetSymbolicHotKeyEnabled(id, false) }
    }

    /// Also called at launch, to undo a session that ended in a crash.
    static func restore() {
        lock.lock()
        defer { lock.unlock() }
        guard let suspended = UserDefaults.standard.array(forKey: defaultsKey) as? [Int] else { return }
        for id in suspended { CGSSetSymbolicHotKeyEnabled(Int32(id), true) }
        UserDefaults.standard.removeObject(forKey: defaultsKey)
    }
}
