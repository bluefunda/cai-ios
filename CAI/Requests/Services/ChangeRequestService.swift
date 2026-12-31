import Foundation

// MARK: - Change Request Service
// Read path only for v1 — see the trm-ios plan's v1 scope table (no create/edit from
// mobile yet).
//
// Ported directly from trm's own web frontend, matching its real Change Requests screen
// (src/components/changeRequests/changeRequestHome.js) rather than the unused, unfiltered
// `getAllChangeRequest()` helper — the home screen calls `getChangeRequestByFilter(desc,
// archive, status, reqOwner, requestType, severity, assignee)`, a single GET with only
// non-empty params appended, and defaults to archive=false + reqOwner/assignee=the
// logged-in user's id on first visit. See ChangeRequestFilter below for the exact param
// mapping.
//
// Uses `/rest/trm/v1/change-request` — the route changeRequestHome.js calls (via GO_URL),
// with the same 50-row pages and `offset` paging. It used to go through the BFF's
// `/change-requests` instead, while this route 500'd; both reach the same trm-backend-go
// handler (`getChangeRequestsByParams`), so the response shape is unchanged.
//
// Both list and detail hit this same endpoint — it accepts `id` as one of its filter query
// strings, so "detail" is just "list filtered down to one." There's no separate detail
// endpoint, and no separate logs endpoint either: the activity log comes back embedded as
// each item's `userTimeline` (see ChangeRequestTimelineEntry).
//
// trm's list screen (changeRequestHome.js) never shows a project name, so its fetch never
// resolves one — only the single-item detail fetch here does, via a separate
// /rest/trm/v1/projects lookup (same pattern trm's own detail/edit screens use).
//
// Two real backend/gateway bugs were identified while building this the first time
// (unbounded-query truncation risk from this call never sending limit/offset, and a
// check-then-act race in trm-backend-go's per-tenant DB connection cache) — both filed
// upstream (bluefunda/trm#139, bluefunda/trm-backend-go#116) rather than worked around
// here, since trm's own web frontend doesn't work around them either and the request here
// is to match it exactly. #139 has been updated with the two-hop-vs-one-hop finding above,
// since it's a material part of the same underlying truncation risk.

protocol ChangeRequestServicing {
    func listChangeRequests(filter: ChangeRequestFilter) async throws -> [ChangeRequest]
    func changeRequest(id: String) async throws -> ChangeRequest
    func create(_ payload: NewChangeRequestPayload) async throws -> ChangeRequest
    func update(_ payload: ChangeRequestUpdatePayload) async throws
    /// Permanently removes the request (the web's Delete, offered at the first stage only).
    func delete(id: String, updatedBy: String) async throws
}

/// Mirrors trm's own `getChangeRequestByFilter(desc, archive, status, reqOwner, requestType,
/// severity, assignee)` (changeReqApis.js) — every field defaults empty/nil, and only
/// non-empty values are sent as query params, matching trm's own conditional URL-building.
struct ChangeRequestFilter {
    var description: String = ""
    /// One request by number — the backend's `id` facet (also how the detail is fetched).
    var id: String?
    var archive: Bool? = false
    var status: String?
    var reqOwner: String?
    var requestType: String?
    var severity: String?
    var assignee: String?
    /// Scopes the list to one project's change requests (Project Detail's embedded list).
    /// Same param projectDetails.js sends.
    var projectId: String?
    /// Caps each response to a size trm-gw's gateway timeout can reliably complete within —
    /// per-row enrichment in trm-backend-go (severity/type/project/timeline, up to 7 extra DB
    /// round trips per change request) made an unbounded fetch a real truncation risk
    /// (bluefunda/trm#139). Requires trm-gw >= v9.3.3 (bluefunda/trm-gw#66), which allow-lists
    /// `limit` on both change-request routes — older deployments silently drop it. Used
    /// as the page size, with `offset`, for List view's load-more — the web's
    /// CHANGE_REQUEST_PAGE_SIZE.
    var limit: Int? = 50
    var offset: Int?
    /// Only requests whose linked pull requests are all merged; an older backend ignores it.
    var merged: Bool?

