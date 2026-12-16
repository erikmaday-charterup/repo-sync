import Foundation

struct CloneStepResult {
    let cloned: [String]
    var clonedPaths: [String] = []
    let failed: [FailedRepo]
    // Paths of known repos that are gone from their org's folder.
    let deleted: Set<String>
    let tokenRevoked: Bool
    let listed: Bool
    var listingFailed = false
    var listings: [String: [GitHubRepo]] = [:]
    // Why an org's listing failed, keyed by lowercased owner.
    var listingProblems: [String: OrgProblem] = [:]
    // Owners of transferred repos found while planning, keyed by path.
    var resolvedOwners: [String: ResolvedOwner] = [:]
    // Lowercased owners GitHub has no organization for, like a user account.
    var notOrganizations: Set<String> = []
    // Cloning was stopped, so the repos it didn't get to clone on the next sync.
    var stopped = false
    // Clones that finished, cloned or not, of the ones planned.
    var cloneDone = 0
    var cloneTotal = 0
    // Names of new repos the plan would have cloned while cloning was held.
    var held: [String] = []
    // Names of new repos not cloned because a lookup of another repo from their owner failed.
    var waitingOnLookup: [String] = []
    // Listings of the orgs that only sync, kept apart so nothing is planned from them.
    var markListings: [String: [GitHubRepo]] = [:]
    // "owner: reason" for each of those listings that failed, for the log only.
    var markListingFailures: [String] = []
}

struct CloneCoordinator {
    static let maxConcurrentClones = 4
    static let listingRetryDelay: TimeInterval = 2

