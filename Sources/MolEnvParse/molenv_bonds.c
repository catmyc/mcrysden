#include "molenv_parse.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

/* Bonds from covalent radii.

   Two atoms are bonded when they are closer than the sum of their covalent
   radii times a factor. Testing every pair takes a time that grows with the
   square of the number of atoms, so the atoms are first sorted into bins that
   are wider than the longest possible bond: the two ends of a bond then lie in
   the same bin or in neighbouring bins. Along a periodic lattice vector the
   bins wrap around.

   The bins only choose which pairs to look at. Whether a pair is bonded, and
   through which lattice image, is decided by `bonded_image` and `is_same_site`. */

#define MAX_BONDS 2000000            /* 64 MB of MolEnvBond */
#define MAX_BONDS_PER_ATOM 128
#define MAX_IMAGES_PER_PAIR 100000
#define MAX_PAIRS_VISITED 2000000000 /* a few seconds of work */
#define MAX_BINS_PER_AXIS 1000000

/* Atoms of a crystal that are closer than this (in Angstrom), possibly through a
   lattice image, are one atom listed twice, for example on opposite faces of the
   cell. They are not bonded to each other. */
#define SAME_SITE 0.05f

/* The radii are kept as XCrySDen uses them, already multiplied by its default
   connectivity factor, so that bonds at that factor match XCrySDen's exactly. */
#define RADIUS_SCALE 1.05f

static float scaled_radius(int z) {
    static const float rcovdef[] = {
        0.38f, 0.38f, 0.38f, 1.23f, 0.89f, 0.91f,
        0.77f, 0.75f, 0.73f, 0.71f, 0.71f,
        1.60f, 1.40f, 1.25f, 1.11f, 1.00f,
        1.04f, 0.99f, 0.98f, 2.13f, 1.74f,
        1.60f, 1.40f, 1.35f, 1.40f, 1.40f,
        1.40f, 1.35f, 1.35f, 1.35f, 1.35f,
        1.30f, 1.25f, 1.15f, 1.15f, 1.14f,
        1.12f, 2.20f, 2.00f, 1.85f, 1.55f,
        1.45f, 1.45f, 1.35f, 1.30f, 1.35f,
        1.40f, 1.60f, 1.55f, 1.55f, 1.41f,
        1.45f, 1.40f, 1.40f, 1.31f, 2.60f,
        2.00f, 1.75f, 1.55f, 1.55f, 1.55f,
        1.55f, 1.55f, 1.55f, 1.55f, 1.55f,
        1.55f, 1.55f, 1.55f, 1.55f, 1.55f,
        1.55f, 1.55f, 1.45f, 1.35f, 1.35f,
        1.30f, 1.35f, 1.35f, 1.35f, 1.50f,
        1.90f, 1.80f, 1.60f, 1.55f, 1.55f,
        1.55f, 2.80f, 1.44f, 1.95f, 1.55f,
        1.55f, 1.55f, 1.55f, 1.55f, 1.55f,
        1.55f, 1.55f, 1.55f, 1.55f, 1.55f,
        1.73f, 1.70f, 1.70f, 1.60f, 1.53f,
        1.43f, 1.38f, 1.32f, 1.29f, 1.28f,
        1.21f, 1.22f, 1.36f, 1.43f, 1.62f,
        1.75f, 1.65f, 1.57f
    };
    return RADIUS_SCALE * rcovdef[z];
}

static int has_radius(int z) { return z >= 1 && z <= 118; }

/* ----- Lattice images ----- */

/* Pseudoinverse rows for the active periodic lattice vectors. A full 3D
   determinant is not required: polymer and slab cells intentionally have only
   one or two periodic vectors. `dim` is 0 when nothing repeats. */
typedef struct {
    int dim;
    double basis[3][3];
    double pinv[3][3];
    double row_norm[3];
} PeriodicBondBasis;

