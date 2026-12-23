#ifndef MOLENV_PARSE_H
#define MOLENV_PARSE_H

#include <float.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    float coord[3];          // Cartesian or fractional
    int   atomic_number;
    char  label[8];
} MolEnvAtom;

typedef struct {
    int i;                   // index into atoms[]
    int j;
    // Translation of atom j's lattice image selected by the bond heuristic.
    // A zero vector means the direct pair is bonded; non-zero values identify
    // a periodic-only match that is not an explicitly displayed atom image.
    int64_t image[3];
} MolEnvBond;

/* A rectilinear scalar grid (XCrySDen `DATAGRID_3D`/`DATAGRID_2D` block as read
   from an XSF file). The grid occupies world (Cartesian, Å) space: sample
   (i,j,k) sits at origin + vec[0]*i/(nx-1) + vec[1]*j/(ny-1) + vec[2]*k/(nz-1),
   with `values` in x-fastest order (index = i + nx*(j + ny*k)). A scene carries
   at most one grid (the first DATAGRID block wins); `values == NULL` means none. */
typedef struct {
    int    dim;              // 3 for DATAGRID_3D, 2 for DATAGRID_2D
    int    n[3];             // sample counts (for dim==2, n[2]==1)
    float  orig[3];          // world-space origin corner
    float  vec[3][3];        // [axis][xyz]; axis vectors spanning the grid
    float  *values;          // nx*ny*nz floats, x-fastest; NULL if no grid
    float  minval, maxval;   // value range for UI normalization
    char   ident[64];        // human-readable label from the block header
} MolEnvGrid;

typedef struct {
    int        natoms;
    MolEnvAtom *atoms;
    float      cell[3][3];   // row-major; all zeros for molecules
    int        is_crystal;   // 1 if cell is set
    int        periodic_dim; // 0..3
    char       title[256];
    MolEnvGrid *grid;        // first DATAGRID block, or NULL
    int        symmetry_completeness; // 0 = complete, 1 = asymmetric unit, 2 = unknown
} MolEnvScene;

MolEnvScene* parse_xsf   (const char *path);
MolEnvScene* parse_cif   (const char *path);
MolEnvScene* parse_poscar(const char *path);

/// The atomic number of the element that an atom label such as "C", "C01", "FE2+", "Ow"
/// or "8" stands for, in any letter case. 0 for others, such as the dummy atom "X".
int molenv_element_of_label(const char *label);

/// Where one frame of an animated file starts, with all that the lines before it
/// have set.
typedef struct {
    int64_t offset;          // of the first line of the frame
    int64_t end;             // of its text; a QE step has its forces and energy there
    double  cell[3][3];      // angstrom
    double  alat;            // QE: lattice parameter in bohr, 0 if not given
    int     have_cell;
    int     periodic_dim;    // AXSF
    int     natoms;          // QE, XYZ, PDB: number of atoms
    int     lines_before;    // for error messages
    unsigned check;          // of the first line: tells that the file was rewritten
} MolEnvFrame;

typedef struct {
    MolEnvFrame *frames;
    int count, capacity;
    int announced;           // AXSF: number of frames that the file claims to hold
    int force_blocks;        // QE: number of "Forces acting on atoms" blocks
    int has_bands;           // QE: band energies were printed
} MolEnvFrames;

/// List the frames of an animated file in one pass, so that each can be read on
/// its own, however far into the file it is. They return the number of frames;
/// `molenv_last_error` then says what kept further ones from being read, and is
/// empty when all is well. Free the list with `molenv_frames_free`.
int molenv_index_axsf(const char *path, MolEnvFrames *out);
/// The frames of a QE PWscf output: the starting structure and every step after it.
int molenv_index_pwo(const char *path, MolEnvFrames *out);
/// One frame for every group of atoms after its number of atoms.
int molenv_index_xyz(const char *path, MolEnvFrames *out);
/// One frame for every model, or for every END.
int molenv_index_pdb(const char *path, MolEnvFrames *out);
/// One frame for every line that contains `marker`.
int molenv_index_marker(const char *path, const char *marker, MolEnvFrames *out);
void molenv_frames_free(MolEnvFrames *frames);
MolEnvScene* molenv_read_axsf_frame(const char *path, const MolEnvFrame *frame);
MolEnvScene* molenv_read_pwo_frame(const char *path, const MolEnvFrame *frame);
MolEnvScene* molenv_read_xyz_frame(const char *path, const MolEnvFrame *frame);
MolEnvScene* molenv_read_pdb_frame(const char *path, const MolEnvFrame *frame);

/// Largest structure whose bonds are worked out.
#define MOLENV_BOND_ATOM_LIMIT 500000
/// Bonds between atoms that are closer than `factor` times the sum of their
/// covalent radii, in ascending (i, j) order. A crystal bonds along its first
/// `periodic_dim` cell vectors: the pair as displayed wins when it is close
/// enough, otherwise the closest image of atom j counts. Free the result with
/// `molenv_free_bonds`. When the bonds cannot be worked out the result is NULL
/// and `*out_problem` says why, as a clause in a static string.
MolEnvBond*  molenv_make_bonds(const MolEnvScene *scene, float factor, int *out_nbonds,
                               const char **out_problem);
void         molenv_free_bonds(MolEnvBond *bonds);
void         molenv_grid_free(MolEnvGrid *g);
void         molenv_scene_free(MolEnvScene*);
const char*  molenv_last_error(void);

#ifdef __cplusplus
}
#endif

#endif
