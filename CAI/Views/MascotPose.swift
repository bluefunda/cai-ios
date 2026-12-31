import CoreGraphics
import Foundation

// The BlueFunda mascot's expressions and motion, for `MascotView` — the twin of cai
// src/utilities/mascotPoses.js and mascot.scss. Every number is measured off the design kit's
// master frames ("Mascot expression viewer.html"), in its 1120×760 viewBox units, relative to the
// body's centre, so switching expression never slides the character sideways.

/// The AI's apparent mood, sent by cai-llm-router as `mood` on a thinking step (stream_status).
enum MascotMood: String, CaseIterable {
    case thinking, curious, happy, sad

    /// The faces the mascot moves between while no mood is known (a model that streams no
    /// thinking sends none), so it never sits on one face; a real mood takes over on arrival.
    static let idleCycle: [MascotMood] = [.thinking, .curious]
    static let idleInterval: TimeInterval = 1.2

    /// A known mood, else nil (unknown or missing: the mascot idles).
    init?(_ raw: String?) {
        guard let raw, let mood = MascotMood(rawValue: raw) else { return nil }
        self = mood
    }

    /// The mood to show for the thinking steps: the running step's, else the latest step that has
    /// one, else nil. A step whose mood isn't one of the four also gives nil (as on web).
    static func current(in steps: [MessageStep]) -> MascotMood? {
        let latest = steps.last { $0.isActive && $0.mood != nil } ?? steps.last { $0.mood != nil }
        return MascotMood(latest?.mood)
    }
}

/// Everything `MascotView` draws for a mood, as plain numbers so two poses can be blended
/// (the morph). Opacities blend on their own, later clock (`fade`), like the web's transitions.
struct MascotPose: Equatable {
    struct Ring: Equatable {
        var center: CGPoint
        var radius: CGFloat
    }

    struct Eye: Equatable {
        var center: CGPoint
        var pupil: CGSize
        var pupilOpacity: CGFloat
        /// 1 = happy arch, -1 = thinking bowl, 0 = flat (see `lidPath`).
        var lidDirection: CGFloat
        var lidOpacity: CGFloat
        /// The highlight's place relative to the eye centre, and its size.
        var shineOffset: CGPoint
        var shineScale: CGFloat
        var dotOpacity: CGFloat
        var tearOpacity: CGFloat
    }

    /// A brow or mouth stroke: a quadratic of `width`, its middle pushed down by `bulge`.
    struct Stroke: Equatable {
        var center: CGPoint
        var angle: CGFloat
        var width: CGFloat
        var bulge: CGFloat
    }

    struct Mouth: Equatable {
        var arc: Stroke
        var arcOpacity: CGFloat
        var ohRadius: CGFloat
        var ohOpacity: CGFloat
    }

    var characterY: CGFloat
    var characterScale: CGFloat
    /// Float height and bounce size at the design's own scale (see `MascotMotion.scale`).
    var float: CGFloat
    var bounce: CGFloat
    var legsCenter: CGPoint
    var legsScale: CGFloat
    var ringL: Ring
    var ringR: Ring
    var eyeL: Eye
    var eyeR: Eye
    var browL: Stroke
    var browR: Stroke
    var mouth: Mouth

    /// The pose for a mood; nil (unknown) is the default, thinking.
    init(_ mood: MascotMood?) {
        let frame = MascotFrame.of(mood ?? .thinking)
        characterY = frame.groundOffset
        characterScale = frame.scale
        float = frame.float
        bounce = frame.amp
        legsCenter = CGPoint(x: frame.legs.x, y: frame.legs.y)
        legsScale = frame.legs.size * MascotFrame.legOfBody
        ringL = Ring(center: CGPoint(x: frame.ringL.x, y: frame.ringL.y), radius: frame.ringL.size)
        ringR = Ring(center: CGPoint(x: frame.ringR.x, y: frame.ringR.y), radius: frame.ringR.size)
        eyeL = Self.eye(frame.eyeL, shine: frame.shineL)
        eyeR = Self.eye(frame.eyeR, shine: frame.shineR)
        browL = Self.brow(frame.browL)
        browR = Self.brow(frame.browR)
        let isOh = frame.mouth.oh != nil
        mouth = Mouth(
            arc: Stroke(center: CGPoint(x: frame.mouth.x, y: frame.mouth.y), angle: 0,
                        width: frame.mouth.w, bulge: frame.mouth.r),
            arcOpacity: isOh ? 0 : 1,
            ohRadius: frame.mouth.oh ?? 11.1,
            ohOpacity: isOh ? 1 : 0
        )
    }

