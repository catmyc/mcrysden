import simd

/// Reads a whole trajectory once and keeps only the numbers that the plots and the overlay need.
/// Never holds more than one frame, whatever the length of the trajectory. Runs on any thread.
enum TrajectoryScan {
    /// Upper limit for the points of the trail overlay, which are redrawn with every image.
    static let maxTrailPoints = 300_000

    /// Volume, energy, force and displacement of every frame. Returns nil when cancelled.
    static func metrics(of reader: TrajectoryReader, isCancelled: () -> Bool) -> [FrameMetric]? {
        var collector = FrameMetrics.Collector()
        for index in 0..<reader.frameCount {
            guard !isCancelled() else { return nil }
            if let frame = try? reader.frame(at: index) {
                collector.add(positions: frame.atoms.map(\.coord), cell: frame.cell, forces: frame.forceSet)
            } else {
                collector.addMissingFrame()
            }
        }
        return collector.metrics
    }

    /// The path of every atom, one after the other. A point that is not a number ends each path, so
    /// that the overlay does not connect the last position of one atom with the first of the next.
    ///
    /// Long trajectories of large structures are thinned out evenly. The result is empty when the
    /// number of atoms changes, because the atoms cannot be followed then, and nil when cancelled.
    ///
    /// - Parameter alignedCenter: Where the centroid of every frame is moved to, or nil.
    static func trails(of reader: TrajectoryReader, alignedCenter: SIMD3<Float>?,
                       isCancelled: () -> Bool) -> [SIMD3<Float>]? {
        guard let atomCount = try? reader.frame(at: 0).atoms.count,
              atomCount > 0, atomCount * 3 <= maxTrailPoints else { return [] }
        let framesThatFit = max(2, maxTrailPoints / atomCount - 1)
        let stride = max(1, (reader.frameCount + framesThatFit - 1) / framesThatFit)
        let indices = Array(Swift.stride(from: 0, to: reader.frameCount, by: stride))
        let pathLength = indices.count + 1
        let gap = SIMD3<Float>(repeating: .nan)
        var points = [SIMD3<Float>](repeating: gap, count: atomCount * pathLength)
        for (step, index) in indices.enumerated() {
            guard !isCancelled() else { return nil }
            // A frame that cannot be read leaves a gap in every path.
            guard let atoms = try? reader.frame(at: index).atoms else { continue }
            guard atoms.count == atomCount else { return [] }
            var shift = SIMD3<Float>.zero
            if let alignedCenter, let centroid = FrameMetrics.centroid(atoms.map(\.coord)) {
                shift = alignedCenter - centroid
            }
            for (atom, value) in atoms.enumerated() {
                points[atom * pathLength + step] = value.coord + shift
            }
        }
        return points
    }
}
