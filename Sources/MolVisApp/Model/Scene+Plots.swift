extension Scene {
    /// The bands to plot in place of the structure. Every self-consistent calculation prints
    /// its energies on a k-point mesh. They are no path through the Brillouin zone, so they
    /// do not hide the atoms.
    var plottedBands: BandStructure? {
        guard let bands = bandStructure, !bands.isMesh || atoms.isEmpty else { return nil }
        return bands
    }
}
