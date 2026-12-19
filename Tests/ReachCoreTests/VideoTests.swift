import CoreGraphics
import CoreMedia
import CoreText
import Network
import VideoToolbox
import XCTest
@testable import ReachCore

final class VideoTests: XCTestCase {
    // MARK: Pacing

    /// Runs 10 s of 60 pictures a second (19 Mbit/s) over a simulated line and returns how
    /// old each picture is on arrival, in ms.
    private func ages(paced: Bool, delay: Double, bitsPerSecond: (_ time: Double) -> Double) -> [Double] {
        let bytes = 40_000
        var pacer = FramePacer()
        var lineFree = 0.0
        var confirmations: [Double] = []
        var ages: [Double] = []
        for i in 0..<600 {
            let now = Double(i) / 60
            while let next = confirmations.first, next <= now {
                pacer.arrived(next)
                confirmations.removeFirst()
            }
            guard !paced || pacer.allows(now) else { continue }
            pacer.sent(bytes, at: now)
            lineFree = max(lineFree, now) + Double(bytes) * 8 / bitsPerSecond(now)
            ages.append((lineFree + delay - now) * 1000)
            confirmations.append(lineFree + 2 * delay)
        }
        return ages
    }

    func testPicturesAreSkippedRatherThanSentLate() {
        let queued = ages(paced: false, delay: 0.014) { _ in 6_000_000 }
        let paced = ages(paced: true, delay: 0.014) { _ in 6_000_000 }
        let usual = paced.sorted()[paced.count * 95 / 100]
        print(String(format: "6 Mbit/s line, age on arrival: %.0f ms unpaced, %.0f ms paced (95%% under %.0f), %d of 600 pictures sent",
                     queued.max()!, paced.max()!, usual, paced.count))
        XCTAssertGreaterThan(queued.max()!, 5_000)
        XCTAssertLessThan(paced.max()!, 300)
        XCTAssertLessThan(usual, 160)
        XCTAssertGreaterThan(paced.count, 170, "the line is still kept busy")
    }

    func testPacingFollowsALineThatGetsSlower() {
        let paced = ages(paced: true, delay: 0.014) { $0 < 5 ? 50_000_000 : 5_000_000 }
        XCTAssertLessThan(paced.max()!, 350)
        XCTAssertLessThan(paced.suffix(50).max()!, 180)
    }

    func testAFastLineSkipsNothingOnceItIsKnown() {
        for delay in [0.0005, 0.014, 0.1] {
            let sent = ages(paced: true, delay: delay) { _ in 200_000_000 }.count
            // It takes a few round trips to find out how much the line can carry.
            XCTAssertGreaterThan(sent, 595 - Int(4 * 2 * delay * 60), "delay \(delay)")
        }
    }

    func testConfirmationsWithoutAPictureAreIgnored() {
        var pacer = FramePacer()
        pacer.arrived(1)
        XCTAssertTrue(pacer.allows(2))
        pacer.sent(1000, at: 2)
        XCTAssertFalse(pacer.allows(3), "nothing is known about the line yet")
    }

    // MARK: Pictures

    private static let width = 1280, height = 720

