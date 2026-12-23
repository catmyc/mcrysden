import Foundation
import simd

/// An atom on the screen. A crystal shows the atoms on the border of its cell
/// more than once.
struct DisplayedAtom: Equatable {
    /// Place in `Scene.atoms`.
    let atom: Int
    /// Lattice translation of this copy, counted like `Bond.image`.
    let image: SIMD3<Int64>
    let position: SIMD3<Float>
}

/// A bond between two places in the list of displayed atoms, the lower one first.
struct DisplayedBond: Hashable {
    let first: Int
    let second: Int

    init(_ one: Int, _ other: Int) {
        first = min(one, other)
        second = max(one, other)
    }
}

/// What is shown of a structure. All of this is for display only: counts, exports
/// and analysis use `Scene.atoms`.
extension Scene {
    /// The atoms to draw, label and pick. Call it once per change of the scene.
    ///
    /// The "unit cell" mode shows everything in the closed box of the displayed cells,
    /// as XCrySDen does. Lattice translations move atoms from outside into the box, and
    /// an atom on a face, edge or corner also appears on the opposite ones. The
    /// "translational asymmetric unit" shows every atom once, exactly where it is.
    ///
    /// The list follows the order of `atoms`. If an atom has several copies, the first
    /// is the one closest to its own position. The clip plane removes what it hides.
    func displayedAtoms() -> [DisplayedAtom] {
        let box = repetitionMode == .unitCell ? PeriodicBox(self) : nil
        let slabRegion = HalfSpaces(slab: slab, cell: cell)
        let clipRegion = HalfSpaces(clip: clipPlane, cell: cell)
        var shown: [DisplayedAtom] = []
        shown.reserveCapacity(atoms.count)
        for (index, atom) in atoms.enumerated() where atom.coord.isFinite {
            let before = shown.count
            box?.forEachCopy(of: atom.coord) { image, position in
                if slabRegion.contains(position) {
                    shown.append(DisplayedAtom(atom: index, image: image, position: position))
                }
            }
            // The slab may leave no room for the atom inside the box.
            if shown.count == before {
                shown.append(DisplayedAtom(atom: index, image: .zero, position: atom.coord))
            }
        }
        return clipRegion.isEmpty ? shown : shown.filter { clipRegion.contains($0.position) }
    }

    /// The bonds between displayed atoms; `shown` is the result of `displayedAtoms()`.
    ///
    /// `bonds` names one image per pair of atoms. In a small box the same two atoms may
    /// be bonded through several images, and an atom to its own copies, so there the
    /// displayed atoms are searched as well.
    func displayedBonds(between shown: [DisplayedAtom]) -> [DisplayedBond] {
        let named = namedBonds(between: shown)
        guard hasSeveralImagesInReach else { return named }
        let known = Set(named)
        return named + searchBonds(among: shown).filter { !known.contains($0) }
    }

    private func namedBonds(between shown: [DisplayedAtom]) -> [DisplayedBond] {
        var starts = [Int](repeating: 0, count: atoms.count + 1)
        for item in shown { starts[item.atom + 1] += 1 }
        for index in atoms.indices { starts[index + 1] += starts[index] }
        var found: [DisplayedBond] = []
        for bond in bonds where atoms.indices.contains(bond.i) && atoms.indices.contains(bond.j) {
            for first in starts[bond.i]..<starts[bond.i + 1] {
                for second in starts[bond.j]..<starts[bond.j + 1] {
                    let isNamed = shown[second].image &- shown[first].image == bond.image
                    let length = simd_distance(shown[first].position, shown[second].position)
                    if isNamed, length > 1e-5 { found.append(DisplayedBond(first, second)) }
                }
            }
        }
        return found
    }

    /// Bonds by distance, whatever the lattice says, between atoms that `bonds` joins
    /// through any image and between copies of the same atom.
    private func searchBonds(among shown: [DisplayedAtom]) -> [DisplayedBond] {
        let copies = shown.map { item -> Atom in
            var atom = atoms[item.atom]
            atom.coord = item.position
            return atom
        }
        let pairs = Set(bonds.map { DisplayedBond($0.i, $0.j) })
        return Scene.rebond(copies, cell: nil, isCrystal: false, periodicDim: 0, factor: bondFactor)
            .filter { bond in
                let first = shown[bond.i].atom, second = shown[bond.j].atom
                return first == second || pairs.contains(DisplayedBond(first, second))
            }
            .map { DisplayedBond($0.i, $0.j) }
    }

