// Checks of settings and of onboarding: the rule that picks the step, and
// the model that asks macOS, against stand-in permissions. Each of the
// onboarding checks protects against a bug the app this one replaces had.
import Foundation
import SuperSonicCore
import SuperSonicTypes

extension SelfTest {
    /// Lets queued work on the main actor and background tasks run, until `done` or a time limit.
    static func wait(_ seconds: Double = 2, until done: () -> Bool) {
        let deadline = Date().addingTimeInterval(seconds)
        while !done() && Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
    }

    static func settings(_ t: inout TestLog) {
        t.group("settings")
        let store = MemoryStore()
        let fresh = AppSettings(store: store)
        t.equal(fresh.aws, AWSSettings(profile: nil, region: "us-east-1"), "a fresh install uses the default sign-in in us-east-1")
        t.equal(fresh.voice, Catalog.defaultVoice, "and the default voice")
        t.equal(fresh.session.visionModel, nil, "and leaves the vision model to SonicKit")
        t.equal(fresh.placement, .standard, "the display starts at the top centre")
        t.equal(fresh.toggleHotkey, .defaultToggle, "default start shortcut")
        t.equal(fresh.muteHotkey, .defaultMute, "default mute shortcut")
        t.check(!fresh.onboardingFinished && !fresh.awsConfirmed, "onboarding has not been done")
        t.check(fresh.hotkeyProblem == nil, "no complaint about shortcuts")
        t.check(!fresh.keepsSessionLog && !fresh.sessionLogIsOn, "no session log is kept unless asked for")
        let logging = AppSettings(store: MemoryStore())
        logging.keepsSessionLog = true
        t.check(logging.sessionLogIsOn, "the switch in Settings turns the log on")
        let switched = MemoryStore(["log.sessions": true])
        t.check(AppSettings(store: switched).keepsSessionLog, "the key is log.sessions, and a stored true shows as on")
        let late = AppSettings(store: switched)
        switched.set(false, for: "log.sessions")
        t.check(!late.sessionLogIsOn, "a change made outside the app counts at the next Start")
        late.refreshSessionLog()
        t.check(!late.keepsSessionLog, "and shows in Settings when it is opened")

        t.check(fresh.notes.isEmpty && fresh.session.notes.isEmpty, "no notes unless the user writes some")
        let noted = MemoryStore()
        let writer = AppSettings(store: noted)
        writer.notes = "My browser is Chrome."
        t.equal(noted.string("notes"), "My browser is Chrome.", "the key is notes")
        t.equal(writer.session.notes, "My browser is Chrome.", "the next session is given the notes")
        noted.set("  Use the tool called build-it.\n", for: "notes")
        t.equal(writer.session.notes, "Use the tool called build-it.", "a change made outside the app counts at the next Start, tidied")
        t.equal(AppSettings(store: noted).notes, "  Use the tool called build-it.\n", "and Settings shows what is stored")
        t.check(CompositionRoot.agentOptions(writer.session).spec(video: false).system.hasSuffix("Use the tool called build-it."), "the agent is told the notes")
        t.check(CompositionRoot.agentOptions(writer.session).spec(video: true).system.hasSuffix("Use the tool called build-it."), "last, after the video tools' section too")
        writer.notes = ""
        t.check(!noted.keys.contains("notes"), "emptied notes are not stored at all")
        t.equal(CompositionRoot.agentOptions(writer.session).spec(video: true).system, AgentOptions().spec(video: true).system, "and without notes it is told the shipped instructions alone")
        t.check(CompositionRoot.videoFolder.path.hasSuffix("/Movies/SuperSonic"), "recordings and cuts go to a SuperSonic folder in Movies")

        fresh.awsProfile = "demo"
        fresh.awsRegion = "eu-north-1"
        fresh.voice = "amy"
        fresh.visionModel = "amazon.nova-2-lite-v1:0"
        fresh.placement = HUDPlacement(anchor: .custom, unit: CGPoint(x: 0.25, y: 0.75))
        fresh.onboardingFinished = true
        fresh.awsConfirmed = true
        fresh.markAsked(.screenRecording)
        let again = AppSettings(store: store)
        t.equal(again.session, SessionConfig(aws: AWSSettings(profile: "demo", region: "eu-north-1"), voice: "amy", visionModel: "amazon.nova-2-lite-v1:0"), "choices are still there after a restart")
        t.equal(again.placement, HUDPlacement(anchor: .custom, unit: CGPoint(x: 0.25, y: 0.75)), "so is the display's place")
        t.check(again.onboardingFinished && again.awsConfirmed, "so is onboarding")
        t.check(again.asked(.screenRecording) && !again.asked(.accessibility), "and which permissions macOS was asked for")

        // Only names and choices are ever stored.
        let allowed: Set<String> = [
            "aws.profile", "aws.region", "voice", "vision.model", "display.anchor", "display.unit.x", "display.unit.y",
            "onboarding.finished", "onboarding.awsConfirmed", "onboarding.asked.screenRecording",
        ]
        t.equal(Set(store.keys), allowed, "nothing but these keys is stored")

        let odd = AppSettings(store: MemoryStore(["aws.region": "mars-north-1", "aws.profile": "   ", "voice": "", "display.anchor": "sideways"]))
        t.equal(odd.awsRegion, "us-east-1", "a Region without Nova Sonic falls back")
        t.equal(odd.awsProfile, nil, "a blank profile is no profile")
        t.equal(odd.voice, Catalog.defaultVoice, "a blank voice falls back")
        // "greta" was offered by an early build and is not a voice the service has: it would fail every session.
        t.equal(AppSettings(store: MemoryStore(["voice": "greta"])).session.voice, Catalog.defaultVoice, "a stored voice the service does not have becomes the default")
        t.equal(AppSettings(store: MemoryStore(["voice": "Tiffany "])).session.voice, "tiffany", "a voice is sent in lower case, as the service wants it")
        t.equal(AppSettings(store: MemoryStore(["vision.model": "automatic"])).session.visionModel, nil, "Automatic leaves the vision model to SonicKit")
        t.equal(odd.placement, .standard, "an unknown place falls back")

        let badKeys = AppSettings(store: MemoryStore(["hotkey.toggle": "opt+s", "hotkey.mute": "ctrl+shift+k"]))
        t.equal(badKeys.toggleHotkey, .defaultToggle, "a shortcut that breaks the rules is not used")
        t.check(badKeys.hotkeyProblem?.contains("opt+s") == true, "and the reason is kept, naming it")
        t.equal(badKeys.muteHotkey, Hotkey(key: "k", modifiers: [.control, .shift]), "a good stored shortcut is used")
        let same = AppSettings(store: MemoryStore(["hotkey.toggle": "ctrl+opt+m"]))
        t.check(same.toggleHotkey != same.muteHotkey, "start and mute never share one shortcut")
        t.check(same.hotkeyProblem != nil, "and that is explained")
    }