    private static func eye(_ eye: MascotFrame.Eye, shine: MascotFrame.Shine?) -> Eye {
        let closed = eye.lid != 0
        // The pupil collapses to a slit as the lid fades in, so closing reads as a blink, not a swap.
        let height = closed ? max(6, eye.size * 0.12) : eye.size
        let shineOn = shine != nil && !closed
        return Eye(
            center: CGPoint(x: eye.x, y: eye.y),
            pupil: CGSize(width: eye.size, height: height),
            pupilOpacity: closed ? 0 : 1,
            lidDirection: closed ? eye.lid : 0,
            lidOpacity: closed ? 1 : 0,
            shineOffset: shine.map { CGPoint(x: $0.x - eye.x, y: $0.y - eye.y) } ?? .zero,
            shineScale: shine.map { $0.d / ($0.isTear ? 48.4 : 17.5) } ?? 1,
            dotOpacity: shineOn && shine?.isTear == false ? 1 : 0,
            tearOpacity: shineOn && shine?.isTear == true ? 1 : 0
        )
    }

    private static func brow(_ brow: MascotFrame.Brow) -> Stroke {
        Stroke(center: CGPoint(x: brow.x, y: brow.y), angle: brow.t, width: brow.w, bulge: -brow.r)
    }

    /// Part way from `self` to `other`: geometry at `t`, opacities at `fade` (both 0...1).
    func blended(to other: MascotPose, t: CGFloat, fade: CGFloat) -> MascotPose {
        func mix(_ a: CGFloat, _ b: CGFloat, _ k: CGFloat = t) -> CGFloat { a * (1 - k) + b * k }
        func mix(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: mix(a.x, b.x), y: mix(a.y, b.y)) }
        func mix(_ a: Stroke, _ b: Stroke) -> Stroke {
            Stroke(center: mix(a.center, b.center), angle: mix(a.angle, b.angle),
                   width: mix(a.width, b.width), bulge: mix(a.bulge, b.bulge))
        }
        func mix(_ a: Ring, _ b: Ring) -> Ring {
            Ring(center: mix(a.center, b.center), radius: mix(a.radius, b.radius))
        }
        func mix(_ a: Eye, _ b: Eye) -> Eye {
            Eye(center: mix(a.center, b.center),
                pupil: CGSize(width: mix(a.pupil.width, b.pupil.width), height: mix(a.pupil.height, b.pupil.height)),
                pupilOpacity: mix(a.pupilOpacity, b.pupilOpacity, fade),
                lidDirection: mix(a.lidDirection, b.lidDirection),
                lidOpacity: mix(a.lidOpacity, b.lidOpacity, fade),
                shineOffset: mix(a.shineOffset, b.shineOffset),
                shineScale: mix(a.shineScale, b.shineScale),
                dotOpacity: mix(a.dotOpacity, b.dotOpacity, fade),
                tearOpacity: mix(a.tearOpacity, b.tearOpacity, fade))
        }
        var pose = self
        pose.characterY = mix(characterY, other.characterY)
        pose.characterScale = mix(characterScale, other.characterScale)
        pose.float = mix(float, other.float)
        pose.bounce = mix(bounce, other.bounce)
        pose.legsCenter = mix(legsCenter, other.legsCenter)
        pose.legsScale = mix(legsScale, other.legsScale)
        pose.ringL = mix(ringL, other.ringL)
        pose.ringR = mix(ringR, other.ringR)
        pose.eyeL = mix(eyeL, other.eyeL)
        pose.eyeR = mix(eyeR, other.eyeR)
        pose.browL = mix(browL, other.browL)
        pose.browR = mix(browR, other.browR)
        pose.mouth = Mouth(arc: mix(mouth.arc, other.mouth.arc),
                           arcOpacity: mix(mouth.arcOpacity, other.mouth.arcOpacity, fade),
                           ohRadius: mix(mouth.ohRadius, other.mouth.ohRadius),
                           ohOpacity: mix(mouth.ohOpacity, other.mouth.ohOpacity, fade))
        return pose
    }
}

