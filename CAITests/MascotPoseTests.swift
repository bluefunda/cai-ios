import XCTest
@testable import CAI

// MARK: - Mascot Tests
//
// The thinking row's mascot (MascotPose / MascotMotion, drawn by MascotView):
//   - each mood resolves to its own face; unknown or missing moods idle
//   - the mood comes from the running step, else the latest step with one
//   - morphs blend shapes and opacities on their own clocks
//   - motion scales up for small sizes, never below the design's own
//   - mood is decoded from the BFF stream (steps, stream_end, stream_error)
//   - the mascot's row is live only while thinking

final class MascotPoseTests: XCTestCase {

    private func step(_ id: String, mood: String?, active: Bool = false) -> MessageStep {
        MessageStep(stepId: id, title: id, detail: "", isActive: active, mood: mood)
    }

    // MARK: Mood → pose

    func test_thinking_keepsTheEyesOpenAndBlinks() {
        let pose = MascotPose(.thinking)
        XCTAssertEqual(pose.eyeL.pupilOpacity, 1, "open eyes, glancing up, as on the web")
        XCTAssertEqual(pose.eyeL.lidOpacity, 0)
        XCTAssertEqual(pose.eyeL.dotOpacity, 1)
        XCTAssertEqual(pose.eyeR.tearOpacity, 0)
        XCTAssertEqual(pose.mouth.arcOpacity, 1)
        XCTAssertEqual(MascotMotion.blinkScale(at: 1), 1)
        XCTAssertEqual(MascotMotion.blinkScale(at: 3.8 * 0.95), 0.1, accuracy: 0.001)
        XCTAssertEqual(MascotMotion.blinkScale(at: 3.8 + 1), 1, "every 3.8 seconds")
    }

    @MainActor
    func test_finalMood_isShownOnlyForAFreshAnswer() {
        let store = FinalMoodStore()
        let ended = Date()
        store.record("happy", messageId: "m1", at: ended)
        store.record("bogus", messageId: "m2", at: ended)
        XCTAssertEqual(store.mood(for: "m1", now: ended.addingTimeInterval(5)), .happy)
        XCTAssertNil(store.mood(for: "m1", now: ended.addingTimeInterval(61)), "a chat reopened later shows nothing")
        XCTAssertNil(store.mood(for: "m2", now: ended))
        XCTAssertEqual(FinalMoodStore.holdDuration, 2)
    }

    func test_curious_hasOpenEyesWithDotsAndAnOhMouth() {
        let pose = MascotPose(.curious)
        XCTAssertEqual(pose.eyeL.pupilOpacity, 1)
        XCTAssertEqual(pose.eyeL.dotOpacity, 1)
        XCTAssertEqual(pose.eyeL.tearOpacity, 0)
        XCTAssertEqual(pose.mouth.ohOpacity, 1)
        XCTAssertEqual(pose.mouth.arcOpacity, 0)
    }

    func test_happySmilesAndBouncesMore_sadFrowns() {
        let happy = MascotPose(.happy)
        let sad = MascotPose(.sad)
        XCTAssertGreaterThan(happy.mouth.arc.bulge, 0, "a smile: the middle pushed down")
        XCTAssertLessThan(sad.mouth.arc.bulge, 0, "a frown: the middle lifted")
        XCTAssertEqual(happy.eyeL.tearOpacity, 1)
        XCTAssertEqual(sad.eyeL.tearOpacity, 1)
        XCTAssertGreaterThan(happy.bounce, sad.bounce)
    }

    func test_everyMoodHasItsOwnFace() {
        let poses = MascotMood.allCases.map { MascotPose($0) }
        for (i, a) in poses.enumerated() {
            for b in poses[(i + 1)...] { XCTAssertNotEqual(a, b) }
        }
    }

    func test_noMood_posesAsThinking() {
        XCTAssertEqual(MascotPose(nil), MascotPose(.thinking))
    }

    // MARK: Which mood

    func test_unknownOrMissingMood_isNil_soTheMascotIdles() {
        XCTAssertNil(MascotMood("calm"))
        XCTAssertNil(MascotMood(nil))
        XCTAssertEqual(MascotMood("happy"), .happy)
        XCTAssertNil(MascotMood.current(in: []))
        XCTAssertNil(MascotMood.current(in: [step("s1", mood: nil, active: true)]))
        XCTAssertEqual(MascotMood.idleCycle, [.thinking, .curious])
    }

    func test_currentMood_prefersTheRunningStep_elseTheLatestWithOne() {
        let running = [step("s1", mood: "happy"), step("s2", mood: "curious", active: true), step("s3", mood: "sad")]
        XCTAssertEqual(MascotMood.current(in: running), .curious)
        let finished = [step("s1", mood: "happy"), step("s2", mood: "sad"), step("s3", mood: nil)]
        XCTAssertEqual(MascotMood.current(in: finished), .sad)
        XCTAssertNil(MascotMood.current(in: [step("s1", mood: "calm", active: true)]), "unknown mood idles, as on web")
    }

