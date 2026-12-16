// The video tools: record, watch and cut. A tool may run for 30 seconds at
// most and a video model takes longer, so slow work (watching, and a cut the
// video model chooses) runs as a background job: the tool answers at once
// that it has started, and the job ends in a note, which the session holds
// until there is silence and then sends to the voice model.
//
// The rules:
// - One background job at a time. A second is told the first is still running.
// - Stop (Esc twice) and the end of the session cancel a job; a cancelled job says nothing.
// - Only files that exist are read. New files go in the video parts' folder,
//   under a name that is not taken.
// - What the video model wrote goes to the voice model between <<< and >>>.
// - While a request's own cut is still being made, that request cannot paste:
//   the clipboard would give it something else.
import Foundation
import SuperSonicTypes

/// The one background video job. It has its own lock, so stop can cancel it
/// at once from any thread.
final class VideoJobs: @unchecked Sendable {
    private let lock = NSLock()
    private var running: (id: Int, key: String, what: String, request: Int, fillsClipboard: Bool, task: Task<Void, Never>?)?
    private var count = 0
    private var newest: Task<Void, Never>?
    private var sink: (@Sendable (String) -> Void)?

    /// Where a job's last word goes. The session sends it on as a note.
    var onNote: (@Sendable (String) -> Void)? {
        get { lock.withLock { sink } }
        set { lock.withLock { sink = newValue } }
    }

    /// The job that is running, if one is: the call that started it and what it is doing, in words.
    var current: (key: String, what: String)? { lock.withLock { running.map { ($0.key, $0.what) } } }

    /// True while a cut started by the user's request number `request` is still being made:
    /// the clipboard does not hold the new video yet.
    func isFillingClipboard(for request: Int) -> Bool { lock.withLock { running.map { $0.fillsClipboard && $0.request == request } ?? false } }

    /// Take the one place for a new job. Nil when a job is already running. `request` counts
    /// the user's requests; `fillsClipboard` says the job ends with a new video on the clipboard.
    func begin(key: String, what: String, request: Int, fillsClipboard: Bool) -> Int? {
        lock.withLock {
            guard running == nil else { return nil }
            count += 1
            running = (count, key, what, request, fillsClipboard, nil)
            return count
        }
    }

    /// The task of the newest job, running or over: a test waits on it to know a job has wound up.
    var lastTask: Task<Void, Never>? { lock.withLock { newest } }

    /// The task that does the job. If the job was cancelled before this, the task is too.
    func attach(_ task: Task<Void, Never>, to id: Int) {
        let stillIt = lock.withLock { () -> Bool in
            newest = task
            guard running?.id == id else { return false }
            running?.task = task
            return true
        }
        if !stillIt { task.cancel() }
    }

    /// Whether this job is still the one running: false once it has been cancelled.
    func isCurrent(_ id: Int) -> Bool { lock.withLock { running?.id == id } }

    /// The job is over. True when it was still the one running: only then may it say anything.
    func end(_ id: Int) -> Bool {
        lock.withLock {
            guard running?.id == id else { return false }
            running = nil
            return true
        }
    }

    /// Stop: the job is cancelled and its place is free at once. Whatever it still returns is dropped.
    func cancel() {
        let task = lock.withLock { () -> Task<Void, Never>? in
            let task = running?.task
            running = nil
            return task
        }
        task?.cancel()
    }

    func post(_ note: String) { onNote?(note) }
}

extension ToolRunner {
    static let videoTools: Set<String> = ["record", "watch", "cut"]

    func runVideo(_ call: ToolCall, _ parts: VideoParts) async throws -> JSONValue {
        switch call.name {
        case "record": return try await record(call.arguments, parts)
        case "watch": return try await watch(call.arguments, parts)
        default: return try await cut(call.arguments, parts)
        }
    }

    // MARK: - record

