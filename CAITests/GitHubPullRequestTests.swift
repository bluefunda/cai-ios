import XCTest
@testable import CAI

// MARK: - GitHub tab pickers, pull requests and the merge banner
// The CR GitHub tab's issue and pull request pickers and linked pull requests, and the
// detail screen's merge status (cai#404). MockGitHubService is in GitHubIntegrationTests.

@MainActor
final class GitHubPullRequestTests: XCTestCase {
    // MARK: Change request GitHub tab: pickers and pull requests

    private func makePicker(_ service: MockGitHubService) -> GitHubIssuesViewModel {
        GitHubIssuesViewModel(changeRequestId: "32", projectId: "28", defaultTitle: "x", service: service,
                              slowDelay: 4, searchDelay: 0)
    }

    func test_picker_searchesTheOnlyRepoAndKeepsOpenItems() async {
        let service = MockGitHubService()
        service.projectReposResult = .success([ProjectRepo(id: "pr-1", fullName: "acme/api")])
        service.pullRequestsResult = .success([GitHubPullRequestLink(id: "pl-1", repoFullName: "acme/api", number: 7)])
        service.repoPullsResult = .success([GitHubPickerItem(number: 7, title: "Fix"),
                                            GitHubPickerItem(number: 8, title: "Next"),
                                            GitHubPickerItem(number: 9, title: "Old", state: "closed")])
        let model = makePicker(service)
        await model.load()
        XCTAssertEqual(model.pullState, .ready)
        XCTAssertEqual(model.pullLinks.map(\.id), ["pl-1"])

        model.openPicker(.pull)
        XCTAssertEqual(model.pickerRepoId, "pr-1", "the only repo is preselected")
        await model.runPickerSearch()
        XCTAssertEqual(model.pickerResults?.map(\.number), [7, 8], "closed ones are left out")
        XCTAssertEqual(service.pickerQueries.last?.kind, "pulls")
        XCTAssertTrue(model.isLinked(GitHubPickerItem(number: 7, title: "Fix")), "already linked shows as Linked")
        XCTAssertFalse(model.isLinked(GitHubPickerItem(number: 8, title: "Next")))

        model.pickerQuery = "next"
        await model.runPickerSearch()
        XCTAssertEqual(service.pickerQueries.last?.query, "next")
    }

    func test_picker_linksAPullRequestAndCloses() async {
        let service = MockGitHubService()
        service.projectReposResult = .success([ProjectRepo(id: "pr-1", fullName: "acme/api")])
        let model = makePicker(service)
        await model.load()
        model.openPicker(.pull)
        service.linkPullRequestResult = .success(GitHubPullRequestLink(id: "pl-8", repoFullName: "acme/api", number: 8))
        await model.link(GitHubPickerItem(number: 8, title: "Next"))
        XCTAssertNil(model.picker)
        XCTAssertEqual(service.linkedPulls, [PullRequestLinkPayload(projectRepoId: "pr-1", number: 8)])
        XCTAssertEqual(model.pullLinks.map(\.id), ["pl-8"])
        XCTAssertNil(model.linkingNumber)
    }

    func test_picker_linksAnIssueByNumber() async {
        let service = MockGitHubService()
        service.projectReposResult = .success([ProjectRepo(id: "pr-1", fullName: "acme/api"),
                                               ProjectRepo(id: "pr-2", fullName: "acme/web")])
        let model = makePicker(service)
        await model.load()
        model.openPicker(.issue)
        XCTAssertEqual(model.pickerRepoId, "", "several repos: none preselected")
        XCTAssertEqual(model.pickerResults, [], "nothing to search yet")
        model.pickerRepoId = "pr-2"
        service.addIssueResult = .success(GitHubIssueLink(id: "l-4", repoFullName: "acme/web", number: 4))
        await model.link(GitHubPickerItem(number: 4, title: "Bug"))
        XCTAssertEqual(service.addedIssues.last?.payload, .link(projectRepoId: "pr-2", number: 4))
        XCTAssertEqual(model.links.map(\.id), ["l-4"])
        XCTAssertNil(model.picker)
    }

    func test_picker_linkErrorsAndTimeout() async {
        let service = MockGitHubService()
        service.projectReposResult = .success([ProjectRepo(id: "pr-1", fullName: "acme/api")])
        let model = makePicker(service)
        await model.load()
        model.openPicker(.pull)
        service.linkPullRequestResult = .failure(
            RequestsAPIError.rejected(status: 409, code: "already_linked", message: "x"))
        await model.link(GitHubPickerItem(number: 8, title: "Next"))
        XCTAssertEqual(model.picker, .pull, "the picker stays open with the error")
        XCTAssertEqual(model.dialogError, "This pull request is already linked to this change request.")

        let loads = service.pullRequestsCalls
        service.linkPullRequestResult = .failure(RequestsAPIError.serverError(504, "HTTP 504"))
        await model.link(GitHubPickerItem(number: 8, title: "Next"))
        XCTAssertTrue(model.dialogError?.hasPrefix("GitHub did not answer in time. The pull request may still") == true)
        XCTAssertEqual(service.pullRequestsCalls, loads + 1, "the list is reloaded")

        service.repoPullsResult = .failure(RequestsAPIError.serverError(500, "HTTP 500"))
        await model.runPickerSearch()
        XCTAssertEqual(model.pickerResults, [])
        XCTAssertEqual(model.pickerSearchError, "Could not load the pull requests. Please try again.")
    }

