import AppKit
import MetalKit
import simd
import SwiftUI
import UniformTypeIdentifiers

/// Projection of atom, bond, route and scale labels into the overlay.
extension MainWindowController {
    /// Project atom and persistent reciprocal-route labels. Route labels are a
    /// separate layer: hiding atom labels must not hide a visible BZ route.
    func updateLabels() {
        if !state.editKPathOnBZ {
            reciprocalHoverCandidate = nil
            reciprocalHoverCursor = nil
        }

        guard let viewport = labelViewport(for: canvas.bounds.size) else {
            reciprocalHoverCandidate = nil
            reciprocalHoverCursor = nil
            canvas.invalidateReciprocalAccessibilityFocus()
            labelOverlay.labels = []
            return
        }
        let cam = renderCamera()
        guard (try? Camera.validated(cam)) != nil else {
            reciprocalHoverCandidate = nil
            reciprocalHoverCursor = nil
            canvas.invalidateReciprocalAccessibilityFocus()
            labelOverlay.labels = []
            return
        }

        var labels = persistentLabels(viewport: viewport, camera: cam)
        if let tooltip = reciprocalTooltipLabel() {
            labels.append(tooltip)
        }
        labelOverlay.labels = labels
    }

    /// Generate only persistent labels for an explicit render viewport. This is
    /// also used by export, where the live canvas may have a different aspect.
    func persistentLabels(viewport: SIMD2<Float>, camera: Camera) -> [LabelOverlayView.Label] {
        guard validReciprocalViewport(viewport),
              (try? Camera.validated(camera)) != nil else { return [] }

        var labels: [LabelOverlayView.Label] = []
        if scene.showLabels {
            labels += scene.atoms.compactMap { atom in
                guard let projected = projectLabelPoint(atom.coord, camera: camera, viewport: viewport) else {
                    return nil
                }
                return LabelOverlayView.Label(symbol: ElementTable.symbol(atom.atomicNumber),
                                              x: projected.x - 10, y: projected.y - 12)
            }
        }

        // Live bond-distance labels: distance text above each projected bond
        // midpoint. Bounded and deterministic (bond order); follows the atom
        // label layer so hiding atom labels must not hide bond distances.
        if scene.showBondDistances {
            labels += Self.bondDistanceLabels(scene: scene, camera: camera, viewport: viewport)
        }

        // Scale indicators are viewport labels rather than scene geometry. Build
        // them from the same validated camera/viewport used for atom/route labels
        // so the live overlay and export projection stay identical. The canvas
        // visibility check deliberately suppresses this layer for graph views.
        if scene.showScaleIndicator, !canvas.isHidden,
           let indicator = ScaleIndicator.make(camera: camera, viewport: viewport) {
            let pixelWidth = CGFloat(indicator.pixelWidth)
            let text = indicator.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if indicator.lengthAngstrom.isFinite, indicator.lengthAngstrom > 0,
               pixelWidth.isFinite, pixelWidth > 0,
               !text.isEmpty {
                let raw = LabelOverlayView.Label(
                    symbol: text,
                    x: 0,
                    y: 0,
                    style: .scaleIndicator,
                    barWidth: pixelWidth,
                    usesLightForeground: scaleIndicatorUsesLightForeground())
                if let placed = positionedScaleIndicatorLabel(raw,
                                                               in: NSRect(x: 0, y: 0,
                                                                          width: CGFloat(viewport.x),
                                                                          height: CGFloat(viewport.y)),
                                                               avoidOrientationGizmo: scene.showAxes) {
                    labels.append(placed)
                }
            }
        }

        let routeVisible = !canvas.isHidden && scene.isCrystal && scene.showBrillouinZone
        if routeVisible, !scene.kPathPoints.isEmpty {
            synchronizeRouteLabelMeasurementCache()
            let (candidates, presentation) = editorLandmarks()
            guard let presentation, validBZPresentation(presentation) else { return labels }
            _ = candidates // The cache is intentionally shared with picking/framing.
            let selected = selectedRouteNodeIndex ?? renderer?.selectedKPathNode
            let labelBounds = NSRect(x: 0, y: 0, width: CGFloat(viewport.x), height: CGFloat(viewport.y))
            var projected: [(index: Int, label: LabelOverlayView.Label, rect: NSRect, selected: Bool, depth: Float)] = []
            for (index, point) in scene.kPathPoints.prefix(1024).enumerated() {
                guard finite(point.frac),
                      let proj = Self.projectRouteLabelPoint(presentation.world(frac: point.frac),
                                                             camera: camera, viewport: viewport) else {
                    continue
                }
                let isSelected = selected == index
                let style: LabelOverlayView.Label.Style = isSelected ? .selectedRouteNode : .routeNode
                let symbol = point.label.isEmpty ? "K\(index + 1)" : String(point.label.prefix(64))
                let rawLabel = LabelOverlayView.Label(symbol: symbol,
                                                      x: proj.point.x + 6, y: proj.point.y - 6,
                                                      style: style)
                let measuredSize = measuredRouteLabelSize(text: symbol, style: style)
                let label = Self.clampedRouteLabel(rawLabel, in: labelBounds, measuredSize: measuredSize)
                projected.append((index, label,
                                  LabelOverlayView.drawingRect(for: label, measuredSize: measuredSize),
                                  isSelected, proj.depth))
            }

            // Draw EVERY route label. No label is dropped for overlapping a
            // neighbour (that made labels vanish during rotation). Instead the
            // labels are layered by view depth so points nearer the camera draw
            // on top of farther ones, and the sidebar-selected node always draws
            // on top. This keeps the depth ordering consistent with the 3D view
            // while never hiding a label automatically.
            let ordered = projected.sorted { lhs, rhs in
                if lhs.selected != rhs.selected { return rhs.selected }
                return lhs.depth > rhs.depth
            }
            for item in ordered {
                labels.append(item.label)
            }
        }
        return labels
    }