    func record(_ arguments: JSONValue, _ parts: VideoParts) async throws -> JSONValue {
        let action = (Self.text(arguments, "action", "do") ?? "").lowercased().trimmingCharacters(in: .whitespaces)
        if action.hasPrefix("start") || action.hasPrefix("begin") {
            if parts.recorder.isRecording { return Reply.ok("The screen is already being recorded.") }
            try checkStop()
            report("Starting to record")
            try await parts.recorder.start(in: parts.folder)
            return Reply.ok("Recording the screen now.")
        }
        guard action.hasPrefix("stop") || action.hasPrefix("end") || action.hasPrefix("finish") else {
            return Reply.fail("record needs action: start or stop.")
        }
        guard parts.recorder.isRecording else {
            // Asked twice: the answer is the same as the first time.
            if let last = lastRecording, Self.isFile(last.url) { return Self.recorded(last, "The recording had already been stopped.") }
            return Reply.fail("Nothing is being recorded. Call record with action start first.")
        }
        report("Finishing the recording")
        let file = try await parts.recorder.stop()
        lastRecording = file
        use(file.url)
        return Self.recorded(file, "Stopped recording.")
    }

    private static func recorded(_ file: VideoFile, _ lead: String) -> JSONValue {
        [
            "ok": true, "did": .string("\(lead) The video is \(VideoWords.length(file.seconds)) long. It is now the last video."),
            "path": .string(VideoWords.path(file.url)),
        ]
    }

    /// The session is ending: a recording still running is finished and its file kept.
    func finishRecording() async {
        guard let parts = video, parts.recorder.isRecording else { return }
        if let file = try? await parts.recorder.stop() { lastRecording = file }
    }

    // MARK: - watch

    func watch(_ arguments: JSONValue, _ parts: VideoParts) async throws -> JSONValue {
        guard let ask = Self.text(arguments, "ask", "find", "question", "query")?.trimmingCharacters(in: .whitespacesAndNewlines), !ask.isEmpty else {
            return Reply.fail("watch needs ask: what to find in the video, in words.")
        }
        let source: URL
        switch await whichVideo(arguments, parts, tool: "watch") {
        case .reply(let reply): return reply
        case .video(let url): source = url
        }
        let key = "watch|\(source.path)|\(ask.lowercased())"
        if let reply = busy(with: key) { return reply }
        try checkStop()
        use(source)
        let count = options.momentsAtMost
        start(key: key, what: "watching the video \(VideoWords.name(source))", fillsClipboard: false, failed: { VideoWords.failed("Watching", source, $0) }) { [self] id in
            let moments = try await self.find(ask, in: source, atMost: count, parts, job: id)
            return VideoWords.found(moments, in: source, ask: ask)
        }
        return Reply.ok("Watching the video \(VideoWords.name(source)), which is \(VideoWords.place(source)), now. It takes a moment: tell the user so in a few words. "
            + "A note will bring what was found. When it comes, do the rest of what the user asked.")
    }

    /// Ask the video model, on a small copy when the file is too big for it.
    /// The copy has the same timing, so the moments fit the file itself.
    private func find(_ ask: String, in source: URL, atMost count: Int, _ parts: VideoParts, job id: Int) async throws -> [VideoMoment] {
        var shown = source
        var copy: URL?
        defer { if let copy { try? FileManager.default.removeItem(at: copy) } }
        if Self.bytes(of: source) > parts.watcher.byteLimit {
            let output = try newFile(for: source, kind: "small copy", ending: "mp4", parts)
            copy = output
            shown = try await parts.editor.shrink(source, under: parts.watcher.byteLimit, to: output).url
        }
        try stillRunning(id)
        let moments = try await parts.watcher.find(ask, in: shown, atMost: count)
        try stillRunning(id)
        return moments.filter { $0.range.start >= 0 && $0.range.end > $0.range.start }.prefix(count).map { $0 }
    }

    // MARK: - cut

