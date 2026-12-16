import AVFoundation
import CoreGraphics
import Foundation
import SuperSonicTypes
import Testing
@testable import SonicVideo

@Suite struct ShrinkPlanTests {
    /// A 1080p recording at 30 frames a second with sound.
    func recording(minutes: Double) -> ShrinkPlan.Video {
        ShrinkPlan.Video(seconds: minutes * 60, shown: CGSize(width: 1920, height: 1080), framesPerSecond: 30, hasSound: true)
    }

    let megabyte = 1_000_000

    @Test func aLongerVideoGetsFewerFramesThenASmallerPicture() throws {
        func plan(_ minutes: Double) throws -> String {
            let plan = try ShrinkPlan.first(for: recording(minutes: minutes), byteLimit: 20 * megabyte)
            return "\(plan.size.width)x\(plan.size.height) at \(Int(plan.framesPerSecond)), sound \(plan.sound?.bits ?? 0)"
        }
        #expect(try plan(2) == "1920x1080 at 5, sound 32000")
        #expect(try plan(5) == "1920x1080 at 5, sound 32000")
        #expect(try plan(10) == "1920x1080 at 2, sound 32000")
        #expect(try plan(20) == "1920x1080 at 1, sound 24000")
        #expect(try plan(30) == "1280x720 at 1, sound 16000")
        #expect(try plan(50) == "1280x720 at 1, sound 12000")
    }

