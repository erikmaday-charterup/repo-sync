import Foundation

typealias HTTPTransport = (URLRequest) async throws -> (Data, HTTPURLResponse)

enum HTTPTransports {
    static let urlSession: HTTPTransport = { request in
        let (data, response) = try await URLSession.shared.data(for: request, delegate: RedirectPolicy.shared)
        guard let http = response as? HTTPURLResponse else { throw GitHubError.malformed }
        return (data, http)
    }
}

// Release downloads redirect to signed storage URLs, which reject a request that still carries the GitHub token.
final class RedirectPolicy: NSObject, URLSessionTaskDelegate {
    static let shared = RedirectPolicy()
    private static let authorizationHeader = "Authorization"

    static func request(_ redirect: URLRequest, redirectedFrom original: URL?) -> URLRequest {
        let fromHost = original?.host?.lowercased()
        guard fromHost == nil || fromHost != redirect.url?.host?.lowercased() else { return redirect }
        var stripped = redirect
        stripped.setValue(nil, forHTTPHeaderField: authorizationHeader)
        return stripped
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(Self.request(request, redirectedFrom: task.originalRequest?.url))
    }
}

struct GitHubUser: Equatable {
    let login: String
}

struct GitHubRepo: Codable, Hashable {
    let name: String
    let cloneURL: URL
    let sizeKB: Int
    let archived: Bool
    let owner: String
}

struct PullRequestRef: Codable, Equatable {
    enum State: String, Codable { case open, merged, closed }

    let number: Int
    let headSHA: String
    let state: State
    // The branch it merges into.
    let base: String
}

struct Release: Equatable {
    let tag: String
    let htmlURL: URL
    let zipAssetID: Int?
}

enum GitHubError: Error, Equatable {
    case unauthorized
    case notFound
    // A 403 for an org whose single sign-on hasn't approved gh's token; the URL approves it.
    case ssoRequired(approvalURL: URL?)
    // A 403 or 429 that asks for fewer requests.
    case rateLimited(Int)
    case http(Int)
    case malformed
}

// Reads GitHub's `X-GitHub-SSO` header, whose shapes are documented but were never captured from a real org.
enum SingleSignOn {
    static let header = "X-GitHub-SSO"
    private static let urlMarker = "url="
    private static let organizationsMarker = "organizations="
    private static let approvalScheme = "https"

    static func approvalURL(in value: String) -> URL? {
        guard let marker = value.range(of: urlMarker, options: .caseInsensitive) else { return nil }
        let text = value[marker.upperBound...].prefix { !$0.isWhitespace && $0 != ";" && $0 != "," }
        guard let url = URL(string: String(text)), url.scheme?.lowercased() == approvalScheme, url.host != nil else { return nil }
        return url
    }

    static func hiddenOrganizationIDs(in value: String?) -> [Int] {
        guard let value, let marker = value.range(of: organizationsMarker, options: .caseInsensitive) else { return [] }
        return value[marker.upperBound...].prefix { $0 != ";" }
            .split(separator: ",")
            .compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
    }
}

// GitHub answers 403 or 429 for too many requests, and says so in a header or, for its secondary limits, sometimes only in the message.
enum RateLimit {
    static let remainingHeader = "X-RateLimit-Remaining"
    static let noneRemaining = "0"
    static let retryHeader = "Retry-After"
    private static let messageMarker = "rate limit"

    static func isMarked(_ response: HTTPURLResponse, body: Data) -> Bool {
        response.value(forHTTPHeaderField: remainingHeader) == noneRemaining || response.value(forHTTPHeaderField: retryHeader) != nil
            || String(decoding: body, as: UTF8.self).localizedCaseInsensitiveContains(messageMarker)
    }
}

struct GitHubClient {
    private static let apiBase = "https://api.github.com"
    private static let apiVersion = "2022-11-28"
    private static let reposPageSize = 100
    private static let membershipsPageSize = 100
    private static let pullsPageSize = 100
    private static let zipSuffix = ".zip"
    private static let headQueryAllowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~:/")

    private let token: String?
    private let transport: HTTPTransport

    init(token: String?, transport: @escaping HTTPTransport = HTTPTransports.urlSession) {
        self.token = token
        self.transport = transport
    }

    func user() async throws -> GitHubUser {
        let (data, _) = try await send(apiRequest(path: "/user"))
        let wire: LoginWire = try Self.decode(data)
        return GitHubUser(login: wire.login)
    }

