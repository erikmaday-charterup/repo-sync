import Foundation

struct PullRead: Equatable {
    // The account gh's token belongs to, which the searches' @me follows.
    let login: String
    // One per pull request id, kept only for watched owners.
    let pulls: [WatchedPull]
    // Aliases of the searches GitHub answered on every page; a null one (partial errors) is left out.
    let searched: Set<String>
    // GraphQL rateLimit.cost of the first page, logged.
    let cost: Int?
}

struct PullOutcome: Equatable {
    enum State: Equatable { case open, merged(by: String), closed(by: String) }

    let id: String
    let state: State
    let byBot: Bool
}

enum PullWatchError: Error, Equatable { case rateLimited(retryAfter: TimeInterval?) }

enum PullQuery {
    static let endpoint = "https://api.github.com/graphql"
    static let yours = "is:pr is:open author:@me"
    static let askedOfYou = "is:pr is:open review-requested:@me -author:@me"
    static let reviewedByYou = "is:pr is:open reviewed-by:@me -author:@me"

    static let yoursAlias = "yours"
    static let askedAlias = "asked"
    static let reviewedAlias = "reviewed"
    static let meVariable = "me"
    static let idsVariable = "ids"
    static let queryKey = "query"
    static let variablesKey = "variables"
    static let pageSize = 50
    static let reviewsRead = 5
    static let outcomeBatchSize = 100

    private static let searches: [(alias: String, text: String)] = [
        (yoursAlias, yours), (askedAlias, askedOfYou), (reviewedAlias, reviewedByYou)
    ]
    static let aliases: Set<String> = Set(searches.map(\.alias))
    private static let botTypename = "Bot"
    private static let changesRequestedReviewState = "CHANGES_REQUESTED"
    private static let commentedReviewState = "COMMENTED"
    private static let rateLimitedType = "RATE_LIMITED"

    static func searchQuery(cursors: [String: String]) -> String {
        let wanted = cursors.isEmpty ? searches : searches.filter { cursors[$0.alias] != nil }
        let blocks = wanted.map { search in
            let after = cursors[search.alias].map { ", after: \(Self.quoted($0))" } ?? ""
            return "  \(search.alias): search(query: \(Self.quoted(search.text)), type: ISSUE, first: \(Self.pageSize)\(after)) { ...SearchFields }"
        }
        return """
        query($\(meVariable): String!) {
          viewer { login }
          rateLimit { cost }
        \(blocks.joined(separator: "\n"))
        }
        fragment SearchFields on SearchResultItemConnection {
          pageInfo { hasNextPage endCursor }
          nodes { ...PullFields }
        }
        fragment PullFields on PullRequest {
          id number title url isDraft mergeable reviewDecision updatedAt headRefOid
          repository { name owner { login } }
          author { login }
          commits(last: 1) { nodes { commit { oid statusCheckRollup { state } author { user { login } } } } }
          latestOpinionatedReviews(first: 20) { nodes { state author { login } } }
          reviews(last: \(reviewsRead)) { nodes { id state body author { login } comments(first: 20) { nodes { replyTo { id } } } } }
          yourReviews: reviews(last: 1, author: $\(meVariable)) { nodes { commit { oid } } }
          reviewRequests(first: 20) { nodes { requestedReviewer { ... on User { login } ... on Team { slug } } } }
        }
        """
    }

    static let outcomesQuery = """
    query($\(idsVariable): [ID!]!) {
      nodes(ids: $\(idsVariable)) {
        ... on PullRequest {
          id state
          mergedBy { __typename login }
          timelineItems(last: 1, itemTypes: [CLOSED_EVENT]) { nodes { ... on ClosedEvent { actor { __typename login } } } }
        }
      }
    }
    """

