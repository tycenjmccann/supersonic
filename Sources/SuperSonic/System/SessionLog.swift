// One session's log file, written as things happen. Every line goes to the
// file at once, so if the app crashes the log up to that moment is there.
//
// The folder is readable by its owner only (0700) and so is each file
// (0600): a log holds what was said and what was on screen in words.
import Foundation
import SuperSonicTypes

final class SessionLog: @unchecked Sendable {
    /// Where logs are kept unless a test says otherwise: ~/Library/Logs/SuperSonic.
    static var standardFolder: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs", isDirectory: true).appendingPathComponent("SuperSonic", isDirectory: true)
    }

    let url: URL
    private let started: Date
    private let lock = NSLock()
    private var descriptor: Int32
    /// What was typed last, so the agent's "heard" for the same words is not written a second time.
    private var typed: String?

    /// Starts a log: makes the folder if need be, makes the file, writes the heading and removes all but the
    /// newest logs. Nil when the file cannot be made; the session then runs without a log.
    static func start(in folder: URL, header: SessionLogFormat.Header, keep: Int = SessionLogFormat.keep) -> SessionLog? {
        let files = FileManager.default
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            // A folder that was already there may have been made with other permissions.
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        } catch {
            return nil
        }
        for attempt in 1...20 {
            let url = folder.appendingPathComponent(SessionLogFormat.fileName(started: header.started, attempt: attempt))
            // O_EXCL: never write into a file that is already there. 0600: readable by its owner only.
            let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_APPEND, 0o600)
            if descriptor >= 0 {
                fchmod(descriptor, 0o600)  // whatever the process's umask is
                let log = SessionLog(url: url, started: header.started, descriptor: descriptor)
                log.append(SessionLogFormat.header(header))
                removeOldLogs(in: folder, keep: keep)
                return log
            }
            guard errno == EEXIST else { return nil }
        }
        return nil
    }

    private init(url: URL, started: Date, descriptor: Int32) {
        self.url = url
        self.started = started
        self.descriptor = descriptor
    }

    deinit {
        if descriptor >= 0 { Darwin.close(descriptor) }
    }

    /// One thing that happened. Safe from any thread; lines are written in the order they arrive.
    func write(_ kind: String, _ text: String, at date: Date = Date()) {
        append(SessionLogFormat.line(at: date.timeIntervalSince(started), kind, text))
    }

    /// The user typed a request.
    func typed(_ text: String) {
        lock.withLock { typed = text }
        write("typed", text)
    }

    /// Something the agent reported.
    func trace(_ line: TraceLine) {
        if line.kind == "heard" {
            // The agent "hears" a typed request too; it is already in the log as typed.
            let repeated = lock.withLock { () -> Bool in
                defer { typed = nil }
                return typed == line.text
            }
            if repeated { return }
        }
        let entry = SessionLogFormat.entry(for: line)
        write(entry.kind, entry.text, at: line.at)
    }

    /// A change in what the app shows.
    func status(from old: AgentStatus, to new: AgentStatus) {
        for entry in SessionLogFormat.changes(from: old, to: new) { write(entry.kind, entry.text) }
    }

    /// The session is over: the agent's own summary (per-turn timings), then the last line. Nothing is written after this.
    func close(reason: String, summary: String, at date: Date = Date()) {
        append(SessionLogFormat.footer(started: started, ended: date, reason: reason, summary: summary))
        lock.withLock {
            if descriptor >= 0 { Darwin.close(descriptor) }
            descriptor = -1
        }
    }

    var isOpen: Bool { lock.withLock { descriptor >= 0 } }

    private func append(_ text: String) {
        let bytes = Array(text.utf8)
        lock.withLock {
            guard descriptor >= 0 else { return }
            // Straight to the file, no buffer in between: what has been written survives a crash of the app.
            var offset = 0
            while offset < bytes.count {
                let written = bytes[offset...].withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
                if written <= 0 { break }  // a full disk must not take the session down with it
                offset += written
            }
        }
    }

    private static func removeOldLogs(in folder: URL, keep: Int) {
        let files = FileManager.default
        guard let names = try? files.contentsOfDirectory(atPath: folder.path) else { return }
        for name in SessionLogFormat.stale(among: names, keep: keep) {
            try? files.removeItem(at: folder.appendingPathComponent(name))
        }
    }
}
