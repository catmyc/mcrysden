import AppKit
import simd

/// Projection of atom, bond, route and scale labels into the overlay.
extension MainWindowController {
    /// Places the labels of atoms, bonds, the scale and the k-path for the live viewport.
    func updateLabels() {
        if !state.editKPathOnBZ {
            reciprocalHoverCandidate = nil
            reciprocalHoverCursor = nil
        }
        var labels: [LabelOverlayView.Label] = []
        let camera = renderCamera()
        if let viewport = labelViewport(for: canvas.bounds.size), (try? Camera.validated(camera)) != nil {
            labels = persistentLabels(viewport: viewport, camera: camera)
            if let tooltip = reciprocalTooltipLabel() { labels.append(tooltip) }
        } else {
            reciprocalHoverCandidate = nil
            reciprocalHoverCursor = nil
            canvas.invalidateReciprocalAccessibilityFocus()
        }
        // An assignment draws all of them again.
        if labelOverlay.labels != labels { labelOverlay.labels = labels }
    }

    /// Generate only persistent labels for an explicit render viewport. This is
    /// also used by export, where the live canvas may have a different aspect.
    func persistentLabels(viewport: SIMD2<Float>, camera: Camera) -> [LabelOverlayView.Label] {
        guard let projection = LabelProjection(camera: camera, viewport: viewport) else { return [] }

        var labels: [LabelOverlayView.Label] = []
        if scene.showLabels {
            labels += scene.atoms.compactMap { atom in
                guard let point = projection.point(atom.coord) else { return nil }
                return LabelOverlayView.Label(symbol: ElementTable.symbol(atom.atomicNumber),
                                              x: point.x - 10, y: point.y - 12)
            }
        }

        // Live bond-distance labels: distance text above each projected bond
        // midpoint. Bounded and deterministic (bond order); follows the atom
        // label layer so hiding atom labels must not hide bond distances.
        if scene.showBondDistances {
            labels += bondDistanceLabels(projection: projection, viewport: viewport)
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
            let (candidates, presentation) = editorLandmarks()
            guard let presentation, validBZPresentation(presentation) else { return labels }
            _ = candidates // The cache is intentionally shared with picking/framing.
            let selected = selectedRouteNodeIndex ?? renderer?.selectedKPathNode
            let labelBounds = NSRect(x: 0, y: 0, width: CGFloat(viewport.x), height: CGFloat(viewport.y))
            var projected: [(index: Int, label: LabelOverlayView.Label, rect: NSRect, selected: Bool, depth: Float)] = []
            for (index, point) in scene.kPathPoints.prefix(1024).enumerated() {
                guard finite(point.frac),
                      let proj = projection.node(presentation.world(frac: point.frac)) else {
                    continue
                }
                let isSelected = selected == index
                let style: LabelOverlayView.Label.Style = isSelected ? .selectedRouteNode : .routeNode
                let symbol = point.label.isEmpty ? "K\(index + 1)" : String(point.label.prefix(64))
                let rawLabel = LabelOverlayView.Label(symbol: symbol,
                                                      x: proj.point.x + 6, y: proj.point.y - 6,
                                                      style: style)
                let measuredSize = live.labelSizes.size(of: rawLabel)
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

    /// The lengths of the first bonds that are in view, next to their middle. A label at the edge is
    /// moved inside. The numbers of labels and of inspected bonds are limited, because more could
    /// not be read and would slow down every redraw.
    private func bondDistanceLabels(projection: LabelProjection,
                                    viewport: SIMD2<Float>) -> [LabelOverlayView.Label] {
        // Lengths must not float over an empty cell.
        guard scene.showStructure else { return [] }
        let atoms = scene.atoms
        let bounds = NSRect(x: 0, y: 0, width: CGFloat(viewport.x), height: CGFloat(viewport.y))
        var labels: [LabelOverlayView.Label] = []
        for bond in scene.bonds.prefix(10_000) {
            guard labels.count < 200 else { break }
            // Bonds to an atom in the next cell have no displacement: their end is not on screen.
            guard atoms.indices.contains(bond.i), atoms.indices.contains(bond.j),
                  let displacement = scene.directBondDisplacement(for: bond) else { continue }
            let distance = simd_length(displacement)
            guard distance.isFinite, distance > 1e-6,
                  let middle = projection.point(atoms[bond.i].coord + displacement * 0.5) else { continue }
            let label = LabelOverlayView.Label(symbol: String(format: "%.2f Å", distance),
                                               x: middle.x - 12, y: middle.y - 12, style: .bondDistance)
            let rect = LabelOverlayView.drawingRect(for: label, measuredSize: live.labelSizes.size(of: label))
            guard rect.width <= bounds.width, rect.height <= bounds.height else { continue }
            let x = min(max(rect.minX, bounds.minX), bounds.maxX - rect.width)
            let y = min(max(rect.minY, bounds.minY), bounds.maxY - rect.height)
            labels.append(LabelOverlayView.Label(symbol: label.symbol, x: label.x + x - rect.minX,
                                                 y: label.y + y - rect.minY, style: .bondDistance))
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
}