    @Test func anHourFitsIn25MegabytesAndNotIn20() throws {
        let hour = try ShrinkPlan.first(for: recording(minutes: 60), byteLimit: 25 * megabyte)
        #expect(hour.size == PictureSize(width: 1280, height: 720))
        #expect(hour.framesPerSecond == 1)
        #expect(hour.sound == SoundFormat(rate: 16_000, channels: 1, bits: 12_000))

        #expect(throws: VideoError("The video is 1 hour long. About 50 minutes 30 seconds is the most that fits in 20 MB "
                + "and can still be read. Cut it shorter first")) {
            try ShrinkPlan.first(for: recording(minutes: 60), byteLimit: 20 * megabyte)
        }
    }

    @Test func theLengthSaidToFitIsTheLongestThatDoes() throws {
        // 50 minutes 30 seconds, from the test above: that fits, and ten seconds more does not.
        #expect(throws: Never.self) { try ShrinkPlan.first(for: recording(minutes: 50.5), byteLimit: 20 * megabyte) }
        #expect(throws: VideoError.self) { try ShrinkPlan.first(for: recording(minutes: 50.5 + 10 / 60), byteLimit: 20 * megabyte) }
    }

    @Test func whatThePlanSpendsComesToTheAimAndNoMore() throws {
        for minutes in [8.0, 15, 25, 40] {
            let video = recording(minutes: minutes)
            let plan = try ShrinkPlan.first(for: video, byteLimit: 20 * megabyte)
            let bytes = plan.spend * video.seconds / 8 + ShrinkPlan.wrapperBytes
            #expect(abs(bytes - 0.93 * 20_000_000) < 1, "\(minutes) minutes: \(bytes) bytes")
        }
        // A short video has more room than it can use: three times its need, and the rest is left.
        let short = try ShrinkPlan.first(for: recording(minutes: 1), byteLimit: 20 * megabyte)
        #expect(short.spend * 60 / 8 < 6_000_000)
        #expect(short.pictureBits == Int(1920 * 1080 * 0.12 * 3 / 1.36))
    }

    @Test func thePictureIsAskedForLessByHowFarTheEncoderRunsOver() throws {
        let video = recording(minutes: 10)
        let plan = try ShrinkPlan.first(for: video, byteLimit: 20 * megabyte)
        let sound: Double = 32_000 * 1.02
        let index: Double = (2 * 14 + 15.625 * 5.2) * 8
        #expect(abs(Double(plan.pictureBits) - (plan.spend - sound - index) / 1.09) < 1)
        // A key frame every 120 frames or so: every minute at two frames a second.
        #expect(plan.keyFrameEvery == 60)
        #expect(try ShrinkPlan.first(for: recording(minutes: 2), byteLimit: 20 * megabyte).keyFrameEvery == 24)
        #expect(try ShrinkPlan.first(for: recording(minutes: 40), byteLimit: 20 * megabyte).keyFrameEvery == 120)
    }

    @Test func thePictureIsNeverBiggerAndTheFramesNeverFasterThanTheSource() throws {
        let small = ShrinkPlan.Video(seconds: 60, shown: CGSize(width: 640, height: 360), framesPerSecond: 3, hasSound: true)
        for limit in [50 * megabyte, megabyte, 200_000] {
            let plan = try ShrinkPlan.first(for: small, byteLimit: limit)
            #expect(plan.size == PictureSize(width: 640, height: 360))
            #expect(plan.framesPerSecond <= 3)
        }
        #expect(try ShrinkPlan.first(for: small, byteLimit: 50 * megabyte).framesPerSecond == 3)
        // A Retina recording comes down to 1080 on its short side, and its need is counted from there.
        let retina = ShrinkPlan.Video(seconds: 120, shown: CGSize(width: 3456, height: 2234), framesPerSecond: 60, hasSound: true)
        let plan = try ShrinkPlan.first(for: retina, byteLimit: 20 * megabyte)
        #expect(plan.size == PictureSize(width: 1670, height: 1080))
        #expect(plan.framesPerSecond == 5)
        #expect(plan.pictureBits == Int(1670 * 1080 * 0.12 * 3 / 1.36))
    }

    @Test func aVideoWithNoSoundSpendsNothingOnSound() throws {
        let silent = ShrinkPlan.Video(seconds: 1200, shown: CGSize(width: 1920, height: 1080), framesPerSecond: 30, hasSound: false)
        let plan = try ShrinkPlan.first(for: silent, byteLimit: 20 * megabyte)
        #expect(plan.sound == nil)
        // All but the index goes to the picture: 14 bytes a frame at one frame a second.
        #expect(abs(Double(plan.pictureBits) * 1.08 - (plan.spend - 14 * 8)) < 2)
    }

    @Test func aSecondTryAimsUnderWhatTheFirstCameOutAt() throws {
        let video = recording(minutes: 10)
        let limit = 20 * megabyte
        let first = try ShrinkPlan.first(for: video, byteLimit: limit)
        // The first try came out a quarter over the limit.
        let second = try first.next(for: video, byteLimit: limit, wrote: 25 * megabyte)
        #expect(abs(second.spend - first.spend * 0.93 * 20 / 25) < 1)
        // Just over: still a real step down, a tenth.
        let nudged = try first.next(for: video, byteLimit: limit, wrote: limit + 1)
        #expect(abs(nudged.spend - first.spend * 0.9) < 1)
        // With the last step already as low as it goes, there is no second try.
        let edge = try ShrinkPlan.first(for: recording(minutes: 50.5), byteLimit: limit)
        #expect(throws: VideoError.self) { try edge.next(for: recording(minutes: 50.5), byteLimit: limit, wrote: limit + 1) }
    }
}

@Suite struct CutPlanTests {
    let frame = 1.0 / 30

