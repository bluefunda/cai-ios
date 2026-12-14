import XCTest
@testable import CAI

// MARK: - Assign and Approve & hand off
// The web's WorkflowSection (current + next step, "Step N of M", handOffStep), AssignDialog
// and decide/handTo (cai#404), and who may assign (canEditRequest).

@MainActor
final class RequestsAssignHandOffTests: XCTestCase {
    /// Records the updates and decisions; answers with `current`.
    private final class RecordingServices: ChangeRequestServicing, ChangeRequestWorkflowServicing {
        var current: ChangeRequest
        var updates: [ChangeRequestUpdatePayload] = []
        var decisions: [Int] = []
        var updateError: Error?
        var workflowResult = RQWorkflow(enforced: true, steps: [])

        init(_ current: ChangeRequest) { self.current = current }

        func listChangeRequests(filter: ChangeRequestFilter) async throws -> [ChangeRequest] { [current] }
        func changeRequest(id: String) async throws -> ChangeRequest { current }
        func create(_ payload: NewChangeRequestPayload) async throws -> ChangeRequest { current }
        func update(_ payload: ChangeRequestUpdatePayload) async throws {
            if let updateError { throw updateError }
            updates.append(payload)
        }
        func delete(id: String, updatedBy: String) async throws {}
        func moveStage(_ payload: StageUpdatePayload) async throws {}
        func workflow(changeRequestId: String) async throws -> RQWorkflow { workflowResult }
        func decide(changeRequestId: String, order: Int, _ payload: WorkflowDecisionPayload) async throws {
            decisions.append(order)
        }
    }

