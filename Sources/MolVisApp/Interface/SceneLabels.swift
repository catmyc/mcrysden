import AppKit
import simd

/// Places the texts that belong to a scene: element symbols, bond lengths, the scale, and the names
/// of the points of the k-path. The window, its exports and the command line all use it.
struct SceneLabels {
    typealias Label = LabelOverlayView.Label

    let scene: Scene
    /// The zone around which the k-path is drawn; nil while none is shown.
    var zone: BZPresentation?
    /// Highlights one point of the k-path.
    var selectedPoint: Int?

    /// Labels for the whole view of a camera, placed in points from its top left corner. `cache`
    /// saves work for the next view of the same scene.
    func place(for camera: Camera, in size: SIMD2<Float>, cache: inout LabelCache) -> [Label] {
        guard let projection = LabelProjection(camera: camera, viewport: size) else { return [] }
        let bounds = NSRect(x: 0, y: 0, width: CGFloat(size.x), height: CGFloat(size.y))
        var labels: [Label] = []
        if scene.showStructure, scene.showLabels || scene.showBondDistances {
            let texts = cache.texts(of: scene)
            if scene.showLabels {
                for item in texts.symbols {
                    guard let middle = projection.point(item.position) else { continue }
                    let label = Label(symbol: item.text, x: middle.x, y: middle.y, fontScale: item.scale)
                    let size = cache.sizes.size(of: label)
                    labels.append(label.shifted(x: -size.width / 2, y: -size.height / 2))
                }
            }
            if scene.showBondDistances {
                labels += bondLengths(texts.bondLengths, projection, in: bounds, &cache.sizes)
            }
        }
        if scene.showScaleIndicator, let bar = scaleBar(camera, size, in: bounds) { labels.append(bar) }
        if let zone { labels += pathPoints(zone, projection, in: bounds, &cache.sizes) }
        return labels
    }

    /// The labels of a picture without a window. It shows what the window shows after opening the
    /// file: the highlighted point and other passing states are missing.
    static func forPicture(of scene: Scene, camera: Camera?, size: CGSize) -> [Label] {
        var labels = SceneLabels(scene: scene)
        if scene.isCrystal, scene.showBrillouinZone, !scene.kPathPoints.isEmpty, let cell = scene.cell,
           let zone = BrillouinZone.build(cell: cell, atoms: scene.baseAtoms) {
            let placed = BZPresentation(bz: zone, scene: scene)
            if placed.inv.isFinite, placed.inv > 0 { labels.zone = placed }
        }
        var cache = LabelCache()
        let camera = (camera ?? scene.defaultCamera()).drawn(as: scene.displayMode)
        return labels.place(for: camera, in: SIMD2(Float(size.width), Float(size.height)), cache: &cache)
    }

    // MARK: - Bonds

    /// The first lengths that are in view, each moved inside if it is at the edge. More could not
    /// be read and would slow down every redraw.
    private func bondLengths(_ texts: [LabelCache.Text], _ projection: LabelProjection, in bounds: NSRect,
                             _ sizes: inout LabelSizes) -> [Label] {
        var labels: [Label] = []
        for item in texts where labels.count < 200 {
            guard let middle = projection.point(item.position) else { continue }
            let label = Label(symbol: item.text, x: middle.x - 12, y: middle.y - 12, style: .bondDistance)
            if let moved = SceneLabels.moved(label, into: bounds, size: sizes.size(of: label)) { labels.append(moved) }
        }
        return labels
    }

    // MARK: - Points of the k-path

    /// Every point has its name, also where names overlap. Names of nearer points lie on top, and
    /// the highlighted one lies on top of all.
    private func pathPoints(_ zone: BZPresentation, _ projection: LabelProjection, in bounds: NSRect,
                            _ sizes: inout LabelSizes) -> [Label] {
        var placed: [(label: Label, isSelected: Bool, depth: Float)] = []
        for (index, point) in scene.kPathPoints.prefix(1024).enumerated() {
            let position = zone.world(frac: point.frac)
            guard position.isFinite, let node = projection.node(position) else { continue }
            let isSelected = index == selectedPoint
            let name = point.label.isEmpty ? "K\(index + 1)" : String(point.label.prefix(64))
            let label = Label(symbol: name, x: node.point.x + 6, y: node.point.y - 6,
                              style: isSelected ? .selectedRouteNode : .routeNode)
            let moved = SceneLabels.moved(label, into: bounds, size: sizes.size(of: label), keepsLong: true)
            placed.append((moved ?? label, isSelected, node.depth))
        }
        placed.sort { $0.isSelected != $1.isSelected ? $1.isSelected : $0.depth > $1.depth }
        return placed.map(\.label)
    }

    // MARK: - Scale

    private static let margin: CGFloat = 12