    // Orgs that enforce single sign-on against this token are left out of the listing and only named by id.
    // `complete` is false when a next-page link repeats a page or leaves GitHub's API, so the listing stopped early.
    func organizations() async throws -> (logins: [String], ssoHiddenIDs: [Int], complete: Bool) {
        var logins: [String] = []
        var hidden: [Int] = []
        var request = try apiRequest(path: "/user/memberships/orgs?state=active&per_page=\(Self.membershipsPageSize)")
        var seen: Set<URL> = []
        while true {
            if let url = request.url { seen.insert(url) }
            let (data, response) = try await send(request)
            let memberships: [MembershipWire] = try Self.decode(data)
            logins += memberships.map(\.organization.login)
            let ids = SingleSignOn.hiddenOrganizationIDs(in: response.value(forHTTPHeaderField: SingleSignOn.header))
            hidden += ids.filter { !hidden.contains($0) }
            guard let next = Self.nextPageURL(in: response) else { return (logins, hidden, true) }
            guard !seen.contains(next), next.host == URL(string: Self.apiBase)?.host else { return (logins, hidden, false) }
            request = apiRequest(url: next)
        }
    }

    func organization(id: Int) async throws -> String {
        let (data, _) = try await send(apiRequest(path: "/organizations/\(id)"))
        let wire: LoginWire = try Self.decode(data)
        return wire.login
    }

    // A hidden org that can't be named is left out and counted, since the listing is then missing an org you're in.
    func organizationsNamingHidden() async throws -> Memberships {
        let memberships = try await organizations()
        var hidden: [String] = []
        var unnamed = memberships.complete ? 0 : 1
        for id in memberships.ssoHiddenIDs {
            guard let login = try? await organization(id: id) else {
                unnamed += 1
                continue
            }
            let known = (memberships.logins + hidden).contains { $0.caseInsensitiveCompare(login) == .orderedSame }
            if !known { hidden.append(login) }
        }
        return Memberships(logins: memberships.logins, ssoHidden: hidden, unnamedHidden: unnamed)
    }

    func repos(org: String) async throws -> [GitHubRepo] {
        var repos: [GitHubRepo] = []
        var next: URL? = URL(string: "\(Self.apiBase)/orgs/\(org)/repos?per_page=\(Self.reposPageSize)&type=all")
        while let url = next {
            let (data, response) = try await send(apiRequest(url: url))
            let page: [RepoWire] = try Self.decode(data)
            repos += page.map(\.repo)
            next = Self.nextPageURL(in: response)
        }
        return repos
    }

    // GitHub answers 404 for an owner that isn't an organization, like a user account.
    func isOrganization(_ owner: String) async throws -> Bool {
        do {
            _ = try await send(apiRequest(path: "/orgs/\(owner)/repos?per_page=1"))
            return true
        } catch GitHubError.notFound {
            return false
        }
    }

    func fullName(owner: String, name: String) async throws -> String {
        let (data, _) = try await send(apiRequest(path: "/repos/\(owner)/\(name)"))
        let wire: RepoNameWire = try Self.decode(data)
        return wire.fullName
    }

    func latestRelease(owner: String, repo: String) async throws -> Release {
        let (data, _) = try await send(apiRequest(path: "/repos/\(owner)/\(repo)/releases/latest"))
        let wire: ReleaseWire = try Self.decode(data)
        let zip = wire.assets.first { $0.name.hasSuffix(Self.zipSuffix) }
        return Release(tag: wire.tagName, htmlURL: wire.htmlURL, zipAssetID: zip?.id)
    }

    func downloadAsset(owner: String, repo: String, id: Int, to destination: URL) async throws {
        var request = try apiRequest(path: "/repos/\(owner)/\(repo)/releases/assets/\(id)")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        let (data, _) = try await send(request)
        try data.write(to: destination, options: .atomic)
    }

    // GitHub reads a raw `+` in a query as a space, so only characters a branch name can keep unchanged go through as they are.
    func pullRequests(owner: String, repo: String, head branch: String) async throws -> [PullRequestRef] {
        guard let head = "\(owner):\(branch)".addingPercentEncoding(withAllowedCharacters: Self.headQueryAllowed) else { throw GitHubError.malformed }
        let query = "state=all&head=\(head)&per_page=\(Self.pullsPageSize)"
        let (data, _) = try await send(apiRequest(path: "/repos/\(owner)/\(repo)/pulls?\(query)"))
        let pulls: [PullRequestWire] = try Self.decode(data)
        return pulls.map(\.ref)
    }

    private func apiRequest(path: String) throws -> URLRequest {
        guard let url = URL(string: Self.apiBase + path) else { throw GitHubError.malformed }
        return apiRequest(url: url)
    }

