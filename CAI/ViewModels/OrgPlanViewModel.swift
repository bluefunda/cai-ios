import Foundation

// MARK: - Plan and members
// An organization admin's seats and members, as the web's /org-plan page
// (orgAdmin/OrgPlanPage.js, orgPlanMath.js). cai-bff takes the organization from the token
// and answers 403 to anyone who may not manage it. Billing stays on the web: no prices, no
// billing portal and no seat purchase here.

/// GET /org/plan (and the answer to adding or removing a member).
struct OrgPlan: Decodable, Equatable {
    var orgId: String?
    var name: String?
    var plan: String?
    var seats: Int
    var adminEmail: String?
    var status: String?
    var startDate: String?
    var expiryDate: String?
    var swapsLeft: Int?
    /// Listed members; the admin is a member whether listed or not.
    var listedMembers: [String]

    init(orgId: String? = nil, name: String? = nil, plan: String? = "org", seats: Int, adminEmail: String? = nil,
         status: String? = nil, startDate: String? = nil, expiryDate: String? = nil, swapsLeft: Int? = nil,
         listedMembers: [String] = []) {
        self.orgId = orgId
        self.name = name
        self.plan = plan
        self.seats = seats
        self.adminEmail = adminEmail
        self.status = status
        self.startDate = startDate
        self.expiryDate = expiryDate
        self.swapsLeft = swapsLeft
        self.listedMembers = listedMembers
    }

    private enum CodingKeys: String, CodingKey {
        case orgId = "org_id", name, plan, seats, adminEmail = "admin_email", status
        case startDate = "start_date", expiryDate = "expiry_date", swapsLeft = "swaps_left", members
    }

    private struct Member: Decodable {
        let email: String?
        init(from decoder: Decoder) throws {
            if let text = try? decoder.singleValueContainer().decode(String.self) {
                email = text
            } else {
                struct Keyed: Decodable { let email: String? }
                email = (try? Keyed(from: decoder))?.email
            }
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func string(_ key: CodingKeys) -> String? {
            if let text = (try? c.decodeIfPresent(String.self, forKey: key)) ?? nil { return text }
            return ((try? c.decodeIfPresent(Int.self, forKey: key)) ?? nil).map(String.init)
        }
        orgId = string(.orgId)
        name = string(.name)
        plan = string(.plan)
        seats = ((try? c.decodeIfPresent(Int.self, forKey: .seats)) ?? nil)
            ?? string(.seats).flatMap { Int($0) } ?? 0
        adminEmail = string(.adminEmail)
        status = string(.status)
        startDate = string(.startDate)
        expiryDate = string(.expiryDate)
        swapsLeft = (try? c.decodeIfPresent(Int.self, forKey: .swapsLeft)) ?? nil
        listedMembers = ((try? c.decodeIfPresent([Member].self, forKey: .members)) ?? nil)?
            .compactMap(\.email).filter { !$0.isEmpty } ?? []
    }

    var admin: String { (adminEmail ?? "").trimmingCharacters(in: .whitespaces).lowercased() }

    func isAdmin(_ email: String) -> Bool { !admin.isEmpty && email.lowercased() == admin }

    /// Every member, the admin first (they are a member automatically, listed or not).
    var memberEmails: [String] {
        guard !admin.isEmpty else { return listedMembers }
        let rest = listedMembers.filter { $0.lowercased() != admin }
        return [listedMembers.first { $0.lowercased() == admin } ?? admin] + rest
    }

    var seatsAvailable: Int { max(0, seats - memberEmails.count) }
    var isFull: Bool { memberEmails.count >= seats }

    /// "3 of 5 seats used".
    var seatsUsedText: String { "\(memberEmails.count) of \(seats) \(seats == 1 ? "seat" : "seats") used" }

    /// "5 (2 available)".
    var seatsLabel: String { "\(seats) (\(seatsAvailable) available)" }

    var planTitle: String {
        guard let plan, !plan.isEmpty, plan.lowercased() != "org" else { return "Organization" }
        return plan
    }

    /// "Dec 31, 2026" (UTC), "-" when unset, or the text as sent when it isn't a date.
    static func formatDate(_ value: String?) -> String {
        guard let value, !value.isEmpty else { return "-" }
        let date = Date.fromISO8601(value) ?? {
            let day = DateFormatter()
            day.locale = Locale(identifier: "en_US_POSIX")
            day.timeZone = TimeZone(identifier: "UTC")
            day.dateFormat = "yyyy-MM-dd"
            return day.date(from: String(value.prefix(10)))
        }()
        guard let date else { return value }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "MMM d, yyyy"
        return formatter.string(from: date)
    }
}

enum OrgMemberEmail {
    /// Why an email can't be added, in plain words with an example; nil when it can.
    static func problem(_ value: String, existing: [String]) -> String? {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let example = "Use one email like name@company.com."
        if text.isEmpty { return "Enter the email address, like name@company.com" }
        if !isEmail(text) {
            if text.contains(",") || text.contains(";") { return "Remove the comma or semicolon. \(example)" }
            if text.contains(where: \.isWhitespace) { return "Remove the spaces. \(example)" }
            if !text.contains("@") { return "Missing the @. \(example)" }
            return "Not a valid email. \(example) Only letters, numbers and . _ - + are expected."
        }
        if existing.contains(where: { $0.lowercased() == text }) { return "That person is already a member" }
        return nil
    }