    var queryItems: [URLQueryItem] {
        var items: [URLQueryItem] = []
        if !description.isEmpty { items.append(URLQueryItem(name: "description", value: description)) }
        if let id, !id.isEmpty { items.append(URLQueryItem(name: "id", value: id)) }
        if let archive { items.append(URLQueryItem(name: "archive", value: archive ? "true" : "false")) }
        if let status, !status.isEmpty { items.append(URLQueryItem(name: "status", value: status)) }
        if let reqOwner, !reqOwner.isEmpty { items.append(URLQueryItem(name: "reqOwner", value: reqOwner)) }
        if let requestType, !requestType.isEmpty { items.append(URLQueryItem(name: "requestType", value: requestType)) }
        if let severity, !severity.isEmpty { items.append(URLQueryItem(name: "severity", value: severity)) }
        if let assignee, !assignee.isEmpty { items.append(URLQueryItem(name: "user", value: assignee)) }
        if let projectId, !projectId.isEmpty { items.append(URLQueryItem(name: "projectId", value: projectId)) }
        if let limit, limit > 0 { items.append(URLQueryItem(name: "limit", value: String(limit))) }
        if let offset, offset > 0 { items.append(URLQueryItem(name: "offset", value: String(offset))) }
        if merged == true { items.append(URLQueryItem(name: "merged", value: "true")) }
        return items
    }
}

struct ChangeRequestService: ChangeRequestServicing {
    let client: RequestsAPIClient
    let projectService: ProjectServicing

    /// trm's web app's GO_URL (the same prefix create/update use); the tenant comes from the token.
    private static let path = "/rest/trm/v1/change-request"

    func listChangeRequests(filter: ChangeRequestFilter) async throws -> [ChangeRequest] {
        let response: ChangeRequestListResponse = try await client.get(
            Self.path,
            queryItems: filter.queryItems
        )
        return Self.resolveNames(in: response, projects: [])
    }

    func changeRequest(id: String) async throws -> ChangeRequest {
        let response: ChangeRequestListResponse = try await client.get(
            Self.path,
            queryItems: [URLQueryItem(name: "id", value: id)]
        )
        let projects = (try? await projectService.listProjects(forceRefresh: false)) ?? []
        guard let match = Self.resolveNames(in: response, projects: projects).first else {
            throw RequestsAPIError.serverError(404, "Change request \(id) not found")
        }
        return match
    }

    /// POST /rest/trm/v1/change-request/create — confirmed against trm's own
    /// createUpdateChangeRequestForm.js / changeReqApis.js. The response is the flat created
    /// object (see CreatedChangeRequestResponse's doc comment); re-fetching by id gets the
    /// fully name-resolved version the rest of the app expects.
    func create(_ payload: NewChangeRequestPayload) async throws -> ChangeRequest {
        let response: CreatedChangeRequestResponse = try await client.post(
            "/rest/trm/v1/change-request/create",
            body: payload
        )
        guard let id = response.id else {
            throw RequestsAPIError.serverError(200, response.errorMessage ?? "The request couldn't be created.")
        }
        return try await changeRequest(id: String(id))
    }

    /// PUT /rest/trm/v1/change-request — confirmed against trm's own updateChangeReq /
    /// changeRequestPut.go. Response shape isn't confirmed (no OpenAPI spec, matches the
    /// existing posture for comments' create call), so this discards the body and relies on
    /// the caller re-fetching afterward to pick up the new server-computed timeline entry.
    func update(_ payload: ChangeRequestUpdatePayload) async throws {
        try await client.putDiscardingResponse("/rest/trm/v1/change-request", body: payload)
    }

    /// PUT /rest/trm/v1/change-request-delete `{id, updatedBy}` — trm's deleteChangeRequest
    /// (changeReqApis.js), trm-backend-go putCrDelete.
    func delete(id: String, updatedBy: String) async throws {
        guard let numericId = Int(id) else { throw RequestsAPIError.invalidURL }
        try await client.putDiscardingResponse(
            "/rest/trm/v1/change-request-delete",
            body: ChangeRequestDeletePayload(id: numericId, updatedBy: updatedBy)
        )
    }