    private func apiRequest(url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue(Self.apiVersion, forHTTPHeaderField: "X-GitHub-Api-Version")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return request
    }

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await transport(request)
        return try Self.checked(data, response)
    }

    private static func checked(_ data: Data, _ response: HTTPURLResponse) throws -> (Data, HTTPURLResponse) {
        switch response.statusCode {
        case 200..<300: return (data, response)
        case 401: throw GitHubError.unauthorized
        case 403, 429:
            if let sso = response.value(forHTTPHeaderField: SingleSignOn.header) {
                throw GitHubError.ssoRequired(approvalURL: SingleSignOn.approvalURL(in: sso))
            }
            throw RateLimit.isMarked(response, body: data) ? GitHubError.rateLimited(response.statusCode) : GitHubError.http(response.statusCode)
        case 404: throw GitHubError.notFound
        default: throw GitHubError.http(response.statusCode)
        }
    }

    private static func decode<T: Decodable>(_ data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw GitHubError.malformed
        }
    }

    private static func nextPageURL(in response: HTTPURLResponse) -> URL? {
        guard let link = response.value(forHTTPHeaderField: "Link") else { return nil }
        for part in link.split(separator: ",") {
            let pieces = part.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            guard pieces.count >= 2, pieces.dropFirst().contains("rel=\"next\""),
                  let target = pieces.first, target.hasPrefix("<"), target.hasSuffix(">") else { continue }
            return URL(string: String(target.dropFirst().dropLast()))
        }
        return nil
    }
}

extension GitHubClient {
    private static let maxSearchPages = 10
    private static let jsonContentType = "application/json"

    func watchedPulls(me: String, owners: Set<String>) async throws -> PullRead {
        var pulls: [WatchedPull] = []
        var login = me
        var cost: Int?
        var searched = PullQuery.aliases
        var cursors: [String: String] = [:]
        for page in 0..<Self.maxSearchPages {
            let body = try PullQuery.body(query: PullQuery.searchQuery(cursors: cursors), variables: [PullQuery.meVariable: me])
            let read = try PullQuery.decode(try await graphQL(body), owners: owners)
            if page == 0 { (login, cost) = (read.read.login, read.read.cost) }
            let asked = page == 0 ? PullQuery.aliases : Set(cursors.keys)
            searched.subtract(asked.subtracting(read.read.searched))
            pulls = PullQuery.combine(pulls, read.read.pulls)
            cursors = read.nextCursors
            if cursors.isEmpty { break }
        }
        return PullRead(login: login, pulls: pulls, searched: searched, cost: cost)
    }

    func pullOutcomes(ids: [String]) async throws -> [PullOutcome] {
        var outcomes: [PullOutcome] = []
        var start = 0
        while start < ids.count {
            let batch = Array(ids[start..<min(start + PullQuery.outcomeBatchSize, ids.count)])
            let body = try PullQuery.body(query: PullQuery.outcomesQuery, variables: [PullQuery.idsVariable: batch])
            outcomes += try PullQuery.decodeOutcomes(try await graphQL(body))
            start += batch.count
        }
        return outcomes
    }

    private func graphQL(_ body: Data) async throws -> Data {
        guard let url = URL(string: PullQuery.endpoint) else { throw GitHubError.malformed }
        var request = apiRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(Self.jsonContentType, forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        let (data, response) = try await transport(request)
        let limited = response.statusCode == 403 || response.statusCode == 429
        if limited, response.value(forHTTPHeaderField: SingleSignOn.header) == nil, RateLimit.isMarked(response, body: data) {
            let retry = response.value(forHTTPHeaderField: RateLimit.retryHeader).flatMap { TimeInterval($0) }
            throw PullWatchError.rateLimited(retryAfter: retry)
        }
        return try Self.checked(data, response).0
    }
}

private struct LoginWire: Decodable {
    let login: String
}

private struct MembershipWire: Decodable {
    struct Organization: Decodable {
        let login: String
    }

    let organization: Organization
}

private struct RepoWire: Decodable {
    struct Owner: Decodable {
        let login: String
    }

    let name: String
    let cloneURL: URL
    let size: Int
    let archived: Bool
    let owner: Owner

    enum CodingKeys: String, CodingKey {
        case name
        case cloneURL = "clone_url"
        case size
        case archived
        case owner
    }

    var repo: GitHubRepo {
        GitHubRepo(name: name, cloneURL: cloneURL, sizeKB: size, archived: archived, owner: owner.login)
    }
}

private struct RepoNameWire: Decodable {
    let fullName: String

    enum CodingKeys: String, CodingKey {
        case fullName = "full_name"
    }
}

private struct ReleaseWire: Decodable {
    struct Asset: Decodable {
        let id: Int
        let name: String
    }

    let tagName: String
    let htmlURL: URL
    let assets: [Asset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case htmlURL = "html_url"
        case assets
    }
}

private struct PullRequestWire: Decodable {
    struct Head: Decodable {
        let sha: String
    }

    struct Base: Decodable {
        let ref: String
    }

    private static let openState = "open"

    let number: Int
    let state: String
    let mergedAt: String?
    let head: Head
    let base: Base

    enum CodingKeys: String, CodingKey {
        case number, state, head, base
        case mergedAt = "merged_at"
    }

    var ref: PullRequestRef {
        let resolved: PullRequestRef.State = mergedAt != nil ? .merged : (state == Self.openState ? .open : .closed)
        return PullRequestRef(number: number, headSHA: head.sha, state: resolved, base: base.ref)
    }
}
