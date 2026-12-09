import Foundation
import Network

public enum Wire {
    public static let serviceType = "_reach._tcp"
    public static let port: UInt16 = 52_741
    public static let challengeSize = 32
    static let maxFrame = 16_384

    public static func parameters() -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        // Every event goes out immediately; Nagle would hold small packets ~40 ms.
        tcp.noDelay = true
        tcp.connectionTimeout = 5
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 3
        tcp.keepaliveInterval = 1
        tcp.keepaliveCount = 3
        let params = NWParameters(tls: nil, tcp: tcp)
        // Marks packets for the Wi-Fi voice queue (WMM AC_VO), the lowest-latency class.
        params.serviceClass = .interactiveVoice
        return params
    }
}

/// A TCP connection carrying length-prefixed frames (UInt16 little-endian + body).
/// Callbacks run on the queue passed to `init`.
public final class Link {
    public let connection: NWConnection
    public var onReady: (() -> Void)?
    public var onFrame: ((Data) -> Void)?
    public var onClose: ((NWError?) -> Void)?

    private let queue: DispatchQueue
    private var closed = false

    public init(_ connection: NWConnection, queue: DispatchQueue) {
        self.connection = connection
        self.queue = queue
    }

    public func start() {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.onReady?()
                self.readHeader()
            case .waiting(let error), .failed(let error):
                self.close(error)
            case .cancelled:
                self.close(nil)
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    /// Safe to call from any thread; NWConnection keeps sends in call order.
    public func send(_ frame: Data) {
        var out = Data(capacity: frame.count + 2)
        withUnsafeBytes(of: UInt16(frame.count).littleEndian) { out.append(contentsOf: $0) }
        out.append(frame)
        connection.send(content: out, completion: .idempotent)
    }

    public func cancel() {
        connection.cancel()
    }

    private func readHeader() {
        connection.receive(minimumIncompleteLength: 2, maximumLength: 2) { [weak self] data, _, _, error in
            guard let self else { return }
            guard let data, data.count == 2 else { return self.close(error) }
            let bytes = [UInt8](data)
            self.readBody(Int(bytes[0]) | Int(bytes[1]) << 8)
        }
    }

    private func readBody(_ length: Int) {
        guard length > 0, length <= Wire.maxFrame else { return close(nil) }
        connection.receive(minimumIncompleteLength: length, maximumLength: length) { [weak self] data, _, _, error in
            guard let self else { return }
            guard let data, data.count == length else { return self.close(error) }
            self.onFrame?(data)
            if !self.closed { self.readHeader() }
        }
    }

    private func close(_ error: NWError?) {
        guard !closed else { return }
        closed = true
        connection.cancel()
        onClose?(error)
        onReady = nil
        onFrame = nil
        onClose = nil
    }
}