/* Returns 0 when the periodic vectors do not span a cell. */
static int periodic_bond_basis_init(const MolEnvScene *s, PeriodicBondBasis *out) {
    memset(out, 0, sizeof(*out));
    int dim = s->periodic_dim;
    if (!s->is_crystal || dim < 1 || dim > 3) return 1;
    out->dim = dim;
    for (int i = 0; i < dim; i++) {
        for (int j = 0; j < 3; j++) {
            double value = (double)s->cell[i][j];
            if (!isfinite(value)) return 0;
            out->basis[i][j] = value;
        }
    }

    if (dim == 1) {
        double g = 0.0;
        for (int j = 0; j < 3; j++) g += out->basis[0][j] * out->basis[0][j];
        if (!isfinite(g) || g <= 1e-30) return 0;
        for (int j = 0; j < 3; j++) out->pinv[0][j] = out->basis[0][j] / g;
    } else if (dim == 2) {
        double g00 = 0.0, g01 = 0.0, g11 = 0.0;
        for (int j = 0; j < 3; j++) {
            g00 += out->basis[0][j] * out->basis[0][j];
            g01 += out->basis[0][j] * out->basis[1][j];
            g11 += out->basis[1][j] * out->basis[1][j];
        }
        double det = g00 * g11 - g01 * g01;
        double scale = g00 * g11;
        if (!isfinite(det) || !isfinite(scale) || scale <= 0.0 || det <= 1e-12 * scale) return 0;
        double i00 = g11 / det, i01 = -g01 / det, i11 = g00 / det;
        for (int j = 0; j < 3; j++) {
            out->pinv[0][j] = i00 * out->basis[0][j] + i01 * out->basis[1][j];
            out->pinv[1][j] = i01 * out->basis[0][j] + i11 * out->basis[1][j];
        }
    } else {
        double m[3][3];
        memcpy(m, out->basis, sizeof(m));
        double det = m[0][0]*(m[1][1]*m[2][2] - m[2][1]*m[1][2])
                   - m[0][1]*(m[1][0]*m[2][2] - m[2][0]*m[1][2])
                   + m[0][2]*(m[1][0]*m[2][1] - m[2][0]*m[1][1]);
        double scale = 1.0;
        for (int i = 0; i < 3; i++) {
            double length_sq = 0.0;
            for (int j = 0; j < 3; j++) length_sq += m[i][j] * m[i][j];
            if (!isfinite(length_sq) || length_sq <= 0.0) return 0;
            scale *= sqrt(length_sq);
        }
        if (!isfinite(det) || !isfinite(scale) || scale <= 0.0 || fabs(det) <= 1e-12 * scale) return 0;
        double inv[3][3];
        inv[0][0]=(m[1][1]*m[2][2]-m[2][1]*m[1][2])/det;
        inv[0][1]=(m[0][2]*m[2][1]-m[0][1]*m[2][2])/det;
        inv[0][2]=(m[0][1]*m[1][2]-m[0][2]*m[1][1])/det;
        inv[1][0]=(m[1][2]*m[2][0]-m[1][0]*m[2][2])/det;
        inv[1][1]=(m[0][0]*m[2][2]-m[0][2]*m[2][0])/det;
        inv[1][2]=(m[0][2]*m[1][0]-m[0][0]*m[1][2])/det;
        inv[2][0]=(m[1][0]*m[2][1]-m[1][1]*m[2][0])/det;
        inv[2][1]=(m[0][1]*m[2][0]-m[0][0]*m[2][1])/det;
        inv[2][2]=(m[0][0]*m[1][1]-m[0][1]*m[1][0])/det;
        /* B has lattice vectors as rows, so coefficient i is d dot inv[*][i]. */
        for (int i = 0; i < 3; i++) for (int j = 0; j < 3; j++) out->pinv[i][j] = inv[j][i];
    }

    for (int i = 0; i < dim; i++) {
        double norm_sq = 0.0;
        for (int j = 0; j < 3; j++) norm_sq += out->pinv[i][j] * out->pinv[i][j];
        if (!isfinite(norm_sq) || norm_sq <= 0.0) return 0;
        out->row_norm[i] = sqrt(norm_sq);
    }
    return 1;
}

/* Find the closest periodic image of d that lies within `tol`. The coefficient
   box is derived from the lattice pseudoinverse, so every possible image inside
   the threshold is enumerated exactly. `image` is the lattice translation of
   atom j in the convention used by d = atom_i - atom_j. Returns 1 when there is
   one, 0 when there is none and -1 when the images cannot be enumerated. */
