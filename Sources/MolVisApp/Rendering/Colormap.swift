import Foundation
import simd

/// Colour maps shared by every scalar plot. The Metal colour plane and volume
/// slices upload textures filled through `rgb8`, so screen, export and colour
/// bars always show the same colours.
enum Colormap: String, CaseIterable, Codable {
    case viridis, turbo, inferno, gray

    var displayName: String {
        switch self {
        case .viridis: return "Viridis"
        case .turbo: return "Turbo"
        case .inferno: return "Inferno"
        case .gray: return "Grayscale"
        }
    }

    /// Colour at `t`, where 0 is the lowest and 1 the highest value. Values
    /// outside 0...1 take the nearest end, and NaN takes the low end.
    func rgb(_ t: Float) -> SIMD3<Float> {
        let position: Float = t.isNaN ? 0 : max(0, min(1, t))
        guard let anchors else { return SIMD3<Float>(repeating: position) }
        let scaled = position * Float(anchors.count - 1)
        let lower = min(Int(scaled), anchors.count - 2)
        let fraction = scaled - Float(lower)
        let start = anchors[lower]
        return start + (anchors[lower + 1] - start) * fraction
    }

    /// Colour at `t` as 8-bit components.
    func rgb8(_ t: Float) -> (UInt8, UInt8, UInt8) {
        let scaled = (rgb(t) * 255).rounded(.toNearestOrAwayFromZero)
        return (UInt8(scaled.x), UInt8(scaled.y), UInt8(scaled.z))
    }

    /// Evenly spaced colours to interpolate between; nil for the plain gray ramp.
    private var anchors: [SIMD3<Float>]? {
        switch self {
        case .viridis: return ColormapAnchors.viridis
        case .turbo: return ColormapAnchors.turbo
        case .inferno: return ColormapAnchors.inferno
        case .gray: return nil
        }
    }
}

/// Every eighth entry of the published 256-colour tables. Interpolating between
/// them stays within 0.008 of the originals, closer than the usual polynomial
/// fits (0.03 for inferno, 0.13 for turbo).
///
/// Viridis and inferno: Stefan van der Walt and Nathaniel Smith, CC0.
/// Turbo: Anton Mikhailov, Google, Apache License 2.0.
private enum ColormapAnchors {
    static let viridis = colors([
        0x440154, 0x470D60, 0x48186A, 0x482374, 0x472D7B, 0x453681, 0x424086, 0x3F4989,
        0x3B528B, 0x375A8D, 0x33638D, 0x2F6A8E, 0x2C728E, 0x297A8E, 0x26818E, 0x23898E,
        0x21908C, 0x1F988B, 0x1F9F88, 0x21A685, 0x28AE80, 0x31B57B, 0x3EBC74, 0x4CC26C,
        0x5DC963, 0x6ECE58, 0x82D34C, 0x96D83F, 0xABDC32, 0xC0DF24, 0xD5E21A, 0xEAE51A,
        0xFDE725
    ])

    static let inferno = colors([
        0x000004, 0x040312, 0x0B0724, 0x150B37, 0x210C4A, 0x2E0A5A, 0x3C0965, 0x4A0C6B,
        0x57106D, 0x63146E, 0x70196E, 0x7D1E6D, 0x89226A, 0x962766, 0xA32B61, 0xAF315C,
        0xBB3755, 0xC63E4D, 0xD14644, 0xDB4F3B, 0xE35932, 0xEB6528, 0xF1711E, 0xF67F14,
        0xF98D0A, 0xFB9C06, 0xFCAB0F, 0xFBBA1F, 0xF9CA32, 0xF5D949, 0xF2E865, 0xF3F586,
        0xFCFFA4
    ])

    static let turbo = colors([
        0x30123B, 0x392A73, 0x4040A1, 0x4456C7, 0x466BE3, 0x467FF6, 0x4293FF, 0x37A7FA,
        0x29BBEC, 0x1DCDD8, 0x18DCC3, 0x1EE8B0, 0x31F299, 0x4CF97E, 0x6BFD64, 0x8AFF4D,
        0xA3FD3C, 0xB8F735, 0xCCED34, 0xDEE037, 0xEDD03A, 0xF8C03A, 0xFDAE35, 0xFE982C,
        0xFB8022, 0xF56817, 0xEC520F, 0xE04009, 0xD23105, 0xC02302, 0xAC1701, 0x950D01,
        0x7A0403
    ])

    private static func colors(_ hexValues: [UInt32]) -> [SIMD3<Float>] {
        hexValues.map { hex in
            let red = Float((hex >> 16) & 0xFF)
            let green = Float((hex >> 8) & 0xFF)
            let blue = Float(hex & 0xFF)
            return SIMD3<Float>(red, green, blue) / 255
        }
    }
}

/// How many contour lines to trace over a scalar field, and at which values.
struct ContourConfig: Codable, Equatable {
    var enabled: Bool = true
    var count: Int = 6

    /// Round values strictly between `min` and `max`, about `count` - 1 of them.
    /// Round levels can be quoted in a figure caption and match the ticks of the
    /// colour bar. Returns [] for an empty range or fewer than two intervals.
    static func levels(min: Float, max: Float, count: Int) -> [Float] {
        guard min.isFinite, max.isFinite, max > min, count >= 2 else { return [] }
        let intervals = Swift.min(24, count)
        let lower = Double(min)
        let upper = Double(max)
        let step = contourStep(span: upper - lower, intervals: intervals)
        guard step.isFinite, step > 0 else { return [] }
        // Skip values that coincide with an end: they would trace the border.
        let margin = step * 1e-3
        let first = Int(((lower + margin) / step).rounded(.up))
        let last = Int(((upper - margin) / step).rounded(.down))
        guard first <= last else { return [] }
        return (first...last).map { Float(Double($0) * step) }
    }

    /// The round step that splits `span` into the number of intervals closest to
    /// `intervals`.
    private static func contourStep(span: Double, intervals: Int) -> Double {
        let ideal = span / Double(intervals)
        let magnitude = pow(10, floor(log10(ideal)))
        let candidates: [Double] = [1, 1.5, 2, 2.5, 3, 4, 5, 6, 8, 10]
        let steps = candidates.map { $0 * magnitude }
        let best = steps.min { abs(log($0 / ideal)) < abs(log($1 / ideal)) }
        return best ?? ideal
    }

    /// Levels for the default number of contours.
    static func defaultLevels(min: Float, max: Float) -> [Float] {
        levels(min: min, max: max, count: ContourConfig().count)
    }
}