    @Test func stretchesAreHeldInsideTheVideoInWholeFramesInTheOrderGiven() {
        let pieces = CutPlan.pieces([
            VideoRange(start: 5, end: 6), VideoRange(start: -2, end: 1.5), VideoRange(start: 7.5, end: 99),
            VideoRange(start: 2, end: 2.05), VideoRange(start: 3, end: .infinity),
        ], within: 0...8, frame: frame)
        #expect(pieces == [
            CutPlan.Piece(start: 5, frames: 30), CutPlan.Piece(start: 0, frames: 45), CutPlan.Piece(start: 7.5, frames: 15),
            // 0.05 seconds is one whole frame and half of another: the half is dropped.
            CutPlan.Piece(start: 2, frames: 1), CutPlan.Piece(start: 3, frames: 150),
        ])
    }

    @Test func aVideoWhosePictureStartsLateHoldsStretchesToThePicture() {
        let pieces = CutPlan.pieces([VideoRange(start: 0, end: 2), VideoRange(start: 6, end: 9)], within: 0.5...7, frame: frame)
        #expect(pieces == [CutPlan.Piece(start: 0.5, frames: 45), CutPlan.Piece(start: 6, frames: 30)])
    }

    @Test func aTrackGivesAStretchOnlyThePartItHasAtItsOwnPlace() throws {
        func seconds(_ from: Double, _ to: Double) -> CMTimeRange {
            CMTimeRange(start: CMTime(seconds: from, preferredTimescale: 600), end: CMTime(seconds: to, preferredTimescale: 600))
        }
        // A track that starts late: its part goes that much later in the stretch.
        let late = try #require(CutPlan.part(of: seconds(1, 3), in: seconds(2, 8)))
        #expect(late.part == seconds(2, 3))
        #expect(late.after.seconds == 1)
        // One that ends early: its part is at the start of the stretch, and shorter.
        let early = try #require(CutPlan.part(of: seconds(3, 5), in: seconds(0, 4)))
        #expect(early.part == seconds(3, 4))
        #expect(early.after.seconds == 0)
        // One that covers the stretch, and one that has none of it.
        #expect(try #require(CutPlan.part(of: seconds(1, 3), in: seconds(0, 8))).part == seconds(1, 3))
        #expect(CutPlan.part(of: seconds(5, 6), in: seconds(0, 4)) == nil)
    }

    @Test func stretchesWithNothingInThemAreDropped() {
        let nothing = [
            VideoRange(start: 8, end: 9), VideoRange(start: -5, end: 0), VideoRange(start: 4, end: 4), VideoRange(start: 4, end: 3),
            VideoRange(start: 1, end: 1.02), VideoRange(start: .nan, end: 3), VideoRange(start: 1, end: .nan),
        ]
        #expect(CutPlan.pieces(nothing, within: 0...8, frame: frame).isEmpty)
    }

    @Test func aCutGetsTheBitsItsPictureCanUseAndNotFarMoreThanTheSourceHad() {
        let hd = PictureSize(width: 1920, height: 1080)
        // A rich source: a tenth of a bit for every pixel of every frame, up to 30 frames a second.
        #expect(CutPlan.bits(for: hd, framesPerSecond: 30, source: 20_000_000) == 6_220_800)
        #expect(CutPlan.bits(for: hd, framesPerSecond: 60, source: 20_000_000) == 6_220_800)
        // A lean source: twice what it has.
        #expect(CutPlan.bits(for: hd, framesPerSecond: 30, source: 1_500_000) == 3_000_000)
        // A very lean one still gets a megabit, a small picture what it can use, and never under 100 kilobits.
        #expect(CutPlan.bits(for: hd, framesPerSecond: 30, source: 200_000) == 1_000_000)
        #expect(CutPlan.bits(for: PictureSize(width: 320, height: 180), framesPerSecond: 30, source: 2_000_000) == 172_800)
        #expect(CutPlan.bits(for: PictureSize(width: 160, height: 90), framesPerSecond: 30, source: 2_000_000) == 100_000)
        // A source that does not say what it has.
        #expect(CutPlan.bits(for: hd, framesPerSecond: 30, source: 0) == 6_220_800)
    }
}

@Suite struct PictureSizeTests {
    @Test func aPictureKeepsItsSizeUnlessItMustBeSmaller() {
        #expect(PictureSize.fitting(CGSize(width: 1920, height: 1080)) == PictureSize(width: 1920, height: 1080))
        #expect(PictureSize.fitting(CGSize(width: 1920, height: 1080), shortSide: 720) == PictureSize(width: 1280, height: 720))
        // Never enlarged.
        #expect(PictureSize.fitting(CGSize(width: 640, height: 360), shortSide: 720) == PictureSize(width: 640, height: 360))
        // The short side is the width of a tall picture.
        #expect(PictureSize.fitting(CGSize(width: 1080, height: 1920), shortSide: 720) == PictureSize(width: 720, height: 1280))
    }