    /// The scale stands in the lower left corner, above the orientation axes if they are shown.
    /// There is none in a view that is too small for it.
    private func scaleBar(_ camera: Camera, _ size: SIMD2<Float>, in bounds: NSRect) -> Label? {
        guard let scale = ScaleIndicator.make(camera: camera, viewport: size),
              scale.pixelWidth.isFinite, scale.pixelWidth > 0 else { return nil }
        let label = Label(symbol: scale.text, x: 0, y: 0, style: .scaleIndicator,
                          barWidth: CGFloat(scale.pixelWidth), usesLightForeground: hasDarkBackground)
        let rect = LabelOverlayView.drawingRect(for: label)
        let inside = bounds.insetBy(dx: SceneLabels.margin, dy: SceneLabels.margin)
        guard rect.width.isFinite, rect.height.isFinite, rect.width <= inside.width else { return nil }
        var bottom = inside.maxY
        if scene.showAxes {
            let axes = max(72, min(bounds.width, bounds.height) * 0.16)
            bottom = bounds.maxY - 14 - axes - 8
        }
        guard bottom - rect.height >= inside.minY else { return nil }
        return label.shifted(x: inside.minX - rect.minX, y: bottom - rect.maxY)
    }

    /// The scale stands at the bottom, where a gradient has its lower color.
    private var hasDarkBackground: Bool {
        let hex = scene.backgroundType == .gradient_top ? scene.backgroundBottom : scene.background
        guard let color = ColorUtil.hexColor(hex) else { return true }
        return simd_dot(color, SIMD3(0.2126, 0.7152, 0.0722)) < 0.5
    }

    // MARK: - Edges

    /// Moves a label by as little as possible so that all of it is inside. A label that is longer
    /// than the view starts at its left edge, or is left out.
    static func moved(_ label: Label, into bounds: NSRect, size: CGSize, keepsLong: Bool = false) -> Label? {
        let rect = LabelOverlayView.drawingRect(for: label, measuredSize: size)
        let fits = rect.width <= bounds.width && rect.height <= bounds.height
        guard fits || keepsLong, rect.minX.isFinite, rect.minY.isFinite else { return nil }
        let x = max(min(rect.minX, bounds.maxX - rect.width), bounds.minX)
        let y = max(min(rect.minY, bounds.maxY - rect.height), bounds.minY)
        return label.shifted(x: x - rect.minX, y: y - rect.minY)
    }
}

private extension LabelOverlayView.Label {
    func shifted(x: CGFloat, y: CGFloat) -> LabelOverlayView.Label {
        LabelOverlayView.Label(symbol: symbol, x: self.x + x, y: self.y + y, style: style, barWidth: barWidth,
                               usesLightForeground: usesLightForeground, fontScale: fontScale)
    }
}

/// What stays the same while only the camera moves.
struct LabelCache {
    /// A text and where it belongs in the scene.
    struct Text {
        let text: String
        let position: SIMD3<Float>
        var scale: CGFloat = 1
    }

    /// Lengths beyond this number are not worked out.
    private static let maxBonds = 10_000

    var sizes = LabelSizes()
    private var source: Scene?
    private var texts: (symbols: [Text], bondLengths: [Text]) = ([], [])

    /// The texts of all atoms and bonds as they are drawn, with the copies on the borders of a cell.
    mutating func texts(of scene: Scene) -> (symbols: [Text], bondLengths: [Text]) {
        if let source, source.shows(sameTextsAs: scene) { return texts }
        let shown = scene.displayedAtoms()
        texts.symbols = !scene.showLabels ? [] : shown.map { item in
            let element = scene.atoms[item.atom].atomicNumber
            let own = scene.elementOverrides[element]
            return Text(text: own?.labelOverride ?? ElementTable.symbol(element), position: item.position,
                        scale: CGFloat(own?.fontScale ?? 1))
        }
        let bonds = scene.showBondDistances ? scene.displayedBonds(between: shown) : []
        texts.bondLengths = bonds.prefix(LabelCache.maxBonds).compactMap { bond in
            let ends = (shown[bond.first].position, shown[bond.second].position)
            let length = simd_distance(ends.0, ends.1)
            guard length.isFinite, length > 1e-6 else { return nil }
            return Text(text: String(format: "%.2f Å", length), position: (ends.0 + ends.1) / 2)
        }
        source = scene
        return texts
    }
}

private extension Scene {
    /// Arrays that share their storage are equal without a look at their elements.
    func shows(sameTextsAs other: Scene) -> Bool {
        atoms == other.atoms && bonds == other.bonds && cell == other.cell && periodicDim == other.periodicDim
            && isCrystal == other.isCrystal && superCell == other.superCell && slab == other.slab
            && clipPlane == other.clipPlane && repetitionMode == other.repetitionMode
            && showLabels == other.showLabels && showBondDistances == other.showBondDistances
            && elementOverrides == other.elementOverrides
    }
}
