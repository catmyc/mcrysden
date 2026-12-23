import Metal
import simd

/// Lines of one color and width in a finished picture, in pixels from its top left corner.
struct PictureLines {
    let color: SIMD3<Float>
    let width: Float
    /// Each run joins its points.
    var runs: [[SIMD2<Float>]]
}

/// Remembers the lines that the renderer draws, so that vector files can draw them again. The
/// distances in the finished picture tell which parts something else hides.
final class LineRecorder {
    private struct Batch {
        let points: MTLBuffer
        let count: Int
        let color: SIMD3<Float>
        let width: Float
        let isOnTop: Bool
        let matrix: float4x4
        let viewport: MTLViewport
    }

    private var batches: [Batch] = []
    private var distances: MTLBuffer?
    private var size = SIMD2<Int>.zero

    /// Remembers `count` segments, given as pairs of points.
    func add(_ points: MTLBuffer?, count: Int, color: SIMD3<Float>, width: Float, isOnTop: Bool, _ pass: ViewPass) {
        guard let points, count > 0 else { return }
        batches.append(Batch(points: points, count: count, color: color, width: width, isOnTop: isOnTop,
                             matrix: pass.frame.proj * pass.frame.view, viewport: pass.viewport))
    }

    /// Copies the distances of the picture once it is finished.
    func copyDistances(from texture: MTLTexture, _ commands: MTLCommandBuffer) throws {
        let row = texture.width * MemoryLayout<Float>.stride
        guard let buffer = commands.device.makeBuffer(length: row * texture.height, options: .storageModeShared),
              let encoder = commands.makeBlitCommandEncoder() else { throw RenderError.makeBuffer }
        encoder.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                     sourceSize: MTLSize(width: texture.width, height: texture.height, depth: 1),
                     to: buffer, destinationOffset: 0, destinationBytesPerRow: row,
                     destinationBytesPerImage: row * texture.height)
        encoder.endEncoding()
        distances = buffer
        size = SIMD2(texture.width, texture.height)
    }

    /// The visible lines in the order in which they were drawn. Call it when the GPU has finished.
    func lines() -> [PictureLines] {
        guard let distances else { return [] }
        let map = UnsafeBufferPointer(start: distances.contents().assumingMemoryBound(to: Float.self),
                                      count: size.x * size.y)
        return batches.compactMap { batch in
            let points = batch.points.contents().assumingMemoryBound(to: SIMD3<Float>.self)
            var result = PictureLines(color: batch.color, width: batch.width, runs: [])
            for index in 0..<batch.count {
                guard let segment = place(points[index * 2], points[index * 2 + 1], batch) else { continue }
                for part in batch.isOnTop ? [0...1] : visibleParts(of: segment, map) {
                    let from = simd_mix(segment.from, segment.to, SIMD3(repeating: part.lowerBound))
                    let to = simd_mix(segment.from, segment.to, SIMD3(repeating: part.upperBound))
                    result.append(SIMD2(from.x, from.y), SIMD2(to.x, to.y))
                }
            }
            return result.runs.isEmpty ? nil : result
        }
    }

    /// Finds the pixels and the distances of both ends, after cutting off what lies outside the view.
    private func place(_ from: SIMD3<Float>, _ to: SIMD3<Float>,
                       _ batch: Batch) -> (from: SIMD3<Float>, to: SIMD3<Float>)? {
        let start = batch.matrix * SIMD4(from, 1), end = batch.matrix * SIMD4(to, 1)
        var part: ClosedRange<Float> = 0...1
        func borders(_ p: SIMD4<Float>) -> [Float] {
            [p.w + p.x, p.w - p.x, p.w + p.y, p.w - p.y, p.z, p.w - p.z, p.w - 1e-6]
        }
        // Each value is positive inside the view and changes evenly along the line.
        for (a, b) in zip(borders(start), borders(end)) {
            guard a.isFinite, b.isFinite, a >= 0 || b >= 0 else { return nil }
            let crossing = a / (a - b)
            if a < 0 {
                guard crossing <= part.upperBound else { return nil }
                part = max(part.lowerBound, crossing)...part.upperBound
            } else if b < 0 {
                guard crossing >= part.lowerBound else { return nil }
                part = part.lowerBound...min(part.upperBound, crossing)
            }
        }
        let view = batch.viewport
        func pixel(_ t: Float) -> SIMD3<Float> {
            let clip = simd_mix(start, end, SIMD4(repeating: t))
            let x = Float(view.originX) + (clip.x / clip.w + 1) / 2 * Float(view.width)
            let y = Float(view.originY) + (1 - clip.y / clip.w) / 2 * Float(view.height)
            return SIMD3(x, y, Float(view.znear) + clip.z / clip.w * Float(view.zfar - view.znear))
        }
        return (pixel(part.lowerBound), pixel(part.upperBound))
    }

    /// Follows a line from pixel to pixel. A line is part of the picture itself, so where nothing
    /// hides it, the picture has the line's own distance.
    private func visibleParts(of segment: (from: SIMD3<Float>, to: SIMD3<Float>),
                              _ map: UnsafeBufferPointer<Float>) -> [ClosedRange<Float>] {
        let step = segment.to - segment.from
        let count = max(1, Int(max(abs(step.x), abs(step.y)).rounded(.up)))
        let tolerance = abs(step.z) / Float(count) * 1.5 + 2e-6
        var parts: [ClosedRange<Float>] = []
        var start: Int?
        func close(at end: Int) {
            guard let first = start else { return }
            start = nil
            // Something as thin as another line does not interrupt this one.
            if let last = parts.last, Float(first) - last.upperBound * Float(count) <= 3 {
                parts[parts.count - 1] = last.lowerBound...Float(end) / Float(count)
            } else if end > first || count == 1 {
                parts.append(Float(first) / Float(count)...Float(end) / Float(count))
            }
        }
        for index in 0...count {
            let point = segment.from + step * (Float(index) / Float(count))
            let x = min(max(Int(point.x), 0), size.x - 1), y = min(max(Int(point.y), 0), size.y - 1)
            if point.z <= map[y * size.x + x] + tolerance {
                if start == nil { start = index }
            } else {
                close(at: index - 1)
            }
        }
        close(at: count)
        return parts
    }
}

private extension PictureLines {
    /// Continues the last run if it ends where the new piece starts. A line that is seen from its
    /// end is only a dot, which the picture has already.
    mutating func append(_ from: SIMD2<Float>, _ to: SIMD2<Float>) {
        if let end = runs.last?.last, simd_distance(end, from) < 0.01 {
            runs[runs.count - 1].append(to)
        } else if simd_distance(from, to) >= 0.5 {
            runs.append([from, to])
        }
    }
}