    /// Two images of an atom lie at least one height of the box apart. Both can only
    /// be in reach of a third atom if that is less than twice the longest bond.
    private var hasSeveralImagesInReach: Bool {
        guard let box = PeriodicBox(self) else { return false }
        let longestBond = 2 * Scene.largestBondRadius * bondFactor
        return box.smallestHeight <= Double(2 * longestBond)
    }

    /// No covalent radius in the bond search is larger, in Å.
    static let largestBondRadius: Float = 2.85

    /// For every atom the vectors to all bonded neighbors, the shortest first. This
    /// includes periodic images that are not displayed.
    func bondVectors() -> [[SIMD3<Float>]] {
        var vectors = [[SIMD3<Float>]](repeating: [], count: atoms.count)
        guard hasSeveralImagesInReach, let box = PeriodicBox(self) else {
            let edges = PeriodicBox(self)?.edges ?? []
            for bond in bonds where atoms.indices.contains(bond.i) && atoms.indices.contains(bond.j) {
                var vector = atoms[bond.j].coord - atoms[bond.i].coord
                for axis in edges.indices { vector += SIMD3<Float>(edges[axis] * Double(bond.image[axis])) }
                vectors[bond.i].append(vector)
                vectors[bond.j].append(-vector)
            }
            return vectors.map(Scene.usableVectors)
        }
        // The box itself first, then all boxes that touch it.
        let surroundings = box.nearestTranslations().flatMap { image, translation in
            atoms.indices.map { DisplayedAtom(atom: $0, image: image, position: atoms[$0].coord + translation) }
        }
        for bond in searchBonds(among: surroundings) where bond.first < atoms.count {
            let vector = surroundings[bond.second].position - surroundings[bond.first].position
            vectors[bond.first].append(vector)
            if bond.second < atoms.count { vectors[bond.second].append(-vector) }
        }
        return vectors.map(Scene.usableVectors)
    }

    private static func usableVectors(_ vectors: [SIMD3<Float>]) -> [SIMD3<Float>] {
        vectors.filter { $0.isFinite && simd_length($0) > 1e-5 }
            .sorted { simd_length_squared($0) < simd_length_squared($1) }
    }

    /// The frame around the displayed cells, or nil without a cell.
    var cellBox: CellBox? { CellBox(self) }
}

/// The displayed cells as a box. A slab has only the two edges in its plane and a
/// polymer only the one along its axis.
struct CellBox {
    let origin: SIMD3<Float>
    /// Edges of a single cell along the periodic directions.
    let edges: [SIMD3<Float>]
    /// Number of cells along each edge.
    let counts: [Int]

    fileprivate init?(_ scene: Scene) {
        guard let cell = scene.cell else { return nil }
        let all = [cell.a, cell.b, cell.c]
        guard all.allSatisfy(\.isFinite) else { return nil }
        guard scene.isCrystal, (1...3).contains(scene.periodicDim) else {
            // The box of a molecule is not tied to its coordinates.
            edges = all
            counts = [1, 1, 1]
            origin = scene.centroid - (cell.a + cell.b + cell.c) / 2
            return
        }
        let repeats = [scene.superCell.n1, scene.superCell.n2, scene.superCell.n3]
        edges = Array(all.prefix(scene.periodicDim))
        counts = repeats.prefix(scene.periodicDim).map { max(1, $0) }
        origin = CellBox.offset(of: scene.atoms, across: edges)
    }

    /// The lattice starts at the origin of the coordinates. Across the periodic
    /// directions there is no lattice, so there the frame moves to the closest atoms.
    private static func offset(of atoms: [Atom], across edges: [SIMD3<Float>]) -> SIMD3<Float> {
        let directions = PeriodicBox.perpendiculars(to: edges.map { SIMD3<Double>($0) })
        var offset = SIMD3<Float>.zero
        for direction in directions {
            let axis = SIMD3<Float>(direction)
            let heights = atoms.map { simd_dot($0.coord, axis) }.filter(\.isFinite)
            guard let low = heights.min(), let high = heights.max() else { continue }
            offset += axis * min(max(0, low), high)
        }
        return offset
    }

