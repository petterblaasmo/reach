import AppKit
import Carbon.HIToolbox
import CryptoKit
import Network
import ReachCore

/// Why this Mac's typing can't be forwarded. The tap still gets the pointer in each
/// case, so taking control anyway would send the mouse to the shared Mac and leave the
/// keyboard here.
enum KeyboardBlock: Equatable {
    /// Reach isn't allowed under Input Monitoring.
    case notAllowed
    /// Allowed, but no key presses arrive. macOS applies a new grant when the app reopens.
    case notArriving
    /// Another app holds the keyboard for a password field (secure input).
    case secureInput(holder: String?)

    var message: String {
        switch self {
        case .notAllowed:
            return "Reach can't see your keyboard, so control stays here. Allow Reach under Input Monitoring in Privacy & Security, then quit and reopen it"
        case .notArriving:
            return "Reach can't see your keyboard, so control stays here. Quit and reopen Reach"
        case .secureInput(let holder):
            let app = holder ?? "Another app"
            return "\(app) is holding the keyboard for a password field, so control stays here. Click out of that field, then double-tap right ⌘ again"
        }
    }
}

enum Target: Equatable {
    case service(String)
    case address(String, UInt16)

    init?(stored: String) {
        if stored.hasPrefix("svc:") {
            self = .service(String(stored.dropFirst(4)))
        } else if stored.hasPrefix("addr:"), let colon = stored.lastIndex(of: ":"),
                  let port = UInt16(stored[stored.index(after: colon)...]) {
            self = .address(String(stored[stored.index(stored.startIndex, offsetBy: 5)..<colon]), port)
        } else {
            return nil
        }
    }

    /// Parses what someone types: "192.168.1.20", "macbook.local" or "host:port".
    init?(typed: String) {
        let text = typed.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        if let colon = text.lastIndex(of: ":"), let port = UInt16(text[text.index(after: colon)...]) {
            self = .address(String(text[..<colon]), port)
        } else {
            self = .address(text, Wire.port)
        }
    }

    var stored: String {
        switch self {
        case .service(let name): return "svc:\(name)"
        case .address(let host, let port): return "addr:\(host):\(port)"
        }
    }

    var label: String {
        switch self {
        case .service(let name): return name
        case .address(let host, let port): return port == Wire.port ? host : "\(host):\(port)"
        }
    }

    var endpoint: NWEndpoint {
        switch self {
        case .service(let name):
            return .service(name: name, type: Wire.serviceType, domain: "local.", interface: nil)
        case .address(let host, let port):
            return .hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!)
        }
    }
}

/// Runs on each person's own Mac: watches for the double-tap, and while active swallows
/// local input and forwards it to the shared Mac.
final class Sender {
    struct Status {
        var text: String
        var connected: Bool
        var active: Bool
        var blocked: KeyboardBlock?
    }

    private let masterKey: SymmetricKey
    private let name: String
    private let onStatus: (Status) -> Void
    private let onDiscovered: ([String]) -> Void
    private let onScreen: (Bool) -> Void
    private let queue = DispatchQueue(label: "reach.sender", qos: .userInteractive)

    // Shared between the tap thread and the network queue; guarded by `lock`.
    private let lock = NSLock()
    private var link: Link?
    private var cipher: SessionCipher?
    private var active = false
    private var stopped = false
    private var tap: CFMachPort?
    private var tapLoop: CFRunLoop?
    private var peerLabel = "the shared Mac"
    /// The shared Mac said it takes `.clipboard`, so pastes and fn+space are handled.
    private var canPaste = false

    // Network queue only.
    private var target: Target?
    private var pending: Link?
    private var generation = 0
    private var browser: NWBrowser?
    private var helloSentAt: Date?

    // Tap thread only.
    private var doubleTap = DoubleTap()
    private var anchor = CGPoint.zero
    private var watch = KeyboardWatch(hidKeyDowns: 0)
    private var watchdog: CFRunLoopTimer?
    private var keptHere = Set<Int64>()

    init(masterKey: SymmetricKey, name: String,
         onStatus: @escaping (Status) -> Void,
         onDiscovered: @escaping ([String]) -> Void,
         onScreen: @escaping (_ available: Bool) -> Void) {
        self.masterKey = masterKey
        self.name = name
        self.onStatus = onStatus
        self.onDiscovered = onDiscovered
        self.onScreen = onScreen
    }