    func test_pullRequests_unlinkAndLoadFailure() async {
        let service = MockGitHubService()
        let link = GitHubPullRequestLink(id: "pl-1", repoFullName: "acme/api", number: 7)
        service.pullRequestsResult = .success([link])
        let model = makePicker(service)
        await model.load()
        await model.unlinkPull(link)
        XCTAssertEqual(service.unlinkedPulls, ["pl-1"])
        XCTAssertTrue(model.pullLinks.isEmpty)

        service.pullRequestsResult = .failure(RequestsAPIError.serverError(500, "HTTP 500"))
        await model.retryPulls()
        XCTAssertEqual(model.pullState, .failed(.error))
        XCTAssertEqual(model.state, .ready, "the issues section is unaffected")
    }

    // MARK: Change request detail: merge status

    private final class SequenceChangeRequestService: ChangeRequestServicing {
        var current: ChangeRequest
        init(_ current: ChangeRequest) { self.current = current }
        func listChangeRequests(filter: ChangeRequestFilter) async throws -> [ChangeRequest] { [current] }
        func changeRequest(id: String) async throws -> ChangeRequest { current }
        func create(_ payload: NewChangeRequestPayload) async throws -> ChangeRequest { current }
        func update(_ payload: ChangeRequestUpdatePayload) async throws {}
        func delete(id: String, updatedBy: String) async throws {}
    }

    private func mergeRequest(status: String, reason: String? = nil) -> ChangeRequest {
        let reasonJSON = reason.map { #","mergeError":"\#($0)""# } ?? ""
        let json = #"""
        {"changeRequest":{"id":32,"projectId":28,"status":"\#(status)"\#(reasonJSON)},
         "stage":[{"stage":{"order":2,"description":"Merge","current":true}}],
         "templateData":{"kind":"tech",
                         "workflow":[{"order":1,"description":"Build"},{"order":2,"type":"github_merge"}]}}
        """#
        return try! RequestsAPIClient.makeDecoder().decode(ChangeRequest.self, from: Data(json.utf8))
    }

    private func detail(_ service: SequenceChangeRequestService,
                        github: MockGitHubService?) -> ChangeRequestDetailViewModel {
        ChangeRequestDetailViewModel(
            changeRequestId: "32", changeRequestService: service,
            workflowService: FixtureChangeRequestWorkflowService(), commentService: FixtureCommentService(),
            attachmentService: FixtureAttachmentService(), crFileService: FixtureCRFileService(),
            githubService: github, currentUserId: "u-1")
    }

    func test_mergeBanner_approvedIsMerging() async {
        let model = detail(SequenceChangeRequestService(mergeRequest(status: "approved")), github: MockGitHubService())
        await model.load()
        XCTAssertTrue(model.isAtMergeStep)
        XCTAssertEqual(model.mergeBanner, .merging)
    }

    func test_mergeBanner_failedShowsTheReasonAndRetries() async {
        let github = MockGitHubService()
        let service = SequenceChangeRequestService(mergeRequest(status: "failed", reason: "Merge conflict"))
        let model = detail(service, github: github)
        await model.load()
        XCTAssertEqual(model.mergeBanner, .failed(reasons: ["Merge conflict"], canRetry: true))
        XCTAssertEqual(github.pullRequestsCalls, 0, "the request's own reason is enough")

        service.current = mergeRequest(status: "approved")
        await model.retryMerge()
        XCTAssertEqual(github.retryMergeCalls, 1)
        XCTAssertEqual(model.mergeBanner, .merging, "shows where the request is now")
        XCTAssertNil(model.error)
        XCTAssertFalse(model.isRetryingMerge)
    }

    func test_mergeBanner_failedWithoutAReasonReadsThePullRequests() async {
        let github = MockGitHubService()
        github.pullRequestsResult = .success([
            GitHubPullRequestLink(id: "pl-1", repoFullName: "acme/api", number: 7, mergeError: "conflict"),
            GitHubPullRequestLink(id: "pl-2", repoFullName: "acme/web", number: 8),
        ])
        let model = detail(SequenceChangeRequestService(mergeRequest(status: "failed")), github: github)
        await model.load()
        XCTAssertEqual(model.mergeBanner, .failed(reasons: ["acme/api#7: conflict"], canRetry: true))

        github.retryMergeResult = .failure(RequestsAPIError.rejected(status: 409, code: "not_failed", message: "x"))
        await model.retryMerge()
        XCTAssertNotNil(model.error)
    }

    func test_mergeBanner_noneForOtherStatuses() async {
        let model = detail(SequenceChangeRequestService(mergeRequest(status: "inprogress")), github: nil)
        await model.load()
        XCTAssertNil(model.mergeBanner)
        let failed = detail(SequenceChangeRequestService(mergeRequest(status: "failed", reason: "x")), github: nil)
        await failed.load()
        XCTAssertEqual(failed.mergeBanner, .failed(reasons: ["x"], canRetry: false), "no GitHub service: no Retry")
    }
}