static int periodic_bond_within(const PeriodicBondBasis *basis,
                                double dx, double dy, double dz, double tol,
                                int64_t image[3]) {
    double d[3] = {dx, dy, dz};
    int64_t lo[3] = {0, 0, 0}, hi[3] = {0, 0, 0};
    int64_t total = 1;
    for (int i = 0; i < basis->dim; i++) {
        double center = d[0] * basis->pinv[i][0] +
                        d[1] * basis->pinv[i][1] +
                        d[2] * basis->pinv[i][2];
        double bound = tol * basis->row_norm[i];
        if (!isfinite(center) || !isfinite(bound) || center < -1e15 || center > 1e15) return -1;
        double lo_d = ceil(center - bound - 1e-12);
        double hi_d = floor(center + bound + 1e-12);
        if (lo_d < -1e15 || hi_d > 1e15 || hi_d < lo_d) return 0;
        lo[i] = (int64_t)lo_d;
        hi[i] = (int64_t)hi_d;
        int64_t span = hi[i] - lo[i] + 1;
        if (span <= 0 || total > MAX_IMAGES_PER_PAIR / span) return -1;
        total *= span;
    }

    double tol_sq = tol * tol;
    int64_t n[3] = {lo[0], lo[1], lo[2]};
    int found = 0;
    double best = INFINITY;
    for (int64_t attempt = 0; attempt < total; attempt++) {
        double cx = d[0], cy = d[1], cz = d[2];
        for (int i = 0; i < basis->dim; i++) {
            double coefficient = (double)n[i];
            cx -= coefficient * basis->basis[i][0];
            cy -= coefficient * basis->basis[i][1];
            cz -= coefficient * basis->basis[i][2];
        }
        double distance_sq = cx * cx + cy * cy + cz * cz;
        /* The enumeration order is fixed, and the first image wins an exact tie,
           so that skewed and half-cell inputs give the same bonds every time. */
        if (distance_sq <= tol_sq && distance_sq < best) {
            found = 1;
            best = distance_sq;
            memcpy(image, n, sizeof(n));
        }

        for (int i = 0; i < basis->dim; i++) {
            if (n[i] < hi[i]) {
                n[i]++;
                break;
            }
            n[i] = lo[i];
        }
    }
    return found;
}

/* ----- Bins ----- */

/* An atom that can form bonds. */
typedef struct {
    int index;            /* in the scene's atom list */
    double position[3];
    double radius;
    double fraction[3];   /* along the periodic lattice vectors */
    int64_t bin[3];
} BondAtom;

typedef struct {
    PeriodicBondBasis lattice;
    double factor;            /* relative to RADIUS_SCALE */
    BondAtom *atoms;
    int natoms;

    /* An atom's coordinate along bin axis i is axis[i] dot position: a lattice
       fraction for the periodic axes, a number of bin widths for the others. */
    double axis[3][3];
    int64_t bins[3];          /* bins around a periodic axis, 0 for an open one */
    int only_nearest_image;   /* no pair can be bonded through any other image */

    /* Atoms by bin, in buckets: bucket b holds bucket_atoms[bucket_start[b]...
       bucket_start[b + 1] - 1] in ascending order. Different bins can share a
       bucket, so an atom's own bin has to be compared as well. */
    int *bucket_start;
    int *bucket_atoms;
    uint64_t bucket_mask;
    int64_t visited;

    MolEnvBond *bonds;
    int nbonds;
    int bond_capacity;
    int *degree;
} BondSearch;

static double length3(const double v[3]) {
    return sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]);
}

static void unit_cross(const double a[3], const double b[3], double out[3]) {
    out[0] = a[1] * b[2] - a[2] * b[1];
    out[1] = a[2] * b[0] - a[0] * b[2];
    out[2] = a[0] * b[1] - a[1] * b[0];
    double length = length3(out);
    for (int i = 0; i < 3; i++) out[i] /= length;
}

/* Unit vectors at right angles to the periodic lattice vectors, in the rows from
   lattice->dim on. Lattice translations do not move an atom along them. */
static void open_directions(const PeriodicBondBasis *lattice, double out[3][3]) {
    if (lattice->dim == 0) {
        for (int i = 0; i < 3; i++) for (int j = 0; j < 3; j++) out[i][j] = i == j;
    } else if (lattice->dim == 1) {
        const double *a = lattice->basis[0];
        int least = 0;
        for (int i = 1; i < 3; i++) if (fabs(a[i]) < fabs(a[least])) least = i;
        double helper[3] = {0.0, 0.0, 0.0};
        helper[least] = 1.0;
        unit_cross(a, helper, out[1]);
        unit_cross(a, out[1], out[2]);
    } else if (lattice->dim == 2) {
        unit_cross(lattice->basis[0], lattice->basis[1], out[2]);
    }
}

