import Foundation

/// Small JSON message sent as `MCSession.send(_:toPeers:with:)` data, alongside
/// the file transferred with `sendResource`. The challenge code is what the
/// receiver must mirror with fingers to accept.
struct TransferMessage: Codable {
    enum Kind: String, Codable {
        case challenge  // sender -> receiver: incoming file + code
        case accepted   // receiver -> sender: file was taken
        case rejected   // receiver -> sender: timed out or declined
    }

    let kind: Kind
    let code: Int?
    let filename: String?

    static func challenge(code: Int, filename: String) -> TransferMessage {
        .init(kind: .challenge, code: code, filename: filename)
    }
    static func accepted(filename: String) -> TransferMessage {
        .init(kind: .accepted, code: nil, filename: filename)
    }
    static func rejected(filename: String) -> TransferMessage {
        .init(kind: .rejected, code: nil, filename: filename)
    }

    func encoded() -> Data? { try? JSONEncoder().encode(self) }
    static func decode(_ data: Data) -> TransferMessage? {
        try? JSONDecoder().decode(TransferMessage.self, from: data)
    }
}

enum Challenge {
    /// Valid challenge codes: 2, 3, 4. Skips 1 (too easy to produce accidentally
    /// while opening the hand) and 5 (thumb counting is unreliable).
    static let validCodes: ClosedRange<Int> = 2...4
    static func random() -> Int { Int.random(in: validCodes) }
}