    /// Generate bond-distance labels for the given scene/camera/viewport.
    /// Each displayed bond contributes one label at its projected midpoint,
    /// formatted with an explicit Å unit. Labels are translated to fit inside
    /// the viewport edges (skipped if they cannot fit). Bond labels are hidden
    /// when the structure itself is hidden so they do not float over an empty
    /// cell frame / axes. The total is bounded by `maxLabels`.
    static func bondDistanceLabels(scene: Scene, camera: Camera,
                                   viewport: SIMD2<Float>,
                                   maxLabels: Int = 200,
                                   maxInspectedBonds: Int = 10_000) -> [LabelOverlayView.Label] {
        guard maxLabels > 0 else { return [] }
        guard maxInspectedBonds > 0 else { return [] }
        guard scene.showStructure else { return [] }
        let atoms = scene.atoms
        guard !atoms.isEmpty, !scene.bonds.isEmpty else { return [] }
        guard viewport.x.isFinite, viewport.y.isFinite, viewport.x > 0, viewport.y > 0 else { return [] }

        var labels: [LabelOverlayView.Label] = []
        labels.reserveCapacity(min(scene.bonds.count, maxLabels))
        let bounds = NSRect(x: 0, y: 0, width: CGFloat(viewport.x), height: CGFloat(viewport.y))
        // scene.bonds.prefix is itself overflow-safe: it stops at the cap even
        // when every inspected bond is invalid or offscreen, so an ordinary
        // supercell (thousands of bonds) cannot spin in the inner loop.
        let inspectLimit = min(scene.bonds.count, maxInspectedBonds)
        for bond in scene.bonds.prefix(inspectLimit) {
            guard labels.count < maxLabels else { break }
            guard bond.i >= 0, bond.i < atoms.count,
                  bond.j >= 0, bond.j < atoms.count else { continue }
            guard let displacement = scene.directBondDisplacement(for: bond) else { continue }
            let a = atoms[bond.i].coord
            // Bond records with a zero image connect two explicitly displayed
            // atoms, so labels use their direct endpoint displacement. Periodic-
            // only records are omitted rather than floating over a hidden image.
            let distance = simd_length(displacement)
            guard distance.isFinite, distance > 1e-6 else { continue }
            let midpoint = a + displacement * 0.5
            guard let screen = projectPoint(midpoint, camera: camera, viewport: viewport) else {
                continue
            }
            let text = String(format: "%.2f Å", distance)
            let label = LabelOverlayView.Label(symbol: text,
                                               x: screen.x - 12, y: screen.y - 12,
                                               style: .bondDistance)
            let rect = LabelOverlayView.drawingRect(for: label)
            // Skip the label entirely if it cannot fit on screen.
            guard rect.width <= bounds.width, rect.height <= bounds.height else { continue }
            // Translate the complete drawing rect inside every viewport edge.
            // Clamp the rect's origin within bounds, then derive the label
            // origin from the clamped rect (label.x/y is the text origin,
            // which sits at rect.origin + padding).
            let clampedX = min(max(rect.minX, bounds.minX), bounds.maxX - rect.width)
            let clampedY = min(max(rect.minY, bounds.minY), bounds.maxY - rect.height)
            let dx = clampedX - rect.minX
            let dy = clampedY - rect.minY
            labels.append(LabelOverlayView.Label(symbol: text,
                                                 x: label.x + dx, y: label.y + dy,
                                                 style: .bondDistance))
        }
        return labels
    }