/// One master frame, as measured in the design kit (mascotPoses.js `POSES`).
private struct MascotFrame {
    struct Eye { var x, y, size, lid: CGFloat }
    struct Shine { var x, y, d: CGFloat; var isTear: Bool }
    struct Brow { var x, y, w, r, t: CGFloat }
    struct Mouth { var x, y, w, r: CGFloat; var oh: CGFloat? }
    /// A ring (size = radius) or the legs (size = scale), at x, y.
    struct Spot {
        var x, y, size: CGFloat
        init(_ x: CGFloat, _ y: CGFloat, _ size: CGFloat) { (self.x, self.y, self.size) = (x, y, size) }
    }

    var scale, float, amp: CGFloat
    var ringL, ringR: Spot
    var eyeL, eyeR: Eye
    var shineL, shineR: Shine?
    var browL, browR: Brow
    var mouth: Mouth
    var legs: Spot

    /// The legs re-use the full-size arrow, scaled uniformly to their size.
    static let legOfBody: CGFloat = 0.39354
    private static let ground: CGFloat = 300
    private static let mean: CGFloat = -27.9
    private static let arrowHeight: CGFloat = 525.03

    /// Each frame sits the character at a different height and the legs dangle further in some:
    /// half-corrected toward a common ground line so switching never makes it jump.
    var groundOffset: CGFloat {
        let legsBottom = legs.y + Self.arrowHeight / 2 * legs.size * Self.legOfBody
        let lowest = max(Self.arrowHeight / 2, legsBottom) * scale
        return 0.5 * (Self.ground - lowest - Self.mean)
    }

    // Happy and sad share eyes and legs; only the rings, brows and mouth differ.
    private static let bigEyeL = Eye(x: -85.35, y: -3.18, size: 101.7, lid: 0)
    private static let bigEyeR = Eye(x: 64.58, y: -4.86, size: 101.7, lid: 0)
    private static let tearL = Shine(x: -74.98, y: -22.92, d: 48.4, isTear: true)
    private static let tearR = Shine(x: 74.06, y: -23.81, d: 48.4, isTear: true)

    static func of(_ mood: MascotMood) -> MascotFrame {
        switch mood {
        case .curious:
            return MascotFrame(
                scale: 1.0109, float: 10, amp: 4,
                ringL: Spot(-77.33, 25.37, 82.24), ringR: Spot(82.29, 11.13, 82.24),
                eyeL: Eye(x: -78.74, y: -12.31, size: 63, lid: 0),
                eyeR: Eye(x: 67.16, y: -23.58, size: 63, lid: 0),
                shineL: Shine(x: -87.54, y: -33.37, d: 17.6, isTear: false),
                shineR: Shine(x: 58.36, y: -44.65, d: 17.6, isTear: false),
                browL: Brow(x: -63.21, y: -103.9, w: 81, r: 9.9, t: 7.0),
                browR: Brow(x: 55.89, y: -124.58, w: 81, r: 9.7, t: -7.9),
                mouth: Mouth(x: -1.88, y: 106.79, w: 0, r: 0, oh: 11.1),
                legs: Spot(41.83, 174.17, 1.13))
        case .thinking:
            return MascotFrame(
                scale: 1.0853, float: 14, amp: 3,
                ringL: Spot(-109.0, 13.51, 70.74), ringR: Spot(40.25, 12.6, 70.74),
                // Eyes open, glancing up (the shine sits high), so a long think reads as
                // attentive rather than asleep; MascotView blinks them now and then.
                eyeL: Eye(x: -104.86, y: 13.18, size: 56.3, lid: 0),
                eyeR: Eye(x: 38.33, y: 11.61, size: 56.3, lid: 0),
                shineL: Shine(x: -96.06, y: -9.82, d: 15.4, isTear: false),
                shineR: Shine(x: 47.13, y: -11.39, d: 15.4, isTear: false),
                browL: Brow(x: -90.39, y: -89.42, w: 76, r: 9.5, t: 11.0),
                browR: Brow(x: 21.37, y: -104.62, w: 76, r: -9.9, t: 5.1),
                mouth: Mouth(x: -37.32, y: 96.34, w: 38.3, r: 2.9, oh: nil),
                legs: Spot(-34.88, 306.26, 0.8252))
        case .sad:
            return MascotFrame(
                scale: 1.0131, float: 6, amp: 3,
                ringL: Spot(-85.15, 12.74, 75.78), ringR: Spot(74.74, 11.77, 75.78),
                eyeL: bigEyeL, eyeR: bigEyeR, shineL: tearL, shineR: tearR,
                browL: Brow(x: -62.94, y: -89.25, w: 81, r: -5.2, t: -7.1),
                browR: Brow(x: 50.76, y: -89.25, w: 81, r: -5.1, t: 7.1),
                mouth: Mouth(x: -6.88, y: 101.05, w: 49.7, r: -25.6, oh: nil),
                legs: Spot(-11.15, 138.66, 0.8868))
        case .happy:
            return MascotFrame(
                scale: 1.0131, float: 6, amp: 25,
                ringL: Spot(-85.15, -6.57, 75.78), ringR: Spot(74.74, -7.56, 75.78),
                eyeL: bigEyeL, eyeR: bigEyeR, shineL: tearL, shineR: tearR,
                browL: Brow(x: -62.94, y: -108.2, w: 81, r: 5.4, t: 6.8),
                browR: Brow(x: 50.76, y: -108.2, w: 81, r: 5.3, t: -6.6),
                mouth: Mouth(x: -6.09, y: 95.03, w: 61.8, r: 6.6, oh: nil),
                legs: Spot(-11.15, 138.66, 0.8868))
        }
    }
}

