// The WebSocket under the voice stream, behind a small protocol so tests can
// put a stub in its place.
import Foundation

struct SocketClosed: Error {}
/// Another reader has taken the socket over: this one reads no more.
struct ReaderReplaced: Error {}

protocol SonicSocket: AnyObject, Sendable {
    func send(_ data: Data) async throws
    /// The next binary message. Nil when `timeout` seconds pass first; throws
    /// once the socket has closed and everything it received has been read.
    func receive(timeout: Double?) async throws -> Data?
    func close() async
}

typealias SonicConnector = @Sendable (URL) async throws -> SonicSocket

/// Messages waiting to be read. A wait that times out leaves nothing behind,
/// so no message can be taken by a reader that has already given up (which
/// is what a cancelled `URLSessionWebSocketTask.receive` would risk).
final class SocketInbox: @unchecked Sendable {
    private let lock = NSLock()
    private var messages: [Data] = []
    private var failure: Error?
    private var waiter: (id: Int, continuation: CheckedContinuation<Data?, Error>)?
    private var lastID = 0

    func push(_ data: Data) {
        let waiting = lock.withLock { () -> CheckedContinuation<Data?, Error>? in
            guard let waiter else {
                messages.append(data)
                return nil
            }
            self.waiter = nil
            return waiter.continuation
        }
        waiting?.resume(returning: data)
    }

    /// The socket is over: what is queued can still be read, then every read throws.
    func fail(_ error: Error) {
        let waiting = lock.withLock { () -> CheckedContinuation<Data?, Error>? in
            if failure == nil { failure = error }
            defer { waiter = nil }
            return waiter?.continuation
        }
        waiting?.resume(throwing: error)
    }

    func next(timeout: Double?) async throws -> Data? {
        let id = lock.withLock { () -> Int in
            lastID += 1
            return lastID
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data?, Error>) in
                var displaced: CheckedContinuation<Data?, Error>?
                let ready = lock.withLock { () -> Result<Data?, Error>? in
                    if !messages.isEmpty { return .success(messages.removeFirst()) }
                    if let failure { return .failure(failure) }
                    if Task.isCancelled { return .failure(CancellationError()) }
                    // One reader at a time. When a stream is being ended, its last frames are read
                    // by whoever ends it; a reader still waiting here is told, not left hanging.
                    displaced = waiter?.continuation
                    waiter = (id, continuation)
                    return nil
                }
                displaced?.resume(throwing: ReaderReplaced())
                if let ready {
                    continuation.resume(with: ready)
                } else if let timeout {
                    DispatchQueue.global().asyncAfter(deadline: .now() + max(0, timeout)) { [weak self] in
                        self?.release(id, with: .success(nil))
                    }
                }
            }
        } onCancel: {
            release(id, with: .failure(CancellationError()))
        }
    }

    private func release(_ id: Int, with outcome: Result<Data?, Error>) {
        let waiting = lock.withLock { () -> CheckedContinuation<Data?, Error>? in
            guard let waiter, waiter.id == id else { return nil }
            self.waiter = nil
            return waiter.continuation
        }
        waiting?.resume(with: outcome)
    }
}

/// The real socket: `URLSessionWebSocketTask`, binary messages, and no pings.
/// The service never answers a ping, so a client that sends them drops a
/// healthy stream; `URLSessionWebSocketTask` sends none unless asked.
final class URLSessionSonicSocket: NSObject, SonicSocket, URLSessionWebSocketDelegate, @unchecked Sendable {
    static let openTimeout = 10.0

    private let inbox = SocketInbox()
    private let opened = OnceGate<Void>()
    private var session: URLSession!
    private var task: URLSessionWebSocketTask!

    static func dial(_ url: URL) async throws -> SonicSocket {
        let socket = URLSessionSonicSocket()
        let configuration = URLSessionConfiguration.ephemeral
        // The request timeout is an idle timeout, and on a WebSocket it
        // counts while the service has nothing to say: a quiet stream would
        // be cut after a minute. The stream's own limit is 8 minutes.
        configuration.timeoutIntervalForRequest = 3600
        configuration.timeoutIntervalForResource = 3600
        configuration.waitsForConnectivity = false
        socket.session = URLSession(configuration: configuration, delegate: socket, delegateQueue: nil)
        socket.task = socket.session.webSocketTask(with: url)
        socket.task.maximumMessageSize = 16 << 20
        socket.task.resume()
        do {
            try await withDeadline(openTimeout) { try await socket.opened.wait() }
        } catch {
            await socket.close()
            if error is DeadlineExceeded { throw SonicDialError.timedOut }
            throw error
        }
        socket.listen()
        return socket
    }

    func send(_ data: Data) async throws {
        try await task.send(.data(data))
    }

    func receive(timeout: Double?) async throws -> Data? {
        try await inbox.next(timeout: timeout)
    }

    func close() async {
        task.cancel(with: .normalClosure, reason: nil)
        inbox.fail(SocketClosed())
        opened.finish(.failure(SocketClosed()))
        session.finishTasksAndInvalidate()  // the session keeps its delegate (this object) until then
    }

    /// One receive at a time, re-armed after each message, feeding the inbox.
    private func listen() {
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(.data(let data)):
                self.inbox.push(data)
                self.listen()
            case .success:
                self.listen()  // the service sends binary frames only
            case .failure(let error):
                self.inbox.fail(error)
            }
        }
    }

    // MARK: URLSessionWebSocketDelegate

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        opened.finish(.success(()))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        // Before the upgrade this is a failed dial; after it, the end of the stream.
        opened.finish(.failure(Self.dialError(error, response: task.response)))
        inbox.fail(error ?? SocketClosed())
    }

    static func dialError(_ error: Error?, response: URLResponse?) -> SonicDialError {
        if let http = response as? HTTPURLResponse, http.statusCode != 101 { return .status(http.statusCode) }
        switch (error as? URLError)?.code {
        case .cannotFindHost, .dnsLookupFailed: return .unknownHost
        case .timedOut: return .timedOut
        default: return .unreachable
        }
    }
}
