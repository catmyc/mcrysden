# mcrysden

**mcrysden** shows crystals, molecules and the results of electronic-structure calculations on macOS. It is a new implementation of [XCrySDen](http://www.xcrysden.org/) 1.6.2 in Swift and Metal, for Apple Silicon and Intel Macs with macOS 14 (Sonoma) or later.

## Build and run

You need Xcode 16 or its command-line tools. There is no Xcode project; Swift Package Manager builds everything, without downloading anything.

```bash
swift run -c release mcrysden                 # start page
swift run -c release mcrysden structure.xsf   # open a file
```

To install the program:

```bash
swift build -c release && cp .build/release/mcrysden /usr/local/bin/
```

## What it reads

| Kind | Files |
|------|-------|
| Structures | XSF, XYZ and extended XYZ, PDB, CIF, POSCAR/CONTCAR, WIEN2k `.struct`, CRYSTAL input, FHI-aims, ORCA output, Gaussian Z-matrix |
| Quantum ESPRESSO | `pw.x` input in all its forms (every `ibrav`, `space_group`, PWscf 1.x) and output, with forces |
| Animations | AXSF, XYZ and PDB with several frames, relaxations and MD runs of `pw.x`, ORCA optimisations |
| Volumetric data | XSF data grids, Gaussian cube, BXSF |
| Bands and densities of states | `pw.x` output, `dos.x` and `projwfc.x` tables, CRYSTAL properties |

Every text format may be compressed (`.gz`). The format follows from the name and the content of a file; `File > Open…` and command-line options such as `--pwo` set it by hand.

## What it does

- **Display**: ball-and-stick, space-filling, wireframe, polyhedra and flat styles; unit cells and supercells as in XCrySDen; up to six lights, shadows, ambient occlusion, transparency, stereo.
- **Volumetric data**: isosurfaces, slices, colour planes with contours, molecular and Fermi surfaces, integrals over a region.
- **Symmetry and k-paths**: space group, Wyckoff positions, Brillouin zone, and the standard paths of all 29 Bravais variants. Paths can be edited, imported and exported for Quantum ESPRESSO, VASP, Wannier90 and XCrySDen.
- **Plots**: bands, densities of states, band surfaces and powder diffraction, with gaps, band edges and effective masses.
- **Analysis**: distances and angles, coordination, neighbours, polyhedra, hydrogen bonds, comparison of two structures.
- **Editing**: atoms, lattice, supercells, slabs, surface cells, clusters and defects, with undo.
- **XCrySDen scripts**: runs and writes `scripting::` commands with fixed values (no loops or variables).
- **Export**: PNG, PDF, SVG, EPS and PS images, GIF, APNG and MP4 animations, and structures as XSF, CIF, POSCAR, XYZ, Quantum ESPRESSO, WIEN2k and CRYSTAL input.

`Help > Keyboard and Mouse` in the app lists the controls. `Shift-Command-P` finds any command by name.

## Without a window

```bash
mcrysden file.xsf --export picture.png            # also .pdf .svg .eps .ps
mcrysden run.axsf --export-anim movie.mp4         # also .gif .apng
mcrysden file.cif --convert file.xsf
mcrysden folder --convert-all converted --format cif
mcrysden nscf.out --bands --export bands.pdf      # a k-point mesh is interpolated along the path
mcrysden nscf.out --dos --export dos.pdf          # density of states of a uniform mesh
mcrysden nscf.out --band-surf --export bands.png  # bands over a plane of k-points
mcrysden --script picture.tcl                     # commands of mcrysden or XCrySDen
```

`mcrysden --help` describes all options.

## Documentation

- [AGENTS.md](AGENTS.md): how the code is organised, and the rules for changing it
- [docs/ROADMAP.md](docs/ROADMAP.md): what is done and what is missing compared with XCrySDen
- [docs/SYMMETRY_AND_KPATH.md](docs/SYMMETRY_AND_KPATH.md): conventions for symmetry and k-paths
- [CHANGELOG.md](CHANGELOG.md): changes in each version

## Licences of included code

[spglib](https://github.com/spglib/spglib) 2.7.0 is included in `Sources/SpglibCore`. The k-paths follow [SeekPath](https://github.com/giovannipizzi/seekpath), see `SEEKPATH_LICENSE.txt`.
