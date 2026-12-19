import Foundation

enum ReplyPipeline {
    static func receive(_ entry: SavedReply, into items: inout [SavedReply], persist: ([SavedReply]) -> Void) {
        // The command layer already filters replayed IDs. A new question can
        // legitimately have the same answer, even within a few seconds.
        guard !items.contains(where: { $0.id == entry.id }) else { return }
        _ = SavedReply.insert(entry,into:&items)
        persist(items)
    }

    // Returns true when the next unprocessed ready command in the same batch is
    // a computer.ink reply fragment that should coalesce into the current reply.
    static func nextInkCoalesces(
        in updates: [[String: Any]],
        after index: Int,
        receipts: [String: [String: Any]],
        allowed: Bool
    ) -> Bool {
        guard allowed else { return false }
        var nextIndex = index + 1
        while nextIndex < updates.count {
            let next = updates[nextIndex]
            guard let id = next["command_id"] as? String, !id.isEmpty,
                  let body = next["command"] as? [String: Any] else { return false }
            if receipts[id] != nil { nextIndex += 1; continue }
            guard body["type"] as? String == "computer.ink",
                  let reply = SessionNote.ink(body) else { return false }
            return reply.kind == .reply
        }
        return false
    }
}

// Serialized off-main-actor persistence for saved replies. Coalesces back-to-back
// snapshots so only the latest history hits flash storage while preserving full
// replies, backup exclusion, and complete file protection.
final class ReplyStorage: @unchecked Sendable {
    private let queue = DispatchQueue(label: "skydive.replies.store", qos: .userInitiated)
    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var directoryPrepared = false

    func load(from file: URL) throws -> [SavedReply] {
        try queue.sync {
            let data = try Data(contentsOf: file)
            return try JSONDecoder().decode([SavedReply].self, from: data)
        }
    }

    func saveAsync(
        _ items: [SavedReply],
        to file: URL,
        onResult: (@Sendable (Bool) -> Void)? = nil
    ) {
        let ticket: UInt64 = lock.withLock {
            generation &+= 1
            return generation
        }
        queue.async {
            let latest = self.lock.withLock { self.generation }
            guard ticket == latest else { return }
            do {
                try self.writeOnQueue(items, to: file)
                onResult?(true)
            } catch {
                self.directoryPrepared = false
                onResult?(false)
            }
        }
    }

    func clearSync(file: URL) throws {
        lock.withLock { generation &+= 1 }
        try queue.sync {
            directoryPrepared = false
            do {
                try FileManager.default.removeItem(at: file)
            } catch CocoaError.fileNoSuchFile { }
        }
    }

    func drain() {
        queue.sync {}
    }

    private func writeOnQueue(_ items: [SavedReply], to file: URL) throws {
        if !directoryPrepared {
            var directory = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try directory.setResourceValues(values)
            directoryPrepared = true
        }
        let data = try JSONEncoder().encode(items)
        #if os(iOS)
        try data.write(to: file, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: file, options: .atomic)
        #endif
    }
}

// Event-driven wakeup for post-action frame waits without fixed polling sleeps.
@MainActor final class SignalGate {
    private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    func signal() {
        guard !waiters.isEmpty else { return }
        let pending = waiters
        waiters.removeAll(keepingCapacity: true)
        for continuation in pending.values {
            continuation.resume()
        }
    }

    func wait(until deadline: ContinuousClock.Instant, while shouldWait: () -> Bool) async throws {
        while shouldWait() {
            try Task.checkCancellation()
            let now = ContinuousClock.now
            guard now < deadline else { return }
            let id = UUID()
            let remaining = now.duration(to: deadline)
            let timer = Task { [weak self] in
                try? await Task.sleep(for: remaining, clock: .continuous)
                self?.resume(id)
            }
            await withTaskCancellationHandler {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    if Task.isCancelled || !shouldWait() {
                        continuation.resume()
                    } else {
                        waiters[id] = continuation
                    }
                }
            } onCancel: {
                Task { @MainActor [weak self] in self?.resume(id) }
            }
            timer.cancel()
        }
    }

    private func resume(_ id: UUID) {
        waiters.removeValue(forKey: id)?.resume()
    }
}
