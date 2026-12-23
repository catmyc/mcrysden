/// The Metal source compiled at run time, because the executable has no metallib
/// it could rely on. `Shaders.metal` is an old copy that is not part of the build.
extension Renderer {
    static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    // MARK: Shared with Swift

    // Must match the Swift struct byte for byte.
    struct FrameData { float4x4 view; float4x4 proj; float ambient; float diffuse; float specular; float shininess; float3 eyePos; float lineWidth; float opacity; float depthCueingStrength; float fogNear; float fogFar; float aoStrength; float shadowStrength; float3 backgroundColor; };

    // The first light is the brightest one and casts the shadows. `shadowMatrix` turns a
    // point into its place on the shadow map; there is none if `shadowPixel` is 0.
    struct Light { float4 direction; float4 color; };
    struct Lights { float4x4 shadowMatrix; float count; float shadowPixel; float2 unused; Light list[6]; };

    struct StructureStyle { float radiusScale; float minimumRadius; float bondRadius; float usesBondColor; float4 bondColor; float usesOcclusion; };
    struct LineStyle { float4 color; float2 viewport; float width; float minimumDisc; };
    struct SolidInstance { float4x4 model; float4 color; };
    struct MeshVertex { packed_float3 position; packed_float3 normal; packed_float3 color; };

    // MARK: Helpers

    // Unit vector from a point to the viewer. An orthographic projection leaves
    // w at 1 and looks along the same direction everywhere.
    static float3 towardViewer(float3 point, constant FrameData &f) {
        if (f.proj[2][3] == 0.0) return float3(f.view[0][2], f.view[1][2], f.view[2][2]);
        return normalize(f.eyePos - point);
    }

    // The share of the first light that reaches a point. The average over 5 x 5 pixels of
    // the shadow map gives soft borders.
    static float reachingLight(float3 worldPos, float3 normal, constant FrameData &f, constant Lights &lights,
                               depth2d<float> shadowMap) {
        if (lights.shadowPixel <= 0.0) return 1.0;
        constexpr sampler nearby(filter::linear, address::clamp_to_edge, compare_func::less_equal);
        // Seen from slightly above, a surface does not shadow itself.
        float3 above = worldPos + 3.0 * lights.shadowPixel * normal;
        float3 place = (lights.shadowMatrix * float4(above, 1.0)).xyz;
        float pixel = 1.0 / float(shadowMap.get_width());
        float reached = 0.0;
        for (int y = -2; y <= 2; y++) {
            for (int x = -2; x <= 2; x++) {
                reached += shadowMap.sample_compare(nearby, place.xy + float2(x, y) * pixel, place.z);
            }
        }
        return mix(1.0, reached / 25.0, f.shadowStrength);
    }

    // Blinn-Phong shading of every solid. A specular weight of 0 is fully matte. Of the
    // light from all sides, neighbors take the share `covered`.
    static float3 shade(float3 albedo, float3 normal, float3 worldPos, float covered, constant FrameData &f,
                        constant Lights &lights, depth2d<float> shadowMap) {
        float3 N = normalize(normal);
        float3 V = towardViewer(worldPos, f);
        float3 matte = float3(f.ambient);
        float3 shine = float3(0.0);
        for (int i = 0; i < int(lights.count); i++) {
            float3 L = lights.list[i].direction.xyz;
            float3 light = lights.list[i].color.rgb;
            float facing = max(dot(N, L), 0.0);
            if (i == 0 && facing > 0.0) light *= reachingLight(worldPos, N, f, lights, shadowMap);
            matte += light * f.diffuse * facing;
            if (f.shininess > 0.0) shine += light * pow(max(dot(N, normalize(L + V)), 0.0), f.shininess);
        }
        // Some light finds its way into the deepest gap, so nothing turns black.
        float hidden = 0.85 * (1.0 - exp(-1.5 * max(covered, 0.0)));
        return clamp(albedo * matte * (1.0 - f.aoStrength * hidden) + f.specular * shine, 0.0, 1.0);
    }

    // Depth cueing: distant points fade towards the background.
    static float3 applyFog(float3 color, float3 worldPos, constant FrameData &f) {
        if (f.depthCueingStrength <= 0.0) return color;
        float depth = -(f.view * float4(worldPos, 1.0)).z;
        float fog = clamp((depth - f.fogNear) / (f.fogFar - f.fogNear), 0.0, 1.0);
        return mix(color, f.backgroundColor, fog * f.depthCueingStrength);
    }

