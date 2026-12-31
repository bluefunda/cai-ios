import SwiftUI

/// The BlueFunda mascot, its face following the assistant's mood (thinking / curious / happy /
/// sad, from cai-llm-router); with none known it idles between thinking and curious. The twin of
/// cai's Mascot.js: changing mood morphs the face with a quick pop and wiggle, while the float and
/// each part's bounce keep running on their own clocks, so nothing restarts. Reduce Motion keeps
/// the (shorter) face morph and drops the float, bounce and pop. Decorative: the text beside it
/// says what the assistant is doing.
///
/// Drawn in one `Canvas` from the design's viewBox (1120×760 units, origin at the body's centre);
/// poses and timing live in `MascotPose` / `MascotMotion`.
struct MascotView: View {
    /// The clock the blink follows, set as each frame draws.
    private var blinkTime: TimeInterval {
        get { blinkClock.time }
        nonmutating set { blinkClock.time = newValue }
    }
    private let blinkClock = BlinkClock()
    let mood: MascotMood?
    var height: CGFloat = 32

    static let aspectRatio: CGFloat = 1120 / 760
    static func width(forHeight height: CGFloat) -> CGFloat { height * aspectRatio }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var idleStep = 0
    /// The face being shown (or morphed to), the pose it morphs from, and when it changed.
    @State private var target: MascotMood
    @State private var from: MascotPose
    @State private var changedAt = Date.distantPast
    @State private var isMorphing = false

    init(mood: MascotMood?, height: CGFloat = 32) {
        self.mood = mood
        self.height = height
        let first = mood ?? MascotMood.idleCycle[0]
        _target = State(initialValue: first)
        _from = State(initialValue: MascotPose(first))
    }

    private var wanted: MascotMood {
        mood ?? MascotMood.idleCycle[idleStep % MascotMood.idleCycle.count]
    }

    /// Room around the frame for the float, bounce and pop, which reach past it (the web's
    /// `overflow: visible`); taken back with negative padding so the row's layout is unchanged.
    private var margin: CGFloat { height * 0.4 }