    /// Select a light or dark scale foreground from the color visible at the
    /// bottom of the active viewport. A gradient uses its bottom stop; a solid
    /// background uses the ordinary scene background.
    func scaleIndicatorUsesLightForeground() -> Bool {
        let hex = scene.backgroundType == .gradient_top
            ? scene.backgroundBottom
            : scene.background
        var value = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("#") { value.removeFirst() }
        guard value.count == 6, let rgb = UInt32(value, radix: 16) else {
            // The renderer's invalid-hex fallback is black, so prefer white.
            return true
        }
        let red = Double((rgb >> 16) & 0xFF) / 255.0
        let green = Double((rgb >> 8) & 0xFF) / 255.0
        let blue = Double(rgb & 0xFF) / 255.0
        let luminance = 0.2126 * red + 0.7152 * green + 0.0722 * blue
        return luminance < 0.5
    }

    /// Position a scale label at the bottom-left while keeping its complete
    /// text/bar/tick rectangle inside the viewport. The orientation gizmo's
    /// bottom-right footprint gets a small exclusion gap when axes are shown.
    func positionedScaleIndicatorLabel(
        _ label: LabelOverlayView.Label,
        in bounds: NSRect,
        avoidOrientationGizmo: Bool
    ) -> LabelOverlayView.Label? {
        guard label.style == .scaleIndicator,
              bounds.minX.isFinite, bounds.minY.isFinite,
              bounds.width.isFinite, bounds.height.isFinite,
              bounds.width > 0, bounds.height > 0 else { return nil }
        let margin: CGFloat = 12
        let rect = LabelOverlayView.drawingRect(for: label)
        guard rect.minX.isFinite, rect.minY.isFinite,
              rect.width.isFinite, rect.height.isFinite,
              rect.width > 0, rect.height > 0,
              rect.width <= bounds.width - 2 * margin,
              rect.height <= bounds.height - 2 * margin else { return nil }

        var target = NSRect(x: bounds.minX + margin,
                            y: bounds.maxY - margin - rect.height,
                            width: rect.width,
                            height: rect.height)

        if avoidOrientationGizmo {
            let gizmoSize = max(72, min(bounds.width, bounds.height) * 0.16)
            let gizmoMargin: CGFloat = 14
            let gizmo = NSRect(x: bounds.maxX - gizmoSize - gizmoMargin,
                               y: bounds.maxY - gizmoSize - gizmoMargin,
                               width: gizmoSize,
                               height: gizmoSize)
            let gap: CGFloat = 8
            if target.insetBy(dx: -gap, dy: -gap).intersects(gizmo) {
                let liftedMinY = gizmo.minY - gap - rect.height
                guard liftedMinY >= bounds.minY + margin else { return nil }
                target.origin.y = liftedMinY
            }
        }

        guard target.minX >= bounds.minX,
              target.maxX <= bounds.maxX,
              target.minY >= bounds.minY,
              target.maxY <= bounds.maxY else { return nil }
        return LabelOverlayView.Label(
            symbol: label.symbol,
            x: label.x + target.minX - rect.minX,
            y: label.y + target.minY - rect.minY,
            style: label.style,
            barWidth: label.barWidth,
            usesLightForeground: label.usesLightForeground)
    }