    static func onboardingFlow(_ t: inout TestLog) {
        t.group("onboarding steps")
        var facts = OnboardingFacts()
        t.equal(OnboardingFlow.step(for: facts), .microphone, "starts with the microphone")
        facts.microphone = .denied
        t.equal(OnboardingFlow.step(for: facts), .microphone, "a refused microphone is still needed")
        facts.microphone = .granted
        t.equal(OnboardingFlow.step(for: facts), .accessibility, "then Accessibility")
        facts.accessibility = true
        t.equal(OnboardingFlow.step(for: facts), .screenRecording, "then Screen Recording")
        facts.screenRecording = true
        t.equal(OnboardingFlow.step(for: facts), .aws, "after the relaunch macOS forces, it resumes at AWS sign-in, not at the start")
        facts.awsConfirmed = true
        t.equal(OnboardingFlow.step(for: facts), .hello, "then say hello")
        facts.finished = true
        t.equal(OnboardingFlow.step(for: facts), nil, "then nothing")

        // Every combination: the step is the first one still needed, and never one already granted.
        var combinations = 0
        for microphone in [PermissionState.granted, .denied, .notAsked] {
            for bits in 0..<16 {
                let all = OnboardingFacts(
                    microphone: microphone, accessibility: bits & 1 != 0, screenRecording: bits & 2 != 0, awsConfirmed: bits & 4 != 0,
                    finished: bits & 8 != 0)
                let step = OnboardingFlow.step(for: all)
                let firstNeeded = OnboardingStep.allCases.first { !all.granted($0) }
                combinations += 1
                if step != firstNeeded || (step.map(all.granted) ?? false) {
                    t.check(false, "wrong step \(String(describing: step)) for \(all)")
                }
            }
        }
        t.equal(combinations, 48, "all 48 combinations were tried")

        let revoked = OnboardingFacts(microphone: .granted, accessibility: false, screenRecording: true, awsConfirmed: true, finished: true)
        t.equal(OnboardingFlow.step(for: revoked), .accessibility, "a permission taken away later is asked for again")
        t.equal(revoked.missingPermissions, [.accessibility], "and is the one named as missing")

        let none = OnboardingFacts()
        t.equal(OnboardingFlow.step(for: none, skipped: [.microphone]), .accessibility, "a skipped step is passed over")
        t.equal(OnboardingFlow.step(for: none, skipped: Set(OnboardingStep.allCases)), nil, "everything skipped leaves nothing")
        let marks = OnboardingFlow.progress(for: OnboardingFacts(microphone: .granted), skipped: [.accessibility]).map(\.mark)
        t.equal(marks, [.done, .skipped, .current, .todo, .todo], "the list marks done, skipped, current and to do")

        t.check(OnboardingFlow.opensByItself(none), "unfinished onboarding opens by itself")
        t.check(!OnboardingFlow.opensByItself(revoked), "finished onboarding does not, even with a permission missing")
    }