    /// Corner opposite to the origin.
    private var diagonal: SIMD3<Float> {
        zip(edges, counts).reduce(.zero) { $0 + $1.0 * Float($1.1) }
    }

    var center: SIMD3<Float> { origin + diagonal / 2 }

    /// The outermost points of the frame.
    var corners: [SIMD3<Float>] {
        zip(edges, counts).reduce([origin]) { points, next in
            points + points.map { $0 + next.0 * Float(next.1) }
        }
    }

    /// Pairs of end points, one straight line for every line of the grid. Beyond
    /// `limit` lines only the outer edges are given.
    func segments(limit: Int = 100_000) -> [SIMD3<Float>] {
        let steps = counts.map { Double($0) + 1 }
        let lines = steps.indices.reduce(0) { sum, axis in
            sum + steps.indices.filter { $0 != axis }.reduce(1) { $0 * steps[$1] }
        }
        guard lines <= Double(limit) else { return outline }
        var points: [SIMD3<Float>] = []
        for axis in edges.indices {
            // Every node of the grid spanned by the other edges starts one line.
            var starts = [origin]
            for other in edges.indices where other != axis {
                starts = starts.flatMap { start in
                    (0...counts[other]).map { start + edges[other] * Float($0) }
                }
            }
            let span = edges[axis] * Float(counts[axis])
            for start in starts { points += [start, start + span] }
        }
        return points
    }

    private var outline: [SIMD3<Float>] {
        let whole = zip(edges, counts).map { $0 * Float($1) }
        return CellBox(origin: origin, edges: whole).segments()
    }

    private init(origin: SIMD3<Float>, edges: [SIMD3<Float>]) {
        self.origin = origin
        self.edges = edges
        counts = edges.map { _ in 1 }
    }
}

/// The closed box of the displayed cells, for finding the copies of an atom inside.
private struct PeriodicBox {
    let edges: [SIMD3<Double>]
    private let toFraction: simd_double3x3
    /// Atoms this close to a face lie on it, as a share of the box. Files round
    /// fractions such as 1/3 to a few digits.
    private let tolerance: SIMD3<Double>

    /// nil when nothing is repeated or the cell is damaged.
    init?(_ scene: Scene) {
        guard scene.isCrystal, (1...3).contains(scene.periodicDim), let cell = scene.cell else { return nil }
        let whole = Scene.bondCell(cell, superCell: scene.superCell, periodicDim: scene.periodicDim)
        let periodic = [whole.a, whole.b, whole.c].prefix(scene.periodicDim).map { SIMD3<Double>($0) }
        let axes = periodic + PeriodicBox.perpendiculars(to: periodic)
        guard axes.count == 3 else { return nil }
        let matrix = simd_double3x3(axes[0], axes[1], axes[2])
        let size = simd_length(axes[0]) * simd_length(axes[1]) * simd_length(axes[2])
        guard size.isFinite, abs(matrix.determinant) > 1e-6 * size else { return nil }
        edges = periodic
        toFraction = matrix.inverse
        let counts = SIMD3<Double>(Double(max(1, scene.superCell.n1)), Double(max(1, scene.superCell.n2)),
                                   Double(max(1, scene.superCell.n3)))
        tolerance = SIMD3(repeating: 1e-3) / counts
    }

    /// Directions of length 1 that complete one or two edges to a basis of space.
    static func perpendiculars(to edges: [SIMD3<Double>]) -> [SIMD3<Double>] {
        guard let first = edges.first, edges.count < 3, simd_length(first) > 1e-9 else { return [] }
        if edges.count == 2 {
            let normal = simd_cross(first, edges[1])
            return simd_length(normal) > 1e-9 ? [simd_normalize(normal)] : []
        }
        let reference = abs(first.z) < 0.9 * simd_length(first) ? SIMD3<Double>(0, 0, 1) : SIMD3<Double>(0, 1, 0)
        let side = simd_normalize(simd_cross(reference, first))
        return [side, simd_normalize(simd_cross(first, side))]
    }

