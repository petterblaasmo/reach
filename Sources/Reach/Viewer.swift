import AppKit
import AVFoundation
import CryptoKit
import Network
import ReachCore

/// The window that shows the shared Mac's screen. It has a connection of its own, open
/// only as long as the window is.
final class Viewer: NSObject, NSWindowDelegate {
    private let target: Target
    private let masterKey: SymmetricKey
    private let name: String
    private let onClose: () -> Void
    private let queue = DispatchQueue(label: "reach.viewer", qos: .userInteractive)
    private let screen = ScreenView()
    private let notice = NSTextField(wrappingLabelWithString: "")
    let window: NSWindow

    // Network queue only.
    private var link: Link?
    private var cipher: SessionCipher?
    private var pictures = PictureReceiver()
    private var generation = 0
    private var stopped = false
    private var visible = true
    private var unconfirmed = 0

    // Main thread only.
    private var showsPicture = false
    private var reconnecting = false
    var inControl = false {
        didSet { if inControl != oldValue { describe() } }
    }

    init(target: Target, masterKey: SymmetricKey, name: String, onClose: @escaping () -> Void) {
        self.target = target
        self.masterKey = masterKey
        self.name = name
        self.onClose = onClose
        let room = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1440, height: 900)
        let width = (min(room.width * 0.8, room.height * 0.8 * 16 / 9)).rounded()
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: (width * 9 / 16).rounded()),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        super.init()

        notice.textColor = .white
        notice.alignment = .center
        notice.font = .systemFont(ofSize: 15)
        notice.translatesAutoresizingMaskIntoConstraints = false
        screen.addSubview(notice)
        NSLayoutConstraint.activate([
            notice.centerXAnchor.constraint(equalTo: screen.centerXAnchor),
            notice.centerYAnchor.constraint(equalTo: screen.centerYAnchor),
            notice.widthAnchor.constraint(lessThanOrEqualTo: screen.widthAnchor, multiplier: 0.8),
        ])
        window.title = target.label
        window.contentView = screen
        window.contentMinSize = NSSize(width: 480, height: 270)
        window.collectionBehavior = .fullScreenPrimary
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        notice.stringValue = "Connecting to \(target.label)…"
    }

    func start() {
        queue.async { self.connect() }
    }

    func close() {
        window.close()
    }

    /// The shared Mac has started letting others see its screen, possibly after saying no.
    func screenAvailable() {
        queue.async {
            if self.link == nil { self.connect() }
        }
    }

    func windowWillClose(_ notification: Notification) {
        queue.async {
            self.stopped = true
            self.generation += 1
            self.link?.cancel()
            self.link = nil
            self.screen.pictures.flushAndRemoveImage()
        }
        onClose()
    }

    /// Nobody sees a window that's minimized or covered. Its pictures aren't confirmed
    /// until it's back, which makes the shared Mac stop sending them.
    func windowDidChangeOcclusionState(_ notification: Notification) {
        let visible = window.occlusionState.contains(.visible)
        queue.async {
            self.visible = visible
            guard visible else { return }
            while self.unconfirmed > 0 {
                self.unconfirmed -= 1
                self.send(.pictureArrived)
            }
        }
    }

    // MARK: Connection

    private func connect() {
        guard !stopped else { return }
        generation += 1
        let gen = generation
        link?.cancel()
        cipher = nil
        unconfirmed = 0
        pictures = PictureReceiver()

        let link = Link(NWConnection(to: target.endpoint, using: Wire.parameters()), queue: queue)
        self.link = link
        link.onFrame = { [weak self] frame in
            guard let self, gen == self.generation else { return }
            self.handle(frame)
        }
        link.onClose = { [weak self] _ in
            guard let self, gen == self.generation, !self.stopped else { return }
            self.interrupted("Can't reach \(self.target.label). Trying again…")
            self.queue.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, gen == self.generation else { return }
                self.connect()
            }
        }
        link.start()
        // As for the sender: finding a Mac by name never fails on its own.
        queue.asyncAfter(deadline: .now() + 6) { [weak self, weak link] in
            guard let self, let link, gen == self.generation, self.cipher == nil else { return }
            link.cancel()
        }
    }

    private func send(_ message: Message) {
        guard let link, let cipher else { return }
        link.send(cipher.seal(message))
    }

    private func handle(_ frame: Data) {
        guard let cipher else {
            guard frame.count == Wire.challengeSize else { link?.cancel(); return }
            self.cipher = SessionCipher(master: masterKey, challenge: frame, role: .sender)
            return send(.watch(name: name))
        }
        switch cipher.open(frame) {
        case .videoFormat(let format):
            if !pictures.use(format) { link?.cancel() }
        case .videoPart(let part, let last):
            switch pictures.add(part, last: last) {
            case .incomplete: break
            case .broken: link?.cancel()
            case .picture(let sample): show(sample)
            }
        case .screen(available: false):
            // Final: asking again wouldn't change the answer.
            generation += 1
            link?.cancel()
            link = nil
            screen.pictures.flushAndRemoveImage()
            interrupted("\(target.label) isn't showing its screen. Turn on Let Others See This Screen in Reach's menu there", gone: true)
        case nil:
            link?.cancel()
        default:
            break
        }
    }

    private func show(_ sample: CMSampleBuffer) {
        let layer = screen.pictures
        // After sleep, or if the decoder gave up, only a picture that stands alone helps.
        // A new connection starts with one.
        if layer.status == .failed || layer.requiresFlushToResumeDecoding {
            layer.flush()
            link?.cancel()
            return
        }
        layer.enqueue(sample)
        if visible { send(.pictureArrived) } else { unconfirmed += 1 }
        let size = CMSampleBufferGetFormatDescription(sample).map(CMVideoFormatDescriptionGetDimensions)
        DispatchQueue.main.async {
            if let size { self.fit(size) }
            guard !self.showsPicture || self.reconnecting else { return }
            self.showsPicture = true
            self.reconnecting = false
            self.notice.isHidden = true
            self.describe()
        }
    }

    // MARK: Window

    /// What's wrong is said in the middle of an empty window. A picture that's there
    /// already stays, and the title bar says it's an old one.
    private func interrupted(_ text: String, gone: Bool = false) {
        DispatchQueue.main.async {
            self.reconnecting = true
            if gone { self.showsPicture = false }
            self.notice.stringValue = text
            self.notice.isHidden = self.showsPicture
            self.describe()
        }
    }

    private func describe() {
        window.subtitle = !showsPicture ? ""
            : reconnecting ? "Reconnecting…"
            : inControl ? "You're in control. Double-tap right ⌘ to come back"
            : "Double-tap right ⌘ to take control"
    }

    /// Keeps the window in the shape of the shared Mac's screen.
    private func fit(_ size: CMVideoDimensions) {
        let shape = NSSize(width: Int(size.width), height: Int(size.height))
        guard window.contentAspectRatio != shape, shape.width > 0, shape.height > 0 else { return }
        window.contentAspectRatio = shape
        guard !window.styleMask.contains(.fullScreen) else { return }
        let width = screen.frame.width
        window.setContentSize(NSSize(width: width, height: (width * shape.height / shape.width).rounded()))
    }
}

/// Decodes and shows pictures in hardware, straight from what arrives.
private final class ScreenView: NSView {
    let pictures = AVSampleBufferDisplayLayer()

    init() {
        super.init(frame: .zero)
        pictures.videoGravity = .resizeAspect
        pictures.backgroundColor = .black
        layer = pictures
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError("not used")
    }
}