    /// A page of small text, which is what a screen mostly is and what compression
    /// spoils first.
    private func page(scrolledBy offset: CGFloat = 0, width: Int = width, height: Int = height) throws -> CVPixelBuffer {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made)
        let picture = try XCTUnwrap(made)
        CVPixelBufferLockBaseAddress(picture, [])
        defer { CVPixelBufferUnlockBaseAddress(picture, []) }
        let context = try XCTUnwrap(CGContext(
            data: CVPixelBufferGetBaseAddress(picture), width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(picture), space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let font = CTFontCreateWithName("Menlo" as CFString, 13, nil)
        for row in -60..<120 {
            let text = "\(row) func handle(_ message: Message) { guard controller === session else { return } } // \(row * 7919)"
            let line = NSAttributedString(string: text, attributes: [.init(kCTFontAttributeName as String): font])
            context.textPosition = CGPoint(x: 12, y: CGFloat(row) * 17 + offset)
            CTLineDraw(CTLineCreateWithAttributedString(line), context)
        }
        return picture
    }

    /// GitHub's virtual Macs hand out an encoder that never puts out a picture. There
    /// the picture tests have nothing to test, and failing would only block a release.
    private func skipWithoutEncoder() throws {
        let encoder = try XCTUnwrap(VideoEncoder(width: Self.width, height: Self.height))
        // Not tracked by the test case, so a picture arriving after the timeout is harmless.
        let encoded = XCTestExpectation(description: "encoded")
        var sample: CMSampleBuffer?
        encoder.encode(try page(), at: 1) { sample = $0; encoded.fulfill() }
        if XCTWaiter().wait(for: [encoded], timeout: 10) != .completed || sample == nil {
            throw XCTSkip("This Mac's video encoder puts out no pictures")
        }
    }

    private func decode(_ sample: CMSampleBuffer, with session: inout VTDecompressionSession?) -> CVPixelBuffer? {
        if session == nil, let description = CMSampleBufferGetFormatDescription(sample) {
            VTDecompressionSessionCreate(
                allocator: nil, formatDescription: description, decoderSpecification: nil,
                imageBufferAttributes: [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA] as CFDictionary,
                outputCallback: nil, decompressionSessionOut: &session)
        }
        guard let session else { return nil }
        var picture: CVPixelBuffer?
        VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { _, _, image, _, _ in
            picture = image
        }
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        return picture
    }

    /// How alike two pictures are in dB. Above 35 or so, text looks clean.
    private func likeness(_ a: CVPixelBuffer, _ b: CVPixelBuffer) -> Double {
        CVPixelBufferLockBaseAddress(a, .readOnly)
        CVPixelBufferLockBaseAddress(b, .readOnly)
        defer {
            CVPixelBufferUnlockBaseAddress(a, .readOnly)
            CVPixelBufferUnlockBaseAddress(b, .readOnly)
        }
        let rowA = CVPixelBufferGetBytesPerRow(a), rowB = CVPixelBufferGetBytesPerRow(b)
        let width = CVPixelBufferGetWidth(a), height = CVPixelBufferGetHeight(a)
        let bytesA = CVPixelBufferGetBaseAddress(a)!.assumingMemoryBound(to: UInt8.self)
        let bytesB = CVPixelBufferGetBaseAddress(b)!.assumingMemoryBound(to: UInt8.self)
        var squares = 0.0
        for y in 0..<height {
            for x in 0..<width {
                let difference = Double(bytesA[y * rowA + x * 4 + 1]) - Double(bytesB[y * rowB + x * 4 + 1])
                squares += difference * difference
            }
        }
        return 10 * log10(255 * 255 / max(squares / Double(width * height), 1e-9))
    }

    func testFormatSurvivesTheTrip() throws {
        try skipWithoutEncoder()
        for codec in [VideoFormat.Codec.hevc, .h264] {
            // The machine that runs this may have no HEVC hardware, which is what H.264 is for.
            guard let encoder = VideoEncoder(width: Self.width, height: Self.height, codecs: [codec]) else {
                XCTAssertEqual(codec, .hevc)
                continue
            }
            let encoded = expectation(description: "encoded")
            var sample: CMSampleBuffer?
            encoder.encode(try page(), at: 1) { sample = $0; encoded.fulfill() }
            wait(for: [encoded], timeout: 10)
            let description = try XCTUnwrap(sample.flatMap(CMSampleBufferGetFormatDescription))
            let format = try XCTUnwrap(VideoFormat(description))
            XCTAssertEqual(format.codec, codec)
            let back = try XCTUnwrap(format.description())
            XCTAssertEqual(CMVideoFormatDescriptionGetDimensions(back).width, Int32(Self.width))
            XCTAssertEqual(CMVideoFormatDescriptionGetDimensions(back).height, Int32(Self.height))
            XCTAssertEqual(VideoFormat(back), format)
            // Read with another curve than it was drawn in, the screen looks washed out.
            XCTAssertEqual(CMFormatDescriptionGetExtension(back, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String,
                           kCVImageBufferTransferFunction_sRGB as String)
        }
    }

    func testBrokenPicturesAreRefused() {
        let receiver = PictureReceiver()
        XCTAssertFalse(receiver.use(VideoFormat(codec: .hevc, parameterSets: [])))
        XCTAssertFalse(receiver.use(VideoFormat(codec: .h264, parameterSets: [Data([1, 2, 3])])))
        guard case .broken = receiver.add(Data([1]), last: true) else { return XCTFail("a picture before any format") }
    }

    /// The whole way over loopback TCP, encryption included: scroll a page, let it come
    /// to rest, and compare what the viewer ends up with to the original.
    func testPicturesOverLoopback() throws {
        try skipWithoutEncoder()
        let queue = DispatchQueue(label: "test")
        let pages = try (0..<30).map { try page(scrolledBy: CGFloat($0) * 9) }
        let listener = try NWListener(using: Wire.parameters(), on: .any)
        var serverLink: Link?
        var pictures: PictureSender?
        var shownAt: [UInt64] = []

        listener.newConnectionHandler = { connection in
            let challenge = Keys.randomChallenge()
            let cipher = SessionCipher(master: ReachCoreTests.key, challenge: challenge, role: .receiver)
            let link = Link(connection, queue: queue)
            let sender = PictureSender(queue: queue) { link.send(cipher.seal($0)) }
            link.onReady = { link.send(challenge) }
            link.onFrame = { frame in
                switch cipher.open(frame) {
                case .watch:
                    for (i, page) in pages.enumerated() {
                        queue.asyncAfter(deadline: .now() + .milliseconds(i * 25)) {
                            shownAt.append(DispatchTime.now().uptimeNanoseconds)
                            sender.show(page)
                        }
                    }
                case .pictureArrived:
                    sender.arrived()
                default:
                    XCTFail("unexpected message")
                }
            }
            serverLink = link
            pictures = sender
            link.start()
        }
        let listening = expectation(description: "listening")
        listener.stateUpdateHandler = { if case .ready = $0 { listening.fulfill() } }
        listener.start(queue: queue)
        wait(for: [listening], timeout: 5)

        let client = Link(NWConnection(host: "127.0.0.1", port: listener.port!, using: Wire.parameters()), queue: queue)
        let receiver = PictureReceiver()
        var cipher: SessionCipher?
        var decoder: VTDecompressionSession?
        var shown: CVPixelBuffer?
        var count = 0, bytes = 0
        var lastArrival = Date()
        client.onFrame = { frame in
            guard let open = cipher else {
                let made = SessionCipher(master: ReachCoreTests.key, challenge: frame, role: .sender)
                cipher = made
                return client.send(made.seal(.watch(name: "Petter")))
            }
            switch open.open(frame) {
            case .videoFormat(let format):
                XCTAssertTrue(receiver.use(format))
            case .videoPart(let part, let last):
                bytes += part.count
                switch receiver.add(part, last: last) {
                case .incomplete: break
                case .broken: XCTFail("broken picture")
                case .picture(let sample):
                    client.send(open.seal(.pictureArrived))
                    shown = self.decode(sample, with: &decoder)
                    XCTAssertNotNil(shown)
                    count += 1
                    lastArrival = Date()
                }
            default:
                XCTFail("unexpected message")
            }
        }
        client.start()

        // Done when the scrolling is over and the touch-ups have stopped coming.
        let settled = expectation(description: "settled")
        func check() {
            if shownAt.count == pages.count, count > 0, Date().timeIntervalSince(lastArrival) > 0.5 { return settled.fulfill() }
            queue.asyncAfter(deadline: .now() + 0.05, execute: check)
        }
        queue.async(execute: check)
        wait(for: [settled], timeout: 30)

        let result = likeness(try XCTUnwrap(shown), pages.last!)
        print(String(format: "loopback video: %d pictures, %.0f KB each, %.1f dB once still", count, Double(bytes) / Double(count) / 1024, result))
        XCTAssertGreaterThan(result, 35)
        queue.sync { pictures?.stop() }
        client.cancel()
        serverLink?.cancel()
        listener.cancel()
    }
}