    static func onboardingModel(_ t: inout TestLog) {
        t.group("onboarding")
        func make(_ store: MemoryStore, _ permissions: FixedPermissions) -> OnboardingModel {
            let model = OnboardingModel(settings: AppSettings(store: store), permissions: permissions, checker: FixedSignIn())
            model.settingsDelay = 0
            return model
        }

        // Ask macOS first, open Settings second.
        var store = MemoryStore()
        var permissions = FixedPermissions(microphone: .granted, accessibility: false, screenRecording: false)
        var model = make(store, permissions)
        var answered = 0
        model.onAnswered = { answered += 1 }
        t.equal(model.step, .accessibility, "a granted microphone is not shown")
        model.allow()
        t.equal(permissions.calls, ["ask accessibility", "settings accessibility"], "macOS is asked before its Settings page is opened")
        t.equal(model.waiting, .accessibility, "and the window says it is waiting")
        t.check(model.settings.asked(.accessibility), "that it was asked is remembered")
        model.refresh()
        t.equal(answered, 0, "nothing comes to the front while the switch is still off")
        // The user turns the switch on in System Settings.
        permissions.accessibility = true
        model.refresh()
        t.equal(model.step, .screenRecording, "when the switch goes on, the next step shows")
        t.equal(answered, 1, "and the window is brought back to the front, once")
        t.equal(model.waiting, nil, "and it stops waiting")
        model.refresh()
        t.equal(answered, 1, "not again on the next look")

        // Screen Recording, then the relaunch.
        model.allow()
        t.equal(Array(permissions.calls.suffix(2)), ["ask screenRecording", "settings screenRecording"], "Screen Recording is asked for the same way")
        let afterRelaunch = FixedPermissions()
        let resumed = make(store, afterRelaunch)
        t.equal(resumed.step, .aws, "after the relaunch it resumes at the first step still needed")
        t.equal(resumed.progress.prefix(3).map(\.mark), [.done, .done, .done], "and the three permissions show as done")
        t.check(resumed.askedBefore(.screenRecording), "what was asked before the relaunch is still known")
        // Still not granted after a relaunch: the same step again, never an earlier one.
        let notYet = make(store, FixedPermissions(screenRecording: false))
        t.equal(notYet.step, .screenRecording, "if the switch was not turned on, it is the same step again")

        // The microphone: asked once; a "no" is not a trap.
        store = MemoryStore()
        permissions = FixedPermissions(microphone: .notAsked, accessibility: false, screenRecording: false)
        permissions.microphoneAnswer = true
        model = make(store, permissions)
        answered = 0
        model.onAnswered = { answered += 1 }
        model.allow()
        t.equal(permissions.calls, ["ask microphone"], "the microphone is asked for, with no Settings page")
        t.equal(model.step, .accessibility, "Allow moves on")
        t.equal(answered, 1, "and the window comes back when the question is answered")

        permissions = FixedPermissions(microphone: .notAsked, accessibility: false, screenRecording: false)
        permissions.microphoneAnswer = false
        model = make(MemoryStore(), permissions)
        model.allow()
        t.equal(model.step, .microphone, "after a no, the microphone is still the step")
        t.equal(model.facts.microphone, .denied, "known as refused")
        t.equal(model.waiting, nil, "not left waiting for an answer that already came")
        model.allow()
        t.equal(permissions.calls, ["ask microphone", "settings microphone"], "macOS will not ask twice, so the button opens its Settings page")
        model.skip()
        t.equal(model.step, .accessibility, "and Skip gets past it")
        model.skip()
        model.skip()
        t.equal(model.step, .aws, "every permission can be skipped")
        model.begin()
        t.equal(model.step, .microphone, "skipped steps come back the next time the window opens")

        // AWS and hello.
        store = MemoryStore()
        model = make(store, FixedPermissions())
        var started = 0
        var stopped = 0
        model.onStartSession = { started += 1 }
        model.onStopSession = { stopped += 1 }
        t.equal(model.step, .aws, "with all permissions, AWS is the step")
        model.confirmAWS()
        t.equal(model.step, .hello, "Continue goes to say hello")
        t.check(AppSettings(store: store).awsConfirmed, "and that is stored")
        model.sayHello()
        t.equal(started, 1, "say hello starts a session")
        model.agentChanged(AgentStatus(phase: .listening))
        t.equal(model.hello, .running("Listening"), "the window follows the session")
        model.agentChanged(AgentStatus(phase: .error, error: "No AWS sign-in."))
        t.equal(model.hello, .failed("No AWS sign-in."), "a failure is shown in its own words")
        model.backToAWS()
        t.equal(model.step, .aws, "from a failure, back to AWS sign-in")
        t.equal(stopped, 1, "which stops the session")
        model.confirmAWS()
        model.sayHello()
        model.agentChanged(AgentStatus(phase: .hearing))
        t.equal(model.hello, .running("Hearing You"), "hearing is shown")
        model.agentChanged(AgentStatus(phase: .thinking, heard: "hello"))
        t.equal(model.hello, .heard, "once it has heard the user, hello is done")
        model.agentChanged(AgentStatus(phase: .error, error: "late"))
        t.equal(model.hello, .heard, "and stays done")
        t.check(!AppSettings(store: store).onboardingFinished, "onboarding is not finished until Finish")
        model.finish()
        t.equal(model.step, nil, "Finish leaves nothing to do")
        t.check(AppSettings(store: store).onboardingFinished, "and that is stored")

        // Finished long ago; a permission was taken away.
        let later = make(store, FixedPermissions(accessibility: false))
        t.equal(later.step, .accessibility, "a permission taken away later is the step when the window is opened")
        t.equal(later.progress.map(\.mark), [.done, .current, .done, .done, .done], "and the only one not done")

        // The AWS block.
        let settings = AppSettings(store: MemoryStore(["aws.profile": "gone"]))
        let choice = AWSChoiceModel(settings: settings, checker: FixedSignIn(found: false))
        choice.load()
        t.equal(choice.profiles, ["default", "demo", "sandbox"], "the profiles found on the Mac are listed")
        t.equal(settings.awsProfile, nil, "a stored profile that no longer exists is dropped")
        wait { choice.report != nil }
        t.equal(choice.report?.found, false, "a missing sign-in is reported")
        t.equal(choice.report.map { CommandText.commands(in: $0.message) }, ["aws sso login", "aws configure"], "with what to run")
        choice.choose(region: "nowhere-1")
        t.equal(settings.awsRegion, "us-east-1", "a Region without Nova Sonic cannot be chosen")

        // Two checks in flight: only the answer to the latest question is shown.
        let slow = AWSChoiceModel(settings: AppSettings(store: MemoryStore()), checker: SlowSignIn())
        slow.choose(profile: "slow")
        slow.choose(profile: "fast")
        wait { slow.report != nil && !slow.checking }
        wait(0.4) { false }
        t.equal(slow.report?.message, "fast", "a slow answer to an old question does not replace the latest one")
    }
}

/// Answers for the profile "slow" late, to check that stale answers are dropped.
private struct SlowSignIn: AWSSignInChecking {
    func profileNames() -> [String] { ["fast", "slow"] }

    func check(_ settings: AWSSettings) async -> SignInReport {
        let profile = settings.profile ?? ""
        if profile == "slow" { try? await Task.sleep(nanoseconds: 250_000_000) }
        return SignInReport(found: true, message: profile)
    }
}