    func cut(_ arguments: JSONValue, _ parts: VideoParts) async throws -> JSONValue {
        let source: URL
        switch await whichVideo(arguments, parts, tool: "cut") {
        case .reply(let reply): return reply
        case .video(let url): source = url
        }
        switch VideoWords.ranges(arguments) {
        case .unreadable:
            return Reply.fail("cut needs each range as a start and a later end, in seconds from the start of the video.")
        case .given(let ranges):
            return try await cutNow(source, ranges, parts)
        case .none:
            break
        }
        guard let ask = Self.text(arguments, "ask", "find", "keep")?.trimmingCharacters(in: .whitespacesAndNewlines), !ask.isEmpty else {
            return Reply.fail("cut needs ranges in seconds, or ask: what to keep, in words.")
        }
        let wanted = VideoWords.seconds(arguments["seconds"] ?? arguments["length"] ?? arguments["duration"]).flatMap { $0 > 0 ? $0 : nil }
        // One chosen cut of a video at a time: the same request sent again in other words is not a second job.
        let key = "cut|\(source.path)"
        if let reply = busy(with: key) { return reply }
        try checkStop()
        use(source)
        start(key: key, what: "cutting the video \(VideoWords.name(source))", fillsClipboard: true, failed: { VideoWords.failed("Cutting", source, $0) }) { [self] id in
            try await self.cutBest(ask, wanted, source, parts, job: id)
        }
        let part = wanted.map { "the best \(VideoWords.length($0))" } ?? "that part"
        return Reply.ok("Finding \(part) of the video \(VideoWords.name(source)) and cutting it. It takes a moment: tell the user so now, and call no more tools yet. The new video is not on the clipboard until a note says it is ready. When that note comes, carry on with the rest of what the user asked for.")
    }

    /// The stretches are known: cut at once.
    private func cutNow(_ source: URL, _ ranges: [VideoRange], _ parts: VideoParts) async throws -> JSONValue {
        let step = "cut|\(source.path)|" + ranges.map { "\(VideoWords.exact($0.start))-\(VideoWords.exact($0.end))" }.joined(separator: ",")
        if let reply = alreadyAsked(step) { return reply }
        try checkStop()
        let length = try await parts.editor.seconds(of: source)
        var kept: [VideoRange] = []
        for range in ranges {
            guard range.start < length else {
                return Reply.fail("The video is only \(VideoWords.length(length)) long, so there is nothing at \(VideoWords.time(range.start)).")
            }
            kept.append(VideoRange(start: range.start, end: min(range.end, length)))
        }
        report("Cutting the video")
        let made = try await make(from: source, keeping: kept, parts, job: nil)
        return [
            "ok": true,
            "did": .string("Cut a new video, \(VideoWords.length(made.seconds)) long. It is on the clipboard, so cmd+v pastes it into a post or a message. It is now the last video."),
            "path": .string(VideoWords.path(made.url)),
        ]
    }

    /// The video model chooses the stretch, then it is cut. Returns the note that says so.
    private func cutBest(_ ask: String, _ wanted: Double?, _ source: URL, _ parts: VideoParts, job id: Int) async throws -> String {
        let length = try await parts.editor.seconds(of: source)
        let question = wanted.map { "\(ask). One stretch about \(VideoWords.length(min($0, length))) long." } ?? ask
        guard let best = try await find(question, in: source, atMost: 1, parts, job: id).first else {
            return "Nothing in the video \(VideoWords.name(source)) fits \(ScreenWords.data(ask, limit: 80)), so nothing was cut. Tell the user."
        }
        let range = VideoWords.fit(best.range, to: wanted, within: length)
        guard range.length > 0 else { throw VideoError("The stretch it found is not inside the video.") }
        let made = try await make(from: source, keeping: [range], parts, job: id)
        return VideoWords.ready(made, from: range, of: source, what: best.what)
    }

    /// Cut to a new file in the folder, put it on the clipboard and make it the last video.
    private func make(from source: URL, keeping ranges: [VideoRange], _ parts: VideoParts, job id: Int?) async throws -> VideoFile {
        let ending = VideoWords.endings.contains(source.pathExtension.lowercased()) ? source.pathExtension.lowercased() : "mp4"
        let output = try newFile(for: source, kind: "clip", ending: ending, parts)
        let made = try await parts.editor.cut(source, keeping: ranges, to: output)
        if let id, !jobs.isCurrent(id) || Task.isCancelled {
            // Stopped while it was being cut: the file nobody asked for any more is not left behind.
            try? FileManager.default.removeItem(at: output)
            throw CancellationError()
        }
        use(made.url)
        await parts.files.copyToClipboard(made.url)
        return made
    }

    // MARK: - Which video

    enum ChosenVideo {
        case video(URL)
        /// No video, or not clear which: this is the answer for the voice model.
        case reply(JSONValue)
    }

