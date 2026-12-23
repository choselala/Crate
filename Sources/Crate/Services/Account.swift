import AdonisKit
import Foundation
import Observation
import WebKit

/// The archive.org account: signing in, and borrowing / returning lending-library books.
///
/// Signing in happens on archive.org's own login page shown inside Crate, so Crate never sees or stores a password.
/// The session lives in Crate's persistent web data (cookies), which survives quitting, restarts and updates.
/// Loans use archive.org's lending service with that same session.
@MainActor @Observable
final class Account {
    static let shared = Account()

    struct Loan: Codable, Identifiable, Hashable {
        var id: String          // identifier
        var title: String
        var long: Bool          // 14-day loan; otherwise a 1-hour loan that renews while reading
        var started: Date
        var expires: Date? { long ? started.addingTimeInterval(14 * 86_400) : nil }
        var summary: String {
            if let e = expires { return "Borrowed until " + e.formatted(.dateTime.month(.abbreviated).day()) }
            return "1-hour loan · renews while you read"
        }
    }

    struct Availability: Sendable {
        var canBrowse = false       // 1-hour loan available now
        var canBorrow = false       // 14-day loan available now
        var userHasLoan = false
        var waitlist = 0
        var raw = ""
    }

    private(set) var screenName: String?
    private(set) var loans: [Loan] = []
    var isSignedIn: Bool { screenName != nil }

    private let loansFile: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Crate", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("loans.json")
    }()

    private init() {
        if let d = try? Data(contentsOf: loansFile), let l = try? JSONDecoder().decode([Loan].self, from: d) {
            loans = l.filter { $0.expires.map { $0 > Date() } ?? true }
        }
        Task { await refresh() }
    }

    // MARK: Session

    /// Reads the archive.org session from Crate's web data. Cheap; called after sign-in pages load.
    func refresh() async {
        let cookies = await Self.archiveCookies()
        if let user = cookies.first(where: { $0.name == "logged-in-user" })?.value,
           cookies.contains(where: { $0.name == "logged-in-sig" }) {
            screenName = user.removingPercentEncoding ?? user
        } else {
            screenName = nil
        }
    }

    func signOut() async {
        let store = WKWebsiteDataStore.default()
        let records = await store.dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes())
        let archive = records.filter { $0.displayName.contains("archive.org") }
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: archive)
        screenName = nil
        UsageJournal.shared.log("sign_out")
    }

    static func archiveCookies() async -> [HTTPCookie] {
        await withCheckedContinuation { cont in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { all in
                cont.resume(returning: all.filter { $0.domain.hasSuffix("archive.org") })
            }
        }
    }

    // MARK: Lending

    func loan(_ id: String) -> Loan? { loans.first { $0.id == id } }

    func availability(_ id: String) async -> Availability {
        var a = Availability()
        guard let json = try? await lending(["action": "availability", "identifier": id], post: false) else { return a }
        a.canBrowse = json.find("available_to_browse")?.truthy ?? false
        a.canBorrow = json.find("available_to_borrow")?.truthy ?? false
        a.userHasLoan = (json.find("user_has_browsed")?.truthy ?? false) || (json.find("user_has_borrowed")?.truthy ?? false)
            || (json.find("user_loan_record")?.object?.isEmpty == false)
        a.waitlist = json.find("users_on_waitlist")?.int ?? 0
        a.raw = String(describing: json).prefix(2000).description
        DebugLog.shared.record("loan-availability", json)
        if a.userHasLoan, loan(id) == nil { remember(Loan(id: id, title: id, long: json.find("user_has_borrowed")?.truthy ?? false, started: Date())) }
        if !a.userHasLoan, let l = loan(id), !l.long { forget(id) }      // an expired 1-hour loan
        return a
    }

    /// Starts a loan. `long` = 14 days; otherwise a renewable 1-hour loan.
    func borrow(_ id: String, title: String, long: Bool) async throws {
        let json = try await lending(["action": long ? "borrow_book" : "browse_book", "identifier": id], post: true)
        DebugLog.shared.record("loan-borrow", json)
        if let err = json["error"]?.text ?? (json["success"]?.truthy == false ? json["message"]?.text ?? "archive.org refused the loan" : nil) {
            throw Net.NetError.http(0, err)
        }
        remember(Loan(id: id, title: title, long: long, started: Date()))
        UsageJournal.shared.log("borrow", ["id": id, "long": long])
    }

    func giveBack(_ id: String) async throws {
        let json = try await lending(["action": "return_loan", "identifier": id], post: true)
        DebugLog.shared.record("loan-return", json)
        if let err = json["error"]?.text { throw Net.NetError.http(0, err) }
        forget(id)
        UsageJournal.shared.log("return", ["id": id])
    }

    private func remember(_ l: Loan) {
        loans.removeAll { $0.id == l.id }
        loans.insert(l, at: 0)
        save()
    }

    private func forget(_ id: String) {
        loans.removeAll { $0.id == id }
        save()
    }

    private func save() {
        if let d = try? JSONEncoder().encode(loans) { try? d.write(to: loansFile, options: .atomic) }
    }

    /// Calls archive.org's lending service with the signed-in session.
    private func lending(_ params: [String: String], post: Bool) async throws -> JSONValue {
        let cookies = await Self.archiveCookies()
        guard cookies.contains(where: { $0.name == "logged-in-sig" }) else { throw Net.NetError.http(401, "Sign in to archive.org first") }
        var c = URLComponents(string: "https://archive.org/services/loans/loan/")!
        let items = params.map { URLQueryItem(name: $0.key, value: $0.value) }
        var req: URLRequest
        if post {
            req = URLRequest(url: c.url!)
            req.httpMethod = "POST"
            var body = URLComponents(); body.queryItems = items
            req.httpBody = body.percentEncodedQuery?.data(using: .utf8)
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        } else {
            c.queryItems = items
            req = URLRequest(url: c.url!)
        }
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("https://archive.org", forHTTPHeaderField: "Origin")
        req.setValue("https://archive.org/details/\(params["identifier"] ?? "")", forHTTPHeaderField: "Referer")
        for (k, v) in HTTPCookie.requestHeaderFields(with: cookies) { req.setValue(v, forHTTPHeaderField: k) }
        req.httpShouldHandleCookies = false
        return try await Net.shared.json(req)
    }
}

extension JSONValue {
    /// true / "true" / 1 all count as yes.
    var truthy: Bool? {
        switch self {
        case .bool(let b): return b
        case .number(let n): return n != 0
        case .string(let s): return ["true", "1", "yes"].contains(s.lowercased())
        default: return nil
        }
    }

    /// The first value under `key` anywhere in this tree (the lending service's shape varies).
    func find(_ key: String) -> JSONValue? {
        switch self {
        case .object(let o):
            if let v = o[key] { return v }
            for v in o.values { if let f = v.find(key) { return f } }
            return nil
        case .array(let a):
            for v in a { if let f = v.find(key) { return f } }
            return nil
        default: return nil
        }
    }
}