/* Width of a bin: the longest bond, with room for rounding errors in positions
   and lattice translations. They grow with the numbers involved, so atoms very
   far from the origin get wider bins instead of missing bonds. */
static double bin_width(const PeriodicBondBasis *lattice, double longest_bond, double farthest) {
    double magnitude = farthest;
    for (int i = 0; i < lattice->dim; i++) {
        double images = lattice->row_norm[i] * (2.0 * farthest + longest_bond) + 1.0;
        magnitude += images * length3(lattice->basis[i]);
    }
    return longest_bond * (1.0 + 1e-9) + 2e-6 + 1e-14 * magnitude;
}

/* Whether `periodic_bond_within` could give up on some pair. That makes the whole
   search fail, so no pair may be skipped and all atoms go into one bin. */
static int images_may_be_too_many(const PeriodicBondBasis *lattice, double longest_bond,
                                  double farthest) {
    double images = 1.0;
    for (int i = 0; i < lattice->dim; i++) {
        if (lattice->row_norm[i] * 2.0 * farthest > 1e14) return 1;
        images *= 2.0 * longest_bond * lattice->row_norm[i] + 2.0;
    }
    return images > MAX_IMAGES_PER_PAIR;
}

static void choose_bins(BondSearch *s, double longest_bond, double farthest) {
    const PeriodicBondBasis *lattice = &s->lattice;
    if (images_may_be_too_many(lattice, longest_bond, farthest)) {
        for (int i = 0; i < 3; i++) s->bins[i] = 1;
        s->only_nearest_image = 0;
        return;
    }
    double width = bin_width(lattice, longest_bond, farthest);
    open_directions(lattice, s->axis);
    s->only_nearest_image = 1;
    for (int i = 0; i < 3; i++) {
        if (i < lattice->dim) {
            memcpy(s->axis[i], lattice->pinv[i], sizeof(s->axis[i]));
            double fit = floor(1.0 / (width * lattice->row_norm[i]));
            s->bins[i] = (int64_t)fmin(fmax(fit, 1.0), MAX_BINS_PER_AXIS);
            /* Three bins make the cell more than twice as wide as a bond. */
            if (s->bins[i] < 3) s->only_nearest_image = 0;
        } else {
            for (int j = 0; j < 3; j++) s->axis[i][j] /= width;
            s->bins[i] = 0;
        }
    }
}

static void place_in_bin(const BondSearch *s, BondAtom *atom) {
    for (int i = 0; i < 3; i++) {
        int64_t bins = s->bins[i];
        if (bins == 1) { atom->bin[i] = 0; continue; }
        double coordinate = s->axis[i][0] * atom->position[0]
                          + s->axis[i][1] * atom->position[1]
                          + s->axis[i][2] * atom->position[2];
        if (bins == 0) { atom->bin[i] = (int64_t)floor(coordinate); continue; }
        atom->fraction[i] = coordinate;
        int64_t bin = (int64_t)((coordinate - floor(coordinate)) * (double)bins);
        /* A tiny negative fraction wraps to exactly 1. */
        atom->bin[i] = bin < bins ? bin : bins - 1;
    }
}

/* The bin itself and its neighbours along one axis. Around a periodic axis with
   one or two bins the neighbours coincide, and each may be visited only once. */
static int neighbour_bins(int64_t bins, int64_t bin, int64_t out[3]) {
    out[0] = bin;
    if (bins == 1) return 1;
    out[1] = bins > 0 && bin + 1 == bins ? 0 : bin + 1;
    if (bins == 2) return 2;
    out[2] = bins > 0 && bin == 0 ? bins - 1 : bin - 1;
    return 3;
}

static size_t bucket_of(const BondSearch *s, const int64_t bin[3]) {
    uint64_t h = (uint64_t)bin[0] * 0x9E3779B97F4A7C15u
               + (uint64_t)bin[1] * 0xC2B2AE3D27D4EB4Fu
               + (uint64_t)bin[2] * 0x165667B19E3779F9u;
    h ^= h >> 29;
    h *= 0xBF58476D1CE4E5B9u;
    h ^= h >> 32;
    return (size_t)(h & s->bucket_mask);
}