    /// The video a call means: a path a result gave, a name the user said, or,
    /// with neither, the last video of this session, else the one the window in front shows.
    func whichVideo(_ arguments: JSONValue, _ parts: VideoParts, tool: String) async -> ChosenVideo {
        let said = VideoWords.unmarked(Self.text(arguments, "video", "file", "path", "name") ?? "")
        if VideoWords.isPath(said) {
            let url = VideoWords.fileURL(said)
            if Self.isVideo(url) { return .video(url) }
            // A path copied a letter wrong: its file name may still be one this session knows.
            if let known = knownVideos.last(where: { $0.lastPathComponent.lowercased() == url.lastPathComponent.lowercased() }), Self.isVideo(known) {
                return .video(known)
            }
            return .reply(Reply.fail("There is no video at that path. Leave video out for the last video, or give the name the user said."))
        }
        // The name of a video this session made or used, said back whole ("Demo day clip"):
        // it is that one, not another whose name has the same words in it.
        let whole = said.lowercased()
        if !whole.isEmpty, let known = knownVideos.last(where: { [$0.lastPathComponent.lowercased(), $0.deletingPathExtension().lastPathComponent.lowercased()].contains(whole) }),
            Self.isVideo(known)
        {
            return .video(known)
        }
        let words = VideoWords.nameWords(said)
        if !words.isEmpty {
            var found = await parts.files.videos(named: words).filter(Self.isVideo)
            if found.count > 1, let exact = found.first(where: { VideoWords.nameWords($0.deletingPathExtension().lastPathComponent) == words }) {
                found = [exact]
            }
            if found.isEmpty {
                // No name holds all the words. A name is heard, not read ("nick roman seawalk" for
                // nick_robin_c_walks): the one that is clearly the nearest is the one meant.
                let near = VideoNames.closest(to: words, among: knownVideos.filter(Self.isVideo) + (await parts.files.videos(like: words)).filter(Self.isVideo))
                if near.count > 1 {
                    let names = near.map(VideoWords.name).joined(separator: ", ")
                    return .reply(Reply.ask("No video is called exactly that. The nearest are \(names). Ask the user which one, then call \(tool) again with its whole name."))
                }
                found = near
            }
            switch found.count {
            case 0:
                return .reply(Reply.fail("No video with \(ScreenWords.data(words, limit: 60)) in its name was found. Ask the user for its name."))
            case 1:
                return .video(found[0])
            default:
                let names = found.prefix(4).map(VideoWords.name).joined(separator: ", ")
                let count = found.count > 4 ? "\(found.count) videos have that in their name. The newest are" : "\(found.count) videos have that in their name:"
                return .reply(Reply.ask("\(count) \(names). Ask the user which one, then call \(tool) again with its whole name."))
            }
        }
        // "The video in front" is the one the window shows, even after another was made.
        let front = VideoWords.meansFront(said)
        if !front, let last = lastVideo, Self.isVideo(last) { return .video(last) }
        if let shown = await parts.files.frontDocument(), Self.isVideo(shown) { return .video(shown) }
        return .reply(Reply.ask("It is not clear which video is meant. Ask the user for its name, then call \(tool) again with it."))
    }

    // MARK: - open (a video)

    /// The video an open call means, or nil when the call is not about a video: it names an
    /// app, a page or a folder. A moment to start at ("at") always means a video; so does a
    /// name with a video's ending, and the name of a video this session has used.
    func videoToOpen(_ name: String, at: Double?, _ parts: VideoParts) async -> ChosenVideo? {
        if at == nil {
            if VideoWords.isPath(name) { return nil }
            let whole = name.lowercased()
            let ending = whole.split(separator: ".").last.map(String.init) ?? ""
            let known = knownVideos.contains { [$0.lastPathComponent.lowercased(), $0.deletingPathExtension().lastPathComponent.lowercased()].contains(whole) }
            guard known || (whole.contains(".") && VideoWords.endings.contains(ending)) else { return nil }
        }
        return await whichVideo(["video": .string(name)], parts, tool: "open")
    }

