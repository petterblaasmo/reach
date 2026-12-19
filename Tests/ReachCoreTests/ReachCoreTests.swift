import CoreGraphics
import Network
import XCTest
@testable import ReachCore

final class ReachCoreTests: XCTestCase {
    static let key = Keys.master(passphrase: "correct horse battery staple")

    let samples: [Message] = [
        .hello(name: "Petter"),
        .activate,
        .deactivate,
        .move(dx: -3.25, dy: 12.5),
        .button(index: 2, down: true, clicks: 2, flags: 0x0010_0108),
        .scroll(dy: -40, dx: 3, continuous: true, phase: 128, momentum: 2),
        .key(code: 0x24, down: false, autorepeat: true, flags: 0x0020_0102),
        .modifiers(code: 54, flags: 0x0010_0110),
        .revoked(by: "Harald"),
        .gesture(Data((0..<600).map { UInt8($0 % 256) })),
        .pasteReady,
        .clipboard("Hei på deg 👋"),
        .screen(available: true),
        .watch(name: "Petter"),
        .videoFormat(VideoFormat(codec: .hevc, parameterSets: [Data([1, 2, 3]), Data([4])])),
        .videoPart(Data((0..<900).map { UInt8($0 % 256) }), last: true),
        .pictureArrived,
    ]

    func testKeyboardWatchNoticesKeysTheTapNeverGets() {
        var watch = KeyboardWatch(hidKeyDowns: 100)
        XCTAssertFalse(watch.isBlind(hidKeyDowns: 100))
        XCTAssertFalse(watch.isBlind(hidKeyDowns: 102), "a system shortcut or two isn't proof")
        XCTAssertTrue(watch.isBlind(hidKeyDowns: 103))
        watch.sawKey()
        XCTAssertFalse(watch.isBlind(hidKeyDowns: 5_000))

        let wrapped = KeyboardWatch(hidKeyDowns: .max - 1)
        XCTAssertFalse(wrapped.isBlind(hidKeyDowns: .max))
        XCTAssertTrue(wrapped.isBlind(hidKeyDowns: 1))
    }

    func testVersionsCompareNumberByNumber() throws {
        let v = { try XCTUnwrap(Version($0 as String)) }
        XCTAssertLessThan(try v("0.9.0"), try v("0.10.0"))
        XCTAssertLessThan(try v("1.2.3"), try v("1.2.4"))
        XCTAssertLessThan(try v("1.2"), try v("1.2.1"))
        XCTAssertEqual(try v("v1.2.0"), try v("1.2"))
        XCTAssertEqual(try v("v0.3.1").description, "0.3.1")
        for junk in ["", "v", "1..2", "1.2-beta", "latest", "1.-2", "１.２"] {
            XCTAssertNil(Version(junk), junk)
        }
    }