    let listRepos: (String) async throws -> [GitHubRepo]
    let clone: (GitHubRepo, URL) async -> CloneOutcome
    // Looks up a repo's current `owner/name` through GitHub's redirect; without it, transfers aren't checked.
    var fullName: ((_ owner: String, _ name: String) async throws -> String)?
    var wait: (TimeInterval) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }

    // `known` and `excluded` are paths; each org clones into its own folder. `configured` adds org rows that aren't targets, like disabled ones.
    @MainActor
    func run(
        targets: [OrgFolder],
        markOnly: [OrgFolder] = [],
        disk: CloneDisk,
        known: Set<String>?,
        excluded: Set<String>,
        holding: Set<String> = [],
        allowed: Set<String> = [],
        configured: Set<String> = [],
        progress: @escaping (Int, Int) -> Void
    ) async -> CloneStepResult {
        var listed: [(target: OrgFolder, repos: [GitHubRepo])] = []
        var listings: [String: [GitHubRepo]] = [:]
        var failed: [FailedRepo] = []
        var listingProblems: [String: OrgProblem] = [:]
        var notOrganizations = Set<String>()
        for target in targets {
            do {
                let listing = try await listing(of: target.owner)
                listings[target.owner] = listing
                listed.append((target, listing))
            } catch GitHubError.unauthorized {
                return CloneStepResult(cloned: [], failed: [], deleted: [], tokenRevoked: true, listed: false)
            } catch GitHubError.notFound {
                notOrganizations.insert(target.owner.lowercased())
            } catch {
                failed.append(FailedRepo(name: target.owner, reason: Self.couldNotList(Self.describe(error))))
                listingProblems[target.owner.lowercased()] = OrgAccess.problem(listing: error, description: Self.describe(error))
            }
        }

        let listingFailures = failed.count
        let marks = await markListings(of: markOnly)
        let lookups = await lookUp(
            disk: disk, listings: listings.merging(marks.listings) { first, _ in first },
            configured: configured.union((targets + markOnly).map(\.owner))
        )
        let resolved = lookups.resolved
        let plan = ClonePlanner.plan(
            listings: listed, disk: disk.resolving(resolved), known: known, excluded: excluded,
            unconfirmed: Set(lookups.unconfirmed.flatMap { [$0.name, $0.githubName] })
        )
        failed += plan.clashes
        // Until a failed lookup answers, any new repo from its owner could be that repo under a new name.
        let unconfirmedOwners = Set(lookups.unconfirmed.map { $0.owner.lowercased() })
        let targetOwners = Dictionary(targets.map { ($0.id, $0.owner.lowercased()) }, uniquingKeysWith: { first, _ in first })
        let isUnconfirmed = { (job: CloneJob) -> Bool in
            let listedOwnerUnconfirmed = unconfirmedOwners.contains(job.repo.owner.lowercased())
            let targetOwnerUnconfirmed = targetOwners[job.targetID].map(unconfirmedOwners.contains) ?? false
            return listedOwnerUnconfirmed || targetOwnerUnconfirmed
        }
        let isHeld = { (job: CloneJob) in holding.contains(job.targetID) && !RepoPaths.contains(allowed, job.path) }
        let jobs = plan.jobs.filter { !isHeld($0) && !isUnconfirmed($0) }
        let total = jobs.count
        var cloned: [CloneJob] = []
        var done = 0
        if total > 0 { progress(done, total) }

        // Cancelling the run is a stop: the clones in flight end without a trace and the rest wait for the next sync.
        await withTaskGroup(of: (CloneJob, CloneOutcome).self) { group in
            var pending = jobs.makeIterator()
            for _ in 0..<min(Self.maxConcurrentClones, total) {
                if let job = pending.next() { group.addTask { (job, await clone(job.repo, job.folderURL)) } }
            }
            while let (job, outcome) = await group.next() {
                switch outcome {
                case .cloned: cloned.append(job)
                case .alreadyExists: break
                case .failed(let reason): failed.append(FailedRepo(name: job.repo.name, reason: reason, path: job.path))
                case .stopped: continue
                }
                done += 1
                progress(done, total)
                if !Task.isCancelled, let next = pending.next() { group.addTask { (next, await clone(next.repo, next.folderURL)) } }
            }
        }
        // A stop that came after the last clone finished left nothing for the next sync.
        let stopped = done < total

        return CloneStepResult(
            cloned: cloned.map(\.repo.name).sorted(),
            clonedPaths: cloned.map(\.path).sorted(),
            failed: failed.sorted { $0.name < $1.name },
            deleted: plan.deleted,
            tokenRevoked: false,
            listed: !listed.isEmpty,
            listingFailed: listingFailures > 0,
            listings: listings,
            listingProblems: listingProblems,
            resolvedOwners: resolved,
            notOrganizations: notOrganizations,
            stopped: stopped,
            cloneDone: done,
            cloneTotal: total,
            held: plan.jobs.filter(isHeld).map(\.repo.name).sorted(),
            waitingOnLookup: plan.jobs.filter { !isHeld($0) && isUnconfirmed($0) }.map(\.repo.name).sorted(),
            markListings: marks.listings,
            markListingFailures: marks.failures
        )
    }

    // One lookup per repo, whether it may have been transferred or renamed.
    private func lookUp(
        disk: CloneDisk, listings: [String: [GitHubRepo]], configured: Set<String>
    ) async -> (resolved: [String: ResolvedOwner], unconfirmed: [RepoRef]) {
        guard let fullName, !listings.isEmpty else { return ([:], []) }
        let transferred = OwnerResolver.candidates(local: disk.repos, listings: listings, cached: disk.resolvedOwners)
        let transferredPaths = Set(transferred.map { RepoPaths.key($0.url.path) })
        let renamed = OwnerResolver.renameCandidates(local: disk.repos, listings: listings, cached: disk.resolvedOwners)
            .filter { !transferredPaths.contains(RepoPaths.key($0.url.path)) }
        let candidates = transferred + renamed
        guard !candidates.isEmpty else { return ([:], []) }
        return await OwnerResolver.resolve(candidates, listings: listings, cached: disk.resolvedOwners, configured: configured, lookup: fullName)
    }

    // Any failure here only leaves the marks as they were, so it gets no retry and never reaches the menu.
    private func markListings(of orgs: [OrgFolder]) async -> (listings: [String: [GitHubRepo]], failures: [String]) {
        var listings: [String: [GitHubRepo]] = [:]
        var failures: [String] = []
        for org in orgs {
            do {
                listings[org.owner] = try await listRepos(org.owner)
            } catch {
                failures.append("\(org.owner): \(Self.describe(error))")
            }
        }
        return (listings, failures)
    }

    // A listing the network dropped gets one more try, since a single lost request is common and the next sync is an interval away.
    private func listing(of owner: String) async throws -> [GitHubRepo] {
        do {
            return try await listRepos(owner)
        } catch is URLError where !Task.isCancelled {
            await wait(Self.listingRetryDelay)
            return try await listRepos(owner)
        }
    }

    nonisolated static func couldNotList(_ reason: String) -> String {
        "Couldn't list repos: \(reason)"
    }

    nonisolated static func describe(_ error: Error) -> String {
        guard let github = error as? GitHubError else { return error.localizedDescription }
        switch github {
        case .unauthorized: return "GitHub refused the sign-in"
        case .notFound: return "GitHub doesn't know this organization"
        case .ssoRequired: return "gh's login isn't approved for this organization's \(SSOText.phrase)"
        case .http(let status), .rateLimited(let status): return "GitHub answered \(status)"
        case .malformed: return "GitHub sent something unexpected"
        }
    }
}