    // MARK: Atoms and bonds

    // The position is invariant because a see-through structure is drawn twice and
    // both passes must produce the same depth.
    struct SolidOut {
        float4 position [[position, invariant]];
        float3 worldPos;
        float3 normal;
        float3 color [[flat]];
        float4 occlusion [[flat]];   // see AmbientOcclusion.swift
    };

    // An atom shows only the half of its sphere that faces the viewer, so the mesh
    // needs few triangles and its rim is exactly the visible outline. A mesh vertex
    // holds the cosine and sine around the view axis, how far it lies between the
    // middle (0) and the rim (1), and a factor that centres the many-sided rim on
    // the true circle.
    vertex SolidOut atom_v(uint vid [[vertex_id]], uint iid [[instance_id]],
                           constant float4 *mesh [[buffer(0)]],
                           const device float4 *atoms [[buffer(1)]],
                           constant FrameData &f [[buffer(2)]],
                           constant StructureStyle &style [[buffer(3)]],
                           const device float4 *colors [[buffer(4)]],
                           const device float4 *occlusion [[buffer(5)]]) {
        float4 atom = atoms[iid];
        float4 m = mesh[vid];
        float radius = max(atom.w * style.radiusScale, style.minimumRadius);
        float3 front = towardViewer(atom.xyz, f);
        float3 side = normalize(cross(float3(f.view[0][1], f.view[1][1], f.view[2][1]), front));
        float3 up = cross(front, side);
        // Close to the viewer less than half of a sphere is visible.
        float rim = M_PI_2_F;
        if (f.proj[2][3] != 0.0) rim = acos(clamp(radius / distance(f.eyePos, atom.xyz), 0.0, 0.99));
        float angle = m.z * rim;
        float3 normal = cos(angle) * front + sin(angle) * (m.x * side + m.y * up);
        SolidOut o;
        o.worldPos = atom.xyz + radius * m.w * normal;
        o.normal = normal;
        o.color = colors[iid].rgb;
        o.occlusion = style.usesOcclusion > 0.0 ? occlusion[iid] : float4(0.0);
        o.position = f.proj * f.view * float4(o.worldPos, 1.0);
        return o;
    }

    struct BondOut {
        float4 position [[position, invariant]];
        float3 worldPos;
        float3 normal;
        float3 color [[flat]];
        float3 otherColor [[flat]];
        float split [[flat]];   // where the second color starts, as a share of the length
        float along;
        float4 occlusion;
    };

    // The colors of both ends of a bond and where they meet. The fourth component of
    // an atom's color is its covalent radius, which decides on the share of each atom.
    struct BondColors { float3 first; float3 second; float split; };

    static BondColors bondColors(uint2 ends, const device float4 *colors, constant StructureStyle &style) {
        float4 a = colors[ends.x], b = colors[ends.y];
        float both = a.w + b.w;
        BondColors c;
        c.first = style.usesBondColor > 0.0 ? style.bondColor.rgb : a.rgb;
        c.second = style.usesBondColor > 0.0 ? style.bondColor.rgb : b.rgb;
        c.split = both > 0.0 ? a.w / both : 0.5;
        return c;
    }

    // A bond is the half of a cylinder that faces the viewer. Its ends lie inside
    // the two atoms, so it needs no caps. A mesh vertex holds the cosine and sine of
    // the angle from the facing direction and the end it belongs to (0 or 1).
    vertex BondOut bond_v(uint vid [[vertex_id]], uint iid [[instance_id]],
                           constant float4 *mesh [[buffer(0)]],
                           const device float4 *atoms [[buffer(1)]],
                           constant FrameData &f [[buffer(2)]],
                           constant StructureStyle &style [[buffer(3)]],
                           const device float4 *colors [[buffer(4)]],
                           const device float4 *occlusion [[buffer(5)]],
                           const device uint2 *bonds [[buffer(6)]]) {
        uint2 ends = bonds[iid];
        float4 m = mesh[vid];
        float3 a = atoms[ends.x].xyz;
        float3 b = atoms[ends.y].xyz;
        float3 axis = normalize(b - a);
        float3 side = cross(axis, towardViewer((a + b) * 0.5, f));
        // Seen exactly end-on the bond is hidden by its atoms.
        side = length_squared(side) > 1e-10 ? normalize(side) : float3(0.0);
        float3 normal = m.x * cross(side, axis) + m.y * side;
        BondColors c = bondColors(ends, colors, style);
        BondOut o;
        o.worldPos = mix(a, b, m.z) + style.bondRadius * normal;
        o.normal = normal;
        o.color = c.first;
        o.otherColor = c.second;
        o.split = c.split;
        o.along = m.z;
        o.occlusion = style.usesOcclusion > 0.0 ? mix(occlusion[ends.x], occlusion[ends.y], m.z) : float4(0.0);
        o.position = f.proj * f.view * float4(o.worldPos, 1.0);
        return o;
    }

