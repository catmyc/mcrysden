import Foundation

/// Says which frame is due at a given time. Because the answer depends only on the time, a slow
/// frame makes playback skip frames instead of running late.
struct PlaybackClock: Equatable {
    let startFrame: Int
    let startTime: TimeInterval
    /// Time each frame stays on screen, in seconds.
    let frameDuration: TimeInterval
    let frameCount: Int
    let loops: Bool

    func frame(at time: TimeInterval) -> Int {
        guard frameCount > 0 else { return 0 }
        let position = self.position(at: time)
        return loops ? position % frameCount : min(position, frameCount - 1)
    }

    /// True once the last frame has been on screen for its full time. Never true when looping.
    func isFinished(at time: TimeInterval) -> Bool {
        !loops && position(at: time) >= frameCount
    }

    /// The next frames that will be due, one every `interval`, starting at `time`.
    func upcoming(from time: TimeInterval, every interval: TimeInterval, count: Int) -> [Int] {
        var result: [Int] = []
        for step in 0..<max(0, count) {
            let index = frame(at: time + Double(step) * interval)
            if !result.contains(index) { result.append(index) }
        }
        return result
    }

    /// Counts frames from the first one of the file and does not wrap around.
    private func position(at time: TimeInterval) -> Int {
        let passed = (time - startTime) / frameDuration
        guard passed.isFinite, passed > 0 else { return startFrame }
        return startFrame + Int(min(passed, 1e12))
    }
}