    var body: some View {
        TimelineView(.animation(paused: reduceMotion && !isMorphing)) { context in
            Canvas { canvas, _ in draw(in: &canvas, at: context.date) }
        }
        .frame(width: Self.width(forHeight: height) + 2 * margin, height: height + 2 * margin)
        .padding(-margin)
        .accessibilityHidden(true)
        .onChange(of: wanted) { _, mood in morph(to: mood) }
        .task(id: mood == nil) {
            guard mood == nil else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(MascotMood.idleInterval))
                if !Task.isCancelled { idleStep += 1 }
            }
        }
    }

    private func pose(at date: Date) -> MascotPose {
        let elapsed = date.timeIntervalSince(changedAt)
        let progress = MascotMotion.morphProgress(elapsed: elapsed, reduceMotion: reduceMotion)
        return from.blended(to: MascotPose(target), t: progress.t, fade: progress.fade)
    }

    /// Starts from wherever the face is now, so a change mid-morph carries on smoothly.
    private func morph(to mood: MascotMood) {
        let now = Date()
        from = pose(at: now)
        target = mood
        changedAt = now
        isMorphing = true
        Task {
            try? await Task.sleep(for: .seconds(MascotMotion.morphDuration))
            if changedAt == now { isMorphing = false }
        }
    }

    // MARK: - Drawing

    private static let ink = Color(red: 0x14 / 255, green: 0x18 / 255, blue: 0x21 / 255)
    private static let core = Color(red: 0x55 / 255, green: 0x9C / 255, blue: 0xF5 / 255)
    private static let paleFill = Color(red: 0xF4 / 255, green: 0xF6 / 255, blue: 0xFE / 255)

    private func draw(in canvas: inout GraphicsContext, at date: Date) {
        blinkTime = date.timeIntervalSinceReferenceDate
        let pose = pose(at: date)
        let unit = height / 760
        let motion = reduceMotion ? 0 : MascotMotion.scale(forHeight: height)
        let time = date.timeIntervalSinceReferenceDate

        canvas.translateBy(x: margin + 560 * unit, y: margin + 352 * unit)
        canvas.scaleBy(x: unit, y: unit)
        canvas.translateBy(x: 0, y: pose.characterY)
        canvas.scaleBy(x: pose.characterScale, y: pose.characterScale)
        if !reduceMotion {
            let pop = MascotMotion.pop(elapsed: date.timeIntervalSince(changedAt))
            canvas.scaleBy(x: pop.scale, y: pop.scale)
            canvas.rotate(by: .degrees(pop.angle))
            let float = MascotMotion.float(at: time)
            canvas.translateBy(x: 0, y: -float.lift * pose.float * motion)
            canvas.rotate(by: .degrees(float.angle))
        }
        for part in MascotMotion.Part.allCases {
            var context = canvas
            let lift = MascotMotion.bounceLift(at: time, part: part) * pose.bounce * part.track.share * motion
            context.translateBy(x: 0, y: -lift)
            draw(part, of: pose, in: &context)
        }
    }

    private func draw(_ part: MascotMotion.Part, of pose: MascotPose, in context: inout GraphicsContext) {
        switch part {
        case .legs:
            context.translateBy(x: pose.legsCenter.x, y: pose.legsCenter.y)
            context.scaleBy(x: pose.legsScale, y: pose.legsScale)
            Self.drawArrow(in: &context)
        case .body:
            Self.drawArrow(in: &context)
        case .ringL, .ringR:
            let ring = part == .ringL ? pose.ringL : pose.ringR
            context.stroke(Self.circle(ring.center, ring.radius), with: .color(.white), lineWidth: 9)
        case .eyeL, .eyeR:
            var eye = part == .eyeL ? pose.eyeL : pose.eyeR
            if target == .thinking, !isMorphing, !reduceMotion {
                eye.pupil.height *= MascotMotion.blinkScale(at: blinkTime)
            }
            Self.draw(eye, in: &context)
        case .browL, .browR:
            Self.draw(part == .browL ? pose.browL : pose.browR, opacity: 1, in: &context)
        case .mouth:
            Self.draw(pose.mouth.arc, opacity: pose.mouth.arcOpacity, in: &context)
            var oh = context
            oh.opacity = pose.mouth.ohOpacity
            oh.stroke(Self.circle(pose.mouth.arc.center, pose.mouth.ohRadius), with: .color(.white), lineWidth: 9)
        }
    }

    private static func draw(_ eye: MascotPose.Eye, in context: inout GraphicsContext) {
        context.translateBy(x: eye.center.x, y: eye.center.y)
        var layer = context
        layer.opacity = eye.pupilOpacity
        let pupil = CGRect(origin: CGPoint(x: -eye.pupil.width / 2, y: -eye.pupil.height / 2), size: eye.pupil)
        let corner = min(eye.pupil.width, eye.pupil.height) / 2
        layer.fill(Path(roundedRect: pupil, cornerRadius: corner), with: .color(ink))

        layer = context
        layer.opacity = eye.lidOpacity
        layer.stroke(lidPath(eye.lidDirection), with: .color(ink),
                     style: StrokeStyle(lineWidth: 20, lineCap: .round))

        var shine = context
        shine.translateBy(x: eye.shineOffset.x, y: eye.shineOffset.y)
        shine.scaleBy(x: eye.shineScale, y: eye.shineScale)
        layer = shine
        layer.opacity = eye.dotOpacity
        layer.fill(circle(.zero, 8.75), with: .color(.white))
        layer = shine
        layer.opacity = eye.tearOpacity
        layer.fill(tear, with: .color(.white))
    }

    private static func draw(_ stroke: MascotPose.Stroke, opacity: CGFloat, in context: inout GraphicsContext) {
        var layer = context
        layer.opacity = opacity
        layer.translateBy(x: stroke.center.x, y: stroke.center.y)
        layer.rotate(by: .degrees(stroke.angle))
        layer.stroke(arcPath(width: stroke.width, bulge: stroke.bulge), with: .color(.white),
                     style: StrokeStyle(lineWidth: 9, lineCap: .round))
    }

    /// The body (and, scaled down, the legs): the brand arrow, white fading into a blue core.
    private static func drawArrow(in context: inout GraphicsContext) {
        context.translateBy(x: -494.746, y: -262.512)
        context.fill(arrow, with: .linearGradient(Gradient(colors: [.white, paleFill]),
                                                  startPoint: CGPoint(x: 0, y: 525.03),
                                                  endPoint: CGPoint(x: 613.49, y: 0)))
        // The design feathers the shape inward (erode + blur + alpha curve); here a blurred,
        // inset copy clipped to the outline gives the same white-edged blue core.
        context.drawLayer { core in
            core.clip(to: arrow)
            core.addFilter(.blur(radius: 70 * scale(of: core)))
            core.fill(arrow.applying(coreInset), with: .color(Self.core))
        }
        context.stroke(arrow, with: .color(.white), style: StrokeStyle(lineWidth: 10, lineJoin: .round))
    }

    /// The context's current scale (unit → point): a filter's radius is in points.
    private static func scale(of context: GraphicsContext) -> CGFloat {
        let transform = context.transform
        return sqrt(transform.a * transform.a + transform.b * transform.b)
    }

    /// Shrinks the arrow toward its visual centre for the blue core.
    private static let coreInset = CGAffineTransform(translationX: 494.75, y: 300)
        .scaledBy(x: 0.82, y: 0.8)
        .translatedBy(x: -494.75, y: -300)

    private static func circle(_ center: CGPoint, _ radius: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    }

    /// A quadratic stroke of `width`; +bulge pushes the middle down, -bulge lifts it (a
    /// quadratic's midpoint sits at half the control offset, so it is doubled).
    static func arcPath(width: CGFloat, bulge: CGFloat) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: -width / 2, y: 0))
        path.addQuadCurve(to: CGPoint(x: width / 2, y: 0), control: CGPoint(x: 0, y: bulge * 2))
        return path
    }

    /// A closed eye: 1 = happy arch, -1 = thinking bowl, 0 = flat.
    static func lidPath(_ direction: CGFloat) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: -20, y: 5 * direction))
        path.addQuadCurve(to: CGPoint(x: 20, y: 5 * direction), control: CGPoint(x: 0, y: -13 * direction))
        return path
    }

    /// The master shape, from Blue funda arrow.svg (989.5 × 525.03), in absolute coordinates.
    private static let arrow: Path = {
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        var path = Path()
        path.move(to: pt(472.26, 9.29))
        path.addLine(to: pt(9.54, 470.48))
        path.addCurve(to: pt(41.54, 523.44), control1: pt(-14.07, 494.01), control2: pt(9.74, 533.40))
        path.addCurve(to: pt(494.74, 438.55), control1: pt(161.22, 485.97), control2: pt(342.70, 438.55))
        path.addCurve(to: pt(947.94, 523.44), control1: pt(646.78, 438.55), control2: pt(828.26, 485.96))
        path.addCurve(to: pt(979.94, 470.48), control1: pt(979.75, 533.40), control2: pt(1003.55, 494.01))
        path.addLine(to: pt(517.24, 9.29))
        path.addCurve(to: pt(472.26, 9.29), control1: pt(504.81, -3.10), control2: pt(484.69, -3.10))
        path.closeSubpath()
        return path
    }()

    /// The big puppy-eye highlight, sized for a 48.4-unit shine.
    private static let tear: Path = {
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        var path = Path()
        path.move(to: pt(2.5, -22))
        path.addCurve(to: pt(23, -2), control1: pt(14.5, -22), control2: pt(23, -13))
        path.addCurve(to: pt(8, 18.6), control1: pt(23, 7), control2: pt(17, 14.8))
        path.addCurve(to: pt(-2.6, 27.6), control1: pt(6, 23.4), control2: pt(2.4, 26.6))
        path.addCurve(to: pt(-3, 19.4), control1: pt(-1.4, 24), control2: pt(-1.6, 21.4))
        path.addCurve(to: pt(-21, -2), control1: pt(-13.6, 16.4), control2: pt(-21, 8.4))
        path.addCurve(to: pt(2.5, -22), control1: pt(-21, -13), control2: pt(-9.5, -22))
        path.closeSubpath()
        return path
    }()
}

#Preview {
    HStack(spacing: 24) {
        ForEach(MascotMood.allCases, id: \.self) { mood in
            MascotView(mood: mood, height: 48)
        }
        MascotView(mood: nil, height: 48)
    }
    .padding(40)
}

/// Holds the current frame's time for the blink without triggering a redraw.
private final class BlinkClock {
    var time: TimeInterval = 0
}

/// Under a finished answer: the mascot with how the answer ended, for two seconds counted from
/// when it first shows (after the answer finished typing), then it goes.
struct FinalMoodRow: View {
    let messageId: String
    @ObservedObject private var store = FinalMoodStore.shared
    @State private var expired = false

    var body: some View {
        if !expired, let mood = store.mood(for: messageId) {
            MascotView(mood: mood, height: LiveRow.mascotHeight)
                .transition(.opacity)
                .task {
                    try? await Task.sleep(nanoseconds: UInt64(FinalMoodStore.holdDuration * 1_000_000_000))
                    withAnimation { expired = true }
                }
                .accessibilityHidden(true)
        }
    }
}