    fragment float4 solid_f(SolidOut in [[stage_in]], constant FrameData &f [[buffer(2)]],
                            constant Lights &lights [[buffer(3)]], depth2d<float> shadowMap [[texture(1)]]) {
        float covered = in.occlusion.w + dot(in.occlusion.xyz, normalize(in.normal));
        float3 color = shade(in.color, in.normal, in.worldPos, covered, f, lights, shadowMap);
        return float4(applyFog(color, in.worldPos, f), f.opacity);
    }

    fragment float4 bond_f(BondOut in [[stage_in]], constant FrameData &f [[buffer(2)]],
                           constant Lights &lights [[buffer(3)]], depth2d<float> shadowMap [[texture(1)]]) {
        // One pixel of transition keeps the border between the colors smooth.
        float share = clamp((in.along - in.split) / max(fwidth(in.along), 1e-6) + 0.5, 0.0, 1.0);
        float covered = in.occlusion.w + dot(in.occlusion.xyz, normalize(in.normal));
        float3 color = shade(mix(in.color, in.otherColor, share), in.normal, in.worldPos, covered, f, lights, shadowMap);
        return float4(applyFog(color, in.worldPos, f), f.opacity);
    }

    // MARK: Meshes

    // Shapes placed by a matrix (the orientation axes). The normal needs the
    // cofactor matrix because shafts and heads are scaled differently per axis.
    vertex SolidOut solid_v(uint vid [[vertex_id]], uint iid [[instance_id]],
                            const device MeshVertex *mesh [[buffer(0)]],
                            constant SolidInstance *instances [[buffer(1)]],
                            constant FrameData &f [[buffer(2)]]) {
        float4x4 model = instances[iid].model;
        float3 x = model[0].xyz, y = model[1].xyz, z = model[2].xyz;
        float3 n = mesh[vid].normal;
        SolidOut o;
        o.worldPos = (model * float4(float3(mesh[vid].position), 1.0)).xyz;
        o.normal = normalize(cross(y, z) * n.x + cross(z, x) * n.y + cross(x, y) * n.z);
        o.color = instances[iid].color.rgb;
        o.occlusion = float4(0.0);
        o.position = f.proj * f.view * float4(o.worldPos, 1.0);
        return o;
    }

    struct SurfaceOut {
        float4 position [[position, invariant]];
        float3 worldPos;
        float3 normal;
        float3 color;
    };

    vertex SurfaceOut surface_v(uint vid [[vertex_id]],
                                const device MeshVertex *mesh [[buffer(0)]],
                                constant FrameData &f [[buffer(2)]]) {
        MeshVertex v = mesh[vid];
        SurfaceOut o;
        o.worldPos = v.position;
        o.normal = v.normal;
        o.color = v.color;
        o.position = f.proj * f.view * float4(o.worldPos, 1.0);
        return o;
    }

    // A polyhedron takes the color of the atom inside it.
    struct PolyhedronVertex { packed_float3 position; packed_float3 normal; uint atom; };

    vertex SurfaceOut polyhedron_v(uint vid [[vertex_id]],
                                   const device PolyhedronVertex *mesh [[buffer(0)]],
                                   constant FrameData &f [[buffer(2)]],
                                   const device float4 *colors [[buffer(4)]]) {
        PolyhedronVertex v = mesh[vid];
        SurfaceOut o;
        o.worldPos = v.position;
        o.normal = v.normal;
        o.color = colors[v.atom].rgb;
        o.position = f.proj * f.view * float4(o.worldPos, 1.0);
        return o;
    }

