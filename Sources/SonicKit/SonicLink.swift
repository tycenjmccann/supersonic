import Foundation
import SuperSonicTypes

/// One bidirectional stream: a socket, its signature chain and its ids.
final class SonicLink: @unchecked Sendable {
    let socket: SonicSocket
    /// On the session's clock.
    let openedAt: Double
    let prompt = UUID().uuidString.lowercased()
    /// The content name of the microphone audio.
    let audio = UUID().uuidString.lowercased()
    /// The frame read while checking that the stream was accepted.
    var first: Data?

    /// The service has said `completionEnd` on this stream: it will send no more.
    var completed: Bool {
        get { flag.withLock { ended } }
        set { flag.withLock { ended = newValue } }
    }
    private let flag = NSLock()
    private var ended = false

    private var signer: EventSigner
    private let sendTimeout: Double
    private let lock = AsyncLock()
    private var broken = false

    init(socket: SonicSocket, signer: EventSigner, openedAt: Double, sendTimeout: Double) {
        self.socket = socket
        self.signer = signer
        self.openedAt = openedAt
        self.sendTimeout = sendTimeout
    }

    /// Sign and send one packed frame. Signatures chain, so both happen
    /// under one lock, in one order.
    func send(frame: Data) async throws {
        await lock.lock()
        defer { lock.unlock() }
        if broken { throw SocketClosed() }
        let signed = signer.sign(frame)
        let socket = socket
        do {
            // A socket that takes no data for this long is dead; there are no
            // pings to tell. A cancelled caller does not stop a frame that is
            // already signed: left out, it would break the chain for the
            // frames that end the session properly.
            try await withDeadline(sendTimeout, shielded: true) { try await socket.send(signed) }
        } catch is DeadlineExceeded {
            broken = true  // a signed frame is missing from the chain: nothing later can be accepted
            throw SocketClosed()
        }
    }

    func send(_ event: JSONValue) async throws { try await send(frame: SonicWire.pack(event)) }

    func sendAll(_ events: [JSONValue]) async throws {
        for event in events { try await send(event) }
    }
}
