import Foundation

/// The frames of the open animation, ready to be shown.
///
/// Frames that playback will need are built ahead on background threads. The store keeps the most
/// recently used frames up to a memory limit, so a short animation is read from disk only once.
/// It can be used from any thread.
final class FrameStore: @unchecked Sendable {
    let reader: TrajectoryReader

    private struct Entry {
        var frame: AnimationFrame
        var byteCount: Int
        var lastUse: Int
    }

    private let byteLimit: Int
    /// Guards everything below, and is signalled when a background build ends.
    private let condition = NSCondition()
    private var recipe = FrameRecipe()
    private var entries: [Int: Entry] = [:]
    private var failures: [Int: Error] = [:]
    /// Frames that a background thread is building at this moment.
    private var building: Set<Int> = []
    private var useCount = 0
    private var totalBytes = 0
    private var averageBuildTime: TimeInterval = 0

    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "mcrysden.animation-frames"
        queue.qualityOfService = .userInitiated
        // Two frames at a time double the rate for large files and leave cores for drawing.
        queue.maxConcurrentOperationCount = 2
        return queue
    }()

    init(reader: TrajectoryReader, byteLimit: Int = 256 * 1024 * 1024) {
        self.reader = reader
        self.byteLimit = byteLimit
    }

    deinit { queue.cancelAllOperations() }

    /// How long one frame takes to read and build, from recent frames.
    var buildTime: TimeInterval { withLock { averageBuildTime } }

    /// Builds frames with `newRecipe` from now on and drops those that were built differently.
    func use(_ newRecipe: FrameRecipe) {
        let changed: Bool = withLock {
            guard newRecipe != recipe else { return false }
            recipe = newRecipe
            entries.removeAll()
            failures.removeAll()
            totalBytes = 0
            return true
        }
        if changed { queue.cancelAllOperations() }
    }

    /// The frame, from memory if possible. Otherwise it is built now, on the calling thread.
    func frame(at index: Int) throws -> AnimationFrame {
        condition.lock()
        // Waiting for a build that has already started is never slower than starting another one.
        while building.contains(index) { condition.wait() }
        if let frame = markUsed(index) {
            condition.unlock()
            return frame
        }
        let recipe = self.recipe
        condition.unlock()
        let frame = recipe.build(try reader.frame(at: index), frame: index)
        withLock { store(frame, at: index, builtWith: recipe) }
        return frame
    }

    /// The most recent frame that is ready among those from `due` back to, but not including,
    /// `shown`. Never waits.
    func newestReadyFrame(due: Int, shown: Int) -> (index: Int, frame: AnimationFrame)? {
        withLock {
            guard (0..<reader.frameCount).contains(shown), (0..<reader.frameCount).contains(due) else { return nil }
            var index = due
            while index != shown {
                if let frame = markUsed(index) { return (index, frame) }
                index = index == 0 ? reader.frameCount - 1 : index - 1
            }
            return nil
        }
    }

    /// Why a background build of this frame failed, if it did.
    func failure(at index: Int) -> Error? { withLock { failures[index] } }

    /// Builds these frames ahead, in this order. Earlier requests that have not started are dropped.
    func prefetch(_ indices: [Int]) {
        queue.cancelAllOperations()
        let wanted: [Int] = withLock {
            indices.filter { index in
                (0..<reader.frameCount).contains(index) && entries[index] == nil
                    && failures[index] == nil && !building.contains(index)
            }
        }
        for index in wanted {
            let operation = BlockOperation()
            operation.addExecutionBlock { [weak self, unowned operation] in
                guard !operation.isCancelled else { return }
                self?.buildAhead(index)
            }
            queue.addOperation(operation)
        }
    }

    func cancelPrefetch() { queue.cancelAllOperations() }

    /// How many frames can be built ahead without pushing out those that are still needed.
    var prefetchLimit: Int {
        withLock {
            guard !entries.isEmpty, totalBytes > 0 else { return 8 }
            let average = max(1, totalBytes / entries.count)
            return min(8, max(1, byteLimit / average / 2))
        }
    }

    /// Adds the result of a later symmetry search, so that a second visit shows it at once.
    func update(_ index: Int, with change: (inout Scene) -> Void) {
        withLock { if entries[index] != nil { change(&entries[index]!.frame.scene) } }
    }

    /// Number of frames in memory, for tests.
    var readyFrameCount: Int { withLock { entries.count } }

    // MARK: - Private

    private func buildAhead(_ index: Int) {
        condition.lock()
        guard entries[index] == nil, !building.contains(index) else {
            condition.unlock()
            return
        }
        building.insert(index)
        let recipe = self.recipe
        condition.unlock()

        let start = ProcessInfo.processInfo.systemUptime
        let result = Result { recipe.build(try reader.frame(at: index), frame: index) }
        let elapsed = ProcessInfo.processInfo.systemUptime - start

        condition.lock()
        building.remove(index)
        averageBuildTime = averageBuildTime == 0 ? elapsed : averageBuildTime * 0.8 + elapsed * 0.2
        switch result {
        case .success(let frame): store(frame, at: index, builtWith: recipe)
        case .failure(let error): if recipe == self.recipe { failures[index] = error }
        }
        condition.broadcast()
        condition.unlock()
    }

    /// Call with the lock held.
    private func store(_ frame: AnimationFrame, at index: Int, builtWith recipe: FrameRecipe) {
        // The recipe can have changed while this frame was being built.
        guard recipe == self.recipe else { return }
        totalBytes -= entries[index]?.byteCount ?? 0
        useCount += 1
        let bytes = frame.byteCount
        entries[index] = Entry(frame: frame, byteCount: bytes, lastUse: useCount)
        totalBytes += bytes
        while totalBytes > byteLimit, entries.count > 1,
              let oldest = entries.min(by: { $0.value.lastUse < $1.value.lastUse }) {
            totalBytes -= oldest.value.byteCount
            entries[oldest.key] = nil
        }
    }

    /// Call with the lock held.
    private func markUsed(_ index: Int) -> AnimationFrame? {
        guard var entry = entries[index] else { return nil }
        useCount += 1
        entry.lastUse = useCount
        entries[index] = entry
        return entry.frame
    }

    private func withLock<Value>(_ body: () -> Value) -> Value {
        condition.lock()
        defer { condition.unlock() }
        return body()
    }
}