    /// Open the video; with a moment, in the player, moved there and playing.
    func openVideo(_ file: URL, at: Double?, _ parts: VideoParts, before: ScreenSnapshot) async throws -> JSONValue {
        guard Self.isFile(file) else { return Reply.fail("There is no video at that path.") }
        try await beforeActing()
        let title = ScreenWords.clean(file.lastPathComponent, limit: 40)
        report(at.map { "Opening \(title) at \(VideoWords.time($0))" } ?? "Opening \(title)", acting: true)
        dropCache()
        let name = VideoWords.name(file)
        var did = "Opened the video \(name)."
        if let at {
            do {
                guard let player = parts.player else { throw VideoError("This Mac's player cannot be moved to a moment from here.") }
                let from = try await player.play(file, at: at)
                did = "Opened the video \(name). It is playing from \(VideoWords.time(from))."
            } catch let error as VideoError {
                // Never a dead end: the video still opens, and the user is told why it is at its start.
                try await mac.open(url: file)
                did = "Opened the video \(name) at its start: it could not be moved to \(VideoWords.time(at)). \(ScreenWords.clean(error.description, limit: 220)) Tell the user."
            }
        } else {
            try await mac.open(url: file)
        }
        noteActed()
        use(file)
        let after = await waitForFront(before) { $0.windowTitle != before.windowTitle || $0.app != before.app }
        return done(did, before: nil, after: after)
    }

    /// This video is now "the last video", and one the session knows by name.
    func use(_ url: URL) {
        lastVideo = url
        knownVideos.removeAll { $0.path == url.path }
        knownVideos.append(url)
        if knownVideos.count > 30 { knownVideos.removeFirst() }
    }

    // MARK: - Files

    /// A file that is there, and not a folder.
    static func isFile(_ url: URL) -> Bool {
        var folder: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &folder) && !folder.boolValue
    }

    static func isVideo(_ url: URL) -> Bool { VideoWords.endings.contains(url.pathExtension.lowercased()) && isFile(url) }

    static func bytes(of url: URL) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? 0
    }

    /// Where a new file goes: in the parts' folder (made if missing), under a name no file there has.
    private func newFile(for source: URL, kind: String, ending: String, _ parts: VideoParts) throws -> URL {
        let folder = parts.folder.standardizedFileURL
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            throw VideoError("The folder for new videos could not be made.")
        }
        let name = VideoWords.newName(for: source, kind: kind, ending: ending) { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) }
        let output = folder.appendingPathComponent(name)
        // The name is made here from a file's name: it must not be able to point anywhere else.
        guard output.standardizedFileURL.deletingLastPathComponent().path == folder.path else {
            throw VideoError("The new video could not be given a name.")
        }
        return output
    }

    // MARK: - The background job

    /// The answer when a job is running: nothing more to do when it is this
    /// very call again, else that one job runs at a time. Nil when none is.
    private func busy(with key: String) -> JSONValue? {
        guard let running = jobs.current else { return nil }
        if running.key == key {
            return Reply.ok("That is already under way. A note will come when it is done: there is nothing more to do or say until then.")
        }
        return Reply.fail("Still \(running.what). Only one video job runs at a time: wait for its note, then ask again.")
    }

    /// The answer to a paste asked for while this same request's cut is still being made: the
    /// clipboard holds something else until the new video is ready. Nil when pasting may go ahead.
    func nothingToPasteYet() -> JSONValue? {
        guard jobs.isFillingClipboard(for: gate.utteranceCount) else { return nil }
        return Reply.fail("The new video is not ready yet, so it was not pasted. Wait for the note that says it is ready, then press cmd+v.")
    }

    private func stillRunning(_ id: Int) throws {
        if !jobs.isCurrent(id) || Task.isCancelled { throw CancellationError() }
    }

    /// Run `work` in the background. What it returns is the note that ends the
    /// job; a failure ends in a note too, worded by `failed`.
    private func start(
        key: String, what: String, fillsClipboard: Bool, failed: @escaping @Sendable (String) -> String,
        _ work: @escaping @Sendable (Int) async throws -> String
    ) {
        guard let id = jobs.begin(key: key, what: what, request: gate.utteranceCount, fillsClipboard: fillsClipboard) else { return }
        let jobs = self.jobs
        let limit = options.videoLimit
        let task = Task {
            let note: String
            do {
                note = try await withTimeout(limit) { try await work(id) }
            } catch is CancellationError {
                _ = jobs.end(id)
                return
            } catch is TimedOut {
                note = failed("It took too long and was given up.")
            } catch let error as VideoError {
                note = failed(error.description)
            } catch {
                note = failed(String(describing: error))
            }
            // Cancelled meanwhile: it says nothing.
            guard jobs.end(id) else { return }
            jobs.post(note)
        }
        jobs.attach(task, to: id)
    }
}