    @Test func widthAndHeightAreEvenNumbers() {
        #expect(PictureSize.fitting(CGSize(width: 1109, height: 721)) == PictureSize(width: 1108, height: 720))
        #expect(PictureSize.fitting(CGSize(width: 3456, height: 2234), shortSide: 720) == PictureSize(width: 1112, height: 720))
    }

    @Test func nothingIsBiggerThanTheHardwareEncoderTakes() {
        // A 5K display: more pixels than 4096 by 2304.
        #expect(PictureSize.fitting(CGSize(width: 5120, height: 2880)) == PictureSize(width: 4096, height: 2304))
        // A very wide one: its long side is over 4096.
        #expect(PictureSize.fitting(CGSize(width: 5120, height: 1440)) == PictureSize(width: 4096, height: 1152))
        #expect(PictureSize.fitting(CGSize(width: 4096, height: 2304)) == PictureSize(width: 4096, height: 2304))
    }
}

@Suite struct VideoSourceTests {
    @Test func aCutRunsAtTheSourcesFastestFramesBetween10And60ASecond() {
        func rate(least: CMTime, nominal: Float) -> Double { 1 / VideoSource.frameTime(least: least, nominal: nominal).seconds }
        // A screen recording that averages 12 frames a second and peaks at 60.
        #expect(rate(least: CMTime(value: 1, timescale: 60), nominal: 12) == 60)
        #expect(abs(rate(least: CMTime(value: 1001, timescale: 30_000), nominal: 29.97) - 29.97) < 0.001)
        // Faster than 60 is brought down, slower than 10 brought up.
        #expect(rate(least: CMTime(value: 1, timescale: 240), nominal: 240) == 60)
        #expect(rate(least: CMTime(value: 2, timescale: 1), nominal: 0.5) == 10)
        // No shortest frame on record: the average. Neither: 30.
        #expect(abs(rate(least: .invalid, nominal: 25) - 25) < 0.001)
        #expect(rate(least: .invalid, nominal: 0) == 30)
    }

    @Test func aTurnPutsThePicturesCornerAtZero() {
        let stored = CGSize(width: 320, height: 180)
        // A quarter turn with no shift would put the picture left of zero.
        let (upright, shown) = VideoSource.upright(CGAffineTransform(rotationAngle: .pi / 2), natural: stored)
        #expect(abs(shown.width - 180) < 0.001 && abs(shown.height - 320) < 0.001)
        let box = CGRect(origin: .zero, size: stored).applying(upright)
        #expect(abs(box.minX) < 0.001 && abs(box.minY) < 0.001)
        // Upside down.
        let (flipped, same) = VideoSource.upright(CGAffineTransform(rotationAngle: .pi), natural: stored)
        #expect(abs(same.width - 320) < 0.001 && abs(same.height - 180) < 0.001)
        let corner = CGPoint.zero.applying(flipped)
        #expect(abs(corner.x - 320) < 0.001 && abs(corner.y - 180) < 0.001)
        // No turn: nothing changes.
        #expect(VideoSource.upright(.identity, natural: stored).0 == .identity)
    }
}

@Suite struct WordsTests {
    @Test func lengthsAreSaidAsAPersonSaysThem() {
        #expect(Words.length(1) == "1 second")
        #expect(Words.length(4.09) == "4 seconds")
        #expect(Words.length(2.58) == "2.5 seconds")
        #expect(Words.length(19.9) == "19 seconds")
        #expect(Words.length(60) == "1 minute")
        #expect(Words.length(270) == "4 minutes 30 seconds")
        #expect(Words.length(3600) == "1 hour")
        #expect(Words.length(3900.4) == "1 hour 5 minutes")
        #expect(Words.length(7322) == "2 hours 2 minutes")
    }

    @Test func sizesAreSaidInTheNearestUnit() {
        #expect(Words.size(20_000_000) == "20 MB")
        #expect(Words.size(18_874_368) == "18.9 MB")
        #expect(Words.size(40_000) == "40 KB")
        #expect(Words.size(1500) == "1.5 KB")
        #expect(Words.size(1) == "1 byte")
        #expect(Words.size(512) == "512 bytes")
    }
}
