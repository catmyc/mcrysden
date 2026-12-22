import AppKit
import Metal
import MetalKit
import simd

/// Multisample pipelines and attachments.
extension Renderer {
    /// Internal seam returning the effective MSAA sample count for the next
    /// encode: the explicit runtime/export override (`msaaSampleCount`) when
    /// set, otherwise the scene's configured count, resolved to the highest
    /// device-supported value <= the request among 8/4/2/1. Exposed so tests can
    /// prove the override/fallback/cap-1 contracts without rendering.
    var effectiveMSAACount: Int {
        resolveMSAACount(msaaSampleCount ?? scene.msaaSampleCount)
    }

    /// Resolve a requested MSAA count to the highest device-supported value
    /// <= the request among 8/4/2/1. A request <= 1 short-circuits to 1.
    func resolveMSAACount(_ requested: Int) -> Int {
        guard requested > 1 else { return 1 }
        for count in [8, 4, 2] {
            if count <= requested && device.supportsTextureSampleCount(count) {
                return count
            }
        }
        return 1
    }

    /// Lazily build and cache MSAA pipelines for the given sample count. Returns
    /// false if any pipeline cannot be created (surfaces as an encode failure).
    func makeMSAAPipelines(sampleCount: Int) -> Bool {
        if msaaPipelineCache[sampleCount] != nil { return true }
        guard
            let v = library.makeFunction(name: "v_main"),
            let f = library.makeFunction(name: "f_main"),
            let lv = library.makeFunction(name: "lv_main"),
            let lf = library.makeFunction(name: "lf_main"),
            let f2v = library.makeFunction(name: "flat2D_v"),
            let f2f = library.makeFunction(name: "flat2D_f"),
            let pv = library.makeFunction(name: "poly_v"),
            let pf = library.makeFunction(name: "poly_f"),
            let gv = library.makeFunction(name: "grad_v"),
            let gf = library.makeFunction(name: "grad_f"),
            let tlv = library.makeFunction(name: "thickLine_v"),
            let tlf = library.makeFunction(name: "thickLine_f"),
            let tqv = library.makeFunction(name: "texQuad_v"),
            let tqf = library.makeFunction(name: "texQuad_f"),
            let bgv = library.makeFunction(name: "bgImage_v"),
            let bgf = library.makeFunction(name: "bgImage_f")
        else { return false }

        func pipeline(vertex: MTLFunction, fragment: MTLFunction, vd: MTLVertexDescriptor,
                     blend: Bool = false) -> MTLRenderPipelineState? {
            let pd = MTLRenderPipelineDescriptor()
            pd.vertexFunction = vertex
            pd.fragmentFunction = fragment
            pd.vertexDescriptor = vd
            pd.colorAttachments[0].pixelFormat = .rgba8Unorm
            pd.rasterSampleCount = sampleCount
            pd.depthAttachmentPixelFormat = depthPixelFormat
            if blend { Renderer.enableAlphaBlending(pd.colorAttachments[0]) }
            return try? device.makeRenderPipelineState(descriptor: pd)
        }

        guard let atom = pipeline(vertex: v, fragment: f, vd: Renderer.makeAtomVertexDescriptor(), blend: true),
              let line = pipeline(vertex: lv, fragment: lf, vd: Renderer.makeLineVertexDescriptor(), blend: true),
              let flat2D = pipeline(vertex: f2v, fragment: f2f, vd: Renderer.makeFlat2DVertexDescriptor(), blend: true),
              let poly = pipeline(vertex: pv, fragment: pf, vd: Renderer.makePolyVertexDescriptor(), blend: true),
              let grad = pipeline(vertex: gv, fragment: gf, vd: Renderer.makeGradVertexDescriptor()),
              let thickLine = pipeline(vertex: tlv, fragment: tlf, vd: Renderer.makeLineVertexDescriptor(), blend: true),
              let texQuad = pipeline(vertex: tqv, fragment: tqf, vd: Renderer.makeTexQuadVertexDescriptor(), blend: true),
              let bgImage = pipeline(vertex: bgv, fragment: bgf, vd: Renderer.makeBgQuadVertexDescriptor(), blend: true)
        else { return false }

        // Background-image pipeline is included so the MSAA + background-image path
        // draws with a pipeline whose rasterSampleCount matches the resolve target.
        msaaPipelineCache[sampleCount] = (atom: atom, line: line, flat2D: flat2D, poly: poly, grad: grad, thickLine: thickLine, texQuad: texQuad, bgImage: bgImage)
        return true
    }

    /// Cache-bounded multisample color attachment (private, type2DMultisample).
    /// Recreated only when the dimensions or sample count change.
    func ensureMSAAColorTexture(width: Int, height: Int, sampleCount: Int) -> MTLTexture? {
        if msaaColorTextureKey == (width, height, sampleCount), let tex = msaaColorTexture {
            return tex
        }
        let desc = MTLTextureDescriptor()
        desc.pixelFormat = .rgba8Unorm
        desc.width = width
        desc.height = height
        desc.usage = .renderTarget
        desc.storageMode = .private
        desc.textureType = .type2DMultisample
        desc.sampleCount = sampleCount
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        msaaColorTexture = tex
        msaaColorTextureKey = (width, height, sampleCount)
        return tex
    }

    /// Cache-bounded multisample depth attachment (private, type2DMultisample)
    /// matching the effective sample count.
    func ensureMSAADepthTexture(width: Int, height: Int, sampleCount: Int) -> MTLTexture? {
        if msaaDepthTextureKey == (width, height, sampleCount), let tex = msaaDepthTexture {
            return tex
        }
        let desc = MTLTextureDescriptor()
        desc.pixelFormat = depthPixelFormat
        desc.width = width
        desc.height = height
        desc.usage = .renderTarget
        desc.storageMode = .private
        desc.textureType = .type2DMultisample
        desc.sampleCount = sampleCount
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        msaaDepthTexture = tex
        msaaDepthTextureKey = (width, height, sampleCount)
        return tex
    }
}