    /// Shift a persistent route label's complete drawing rectangle into the
    /// viewport when it fits. The label origin remains node-relative unless a
    /// viewport edge requires a correction; oversized labels are anchored at
    /// the corresponding viewport edge rather than producing invalid geometry.
    static func clampedRouteLabel(_ label: LabelOverlayView.Label, in bounds: NSRect) -> LabelOverlayView.Label {
        clampedRouteLabel(label, in: bounds, measuredSize: LabelOverlayView.measuredSize(for: label))
    }

    static func clampedRouteLabel(_ label: LabelOverlayView.Label, in bounds: NSRect,
                                          measuredSize: CGSize) -> LabelOverlayView.Label {
        guard label.style == .routeNode || label.style == .selectedRouteNode,
               !bounds.isEmpty else { return label }
        let rect = LabelOverlayView.drawingRect(for: label, measuredSize: measuredSize)
        guard rect.origin.x.isFinite, rect.origin.y.isFinite,
              rect.width.isFinite, rect.height.isFinite else { return label }

        let targetX: CGFloat
        if rect.width <= bounds.width {
            targetX = min(max(rect.minX, bounds.minX), bounds.maxX - rect.width)
        } else {
            targetX = bounds.minX
        }
        let targetY: CGFloat
        if rect.height <= bounds.height {
            targetY = min(max(rect.minY, bounds.minY), bounds.maxY - rect.height)
        } else {
            targetY = bounds.minY
        }
        return LabelOverlayView.Label(symbol: label.symbol,
                                      x: label.x + targetX - rect.minX,
                                      y: label.y + targetY - rect.minY,
                                      style: label.style,
                                      barWidth: label.barWidth,
                                      usesLightForeground: label.usesLightForeground)
    }

    func measuredRouteLabelSize(text: String,
                                        style: LabelOverlayView.Label.Style) -> CGSize {
        let key = RouteLabelMeasurementKey(text: text, style: style)
        if let cached = routeLabelMeasurementCache[key] { return cached }
        let measured = LabelOverlayView.measuredSize(
            for: LabelOverlayView.Label(symbol: text, x: 0, y: 0, style: style))
        routeLabelMeasurementCount += 1
        if routeLabelMeasurementCache.count < Self.routeLabelMeasurementCacheCapacity {
            routeLabelMeasurementCache[key] = measured
        }
        return measured
    }

    func synchronizeRouteLabelMeasurementCache() {
        let signature = scene.kPathPoints.prefix(1024).enumerated().map { index, point in
            point.label.isEmpty ? "K\(index + 1)" : String(point.label.prefix(64))
        }
        guard routeLabelTextSignature != signature else { return }
        routeLabelMeasurementCache.removeAll(keepingCapacity: true)
        routeLabelTextSignature = signature
    }

    func invalidateRouteLabelMeasurementCache() {
        routeLabelMeasurementCache.removeAll(keepingCapacity: true)
        routeLabelTextSignature = nil
    }

    func labelViewport(for size: CGSize) -> SIMD2<Float>? {
        guard size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0,
              size.width <= CGFloat(Float.greatestFiniteMagnitude),
              size.height <= CGFloat(Float.greatestFiniteMagnitude) else { return nil }
        let width = Float(size.width)
        let height = Float(size.height)
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        return SIMD2<Float>(width, height)
    }

    func projectLabelPoint(_ world: SIMD3<Float>, camera: Camera,
                                   viewport: SIMD2<Float>) -> CGPoint? {
        Self.projectPoint(world, camera: camera, viewport: viewport)
    }