    func start() {
        let thread = Thread { [weak self] in self?.runTap() }
        thread.name = "reach.tap"
        thread.qualityOfService = .userInteractive
        thread.start()
        queue.async { self.browse() }
    }

    func connect(to target: Target) {
        queue.async {
            self.target = target
            self.open()
        }
    }

    func stop() {
        lock.lock()
        stopped = true
        let wasActive = active
        if active {
            active = false
            sendLocked(.deactivate)
        }
        let tap = self.tap
        let loop = tapLoop
        lock.unlock()
        if wasActive { Self.releaseCursor() }
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let loop { CFRunLoopStop(loop) }
        queue.sync {
            generation += 1
            pending?.cancel()
            browser?.cancel()
        }
    }

    // MARK: Network

    private func browse() {
        let browser = NWBrowser(for: .bonjour(type: Wire.serviceType, domain: nil), using: NWParameters())
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let names = results.compactMap { result -> String? in
                if case .service(let name, _, _, _) = result.endpoint { return name }
                return nil
            }.sorted()
            DispatchQueue.main.async { self?.onDiscovered(names) }
        }
        browser.start(queue: queue)
        self.browser = browser
    }

    private func open() {
        guard let target, !isStopped else { return }
        generation += 1
        let gen = generation
        pending?.cancel()
        disconnectLocked()
        lock.lock()
        peerLabel = target.label
        lock.unlock()
        report("Connecting to \(target.label)…")

        let link = Link(NWConnection(to: target.endpoint, using: Wire.parameters()), queue: queue)
        pending = link
        var cipher: SessionCipher?
        link.onFrame = { [weak self, weak link] frame in
            guard let self, let link, gen == self.generation else { return }
            if cipher == nil {
                guard frame.count == Wire.challengeSize else { return link.cancel() }
                let session = SessionCipher(master: self.masterKey, challenge: frame, role: .sender)
                cipher = session
                self.lock.lock()
                self.link = link
                self.cipher = session
                self.sendLocked(.hello(name: self.name, pastes: true, views: true))
                self.lock.unlock()
                self.helloSentAt = Date()
                self.report("Connected to \(target.label). Double-tap right ⌘ to take control")
                return
            }
            self.lock.lock()
            let message = self.cipher?.open(frame)
            self.lock.unlock()
            switch message {
            case .revoked(let by):
                self.release("\(by) took over. Double-tap right ⌘ to take it back")
            case .pasteReady:
                self.lock.lock()
                self.canPaste = true
                self.lock.unlock()
            case .screen(let available):
                DispatchQueue.main.async { self.onScreen(available) }
            case nil:
                link.cancel()
            default:
                break
            }
        }
        link.onClose = { [weak self] _ in
            guard let self, gen == self.generation else { return }
            let wasActive = self.disconnectLocked()
            if wasActive { Self.releaseCursor() }
            DispatchQueue.main.async { self.onScreen(false) }
            // The receiver hangs up right after our hello when the keys differ.
            if let sent = self.helloSentAt, Date().timeIntervalSince(sent) < 1 {
                self.report("\(target.label) rejected the shared key. Check it on both Macs")
            } else {
                self.report("Can't reach \(target.label). Retrying… If this keeps up, allow Reach under Local Network in Privacy & Security")
            }
            self.helloSentAt = nil
            self.queue.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, gen == self.generation else { return }
                self.open()
            }
        }
        link.start()
        // Bonjour resolution never fails on its own (it keeps waiting, e.g. when Local
        // Network access is denied), so give up after a while and start over.
        queue.asyncAfter(deadline: .now() + 6) { [weak self, weak link] in
            guard let self, let link, gen == self.generation, !self.isConnected else { return }
            link.cancel()
        }
    }

    /// Returns whether control was active.
    @discardableResult
    private func disconnectLocked() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let wasActive = active
        active = false
        link = nil
        cipher = nil
        canPaste = false
        return wasActive
    }

    private func release(_ text: String) {
        lock.lock()
        let wasActive = active
        active = false
        lock.unlock()
        if wasActive { Self.releaseCursor() }
        report(text)
    }

    private var isConnected: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cipher != nil
    }

    private var isActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return active
    }

    private var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    /// Caller holds `lock`, which keeps sequence numbers and send order in step.
    private func sendLocked(_ message: Message) {
        guard let link, let cipher else { return }
        link.send(cipher.seal(message))
    }

    private func report(_ text: String, blocked: KeyboardBlock? = nil) {
        // Say it before the first attempt too, not only once taking control has failed.
        let text = blocked == nil && !CGPreflightListenEventAccess()
            ? "\(text). Allow Reach under Input Monitoring in Privacy & Security to forward typing"
            : text
        lock.lock()
        let status = Status(text: text, connected: cipher != nil, active: active, blocked: blocked)
        lock.unlock()
        DispatchQueue.main.async { self.onStatus(status) }
    }

    // MARK: Event tap

    private func runTap() {
        var types: [UInt32] = [
            CGEventType.keyDown, .keyUp, .flagsChanged, .mouseMoved,
            .leftMouseDown, .leftMouseUp, .leftMouseDragged,
            .rightMouseDown, .rightMouseUp, .rightMouseDragged,
            .otherMouseDown, .otherMouseUp, .otherMouseDragged, .scrollWheel,
        ].map(\.rawValue)
        types += Self.gestureTypes.map { $0 }
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1)) }
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        var created: CFMachPort?
        var told = false
        while created == nil {
            if isStopped { return }
            // At the HID level, ahead of other apps' session taps, so a key remapper
            // can't take the keys first.
            created = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: mask, callback: tapCallback, userInfo: refcon)
            if created == nil {
                if !told {
                    report("Allow Reach under Accessibility and Input Monitoring in Privacy & Security")
                    told = true
                }
                Thread.sleep(forTimeInterval: 2)
            }
        }
        guard let tap = created else { return }
        if told { report("Ready. Pick the shared Mac in this menu") }
        watch = KeyboardWatch(hidKeyDowns: Self.hidKeyDowns())

        lock.lock()
        self.tap = tap
        tapLoop = CFRunLoopGetCurrent()
        lock.unlock()
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        CFRunLoopRun()
    }

    fileprivate func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            lock.lock()
            let tap = self.tap
            lock.unlock()
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        if type == .keyDown || type == .keyUp { watch.sawKey() }
        if doubleTap.feed(type, event) {
            toggle()
            return nil
        }
        // Read before taking the lock: the pasteboard is another process.
        let pasted = Self.isAppPaste(type, event) ? NSPasteboard.general.string(forType: .string) : nil
        var tooLong = false
        // Declared ahead of the unlock below, so it runs after it: report takes the lock.
        defer {
            if tooLong {
                report("That paste was too long to send to \(peerLabelNow), so it got what's on its own clipboard")
            }
        }
        lock.lock()
        defer { lock.unlock() }
        guard active else { return Unmanaged.passUnretained(event) }
        if canPaste, keepsHere(type, event) { return Unmanaged.passUnretained(event) }
        guard let message = Self.message(type, event) else { return nil }
        if case .move = message { pinCursor(event.location) }
        if canPaste, let pasted {
            if pasted.utf8.count <= Message.maxClipboardBytes {
                // Same ordered link as the key, so it's on the clipboard before the ⌘V lands.
                sendLocked(.clipboard(pasted))
            } else {
                tooLong = true
            }
        }
        sendLocked(message)
        return nil
    }

    private var peerLabelNow: String {
        lock.lock()
        defer { lock.unlock() }
        return peerLabel
    }

    /// fn, and space while fn is down, stay on this Mac so a dictation app here (Snakk
    /// listens for fn+space) records with this Mac's microphone; its paste then follows
    /// as `.clipboard`. fn isn't forwarded either: pressed alone on the shared Mac it
    /// would open the emoji picker. Other keys still carry the fn flag across, so
    /// fn+arrow and fn+delete work there. Tap thread only, under `lock`.
    private func keepsHere(_ type: CGEventType, _ event: CGEvent) -> Bool {
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        switch type {
        case .flagsChanged:
            return code == kVK_Function
        case .keyDown:
            guard code == kVK_Space, event.flags.contains(.maskSecondaryFn) || keptHere.contains(code) else { return false }
            keptHere.insert(code)
            return true
        case .keyUp:
            return keptHere.remove(code) != nil
        default:
            return false
        }
    }

    /// ⌘V posted by an app on this Mac, not typed: typed keys carry no process id. A
    /// typed ⌘V pastes the shared Mac's own clipboard, as before.
    private static func isAppPaste(_ type: CGEventType, _ event: CGEvent) -> Bool {
        type == .keyDown
            && event.getIntegerValueField(.keyboardEventKeycode) == kVK_ANSI_V
            && event.flags.contains(.maskCommand)
            && event.getIntegerValueField(.eventSourceUnixProcessID) != 0
    }

    private func toggle() {
        let block = keyboardBlock()
        lock.lock()
        let connected = cipher != nil
        let wasActive = active
        if active {
            active = false
            sendLocked(.deactivate)
        } else if connected, block == nil {
            active = true
            sendLocked(.activate)
        }
        let nowActive = active
        let peer = peerLabel
        lock.unlock()

        if nowActive {
            Self.captureCursor(&anchor)
            Self.play("Tink")
            report("Controlling \(peer). Double-tap right ⌘ to come back")
            watchKeyboard()
        } else if wasActive {
            Self.releaseCursor()
            Self.play("Pop")
            report("Connected to \(peer). Double-tap right ⌘ to take control")
        } else if connected, let block {
            Self.play("Funk")
            report(block.message, blocked: block)
        } else {
            Self.play("Funk")
            report("Not connected to the shared Mac yet")
        }
    }

    // MARK: Keyboard check

    /// Why typing can't be forwarded right now, if it can't. Tap thread only.
    private func keyboardBlock() -> KeyboardBlock? {
        if IsSecureEventInputEnabled() { return .secureInput(holder: Self.secureInputHolder()) }
        guard watch.isBlind(hidKeyDowns: Self.hidKeyDowns()) else { return nil }
        return CGPreflightListenEventAccess() ? .notArriving : .notAllowed
    }

    /// Keeps checking while in control: the first keys may only be typed now, and a
    /// password prompt can take the keyboard at any moment.
    private func watchKeyboard() {
        if let watchdog { CFRunLoopTimerInvalidate(watchdog) }
        let timer = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent() + 0.25, 0.25, 0, 0) { [weak self] timer in
            guard let self, self.isActive else { return CFRunLoopTimerInvalidate(timer) }
            guard let block = self.keyboardBlock() else { return }
            CFRunLoopTimerInvalidate(timer)
            self.handBack(block)
        }
        watchdog = timer
        CFRunLoopAddTimer(CFRunLoopGetCurrent(), timer, .commonModes)
    }

    private func handBack(_ block: KeyboardBlock) {
        lock.lock()
        let wasActive = active
        if active {
            active = false
            sendLocked(.deactivate)
        }
        lock.unlock()
        guard wasActive else { return }
        Self.releaseCursor()
        Self.play("Funk")
        report(block.message, blocked: block)
    }

    /// Hardware key presses since the window server started, seen by a tap or not.
    private static func hidKeyDowns() -> UInt32 {
        CGEventSource.counterForEventType(.hidSystemState, eventType: .keyDown)
    }

    /// macOS's own record of who turned secure input on. It can name the wrong process
    /// when a background app did it, so it's only ever shown as a hint.
    private static func secureInputHolder() -> String? {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              let pid = session["kCGSSessionSecureInputPID"] as? NSNumber else { return nil }
        return NSRunningApplication(processIdentifier: pid.int32Value)?.localizedName
    }

    /// Trackpad gestures by raw event type (rotate, begin/end gesture, gesture, magnify,
    /// swipe, smart magnify, pressure). Forwarded while active, and swallowed so the
    /// local Mac doesn't zoom or switch Spaces at the same time.
    private static let gestureTypes: Set<UInt32> = [18, 19, 20, 29, 30, 31, 32, 34]

    private static func message(_ type: CGEventType, _ event: CGEvent) -> Message? {
        switch type {
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            return .move(dx: Float(event.getDoubleValueField(.mouseEventDeltaX)),
                         dy: Float(event.getDoubleValueField(.mouseEventDeltaY)))
        case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp:
            return .button(index: UInt8(clamping: event.getIntegerValueField(.mouseEventButtonNumber)),
                           down: type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown,
                           clicks: UInt8(clamping: event.getIntegerValueField(.mouseEventClickState)),
                           flags: event.flags.rawValue)
        case .scrollWheel:
            let continuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
            let dy = event.getIntegerValueField(continuous ? .scrollWheelEventPointDeltaAxis1 : .scrollWheelEventDeltaAxis1)
            let dx = event.getIntegerValueField(continuous ? .scrollWheelEventPointDeltaAxis2 : .scrollWheelEventDeltaAxis2)
            return .scroll(dy: Int32(clamping: dy), dx: Int32(clamping: dx), continuous: continuous,
                           phase: UInt8(clamping: event.getIntegerValueField(.scrollWheelEventScrollPhase)),
                           momentum: UInt8(clamping: event.getIntegerValueField(.scrollWheelEventMomentumPhase)))
        case .keyDown, .keyUp:
            return .key(code: UInt16(clamping: event.getIntegerValueField(.keyboardEventKeycode)),
                        down: type == .keyDown,
                        autorepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
                        flags: event.flags.rawValue)
        case .flagsChanged:
            return .modifiers(code: UInt16(clamping: event.getIntegerValueField(.keyboardEventKeycode)),
                              flags: event.flags.rawValue)
        default:
            guard gestureTypes.contains(type.rawValue), let data = event.data as Data? else { return nil }
            return .gesture(data)
        }
    }

    // MARK: Local cursor

    private static func captureCursor(_ anchor: inout CGPoint) {
        anchor = CGEvent(source: nil)?.location ?? .zero
        CGAssociateMouseAndMouseCursorPosition(0)
        SystemShortcuts.suspendSoon()
    }

    /// Detaching the cursor is only guaranteed for the frontmost app, and Reach lives in
    /// the menu bar, so if the local cursor drifts anyway it's put back. Re-detaching
    /// right after the warp skips macOS's 0.25 s input pause that follows a warp.
    private func pinCursor(_ location: CGPoint) {
        guard abs(location.x - anchor.x) > 0.5 || abs(location.y - anchor.y) > 0.5 else { return }
        CGWarpMouseCursorPosition(anchor)
        CGAssociateMouseAndMouseCursorPosition(0)
    }

    private static func releaseCursor() {
        CGAssociateMouseAndMouseCursorPosition(1)
        SystemShortcuts.restoreSoon()
    }

    private static func play(_ sound: String) {
        DispatchQueue.main.async { NSSound(named: sound)?.play() }
    }
}

