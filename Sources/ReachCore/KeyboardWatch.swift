/// Notices when macOS keeps key presses away from the event tap. The system counts
/// every hardware key press, whoever gets to see it; if that count has moved since the
/// tap started and the tap has never been handed a key, the keys are going elsewhere.
public struct KeyboardWatch {
    /// A few presses, not one: a system shortcut is handled before any tap sees it.
    public static let threshold: UInt32 = 3

    private let start: UInt32
    private var seen = false

    public init(hidKeyDowns: UInt32) {
        start = hidKeyDowns
    }

    /// The tap was handed a key press or release.
    public mutating func sawKey() {
        seen = true
    }

    public func isBlind(hidKeyDowns: UInt32) -> Bool {
        !seen && hidKeyDowns &- start >= Self.threshold
    }
}