    /// `requestedBy` (and `assignedTo`) is a user id and `projectId` is a project id; display data for both
    /// live in sibling data — a top-level `userProfile` dict on this same response (name +
    /// avatar), and, for `projectId`, a wholly separate `/rest/trm/v1/projects` fetch — not on
    /// the item itself. Resolved here after decoding rather than inside ChangeRequest's own
    /// Decodable init, which has no visibility into either.
    static func resolveNames(in response: ChangeRequestListResponse, projects: [RQProject]) -> [ChangeRequest] {
        let projectNames = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0.name) })
        return response.combinedResponse.map { cr in
            var cr = cr
            if let userId = cr.requestedByUserId, let profile = response.userProfile?[userId] {
                cr.createdByName = profile.name
                cr.createdByAvatarURL = profile.profileImage
            }
            if let userId = cr.assignedToUserId, let profile = response.userProfile?[userId] {
                cr.assignedToName = profile.name
                cr.assignedToAvatarURL = profile.profileImage
            }
            if let projectId = cr.projectId, let name = projectNames[projectId] {
                cr.projectName = name
            }
            return cr
        }
    }
}

// MARK: - Stage Flow and Approval Workflow

protocol ChangeRequestWorkflowServicing {
    /// Moves the request to `payload`'s stage — the web's stageUpdateFunc.
    func moveStage(_ payload: StageUpdatePayload) async throws
    /// The approval workflow view. A tenant without enforcement answers `enforced: false`.
    func workflow(changeRequestId: String) async throws -> RQWorkflow
    func decide(changeRequestId: String, order: Int, _ payload: WorkflowDecisionPayload) async throws
}

struct ChangeRequestWorkflowService: ChangeRequestWorkflowServicing {
    let client: RequestsAPIClient

    /// PUT /rest/trm/v1/stage (trm-backend-go stagePut.go). It answers 200 with
    /// `status: "error"` when the move fails, and 409 workflow_enforced when enforcement
    /// is on.
    func moveStage(_ payload: StageUpdatePayload) async throws {
        let response: StageUpdateResponse = try await client.put("/rest/trm/v1/stage", body: payload)
        if response.status == "error" {
            throw RequestsAPIError.serverError(200, response.message ?? "The stage couldn't be updated.")
        }
    }

    /// GET /change-requests/{id}/workflow (trm-bff → trm-backend-go workflowApprovals.go).
    func workflow(changeRequestId: String) async throws -> RQWorkflow {
        try await client.get("/change-requests/\(Self.escaped(changeRequestId))/workflow")
    }

    /// POST /change-requests/{id}/steps/{order}/decisions.
    func decide(changeRequestId: String, order: Int, _ payload: WorkflowDecisionPayload) async throws {
        try await client.postDiscardingResponse(
            "/change-requests/\(Self.escaped(changeRequestId))/steps/\(order)/decisions", body: payload)
    }

    private static func escaped(_ id: String) -> String {
        id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
    }
}

// MARK: - Assignee and share link

/// An edit to a request's assignee: someone, or nobody (`"assignedTo": null`).
enum AssigneeChange: Equatable {
    case assign(String)
    case unassign

    /// The change from `original` to `new`, or nil when they're the same.
    static func from(_ original: String?, to new: String?) -> AssigneeChange? {
        guard new != original else { return nil }
        return new.map { .assign($0) } ?? .unassign
    }
}

extension ChangeRequest {
    /// The request's page on the web, for Share:
    /// `https://ai.bluefunda.com/<realm>/requests/requests/<id>`. nil without a realm or id.
    static func webURL(id: String, realm: String, base: String = AppConfig.webBaseURL) -> URL? {
        let realm = realm.trimmingCharacters(in: .whitespaces)
        let segment = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
        guard !realm.isEmpty, !id.isEmpty,
              let realmSegment = realm.addingPercentEncoding(withAllowedCharacters: segment),
              let idSegment = id.addingPercentEncoding(withAllowedCharacters: segment)
        else { return nil }
        return URL(string: "\(base)/\(realmSegment)/requests/requests/\(idSegment)")
    }
}