/* Counting sort of the atoms by bucket. Returns 0 without enough memory. */
static int fill_buckets(BondSearch *s) {
    size_t buckets = 1;
    while (buckets < (size_t)s->natoms) buckets *= 2;
    s->bucket_mask = buckets - 1;
    s->bucket_start = calloc(buckets + 1, sizeof(int));
    s->bucket_atoms = malloc((size_t)s->natoms * sizeof(int));
    if (!s->bucket_start || !s->bucket_atoms) return 0;
    for (int a = 0; a < s->natoms; a++) s->bucket_start[bucket_of(s, s->atoms[a].bin)]++;
    int total = 0;
    for (size_t b = 0; b <= buckets; b++) {
        total += s->bucket_start[b];
        s->bucket_start[b] = total;
    }
    /* Each start still points at the end of its bucket; filling backwards moves
       it to the front and leaves the atoms in ascending order. */
    for (int a = s->natoms - 1; a >= 0; a--) {
        size_t b = bucket_of(s, s->atoms[a].bin);
        s->bucket_atoms[--s->bucket_start[b]] = a;
    }
    return 1;
}

/* ----- Search ----- */

/* 1 when the atoms are bonded, with the lattice translation of b in `image`; 0
   when they are not; -1 when the images of b cannot be enumerated. */
static int bonded_image(const BondSearch *s, const BondAtom *a, const BondAtom *b,
                        int64_t image[3]) {
    double tol = (a->radius + b->radius) * s->factor;
    double rcut2 = tol * tol;
    double dx = a->position[0] - b->position[0];
    double dy = a->position[1] - b->position[1];
    double dz = a->position[2] - b->position[2];
    double direct_d2 = dx * dx + dy * dy + dz * dz;
    image[0] = image[1] = image[2] = 0;
    /* The pair as displayed wins whenever it is close enough. This keeps bonds
       in the home cell for atoms on a cell boundary, where a rounded periodic
       copy can be a few ulps closer. */
    if (direct_d2 <= rcut2 + 1e-12 * fmax(1.0, rcut2)) return 1;
    if (s->lattice.dim == 0) return 0;
    if (s->only_nearest_image) {
        int direct_is_nearest = 1;
        for (int i = 0; i < s->lattice.dim; i++) {
            if (fabs(a->fraction[i] - b->fraction[i]) >= 0.5) direct_is_nearest = 0;
        }
        if (direct_is_nearest) return 0;
    }
    return periodic_bond_within(&s->lattice, dx, dy, dz, tol, image);
}

static int is_same_site(const BondSearch *s, const BondAtom *a, const BondAtom *b) {
    if (s->lattice.dim == 0) return 0;
    int64_t image[3];
    return periodic_bond_within(&s->lattice, a->position[0] - b->position[0],
                                a->position[1] - b->position[1],
                                a->position[2] - b->position[2], (double)SAME_SITE, image) > 0;
}

static const char *add_bond(BondSearch *s, const BondAtom *a, const BondAtom *b,
                            const int64_t image[3]) {
    if (s->degree[a->index] >= MAX_BONDS_PER_ATOM || s->degree[b->index] >= MAX_BONDS_PER_ATOM) {
        return "one atom would have more than 128 bonds";
    }
    if (s->nbonds == MAX_BONDS) return "there are more than 2,000,000 bonds";
    if (s->nbonds == s->bond_capacity) {
        int capacity = s->bond_capacity > MAX_BONDS / 2 ? MAX_BONDS : s->bond_capacity * 2;
        MolEnvBond *grown = realloc(s->bonds, (size_t)capacity * sizeof(MolEnvBond));
        if (!grown) return "there is not enough memory";
        s->bonds = grown;
        s->bond_capacity = capacity;
    }
    MolEnvBond *bond = &s->bonds[s->nbonds++];
    bond->i = a->index;
    bond->j = b->index;
    memcpy(bond->image, image, sizeof(bond->image));
    s->degree[a->index]++;
    s->degree[b->index]++;
    return NULL;
}

typedef struct {
    int atom;
    int64_t image[3];
} Partner;

