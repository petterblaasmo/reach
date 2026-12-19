import AppKit
import IOKit.pwr_mgt
import ReachCore
import ScreenCaptureKit

/// Shows this Mac's main screen to one viewer, for as long as they watch. It works on a
/// queue of its own: starting to compress a picture can take a few milliseconds, which
/// the receiver's queue doesn't have while it replays someone's typing.
final class ScreenFeed: NSObject, SCStreamOutput, SCStreamDelegate {
    private struct Source: Equatable {
        var display: CGDirectDisplayID
        var width: Int
        var height: Int
    }

    /// 1440p. Compressing 4K takes longer than a picture lasts at 60 a second.
    private static let maxPixels = 2560.0 * 1440.0

    private let queue = DispatchQueue(label: "reach.screen", qos: .userInteractive)
    private let pictures: PictureSender
    private let onStopped: () -> Void
    private var stream: SCStream?
    private var source: Source?
    private var stopped = false
    private var awake: NSObjectProtocol?
    private var screensChanged: NSObjectProtocol?

    /// `onStopped` is called when someone stops the sharing from macOS's own menu. Both
    /// closures run on the feed's queue.
    init(send: @escaping (Message) -> Void, onStopped: @escaping () -> Void) {
        self.onStopped = onStopped
        pictures = PictureSender(queue: queue, send: send)
    }

    static var isAllowed: Bool { CGPreflightScreenCaptureAccess() }

    func start() {
        queue.async { self.begin() }
    }

    func stop() {
        queue.async { self.end() }
    }

    func pictureArrived() {
        queue.async { self.pictures.arrived() }
    }

    private func begin() {
        // A sleeping display has no picture to show.
        var assertion = IOPMAssertionID(0)
        IOPMAssertionDeclareUserActivity("Someone is watching the screen" as CFString, kIOPMUserActiveLocal, &assertion)
        awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleDisplaySleepDisabled],
                                                      reason: "Someone is watching the screen")
        screensChanged = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: nil
        ) { [weak self] _ in
            self?.queue.async { self?.followScreen() }
        }
        capture()
    }

    private func end() {
        stopped = true
        stream?.stopCapture()
        stream = nil
        pictures.stop()
        if let awake { ProcessInfo.processInfo.endActivity(awake) }
        if let screensChanged { NotificationCenter.default.removeObserver(screensChanged) }
        awake = nil
        screensChanged = nil
    }

    private func capture() {
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { [weak self] content, _ in
            guard let self else { return }
            self.queue.async { self.capture(content?.displays ?? []) }
        }
    }

    private func capture(_ displays: [SCDisplay]) {
        guard !stopped, stream == nil else { return }
        guard let source = Self.mainScreen(), let display = displays.first(where: { $0.displayID == source.display }) else {
            return retry()
        }
        let configuration = SCStreamConfiguration()
        configuration.width = source.width
        configuration.height = source.height
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        // What the encoder works in, so nothing is converted on the way.
        configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        // Has to match what the encoder puts in the stream, or everything looks washed out.
        configuration.colorSpaceName = CGColorSpace.sRGB
        configuration.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        // Two or three are held while waiting and being compressed; capture needs the rest.
        configuration.queueDepth = 5
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        } catch {
            return retry()
        }
        self.stream = stream
        self.source = source
        stream.startCapture { [weak self] error in
            guard let self, error != nil else { return }
            self.queue.async { self.ended(stream, byPerson: false) }
        }
    }

    /// Displays come and go, and change size.
    private func followScreen() {
        guard !stopped, let stream, Self.mainScreen() != source else { return }
        stream.stopCapture()
        self.stream = nil
        capture()
    }

    private func retry() {
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, !self.stopped, self.stream == nil else { return }
            self.capture()
        }
    }

    private func ended(_ stream: SCStream, byPerson: Bool) {
        guard !stopped, self.stream === stream else { return }
        self.stream = nil
        if byPerson { onStopped() } else { retry() }
    }

    private static func mainScreen() -> Source? {
        let display = CGMainDisplayID()
        guard let mode = CGDisplayCopyDisplayMode(display), mode.pixelWidth > 0, mode.pixelHeight > 0 else { return nil }
        let width = Double(mode.pixelWidth), height = Double(mode.pixelHeight)
        let scale = min(1, (maxPixels / (width * height)).squareRoot())
        // The encoder wants even numbers.
        return Source(display: display, width: Int(width * scale / 2) * 2, height: Int(height * scale / 2) * 2)
    }

    // MARK: ScreenCaptureKit

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        // It also reports that nothing changed, without a picture.
        guard !stopped, stream === self.stream,
              let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              info[.status] as? Int == SCFrameStatus.complete.rawValue,
              let picture = CMSampleBufferGetImageBuffer(sample) else { return }
        pictures.show(picture)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        let byPerson = (error as? SCStreamError)?.code == .userStopped
        queue.async { self.ended(stream, byPerson: byPerson) }
    }
}
