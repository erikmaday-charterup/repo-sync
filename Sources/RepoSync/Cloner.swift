import Foundation

enum CloneOutcome: Equatable {
    case cloned
    case alreadyExists
    case failed(String)
    case stopped
}

enum Cloner {
    static let inProgressSuffix = ".reposync-cloning"
    private static let cloneTimeout: TimeInterval = 1800
    private static let receivingPrefix = "Receiving objects:"
    static let missingFolderMessage = "Its folder is missing"
    static let timedOutReason = "Clone timed out. It tries again on the next sync."

    static func isInProgressClone(_ folderName: String) -> Bool {
        folderName.hasPrefix(".") && folderName.hasSuffix(inProgressSuffix)
    }

    // Cancelling the calling task stops the clone: git is terminated and waited for, and its folder removed as on a failure.
    static func clone(_ repo: GitHubRepo, into folder: URL, progress: ((Int) -> Void)? = nil) async -> CloneOutcome {
        guard !Task.isCancelled else { return .stopped }
        let fm = FileManager.default
        let destination = folder.appendingPathComponent(repo.name)
        // attributesOfItem does not follow symlinks, so a dangling link still counts as existing.
        if (try? fm.attributesOfItem(atPath: destination.path)) != nil { return .alreadyExists }

        // A missing folder was moved, renamed or unmounted, so recreating it would clone into the wrong place.
        guard CloneStep.directoryExists(folder) else { return .failed(missingFolderMessage) }

        let partial = folder.appendingPathComponent(".\(repo.name)\(inProgressSuffix)")
        do {
            if (try? fm.attributesOfItem(atPath: partial.path)) != nil { try fm.removeItem(at: partial) }
        } catch {
            return .failed(error.localizedDescription)
        }

        let result = await Git.run(
            ["clone", "--progress", repo.cloneURL.absoluteString, partial.path], in: folder, timeout: cloneTimeout, stopsWhenCancelled: true
        )
        // A clone that finished as the stop came is dropped too, so a stopped repo is never half there or counted as cloned.
        let stopped = result.stopped || Task.isCancelled
        guard result.ok, !stopped else {
            try? fm.removeItem(at: partial)
            if stopped { return .stopped }
            return .failed(result.timedOut ? timedOutReason : SyncEngine.firstLine(failureMessage(result.stderr)))
        }

        if let percent = lastReceivingPercent(in: result.stderr) { progress?(percent) }

        do {
            try fm.moveItem(at: partial, to: destination)
        } catch {
            try? fm.removeItem(at: partial)
            return .failed(error.localizedDescription)
        }
        return .cloned
    }

    // Progress lines are carriage-return separated, so they must not be mistaken for the error line.
    private static func failureMessage(_ stderr: String) -> String {
        stderr.split(whereSeparator: { $0 == "\r" || $0 == "\n" })
            .filter { !$0.hasPrefix("Cloning into") && !$0.contains("objects:") }
            .joined(separator: "\n")
    }

    static func lastReceivingPercent(in stderr: String) -> Int? {
        stderr.split(whereSeparator: { $0 == "\r" || $0 == "\n" })
            .compactMap { line -> Int? in
                guard line.hasPrefix(receivingPrefix) else { return nil }
                let digits = line.dropFirst(receivingPrefix.count).drop { $0 == " " }.prefix { $0.isNumber }
                return Int(digits)
            }
            .last
    }
}
