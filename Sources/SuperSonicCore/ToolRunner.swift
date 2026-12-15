// The dispatcher: runs one tool call from the voice model against the Mac and
// the vision model, and answers with a short result in plain sentences.
//
// What it keeps between calls:
// - the last snapshot, so `see` right after `see` costs nothing and `click`
//   right after `see` works on the same handles. Anything that acts drops it.
// - which handles the voice model has been shown, so a handle used after the
//   screen moved on is found again by what it was, never by its number alone.
//
// Every acting step passes the safety gate first (see SafetyRules, SafetyGate).
import CoreGraphics
import Foundation
import SuperSonicTypes

public actor ToolRunner {
    let mac: MacControlling
    let sight: Sight
    public nonisolated let gate: SafetyGate
    /// The gate's clock: one clock for "the user's hands were still for" and "I have waited for".
    nonisolated var clock: AgentClock { gate.clock }
    let options: ToolRunnerOptions
    private let onProgress: (@Sendable (ToolProgress) -> Void)?
    /// Asked when a result is ready: are more calls waiting behind this one? The
    /// calls of one burst arrive a moment apart, so this cannot be known when a call starts.
    private let moreWaiting: (@Sendable () -> Bool)?

    /// The newest snapshot taken. Elements handed to the Mac module always come from it.
    private var latest: ScreenSnapshot?
    private var latestAt = -Double.infinity
    private var cacheGood = false
    /// What each handle the voice model has seen stood for, and the snapshot it came from.
    private var shown: [String: ScreenElement] = [:]
    private var shownAt: Date?
    /// What the voice model has been told is on screen, as `ScreenWords.key`s.
    /// It never looks again by itself, so each action's result brings it up to date.
    private var told: Set<String>?
    /// Acting calls that worked lately, to spot the same request heard twice.
    private var recent: [String: (utterance: Int, at: Double)] = [:]
    /// The steps the model has asked for in its current plan, in order, and
    /// what it had asked for when the burst now running was sent. Seen live:
    /// after sending "7, +, 5, =" together, the model sends steps of it again
    /// as each result comes back ("+, 5, =" at once in one run; "+", then
    /// "5", then "=" one by one in another). Run, those turn 12 into 22.
    private var asked: [String] = []
    private var replayBase: [String] = []
    private var replaying = false
    /// Once the model has repeated the tail of a plan, it does so again
    /// after later results (seen live: "=" once more, 0.15 s after the last
    /// result), so until the user speaks again any burst that matches the
    /// tail is a repeat, whenever it arrives.
    private var sawReplay = false
    private var plannedFor = -1
    private var batch = -1
    private var context = CallContext()
    /// Text typed and held back from Return until the user says yes.
    var heldText: String?
    /// The end of what was typed lately, so a destroying command cannot be typed in pieces.
    var typedTail = ""

    public init(
        mac: MacControlling, sight: Sight, gate: SafetyGate = SafetyGate(), options: ToolRunnerOptions = ToolRunnerOptions(),
        moreWaiting: (@Sendable () -> Bool)? = nil, onProgress: (@Sendable (ToolProgress) -> Void)? = nil
    ) {
        self.mac = mac
        self.moreWaiting = moreWaiting
        self.sight = sight
        self.gate = gate
        self.options = options
        self.onProgress = onProgress
    }

    /// Run one call. Never throws: every failure is a result the voice model can say.
    public func run(_ call: ToolCall, _ context: CallContext = CallContext()) async -> JSONValue {
        if gate.isHalted { return Reply.stopped }
        self.context = context
        if context.batch != batch {
            batch = context.batch
            // A new request from the user starts everything afresh.
            if gate.utteranceCount != plannedFor {
                plannedFor = gate.utteranceCount
                asked.removeAll()
                sawReplay = false
            }
            // A burst sent after the model saw all its results is a new plan,
            // unless it has already begun repeating this one.
            replaying = context.stale || sawReplay
            if !replaying { asked.removeAll() }
            replayBase = asked
        }
        // A request with a pause in it is heard twice: the first half, then
        // the whole. The model then repeats the calls of the first half. Doing
        // them again would open a second tab or type the text twice.
        let acts = ["click", "type", "press", "scroll", "open"].contains(call.name)
        let repeatKey = call.name + " " + call.arguments.json
        if acts, let before = recent[repeatKey], clock.now() - before.at < options.repeatWindow, gate.restates(before.utterance) {
            return Reply.ok("That was already done a moment ago, so it was not done again.")
        }
        do {
            let result: JSONValue
            switch call.name {
            case "see": result = try await see()
            case "click": result = try await click(call.arguments)
            case "type": result = try await type(call.arguments)
            case "press": result = try await press(call.arguments)
            case "scroll": result = try await scroll(call.arguments)
            case "open": result = try await open(call.arguments)
            case "look": result = try await look(call.arguments)
            default: return Reply.fail("There is no tool called \(ScreenWords.clean(call.name, limit: 30)). The tools are see, click, type, press, scroll, open and look.")
            }
            if acts, result["ok"]?.bool == true {
                let time = clock.now()
                recent = recent.filter { time - $0.value.at < options.repeatWindow }
                recent[repeatKey] = (gate.utteranceCount, time)
            }
            return result
        } catch is Stopped {
            return Reply.stopped
        } catch is CancellationError {
            return Reply.stopped
        } catch is HandsBusy {
            return Reply.paused
        } catch let error as MacControlError {
            dropCache()
            return Reply.fail(ScreenWords.clean(error.description, limit: 240))
        } catch is TimedOut {
            return Reply.fail("That took too long and was given up.")
        } catch {
            dropCache()
            return Reply.fail("That did not work. \(ScreenWords.clean(String(describing: error), limit: 200))")
        }
    }

    /// The screen changed without a tool (the user did something): forget the snapshot.
    public func screenChanged() { dropCache() }

    // MARK: - Snapshots and handles

    func dropCache() { cacheGood = false }

    /// The screen now: the kept snapshot when nothing has acted since, else a new one.
    func screen() async -> ScreenSnapshot {
        if cacheGood, let latest, clock.now() - latestAt < options.cacheLife { return latest }
        return await freshScreen(keep: true)
    }

    /// A new snapshot. After an action it is not kept for reuse: the screen may still be moving.
    func freshScreen(keep: Bool) async -> ScreenSnapshot {
        var snapshot = await mac.snapshot()
        // An app too busy to answer in time comes back as an empty window
        // (seen live right after typing into TextEdit). Ask once more
        // before telling the model there is nothing there.
        if snapshot.elements.isEmpty, !Task.isCancelled {
            await clock.sleep(for: options.emptyRetry)
            snapshot = await mac.snapshot()
        }
        latest = snapshot
        latestAt = clock.now()
        cacheGood = keep
        return snapshot
    }

    /// Remember which handles the voice model is being shown.
    func show(_ snapshot: ScreenSnapshot) {
        shown = Dictionary(snapshot.elements.map { ($0.id.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        shownAt = snapshot.takenAt
    }

    /// The "already done" answer when this step only repeats a step of the
    /// plan the model had already sent; nil when it should run. Only a burst
    /// the model sent before it had seen its results is held to this: there
    /// the same step again is the model losing its place, not a wish to do
    /// it twice. The first step that is new, and all after it, run.
    func alreadyAsked(_ step: String) -> JSONValue? {
        if replaying {
            if replayBase.contains(step) {
                sawReplay = true
                return Reply.ok("That step was already done, so it was not done again.")
            }
            replaying = false
            if context.index == 0 {
                // A different plan after all.
                sawReplay = false
                asked.removeAll()
            }
        }
        asked.append(step)
        return nil
    }

    /// A step done as part of a longer call: remembered, so the same step sent again alone is known.
    func noteAsked(_ step: String) { asked.append(step) }

    /// The voice model has now been told everything on this screen.
    func tellAll(_ snapshot: ScreenSnapshot) {
        told = Set(snapshot.elements.map(ScreenWords.key))
        show(snapshot)
    }

    /// The result of an action that worked: what was done, what changed, and
    /// the things on screen the voice model has not been told about, with
    /// handles. Measured: after one look it answers later questions from
    /// memory and does not look again, so the news has to come to it. Before
    /// it has read the screen at all, the news is what this action changed.
    func done(_ did: String, before: ScreenSnapshot?, after: ScreenSnapshot, also extra: String = "") -> JSONValue {
        let changes = ScreenWords.changes(from: before, to: after)
        let now = [changes, extra].filter { !$0.isEmpty }.joined(separator: " ")
        // More steps of the same plan are waiting: the screen is about to
        // change again, so the news goes with the last of them.
        if context.moreQueued || (moreWaiting?() ?? false) { return Reply.ok(did, now: now) }
        let known = told ?? Set((before?.elements ?? []).map(ScreenWords.key))
        let (text, _, left, _) = ScreenWords.list(after, budget: options.newsBudget) { !known.contains(ScreenWords.key($0)) }
        tellAll(after)
        var result = Reply.ok(did, now: now)
        if !text.isEmpty, case .object(var fields) = result {
            fields["new"] = .string("<<<" + text + ">>>" + (left > 0 ? " And \(left) more." : ""))
            result = .object(fields)
        }
        return result
    }

    /// The element a handle stands for on the current screen. A handle is
    /// only a number within one snapshot, so on a newer snapshot the thing is
    /// found again by its role, name and place.
    func element(forHandle handle: String, in snapshot: ScreenSnapshot) -> ScreenElement? {
        guard let old = shown[handle] else { return nil }
        if snapshot.takenAt == shownAt { return snapshot.elements.first { $0.id.lowercased() == handle } }
        let same = snapshot.elements.filter { $0.role == old.role && $0.label == old.label && (!old.label.isEmpty || $0.value == old.value) }
        func distance(_ element: ScreenElement) -> CGFloat {
            abs(element.frame.midX - old.frame.midX) + abs(element.frame.midY - old.frame.midY)
        }
        guard let nearest = same.min(by: { distance($0) < distance($1) }) else { return nil }
        // A nameless thing is only the same thing if it has not moved.
        if old.label.isEmpty, old.value.isEmpty, distance(nearest) > 8 { return nil }
        return nearest
    }

    enum Found {
        case element(ScreenElement, ScreenSnapshot)
        /// Found only in a picture: a point to click.
        case point(CGPoint, ScreenSnapshot)
        /// Not found, or not clear: this is the answer for the voice model.
        case reply(JSONValue)
    }

    /// The thing the words mean: by handle, by the snapshot, and last by a picture.
    func find(_ words: String, for purpose: TargetPurpose, tool: String) async throws -> Found {
        let snapshot = await screen()
        var words = words
        if let handle = TargetQuery(words).handle {
            if let element = element(forHandle: handle, in: snapshot) { return .element(element, snapshot) }
            return .reply(Reply.fail("\(handle) is out of date: the screen has changed. Call see again, or say what it is in words."))
        }
        // The model sometimes copies a whole entry of the list: "e4 link Jev result 2".
        // The handle is used when it is good, and the words after it when it is not.
        if let (handle, rest) = TargetQuery.handleAndWords(in: words) {
            if let element = element(forHandle: handle, in: snapshot) { return .element(element, snapshot) }
            words = rest
        }
        switch TargetFinder.choose(words, in: snapshot, for: purpose) {
        case .one(let match):
            return .element(match.element, snapshot)
        case .several(let matches):
            show(snapshot)
            let count = matches.count == 2 ? "Two" : "Three"
            let sameName = Set(matches.map { $0.element.label }).count < matches.count
            let list = matches.map { match -> String in
                let place = sameName ? " " + ScreenWords.place(match.element.frame, in: snapshot.windowFrame) : ""
                return "\(match.element.id) is \(ScreenWords.name(match.element))\(place)."
            }.joined(separator: " ")
            return .reply(Reply.ask("\(count) things match. \(list) Ask the user which one, then call \(tool) with its handle."))
        case .none(let why):
            // The Accessibility tree does not have it. Ask the vision model where it is.
            report("Looking for \(ScreenWords.clean(words, limit: 40))")
            try checkStop()
            guard let shot = try? await mac.screenshot(windowOnly: true) else {
                return .reply(Reply.fail("\(why) Call see to check what is there."))
            }
            let sight = self.sight
            let wanted = words
            let point = try? await withTimeout(options.sightTimeout) { try await sight.point(at: wanted, in: shot) }
            guard let point = point ?? nil else { return .reply(Reply.fail("\(why) Call see to check what is there.")) }
            // The picture says where; the Mac may still know what is there (the user said "More
            // information", the link reads "Learn more"). Then it is pressed by name, its real
            // label goes through the safety rules, and the result can say what it was.
            let under = snapshot.elements.filter { element in
                element.frame.contains(point) && element.enabled && (purpose == .type ? element.canType : element.canPress)
                    && element.frame.width * element.frame.height < 200_000
            }
            if let element = under.min(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) {
                return .element(element, snapshot)
            }
            return .point(point, snapshot)
        }
    }

    // MARK: - Safety and pacing

    struct Stopped: Error {}
    struct HandsBusy: Error {}

    func checkStop() throws {
        if gate.isHalted || Task.isCancelled { throw Stopped() }
    }

    /// Before touching the mouse or keyboard: stop if told to, and wait for
    /// the user's own hands to be still so the two do not fight.
    func beforeActing() async throws {
        try checkStop()
        // Both the stillness and the giving up are read from the gate's clock, and the
        // pause between looks is made on it: a test that owns the clock owns this wait.
        let started = clock.now()
        while gate.secondsSinceUserActivity < options.handsStill {
            if clock.now() - started > options.handsWait { throw HandsBusy() }
            report("Waiting for you")
            await clock.sleep(options.handsPoll)
            try checkStop()
        }
    }

    /// Nil when the action may run; else the answer that asks for a yes or reports a no.
    func needsYes(_ risk: Risk?, key: String, tool: String, did: String? = nil) -> JSONValue? {
        guard let risk else { return nil }
        switch gate.review(key, verb: risk.verb) {
        case .go: return nil
        case .ask: return Reply.confirm(risk.question, tool: tool, did: did)
        case .refused: return Reply.fail("The user said no, so it was not done.")
        }
    }

    func report(_ doing: String, target: CGRect? = nil, acting: Bool = false) {
        onProgress?(ToolProgress(doing: doing, target: target, acting: acting))
    }

    /// Wait briefly for the screen to settle after an action, and read it.
    func settle(from before: ScreenSnapshot?) async -> ScreenSnapshot {
        await clock.sleep(for: options.settle)
        var after = await freshScreen(keep: false)
        if let before, !Self.differs(before, after) {
            await clock.sleep(for: options.settleAgain)
            after = await freshScreen(keep: false)
        }
        return after
    }

    static func differs(_ a: ScreenSnapshot, _ b: ScreenSnapshot) -> Bool {
        if a.app != b.app || a.pid != b.pid || a.windowTitle != b.windowTitle || a.elements.count != b.elements.count { return true }
        for (x, y) in zip(a.elements, b.elements)
        where x.role != y.role || x.label != y.label || x.value != y.value || x.focused != y.focused || x.frame != y.frame {
            return true
        }
        return false
    }
}