    func testReleaseIsReadFromGitHubsAnswer() throws {
        let answer = Data("""
        {"tag_name": "v0.3.0", "draft": false, "assets": [
          {"name": "notes.txt", "browser_download_url": "https://example.com/notes.txt"},
          {"name": "Reach.zip", "browser_download_url": "https://example.com/Reach.zip"}]}
        """.utf8)
        let release = try XCTUnwrap(Release(github: answer, asset: "Reach.zip"))
        XCTAssertEqual(release.version, Version("0.3.0"))
        XCTAssertEqual(release.download.absoluteString, "https://example.com/Reach.zip")
        XCTAssertNil(Release(github: answer, asset: "Other.zip"))
        XCTAssertNil(Release(github: Data(#"{"message": "API rate limit exceeded"}"#.utf8), asset: "Reach.zip"))
    }

    func testMessagesRoundTrip() {
        for m in samples {
            XCTAssertEqual(Message.decode(m.encode()), m)
        }
    }

    /// Gestures travel as serialized CGEvents; check that survives the trip and stays
    /// well inside the frame limit.
    func testSerializedEventSurvivesTheWire() throws {
        let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: -7, wheel2: 3, wheel3: 0))
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: 2)
        let data = try XCTUnwrap(event.data as Data?)
        print("serialized CGEvent: \(data.count) bytes")
        XCTAssertLessThan(data.count, 2000)
        guard case .gesture(let back)? = Message.decode(Message.gesture(data).encode()) else { return XCTFail() }
        let copy = try XCTUnwrap(CGEvent(withDataAllocator: nil, data: back as CFData))
        XCTAssertEqual(copy.type, .scrollWheel)
        XCTAssertEqual(copy.getIntegerValueField(.scrollWheelEventPointDeltaAxis1), event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1))
        XCTAssertEqual(copy.getIntegerValueField(.scrollWheelEventScrollPhase), 2)
    }

    /// Older Reach builds read the hello as tag + name and nothing more, so the trailing
    /// paste byte has to leave that reading intact in both directions.
    func testHelloStaysReadableAcrossVersions() {
        let new = Message.hello(name: "Petter", pastes: true).encode()
        let old = Message.hello(name: "Petter").encode()
        XCTAssertEqual(new.dropLast(), old)
        XCTAssertEqual(Message.decode(new), .hello(name: "Petter", pastes: true))
        XCTAssertEqual(Message.decode(old), .hello(name: "Petter", pastes: false))

        // Receivers that know pasting but not viewing stop reading after the paste byte.
        let viewing = Message.hello(name: "Petter", pastes: true, views: true).encode()
        XCTAssertEqual(viewing.dropLast(), new)
        XCTAssertEqual(Message.decode(viewing), .hello(name: "Petter", pastes: true, views: true))
        XCTAssertEqual(Message.decode(Message.hello(name: "Petter", views: true).encode()),
                       .hello(name: "Petter", pastes: false, views: true))
    }

    /// The largest clipboard and the largest piece of a picture still fit a frame once
    /// sealed, so the other end never hangs up on them.
    func testLargestMessagesFitAFrame() {
        let cipher = SessionCipher(master: Self.key, challenge: Keys.randomChallenge(), role: .sender)
        let frame = cipher.seal(.clipboard(String(repeating: "ø", count: Message.maxClipboardBytes)))
        XCTAssertLessThanOrEqual(frame.count, Wire.maxFrame)
        let part = cipher.seal(.videoPart(Data(count: Message.maxVideoBytes), last: false))
        XCTAssertLessThanOrEqual(part.count, Wire.maxFrame)
    }

    func testTruncatedMessagesAreRejected() {
        for m in samples {
            let data = m.encode()
            guard data.count > 1 else { continue }
            XCTAssertNil(Message.decode(data.dropLast()), "\(m)")
        }
    }

    func testCipherRoundTripBothDirections() {
        let challenge = Keys.randomChallenge()
        let sender = SessionCipher(master: Self.key, challenge: challenge, role: .sender)
        let receiver = SessionCipher(master: Self.key, challenge: challenge, role: .receiver)
        for m in samples {
            XCTAssertEqual(receiver.open(sender.seal(m)), m)
            XCTAssertEqual(sender.open(receiver.seal(m)), m)
        }
    }

    func testReplayIsRejected() {
        let challenge = Keys.randomChallenge()
        let sender = SessionCipher(master: Self.key, challenge: challenge, role: .sender)
        let receiver = SessionCipher(master: Self.key, challenge: challenge, role: .receiver)
        let frame = sender.seal(.activate)
        XCTAssertEqual(receiver.open(frame), .activate)
        XCTAssertNil(receiver.open(frame))
    }

    func testFrameFromAnotherSessionIsRejected() {
        let old = SessionCipher(master: Self.key, challenge: Keys.randomChallenge(), role: .sender)
        let receiver = SessionCipher(master: Self.key, challenge: Keys.randomChallenge(), role: .receiver)
        XCTAssertNil(receiver.open(old.seal(.activate)))
    }

    func testWrongKeyIsRejected() {
        let challenge = Keys.randomChallenge()
        let sender = SessionCipher(master: Keys.master(passphrase: "wrong key!"), challenge: challenge, role: .sender)
        let receiver = SessionCipher(master: Self.key, challenge: challenge, role: .receiver)
        XCTAssertNil(receiver.open(sender.seal(.hello(name: "Mallory"))))
    }

    /// Full handshake over loopback TCP, measuring how long an input event takes
    /// from send to decoded on the other side.
    func testLoopbackHandshakeAndLatency() throws {
        let queue = DispatchQueue(label: "test")
        let listener = try NWListener(using: Wire.parameters(), on: .any)
        var serverLink: Link?
        let received = expectation(description: "events received")
        received.expectedFulfillmentCount = 200
        var hello: String?
        var latencies: [Double] = []
        var sentAt: [UInt64] = []

        listener.newConnectionHandler = { connection in
            let challenge = Keys.randomChallenge()
            let cipher = SessionCipher(master: Self.key, challenge: challenge, role: .receiver)
            let link = Link(connection, queue: queue)
            link.onReady = { link.send(challenge) }
            link.onFrame = { frame in
                switch cipher.open(frame) {
                case .hello(let name, _, _):
                    hello = name
                case .move:
                    latencies.append(Double(DispatchTime.now().uptimeNanoseconds - sentAt.removeFirst()) / 1e6)
                    received.fulfill()
                default:
                    XCTFail("unexpected frame")
                }
            }
            serverLink = link
            link.start()
        }
        let listening = expectation(description: "listening")
        listener.stateUpdateHandler = { if case .ready = $0 { listening.fulfill() } }
        listener.start(queue: queue)
        wait(for: [listening], timeout: 5)

        let client = Link(NWConnection(host: "127.0.0.1", port: listener.port!, using: Wire.parameters()), queue: queue)
        var clientCipher: SessionCipher?
        client.onFrame = { frame in
            XCTAssertEqual(frame.count, Wire.challengeSize)
            let cipher = SessionCipher(master: Self.key, challenge: frame, role: .sender)
            clientCipher = cipher
            client.send(cipher.seal(.hello(name: "Petter")))
            // Spread sends out like real mouse movement (1 kHz) instead of one burst.
            for i in 0..<200 {
                queue.asyncAfter(deadline: .now() + .milliseconds(i)) {
                    sentAt.append(DispatchTime.now().uptimeNanoseconds)
                    client.send(cipher.seal(.move(dx: 1, dy: -1)))
                }
            }
        }
        client.start()

        wait(for: [received], timeout: 10)
        XCTAssertEqual(hello, "Petter")
        XCTAssertNotNil(clientCipher)
        let sorted = latencies.sorted()
        print(String(format: "loopback latency ms: median %.3f, p99 %.3f, max %.3f",
                     sorted[sorted.count / 2], sorted[sorted.count * 99 / 100], sorted.last!))
        client.cancel()
        serverLink?.cancel()
        listener.cancel()
    }
}
