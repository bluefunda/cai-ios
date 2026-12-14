import XCTest
@testable import CAI

// MARK: - Picker choices
// The request forms offer no archived projects and no inactive users, as the web lists
// them, but keep a value a picker already holds so it never shows blank.

@MainActor
final class RequestsPickerChoicesTests: XCTestCase {
    private struct Projects: ProjectServicing {
        let projects: [RQProject]
        func listProjects(forceRefresh: Bool) async throws -> [RQProject] { projects }
        func listProjectDetails(forceRefresh: Bool) async throws -> [ProjectDetail] { [] }
        func projectDetail(id: String, forceRefresh: Bool) async throws -> ProjectDetail {
            throw RequestsAPIError.serverError(404, "Project \(id) not found")
        }
        func createProject(_ payload: NewProjectPayload) async throws {}
        func updateProject(_ payload: ProjectUpdatePayload) async throws {}
        func setProjectArchived(_ payload: ProjectArchivePayload) async throws {}
        func deleteProject(id: String) async throws {}
    }

    private struct ReferenceData: ReferenceDataServicing {
        let users: [UserOption]
        func requestTypes(forceRefresh: Bool) async throws -> [RequestTypeOption] { [] }
        func severities(forceRefresh: Bool) async throws -> [SeverityOption] { [] }
        func users(forceRefresh: Bool) async throws -> [UserOption] { users }
    }

    private let projects = [
        RQProject(id: "1", name: "Open"),
        RQProject(id: "2", name: "Old", isArchived: true),
    ]
    private let users = [
        UserOption(id: "u-1", name: "Ann"),
        UserOption(id: "u-2", name: "Ben", isActive: false),
        UserOption(id: "u-3", name: "Cat"),
    ]

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    private func newRequest(currentUserId: String = "u-1", draft: NewRequestDraftStore? = nil,
                            teams: [RQAdminTeam] = []) -> NewChangeRequestViewModel {
        NewChangeRequestViewModel(
            changeRequestService: FixtureChangeRequestService(), projectService: Projects(projects: projects),
            referenceDataService: ReferenceData(users: users), sources: NewRequestFormSources(teams: { teams }),
            currentUserId: currentUserId, draftStore: draft, offersTemplates: !teams.isEmpty)
    }

    // MARK: Decoding

