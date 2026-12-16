import CoreGraphics
import CoreMedia
import Foundation
import SuperSonicTypes
import Testing
@testable import MacControl

@Suite struct RecordingPlanTests {
    /// Four displays: a Retina main one, and three plain ones to the left of it and above.
    static let displays = ControllerTests.displays

    static func plan(window: CGRect?, displays: [DisplayInfo] = displays) -> RecordingPlan? {
        RecordingPlan.make(window: window, displays: displays, microphone: false)
    }

    @Test func theDisplayRecordedIsTheOneTheWindowIsOn() {
        // A small window on the far-left display.
        #expect(Self.plan(window: CGRect(x: -4400, y: -900, width: 230, height: 408))?.display == 5)
        // Straddling two displays: 100 points of it on display 3, 300 on display 4.
        #expect(Self.plan(window: CGRect(x: -784, y: -500, width: 400, height: 300))?.display == 4)
        // No window in front: the main display.
        #expect(Self.plan(window: nil)?.display == 1)
        #expect(Self.plan(window: nil, displays: []) == nil)
    }

    @Test func aRecordingIsNoLongerThan1920PixelsAndNeverEnlarged() {
        // A plain 1920 x 1080 display is recorded as it is.
        #expect(Self.plan(window: CGRect(x: -2094, y: -541, width: 230, height: 408))
            == RecordingPlan(display: 3, width: 1920, height: 1080, microphone: false))
        // A 4K display at 2 pixels a point: halved.
        let big = [DisplayInfo(id: 7, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), scale: 2)]
        #expect(Self.plan(window: nil, displays: big) == RecordingPlan(display: 7, width: 1920, height: 1080, microphone: false))
        // A display turned on its side is limited by its height.
        let tall = [DisplayInfo(id: 8, frame: CGRect(x: 0, y: 0, width: 1440, height: 2560), scale: 1)]
        #expect(Self.plan(window: nil, displays: tall) == RecordingPlan(display: 8, width: 1080, height: 1920, microphone: false))
        // A small display keeps its size.
        let small = [DisplayInfo(id: 9, frame: CGRect(x: 0, y: 0, width: 1280, height: 720), scale: 1)]
        #expect(Self.plan(window: nil, displays: small) == RecordingPlan(display: 9, width: 1280, height: 720, microphone: false))
    }

    @Test func bothSidesAreAnEvenNumberOfPixels() {
        // The Retina main display is 2992 x 1934 pixels. Shrunk to 1920 wide it is 1241 high: one row is dropped.
        #expect(Self.plan(window: CGRect(x: 100, y: 100, width: 800, height: 600))
            == RecordingPlan(display: 1, width: 1920, height: 1240, microphone: false))
        let odd = [DisplayInfo(id: 6, frame: CGRect(x: 0, y: 0, width: 1365, height: 767), scale: 1)]
        #expect(Self.plan(window: nil, displays: odd) == RecordingPlan(display: 6, width: 1364, height: 766, microphone: false))
    }

    @Test func theMicrophoneIsInThePlanOnlyWhenItIsAllowed() {
        #expect(RecordingPlan.make(window: nil, displays: Self.displays, microphone: true)?.microphone == true)
        #expect(RecordingPlan.make(window: nil, displays: Self.displays, microphone: false)?.microphone == false)
    }

    @Test func theCaptureIsThePlansSizeAt30FramesASecond() {
        guard #available(macOS 15.0, *) else { return }
        // Not 1920 x 1080 and not 60 a second: those are what macOS uses when nothing is asked for.
        let capture = RecordingPlan(display: 1, width: 1728, height: 1116, microphone: false).configuration
        #expect(capture.width == 1728)
        #expect(capture.height == 1116)
        #expect(capture.minimumFrameInterval == CMTime(value: 1, timescale: 30))
    }

    @Test func theCaptureTakesTheMacsSoundAndThisAppsOwn() {
        guard #available(macOS 15.0, *) else { return }
        let capture = RecordingPlan(display: 1, width: 1920, height: 1240, microphone: false).configuration
        #expect(capture.capturesAudio)
        #expect(!capture.excludesCurrentProcessAudio)
    }

    @Test func theCaptureTakesTheMicrophoneOnlyWhenThePlanSaysSo() {
        guard #available(macOS 15.0, *) else { return }
        #expect(RecordingPlan(display: 1, width: 1920, height: 1240, microphone: true).configuration.captureMicrophone)
        #expect(!RecordingPlan(display: 1, width: 1920, height: 1240, microphone: false).configuration.captureMicrophone)
    }
}

@Suite struct RecordingFileTests {
    /// 9 March 2026, 20:05:07 in Greenwich, 14:05:07 in Denver.
    static let start = Date(timeIntervalSince1970: 1_773_086_707)
    static let greenwich = TimeZone(identifier: "UTC")!

    @Test func theFileIsNamedByWhenTheRecordingStartedInLocalTime() {
        #expect(RecordingPlan.fileName(at: Self.start, in: Self.greenwich) == "Recording 2026-03-09 at 20.05.07.mp4")
        #expect(RecordingPlan.fileName(at: Self.start, in: TimeZone(identifier: "America/Denver")!) == "Recording 2026-03-09 at 14.05.07.mp4")
    }

    @Test func aNewRecordingNeverTakesTheNameOfAFileThatIsThere() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("supersonic-names-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let first = RecordingPlan.file(in: folder, at: Self.start, in: Self.greenwich)
        #expect(first.lastPathComponent == "Recording 2026-03-09 at 20.05.07.mp4")
        #expect(first.deletingLastPathComponent().path == folder.path)
        try Data().write(to: first)
        let second = RecordingPlan.file(in: folder, at: Self.start, in: Self.greenwich)
        #expect(second.lastPathComponent == "Recording 2026-03-09 at 20.05.07 2.mp4")
        try Data().write(to: second)
        #expect(RecordingPlan.file(in: folder, at: Self.start, in: Self.greenwich).lastPathComponent == "Recording 2026-03-09 at 20.05.07 3.mp4")
    }
}

/// What the recorder does without recording anything. The recordings themselves are in Live/LiveRecordingTests.swift.
@Suite struct ScreenRecorderTests {
    /// A recorder on a Mac that does not allow Screen Recording: it can never start.
    static func refused() -> ScreenRecorder {
        ScreenRecorder(screenAllowed: { false }, microphoneAllowed: { false })
    }

    static func newFolder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("supersonic-recorder-\(UUID().uuidString)")
    }

    @Test func stoppingWhenNothingIsRecordingSaysSo() async {
        let recorder = Self.refused()
        #expect(!recorder.isRecording)
        await #expect { _ = try await recorder.stop() } throws: { "\($0)" == "Nothing is being recorded. Start a recording first." }
    }

    @Test func withoutScreenRecordingPermissionTheErrorSaysWhereToTurnItOn() async {
        let recorder = Self.refused()
        let folder = Self.newFolder()
        await #expect { try await recorder.start(in: folder) } throws: {
            "\($0)" == "Screen Recording permission is off. Turn it on in System Settings, under Privacy and Security, Screen Recording, then try again."
        }
        #expect(!recorder.isRecording)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func aStartThatFailedLeavesTheRecorderReadyToTryAgain() async {
        let recorder = Self.refused()
        let folder = Self.newFolder()
        await #expect(throws: VideoError.self) { try await recorder.start(in: folder) }
        // The same reason again, not "already running".
        await #expect { try await recorder.start(in: folder) } throws: { "\($0)".hasPrefix("Screen Recording permission is off") }
    }
}