    /// Smallest distance between two opposite faces.
    var smallestHeight: Double {
        let rows = toFraction.transpose
        let heights = [rows.columns.0, rows.columns.1, rows.columns.2].map { 1 / simd_length($0) }
        return heights.prefix(edges.count).min() ?? .infinity
    }

    /// The translations to the box itself, which comes first, and to all boxes that touch it.
    func nearestTranslations() -> [(SIMD3<Int64>, SIMD3<Float>)] {
        var translations: [(SIMD3<Int64>, SIMD3<Double>)] = [(.zero, .zero)]
        for axis in edges.indices {
            translations = translations.flatMap { image, vector in
                [0, -1, 1].map { step -> (SIMD3<Int64>, SIMD3<Double>) in
                    var moved = image
                    moved[axis] = Int64(step)
                    return (moved, vector + edges[axis] * Double(step))
                }
            }
        }
        return translations.map { ($0.0, SIMD3<Float>($0.1)) }
    }

    /// Calls `body` for every lattice translation that takes `position` into the box,
    /// starting with the shortest one.
    func forEachCopy(of position: SIMD3<Float>, _ body: (SIMD3<Int64>, SIMD3<Float>) -> Void) {
        let place = SIMD3<Double>(position)
        let fraction = toFraction * place
        var home = SIMD3<Int64>.zero
        var other = SIMD3<Int64>.zero
        for axis in edges.indices {
            let low = (-tolerance[axis] - fraction[axis]).rounded(.up)
            let high = (1 + tolerance[axis] - fraction[axis]).rounded(.down)
            guard abs(low) < 1e15, abs(high) < 1e15, low <= high else { return }
            home[axis] = Int64(min(max(0, low), high))
            other[axis] = Int64(low + high) - home[axis]
        }
        for choice in 0..<8 {
            var image = home
            var isNew = true
            for axis in 0..<3 where choice & (1 << axis) != 0 {
                if other[axis] == home[axis] { isNew = false }
                image[axis] = other[axis]
            }
            guard isNew else { continue }
            // Atoms that stay in place keep their exact coordinates.
            var moved = place
            for axis in edges.indices { moved += edges[axis] * Double(image[axis]) }
            body(image, image == .zero ? position : SIMD3<Float>(moved))
        }
    }
}

/// The part of space that lies on the visible side of lattice planes.
private struct HalfSpaces {
    /// Points with `dot(normal, point) >= distance` are visible.
    private var planes: [(normal: SIMD3<Float>, distance: Float)] = []

    var isEmpty: Bool { planes.isEmpty }

    init(slab: Slab?, cell: Cell?) {
        guard let slab, let cell else { return }
        let below = slab.planeA, above = slab.planeB
        add(h: below.h, k: below.k, l: below.l, distance: below.distance, cell)
        add(h: -above.h, k: -above.k, l: -above.l, distance: -above.distance, cell)
    }

    init(clip: ClipPlane?, cell: Cell?) {
        guard let clip, clip.enabled, clip.applyToStructure, let cell else { return }
        add(h: clip.h, k: clip.k, l: clip.l, distance: clip.distance, cell)
    }

    /// Miller indices apply to fractions of the cell. A damaged cell hides nothing.
    private mutating func add(h: Int, k: Int, l: Int, distance: Float, _ cell: Cell) {
        let volume = simd_dot(cell.a, simd_cross(cell.b, cell.c))
        guard abs(volume) >= 1e-6, (h, k, l) != (0, 0, 0) else { return }
        let alongA = simd_cross(cell.b, cell.c) * Float(h)
        let alongB = simd_cross(cell.c, cell.a) * Float(k)
        let alongC = simd_cross(cell.a, cell.b) * Float(l)
        planes.append((normal: (alongA + alongB + alongC) / volume, distance: distance))
    }

    func contains(_ point: SIMD3<Float>) -> Bool {
        planes.allSatisfy { simd_dot($0.normal, point) >= $0.distance - 1e-4 }
    }
}
