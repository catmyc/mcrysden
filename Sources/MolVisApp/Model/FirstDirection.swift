import simd

/// From where a scene is seen at first.
extension Scene {
    /// XCrySDen looks down the z axis, with x to the right and y up. That is the starting
    /// point here too, but a crystal seen straight along an axis is a flat pattern in which
    /// the layers hide one another. It is therefore turned a little, enough to show its depth.
    /// `size` is the extent of the scene along x, y and z.
    func firstDirection(size: SIMD3<Float>) -> simd_quatf {
        guard isCrystal || atoms.isEmpty else { return moleculeDirection() }
        let fromTheRight = simd_quatf(angle: 0.42, axis: SIMD3<Float>(0, 1, 0))
        let fromAbove = simd_quatf(angle: -0.32, axis: SIMD3<Float>(1, 0, 0))
        let slanted = fromTheRight * fromAbove
        // Slabs and layered crystals that are long in z stand upright, or their layers would
        // lie behind one another.
        let isTall = size.z > 1.5 * max(size.x, size.y)
        return isTall ? simd_quatf(angle: .pi / 2, axis: SIMD3<Float>(1, 0, 0)) * slanted : slanted
    }

    /// Looks down the z axis, unless a flat or straight molecule is seen from its edge or its
    /// end that way. Then its plane faces the viewer, with the longest direction across.
    private func moleculeDirection() -> simd_quatf {
        let downZ = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
        let places = atoms.map { SIMD3<Double>($0.coord) }.filter(\.isFinite)
        guard places.count > 1 else { return downZ }
        var spread = simd_double3x3(spreadOf: places)
        // What the viewer sees of the spread, against the most that could be seen.
        let seen = spread[0][0] * spread[1][1] - spread[0][1] * spread[0][1]
        let across = spread.removeLargestSpread()
        let up = spread.removeLargestSpread()
        guard seen < 0.25 * across.spread * up.spread else { return downZ }
        let right = SIMD3<Float>(across.axis)
        let top = SIMD3<Float>(up.axis)
        let axes = simd_float3x3(right, top, simd_cross(right, top))
        return simd_normalize(simd_quatf(axes))
    }
}

private extension simd_double3x3 {
    /// Covariance of the points. The small addition stands for the size of the atoms, so that
    /// a straight molecule also has a second direction.
    init(spreadOf points: [SIMD3<Double>]) {
        let middle = points.reduce(SIMD3<Double>.zero, +) / Double(points.count)
        self.init(diagonal: SIMD3<Double>(repeating: 0.01))
        for point in points {
            let offset = point - middle
            let part = offset / Double(points.count)
            self += simd_double3x3(offset * part.x, offset * part.y, offset * part.z)
        }
    }

    /// Finds the direction of the largest spread and leaves only what is perpendicular to it.
    /// The axis points along its largest component, so the same molecule always looks the same.
    mutating func removeLargestSpread() -> (axis: SIMD3<Double>, spread: Double) {
        var power = self
        // With every squaring the largest direction outgrows the others further.
        for _ in 0..<12 {
            power = power * power
            let trace = power[0][0] + power[1][1] + power[2][2]
            power = (1 / trace) * power
        }
        // Between equal directions prefer y, which is up when nothing else decides.
        let candidates = [power[1], power[0], power[2]]
        let longest = candidates.max { simd_length_squared($0) < simd_length_squared($1) }
        let axis = simd_normalize(longest ?? SIMD3<Double>(0, 1, 0))
        let spread = simd_dot(axis, self * axis)
        self -= spread * simd_double3x3(axis * axis.x, axis * axis.y, axis * axis.z)
        return (axis, spread)
    }
}
