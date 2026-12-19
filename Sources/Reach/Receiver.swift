import AppKit
import CryptoKit
import Network
import ReachCore

/// Runs on the shared Mac: accepts controllers, lets the one who activated last drive,
/// and shows the screen to those who ask when that's allowed.
final class Receiver {
    struct Status {
        var text: String
        var controller: String?
        var viewers: [String]
    }

    private final class Session {
        let link: Link
        let cipher: SessionCipher
        var name: String?
        /// Its hello said it can show the screen, so it wants to know when it can.
        var views = false
        /// Opened with `watch`: it gets pictures and can't control anything.
        var watches = false
        var feed: ScreenFeed?

        init(link: Link, cipher: SessionCipher) {
            self.link = link
            self.cipher = cipher
        }

        func send(_ message: Message) {
            link.send(cipher.seal(message))
        }
    }

    private let queue = DispatchQueue(label: "reach.receiver", qos: .userInteractive)
    private let masterKey: SymmetricKey
    private let name: String
    private let onStatus: (Status) -> Void
    private let poster = EventPoster()
    private var listener: NWListener?
    private var sessions: [Session] = []
    private weak var controller: Session?
    private var stopped = false
    private var note: String?
    private var showsScreen: Bool

    init(masterKey: SymmetricKey, name: String, showsScreen: Bool, onStatus: @escaping (Status) -> Void) {
        self.masterKey = masterKey
        self.name = name
        self.showsScreen = showsScreen
        self.onStatus = onStatus
    }

    func start() {
        queue.async { self.listen() }
    }

    /// Takes effect at once: whoever is watching is cut off when it's turned off.
    func setShowsScreen(_ shows: Bool) {
        queue.async {
            // Reported either way: the status also says when the permission is missing.
            defer { self.report() }
            guard shows != self.showsScreen else { return }
            self.showsScreen = shows
            for session in self.sessions where session.views { session.send(.screen(available: shows)) }
            if !shows { self.sessions.filter(\.watches).forEach(self.turnAway) }
        }
    }

    func stop() {
        queue.sync {
            stopped = true
            if controller != nil { poster.releaseAll() }
            listener?.cancel()
            sessions.forEach {
                $0.feed?.stop()
                $0.link.cancel()
            }
            sessions.removeAll()
        }
    }

    private func listen() {
        guard !stopped else { return }
        do {
            let listener = try NWListener(using: Wire.parameters(), on: NWEndpoint.Port(rawValue: Wire.port)!)
            listener.service = NWListener.Service(name: name, type: Wire.serviceType)
            listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    self.report()
                case .failed(let error):
                    self.retryListen("Can't listen on port \(Wire.port): \(error.localizedDescription)")
                default:
                    break
                }
            }
            listener.start(queue: queue)
            self.listener = listener
        } catch {
            retryListen("Can't listen on port \(Wire.port): \(error.localizedDescription)")
        }
    }

    private func retryListen(_ message: String) {
        listener?.cancel()
        listener = nil
        note = message
        report()
        queue.asyncAfter(deadline: .now() + 3) { [weak self] in self?.listen() }
    }

    private func accept(_ connection: NWConnection) {
        guard !stopped else { return connection.cancel() }
        let challenge = Keys.randomChallenge()
        let link = Link(connection, queue: queue)
        let session = Session(link: link, cipher: SessionCipher(master: masterKey, challenge: challenge, role: .receiver))
        sessions.append(session)
        link.onReady = { link.send(challenge) }
        link.onFrame = { [weak self, weak session] frame in
            guard let self, let session else { return }
            self.handle(frame, from: session)
        }
        link.onClose = { [weak self, weak session] _ in
            guard let self, let session else { return }
            self.drop(session)
        }
        link.start()
        // A peer that can't prove it knows the key within 5 s is shown the door.
        queue.asyncAfter(deadline: .now() + 5) { [weak session] in
            if let session, session.name == nil { session.link.cancel() }
        }
    }

    private func handle(_ frame: Data, from session: Session) {
        guard let message = session.cipher.open(frame) else {
            note = "Rejected \(Self.describe(session.link.connection.endpoint)): the shared key doesn't match"
            report()
            return session.link.cancel()
        }
        guard session.name != nil else {
            switch message {
            case .hello(let name, let pastes, let views):
                session.name = name
                session.views = views
                if pastes { session.send(.pasteReady) }
                if views { session.send(.screen(available: showsScreen)) }
            case .watch(let name):
                session.name = name
                session.watches = true
                watch(session)
            default:
                return session.link.cancel()
            }
            note = nil
            return report()
        }
        if session.watches {
            if case .pictureArrived = message { session.feed?.pictureArrived() }
            return
        }
        switch message {
        case .activate:
            if let previous = controller, previous !== session {
                previous.send(.revoked(by: session.name ?? "Someone"))
            }
            poster.releaseAll()
            poster.syncCursor()
            controller = session
            report()
        case .deactivate:
            if controller === session {
                poster.releaseAll()
                controller = nil
                report()
            }
        case .clipboard(let text):
            // Set here, on the queue, so it's in place before the ⌘V behind it is posted.
            if controller === session {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
        case .hello, .revoked, .pasteReady:
            break
        default:
            if controller === session { poster.handle(message) }
        }
    }

    private func watch(_ session: Session) {
        guard showsScreen else { return turnAway(session) }
        let feed = ScreenFeed(send: { [weak self, weak session] message in
            self?.queue.async {
                // A picture may still be on its way here after the viewer was turned away.
                guard let session, session.feed != nil else { return }
                session.send(message)
            }
        }, onStopped: { [weak self, weak session] in
            self?.queue.async {
                guard let self, let session else { return }
                self.turnAway(session)
                self.report()
            }
        })
        session.feed = feed
        feed.start()
    }

    /// Says no and leaves it to the viewer to hang up, so the answer gets there.
    private func turnAway(_ session: Session) {
        session.feed?.stop()
        session.feed = nil
        session.send(.screen(available: false))
    }

    private func drop(_ session: Session) {
        session.feed?.stop()
        session.feed = nil
        if controller === session {
            poster.releaseAll()
            controller = nil
        }
        sessions.removeAll { $0 === session }
        report()
    }

    private func report() {
        let names = sessions.filter { !$0.watches }.compactMap(\.name)
        let viewers = sessions.filter { $0.feed != nil }.compactMap(\.name)
        let controllerName = controller?.name
        let text: String
        if let note {
            text = note
        } else if let controllerName {
            text = "\(controllerName) is in control" + (viewers.isEmpty ? "" : ". Watching the screen: \(viewers.joined(separator: ", "))")
        } else if !viewers.isEmpty {
            text = "Watching the screen: \(viewers.joined(separator: ", "))"
        } else if names.isEmpty {
            text = "Waiting for someone to connect"
        } else {
            text = "Connected: \(names.joined(separator: ", "))"
        }
        let status = Status(text: text, controller: controllerName, viewers: viewers)
        DispatchQueue.main.async { self.onStatus(status) }
    }

    private static func describe(_ endpoint: NWEndpoint) -> String {
        if case .hostPort(let host, _) = endpoint { return "\(host)" }
        return "\(endpoint)"
    }
}
