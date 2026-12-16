// How small the copy for the video model is made. The byte limit and the
// length give the bits a second there are to spend; the plan is the best step
// of a ladder that those bits can keep readable. Pure: tests check it with
// numbers.
//
// The numbers come from measuring. A 1080p stand-in for a screen recording
// (pages of text in four sizes, scrolling, typing, a moving pointer) was
// shrunk at each step and bit rate, and the Mac's text recogniser read the
// frames just after the screen changed. What it showed:
// - Bits matter more than pixels. At the same bit rate a 720p picture reads
//   as well as a 1080p one, and a 540p picture cannot show normal text at all.
// - Fewer frames read better than a smaller picture, so the frame rate goes
//   first and the picture is made smaller only on the last step.
// - At each step's need about four words in five of normal text (13 pixels
//   high on a 1080p screen) are read. At the last step's it is between a half
//   and two thirds, and below that it falls fast. That is where a copy stops
//   being worth making.
import CoreGraphics
import Foundation
import SuperSonicTypes

struct ShrinkPlan: Equatable {
    /// What is being shrunk.
    struct Video: Equatable {
        let seconds: Double
        let shown: CGSize
        let framesPerSecond: Double
        let hasSound: Bool
    }

    /// One rung of the ladder.
    struct Step: Equatable {
        /// The picture's short side, in pixels, and its frames a second. Never more than the source has.
        let shortSide: Int
        let framesPerSecond: Double
        /// The bits a second this step needs for each pixel of the source (counted at 1080p at
        /// most) to keep its text readable.
        let need: Double
        /// How far over the rate it is asked for the hardware encoder runs at this frame rate.
        let runsOver: Double
    }

    /// Best first. A video model looks at a few frames a second, and at 1080p the encoder
    /// writes about 230, so every frame beyond five a second is time the caller waits for nothing.
    static let steps = [
        Step(shortSide: 1080, framesPerSecond: 5, need: 0.12, runsOver: 1.36),
        Step(shortSide: 1080, framesPerSecond: 2, need: 0.063, runsOver: 1.09),
        Step(shortSide: 1080, framesPerSecond: 1, need: 0.039, runsOver: 1.08),
        Step(shortSide: 720, framesPerSecond: 1, need: 0.0174, runsOver: 1.08),
    ]

    /// The first try aims this far under the limit, to leave room for the encoder's misses.
    static let usualAim = 0.93
    /// Bytes an mp4 spends before any picture or sound.
    static let wrapperBytes = 4000.0
    /// The sound: speech at 16 kHz on one channel. A transcriber gets every word at each of these rates.
    static let soundRate = 16_000.0
    static let soundBits = [32_000, 24_000, 16_000, 12_000]

    let size: PictureSize
    let framesPerSecond: Double
    /// What the encoder is asked for. Less than what the picture may take, by how far the encoder runs over.
    let pictureBits: Int
    /// Seconds between frames that stand on their own: one in about 120 frames. Each costs
    /// many times what another frame does, and a file read from start to end needs few.
    let keyFrameEvery: Double
    /// Nil when the source has no sound.
    let sound: SoundFormat?
    /// Everything the plan expects to spend, in bits a second: picture, sound and the file's index.
    let spend: Double

    /// The plan for a first try.
    static func first(for video: Video, byteLimit: Int, aim: Double = usualAim) throws -> ShrinkPlan {
        let bits = (Double(byteLimit) * aim - wrapperBytes) * 8 / video.seconds
        return try choose(for: video, bits: bits, byteLimit: byteLimit)
    }

    /// The plan after this one came out at `bytes`, which was over the limit.
    func next(for video: Video, byteLimit: Int, wrote bytes: Int) throws -> ShrinkPlan {
        let bits = min(spend * Double(byteLimit) * Self.usualAim / Double(bytes), spend * 0.9)
        return try Self.choose(for: video, bits: bits, byteLimit: byteLimit)
    }

    /// The best step that `bits` a second can pay for. Throws when even the last one costs more.
    static func choose(for video: Video, bits: Double, byteLimit: Int) throws -> ShrinkPlan {
        let sourcePixels = Double(PictureSize.fitting(video.shown, shortSide: steps[0].shortSide).pixels)
        // The sound takes a fifth of the bits at most, and never less than its lowest rate.
        let sound = video.hasSound ? soundBits.first { Double($0) * 5 <= bits } ?? soundBits[soundBits.count - 1] : 0
        var last = 0.0
        for step in steps {
            let rate = min(step.framesPerSecond, video.framesPerSecond)
            let fixed = Double(sound) * 1.02 + indexBits(framesPerSecond: rate, hasSound: video.hasSound)
            let need = sourcePixels * step.need
            last = fixed + need
            guard bits >= last else { continue }
            // Three times the need is as sharp as it gets. More would only make the file slower to send.
            let picture = min(bits - fixed, need * 3)
            return ShrinkPlan(size: PictureSize.fitting(video.shown, shortSide: step.shortSide), framesPerSecond: rate,
                              pictureBits: Int(picture / step.runsOver), keyFrameEvery: min(max(120 / rate, 10), 120),
                              sound: sound > 0 ? SoundFormat(rate: soundRate, channels: 1, bits: sound) : nil,
                              spend: picture + fixed)
        }
        // The bits a second shrink as the video grows, so this is the length at which they would do.
        throw VideoError.tooLong(seconds: video.seconds, fits: video.seconds * bits / last, byteLimit: byteLimit)
    }

    /// What the file's index costs, in bits a second: 14 bytes for every frame, 5 for every packet of sound.
    static func indexBits(framesPerSecond: Double, hasSound: Bool) -> Double {
        (framesPerSecond * 14 + (hasSound ? soundRate / 1024 * 5.2 : 0)) * 8
    }
}
