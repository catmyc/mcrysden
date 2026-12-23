import Foundation
import simd

/// How much light from all sides the neighbors of an atom keep away from it.
///
/// A ball of radius r at the distance d covers the share (r / d)² of what a surface sees, times
/// the cosine of the angle between them. Its first terms, 1/4 + cosine / 2, can be added up for
/// all neighbors, so a number and a vector per atom serve for every direction of its surface.
/// They depend on the structure only and stay valid when the camera moves.
enum AmbientOcclusion {
    /// Neighbors further away, in Å, have no influence.
    static let reach: Float = 8

    /// For every ball (center and radius) the vector and, in w, the number.
    static func factors(of balls: [SIMD4<Float>]) -> [SIMD4<Float>] {
        guard let grid = Grid(balls) else { return [] }
        var factors = [SIMD4<Float>](repeating: .zero, count: balls.count)
        let share = 1_000
        factors.withUnsafeMutableBufferPointer { output in
            let output = output.baseAddress!
            DispatchQueue.concurrentPerform(iterations: (balls.count + share - 1) / share) { part in
                for index in part * share..<min((part + 1) * share, balls.count) {
                    var sum = SIMD4<Float>.zero
                    grid.forEachNeighbor(of: balls[index].xyz) { sum += cover(of: $0, seenFrom: balls[index].xyz) }
                    output[index] = sum
                }
            }
        }
        return factors
    }

    private static func cover(of ball: SIMD4<Float>, seenFrom center: SIMD3<Float>) -> SIMD4<Float> {
        let offset = ball.xyz - center
        let square = simd_length_squared(offset)
        guard square > 1e-6, square < reach * reach else { return .zero }
        // Fades to nothing at the limit, so that no neighbor counts suddenly.
        let fade = 1 - square / (reach * reach)
        let share = min(ball.w * ball.w / square, 1) * fade * fade
        return SIMD4(offset / square.squareRoot() / 2, 0.25) * share
    }

    /// Balls sorted into cubes, so that only those nearby have to be looked at.
    private struct Grid {
        private let balls: [SIMD4<Float>]
        private let starts: [Int]
        private let low: SIMD3<Float>
        private let edge: Float
        private let counts: SIMD3<Int>

        init?(_ balls: [SIMD4<Float>]) {
            guard let first = balls.first else { return nil }
            let low = balls.reduce(first.xyz) { simd_min($0, $1.xyz) }
            let high = balls.reduce(first.xyz) { simd_max($0, $1.xyz) }
            // Half the reach leaves few candidates out of reach. A very wide structure gets
            // larger cubes, so that there are not many more cubes than balls.
            let edge = max(AmbientOcclusion.reach / 2, simd_reduce_max(high - low) / 100)
            let size = ((high - low) / edge).rounded(.down)
            let counts = SIMD3<Int>(Int(size.x) + 1, Int(size.y) + 1, Int(size.z) + 1)
            let sorted = AtomClusters.sorted(count: balls.count, groups: counts.x * counts.y * counts.z) { index in
                let place = ((balls[index].xyz - low) / edge).rounded(.down)
                return Int(place.x) + counts.x * (Int(place.y) + counts.y * Int(place.z))
            }
            self.balls = sorted.order.map { balls[$0] }
            starts = sorted.starts
            self.low = low
            self.edge = edge
            self.counts = counts
        }

        func forEachNeighbor(of point: SIMD3<Float>, _ body: (SIMD4<Float>) -> Void) {
            let first = ((point - AmbientOcclusion.reach - low) / edge).rounded(.down)
            let last = ((point + AmbientOcclusion.reach - low) / edge).rounded(.down)
            for z in max(0, Int(first.z))...min(counts.z - 1, Int(last.z)) {
                for y in max(0, Int(first.y))...min(counts.y - 1, Int(last.y)) {
                    let row = counts.x * (y + counts.y * z)
                    let from = starts[row + max(0, Int(first.x))], to = starts[row + min(counts.x - 1, Int(last.x)) + 1]
                    for index in from..<to { body(balls[index]) }
                }
            }
        }
    }
}