    func testProjectArchivedIsReadFromEitherKey() throws {
        XCTAssertTrue(try decode(RQProject.self, #"{"id":1,"name":"A","archived":true}"#).isArchived)
        XCTAssertTrue(try decode(RQProject.self, #"{"id":1,"name":"A","archive":true}"#).isArchived, "older payloads")
        XCTAssertFalse(try decode(RQProject.self, #"{"id":1,"name":"A","archived":false}"#).isArchived)
        XCTAssertFalse(try decode(RQProject.self, #"{"id":1,"name":"A"}"#).isArchived, "missing is not archived")
        XCTAssertTrue(try decode(ProjectDetail.self, #"{"id":1,"name":"A","archive":true}"#).archived)
    }

    func testUserStatusIsReadAsTheWebReadsIt() throws {
        func active(_ status: String) throws -> Bool {
            try decode(UserOption.self, #"{"id":"u","name":"N"\#(status)}"#).isActive
        }
        XCTAssertTrue(try active(""), "missing counts as active")
        XCTAssertTrue(try active(#","status":true"#))
        XCTAssertTrue(try active(#","status":"active""#))
        XCTAssertFalse(try active(#","status":false"#))
        for text in ["in-active", "Inactive", "false", "DISABLED"] {
            XCTAssertFalse(try active(#","status":"\#(text)""#), text)
        }
    }

    // MARK: Filtering

    func testPickableHidesArchivedAndInactiveButKeepsTheSelected() {
        XCTAssertEqual(projects.pickable().map(\.id), ["1"])
        XCTAssertEqual(projects.pickable(keeping: [nil, "2"]).map(\.id), ["1", "2"])
        XCTAssertEqual(users.pickable().map(\.id), ["u-1", "u-3"])
        XCTAssertEqual(users.pickable(keeping: ["u-2"]).map(\.id), ["u-1", "u-2", "u-3"])
    }

    func testStageOwnerChoicesHideInactiveMembers() throws {
        let team = try decode(RQAdminTeam.self, #"""
        {"id":"t","name":"Core","membersDetails":[{"id":"u-1","name":"Ann"},{"id":"u-2","name":"Ben"},
         {"id":"u-4","name":"Dan","status":"in-active"}]}
        """#)
        // Ben is active on the team row but inactive in the users list.
        XCTAssertEqual(StageOwnerChoice.choices(team: team, users: users).map(\.id), ["u-1"])
        XCTAssertEqual(StageOwnerChoice.choices(team: team, users: users, keeping: ["u-4"]).map(\.id), ["u-1", "u-4"])
        XCTAssertEqual(StageOwnerChoice.choices(team: nil, users: users).map(\.id), ["u-1", "u-3"])
    }

    // MARK: New request

    func testNewRequestOffersNoArchivedProjectsOrInactiveUsers() async {
        let model = newRequest()
        await model.loadOptions()
        XCTAssertEqual(model.projectChoices.map(\.id), ["1"])
        XCTAssertEqual(model.requestOwnerChoices.map(\.id), ["u-1", "u-3"])
        XCTAssertEqual(model.assigneeChoices.map(\.id), ["u-1", "u-3"])
    }

    func testNewRequestKeepsAnArchivedOrInactiveChoiceAlreadyMade() async {
        let model = newRequest(currentUserId: "u-2")
        await model.loadOptions()
        XCTAssertNil(model.selectedOwnerId, "an inactive current user isn't the default owner")
        model.selectedProjectId = "2"
        model.selectedOwnerId = "u-2"
        model.selectedAssigneeId = "u-2"
        XCTAssertEqual(model.projectChoices.map(\.id), ["1", "2"])
        XCTAssertEqual(model.requestOwnerChoices.map(\.id), ["u-1", "u-2", "u-3"])
        XCTAssertEqual(model.assigneeChoices.map(\.id), ["u-1", "u-2", "u-3"])
    }

    func testNewRequestDraftDoesNotRestoreArchivedOrInactiveChoices() async {
        let store = NewRequestDraftStore(userId: "u-1", projectId: nil,
                                         defaults: UserDefaults(suiteName: "picker-choices-\(UUID())")!)
        var draft = NewRequestDraft()
        draft.description = "Saved"
        draft.projectId = "2"
        draft.ownerId = "u-2"
        draft.assigneeId = "u-2"
        store.save(draft)
        let model = newRequest(draft: store)
        await model.loadOptions()
        XCTAssertEqual(model.description, "Saved")
        XCTAssertNil(model.selectedProjectId)
        XCTAssertEqual(model.selectedOwnerId, "u-1", "the default owner stays")
        XCTAssertNil(model.selectedAssigneeId)
    }

    func testNewRequestStageOwnersAreActiveButKeepThePicked() async throws {
        let team = try decode(RQAdminTeam.self, #"""
        {"id":"t","name":"Core","membersDetails":[{"id":"u-3","name":"Cat"},{"id":"u-4","name":"Dan","status":false}]}
        """#)
        let model = newRequest(teams: [team])
        await model.loadOptions()
        XCTAssertEqual(model.ownerChoices.map(\.id), ["u-1", "u-3"])
        model.selectedTeamId = "t"
        XCTAssertEqual(model.ownerChoices.map(\.id), ["u-3"])
        let stage = DraftStage(order: 1, description: "Build", statusCode: "Build", qaDeploy: false, ownerId: "u-4")
        XCTAssertEqual(model.ownerChoices(for: stage).map(\.id), ["u-3", "u-4"])
        let elsewhere = DraftStage(order: 1, description: "Build", statusCode: "Build", qaDeploy: false, ownerId: "u-2")
        XCTAssertEqual(model.ownerChoices(for: elsewhere).map(\.name), ["Ben", "Cat"], "picked outside the team")
    }

    // MARK: Assign and hand-off

    private struct OneRequest: ChangeRequestServicing {
        let request: ChangeRequest
        func listChangeRequests(filter: ChangeRequestFilter) async throws -> [ChangeRequest] { [request] }
        func changeRequest(id: String) async throws -> ChangeRequest { request }
        func create(_ payload: NewChangeRequestPayload) async throws -> ChangeRequest { request }
        func update(_ payload: ChangeRequestUpdatePayload) async throws {}
        func delete(id: String, updatedBy: String) async throws {}
    }

    private func detail(assignedTo: String) async throws -> ChangeRequestDetailViewModel {
        let json = #"{"changeRequest":{"id":32,"requestedBy":"u-1","assignedTo":"\#(assignedTo)"}}"#
        let request = try RequestsAPIClient.makeDecoder().decode(ChangeRequest.self, from: Data(json.utf8))
        let users = users
        let model = ChangeRequestDetailViewModel(
            changeRequestId: "32", changeRequestService: OneRequest(request: request),
            workflowService: FixtureChangeRequestWorkflowService(),
            commentService: FixtureCommentService(), attachmentService: FixtureAttachmentService(),
            crFileService: FixtureCRFileService(), users: { users }, currentUserId: "u-1")
        await model.load()
        return model
    }

    func testAssignableUsersAreActiveButKeepTheCurrentAssignee() async throws {
        let toActive = try await detail(assignedTo: "u-3").assignableUsers()
        XCTAssertEqual(toActive.map(\.id), ["u-1", "u-3"])
        let toInactive = try await detail(assignedTo: "u-2").assignableUsers()
        XCTAssertEqual(toInactive.map(\.id), ["u-1", "u-2", "u-3"], "the current assignee stays")
    }
}
