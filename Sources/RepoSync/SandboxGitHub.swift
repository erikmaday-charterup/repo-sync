import Foundation

// The sandbox's stand-in for GitHub: orgs and repos are the bare repos in <root>/origins/<org>/<name>.git, and git fetches from there.
enum SandboxGitHub {
    static let login = "sandbox-user"
    static let token = "sandbox-token"
    static let originsFolderName = "origins"
    static let archivedMarker = "repo-sync-archived"
    // In an org's folder, it leaves the org out of your memberships while its repos still list, like an org you've left.
    static let notMemberMarker = "repo-sync-not-member"
    // In an org's folder: listing its repos answers with a server error.
    static let listingDownMarker = "repo-sync-listing-down"
    // In the sandbox folder: the network is down, so the stand-in GitHub can't be reached.
    static let offlineMarker = "repo-sync-offline"
    // In the sandbox folder: the network is up, but the stand-in GitHub doesn't answer, like a blocked port or an outage.
    static let githubDownMarker = "repo-sync-github-down"
    // In the sandbox folder: the stand-in GitHub's API answers with a server error.
    static let githubErrorMarker = "repo-sync-github-error"
    // In the sandbox folder: lookups of single repos answer with a server error while listings still answer.
    static let lookupDownMarker = "repo-sync-lookup-down"
    // In the sandbox folder: pull request lookups time out, as when GitHub stops answering partway through a sync.
    static let pullsUnreachableMarker = "repo-sync-pulls-unreachable"
    // In an org's folder: pull request lookups need single sign-on approval.
    static let pullsNeedApprovalMarker = "repo-sync-pulls-need-approval"
    // In the sandbox folder: gh has no saved login.
    static let signedOutMarker = "repo-sync-signed-out"
    // In the sandbox folder: one file per pull request lookup the stand-in GitHub received, so lookups at once never overwrite each other.
    static let pullsRequestsFolderName = "repo-sync-pulls-requests"
    // In a bare repo: the pull requests the stand-in GitHub answers with, as GitHub's own array shape.
    static let pullsFileName = "repo-sync-pulls.json"
    // In the sandbox folder: GitHub's GraphQL answers, in GitHub's own shape; a missing file answers with nothing found.
    static let githubFolderName = "github"
    static let pullsAnswerName = "pulls.json"
    static let pullOutcomesAnswerName = "pull-outcomes.json"
    // In the sandbox folder: one file per GraphQL request the stand-in GitHub received, holding its query.
    static let graphQLRequestsFolderName = "repo-sync-graphql-requests"
    // In the sandbox folder: GraphQL requests of the kind it names wait, once recorded, until it's removed.
    static let graphQLHeldMarker = "repo-sync-graphql-held"
    static let heldSearch = "search"
    static let heldOutcomes = "outcomes"
    private static let heldPoll: UInt64 = 10_000_000
    static let offlineDetail = "Could not resolve host: github.com"
    static let downDetail = "ssh: connect to host github.com port 22: Connection timed out"
    private static let serverErrorStatus = 500
    private static let forbiddenStatus = 403
    static let singleSignOnAnswer = "sso"
    static let rateLimitAnswer = "rate-limited"
    private static let rateLimitSeparator: Character = " "
    private static let tooManyRequestsStatus = 429
    private static let singleSignOnHeader = "required; url=https://github.com/orgs/acme-web/sso"

    private static let githubPrefix = "https://github.com/"
    private static let githubURLPrefixes = [githubPrefix, "git@github.com:", "ssh://git@github.com/"]
    private static let apiHost = "api.github.com"
    private static let repoLookupPrefix = "/repos/"
    private static let graphQLPath = "/graphql"
    private static let dataKey = "data"
    private static let viewerKey = "viewer"
    private static let loginKey = "login"
    private static let nodesKey = "nodes"
    private static let pageInfoKey = "pageInfo"
    private static let hasNextPageKey = "hasNextPage"
    private static let endCursorKey = "endCursor"
    private static let headQueryName = "head"
    private static let headSeparator: Character = ":"
    private static let bareSuffix = ".git"
    private static let repoSizeKB = 128
    private static let sandboxIdentity = (name: "Sandbox", email: "sandbox@example.com")

