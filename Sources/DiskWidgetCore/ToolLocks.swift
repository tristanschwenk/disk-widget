import Foundation

/// One operation per tool at a time. Operations on different tools run in parallel.
public actor ToolLocks {
    private var busy: Set<String> = []
    private var waiters: [String: [CheckedContinuation<Void, Never>]] = [:]

    public init() {}

    public func run<T: Sendable>(tool: String, _ op: @Sendable () async throws -> T) async rethrows -> T {
        await acquire(tool)
        defer { release(tool) }
        return try await op()
    }

    private func acquire(_ tool: String) async {
        if busy.contains(tool) {
            await withCheckedContinuation { waiters[tool, default: []].append($0) }
        } else {
            busy.insert(tool)
        }
    }

    private func release(_ tool: String) {
        if var queue = waiters[tool], !queue.isEmpty {
            let next = queue.removeFirst()
            waiters[tool] = queue.isEmpty ? nil : queue
            next.resume() // the lock passes straight to the next waiter
        } else {
            busy.remove(tool)
        }
    }
}
