import AppKit
import Metal
import MetalKit
import simd

/// The Metal source actually compiled at runtime. `Shaders.metal` is excluded from the build.
extension Renderer {
    /// Embedded Metal source (the executable does not reliably locate a bundled
    /// metallib at runtime). This string is the runtime source of truth.
    static let shaderSource: String = """
    #include <metal_stdlib>
    using namespace metal;

    struct VertexIn  { float3 position  [[attribute(0)]]; float3 normal  [[attribute(1)]]; };
    struct LineVertexIn { float3 position [[attribute(0)]]; };
    // 2D atom vertex: NDC position + a local coord (±1) for circular discard + color.
    struct Flat2DIn { float2 position [[attribute(0)]]; float2 local [[attribute(1)]]; float3 color [[attribute(2)]]; };
    // Polyhedron vertex: world-space position + face normal + per-vertex color.
    struct PolyIn { float3 position [[attribute(0)]]; float3 normal [[attribute(1)]]; float3 color [[attribute(2)]]; };
    // Gradient quad vertex: NDC xy only.
    struct GradIn { float2 position [[attribute(0)]]; };
    // Thick line vertex: NDC position (expanded from world-space line segments on CPU).
    struct ThickLineIn { float3 position [[attribute(0)]]; };
    // Textured-quad vertex: world-space position + uv. Position is float4 so the
    // struct aligns cleanly (float4 + float2 = 24 bytes; the 4-byte tail pad on
    // float3 would otherwise shift the uv offset).
    struct TexQuadIn { float4 position [[attribute(0)]]; float2 uv [[attribute(1)]]; };

    struct InstanceData { float4x4 model; float4 color; float radius; float metalness; float aoFactor; float shadowFactor; };
    struct FrameData { float4x4 view; float4x4 proj; float3 lightDir; float ambient; float diffuse; float specular; float shininess; float3 eyePos; float lineWidth; float opacity; float depthCueingStrength; float fogNear; float fogFar; float aoStrength; float shadowStrength; float3 backgroundColor; };

    struct VInOut  { float4 position [[position]]; float3 worldPos; float3 normal; float3 color; float aoFactor; float shadowFactor; };
    struct LineVOut { float4 position [[position]]; float3 color; };
    struct Flat2DOut { float4 position [[position]]; float3 color; float2 local; };
    struct PolyOut { float4 position [[position]]; float3 worldPos; float3 normal; float3 color; };
    struct GradOut { float4 position [[position]]; float y; };
    struct ThickLineVOut { float4 position [[position]]; float3 color; };
    struct TexQuadVOut { float4 position [[position]]; float2 uv; };

    // Blinn-Phong shading shared by the atom/bond AND polyhedron pipelines.
    // N, worldPos are the lit fragment; albedo is its base color. The half-vector
    // H = normalize(L + V) gives the specular highlight; specular weight and the
    // exponent are driven by the FrameData material slots (specular == 0 ⇒ matte).
    float3 shade(float3 albedo, float3 N, float3 worldPos, constant FrameData &f) {
        N = normalize(N);
        float3 L = normalize(f.lightDir);
        float3 V = normalize(f.eyePos - worldPos);
        float diff = max(dot(N, L), 0.0);
        float3 H = normalize(L + V);
        float spec = (f.shininess > 0.0) ? pow(max(dot(N, H), 0.0), f.shininess) : 0.0;
        float3 color = albedo * (f.ambient + f.diffuse * diff) + float3(1.0) * f.specular * spec;
        color = clamp(color, 0.0, 1.0);
        // Depth cueing: fade distant fragments toward the background color.
        if (f.depthCueingStrength > 0.0) {
            float depth = length(f.eyePos - worldPos);
            float fog = clamp((depth - f.fogNear) / (f.fogFar - f.fogNear), 0.0, 1.0);
            color = mix(color, f.backgroundColor, fog * f.depthCueingStrength);
        }
        return color;
    }

    // Correct normal matrix (inverse-transpose of the linear 3x3) under nonuniform
    // scale. Derived in-shader by hand (cofactor / determinant) because MSL's
    // matrix intrinsics are unavailable to this toolchain, and InstanceData's
    // layout can't carry a separate normal matrix. normalMatrix == cofactor(M)/det
    // since cofactor^T/det = inverse(M) and we want transpose(inverse(M)).
    float3x3 normalMatrix3x3(float3x3 m) {
        // MSL indexes matrices as m[column][row]. Name these by mathematical row.
        float a = m[0][0], b = m[1][0], c = m[2][0];
        float d = m[0][1], e = m[1][1], f = m[2][1];
        float g = m[0][2], h = m[1][2], k = m[2][2];
        // cofactor matrix entries (sign pattern + - + / - + - / + - +).
        float c00 =  (e*k - f*h), c01 = -(d*k - f*g), c02 =  (d*h - e*g);
        float c10 = -(b*k - c*h), c11 =  (a*k - c*g), c12 = -(a*h - b*g);
        float c20 =  (b*f - c*e), c21 = -(a*f - c*d), c22 =  (a*e - b*d);
        float det = a*c00 + b*c01 + c*c02;
        if (abs(det) < 1e-12) return float3x3(1.0);
        return float3x3(float3(c00, c10, c20) / det,
                        float3(c01, c11, c21) / det,
                        float3(c02, c12, c22) / det);
    }

    vertex VInOut v_main(VertexIn in [[stage_in]],
                         constant InstanceData *insts [[buffer(1)]],
                         constant FrameData &f [[buffer(2)]],
                         uint iid [[instance_id]]) {
        VInOut o;
        constant InstanceData &inst = insts[iid];
        float4 world = inst.model * float4(in.position * inst.radius, 1.0);
        o.worldPos = world.xyz;
        // Normals transformed by the inverse-transpose of the model's linear 3x3
        // so nonuniform scale (e.g. bond cylinders stretched along their length)
        // keeps them orthogonal to the surface. InstanceData's layout can't carry
        // a normal matrix, so derive it in-shader from the model. For rigid
        // (rotation) + uniform scale this reduces to the linear part, matching the
        // prior result. Computed by hand (cofactor/determinant) — see normalMatrix3x3.
        float3x3 model3 = float3x3(inst.model[0].xyz, inst.model[1].xyz, inst.model[2].xyz);
        float3x3 normalMatrix = normalMatrix3x3(model3);
        o.normal = normalMatrix * in.normal;
        o.color = inst.color.rgb;
        o.aoFactor = inst.aoFactor;
        o.shadowFactor = inst.shadowFactor;
        o.position = f.proj * f.view * world;
        return o;
    }

    fragment float4 f_main(VInOut in [[stage_in]], constant FrameData &f [[buffer(2)]]) {
        float3 color = shade(in.color, in.normal, in.worldPos, f);
        // Per-instance AO/shadow: mix(1.0, factor, strength) is a no-op when off.
        float ao = mix(1.0, in.aoFactor, f.aoStrength);
        float shadow = mix(1.0, in.shadowFactor, f.shadowStrength);
        color *= ao * shadow;
        return float4(color, f.opacity);
    }

    vertex LineVOut lv_main(LineVertexIn in [[stage_in]],
                            constant FrameData &f [[buffer(2)]],
                            constant float3 &color [[buffer(3)]]) {
        LineVOut o; o.color = color; o.position = f.proj * f.view * float4(in.position, 1.0); return o;
    }

    fragment float4 lf_main(LineVOut in [[stage_in]], constant FrameData &f [[buffer(2)]]) { return float4(in.color, f.opacity); }

    // Unlit screen-space quad for 2D atoms: discard fragments outside the unit
    // circle so each atom reads as a filled disc rather than a square.
    vertex Flat2DOut flat2D_v(Flat2DIn in [[stage_in]]) {
        Flat2DOut o; o.position = float4(in.position, 0.0, 1.0); o.color = in.color; o.local = in.local; return o;
    }
    fragment float4 flat2D_f(Flat2DOut in [[stage_in]], constant FrameData &f [[buffer(2)]]) {
        if (length(in.local) > 1.0) discard_fragment();
        return float4(in.color, f.opacity);
    }

    // Flat-shaded polyhedron triangles: same Blinn-Phong lighting as the atoms,
    // with the face normal (flat) supplied per vertex by the CPU.
    vertex PolyOut poly_v(PolyIn in [[stage_in]], constant FrameData &f [[buffer(2)]]) {
        PolyOut o; o.worldPos = in.position; o.normal = in.normal; o.color = in.color;
        o.position = f.proj * f.view * float4(in.position, 1.0); return o;
    }
    fragment float4 poly_f(PolyOut in [[stage_in]], constant FrameData &f [[buffer(2)]]) {
        float3 color = shade(in.color, in.normal, in.worldPos, f);
        return float4(color, f.opacity);
    }

    // Fullscreen vertical-gradient quad drawn behind the scene. `y` is the NDC
    // height (-1 bottom … +1 top) remapped to 0…1 to mix bottom→top. The color
    // endpoints are passed as two constant buffers.
    vertex GradOut grad_v(GradIn in [[stage_in]]) { GradOut o; o.position = float4(in.position, 1.0, 1.0); o.y = in.position.y; return o; }
    fragment float4 grad_f(GradOut in [[stage_in]],
                           constant float3 &top [[buffer(1)]],
                           constant float3 &bottom [[buffer(2)]]) {
        float t = in.y * 0.5 + 0.5;
        return float4(mix(bottom, top, t), 1.0);
    }

    // Thick line pipeline: vertices are pre-expanded NDC positions (from world-space
    // line segments on the CPU). The vertex shader passes them straight through with
    // w=1 (no view/proj transform). Color comes from a shared constant buffer.
    vertex ThickLineVOut thickLine_v(ThickLineIn in [[stage_in]],
                                     constant float3 &color [[buffer(3)]]) {
        ThickLineVOut o;
        o.position = float4(in.position, 1.0);
        o.color = color;
        return o;
    }
    fragment float4 thickLine_f(ThickLineVOut in [[stage_in]], constant FrameData &f [[buffer(2)]]) {
        return float4(in.color, f.opacity);
    }

    // Textured-quad pipeline: world-space position (w=1, view/proj applied),
    // uv passed straight through. The fragment samples an RGBA8 texture with a
    // linear/clamp sampler; alpha 0 fragments are discarded so masked slice
    // samples don't smear across the quad.
    vertex TexQuadVOut texQuad_v(TexQuadIn in [[stage_in]],
                                 constant FrameData &f [[buffer(2)]]) {
        TexQuadVOut o;
        o.position = f.proj * f.view * in.position;
        o.uv = in.uv;
        return o;
    }
    fragment float4 texQuad_f(TexQuadVOut in [[stage_in]],
                              texture2d<float> tex [[texture(0)]],
                              sampler smp [[sampler(0)]]) {
        float4 c = tex.sample(smp, in.uv);
        if (c.a < 1.0/255.0) discard_fragment();
        return c;
    }

    // Background-image pipeline: screen-space NDC quad (no view/proj transform),
    // uv passed straight through. Drawn first with depth write disabled so the
    // image sits behind all geometry. The fragment samples an RGBA8 texture with
    // a linear/clamp sampler — the image fully covers the frame (scale-to-cover
    // uv mapping is applied on the CPU when building the quad verts).
    struct BgImageIn { float2 position [[attribute(0)]]; float2 uv [[attribute(1)]]; };
    struct BgImageOut { float4 position [[position]]; float2 uv; };
    vertex BgImageOut bgImage_v(BgImageIn in [[stage_in]]) {
        BgImageOut o; o.position = float4(in.position, 0.0, 1.0); o.uv = in.uv; return o;
    }
    fragment float4 bgImage_f(BgImageOut in [[stage_in]],
                              texture2d<float> tex [[texture(0)]],
                              sampler smp [[sampler(0)]]) {
        return tex.sample(smp, in.uv);
    }

    // Anaglyph merge pipeline: combine two eye textures via per-channel masks.
    // leftMask/rightMask are float4 (xyz = per-channel 0/1 mask, w unused).
    // The merged result is what encode() writes to the target.
    struct MergeIn { float2 position [[attribute(0)]]; float2 uv [[attribute(1)]]; };
    struct MergeOut { float4 position [[position]]; float2 uv; };
    vertex MergeOut merge_v(MergeIn in [[stage_in]]) {
        MergeOut o; o.position = float4(in.position, 0.0, 1.0); o.uv = in.uv; return o;
    }
    fragment float4 merge_f(MergeOut in [[stage_in]],
                            texture2d<float> leftEye [[texture(0)]],
                            texture2d<float> rightEye [[texture(1)]],
                            sampler smp [[sampler(0)]],
                            constant float4 &leftMask [[buffer(1)]],
                            constant float4 &rightMask [[buffer(2)]]) {
        float3 l = leftEye.sample(smp, in.uv).rgb;
        float3 r = rightEye.sample(smp, in.uv).rgb;
        float3 out;
        out.r = l.r * leftMask.r + r.r * rightMask.r;
        out.g = l.g * leftMask.g + r.g * rightMask.g;
        out.b = l.b * leftMask.b + r.b * rightMask.b;
        return float4(out, 1.0);
    }
    """
}
