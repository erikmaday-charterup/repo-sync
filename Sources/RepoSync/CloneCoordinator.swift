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
    // Owners of transferred repos found while planning, keyed by path.
    var resolvedOwners: [String: String] = [:]
}

struct CloneCoordinator {
    static let maxConcurrentClones = 4

    let listRepos: (String) async throws -> [GitHubRepo]
    let clone: (GitHubRepo, URL) async -> CloneOutcome
    // Given the repos on disk and the listings, returns the real owners of transferred repos by path.
    var resolveOwners: (_ local: [RepoRef], _ listings: [String: [GitHubRepo]]) async -> [String: String] = { _, _ in [:] }

    // `known` and `excluded` are paths; each org clones into its own folder.
    @MainActor
    func run(
        targets: [OrgFolder],
        disk: CloneDisk,
        known: Set<String>?,
        excluded: Set<String>,
        progress: @escaping (Int, Int) -> Void
    ) async -> CloneStepResult {
        var listed: [(target: OrgFolder, repos: [GitHubRepo])] = []
        var listings: [String: [GitHubRepo]] = [:]
        var failed: [FailedRepo] = []
        for target in targets {
            do {
                let listing = try await listRepos(target.owner)
                listings[target.owner] = listing
                listed.append((target, listing))
            } catch GitHubError.unauthorized {
                return CloneStepResult(cloned: [], failed: [], deleted: [], tokenRevoked: true, listed: false)
            } catch {
                failed.append(FailedRepo(name: target.owner, reason: "Couldn't list repos: \(describe(error))"))
            }
        }

        let listingFailures = failed.count
        let resolved = listed.isEmpty ? [:] : await resolveOwners(disk.repos, listings)
        let plan = ClonePlanner.plan(listings: listed, disk: disk.resolving(resolved), known: known, excluded: excluded)
        failed += plan.clashes
        let total = plan.jobs.count
        var cloned: [CloneJob] = []
        var done = 0
        if total > 0 { progress(done, total) }

        await withTaskGroup(of: (CloneJob, CloneOutcome).self) { group in
            var pending = plan.jobs.makeIterator()
            for _ in 0..<min(Self.maxConcurrentClones, total) {
                if let job = pending.next() { group.addTask { (job, await clone(job.repo, job.folderURL)) } }
            }
            while let (job, outcome) = await group.next() {
                switch outcome {
                case .cloned: cloned.append(job)
                case .alreadyExists: break
                case .failed(let reason): failed.append(FailedRepo(name: job.repo.name, reason: reason))
                }
                done += 1
                progress(done, total)
                if let next = pending.next() { group.addTask { (next, await clone(next.repo, next.folderURL)) } }
            }
        }

        return CloneStepResult(
            cloned: cloned.map(\.repo.name).sorted(),
            clonedPaths: cloned.map(\.path).sorted(),
            failed: failed.sorted { $0.name < $1.name },
            deleted: plan.deleted,
            tokenRevoked: false,
            listed: !listed.isEmpty,
            listingFailed: listingFailures > 0,
            listings: listings,
            resolvedOwners: resolved
        )
    }

    private func describe(_ error: Error) -> String {
        guard let github = error as? GitHubError else { return error.localizedDescription }
        switch github {
        case .unauthorized: return "GitHub refused the sign-in"
        case .notFound: return "GitHub doesn't know this organization"
        case .http(let status): return "GitHub answered \(status)"
        case .malformed: return "GitHub sent something unexpected"
        }
    }
}
