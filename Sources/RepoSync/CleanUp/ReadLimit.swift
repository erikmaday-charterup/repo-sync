// How many reads run at once, whichever repo they're for, since every git call holds threads while it runs.
actor ReadLimit {
    private var free: Int
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(_ count: Int) { free = count }

    // Work that calls this again could wait for itself, so it never does.
    nonisolated func run<Value>(_ work: () async -> Value) async -> Value {
        await take()
        let value = await work()
        await giveBack()
        return value
    }

    private func take() async {
        guard free == 0 else { return free -= 1 }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func giveBack() {
        guard !waiting.isEmpty else { return free += 1 }
        waiting.removeFirst().resume()
    }
}
