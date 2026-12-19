import Foundation

/// Everything that crosses the wire. Input is sent as raw facts (key codes, deltas,
/// flags), so the shared Mac translates keys with its own keyboard layout.
public enum Message: Equatable {
    /// `pastes`: the sender can hand over its clipboard (`.clipboard`). `views`: it can
    /// show the shared Mac's screen. They travel as trailing bytes that older receivers
    /// never read, so they still accept the hello.
    case hello(name: String, pastes: Bool = false, views: Bool = false)
    /// Sender takes control (double-tapped right ⌘).
    case activate
    /// Sender gives control back; the receiver releases anything still held.
    case deactivate
    case move(dx: Float, dy: Float)
    case button(index: UInt8, down: Bool, clicks: UInt8, flags: UInt64)
    case scroll(dy: Int32, dx: Int32, continuous: Bool, phase: UInt8, momentum: UInt8)
    case key(code: UInt16, down: Bool, autorepeat: Bool, flags: UInt64)
    case modifiers(code: UInt16, flags: UInt64)
    /// Receiver → sender: someone else took control.
    case revoked(by: String)
    /// A trackpad gesture (pinch, rotate, swipe, smart zoom) as the sender's own
    /// serialized CGEvent. Gestures have no public API to build them from parts, so the
    /// event itself is replayed. Both Macs need the same major macOS version.
    case gesture(Data)
    /// Receiver → sender, only to a sender whose hello said it pastes: this Mac takes
    /// `.clipboard`. Older senders would treat an unknown message as a broken link.
    case pasteReady
    /// Text an app on the sender's Mac just pasted (a dictation app, say), to put on this
    /// Mac's clipboard ahead of the ⌘V that follows it.
    case clipboard(String)
    /// Receiver → sender, only to a sender whose hello said it views: whether this Mac
    /// lets others see its screen. Sent again when that changes.
    case screen(available: Bool)
    /// Opens a connection that carries the screen, in place of `hello`. Pictures get
    /// their own connection so a big one never holds up a key press.
    case watch(name: String)
    /// Receiver → viewer, ahead of the first picture and whenever the format changes.
    case videoFormat(VideoFormat)
    /// Receiver → viewer: a piece of a compressed picture, as many as it takes.
    case videoPart(Data, last: Bool)
    /// Viewer → receiver: a whole picture is here. `FramePacer` goes by these.
    case pictureArrived

    /// The most UTF-8 bytes `.clipboard` carries; a sealed frame must fit `Wire.maxFrame`.
    public static let maxClipboardBytes = 16_000
    /// The same for `.videoPart`.
    static let maxVideoBytes = 16_000

    public func encode() -> Data {
        var w = Writer()
        switch self {
        case .hello(let name, let pastes, let views):
            w.u8(1); w.string(name)
            if pastes || views { w.bool(pastes) }
            if views { w.bool(views) }
        case .activate:
            w.u8(2)
        case .deactivate:
            w.u8(3)
        case .move(let dx, let dy):
            w.u8(4); w.int(dx.bitPattern); w.int(dy.bitPattern)
        case .button(let index, let down, let clicks, let flags):
            w.u8(5); w.u8(index); w.bool(down); w.u8(clicks); w.int(flags)
        case .scroll(let dy, let dx, let continuous, let phase, let momentum):
            w.u8(6); w.int(dy); w.int(dx); w.bool(continuous); w.u8(phase); w.u8(momentum)
        case .key(let code, let down, let autorepeat, let flags):
            w.u8(7); w.int(code); w.bool(down); w.bool(autorepeat); w.int(flags)
        case .modifiers(let code, let flags):
            w.u8(8); w.int(code); w.int(flags)
        case .revoked(let by):
            w.u8(9); w.string(by)
        case .gesture(let data):
            w.u8(10); w.int(UInt16(clamping: data.count)); w.bytes(data.prefix(Int(UInt16.max)))
        case .pasteReady:
            w.u8(11)
        case .clipboard(let text):
            let bytes = Data(text.utf8.prefix(Self.maxClipboardBytes))
            w.u8(12); w.int(UInt16(bytes.count)); w.bytes(bytes)
        case .screen(let available):
            w.u8(13); w.bool(available)
        case .watch(let name):
            w.u8(14); w.string(name)
        case .videoFormat(let format):
            w.u8(15); w.u8(format.codec.rawValue); w.u8(UInt8(clamping: format.parameterSets.count))
            for set in format.parameterSets.prefix(255) { w.int(UInt16(clamping: set.count)); w.bytes(set.prefix(Int(UInt16.max))) }
        case .videoPart(let data, let last):
            w.u8(16); w.bool(last); w.int(UInt16(clamping: data.count)); w.bytes(data.prefix(Int(UInt16.max)))
        case .pictureArrived:
            w.u8(17)
        }
        return w.data
    }

