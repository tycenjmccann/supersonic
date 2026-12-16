// SuperSonic: a voice agent for the Mac built on Amazon Nova Sonic.
// This is the menu-bar app. The same binary can also draw its own interface
// to PNG files, check itself, and do a short smoke run (see LaunchMode).
import AppKit
import MacControl

// The program starts on the main thread; say so, because everything from here on is interface code.
MainActor.assumeIsolated {
    switch LaunchMode(arguments: Array(CommandLine.arguments.dropFirst())) {
    case .help:
        print(LaunchMode.usage)
    case let .invalid(message):
        FileHandle.standardError.write(Data("\(message)\n\n\(LaunchMode.usage)\n".utf8))
        exit(2)
    case .selfTest:
        exit(SelfTest.run())
    case .allowQuickTime:
        // No interface: the only thing on screen is macOS's own question.
        let answered = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var allowed = false
        Task.detached {
            allowed = await QuickTimePlayer.askToControl()
            answered.signal()
        }
        answered.wait()
        print(allowed ? "SuperSonic may control QuickTime Player." : "SuperSonic may not control QuickTime Player (not allowed, or not answered).")
        exit(allowed ? 0 : 1)
    case let .shot(name, out, scale):
        exit(ShotRunner.run(name: name, out: out, scale: scale))
    case let .smoke(options):
        var environment =
            options.real
            ? CompositionRoot.realSmoke(noAudio: options.noAudio)
            : (options.live ? CompositionRoot.liveWithoutOnboarding() : CompositionRoot.smoke(stuck: options.stuck))
        // The global shortcuts belong to the app the user is running; a smoke run never asks for them.
        environment.registersHotkeys = false
        environment.showsInterface = !options.hidden
        if let folder = options.logFolder {
            environment.logFolder = URL(fileURLWithPath: folder, isDirectory: true)
            environment.store.set(true, for: AppSettings.Key.sessionLog)
        }
        AppMain.run(environment: environment, smoke: options)
    case let .app(scripted):
        AppMain.run(environment: CompositionRoot.live(scripted: scripted), smoke: nil)
    }
}