    private func request(assignedTo: String?, requestedBy: String = "u-req") -> ChangeRequest {
        let assignee = assignedTo.map { #""\#($0)""# } ?? "null"
        let json = #"""
        {"changeRequest":{"id":32,"status":"inprogress","requestedBy":"\#(requestedBy)","assignedTo":\#(assignee)}}
        """#
        return try! RequestsAPIClient.makeDecoder().decode(ChangeRequest.self, from: Data(json.utf8))
    }

    private func model(_ services: RecordingServices) -> ChangeRequestDetailViewModel {
        ChangeRequestDetailViewModel(
            changeRequestId: "32", changeRequestService: services, workflowService: services,
            commentService: FixtureCommentService(), attachmentService: FixtureAttachmentService(),
            crFileService: FixtureCRFileService(),
            users: { [UserOption(id: "u-1", name: "Ann"), UserOption(id: "u-2", name: "Ben")] },
            currentUserId: "u-req")
    }

    private func steps(_ states: [String], mergeAt: Int? = nil) -> [RQWorkflowStep] {
        states.enumerated().map { index, state in
            RQWorkflowStep(order: index + 1, description: "Step \(index + 1)", state: state,
                           type: index == mergeAt ? "github_merge" : "approval")
        }
    }

    // MARK: Current + next step

    func testVisibleStepsAreTheCurrentAndTheNext() {
        let middle = RQWorkflow(enforced: true, currentOrder: 2,
                                steps: steps(["approved", "current", "pending", "pending"]))
        XCTAssertEqual(middle.visibleSteps.map(\.order), [2, 3])
        XCTAssertEqual(middle.progressLabel, "Step 2 of 4")

        let last = RQWorkflow(enforced: true, steps: steps(["approved", "approved", "current"]))
        XCTAssertEqual(last.visibleSteps.map(\.order), [3], "just the current at the last step")
        XCTAssertEqual(last.progressLabel, "Step 3 of 3")

        let failedMerge = RQWorkflow(enforced: true, steps: steps(["approved", "failed", "pending"], mergeAt: 1))
        XCTAssertEqual(failedMerge.visibleSteps.map(\.order), [2, 3], "a failed merge step is where it is")

        let byOrder = RQWorkflow(enforced: true, currentOrder: 1, steps: steps(["pending", "pending"]))
        XCTAssertEqual(byOrder.visibleSteps.map(\.order), [1, 2], "else the workflow's currentOrder")

        let done = RQWorkflow(enforced: true, steps: steps(["approved", "approved"]))
        XCTAssertEqual(done.visibleSteps, [])
        XCTAssertEqual(done.progressLabel, "All steps approved")
    }

    func testHandOffStepIsTheNextUnlessItMergesOrIsLast() {
        let workflow = RQWorkflow(enforced: true, steps: steps(["current", "pending", "pending"], mergeAt: 1))
        XCTAssertEqual(workflow.handOffStep(after: workflow.steps[0])?.order, 2)
        XCTAssertNil(workflow.handOffStep(after: workflow.steps[1]), "a merge step moves on by itself")
        XCTAssertNil(workflow.handOffStep(after: workflow.steps[2]), "the last step has no next")
    }

    // MARK: Assign

    func testAssignAndUnassignSendOnlyTheAssignee() async {
        let services = RecordingServices(request(assignedTo: nil))
        let model = model(services)
        await model.load()

        let error = await model.assign("u-2")
        XCTAssertNil(error)
        XCTAssertEqual(services.updates.map(\.assignedTo), [.assign("u-2")])
        XCTAssertNil(services.updates[0].status, "nothing else is sent")
        XCTAssertNil(services.updates[0].stage)

        services.current = request(assignedTo: "u-2")
        await model.load()
        _ = await model.assign("u-2")
        XCTAssertEqual(services.updates.count, 1, "no change, no call")

        _ = await model.assign(nil)
        XCTAssertEqual(services.updates.last?.assignedTo, .unassign)
        let users = try? await model.assignableUsers()
        XCTAssertEqual(users?.map(\.id), ["u-1", "u-2"])
    }

    func testAssignFailureIsReturnedForTheSheet() async {
        let services = RecordingServices(request(assignedTo: nil))
        services.updateError = RequestsAPIError.serverError(500, "nope")
        let model = model(services)
        await model.load()
        let error = await model.assign("u-1")
        XCTAssertNotNil(error)
        XCTAssertNil(model.error, "shown in the sheet, not the banner")
    }

    // MARK: Approve & hand off

    func testHandOffAssignsOnlyWhenThePersonChanged() async {
        let services = RecordingServices(request(assignedTo: "u-1"))
        let model = model(services)
        await model.load()
        let step = RQWorkflowStep(order: 1, description: "Build", state: "current")

        var error = await model.decide(.approve, on: step, comment: "",
                                       handTo: .init(assigneeId: "u-1", name: "Ann"))
        XCTAssertNil(error)
        XCTAssertEqual(services.decisions, [1])
        XCTAssertTrue(services.updates.isEmpty, "the same assignee: nothing to assign")

        error = await model.decide(.approve, on: step, comment: "", handTo: nil)
        XCTAssertTrue(services.updates.isEmpty, "no hand-off (no next step)")

        error = await model.decide(.approve, on: step, comment: "", handTo: .init(assigneeId: "u-2", name: "Ben"))
        XCTAssertNil(error)
        XCTAssertEqual(services.updates.map(\.assignedTo), [.assign("u-2")], "assigned after the approval")

        error = await model.decide(.approve, on: step, comment: "", handTo: .init(assigneeId: nil, name: nil))
        XCTAssertEqual(services.updates.last?.assignedTo, .unassign)
    }

    func testFailedHandOffKeepsTheApprovalAndSaysSo() async {
        let services = RecordingServices(request(assignedTo: nil))
        services.updateError = RequestsAPIError.serverError(500, "nope")
        let model = model(services)
        await model.load()
        let step = RQWorkflowStep(order: 1, description: "Build", state: "current")
        let error = await model.decide(.approve, on: step, comment: "", handTo: .init(assigneeId: "u-2", name: "Ben"))
        XCTAssertNil(error, "the approval went in")
        XCTAssertEqual(services.decisions, [1])
        XCTAssertTrue(model.error?.hasPrefix("Approved, but couldn’t assign Ben") == true, model.error ?? "")
    }

    // MARK: Who may assign

    func testOnlyTheRequesterOrAnAdminMayAssign() {
        let cr = request(assignedTo: nil, requestedBy: "u-req")
        XCTAssertTrue(cr.canEdit(userId: "u-req", roles: []), "its requester")
        XCTAssertFalse(cr.canEdit(userId: "u-other", roles: ["release-manager"]))
        XCTAssertTrue(cr.canEdit(userId: "u-other", roles: ["admin"]))
        XCTAssertTrue(cr.canEdit(userId: "u-other", roles: ["super-admin"]))
        XCTAssertFalse(cr.canEdit(userId: nil, roles: []))
    }
}
