import Foundation
import Metal

/// The render pipelines for one sample count. They depend only on the device, so
/// all renderers in the process share them; compiling them takes far longer than
/// drawing a frame.
final class RenderPipelines {
    let atom: MTLRenderPipelineState
    let bond: MTLRenderPipelineState
    let solid: MTLRenderPipelineState
    let surface: MTLRenderPipelineState
    let polyhedron: MTLRenderPipelineState
    let line: MTLRenderPipelineState
    let disc: MTLRenderPipelineState
    let flatBond: MTLRenderPipelineState
    let quad: MTLRenderPipelineState
    let gradient: MTLRenderPipelineState
    let image: MTLRenderPipelineState

    static let colorFormat = MTLPixelFormat.rgba8Unorm
    static let depthFormat = MTLPixelFormat.depth32Float

    /// What a set of pipelines writes.
    enum Purpose {
        case picture
        /// Only the depth buffer of the picture (see `Renderer.drawLayer`).
        case depth
        /// A shadow map, which has no color at all.
        case shadow
    }

    private struct Key: Hashable {
        let device: UInt64
        let sampleCount: Int
        let purpose: Purpose
    }

    private static let lock = NSLock()
    private static var cache: [Key: RenderPipelines] = [:]
    private static var libraries: [UInt64: MTLLibrary] = [:]
    private static var mergeCache: [UInt64: MTLRenderPipelineState] = [:]

    static func shared(device: MTLDevice, sampleCount: Int, purpose: Purpose = .picture) throws -> RenderPipelines {
        lock.lock()
        defer { lock.unlock() }
        let key = Key(device: device.registryID, sampleCount: sampleCount, purpose: purpose)
        if let pipelines = cache[key] { return pipelines }
        let factory = PipelineFactory(device: device, library: try library(for: device),
                                      sampleCount: sampleCount, purpose: purpose)
        let pipelines = try RenderPipelines(factory)
        cache[key] = pipelines
        return pipelines
    }

    /// Combines the two views of an anaglyph. It draws into a plain texture that
    /// has no depth buffer, whatever the sample count of the views.
    static func merge(device: MTLDevice) throws -> MTLRenderPipelineState {
        lock.lock()
        defer { lock.unlock() }
        if let pipeline = mergeCache[device.registryID] { return pipeline }
        let factory = PipelineFactory(device: device, library: try library(for: device),
                                      sampleCount: 1, purpose: .picture)
        let pipeline = try factory.make("screen_v", "merge_f", blend: false, hasDepth: false)
        mergeCache[device.registryID] = pipeline
        return pipeline
    }

    private init(_ factory: PipelineFactory) throws {
        atom = try factory.makeSolid("atom_v", "solid_f")
        bond = try factory.makeSolid("bond_v", "bond_f")
        solid = try factory.makeSolid("solid_v", "solid_f")
        surface = try factory.makeSolid("surface_v", "surface_f")
        polyhedron = try factory.makeSolid("polyhedron_v", "surface_f")
        line = try factory.make("line_v", "line_f")
        disc = try factory.make("disc_v", "disc_f")
        flatBond = try factory.make("flatBond_v", "line_f")
        quad = try factory.make("quad_v", "quad_f")
        gradient = try factory.make("screen_v", "gradient_f", blend: false)
        image = try factory.make("screen_v", "image_f", premultiplied: true)
    }

    /// Call with the lock held.
    private static func library(for device: MTLDevice) throws -> MTLLibrary {
        if let library = libraries[device.registryID] { return library }
        let options = MTLCompileOptions()
        options.preserveInvariance = true
        let library = try device.makeLibrary(source: Renderer.shaderSource, options: options)
        libraries[device.registryID] = library
        return library
    }
}

private struct PipelineFactory {
    let device: MTLDevice
    let library: MTLLibrary
    let sampleCount: Int
    let purpose: RenderPipelines.Purpose

    /// Shapes whose outline is their mesh: without colors they need no fragment function.
    func makeSolid(_ vertex: String, _ fragment: String) throws -> MTLRenderPipelineState {
        try make(vertex, purpose == .picture ? fragment : nil)
    }

    /// `premultiplied` is for pictures whose colors already contain their opacity.
    func make(_ vertex: String, _ fragment: String?, blend: Bool = true, premultiplied: Bool = false,
              hasDepth: Bool = true) throws -> MTLRenderPipelineState {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = vertex
        descriptor.vertexFunction = try function(vertex)
        descriptor.fragmentFunction = try fragment.map(function)
        descriptor.rasterSampleCount = sampleCount
        descriptor.depthAttachmentPixelFormat = hasDepth ? RenderPipelines.depthFormat : .invalid
        let color = descriptor.colorAttachments[0]!
        if purpose != .shadow { color.pixelFormat = RenderPipelines.colorFormat }
        if purpose == .depth { color.writeMask = [] }
        if blend, purpose == .picture {
            color.isBlendingEnabled = true
            color.sourceRGBBlendFactor = premultiplied ? .one : .sourceAlpha
            color.sourceAlphaBlendFactor = .one
            color.destinationRGBBlendFactor = .oneMinusSourceAlpha
            color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        }
        return try device.makeRenderPipelineState(descriptor: descriptor)
    }

    private func function(_ name: String) throws -> MTLFunction {
        guard let function = library.makeFunction(name: name) else { throw RenderError.makeFunction }
        return function
    }
}

/// How fragments are compared with what is already drawn.
struct DepthStates {
    /// Solids: the nearest fragment wins and is remembered.
    let solid: MTLDepthStencilState
    /// Blends the nearest layer without hiding later layers. Coincident lines pass too.
    let blend: MTLDepthStencilState
    /// Backdrops and overlays: always visible, never remembered.
    let overlay: MTLDepthStencilState

    init(device: MTLDevice) throws {
        func make(_ compare: MTLCompareFunction, writes: Bool) throws -> MTLDepthStencilState {
            let descriptor = MTLDepthStencilDescriptor()
            descriptor.depthCompareFunction = compare
            descriptor.isDepthWriteEnabled = writes
            guard let state = device.makeDepthStencilState(descriptor: descriptor) else { throw RenderError.makePipeline }
            return state
        }
        solid = try make(.less, writes: true)
        blend = try make(.lessEqual, writes: false)
        overlay = try make(.always, writes: false)
    }
}