/* Adds the bonds from atom `a` to all later atoms, in ascending order. */
static const char *bond_to_later_atoms(BondSearch *s, int a) {
    const BondAtom *atom = &s->atoms[a];
    Partner partners[MAX_BONDS_PER_ATOM];
    int npartners = 0;

    int64_t near[3][3];
    int count[3];
    for (int i = 0; i < 3; i++) count[i] = neighbour_bins(s->bins[i], atom->bin[i], near[i]);
    for (int x = 0; x < count[0]; x++) for (int y = 0; y < count[1]; y++) for (int z = 0; z < count[2]; z++) {
        const int64_t bin[3] = {near[0][x], near[1][y], near[2][z]};
        size_t bucket = bucket_of(s, bin);
        int first = s->bucket_start[bucket], end = s->bucket_start[bucket + 1];
        s->visited += end - first;
        if (s->visited > MAX_PAIRS_VISITED) return "too many atoms lie close together";
        for (int k = first; k < end; k++) {
            int b = s->bucket_atoms[k];
            const BondAtom *other = &s->atoms[b];
            if (b <= a || memcmp(other->bin, bin, sizeof(bin)) != 0) continue;
            int64_t image[3];
            int bonded = bonded_image(s, atom, other, image);
            if (bonded < 0) return "the cell is too small for its atoms";
            if (!bonded || is_same_site(s, atom, other)) continue;
            if (npartners == MAX_BONDS_PER_ATOM) return "one atom would have more than 128 bonds";
            int slot = npartners++;
            for (; slot > 0 && partners[slot - 1].atom > b; slot--) partners[slot] = partners[slot - 1];
            partners[slot].atom = b;
            memcpy(partners[slot].image, image, sizeof(image));
        }
    }
    for (int k = 0; k < npartners; k++) {
        const char *problem = add_bond(s, atom, &s->atoms[partners[k].atom], partners[k].image);
        if (problem) return problem;
    }
    return NULL;
}

/* Collects the atoms that can form bonds and sorts them into bins. */
static const char *prepare_search(BondSearch *s, const MolEnvScene *scene) {
    if (scene->natoms > MOLENV_BOND_ATOM_LIMIT) return "there are more than 500,000 atoms";
    if (!periodic_bond_basis_init(scene, &s->lattice)) return "the cell vectors do not span a cell";

    size_t natoms = (size_t)scene->natoms;
    s->bond_capacity = scene->natoms * 4;
    s->atoms = calloc(natoms, sizeof(BondAtom));
    s->degree = calloc(natoms, sizeof(int));
    s->bonds = malloc((size_t)s->bond_capacity * sizeof(MolEnvBond));
    if (!s->atoms || !s->degree || !s->bonds) return "there is not enough memory";

    double largest_radius = 0.0, farthest = 0.0;
    for (int i = 0; i < scene->natoms; i++) {
        const MolEnvAtom *source = &scene->atoms[i];
        if (!has_radius(source->atomic_number)) continue;
        BondAtom *atom = &s->atoms[s->natoms++];
        atom->index = i;
        atom->radius = (double)scaled_radius(source->atomic_number);
        for (int j = 0; j < 3; j++) atom->position[j] = (double)source->coord[j];
        largest_radius = fmax(largest_radius, atom->radius);
        double distance = length3(atom->position);
        if (!isfinite(distance)) farthest = INFINITY;
        farthest = fmax(farthest, distance);
    }
    if (s->natoms < 2) return NULL;
    if (!isfinite(farthest)) return "a coordinate is not a finite number";

    choose_bins(s, 2.0 * largest_radius * s->factor, farthest);
    for (int a = 0; a < s->natoms; a++) place_in_bin(s, &s->atoms[a]);
    return fill_buckets(s) ? NULL : "there is not enough memory";
}

MolEnvBond* molenv_make_bonds(const MolEnvScene *scene, float factor, int *out_nbonds,
                              const char **out_problem) {
    *out_nbonds = 0;
    *out_problem = NULL;
    if (!scene || scene->natoms <= 0 || !isfinite(factor) || factor < 0.0f) return NULL;

    BondSearch search;
    memset(&search, 0, sizeof(search));
    search.factor = (double)(factor / RADIUS_SCALE);
    const char *problem = prepare_search(&search, scene);
    if (!problem && search.natoms >= 2) {
        for (int a = 0; a < search.natoms && !problem; a++) problem = bond_to_later_atoms(&search, a);
    }
    free(search.atoms);
    free(search.degree);
    free(search.bucket_start);
    free(search.bucket_atoms);
    if (problem) {
        free(search.bonds);
        *out_problem = problem;
        return NULL;
    }
    *out_nbonds = search.nbonds;
    return search.bonds;
}

void molenv_free_bonds(MolEnvBond *bonds) { free(bonds); }