    static func origins(in root: URL) -> URL {
        root.appendingPathComponent(originsFolderName, isDirectory: true)
    }

    // Every github.com URL resolves inside the sandbox, so nothing it runs can reach the real GitHub.
    // The person's own git config is ignored, since its insteadOf rules would win a tie and send URLs out over SSH.
    static func gitEnvironment(_ base: [String: String], root: URL) -> [String: String] {
        var environment = base
        environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
        environment["GIT_CONFIG_NOSYSTEM"] = "1"
        for key in ["GIT_AUTHOR_NAME", "GIT_COMMITTER_NAME"] { environment[key] = sandboxIdentity.name }
        for key in ["GIT_AUTHOR_EMAIL", "GIT_COMMITTER_EMAIL"] { environment[key] = sandboxIdentity.email }
        let key = "url.\(origins(in: root).path)/.insteadOf"
        environment["GIT_CONFIG_COUNT"] = String(githubURLPrefixes.count)
        for (index, prefix) in githubURLPrefixes.enumerated() {
            environment["GIT_CONFIG_KEY_\(index)"] = key
            environment["GIT_CONFIG_VALUE_\(index)"] = prefix
        }
        return environment
    }

    static func ghStatus(root: URL) -> GhStatus {
        GhStatus(
            runGh: { arguments in
                switch arguments.first {
                case "--version": return CommandResult(status: 0, stdout: "gh version sandbox\n", stderr: "", timedOut: false)
                case "auth" where !has(signedOutMarker, root: root):
                    return CommandResult(status: 0, stdout: token + "\n", stderr: "", timedOut: false)
                default: return CommandResult(status: 1, stdout: "", stderr: "Not available in the sandbox", timedOut: false)
                }
            },
            gitInstallation: GitInstall.installation,
            gitHasLogin: { true }
        )
    }

    static func isOffline(root: URL) -> Bool {
        has(offlineMarker, root: root)
    }