    static func body(query: String, variables: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: [queryKey: query, variablesKey: variables])
    }

    static func decode(_ data: Data, owners: Set<String>) throws -> (read: PullRead, nextCursors: [String: String]) {
        let envelope: Envelope<SearchData> = try decodeEnvelope(data)
        let page = try unwrap(envelope)
        let me = page.login
        let watched = Set(owners.map { $0.lowercased() })
        var pulls: [WatchedPull] = []
        var next: [String: String] = [:]
        for (alias, _) in searches {
            guard let search = page.searches[alias] else { continue }
            let found = search.nodes.compactMap { $0 }.filter { watched.contains($0.repository.owner.login.lowercased()) }
            pulls = combine(pulls, found.map { $0.pull(me: me, alias: alias) })
            if search.pageInfo.hasNextPage, let cursor = search.pageInfo.endCursor { next[alias] = cursor }
        }
        return (PullRead(login: me, pulls: pulls, searched: Set(page.searches.keys), cost: page.cost), next)
    }

    // The same pull request from two searches is one pull request, asked of you if any copy was.
    static func combine(_ existing: [WatchedPull], _ added: [WatchedPull]) -> [WatchedPull] {
        var result = existing
        var index = Dictionary(uniqueKeysWithValues: existing.enumerated().map { ($1.id, $0) })
        for pull in added {
            if let at = index[pull.id] {
                result[at] = result[at].joined(with: pull)
            } else {
                index[pull.id] = result.count
                result.append(pull)
            }
        }
        return result
    }

    static func decodeOutcomes(_ data: Data) throws -> [PullOutcome] {
        let envelope: Envelope<OutcomeData> = try decodeEnvelope(data)
        return try unwrap(envelope).nodes.compactMap { $0?.outcome }
    }

    private static func quoted(_ text: String) -> String {
        let escaped = text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    private static func decodeEnvelope<Payload: Decodable>(_ data: Data) throws -> Envelope<Payload> {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(Envelope<Payload>.self, from: data)
        } catch {
            throw GitHubError.malformed
        }
    }

    // Partial data next to errors (an org whose single sign-on isn't approved) is still used.
    private static func unwrap<Payload>(_ envelope: Envelope<Payload>) throws -> Payload {
        if let payload = envelope.data { return payload }
        if envelope.errors?.contains(where: { $0.type == Self.rateLimitedType }) == true { throw PullWatchError.rateLimited(retryAfter: nil) }
        throw GitHubError.malformed
    }

    private struct Envelope<Payload: Decodable>: Decodable {
        struct Failure: Decodable { let type: String? }

        let data: Payload?
        let errors: [Failure]?
    }

    private struct DynamicKey: CodingKey {
        let stringValue: String
        let intValue: Int? = nil
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }

    private struct SearchData: Decodable {
        struct Cost: Decodable { let cost: Int }

        let login: String
        let cost: Int?
        let searches: [String: SearchWire]

        private static let viewerKey = "viewer"
        private static let rateLimitKey = "rateLimit"

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: DynamicKey.self)
            guard let viewerKey = DynamicKey(stringValue: Self.viewerKey) else { throw GitHubError.malformed }
            login = try container.decode(Login.self, forKey: viewerKey).login
            cost = try DynamicKey(stringValue: Self.rateLimitKey).flatMap { try container.decodeIfPresent(Cost.self, forKey: $0) }?.cost
            var found: [String: SearchWire] = [:]
            for (alias, _) in PullQuery.searches {
                guard let key = DynamicKey(stringValue: alias), let search = try container.decodeIfPresent(SearchWire.self, forKey: key) else { continue }
                found[alias] = search
            }
            searches = found
        }
    }

    private struct SearchWire: Decodable {
        struct PageInfo: Decodable {
            let hasNextPage: Bool
            let endCursor: String?
        }

        let pageInfo: PageInfo
        let nodes: [PullWire?]
    }

    private struct Login: Decodable { let login: String }
    private struct Nodes<Node: Decodable>: Decodable { let nodes: [Node?] }

    private struct PullWire: Decodable {
        struct Repository: Decodable {
            let name: String
            let owner: Login
        }

        struct CommitNode: Decodable {
            struct Commit: Decodable {
                struct Rollup: Decodable { let state: String }
                struct Author: Decodable { let user: Login? }
                let oid: String
                let statusCheckRollup: Rollup?
                let author: Author?
            }

            let commit: Commit
        }

        struct OpinionNode: Decodable {
            let state: String
            let author: Login?
        }

        struct ReviewNode: Decodable {
            struct Comment: Decodable {
                struct Reply: Decodable { let id: String }
                let replyTo: Reply?
            }

            let id: String
            let state: String
            let body: String
            let author: Login?
            let comments: Nodes<Comment>
        }

        struct YourReviewNode: Decodable {
            struct Commit: Decodable { let oid: String }
            let commit: Commit?
        }

        struct RequestNode: Decodable {
            struct Reviewer: Decodable {
                let login: String?
                let slug: String?
            }

            let requestedReviewer: Reviewer?
        }

        let id: String
        let number: Int
        let title: String
        let url: URL
        let isDraft: Bool
        let mergeable: String
        let reviewDecision: String?
        let updatedAt: Date
        let headRefOid: String
        let repository: Repository
        let author: Login?
        let commits: Nodes<CommitNode>
        let latestOpinionatedReviews: Nodes<OpinionNode>
        let reviews: Nodes<ReviewNode>
        let yourReviews: Nodes<YourReviewNode>
        let reviewRequests: Nodes<RequestNode>

        func pull(me: String, alias: String) -> WatchedPull {
            let head = commits.nodes.compactMap { $0 }.first?.commit
            let requested = reviewRequests.nodes.compactMap { $0?.requestedReviewer }
            let direct = requested.contains { $0.login?.caseInsensitiveCompare(me) == .orderedSame }
            let others = requested.compactMap { reviewer -> String? in
                if let login = reviewer.login { return login.caseInsensitiveCompare(me) == .orderedSame ? nil : login }
                return reviewer.slug
            }
            return WatchedPull(
                id: id, owner: repository.owner.login, repo: repository.name, number: number, title: title, url: url,
                author: author?.login ?? "", isDraft: isDraft, headSHA: headRefOid, headAuthor: head?.author?.user?.login,
                checks: Self.checks(head?.statusCheckRollup?.state), mergeable: Self.mergeable(mergeable),
                decision: Self.decision(reviewDecision), opinions: opinions, reviews: reviewList,
                requestedDirectly: direct, requestedOthers: others.sorted(), askedOfYou: alias == PullQuery.askedAlias,
                yourReviewCommit: yourReviews.nodes.compactMap { $0 }.first?.commit?.oid, updatedAt: updatedAt, foundIn: [alias]
            )
        }

        private var opinions: [String: WatchedPull.Opinion] {
            var result: [String: WatchedPull.Opinion] = [:]
            for node in latestOpinionatedReviews.nodes.compactMap({ $0 }) {
                guard let login = node.author?.login, let opinion = Self.opinion(node.state) else { continue }
                result[login] = opinion
            }
            return result
        }

        private var reviewList: [WatchedPull.Review] {
            reviews.nodes.compactMap { $0 }.compactMap { node in
                guard let login = node.author?.login else { return nil }
                let commented = node.state == PullQuery.commentedReviewState
                let startsThread = node.comments.nodes.contains { $0?.replyTo == nil }
                let hasBody = !node.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                return WatchedPull.Review(
                    id: node.id, author: login, isNewReview: commented && (hasBody || startsThread),
                    requestsChanges: node.state == PullQuery.changesRequestedReviewState
                )
            }
        }

        private static func checks(_ state: String?) -> WatchedPull.Checks {
            switch state {
            case "SUCCESS": return .success
            case "FAILURE", "ERROR": return .failure
            case "PENDING", "EXPECTED": return .pending
            default: return .none
            }
        }

        private static func mergeable(_ state: String) -> WatchedPull.Mergeable {
            switch state {
            case "MERGEABLE": return .mergeable
            case "CONFLICTING": return .conflicting
            default: return .unknown
            }
        }

        private static func decision(_ state: String?) -> WatchedPull.Decision? {
            switch state {
            case "APPROVED": return .approved
            case "CHANGES_REQUESTED": return .changesRequested
            case "REVIEW_REQUIRED": return .reviewRequired
            default: return nil
            }
        }

        private static func opinion(_ state: String) -> WatchedPull.Opinion? {
            switch state {
            case "APPROVED": return .approved
            case "CHANGES_REQUESTED": return .changesRequested
            default: return nil
            }
        }
    }

    private struct OutcomeData: Decodable {
        let nodes: [OutcomeWire?]
    }

    private struct OutcomeWire: Decodable {
        struct Actor: Decodable {
            let login: String
            let __typename: String
        }

        struct ClosedEvent: Decodable { let actor: Actor? }

        let id: String
        let state: String
        let mergedBy: Actor?
        let timelineItems: Nodes<ClosedEvent>

        var outcome: PullOutcome? {
            switch state {
            case "OPEN": return PullOutcome(id: id, state: .open, byBot: false)
            case "MERGED": return PullOutcome(id: id, state: .merged(by: mergedBy?.login ?? ""), byBot: mergedBy?.__typename == PullQuery.botTypename)
            case "CLOSED":
                let actor = timelineItems.nodes.compactMap { $0 }.last?.actor
                return PullOutcome(id: id, state: .closed(by: actor?.login ?? ""), byBot: actor?.__typename == PullQuery.botTypename)
            default: return nil
            }
        }
    }
}

private extension WatchedPull {
    func joined(with other: WatchedPull) -> WatchedPull {
        WatchedPull(
            id: id, owner: owner, repo: repo, number: number, title: title, url: url, author: author, isDraft: isDraft,
            headSHA: headSHA, headAuthor: headAuthor, checks: checks, mergeable: mergeable, decision: decision,
            opinions: opinions, reviews: reviews, requestedDirectly: requestedDirectly, requestedOthers: requestedOthers,
            askedOfYou: askedOfYou || other.askedOfYou, yourReviewCommit: yourReviewCommit, updatedAt: updatedAt,
            foundIn: foundIn.union(other.foundIn)
        )
    }
}
