import Foundation

/// The route as it was before an edit. Undo restores its provenance and signature
/// together with its geometry.
struct KPathSnapshot {
    let points: [KPoint]
    let breaks: Set<Int>
    let provenance: KPathProvenance
    let signature: String?
}

/// Editing the k-path.
///
/// `kPathPoints` and `kPathBreaks` must reach the controller as one consistent
/// route, but each reports its own change. Edits that touch both therefore run
/// inside `batchKPathChanges`, which reports once when both agree.
extension SideBarState {
    private static let maxUndoSteps = 1024
    private static let maxLabelLength = 64

    /// Stays true after a Clear, because the cleared route can be restored.
    var canUndo: Bool { !kPathUndo.isEmpty }

    /// Length of the connected route, or nil when the route or the cell is invalid.
    var kPathTotalDistance: Float? { kPathDistanceReadouts.last?.cumulativeDistance }

    // MARK: Selection

    /// Choose the point to edit; the viewport highlights it. Nil ends editing.
    func selectKPathPoint(_ index: Int?) {
        let valid = index.flatMap { kPathPoints.indices.contains($0) ? $0 : nil }
        guard valid != selectedKPathIndex else { return }
        selectedKPathIndex = valid
        onSelectKPathNode?(valid)
    }

    /// The controller calls this when it resets the view and drops its highlight.
    func notifyViewReset() { selectedKPathIndex = nil }

    // MARK: Edits

    /// Change one point. Ignores an invalid index or coordinate, and records no
    /// undo step when nothing changed.
    func updateKPathPoint(at index: Int, fractionalCoordinate: SIMD3<Float>, label: String) {
        guard kPathPoints.indices.contains(index),
              fractionalCoordinate.x.isFinite, fractionalCoordinate.y.isFinite, fractionalCoordinate.z.isFinite
        else { return }
        let point = KPoint(fractionalCoordinate, String(label.prefix(Self.maxLabelLength)))
        guard point != kPathPoints[index] else { return }
        editKPath { kPathPoints[index] = point }
    }

    /// Append a point picked on the Brillouin zone. Picking the last point again is
    /// ignored, whatever its label; returning to an earlier one (Γ–X–Γ) is allowed.
    func append(_ point: KPoint) {
        guard point.frac != kPathPoints.last?.frac, kPathPoints.count < KPathExport.maxRoutePoints else { return }
        editKPath { kPathPoints.append(point) }
    }

    func moveUp(at index: Int) { swapKPathPoints(index, index - 1) }
    func moveDown(at index: Int) { swapKPathPoints(index, index + 1) }

    /// Breaks sit between list positions, so they stay where they are when two
    /// neighbors trade places. The selection follows the moved point.
    private func swapKPathPoints(_ index: Int, _ neighbor: Int) {
        guard kPathPoints.indices.contains(index), kPathPoints.indices.contains(neighbor) else { return }
        editKPath { kPathPoints.swapAt(index, neighbor) }
        if selectedKPathIndex == index { selectKPathPoint(neighbor) }
    }

    func remove(at index: Int) {
        guard kPathPoints.indices.contains(index) else { return }
        selectKPathPoint(nil)
        editKPath {
            kPathPoints.remove(at: index)
            kPathBreaks = Self.breaks(kPathBreaks, afterRemoving: index, pointsLeft: kPathPoints.count)
        }
    }

    /// Removing an inner point joins its two gaps into one, which is broken if
    /// either was. Later gaps move down by one; a gap at the end disappears.
    static func breaks(_ breaks: Set<Int>, afterRemoving index: Int, pointsLeft: Int) -> Set<Int> {
        guard pointsLeft >= 2 else { return [] }
        let gaps = 0..<(pointsLeft - 1)
        return Set(gaps.filter { gap in
            if index > 0, gap == index - 1 { return breaks.contains(gap) || breaks.contains(index) }
            return breaks.contains(gap < index ? gap : gap + 1)
        })
    }

    /// Connect or disconnect the points `index` and `index + 1`.
    func toggleBreak(at index: Int) {
        guard index >= 0, index < kPathPoints.count - 1 else { return }
        editKPath { kPathBreaks.formSymmetricDifference([index]) }
    }

    func clear() {
        guard !kPathPoints.isEmpty else { return }
        recordKPathUndo()
        replaceKPath(points: [], breaks: [], provenance: .userEdited, signature: nil)
    }

    /// An imported route counts as edited by the user, so that a change of the
    /// structure never replaces it with the generated one.
    func importKPath(points: [KPoint], breaks: Set<Int>) {
        guard !points.isEmpty else { return }
        recordKPathUndo()
        replaceKPath(points: points, breaks: breaks, provenance: .userEdited, signature: nil)
    }

    /// Ask the controller, which owns the structure, for the standard route.
    func resetToDefault() {
        guard let onResetKPath else { return }
        recordKPathUndo()
        onResetKPath()
    }

    func undoLast() {
        guard let last = kPathUndo.popLast() else { return }
        replaceKPath(points: last.points, breaks: last.breaks, provenance: last.provenance, signature: last.signature)
    }

    /// Install a whole route. The controller sees `routeGeneration` change and
    /// drops its highlight, so the selection is cleared here as well.
    func replaceKPath(points: [KPoint], breaks: Set<Int>, provenance: KPathProvenance, signature: String?) {
        selectedKPathIndex = nil
        batchKPathChanges {
            kPathProvenance = provenance
            kPathSignature = signature
            kPathPoints = points
            kPathBreaks = breaks
            // Inside the batch: the report at its end must already see the new value.
            routeGeneration += 1
        }
    }

    // MARK: Change reports

    /// One edit by the user: it can be undone, and the route no longer counts as
    /// the generated one.
    private func editKPath(_ change: () -> Void) {
        recordKPathUndo()
        batchKPathChanges {
            kPathProvenance = .userEdited
            kPathSignature = nil
            change()
        }
    }

    private func recordKPathUndo() {
        if kPathUndo.count >= Self.maxUndoSteps { kPathUndo.removeFirst() }
        kPathUndo.append(KPathSnapshot(points: kPathPoints, breaks: kPathBreaks,
                                       provenance: kPathProvenance, signature: kPathSignature))
    }

    private func batchKPathChanges(_ change: () -> Void) {
        kPathBatchDepth += 1
        change()
        kPathBatchDepth -= 1
        if kPathBatchDepth == 0, hasPendingKPathChange {
            hasPendingKPathChange = false
            kPathDidChange()
        }
    }

    func kPathDidChange() {
        guard kPathBatchDepth == 0 else {
            hasPendingKPathChange = true
            return
        }
        refreshKPathDistanceReadouts()
        onChange?()
    }

    /// Refresh the distances after the cell changed. Reports nothing: the route is
    /// the same, and callers may be in the middle of a sync.
    func refreshKPathMetrics(for cell: Cell?) {
        kPathCell = cell
        refreshKPathDistanceReadouts()
    }

    private func refreshKPathDistanceReadouts() {
        let route = KPath(points: kPathPoints, breaks: kPathBreaks)
        kPathDistanceReadouts = kPathCell.map { route.reciprocalDistanceReadouts(cell: $0) } ?? []
    }
}