    public static func decode(_ data: Data) -> Message? {
        var r = Reader(data)
        guard let tag = r.u8() else { return nil }
        switch tag {
        case 1:
            guard let name = r.string() else { return nil }
            return .hello(name: name, pastes: r.u8() == 1, views: r.u8() == 1)
        case 2:
            return .activate
        case 3:
            return .deactivate
        case 4:
            guard let dx = r.int(UInt32.self), let dy = r.int(UInt32.self) else { return nil }
            return .move(dx: Float(bitPattern: dx), dy: Float(bitPattern: dy))
        case 5:
            guard let index = r.u8(), let down = r.bool(), let clicks = r.u8(), let flags = r.int(UInt64.self) else { return nil }
            return .button(index: index, down: down, clicks: clicks, flags: flags)
        case 6:
            guard let dy = r.int(Int32.self), let dx = r.int(Int32.self), let continuous = r.bool(),
                  let phase = r.u8(), let momentum = r.u8() else { return nil }
            return .scroll(dy: dy, dx: dx, continuous: continuous, phase: phase, momentum: momentum)
        case 7:
            guard let code = r.int(UInt16.self), let down = r.bool(), let autorepeat = r.bool(),
                  let flags = r.int(UInt64.self) else { return nil }
            return .key(code: code, down: down, autorepeat: autorepeat, flags: flags)
        case 8:
            guard let code = r.int(UInt16.self), let flags = r.int(UInt64.self) else { return nil }
            return .modifiers(code: code, flags: flags)
        case 9:
            return r.string().map { .revoked(by: $0) }
        case 10:
            guard let n = r.int(UInt16.self), let bytes = r.bytes(Int(n)) else { return nil }
            return .gesture(bytes)
        case 11:
            return .pasteReady
        case 12:
            guard let n = r.int(UInt16.self), let bytes = r.bytes(Int(n)) else { return nil }
            return .clipboard(String(decoding: bytes, as: UTF8.self))
        case 13:
            return r.bool().map { .screen(available: $0) }
        case 14:
            return r.string().map { .watch(name: $0) }
        case 15:
            guard let codec = r.u8().flatMap(VideoFormat.Codec.init), let count = r.u8() else { return nil }
            var sets: [Data] = []
            for _ in 0..<count {
                guard let n = r.int(UInt16.self), let set = r.bytes(Int(n)) else { return nil }
                sets.append(set)
            }
            return .videoFormat(VideoFormat(codec: codec, parameterSets: sets))
        case 16:
            guard let last = r.bool(), let n = r.int(UInt16.self), let bytes = r.bytes(Int(n)) else { return nil }
            return .videoPart(bytes, last: last)
        case 17:
            return .pictureArrived
        default:
            return nil
        }
    }
}

struct Writer {
    private(set) var data = Data()

    mutating func u8(_ v: UInt8) { data.append(v) }
    mutating func bool(_ v: Bool) { data.append(v ? 1 : 0) }

    mutating func int<T: FixedWidthInteger>(_ v: T) {
        withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) }
    }

    mutating func bytes(_ d: Data) { data.append(d) }

    mutating func string(_ s: String) {
        let bytes = Array(s.utf8.prefix(255))
        u8(UInt8(bytes.count))
        data.append(contentsOf: bytes)
    }
}

struct Reader {
    private let bytes: [UInt8]
    private var i = 0

    init(_ data: Data) { bytes = [UInt8](data) }

    mutating func u8() -> UInt8? {
        guard i < bytes.count else { return nil }
        defer { i += 1 }
        return bytes[i]
    }

    mutating func bool() -> Bool? { u8().map { $0 != 0 } }

    mutating func int<T: FixedWidthInteger>(_: T.Type) -> T? {
        let n = MemoryLayout<T>.size
        guard i + n <= bytes.count else { return nil }
        var v = T.zero
        for k in 0..<n { v |= T(truncatingIfNeeded: bytes[i + k]) << (8 * k) }
        i += n
        return v
    }

    mutating func bytes(_ n: Int) -> Data? {
        guard i + n <= bytes.count else { return nil }
        defer { i += n }
        return Data(bytes[i..<i + n])
    }

    mutating func string() -> String? {
        guard let n = u8().map(Int.init), i + n <= bytes.count else { return nil }
        defer { i += n }
        return String(decoding: bytes[i..<i + n], as: UTF8.self)
    }
}
