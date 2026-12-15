// The three macOS permissions SuperSonic needs, behind a protocol so the
// onboarding logic can be tested and drawn without touching the real ones.
//
// The order of the two calls on each permission matters: ASKING macOS is
// what puts SuperSonic in the list in System Settings with a switch beside
// it. Opening the Settings page first shows a list without the app in it.
import AVFoundation
import AppKit
import ApplicationServices
import CoreGraphics
import ScreenCaptureKit

@MainActor
protocol PermissionsProviding: AnyObject {
    var microphone: PermissionState { get }
    var accessibility: Bool { get }
    var screenRecording: Bool { get }
    /// Ask macOS for the permission. For the microphone the answer comes
    /// back through `answered`; for the other two macOS only shows its own
    /// prompt and adds the app to its list, and the answer is seen by
    /// reading the state again.
    func ask(_ step: OnboardingStep, answered: @escaping @MainActor (Bool) -> Void)
    /// Open the page of System Settings that holds the switch.
    func openSettings(_ step: OnboardingStep)
}

@MainActor
final class SystemPermissions: PermissionsProviding {
    var microphone: PermissionState {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return .granted
        case .denied, .restricted: return .denied
        case .notDetermined: return .notAsked
        @unknown default: return .notAsked
        }
    }

    var accessibility: Bool { AXIsProcessTrusted() }

    /// macOS only tells a running app about a new Screen Recording grant
    /// after it is relaunched, which is why onboarding has to resume.
    var screenRecording: Bool { CGPreflightScreenCaptureAccess() }

    func ask(_ step: OnboardingStep, answered: @escaping @MainActor (Bool) -> Void) {
        switch step {
        case .microphone:
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                Task { @MainActor in answered(granted) }
            }
        case .accessibility:
            let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            answered(AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary))
        case .screenRecording:
            let granted = CGRequestScreenCaptureAccess()
            if !granted { tryACapture() }
            answered(granted)
        case .aws, .hello:
            answered(true)
        }
    }

    /// Asking is not always enough: macOS lists an app under Screen Recording
    /// once it has actually tried to capture. These tries are what put
    /// SuperSonic in that list with a switch to turn on. They return nothing
    /// useful without the permission, and that is fine.
    func tryACapture() {
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { _, _ in }
        if let stream = CGDisplayStream(
            dispatchQueueDisplay: CGMainDisplayID(), outputWidth: 2, outputHeight: 2,
            pixelFormat: Int32(kCVPixelFormatType_32BGRA), properties: nil, queue: .global(),
            handler: { _, _, _, _ in }
        ) {
            stream.start()
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { stream.stop() }
        }
    }

    func openSettings(_ step: OnboardingStep) {
        // The button reads "Open System Settings" once macOS has been asked;
        // make the try again here, or an app that was never listed stays unlisted.
        if step == .screenRecording, !screenRecording { tryACapture() }
        let pane: String
        switch step {
        case .microphone: pane = "Privacy_Microphone"
        case .accessibility: pane = "Privacy_Accessibility"
        case .screenRecording: pane = "Privacy_ScreenCapture"
        case .aws, .hello: return
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Fixed answers, for pictures, the smoke run and tests. It records what was
/// asked, in order, so a test can prove "ask first, then open Settings".
@MainActor
final class FixedPermissions: PermissionsProviding {
    var microphone: PermissionState
    var accessibility: Bool
    var screenRecording: Bool
    private(set) var calls: [String] = []
    /// What the microphone prompt answers; nil leaves it unanswered (the prompt is still up).
    var microphoneAnswer: Bool?

    init(microphone: PermissionState = .granted, accessibility: Bool = true, screenRecording: Bool = true) {
        self.microphone = microphone
        self.accessibility = accessibility
        self.screenRecording = screenRecording
    }

    func ask(_ step: OnboardingStep, answered: @escaping @MainActor (Bool) -> Void) {
        calls.append("ask \(step.rawValue)")
        if step == .microphone {
            guard let answer = microphoneAnswer else { return }
            microphone = answer ? .granted : .denied
            answered(answer)
        } else {
            answered(false)
        }
    }

    func openSettings(_ step: OnboardingStep) { calls.append("settings \(step.rawValue)") }
}