    static func isEmail(_ value: String) -> Bool {
        value.range(of: #"^[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}$"#, options: .regularExpression) != nil
    }
}

protocol OrgPlanServicing {
    func plan() async throws -> OrgPlan
    func addMember(_ email: String) async throws -> OrgPlan
    func removeMember(_ email: String) async throws -> OrgPlan
}

extension BFFAPIService: OrgPlanServicing {}

@MainActor
final class OrgPlanViewModel: ObservableObject {
    enum Role: String, CaseIterable, Identifiable {
        case all = "All roles", admin = "Admin", member = "Member"
        var id: String { rawValue }
    }

    @Published private(set) var plan: OrgPlan?
    @Published private(set) var isLoading = false
    @Published private(set) var isBusy = false
    @Published var error: String?
    /// Only the organization admin may manage members.
    @Published private(set) var isForbidden = false
    /// The organization is still being created: asked again every 3 seconds for a minute.
    @Published private(set) var isSettingUp = false
    @Published private(set) var setupTimedOut = false
    @Published var query = ""
    @Published var role: Role = .all

    static let setupRetry: TimeInterval = 3
    static let setupTimeout: TimeInterval = 60

    private let service: OrgPlanServicing

    init(service: OrgPlanServicing) {
        self.service = service
    }

    var shownMembers: [String] {
        guard let plan else { return [] }
        let text = query.trimmingCharacters(in: .whitespaces).lowercased()
        return plan.memberEmails.filter { email in
            (text.isEmpty || email.lowercased().contains(text))
                && (role == .all || (role == .admin) == plan.isAdmin(email))
        }
    }

    /// Loads the plan. `waitForSetup` keeps asking while the organization is still being
    /// created (403/404), for up to a minute.
    func load(waitForSetup: Bool = false) async {
        isLoading = true
        error = nil
        isForbidden = false
        defer { isLoading = false }
        let deadline = Date().addingTimeInterval(Self.setupTimeout)
        while true {
            do {
                plan = try await service.plan()
                isSettingUp = false
                return
            } catch {
                let status = Self.status(of: error)
                if waitForSetup, status == 403 || status == 404 {
                    guard Date() < deadline else {
                        isSettingUp = false
                        setupTimedOut = true
                        return
                    }
                    isSettingUp = true
                    try? await Task.sleep(nanoseconds: UInt64(Self.setupRetry * 1_000_000_000))
                    if Task.isCancelled { return }
                    continue
                }
                isSettingUp = false
                if status == 403 {
                    isForbidden = true
                } else {
                    self.error = Self.message(for: error, action: "load the plan")
                }
                return
            }
        }
    }

    /// Adds a member; returns the error to show, or nil.
    func add(_ email: String) async -> String? {
        if let problem = OrgMemberEmail.problem(email, existing: plan?.memberEmails ?? []) { return problem }
        isBusy = true
        defer { isBusy = false }
        do {
            plan = try await service.addMember(email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
            return nil
        } catch {
            return Self.message(for: error, action: "add the member")
        }
    }

    func remove(_ email: String) async {
        guard plan?.isAdmin(email) == false else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            plan = try await service.removeMember(email)
            error = nil
        } catch {
            self.error = Self.message(for: error, action: "remove the member")
        }
    }

    static func status(of error: Error) -> Int? {
        switch error as? APIError {
        case .serverError(let code, _): return code
        case .unauthorized: return 401
        default: return nil
        }
    }

    /// The API's `{error}` (APIClient puts it in the message), else a plain sentence for the
    /// usual failures.
    static func message(for error: Error, action: String) -> String {
        guard case .serverError(let code, let body)? = error as? APIError else { return error.localizedDescription }
        let generic = body.isEmpty || body.hasPrefix("HTTP ") || body.hasPrefix("{") || body.hasPrefix("<")
        if !generic { return body }
        switch code {
        case 403: return "Your account is not an organization admin, or has no organization."
        case 409: return "All seats are used."
        case 429: return "The seat swap limit is reached. Try again later."
        default: return "Couldn't \(action) (server error \(code)). Try again."
        }
    }
}
