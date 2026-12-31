import Foundation

// MARK: - Release Service
// The web's Releases v2 (apiCalls/requests/releaseApis.js): releases, the versions a
// release can deploy, retry, and the bulk Mark as released / Hide / Unhide calls.

protocol ReleaseServicing {
    func listReleases(limit: Int?) async throws -> [RQRelease]
    /// POST /rest/trm/v1/release — a completed request onto a release date.
    func schedule(_ payload: ReleaseSchedulePayload) async throws
    /// PUT /rest/trm/v1/release — a scheduled release onto another date.
    func reschedule(_ payload: ReleaseSchedulePayload) async throws
    func releaseCycle() async throws -> RQReleaseCycle?
    func saveReleaseCycle(_ payload: ReleaseCyclePayload) async throws
    func customReleases() async throws -> [RQCustomRelease]
    func addCustomRelease(_ payload: CustomReleasePayload) async throws
    /// GET /rest/trm/v1/release/versions — the versions each repo of a request can be released at.
    func versions(changeRequestId: Int) async throws -> [RQVersionRepo]
    /// POST /rest/trm/v1/release/retry — a failed deploy again, with the versions it had.
    func retry(changeRequestId: Int) async throws
    /// POST /rest/trm/v1/release/mark-released — released without deploying (at most 200 ids).
    func markReleased(_ ids: [Int], note: String) async throws -> ReleaseBulkResponse
    /// POST /rest/trm/v1/release/hide — out of Releases without releasing (at most 200 ids).
    func hide(_ ids: [Int]) async throws -> ReleaseBulkResponse
    /// POST /rest/trm/v1/release/unhide — hidden requests back to Ready (at most 200 ids).
    func unhide(_ ids: [Int]) async throws -> ReleaseBulkResponse
}

struct ReleaseService: ReleaseServicing {
    let client: RequestsAPIClient

    /// `limit` is unverified against trm-gw for this route (unlike change-requests, where
    /// trm-gw >= v9.3.3 is confirmed to allow-list it — see ChangeRequestFilter.limit's doc
    /// comment) — if the gateway doesn't allow-list it here it'll just be silently dropped
    /// and this won't bound the response.
    func listReleases(limit: Int? = nil) async throws -> [RQRelease] {
        var queryItems: [URLQueryItem] = []
        if let limit, limit > 0 { queryItems.append(URLQueryItem(name: "limit", value: String(limit))) }
        let response: ReleaseListResponse = try await client.get("/rest/trm/v1/release", queryItems: queryItems)
        return response.releases
    }

    func schedule(_ payload: ReleaseSchedulePayload) async throws {
        try await client.postDiscardingResponse("/rest/trm/v1/release", body: payload)
    }

    func reschedule(_ payload: ReleaseSchedulePayload) async throws {
        try await client.putDiscardingResponse("/rest/trm/v1/release", body: payload)
    }

    func releaseCycle() async throws -> RQReleaseCycle? {
        let envelope: RQListEnvelope<RQReleaseCycle> = try await client.get("/rest/trm/v1/release-cycle")
        return envelope.items.first
    }

    func saveReleaseCycle(_ payload: ReleaseCyclePayload) async throws {
        try await client.putDiscardingResponse("/rest/trm/v1/release-cycle", body: payload)
    }

    /// The backend answers an error entry when there are none; that reads as an empty list.
    func customReleases() async throws -> [RQCustomRelease] {
        let envelope: RQListEnvelope<RQCustomRelease> = try await client.get("/rest/trm/v1/custom-release")
        return envelope.items.filter { $0.date != nil }
    }

    func addCustomRelease(_ payload: CustomReleasePayload) async throws {
        try await client.postDiscardingResponse("/rest/trm/v1/custom-release", body: payload)
    }

    func versions(changeRequestId: Int) async throws -> [RQVersionRepo] {
        let response: ReleaseVersionsResponse = try await client.get(
            "/rest/trm/v1/release/versions",
            queryItems: [URLQueryItem(name: "changeRequestId", value: String(changeRequestId))])
        return response.repos
    }

    func retry(changeRequestId: Int) async throws {
        try await client.postDiscardingResponse("/rest/trm/v1/release/retry?changeRequestId=\(changeRequestId)",
                                                body: [String: String]())
    }

    func markReleased(_ ids: [Int], note: String) async throws -> ReleaseBulkResponse {
        try await client.post("/rest/trm/v1/release/mark-released", body: ReleaseMarkPayload(changeRequestIds: ids, note: note))
    }

    func hide(_ ids: [Int]) async throws -> ReleaseBulkResponse {
        try await client.post("/rest/trm/v1/release/hide", body: ReleaseIdsPayload(changeRequestIds: ids))
    }

    func unhide(_ ids: [Int]) async throws -> ReleaseBulkResponse {
        try await client.post("/rest/trm/v1/release/unhide", body: ReleaseIdsPayload(changeRequestIds: ids))
    }
}
