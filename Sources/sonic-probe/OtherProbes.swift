import Foundation
import SonicKit
import SuperSonicTypes

/// `sonic-probe check`: is there an AWS sign-in, and which profiles are on this Mac?
enum SignInProbe {
    static func run(_ arguments: inout Arguments) async -> Int32 {
        let settings = arguments.settings
        let check = await AWSCredentials.check(settings)
        print(check.message)
        print("Profiles on this Mac: \(AWSProfiles.names().count)")
        return check.found ? 0 : 1
    }
}

/// `sonic-probe voices`: does the service take each voice id? One short
/// session a voice: typed text in, and a spoken reply must come back.
enum VoicesProbe {
    static func run(_ arguments: inout Arguments) async -> Int32 {
        let extra = (arguments.value("also") ?? "").split(separator: ",").map(String.init)
        let only = arguments.value("only")?.split(separator: ",").map(String.init)
        let ids = (only ?? NovaSonicSession.voices.map(\.id)) + extra
        var refused = 0
        for id in ids {
            let known = NovaSonicSession.voices.first { $0.id == id }
            let session = NovaSonicSession(settings: arguments.settings, voice: id, model: arguments.value("model") ?? NovaSonicSession.defaultModel)
            let label = (known?.displayName ?? "(not in the list)").padding(toLength: 36, withPad: " ", startingAt: 0)
            let began = Date()
            do {
                try await session.start(system: "You are a voice assistant. Answer in one short sentence.", tools: [])
            } catch {
                refused += 1
                print("\(id.padding(toLength: 12, withPad: " ", startingAt: 0)) \(label) REFUSED: \(error)")
                continue
            }
            let connected = Date().timeIntervalSince(began)
            await session.sendText("Say hello and tell me your name.")
            let asked = Date()
            // What it said, how much voice came back, and when the first of it arrived.
            let reading = Task { () -> (said: String, seconds: Double, first: Double?) in
                var (said, seconds, first): (String, Double, Double?) = ("", 0, nil)
                for await event in session.events {
                    switch event {
                    case .assistantText(let text): said += text
                    case .audio(let pcm):
                        if first == nil { first = Date().timeIntervalSince(asked) }
                        seconds += Double(pcm.count) / 2 / Double(WavFile.rate)
                    case .turnComplete, .closed, .error: return (said, seconds, first)
                    default: break
                    }
                }
                return (said, seconds, first)
            }
            let waited = Task { () -> Void in
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                reading.cancel()  // nothing came back in time: stop listening
            }
            let (said, voiceSeconds, firstAudio) = await reading.value
            waited.cancel()
            await session.stop()
            let ok = voiceSeconds > 0
            if !ok { refused += 1 }
            print(
                "\(id.padding(toLength: 12, withPad: " ", startingAt: 0)) \(label) "
                    + (ok
                        ? String(format: "ok: connect %.0f ms, first audio %.0f ms, %.1f s of voice, said \"%@\"", connected * 1000, (firstAudio ?? 0) * 1000, voiceSeconds, said.trimmingCharacters(in: .whitespaces))
                        : "NO VOICE came back"))
        }
        return refused == 0 ? 0 : 1
    }
}