private func tapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                         refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    return Unmanaged<Sender>.fromOpaque(refcon).takeUnretainedValue().handle(type, event)
}

/// Two clean taps of right ⌘ within 350 ms. Anything pressed in between (a shortcut
/// like ⌘C) cancels it, so normal ⌘ use never toggles.
struct DoubleTap {
    private static let window: TimeInterval = 0.35
    private static let rightCommandKey: Int64 = 54
    private static let rightCommandBit: UInt64 = 0x10
    private static let otherModifiers: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskSecondaryFn]

    private var pressedAt: TimeInterval?
    private var cleanReleaseAt: TimeInterval?
    private var dirty = false

    /// Returns true when this event completes a double tap.
    mutating func feed(_ type: CGEventType, _ event: CGEvent) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        switch type {
        case .flagsChanged:
            guard event.getIntegerValueField(.keyboardEventKeycode) == Self.rightCommandKey else {
                reset()
                return false
            }
            let down = event.flags.rawValue & Self.rightCommandBit != 0
            if down {
                if !event.flags.intersection(Self.otherModifiers).isEmpty {
                    reset()
                    return false
                }
                if let release = cleanReleaseAt, now - release < Self.window {
                    reset()
                    return true
                }
                pressedAt = now
                dirty = false
            } else {
                if let pressed = pressedAt, !dirty, now - pressed < Self.window {
                    cleanReleaseAt = now
                } else {
                    cleanReleaseAt = nil
                }
                pressedAt = nil
            }
        case .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel:
            dirty = true
            cleanReleaseAt = nil
        default:
            break
        }
        return false
    }

    private mutating func reset() {
        pressedAt = nil
        cleanReleaseAt = nil
        dirty = false
    }
}