    // Cut surfaces show their inner side as well, so both sides are lit alike.
    fragment float4 surface_f(SurfaceOut in [[stage_in]], constant FrameData &f [[buffer(2)]],
                              constant Lights &lights [[buffer(3)]], depth2d<float> shadowMap [[texture(1)]]) {
        float3 normal = dot(in.normal, towardViewer(in.worldPos, f)) < 0.0 ? -in.normal : in.normal;
        float3 color = shade(in.color, normal, in.worldPos, 0.0, f, lights, shadowMap);
        return float4(applyFog(color, in.worldPos, f), f.opacity);
    }

    // MARK: Lines

    // Metal draws lines one pixel wide, so every segment becomes a rectangle with
    // round, soft-edged ends that is measured in pixels.
    struct LineOut {
        float4 position [[position]];
        float3 color [[flat]];
        float3 otherColor [[flat]];
        float3 worldPos;
        float2 offset [[center_no_perspective]];   // along and across, from the first end
        float split [[flat]];                      // where the other color starts
        float length [[flat]];
        float halfWidth [[flat]];
    };

    static LineOut lineCorner(float3 from, float3 to, uint corner, float width, float2 viewport,
                              constant FrameData &f) {
        LineOut o;
        float4 a = f.proj * f.view * float4(from, 1.0);
        float4 b = f.proj * f.view * float4(to, 1.0);
        bool atEnd = corner >= 2;
        o.color = float3(0.0);
        o.otherColor = float3(0.0);
        o.split = 0.0;
        o.worldPos = atEnd ? to : from;
        o.halfWidth = width * 0.5 + 0.25;   // a soft edge makes a line look thinner
        // Cut off the part behind the viewer; drop segments that lie there entirely.
        const float nearest = 0.05;
        if (max(a.w, b.w) < nearest) {
            o.position = float4(0.0, 0.0, -1.0, 1.0);
            o.offset = float2(0.0);
            o.length = 0.0;
            return o;
        }
        if (a.w < nearest) a = mix(a, b, (nearest - a.w) / (b.w - a.w));
        if (b.w < nearest) b = mix(b, a, (nearest - b.w) / (a.w - b.w));
        float2 pixels = viewport * 0.5;
        float2 span = (b.xy / b.w - a.xy / a.w) * pixels;
        o.length = length(span);
        float2 along = o.length > 1e-4 ? span / o.length : float2(1.0, 0.0);
        float reach = o.halfWidth + 1.0;
        float across = (corner & 1) ? reach : -reach;
        o.offset = float2(atEnd ? o.length + reach : -reach, across);
        float2 shift = along * (atEnd ? reach : -reach) + float2(-along.y, along.x) * across;
        o.position = atEnd ? b : a;
        o.position.xy += shift / pixels * o.position.w;
        return o;
    }

    static float lineCoverage(LineOut in) {
        float beyond = max(max(-in.offset.x, in.offset.x - in.length), 0.0);
        return clamp(in.halfWidth + 0.5 - length(float2(beyond, in.offset.y)), 0.0, 1.0);
    }

    vertex LineOut line_v(uint vid [[vertex_id]], uint iid [[instance_id]],
                          const device float3 *points [[buffer(0)]],
                          constant FrameData &f [[buffer(2)]],
                          constant LineStyle &style [[buffer(3)]]) {
        LineOut o = lineCorner(points[iid * 2], points[iid * 2 + 1], vid, style.width, style.viewport, f);
        o.color = style.color.rgb;
        o.otherColor = o.color;
        return o;
    }

    fragment float4 line_f(LineOut in [[stage_in]], constant FrameData &f [[buffer(2)]]) {
        float coverage = lineCoverage(in);
        if (coverage <= 0.0) discard_fragment();
        float3 color = mix(in.color, in.otherColor, clamp(in.offset.x - in.split + 0.5, 0.0, 1.0));
        return float4(applyFog(color, in.worldPos, f), coverage * f.opacity);
    }

    // MARK: Flat display modes

    vertex LineOut flatBond_v(uint vid [[vertex_id]], uint iid [[instance_id]],
                              const device float4 *atoms [[buffer(1)]],
                              constant FrameData &f [[buffer(2)]],
                              constant StructureStyle &style [[buffer(3)]],
                              const device float4 *colors [[buffer(4)]],
                              const device uint2 *bonds [[buffer(6)]],
                              constant LineStyle &line [[buffer(7)]]) {
        uint2 ends = bonds[iid];
        LineOut o = lineCorner(atoms[ends.x].xyz, atoms[ends.y].xyz, vid, line.width, line.viewport, f);
        BondColors c = bondColors(ends, colors, style);
        o.color = c.first;
        o.otherColor = c.second;
        o.split = c.split * o.length;
        return o;
    }

