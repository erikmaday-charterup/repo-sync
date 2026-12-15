import CryptoKit
import Foundation

// What git said about one branch, with what that rests on. Nil is anything it couldn't say, so it's asked again.
struct BranchReadings {
    let tip: String
    let remotes: SHA256.Digest?
    let mergedHeads: [String]
    let lastMoved: Date?
    let onlyHereCommits: Int?
    let unmergedCommits: Int?

    // The part that still holds: when a branch moved rests on the branch alone, the counts on every remote and GitHub's answer too.
    func standing(tip: String, remotes: SHA256.Digest?, mergedHeads: [String]) -> BranchReadings? {
        guard tip == self.tip else { return nil }
        let countsHold = remotes != nil && remotes == self.remotes && mergedHeads == self.mergedHeads
        return BranchReadings(
            tip: tip, remotes: remotes, mergedHeads: mergedHeads, lastMoved: lastMoved,
            onlyHereCommits: countsHold ? onlyHereCommits : nil, unmergedCommits: countsHold ? unmergedCommits : nil
        )
    }
}

// The reflog and the counts take git a call each for every branch, too many to repeat at every refresh.
actor CleanUpMemory {
    private var byRepo: [String: [String: BranchReadings]] = [:]

    func readings(of repo: URL) -> [String: BranchReadings] {
        byRepo[RepoPaths.key(repo.path)] ?? [:]
    }

    // Replaces all of the repo's, so a branch deleted and made again at the same commit is read again.
    func remember(_ readings: [String: BranchReadings], of repo: URL) {
        byRepo[RepoPaths.key(repo.path)] = readings
    }
}
