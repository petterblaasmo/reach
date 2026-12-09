import CommonCrypto
import CryptoKit
import Foundation

public enum Keys {
    /// Stretches the shared passphrase once at launch, so a recorded session can't be
    /// brute-forced cheaply offline.
    public static func master(passphrase: String) -> SymmetricKey {
        let salt = Array("reach.v1".utf8)
        var out = [UInt8](repeating: 0, count: 32)
        let status = CCKeyDerivationPBKDF(
            CCPBKDFAlgorithm(kCCPBKDF2),
            passphrase, passphrase.utf8.count,
            salt, salt.count,
            CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
            200_000,
            &out, out.count
        )
        precondition(status == kCCSuccess, "PBKDF2 failed: \(status)")
        return SymmetricKey(data: out)
    }

    public static func randomChallenge() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }
}

/// One cipher per connection. The receiver's random challenge salts the session keys,
/// so frames recorded from an earlier session are useless; the sequence number stops
/// replays within a session. Not thread-safe: callers serialize access.
public final class SessionCipher {
    public enum Role { case sender, receiver }

    private let sendKey: SymmetricKey
    private let receiveKey: SymmetricKey
    private var sendSeq: UInt64 = 0
    private var receiveSeq: UInt64 = 0

    public init(master: SymmetricKey, challenge: Data, role: Role) {
        func derive(_ label: String) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: master, salt: challenge, info: Data(label.utf8), outputByteCount: 32)
        }
        let toReceiver = derive("reach sender->receiver")
        let toSender = derive("reach receiver->sender")
        sendKey = role == .sender ? toReceiver : toSender
        receiveKey = role == .sender ? toSender : toReceiver
    }

    public func seal(_ message: Message) -> Data {
        sendSeq += 1
        var w = Writer()
        w.int(sendSeq)
        var plain = w.data
        plain.append(message.encode())
        // ChaChaPoly only throws for malformed keys/nonces, which can't happen here.
        return try! ChaChaPoly.seal(plain, using: sendKey).combined
    }

    /// Returns nil for anything forged, corrupted, encrypted with another key, or replayed.
    public func open(_ frame: Data) -> Message? {
        guard let box = try? ChaChaPoly.SealedBox(combined: frame),
              let plain = try? ChaChaPoly.open(box, using: receiveKey) else { return nil }
        var r = Reader(plain)
        guard let seq = r.int(UInt64.self), seq > receiveSeq else { return nil }
        receiveSeq = seq
        return Message.decode(plain.dropFirst(8))
    }
}
