import XCTest
@testable import CAI

// MARK: - Request templates and the GitHub merge: wire model tests
// The web's buildTemplatePayload and merge step rules (cai#404), a request's merge step
// and failure reason, and the pull request links.

final class RequestsMergeModelsTests: XCTestCase {
    // MARK: Request templates

    func testTemplatePayloadSendsNamedStepsAndOneMergeStepAsTheWebDoes() throws {
        var legacy = RQTemplateStage(description: " Review ", department: "Eng", role: "Lead", qaDeploy: true)
        legacy.mergesPullRequests = true
        let stages = [
            RQTemplateStage(description: "Build"),
            RQTemplateStage(description: "   "),  // no name: dropped
            legacy,
            RQTemplateStage(description: "Deploy", mergesPullRequests: true),  // a second merge step: not sent
        ]
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(
            RQTemplatePayload(name: "Tech flow", stages: stages, createdBy: "u-1"))) as? [String: Any])
        XCTAssertEqual(body["name"] as? String, "Tech flow")
        XCTAssertEqual(body["status"] as? Bool, true)
        XCTAssertEqual(body["createdBy"] as? String, "u-1")
        XCTAssertNil(body["kind"], "the backend works the kind out from the merge step")
        XCTAssertNil(body["requireApproval"])
        let workflow = try XCTUnwrap(body["workflow"] as? [[String: Any]])
        XCTAssertEqual(workflow.map { $0["order"] as? Int }, [1, 2, 3], "named steps, numbered in order")
        XCTAssertEqual(workflow.map { $0["description"] as? String }, ["Build", "Review", "Deploy"])
        XCTAssertEqual(workflow.map { $0["statusCode"] as? String }, ["Build", "Review", "Deploy"])
        XCTAssertEqual(workflow.map { $0["type"] as? String }, [nil, "github_merge", nil], "only the first merge step")
        XCTAssertNil(workflow[0]["department"], "no department or role unless the step has them")
        XCTAssertNil(workflow[0]["role"])
        XCTAssertEqual(workflow[1]["department"] as? String, "Eng", "an edit keeps an older step's department")
        XCTAssertEqual(workflow[1]["qaDeploy"] as? Bool, true)
    }

    func testTemplateDecodesItsMergeStepAndCreator() throws {
        let json = #"""
        {"id":"t2","name":"Tech","kind":"tech","createdBy":"u-7","workflow":[
          {"order":1,"description":"Build","department":"Eng","role":"Dev"},
          {"order":2,"description":"Merge","type":"github_merge"},
          {"order":3,"description":"Old gate","type":"github_gate","gate":{"minApprovals":3}}]}
        """#
        let template = try JSONDecoder().decode(RQRequestTemplate.self, from: Data(json.utf8))
        XCTAssertEqual(template.createdBy, "u-7")
        XCTAssertEqual(template.mergeStepIndex, 1)
        XCTAssertEqual(template.workflow.map(\.mergesPullRequests), [false, true, false],
                       "an older gate step reads as a plain step")
        XCTAssertEqual(template.stepCountLabel, "3 steps")

        let old = #"{"id":"t","name":"Old","status":true,"workflow":[{"order":1,"description":"Dev"}]}"#
        let plain = try JSONDecoder().decode(RQRequestTemplate.self, from: Data(old.utf8))
        XCTAssertNil(plain.mergeStepIndex)
        XCTAssertEqual(plain.kind, .standard)
        XCTAssertEqual(plain.stepCountLabel, "1 step")
        XCTAssertEqual(plain.createdBy, "")
    }

    func testTemplateMergeStepIsOneStepAtATime() {
        let a = RQTemplateStage(description: "A")
        let b = RQTemplateStage(description: "B")
        var stages = [a, b]
        XCTAssertTrue(RQTemplateRules.showsMergeToggle(for: a, in: stages))
        XCTAssertTrue(RQTemplateRules.showsMergeToggle(for: b, in: stages))

        stages = RQTemplateRules.settingMerge(true, for: a.id, in: stages)
        XCTAssertEqual(stages.map(\.mergesPullRequests), [true, false])
        XCTAssertTrue(RQTemplateRules.showsMergeToggle(for: stages[0], in: stages), "the merging step keeps its toggle")
        XCTAssertFalse(RQTemplateRules.showsMergeToggle(for: stages[1], in: stages), "the others hide theirs")

        stages = RQTemplateRules.settingMerge(true, for: b.id, in: stages)
        XCTAssertEqual(stages.map(\.mergesPullRequests), [false, true], "turning one on turns the other off")
        stages = RQTemplateRules.settingMerge(false, for: b.id, in: stages)
        XCTAssertEqual(stages.map(\.mergesPullRequests), [false, false])

        // The merge moves with its step when the steps are reordered.
        stages = RQTemplateRules.settingMerge(true, for: a.id, in: stages)
        stages.move(fromOffsets: IndexSet(integer: 0), toOffset: 2)
        XCTAssertEqual(stages.map(\.description), ["B", "A"])
        XCTAssertEqual(stages.map(\.mergesPullRequests), [false, true])
    }

    func testTemplateSaveAndDeleteRules() {
        XCTAssertFalse(RQTemplateRules.canSave(name: " ", stages: [RQTemplateStage(description: "A")]))
        XCTAssertFalse(RQTemplateRules.canSave(name: "T", stages: [RQTemplateStage(description: "  ")]))
        XCTAssertTrue(RQTemplateRules.canSave(name: "T",
                                              stages: [RQTemplateStage(), RQTemplateStage(description: "A")]))

        XCTAssertTrue(RQTemplateRules.canDelete(createdBy: "u-1", userId: "u-1", roles: []), "its creator")
        XCTAssertFalse(RQTemplateRules.canDelete(createdBy: "u-1", userId: "u-2", roles: ["release-manager"]))
        XCTAssertTrue(RQTemplateRules.canDelete(createdBy: "u-1", userId: "u-2", roles: ["admin"]))
        XCTAssertTrue(RQTemplateRules.canDelete(createdBy: "", userId: "u-2", roles: ["super-admin"]))
        XCTAssertFalse(RQTemplateRules.canDelete(createdBy: "", userId: "u-2", roles: []), "no creator: admins only")
    }

    func testTemplateDeleteSendsOnlyTheArchiveFlag() throws {
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(RQTemplateArchivePayload()))
                                 as? [String: Any])
        XCTAssertEqual(body as NSDictionary, ["status": false] as NSDictionary)
    }

    // MARK: GitHub merge

    func testChangeRequestReadsItsMergeStepAndFailureReason() throws {
        let json = #"""
        {"changeRequest":{"id":32,"status":"failed","shortDescription":"x","mergeError":"acme/api#7: conflict"},
         "stage":[{"stage":{"order":2,"description":"Merge","current":true}}],
         "templateData":{"kind":"tech","workflow":[{"order":1,"description":"Build"},
                                                   {"order":2,"description":"Merge","type":"github_merge"}]}}
        """#
        let cr = try RequestsAPIClient.makeDecoder().decode(ChangeRequest.self, from: Data(json.utf8))
        XCTAssertEqual(cr.status, .failed)
        XCTAssertEqual(cr.mergeStepOrder, 2)
        XCTAssertEqual(cr.failureReason, "acme/api#7: conflict")
        XCTAssertTrue(cr.isAtMergeStep(workflow: nil), "from the template and the current stage")
        XCTAssertTrue(GitHubIntegration.isTechRequest(cr))

        let workflow = RQWorkflow(enforced: true, steps: [
            RQWorkflowStep(order: 1, description: "Build", state: "approved"),
            RQWorkflowStep(order: 2, description: "Merge", state: "failed", type: "github_merge"),
        ])
        XCTAssertEqual(workflow.currentStep?.order, 2, "a failed merge step is where the request is")
        XCTAssertTrue(cr.isAtMergeStep(workflow: workflow))
        XCTAssertEqual(workflow.steps[1].stateLabel, "Failed")
        XCTAssertTrue(workflow.steps[1].isMergeStep)

        let plain = #"""
        {"changeRequest":{"id":33,"status":"inprogress","failureReason":"  "},"templateData":{"workflow":[]}}
        """#
        let other = try RequestsAPIClient.makeDecoder().decode(ChangeRequest.self, from: Data(plain.utf8))
        XCTAssertNil(other.mergeStepOrder)
        XCTAssertNil(other.failureReason, "a blank reason is none")
        XCTAssertFalse(other.isAtMergeStep(workflow: nil))
        XCTAssertFalse(GitHubIntegration.isTechRequest(other))
    }

    func testMergeStepWithoutAnOrderUsesItsPosition() throws {
        let json = #"""
        {"changeRequest":{"id":1},"templateData":{"workflow":[{"description":"A"},{"type":"github_merge"}]}}
        """#
        let cr = try RequestsAPIClient.makeDecoder().decode(ChangeRequest.self, from: Data(json.utf8))
        XCTAssertEqual(cr.mergeStepOrder, 2)
    }

    func testDecodePullRequestLinkAndPickerItem() throws {
        let json = #"""
        [{"id":"pl-1","crId":32,"projectRepoId":"b-1","repoFullName":"acme/api","number":7,
          "url":"https://github.com/acme/api/pull/7","title":"Fix","state":"closed","headSha":"abc",
          "mergedAt":"2026-12-01T10:00:00.123456789Z","mergeCommitSha":"0123456789abcdef"},
         {"id":"pl-2","repoFullName":"acme/web","number":8,"state":"open","mergeError":"Merge conflict"}]
        """#
        let links = try RequestsAPIClient.makeDecoder()
            .decode(GitHubList<GitHubPullRequestLink>.self, from: Data(json.utf8)).items
        XCTAssertEqual(links[0].displayState, "merged")
        XCTAssertEqual(links[0].stateLabel, "Merged")
        XCTAssertNotNil(links[0].mergedAt, "nanosecond times are read")
        XCTAssertEqual(links[0].shortMergeCommit, "0123456")
        XCTAssertEqual(links[1].stateLabel, "Open")
        XCTAssertEqual(links[1].mergeError, "Merge conflict")

        let items = try JSONDecoder().decode([GitHubPickerItem].self, from: Data(#"""
        [{"nodeId":"PR_1","number":7,"title":"Fix","state":"OPEN","author":"octocat",
          "updatedAt":"2026-12-01T10:00:00Z"},
         {"number":9,"title":"Old","state":"closed"}]
        """#.utf8))
        XCTAssertEqual(items.map(\.isOpen), [true, false])
        XCTAssertEqual(items[0].author, "octocat")
        XCTAssertNotNil(items[0].updatedAt)
    }
}