/// The mascot's timing: one float for the whole character and one bounce per part, at fixed
/// periods so switching expression never restarts a cycle (mascot.scss).
enum MascotMotion {
    /// The thinking face blinks every 3.8 s: the pupils squash to 10% around 95% of the cycle.
    static let blinkPeriod: TimeInterval = 3.8

    static func blinkScale(at time: TimeInterval) -> CGFloat {
        let phase = (time.truncatingRemainder(dividingBy: blinkPeriod) + blinkPeriod)
            .truncatingRemainder(dividingBy: blinkPeriod) / blinkPeriod
        switch phase {
        case 0.92..<0.95: return 1 - 0.9 * CGFloat((phase - 0.92) / 0.03)
        case 0.95..<1: return 0.1 + 0.9 * CGFloat((phase - 0.95) / 0.05)
        default: return 1
        }
    }

    /// The parts, in drawing order, with how much of the bounce each carries and how far out of
    /// phase it runs: the differences are what open and close the gaps between the shapes.
    enum Part: CaseIterable {
        case legs, body, ringL, ringR, eyeL, eyeR, browL, browR, mouth

        var track: (share: CGFloat, lag: Double) {
            switch self {
            case .legs: return (0.58, 0.11)
            case .body: return (1.0, 0)
            case .ringL, .ringR: return (0.95, 0.035)
            case .eyeL, .eyeR: return (0.95, 0.042)
            case .browL, .browR: return (0.86, 0.066)
            case .mouth: return (0.9, 0.052)
            }
        }
    }

    static let bouncePeriod: TimeInterval = 1.75
    static let floatPeriod: TimeInterval = 3.2
    static let popDuration: TimeInterval = 0.62
    /// The face morph; shorter with Reduce Motion (the web's 220ms).
    static let morphDuration: TimeInterval = 0.78
    static let reducedMorphDuration: TimeInterval = 0.22
    /// Parts appearing or vanishing cross-fade a little after the shapes start moving.
    static let fadeDelay: TimeInterval = 0.15
    static let fadeDuration: TimeInterval = 0.3

    /// The design's float and bounce are sized for a mascot hundreds of points tall; drawn small
    /// they shrink below a point. Scaled up so they stay visible, never below the design's own.
    static func scale(forHeight height: CGFloat) -> CGFloat {
        max(1, 252 / height)
    }

    /// The morph's progress `elapsed` seconds after a mood change: shapes, then opacities.
    static func morphProgress(elapsed: TimeInterval, reduceMotion: Bool) -> (t: CGFloat, fade: CGFloat) {
        let duration = reduceMotion ? reducedMorphDuration : morphDuration
        let linear = min(max(elapsed / duration, 0), 1)
        let fade = min(max((elapsed - fadeDelay) / fadeDuration, 0), 1)
        return (CGFloat(bezier(0.25, 0.8, 0.25, 1, linear)), CGFloat(fade))
    }

    /// How far a part is lifted at `time`, as a share of the bounce (0...1, a little below 0 as it lands).
    static func bounceLift(at time: TimeInterval, part: Part) -> CGFloat {
        let phase = fraction(time / bouncePeriod + part.track.lag)
        let keys: [(Double, Double)] = [
            (0, 0), (0.09, 0.47), (0.17, 0.72), (0.25, 0.89), (0.33, 0.98), (0.40, 1), (0.47, 0.97),
            (0.56, 0.85), (0.65, 0.64), (0.75, 0.37), (0.85, 0.11), (0.92, -0.05), (0.97, -0.02), (1, 0),
        ]
        return CGFloat(keyframe(keys, at: phase) { $0 })
    }