    private static func has(_ marker: String, root: URL) -> Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent(marker).path)
    }

    // A rate limit that says how many seconds to wait, answered as 429 with Retry-After.
    static func rateLimitAnswer(retryAfter seconds: Int) -> String {
        "\(rateLimitAnswer)\(rateLimitSeparator)\(seconds)"
    }

    // The marker holds the status to answer with, "sso" for single sign-on or "rate-limited"; empty answers 500.
    private static func errorAnswer(root: URL) -> (status: Int, headers: [String: String])? {
        guard let data = FileManager.default.contents(atPath: root.appendingPathComponent(githubErrorMarker).path) else { return nil }
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if text == singleSignOnAnswer { return (forbiddenStatus, [SingleSignOn.header: singleSignOnHeader]) }
        if text == rateLimitAnswer { return (forbiddenStatus, [RateLimit.remainingHeader: RateLimit.noneRemaining]) }
        let parts = text.split(separator: rateLimitSeparator).map(String.init)
        if parts.count == 2, parts[0] == rateLimitAnswer, let seconds = Int(parts[1]) {
            return (tooManyRequestsStatus, [RateLimit.retryHeader: String(seconds)])
        }
        return (Int(text) ?? serverErrorStatus, [:])
    }

    private static func isPullsLookup(_ url: URL) -> Bool {
        let parts = url.path.split(separator: "/")
        return parts.count == 4 && parts[0] == "repos" && parts[3] == "pulls"
    }

    private static func pullsNeedApproval(_ url: URL, root: URL) -> Bool {
        let org = String(url.path.split(separator: "/")[1])
        return FileManager.default.fileExists(atPath: origins(in: root).appendingPathComponent(org).appendingPathComponent(pullsNeedApprovalMarker).path)
    }

    private static func notePullsRequest(_ url: URL, root: URL) {
        let folder = root.appendingPathComponent(pullsRequestsFolderName)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: folder.appendingPathComponent(UUID().uuidString).path, contents: Data(url.absoluteString.utf8))
    }

    private static func noteGraphQLRequest(_ body: Data?, root: URL) {
        let folder = root.appendingPathComponent(graphQLRequestsFolderName)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: folder.appendingPathComponent(UUID().uuidString).path, contents: Data((graphQLQuery(body) ?? "").utf8))
    }

    private static func isHeld(_ body: Data?, root: URL) -> Bool {
        guard let data = FileManager.default.contents(atPath: root.appendingPathComponent(graphQLHeldMarker).path) else { return false }
        let kind = graphQLQuery(body) == PullQuery.outcomesQuery ? heldOutcomes : heldSearch
        return String(decoding: data, as: UTF8.self) == kind
    }

    static func graphQLQuery(_ body: Data?) -> String? {
        let object = body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        return object?[PullQuery.queryKey] as? String
    }

    private static func graphQLAnswer(_ body: Data?, root: URL) -> (status: Int, body: Data) {
        let asksOutcomes = graphQLQuery(body) == PullQuery.outcomesQuery
        let file = root.appendingPathComponent(githubFolderName).appendingPathComponent(asksOutcomes ? pullOutcomesAnswerName : pullsAnswerName)
        if let data = FileManager.default.contents(atPath: file.path) { return (200, data) }
        guard asksOutcomes else {
            let nothing: [String: Any] = [pageInfoKey: [hasNextPageKey: false, endCursorKey: NSNull()], nodesKey: [Any]()]
            let viewer: [String: Any] = [loginKey: login]
            return json([dataKey: [viewerKey: viewer, PullQuery.yoursAlias: nothing, PullQuery.askedAlias: nothing, PullQuery.reviewedAlias: nothing]])
        }
        return json([dataKey: [nodesKey: [Any]()]])
    }

    static func checkAccess(using repo: RepoRef, root: URL) async -> AccessState {
        if isOffline(root: root) { return .unreachable(detail: offlineDetail) }
        if has(githubDownMarker, root: root) { return .unreachable(detail: downDetail) }
        return await SyncEngine.checkAccess(using: repo)
    }

    static func transport(root: URL) -> HTTPTransport {
        { request in
            guard let url = request.url else { throw GitHubError.malformed }
            if isOffline(root: root) { throw URLError(.notConnectedToInternet) }
            if has(githubDownMarker, root: root) { throw URLError(.timedOut) }
            let isGraphQL = url.host == apiHost && url.path == graphQLPath
            if isGraphQL {
                noteGraphQLRequest(request.httpBody, root: root)
                while isHeld(request.httpBody, root: root) { try await Task.sleep(nanoseconds: heldPoll) }
            }
            if isPullsLookup(url) {
                notePullsRequest(url, root: root)
                if has(pullsUnreachableMarker, root: root) { throw URLError(.timedOut) }
                if pullsNeedApproval(url, root: root), let http = HTTPURLResponse(
                    url: url, statusCode: forbiddenStatus, httpVersion: nil, headerFields: [SingleSignOn.header: singleSignOnHeader]
                ) { return (Data("{}".utf8), http) }
            }
            if let answer = errorAnswer(root: root), let http = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: nil, headerFields: answer.headers) {
                return (Data("{}".utf8), http)
            }
            if has(lookupDownMarker, root: root), url.path.hasPrefix(repoLookupPrefix),
               let http = HTTPURLResponse(url: url, statusCode: serverErrorStatus, httpVersion: nil, headerFields: nil) {
                return (Data("{}".utf8), http)
            }
            let (status, body) = isGraphQL ? graphQLAnswer(request.httpBody, root: root) : response(for: url, root: root)
            guard let http = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil) else {
                throw GitHubError.malformed
            }
            return (body, http)
        }
    }

    static func response(for url: URL, root: URL) -> (status: Int, body: Data) {
        guard url.host == apiHost else { return notFound }
        let parts = url.path.split(separator: "/").map(String.init)
        switch parts.count {
        case 1 where parts[0] == "user":
            return json(["login": login])
        case 3 where parts == ["user", "memberships", "orgs"]:
            let all = orgs(in: root)
            let member = all.indices.filter { !isNotMember(all[$0], root: root) }
            return json(member.map { ["organization": ["login": all[$0], "id": organizationID(at: $0)]] })
        case 2 where parts[0] == "organizations":
            let all = orgs(in: root)
            guard let id = Int(parts[1]), let index = all.indices.first(where: { organizationID(at: $0) == id }) else { return notFound }
            return json(["login": all[index], "id": id])
        case 3 where parts[0] == "orgs" && parts[2] == "repos":
            guard orgs(in: root).contains(parts[1]) else { return notFound }
            let listingDown = origins(in: root).appendingPathComponent(parts[1]).appendingPathComponent(listingDownMarker)
            guard !FileManager.default.fileExists(atPath: listingDown.path) else { return (serverErrorStatus, Data("{}".utf8)) }
            return json(repos(org: parts[1], root: root))
        case 3 where parts[0] == "repos":
            guard let fullName = fullName(owner: parts[1], name: parts[2], root: root) else { return notFound }
            return json(["full_name": fullName])
        case 4 where parts[0] == "repos" && parts[3] == "pulls":
            guard let bare = bareRepo(owner: parts[1], name: parts[2], root: root) else { return notFound }
            return json(pulls(in: bare, head: head(of: url)))
        default:
            return notFound
        }
    }

    private static var notFound: (status: Int, body: Data) { (404, Data("{}".utf8)) }

    private static func organizationID(at index: Int) -> Int {
        index + 1
    }

    private static func json(_ object: Any) -> (status: Int, body: Data) {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return (500, Data()) }
        return (200, data)
    }

    private static func isNotMember(_ org: String, root: URL) -> Bool {
        FileManager.default.fileExists(atPath: origins(in: root).appendingPathComponent(org).appendingPathComponent(notMemberMarker).path)
    }

    private static func orgs(in root: URL) -> [String] {
        entries(in: origins(in: root)).filter { !$0.hasPrefix(".") && !$0.hasSuffix(bareSuffix) }
    }

    private static func repos(org: String, root: URL) -> [[String: Any]] {
        let folder = origins(in: root).appendingPathComponent(org, isDirectory: true)
        return entries(in: folder).filter { $0.hasSuffix(bareSuffix) && !isLink(folder.appendingPathComponent($0)) }.map { entry in
            let name = String(entry.dropLast(bareSuffix.count))
            let archived = FileManager.default.fileExists(atPath: folder.appendingPathComponent(entry).appendingPathComponent(archivedMarker).path)
            return [
                "name": name,
                "clone_url": "\(githubPrefix)\(org)/\(name)\(bareSuffix)",
                "size": repoSizeKB,
                "archived": archived,
                "owner": ["login": org]
            ]
        }
    }

    // GitHub follows a transfer's redirect, so a repo missing under its asked owner is found under whichever org holds it now.
    // A rename or move leaves a link under the old name, which answers with the name it leads to.
    private static func fullName(owner: String, name: String, root: URL) -> String? {
        guard let current = bareRepo(owner: owner, name: name, root: root) else { return nil }
        return "\(current.deletingLastPathComponent().lastPathComponent)/\(current.lastPathComponent.dropLast(bareSuffix.count))"
    }

    private static func bareRepo(owner: String, name: String, root: URL) -> URL? {
        let all = orgs(in: root)
        let ordered = all.filter { $0 == owner } + all.filter { $0 != owner }
        for org in ordered {
            let bare = origins(in: root).appendingPathComponent(org).appendingPathComponent(name + bareSuffix)
            guard FileManager.default.fileExists(atPath: bare.path) else { continue }
            return bare.resolvingSymlinksInPath()
        }
        return nil
    }

    // GitHub's `owner:branch`, where the owner is the one the repo's pull requests come from.
    private static func head(of url: URL) -> (owner: String?, branch: String)? {
        guard let head = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == headQueryName })?.value else {
            return nil
        }
        let parts = head.split(separator: headSeparator, maxSplits: 1).map(String.init)
        return parts.count == 2 ? (parts[0], parts[1]) : (nil, head)
    }

    // A head naming another owner than the one the repo is under now matches nothing, as on GitHub.
    private static func pulls(in bare: URL, head: (owner: String?, branch: String)?) -> [[String: Any]] {
        guard let data = FileManager.default.contents(atPath: bare.appendingPathComponent(pullsFileName).path),
              let all = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return [] }
        let currentOwner = bare.deletingLastPathComponent().lastPathComponent
        if let owner = head?.owner, owner.caseInsensitiveCompare(currentOwner) != .orderedSame { return [] }
        return all.filter { ($0["head"] as? [String: Any])?["ref"] as? String == head?.branch }
    }

    private static func isLink(_ url: URL) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
    }

    private static func entries(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }
}
