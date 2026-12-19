import Foundation

/// Decides whether the next picture may go out. A picture that waits in a network queue
/// is old when it arrives and holds up every one behind it, so when the line can't keep
/// up, pictures are skipped instead of sent late.
///
/// The viewer confirms each picture, which gives away two things about the line: the
/// time it takes when nothing is queued, and how much it delivers per second. Together
/// they say how much can be underway before the rest only queues behind it.
public struct FramePacer {
    private struct Underway {
        var bytes: Int
        var sentAt: TimeInterval
        /// What had been delivered, and when that was, as this picture left.
        var delivered: Int
        var deliveredAt: TimeInterval
    }

    /// The queue that's tolerated. Wi-Fi comes and goes by some tens of milliseconds, and
    /// with nothing in reserve every hiccup would cost pictures.
    private static let slack: TimeInterval = 0.04

    private var underway: [Underway] = []
    private var bytesUnderway = 0
    private var delivered = 0
    private var deliveredAt: TimeInterval = 0
    private var quickest: TimeInterval?
    private var latest: TimeInterval = 0
    private var bytesPerSecond = 0.0

    public init() {}

    public func allows(_ now: TimeInterval) -> Bool {
        guard !underway.isEmpty else { return true }
        // Nothing confirmed yet, so nothing is known about the line.
        guard let quickest else { return false }
        var room = bytesPerSecond * (quickest + Self.slack)
        // The measured speed is only what was asked of the line. As long as nothing
        // queues up, it may well take more.
        if latest < quickest + Self.slack / 2 { room *= 2 }
        return Double(bytesUnderway) < room
    }

    public mutating func sent(_ bytes: Int, at now: TimeInterval) {
        // After a pause, the speed counts from here and not from the last delivery.
        if underway.isEmpty { deliveredAt = now }
        underway.append(Underway(bytes: bytes, sentAt: now, delivered: delivered, deliveredAt: deliveredAt))
        bytesUnderway += bytes
    }

    /// Pictures arrive in the order they were sent, so a confirmation is always for the
    /// oldest one.
    public mutating func arrived(_ now: TimeInterval) {
        guard !underway.isEmpty else { return }
        let picture = underway.removeFirst()
        bytesUnderway -= picture.bytes
        delivered += picture.bytes
        latest = now - picture.sentAt
        quickest = min(quickest ?? latest, latest)
        bytesPerSecond = Double(delivered - picture.delivered) / max(now - picture.deliveredAt, 0.0001)
        deliveredAt = now
    }
}