    struct DiscOut {
        float4 position [[position]];
        float3 color [[flat]];
        float3 worldPos [[flat]];
        float2 offset;
        float radius [[flat]];
    };

    // The disc of a flat atom takes the depth of the front of its sphere, so it
    // covers the ends of its bonds and everything that lies behind the atom.
    vertex DiscOut disc_v(uint vid [[vertex_id]], uint iid [[instance_id]],
                          const device float4 *atoms [[buffer(1)]],
                          constant FrameData &f [[buffer(2)]],
                          constant StructureStyle &style [[buffer(3)]],
                          const device float4 *colors [[buffer(4)]],
                          constant LineStyle &line [[buffer(7)]]) {
        float4 atom = atoms[iid];
        float radius = max(atom.w * style.radiusScale, style.bondRadius);
        float4 center = f.proj * f.view * float4(atom.xyz + radius * towardViewer(atom.xyz, f), 1.0);
        float pixelsPerUnit = f.proj[1][1] * line.viewport.y * 0.5 / center.w;
        DiscOut o;
        o.radius = max(atom.w * style.radiusScale * pixelsPerUnit, line.minimumDisc);
        float2 corner = float2(vid & 1, vid >> 1) * 2.0 - 1.0;
        o.offset = corner * (o.radius + 1.0);
        o.position = center;
        o.position.xy += o.offset / (line.viewport * 0.5) * center.w;
        o.color = colors[iid].rgb;
        o.worldPos = atom.xyz;
        return o;
    }

    fragment float4 disc_f(DiscOut in [[stage_in]], constant FrameData &f [[buffer(2)]]) {
        float coverage = clamp(in.radius + 0.5 - length(in.offset), 0.0, 1.0);
        if (coverage <= 0.0) discard_fragment();
        return float4(applyFog(in.color, in.worldPos, f), coverage * f.opacity);
    }

    // MARK: Textured rectangles

    struct ImageOut { float4 position [[position]]; float2 uv; };

    // Slices and the colour plane: four corners in world space.
    vertex ImageOut quad_v(uint vid [[vertex_id]], constant float4 *corners [[buffer(0)]],
                           constant FrameData &f [[buffer(2)]]) {
        ImageOut o;
        o.position = f.proj * f.view * corners[vid];
        o.uv = float2(vid & 1, vid >> 1);
        return o;
    }

    fragment float4 quad_f(ImageOut in [[stage_in]], texture2d<float> image [[texture(0)]],
                           sampler smooth [[sampler(0)]]) {
        float4 color = image.sample(smooth, in.uv);
        if (color.a < 1.0 / 255.0) discard_fragment();   // samples outside the grid
        return color;
    }

    // MARK: Full-screen passes

    // `crop` holds the left, top, right and bottom edge of the image part to show.
    // Texture rows run downwards, the screen upwards.
    vertex ImageOut screen_v(uint vid [[vertex_id]], constant float4 &crop [[buffer(0)]]) {
        float2 corner = float2(vid & 1, vid >> 1);
        ImageOut o;
        o.position = float4(corner * 2.0 - 1.0, 1.0, 1.0);
        o.uv = mix(crop.xy, crop.zw, float2(corner.x, 1.0 - corner.y));
        return o;
    }

    fragment float4 gradient_f(ImageOut in [[stage_in]], constant float3 &top [[buffer(1)]],
                               constant float3 &bottom [[buffer(2)]]) {
        return float4(mix(top, bottom, in.uv.y), 1.0);
    }

    fragment float4 image_f(ImageOut in [[stage_in]], texture2d<float> image [[texture(0)]],
                            sampler smooth [[sampler(0)]]) {
        return image.sample(smooth, in.uv);
    }

    // Combines the two views of an anaglyph; the masks pick each view's channels.
    fragment float4 merge_f(ImageOut in [[stage_in]],
                            texture2d<float> left [[texture(0)]], texture2d<float> right [[texture(1)]],
                            sampler smooth [[sampler(0)]],
                            constant float3 &leftMask [[buffer(1)]], constant float3 &rightMask [[buffer(2)]]) {
        float3 color = left.sample(smooth, in.uv).rgb * leftMask + right.sample(smooth, in.uv).rgb * rightMask;
        return float4(color, 1.0);
    }
    """
}
