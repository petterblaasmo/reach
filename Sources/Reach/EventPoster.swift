import CoreGraphics
import ReachCore

/// Replays forwarded input on this Mac as if it came from its own hardware.
/// Called only from the receiver's serial queue.
final class EventPoster {
    /// Modifier bits plus the device bits that tell left from right ⌘/⌥/⇧/⌃.
    private static let modifierMask: UInt64 = 0x00FF_0000 | 0x0000_20FF

    private let source = CGEventSource(stateID: .hidSystemState)
    private var cursor = CGPoint.zero
    private var buttonsDown = Set<UInt8>()
    private var keysDown = Set<UInt16>()
    private var flags: CGEventFlags = []

    /// Starts from wherever the cursor is now (someone may have used the trackpad).
    func syncCursor() {
        cursor = CGEvent(source: nil)?.location ?? .zero
    }

    func handle(_ message: Message) {
        switch message {
        case .move(let dx, let dy):
            move(dx: CGFloat(dx), dy: CGFloat(dy))
        case .button(let index, let down, let clicks, let rawFlags):
            flags = Self.modifiers(rawFlags)
            button(index, down: down, clicks: clicks)
        case .scroll(let dy, let dx, let continuous, let phase, let momentum):
            scroll(dy: dy, dx: dx, continuous: continuous, phase: phase, momentum: momentum)
        case .key(let code, let down, let autorepeat, let rawFlags):
            key(code, down: down, autorepeat: autorepeat, flags: rawFlags)
        case .modifiers(let code, let rawFlags):
            flags = Self.modifiers(rawFlags)
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true) else { return }
            event.type = .flagsChanged
            event.flags = flags
            event.post(tap: .cghidEventTap)
        case .gesture(let data):
            guard let event = CGEvent(withDataAllocator: nil, data: data as CFData) else { return }
            // Gestures go to the window under the pointer, and the sender's timestamp
            // means nothing on this Mac's clock.
            event.location = cursor
            if let now = CGEvent(source: nil)?.timestamp { event.timestamp = now }
            event.post(tap: .cghidEventTap)
        case .hello, .activate, .deactivate, .revoked, .pasteReady, .clipboard,
             .screen, .watch, .videoFormat, .videoPart, .pictureArrived:
            break
        }
    }

    /// Lets go of everything, so a dropped connection or a handover never leaves
    /// ⌘ or a mouse button stuck down on the shared Mac.
    func releaseAll() {
        flags = []
        for index in buttonsDown { button(index, down: false, clicks: 1) }
        for code in keysDown { key(code, down: false, autorepeat: false, flags: 0) }
        if let event = CGEvent(keyboardEventSource: source, virtualKey: 0x37, keyDown: false) {
            event.type = .flagsChanged
            event.flags = []
            event.post(tap: .cghidEventTap)
        }
        buttonsDown.removeAll()
        keysDown.removeAll()
    }

    private static func modifiers(_ raw: UInt64) -> CGEventFlags {
        CGEventFlags(rawValue: raw & modifierMask)
    }

    private func move(dx: CGFloat, dy: CGFloat) {
        let previous = cursor
        cursor = clamp(CGPoint(x: cursor.x + dx, y: cursor.y + dy), from: previous)
        let (type, button): (CGEventType, CGMouseButton) =
            buttonsDown.contains(0) ? (.leftMouseDragged, .left)
            : buttonsDown.contains(1) ? (.rightMouseDragged, .right)
            : buttonsDown.isEmpty ? (.mouseMoved, .left)
            : (.otherMouseDragged, .center)
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: cursor, mouseButton: button) else { return }
        // Apps that read raw deltas (games, 3D views, drag thresholds) want them too.
        event.setIntegerValueField(.mouseEventDeltaX, value: Int64(dx.rounded()))
        event.setIntegerValueField(.mouseEventDeltaY, value: Int64(dy.rounded()))
        event.flags = flags
        event.post(tap: .cghidEventTap)
    }

    private func button(_ index: UInt8, down: Bool, clicks: UInt8) {
        let type: CGEventType
        let button: CGMouseButton
        switch index {
        case 0: (type, button) = (down ? .leftMouseDown : .leftMouseUp, .left)
        case 1: (type, button) = (down ? .rightMouseDown : .rightMouseUp, .right)
        default: (type, button) = (down ? .otherMouseDown : .otherMouseUp, .center)
        }
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: cursor, mouseButton: button) else { return }
        event.setIntegerValueField(.mouseEventButtonNumber, value: Int64(index))
        // The sender's click count, so double-click speed follows the person clicking.
        event.setIntegerValueField(.mouseEventClickState, value: Int64(max(clicks, 1)))
        event.flags = flags
        event.post(tap: .cghidEventTap)
        if down { buttonsDown.insert(index) } else { buttonsDown.remove(index) }
    }

    private func scroll(dy: Int32, dx: Int32, continuous: Bool, phase: UInt8, momentum: UInt8) {
        guard let event = CGEvent(scrollWheelEvent2Source: source, units: continuous ? .pixel : .line,
                                  wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0) else { return }
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: continuous ? 1 : 0)
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase))
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(momentum))
        event.location = cursor
        event.flags = flags
        event.post(tap: .cghidEventTap)
    }

    private func key(_ code: UInt16, down: Bool, autorepeat: Bool, flags rawFlags: UInt64) {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { return }
        // Per-key bits (fn, numeric pad on arrows) come along; they matter for arrow keys.
        event.flags = CGEventFlags(rawValue: rawFlags & (Self.modifierMask | CGEventFlags.maskNumericPad.rawValue))
        event.setIntegerValueField(.keyboardEventAutorepeat, value: autorepeat ? 1 : 0)
        event.post(tap: .cghidEventTap)
        if down { keysDown.insert(code) } else { keysDown.remove(code) }
    }

    /// Keeps the cursor on a screen: free movement between displays, but it stops at
    /// the outer edges instead of drifting off into nowhere.
    private func clamp(_ point: CGPoint, from previous: CGPoint) -> CGPoint {
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &ids, &count)
        let screens = ids.prefix(Int(count)).map(CGDisplayBounds)
        if screens.contains(where: { $0.contains(point) }) { return point }
        guard let screen = screens.first(where: { $0.contains(previous) }) ?? screens.first else { return point }
        return CGPoint(x: min(max(point.x, screen.minX), screen.maxX - 1),
                       y: min(max(point.y, screen.minY), screen.maxY - 1))
    }
}