    /// Project a route-node label point, returning both the screen point and a
    /// depth sort key. Points behind the near plane are clamped to just in front
    /// of it so the label stays visible as the BZ rotates (the parallel
    /// projection keeps the screen position stable), and report a large depth so
    /// they layer beneath labels for points actually in front of the camera.
    static func projectRouteLabelPoint(_ world: SIMD3<Float>, camera: Camera,
                                        viewport: SIMD2<Float>) -> (point: CGPoint, depth: Float)? {
        guard world.x.isFinite, world.y.isFinite, world.z.isFinite,
              validViewport(viewport) else { return nil }
        var viewPosition = camera.viewMatrix() * SIMD4<Float>(world.x, world.y, world.z, 1)
        let depth = -viewPosition.z
        let behindCamera: Bool
        let sortDepth: Float
        if depth.isFinite, depth > 0.01 {
            behindCamera = false
            sortDepth = depth
        } else {
            // Clamp just in front of the near plane so the projection keeps the
            // label's screen position stable as it passes behind the camera;
            // report it as farthest so it layers beneath in-front labels.
            viewPosition.z = -0.01
            behindCamera = true
            sortDepth = 1000
        }
        let aspect = viewport.x / viewport.y
        guard aspect.isFinite, aspect > 0 else { return nil }
        let clip = camera.projectionMatrix(aspect: aspect) * viewPosition
        guard clip.x.isFinite, clip.y.isFinite, clip.z.isFinite, clip.w.isFinite,
              clip.w > 1e-10 else { return nil }
        let ndc = clip / clip.w
        guard ndc.x.isFinite, ndc.y.isFinite, ndc.z.isFinite else { return nil }
        // Behind-camera points project with the near-plane z so they pass the
        // range check; in-front points keep the strict viewport check.
        guard ndc.x >= -1, ndc.x <= 1, ndc.y >= -1, ndc.y <= 1 else { return nil }
        if !behindCamera {
            guard ndc.z >= 0, ndc.z <= 1 else { return nil }
        }
        let x = (ndc.x * 0.5 + 0.5) * viewport.x
        let y = (1 - (ndc.y * 0.5 + 0.5)) * viewport.y
        guard x.isFinite, y.isFinite else { return nil }
        return (CGPoint(x: CGFloat(x), y: CGFloat(y)), sortDepth)
    }

    /// Project a world point into top-origin viewport pixels with the given
    /// camera, rejecting points behind the near plane or outside the viewport.
    /// Shared by atom/route/bond-distance label projection so live and export
    /// compositing use exactly the same geometry.
    static func projectPoint(_ world: SIMD3<Float>, camera: Camera,
                             viewport: SIMD2<Float>) -> CGPoint? {
        guard world.x.isFinite, world.y.isFinite, world.z.isFinite,
              validViewport(viewport) else { return nil }
        let viewPosition = camera.viewMatrix() * SIMD4<Float>(world.x, world.y, world.z, 1)
        let depth = -viewPosition.z
        guard depth > 0.01, depth.isFinite else { return nil }
        let aspect = viewport.x / viewport.y
        guard aspect.isFinite, aspect > 0 else { return nil }
        let clip = camera.projectionMatrix(aspect: aspect) * viewPosition
        guard clip.x.isFinite, clip.y.isFinite, clip.z.isFinite, clip.w.isFinite,
              clip.w > 1e-10 else { return nil }
        let ndc = clip / clip.w
        guard ndc.x.isFinite, ndc.y.isFinite, ndc.z.isFinite,
              ndc.x >= -1, ndc.x <= 1, ndc.y >= -1, ndc.y <= 1,
              ndc.z >= 0, ndc.z <= 1 else { return nil }
        let x = (ndc.x * 0.5 + 0.5) * viewport.x
        let y = (1 - (ndc.y * 0.5 + 0.5)) * viewport.y
        guard x.isFinite, y.isFinite else { return nil }
        return CGPoint(x: CGFloat(x), y: CGFloat(y))
    }

    static func validViewport(_ viewport: SIMD2<Float>) -> Bool {
        guard viewport.x.isFinite, viewport.y.isFinite,
              viewport.x > 0, viewport.y > 0 else { return false }
        return true
    }
}