    /// The float at `time`: lift (share of the float height) and a gentle side-to-side sway in degrees.
    static func float(at time: TimeInterval) -> (lift: CGFloat, angle: CGFloat) {
        let phase = fraction(time / floatPeriod)
        let easeInOut = { bezier(0.42, 0, 0.58, 1, $0) }
        let lift = keyframe([(0, 0), (0.25, 0.5), (0.5, 1), (0.75, 0.5), (1, 0)], at: phase, ease: easeInOut)
        let angle = keyframe([(0, 0), (0.25, -4), (0.5, 0), (0.75, 4), (1, 0)], at: phase, ease: easeInOut)
        return (CGFloat(lift), CGFloat(angle))
    }

    /// The quick pop and wiggle `elapsed` seconds after a mood change, so a new face is noticed at
    /// small size: scale and rotation in degrees; (1, 0) once it's over.
    static func pop(elapsed: TimeInterval) -> (scale: CGFloat, angle: CGFloat) {
        guard elapsed >= 0, elapsed < popDuration else { return (1, 0) }
        let phase = elapsed / popDuration
        let overshoot = { bezier(0.34, 1.56, 0.64, 1, $0) }
        let scale = keyframe([(0, 1), (0.3, 1.18), (0.6, 0.95), (1, 1)], at: phase, ease: overshoot)
        let angle = keyframe([(0, 0), (0.3, -8), (0.6, 6), (1, 0)], at: phase, ease: overshoot)
        return (CGFloat(scale), CGFloat(angle))
    }

    private static func fraction(_ value: Double) -> Double {
        let rest = value.truncatingRemainder(dividingBy: 1)
        return rest < 0 ? rest + 1 : rest
    }

    /// CSS-style keyframes: `ease` runs within each segment, as a timing function does.
    private static func keyframe(_ keys: [(Double, Double)], at phase: Double, ease: (Double) -> Double) -> Double {
        guard let next = keys.firstIndex(where: { $0.0 >= phase }), next > 0 else { return keys.first?.1 ?? 0 }
        let (t0, v0) = keys[next - 1]
        let (t1, v1) = keys[next]
        return v0 + (v1 - v0) * ease((phase - t0) / (t1 - t0))
    }

    /// A CSS cubic-bezier(x1, y1, x2, y2) timing function at `x` (0...1).
    static func bezier(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, _ x: Double) -> Double {
        func coord(_ t: Double, _ p1: Double, _ p2: Double) -> Double {
            3 * (1 - t) * (1 - t) * t * p1 + 3 * (1 - t) * t * t * p2 + t * t * t
        }
        if x <= 0 || x >= 1 { return x <= 0 ? 0 : 1 }
        // Bisection on x(t): monotonic for x1, x2 in 0...1; 24 steps is well under a point's error.
        var low = 0.0, high = 1.0, t = x
        for _ in 0..<24 {
            t = (low + high) / 2
            if coord(t, x1, x2) < x { low = t } else { high = t }
        }
        return coord(t, y1, y2)
    }
}

// MARK: - Final face

/// How an answer ended (cai-llm-router's stream_end `mood`), shown under the finished answer
/// for `holdDuration` once it has finished typing, as the web's FinalMood. Only a fresh answer
/// (ended within a minute) shows it, so a chat reopened later shows nothing.
@MainActor
final class FinalMoodStore: ObservableObject {
    static let shared = FinalMoodStore()
    static let holdDuration: TimeInterval = 2
    static let freshness: TimeInterval = 60

    struct Entry: Equatable {
        let mood: MascotMood
        let endedAt: Date
    }

    @Published private(set) var entries: [String: Entry] = [:]

    func record(_ mood: String?, messageId: String, at date: Date = Date()) {
        guard let mood = MascotMood(mood) else { return }
        entries[messageId] = Entry(mood: mood, endedAt: date)
    }

    /// The final face for a message, while its answer is fresh.
    func mood(for messageId: String, now: Date = Date()) -> MascotMood? {
        guard let entry = entries[messageId], now.timeIntervalSince(entry.endedAt) < Self.freshness else { return nil }
        return entry.mood
    }
}