    // MARK: Morph and motion

    func test_blend_endsMatchTheirPoses_andOpacitiesUseTheFadeClock() {
        let from = MascotPose(.thinking)
        let to = MascotPose(.curious)
        XCTAssertEqual(from.blended(to: to, t: 0, fade: 0), from)
        XCTAssertEqual(from.blended(to: to, t: 1, fade: 1), to)
        let shapesDone = from.blended(to: to, t: 1, fade: 0)
        XCTAssertEqual(shapesDone.eyeL.center, to.eyeL.center)
        XCTAssertEqual(shapesDone.eyeL.pupilOpacity, from.eyeL.pupilOpacity, "the pupil hasn't faded in yet")
    }

    func test_morphProgress_fadesAfterTheShapesStart_andIsShorterWithReduceMotion() {
        XCTAssertEqual(MascotMotion.morphProgress(elapsed: 0, reduceMotion: false).t, 0)
        XCTAssertEqual(MascotMotion.morphProgress(elapsed: 0.1, reduceMotion: false).fade, 0)
        XCTAssertEqual(MascotMotion.morphProgress(elapsed: 0.78, reduceMotion: false).t, 1, accuracy: 0.001)
        XCTAssertEqual(MascotMotion.morphProgress(elapsed: 0.22, reduceMotion: true).t, 1, accuracy: 0.001)
        XCTAssertLessThan(MascotMotion.morphProgress(elapsed: 0.22, reduceMotion: false).t, 1)
        XCTAssertEqual(MascotMotion.morphProgress(elapsed: 0.45, reduceMotion: false).fade, 1, accuracy: 0.001)
    }

    func test_motionScale_growsForSmallMascots_neverBelowOne() {
        XCTAssertEqual(MascotMotion.scale(forHeight: 32), 7.875, accuracy: 0.001)
        XCTAssertEqual(MascotMotion.scale(forHeight: 252), 1)
        XCTAssertEqual(MascotMotion.scale(forHeight: 600), 1)
    }

    func test_curves_startAndEndAtRest() {
        XCTAssertEqual(MascotMotion.bounceLift(at: 0, part: .body), 0, accuracy: 0.001)
        XCTAssertEqual(MascotMotion.bounceLift(at: MascotMotion.bouncePeriod * 0.4, part: .body), 1, accuracy: 0.001)
        XCTAssertEqual(MascotMotion.float(at: 0).lift, 0, accuracy: 0.001)
        XCTAssertEqual(MascotMotion.float(at: MascotMotion.floatPeriod / 2).lift, 1, accuracy: 0.001)
        XCTAssertEqual(MascotMotion.pop(elapsed: 0).scale, 1, accuracy: 0.001)
        XCTAssertGreaterThan(MascotMotion.pop(elapsed: MascotMotion.popDuration * 0.3).scale, 1.1)
        XCTAssertEqual(MascotMotion.pop(elapsed: 5).scale, 1)
        XCTAssertEqual(MascotMotion.bezier(0.25, 0.8, 0.25, 1, 0.5), 0.92, accuracy: 0.03)
    }

    // MARK: Stream decoding

    private func sse(_ json: String) -> ChatEvent? {
        BFFChatService.parseSSEEvent("data: \(json)\n\n")
    }

    func test_statusMood_isDecoded() {
        let json = #"{"type":"stream_status","step_id":"s1","title":"Planning","state":"active","mood":"curious"}"#
        guard case .status(let event)? = sse(json) else { return XCTFail("expected a status event") }
        XCTAssertEqual(MascotMood(event.mood), .curious)
    }

    func test_streamEndMood_isDecoded_andOptional() {
        guard case .streamEnd(_, _, _, let mood)? = sse(#"{"type":"stream_end","full_content":"Hi","mood":"happy"}"#)
        else { return XCTFail("expected stream end") }
        XCTAssertEqual(mood, "happy")
        guard case .streamEnd(_, _, _, let none)? = sse(#"{"type":"stream_end","full_content":"Hi"}"#)
        else { return XCTFail("expected stream end") }
        XCTAssertNil(none)
    }

    func test_streamError_isSad() {
        guard case .error(_, _, let mood)? = sse(#"{"type":"stream_error","message":"boom"}"#)
        else { return XCTFail("expected an error") }
        XCTAssertEqual(mood, "sad")
    }

    // MARK: When it shows

    func test_thinkingRow_isLiveOnlyWhileThinking() {
        var message = ChatMessage(role: .assistant, content: "")
        XCTAssertTrue(message.isThinking(whileStreaming: true))
        XCTAssertFalse(message.isThinking(whileStreaming: false), "done: no mascot")
        message.thinkingDurationSeconds = 3
        XCTAssertFalse(message.isThinking(whileStreaming: true), "answer streaming: no mascot")
    }

}
