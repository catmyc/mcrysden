import Foundation
import simd

struct StructureSummary: Equatable {
    let latticeA: Double?
    let latticeB: Double?
    let latticeC: Double?
    let alpha: Double?
    let beta: Double?
    let gamma: Double?
    let cellVolume: Double?
    let atomCount: Int
    let elementCounts: [Int: Int]
    let formula: String
    let density: Double?
    let spaceGroupNumber: Int?
    let spaceGroupSymbol: String?
    let crystalSystem: String?
    let bravaisLattice: String?
    let pointGroup: String?
    let symmetryOperationCount: Int?
    let isCrystal: Bool
    let isAsymmetricUnit: Bool

    init?(_ scene: Scene, symmetry: CrystalSymmetryAnalysis?) {
        guard !scene.atoms.isEmpty else { return nil }

        isAsymmetricUnit = symmetry?.unavailableReason?.isAsymmetricUnitInput == true

        // For periodic crystals, use the base atoms/cell so density and counts
        // stay correct across supercell expansion and frame reloads.
        let useBase = scene.cell != nil && !scene.baseAtoms.isEmpty
        let atoms = useBase ? scene.baseAtoms : scene.atoms
        atomCount = atoms.count

        var counts: [Int: Int] = [:]
        let allValidZ = atoms.allSatisfy { (1...118).contains($0.atomicNumber) }
        for atom in atoms {
            counts[atom.atomicNumber, default: 0] += 1
        }
        elementCounts = counts
        formula = StructureSummary.formula(counts: counts, isMolecule: scene.cell == nil)
        let incomplete = symmetry?.unavailableReason?.isIncompleteInput ?? false
        let is3D = scene.isCrystal && scene.periodicDim == 3

        if let cell = scene.cell {
            let a = cell.a, b = cell.b, c = cell.c
            let la = Double(simd_length(a)), lb = Double(simd_length(b)), lc = Double(simd_length(c))

            func angle(_ u: SIMD3<Float>, _ v: SIMD3<Float>) -> Double? {
                let lu = Double(simd_length(u)), lv = Double(simd_length(v))
                guard lu > 1e-12, lv > 1e-12 else { return nil }
                let cosTheta = max(-1, min(1, Double(simd_dot(u, v)) / (lu * lv)))
                return acos(cosTheta) * 180 / .pi
            }

            guard la.isFinite, lb.isFinite, lc.isFinite,
                  let aVal = angle(b, c), let bVal = angle(a, c), let gVal = angle(a, b) else {
                latticeA = nil; latticeB = nil; latticeC = nil
                alpha = nil; beta = nil; gamma = nil
                cellVolume = nil; density = nil
                (spaceGroupNumber, spaceGroupSymbol, crystalSystem, bravaisLattice,
                 pointGroup, symmetryOperationCount) = Self.symmetryFields(from: symmetry)
                isCrystal = scene.isCrystal
                return
            }
            latticeA = la; latticeB = lb; latticeC = lc
            alpha = aVal; beta = bVal; gamma = gVal

            let vol = Double(abs(simd_dot(a, simd_cross(b, c))))
            if vol.isFinite, vol > 1e-16 {
                cellVolume = vol
                density = (is3D && !incomplete && allValidZ) ? {
                    var totalMass = 0.0
                    for (z, n) in counts { totalMass += ElementTable.mass(z) * Double(n) }
                    return totalMass / (vol * 0.602214076)
                }() : nil
            } else {
                cellVolume = nil; density = nil
            }
        } else {
            latticeA = nil; latticeB = nil; latticeC = nil
            alpha = nil; beta = nil; gamma = nil
            cellVolume = nil; density = nil
        }

        (spaceGroupNumber, spaceGroupSymbol, crystalSystem, bravaisLattice,
         pointGroup, symmetryOperationCount) = Self.symmetryFields(from: symmetry)
        isCrystal = scene.isCrystal
    }

    private static func symmetryFields(from analysis: CrystalSymmetryAnalysis?)
        -> (Int?, String?, String?, String?, String?, Int?) {
        guard let sym = analysis?.symmetry else {
            return (nil, nil, nil, nil, nil, nil)
        }
        return (sym.spaceGroupNumber, sym.internationalSymbol,
                sym.crystalSystem.label, sym.bravaisLattice.label,
                sym.pointGroupSymbol, sym.symmetryOperations.count)
    }

    /// The formula for the number of atoms of each element, in the usual order: Hill's
    /// for a molecule with carbon (C2H6O), otherwise electropositive elements first (ZnS).
    static func formula(counts: [Int: Int], isMolecule: Bool) -> String {
        let isOrganic = counts[1] != nil && counts.keys.allSatisfy(organicElements.contains)
        let usesHillOrder = counts[6] != nil && (isMolecule || isOrganic)
        func rank(_ atomicNumber: Int) -> Int {
            guard usesHillOrder else { return electropositiveFirst[atomicNumber] ?? Int.max }
            switch atomicNumber {
            case 6: return 0
            case 1: return 1
            default: return 2
            }
        }
        let elements = counts.map { (rank: rank($0.key), symbol: ElementTable.symbol($0.key), count: $0.value) }
            .sorted { ($0.rank, $0.symbol) < ($1.rank, $1.symbol) }
        return elements.map { $0.count == 1 ? $0.symbol : "\($0.symbol)\($0.count)" }.joined()
    }

    /// H, C, N, O, F, P, S, Cl, Br and I. Crystals of these with carbon and hydrogen are organic.
    private static let organicElements: Set<Int> = [1, 6, 7, 8, 9, 15, 16, 17, 35, 53]

    /// The position of each atomic number in IUPAC's element sequence for formulas (Red
    /// Book 2005, table VI). It follows the groups of the periodic table, because
    /// electronegativity values alone would give Te2Mo and H3N for MoTe2 and NH3.
    private static let electropositiveFirst: [Int: Int] = {
        let sequence = """
            Og Rn Xe Kr Ar Ne He Fr Cs Rb K Na Li Ra Ba Sr Ca Mg Be
            Lr No Md Fm Es Cf Bk Cm Am Pu Np U Pa Th Ac
            Lu Yb Tm Er Ho Dy Tb Gd Eu Sm Pm Nd Pr Ce La Y Sc
            Rf Hf Zr Ti Db Ta Nb V Sg W Mo Cr Bh Re Tc Mn Hs Os Ru Fe
            Mt Ir Rh Co Ds Pt Pd Ni Rg Au Ag Cu Cn Hg Cd Zn
            Nh Tl In Ga Al B Fl Pb Sn Ge Si C Mc Bi Sb As P N H
            Lv Po Te Se S O Ts At I Br Cl F
            """
        let symbols = sequence.split(whereSeparator: \.isWhitespace)
        let positions = symbols.enumerated().map { (ElementTable.atomicNumber(String($1)), $0) }
        return Dictionary(positions, uniquingKeysWith: { first, _ in first })
    }()
}
