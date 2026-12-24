#include "molenv_parse.h"
#include <ctype.h>
#include <errno.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>

static __thread char last_error[512];

const char* molenv_last_error(void) { return last_error; }

static void set_error(const char *path, int line, const char *reason) {
    if (line > 0) snprintf(last_error, sizeof(last_error), "%s:%d: %s", path, line, reason);
    else          snprintf(last_error, sizeof(last_error), "%s: %s", path, reason);
}

/* True only if `x` is a finite double that still fits a float. sscanf %lf can
   parse a value like 1e39 (finite, within DBL_RANGE) that overflows to +inf on a
   (float) cast — an isfinite() check alone would let that non-finite float into
   the scene. Guard the cast the same way a human would inspect a value. */
static int in_float_range(double x) {
    return isfinite(x) && x >= -FLT_MAX && x <= FLT_MAX;
}

/* Consume a leading UTF-8 BOM (EF BB BF) if present. For non-BOM files the first
   3 bytes are put back by rewinding, so callers see the file unchanged. */
static void molenv_skip_bom(FILE *fp) {
    int a = fgetc(fp), b = fgetc(fp), c = fgetc(fp);
    if (a == 0xEF && b == 0xBB && c == 0xBF) return;
    rewind(fp);
}

void molenv_grid_free(MolEnvGrid *g) {
    if (!g) return;
    free(g->values);
}

void molenv_scene_free(MolEnvScene *s) {
    if (!s) return;
    free(s->atoms);
    molenv_grid_free(s->grid);
    free(s->grid);
    free(s);
}

static MolEnvScene* new_scene(const char *path) {
    MolEnvScene *s = calloc(1, sizeof(MolEnvScene));
    if (!s) { set_error(path, 0, "out of memory"); return NULL; }
    s->periodic_dim = 3;
    return s;
}

/* Symbol -> atomic number (H..Og, Z=1..118). C-local table; returns 0 if not
   found. molenv_symbol_to_z() compares up to 3 chars, so every standard symbol
   (all 1-2 letters) matches unambiguously. */
static const struct { const char* sym; int z; } el[] = {
  {"H",1},{"He",2},{"Li",3},{"Be",4},{"B",5},{"C",6},{"N",7},{"O",8},
  {"F",9},{"Ne",10},{"Na",11},{"Mg",12},{"Al",13},{"Si",14},{"P",15},
  {"S",16},{"Cl",17},{"Ar",18},{"K",19},{"Ca",20},{"Sc",21},{"Ti",22},
  {"V",23},{"Cr",24},{"Mn",25},{"Fe",26},{"Co",27},{"Ni",28},{"Cu",29},
  {"Zn",30},{"Ga",31},{"Ge",32},{"As",33},{"Se",34},{"Br",35},{"Kr",36},
  {"Rb",37},{"Sr",38},{"Y",39},{"Zr",40},{"Nb",41},{"Mo",42},{"Tc",43},
  {"Ru",44},{"Rh",45},{"Pd",46},{"Ag",47},{"Cd",48},{"In",49},{"Sn",50},
  {"Sb",51},{"Te",52},{"I",53},{"Xe",54},{"Cs",55},{"Ba",56},{"La",57},
  {"Ce",58},{"Pr",59},{"Nd",60},{"Pm",61},{"Sm",62},{"Eu",63},{"Gd",64},
  {"Tb",65},{"Dy",66},{"Ho",67},{"Er",68},{"Tm",69},{"Yb",70},{"Lu",71},
  {"Hf",72},{"Ta",73},{"W",74},{"Re",75},{"Os",76},{"Ir",77},{"Pt",78},
  {"Au",79},{"Hg",80},{"Tl",81},{"Pb",82},{"Bi",83},{"Po",84},{"At",85},
  {"Rn",86},{"Fr",87},{"Ra",88},{"Ac",89},{"Th",90},{"Pa",91},{"U",92},
  {"Np",93},{"Pu",94},{"Am",95},{"Cm",96},{"Bk",97},{"Cf",98},{"Es",99},
  {"Fm",100},{"Md",101},{"No",102},{"Lr",103},{"Rf",104},{"Db",105},
  {"Sg",106},{"Bh",107},{"Hs",108},{"Mt",109},{"Ds",110},{"Rg",111},
  {"Cn",112},{"Nh",113},{"Fl",114},{"Mc",115},{"Lv",116},{"Ts",117},
  {"Og",118}
};
static int molenv_symbol_to_z(const char *s) {
    /* Fold the input to lowercase (ASCII only) so "Fe"/"fe"/"FE" all match.
       The stored tables are title-cased ("Fe"); lowercase each on the fly for
       comparison without modifying them. */
    char t[4]={0}; for(int i=0;i<3 && s[i]; i++) t[i]=tolower((unsigned char)s[i]);
    for (size_t i=0;i<sizeof(el)/sizeof(el[0]);i++) {
        if (tolower((unsigned char)el[i].sym[0]) != t[0]) continue;
        char u[4]={0};
        for (int j=0;j<3 && el[i].sym[j];j++) u[j]=tolower((unsigned char)el[i].sym[j]);
        if (strcmp(t,u)==0) return el[i].z;
    }
    return 0;
}

int molenv_element_of_label(const char *label) {
    label += strspn(label, " \t");
    if (isdigit((unsigned char)*label)) {
        char *end = NULL;
        long number = strtol(label, &end, 10);
        return *end == '\0' && number <= 118 ? (int)number : 0;
    }
    size_t letters = 0;
    while (isalpha((unsigned char)label[letters])) letters++;
    /* "Bq" is a ghost atom, not boron. */
    if (letters == 0 || strncasecmp(label, "bq", 2) == 0) return 0;
    if (letters == 1 && strchr("DdTt", *label)) return 1;   /* deuterium, tritium */
    char symbol[3] = {label[0], letters > 1 ? label[1] : '\0', '\0'};
    int z = molenv_symbol_to_z(symbol);
    if (z > 0 || letters == 1) return z;
    symbol[1] = '\0';
    return molenv_symbol_to_z(symbol);
}

static double det3d(const double m[3][3]) {
    return m[0][0]*(m[1][1]*m[2][2] - m[2][1]*m[1][2])
         - m[0][1]*(m[1][0]*m[2][2] - m[2][0]*m[1][2])
         + m[0][2]*(m[1][0]*m[2][1] - m[2][0]*m[1][1]);
}

/* Validate only the active periodic subspace. A slab/polymer may embed a
   rank-two/rank-one lattice in 3D, while a crystal/QE/POSCAR cell must be full
   rank. The tolerance is relative to the vector lengths so tiny valid cells
   and near-singular malformed cells are not confused. */
static int cell_rank_usable(const double cell[3][3], int periodic_dim) {
    if (periodic_dim <= 0) return 1;
    if (periodic_dim == 1) {
        double n = 0.0;
        for (int j = 0; j < 3; j++) n += cell[0][j] * cell[0][j];
        return isfinite(n) && n > 1e-30;
    }
    if (periodic_dim == 2) {
        double a2 = 0.0, b2 = 0.0, dot = 0.0;
        for (int j = 0; j < 3; j++) {
            a2 += cell[0][j] * cell[0][j];
            b2 += cell[1][j] * cell[1][j];
            dot += cell[0][j] * cell[1][j];
        }
        double gram_det = a2 * b2 - dot * dot;
        double scale = a2 * b2;
        return isfinite(gram_det) && isfinite(scale) && scale > 0.0 && gram_det > 1e-12 * scale;
    }
    double det = det3d(cell);
    double scale = 1.0;
    for (int i = 0; i < 3; i++) {
        double n = 0.0;
        for (int j = 0; j < 3; j++) n += cell[i][j] * cell[i][j];
        if (!isfinite(n) || n <= 0.0) return 0;
        scale *= sqrt(n);
    }
    return isfinite(det) && isfinite(scale) && scale > 0.0 && fabs(det) > 1e-12 * scale;
}

static int parse_bounded_long(const char *token, long minimum, long maximum, long *out) {
    errno = 0;
    char *end = NULL;
    long value = strtol(token, &end, 10);
    if (errno == ERANGE || end == token || *end != '\0' || value < minimum || value > maximum) return 0;
    *out = value;
    return 1;
}

/* ----- Reading lines ----- */

/* Reads a text file line by line, whatever the length of its lines, and keeps
   track of its place, so that a frame of an animation can be found again. */
typedef struct {
    const char *path;
    FILE *fp;
    char *text;        /* the current line */
    size_t capacity;
    int64_t start;     /* where the current line starts in the file */
    int64_t next;      /* where the line after it starts */
    int number;        /* of the current line, from 1 */
    int again;         /* next_line returns the current line once more */
} LineReader;

static int open_lines(LineReader *in, const char *path) {
    memset(in, 0, sizeof *in);
    in->path = path;
    in->fp = fopen(path, "r");
    if (!in->fp) { set_error(path, 0, "cannot open file"); return 0; }
    molenv_skip_bom(in->fp);
    in->next = ftello(in->fp);
    return 1;
}

static void close_lines(LineReader *in) {
    fclose(in->fp);
    free(in->text);
}

static int next_line(LineReader *in) {
    if (in->again) { in->again = 0; return 1; }
    ssize_t length = getline(&in->text, &in->capacity, in->fp);
    if (length < 0) return 0;
    in->start = in->next;
    in->next += length;
    in->number++;
    return 1;
}

/* Makes the current line the next one again. */
static void unread_line(LineReader *in) { in->again = 1; }

/* The next line that is neither blank nor a comment. */
static int next_data_line(LineReader *in) {
    while (next_line(in)) {
        const char *p = in->text + strspn(in->text, " \t\r\n");
        if (*p != '\0' && *p != '#') return 1;
    }
    return 0;
}

static int line_error(const LineReader *in, const char *reason) {
    set_error(in->path, in->number, reason);
    return 0;
}

/* ----- Frames of an animation ----- */

static unsigned line_check(const char *text) {
    unsigned hash = 2166136261u;
    for (; *text && *text != '\r' && *text != '\n'; text++) hash = (hash ^ (unsigned char)*text) * 16777619u;
    return hash;
}

/* The frame that starts with the next line. */
static MolEnvFrame frame_here(LineReader *in) {
    MolEnvFrame frame;
    memset(&frame, 0, sizeof frame);
    frame.offset = in->again ? in->start : in->next;
    frame.lines_before = in->again ? in->number - 1 : in->number;
    if (next_line(in)) {
        frame.check = line_check(in->text);
        unread_line(in);
    }
    return frame;
}

/* Moves to the first line of a frame. The check tells when another program has
   rewritten the file in the meantime. */
static int go_to_frame(LineReader *in, const MolEnvFrame *frame) {
    in->next = frame->offset;
    in->number = frame->lines_before;
    in->again = 0;
    if (fseeko(in->fp, (off_t)frame->offset, SEEK_SET) != 0 || !next_line(in) ||
        line_check(in->text) != frame->check) {
        set_error(in->path, 0, "the file has changed since it was opened");
        return 0;
    }
    unread_line(in);
    return 1;
}

static int add_frame(MolEnvFrames *list, const MolEnvFrame *frame) {
    if (list->count == list->capacity) {
        int capacity = list->capacity ? 2 * list->capacity : 64;
        MolEnvFrame *grown = realloc(list->frames, (size_t)capacity * sizeof *grown);
        if (!grown) return 0;
        list->frames = grown;
        list->capacity = capacity;
    }
    list->frames[list->count++] = *frame;
    return 1;
}

void molenv_frames_free(MolEnvFrames *list) {
    free(list->frames);
    memset(list, 0, sizeof *list);
}

/* A frame reaches to the start of the next one, or to the end of the file. */
static void end_last_frame(MolEnvFrames *list, int64_t end) {
    if (list->count > 0 && list->frames[list->count - 1].end == 0) list->frames[list->count - 1].end = end;
}

int molenv_index_marker(const char *path, const char *marker, MolEnvFrames *out) {
    last_error[0] = '\0';
    memset(out, 0, sizeof *out);
    LineReader in;
    if (!open_lines(&in, path)) return 0;
    while (next_line(&in)) {
        if (!strstr(in.text, marker)) continue;
        end_last_frame(out, in.start);
        unread_line(&in);
        MolEnvFrame frame = frame_here(&in);
        next_line(&in);
        if (!add_frame(out, &frame)) { set_error(path, 0, "out of memory"); break; }
    }
    end_last_frame(out, in.next);
    close_lines(&in);
    return out->count;
}

/* Where a column of a line starts, counted from 0. */
static const char *column_at(const char *line, int column) {
    line += strspn(line, " \t");
    for (; column > 0; column--) {
        line += strcspn(line, " \t\r\n");
        line += strspn(line, " \t");
    }
    return line;
}

/* True for a line with a name and three numbers in the given columns. It looks at the first
   characters only: to pass over the atoms of a frame must cost much less than to read them. */
static int has_name_and_numbers(const char *line, int name, int position) {
    if (strcspn(column_at(line, name), "\r\n") == 0) return 0;
    line = column_at(line, position);
    for (int field = 0; field < 3; field++) {
        int number = isdigit((unsigned char)*line) || *line == '-' || *line == '+' || *line == '.' ||
                     strncasecmp(line, "nan", 3) == 0 || strncasecmp(line, "inf", 3) == 0;
        if (!number) return 0;
        line = column_at(line, 1);
    }
    return 1;
}

/* True for "name x y z ...". */
static int is_atom_row(const char *line) { return has_name_and_numbers(line, 0, 1); }

/* ----- XSF / AXSF ----- */

/* Extract the first whitespace-delimited token, uppercased. Returns length. */
static int first_tok(const char *line, char *out, int cap) {
    while (*line==' '||*line=='\t') line++;
    int i=0;
    while (*line && *line!=' ' && *line!='\t' && *line!='\n' && *line!='\r' && i<cap-1) out[i++]=*line++;
    out[i]='\0';
    for (int k=0;k<i;k++) out[k]=toupper((unsigned char)out[k]);
    return i;
}

/* Skips up to and including a line that starts with one of two words. Returns 0
   when the file ends first. */
static int skip_past(LineReader *in, const char *end, const char *other_end) {
    char key[64];
    while (next_line(in)) {
        first_tok(in->text, key, sizeof key);
        if (strcmp(key, end) == 0 || strcmp(key, other_end) == 0) return 1;
    }
    return 0;
}

/* The start of the data of a grid: "BEGIN_DATAGRID_3D_name", also seen without
   BEGIN_ and as "DATAGRID3D". */
static int is_grid_header(const char *key) {
    if (strncmp(key, "BEGIN_", 6) == 0) key += 6;
    return strncmp(key, "DATAGRID_", 9) == 0 || strcmp(key, "DATAGRID3D") == 0 || strcmp(key, "DATAGRID2D") == 0;
}

static int opens_grid(const char *key) {
    return is_grid_header(key) || strncmp(key, "BEGIN_BLOCK_DATAGRID", 20) == 0;
}

static int read_point(LineReader *in, float point[3], const char *problem) {
    if (!next_data_line(in) || sscanf(in->text, "%f %f %f", &point[0], &point[1], &point[2]) < 3 ||
        !isfinite(point[0]) || !isfinite(point[1]) || !isfinite(point[2])) return line_error(in, problem);
    return 1;
}

static int read_grid_values(LineReader *in, MolEnvGrid *g, long count) {
    g->minval = FLT_MAX;
    g->maxval = -FLT_MAX;
    long filled = 0;
    while (filled < count) {
        if (!next_line(in)) return line_error(in, "the file ends inside a data grid");
        const char *p = in->text;
        char *end;
        float value;
        while (filled < count && (value = strtof(p, &end), end != p)) {
            if (!isfinite(value)) return line_error(in, "a value of the data grid is not a finite number");
            g->values[filled++] = value;
            if (value < g->minval) g->minval = value;
            if (value > g->maxval) g->maxval = value;
            p = end;
        }
        if (filled < count && p[strspn(p, " \t\r\n")] != '\0')
            return line_error(in, "the data grid has fewer values than announced");
    }
    return 1;
}

/* Reads a data grid. `key` is the first word, in capitals, of the line before:

     BEGIN_BLOCK_DATAGRID_3D
       comment
       BEGIN_DATAGRID_3D_name
         nx ny nz              a 2D grid has nx ny
         origin
         spanning vectors      three, or two for a 2D grid
         nx*ny*nz values, x running fastest
       END_DATAGRID_3D

   The lines around the inner block may be missing. */
static int read_grid(LineReader *in, const char *key, MolEnvGrid *g) {
    char header[64];
    snprintf(header, sizeof header, "%s", key);
    while (!is_grid_header(header)) {
        if (!next_data_line(in)) return line_error(in, "the file ends inside a data grid");
        first_tok(in->text, header, sizeof header);
        if (!is_grid_header(header) && g->ident[0] == '\0')
            snprintf(g->ident, sizeof g->ident, "%.*s", (int)strcspn(in->text, "\r\n"), in->text);
    }
    const char *name = strstr(header, "DATAGRID") + 8;
    name += strspn(name, "_");
    g->dim = *name == '2' ? 2 : 3;
    name += strspn(name, "23D");
    name += strspn(name, "_");
    if (g->ident[0] == '\0') snprintf(g->ident, sizeof g->ident, "%s", name);

    const long value_limit = 25000000;
    char word[3][64];
    long n[3] = {1, 1, 1};
    if (!next_data_line(in) || sscanf(in->text, "%63s %63s %63s", word[0], word[1], word[2]) < g->dim)
        return line_error(in, "a data grid needs its number of points");
    for (int axis = 0; axis < g->dim; axis++)
        if (!parse_bounded_long(word[axis], 1, value_limit, &n[axis]))
            return line_error(in, "the number of points of a data grid is out of range");
    if (n[0] * n[1] > value_limit || n[0] * n[1] * n[2] > value_limit)
        return line_error(in, "a data grid has more than 25,000,000 points");
    for (int axis = 0; axis < 3; axis++) g->n[axis] = (int)n[axis];

    if (!read_point(in, g->orig, "malformed origin of a data grid")) return 0;
    for (int axis = 0; axis < g->dim; axis++)
        if (!read_point(in, g->vec[axis], "malformed spanning vector of a data grid")) return 0;

    long count = n[0] * n[1] * n[2];
    g->values = malloc((size_t)count * sizeof *g->values);
    if (!g->values) return line_error(in, "out of memory");
    if (!read_grid_values(in, g, count)) return 0;
    if (!skip_past(in, "END_DATAGRID_3D", "END_DATAGRID_2D")) return line_error(in, "END_DATAGRID is missing");
    return 1;
}

/* What the lines of an XSF file have set so far. It carries over from one frame
   of an animation to the next: a fixed cell is given only once. */
typedef struct {
    LineReader in;
    double cell[3][3];
    int have_cell;
    int periodic_dim;
    int has_structure;   /* a keyword of a structure was seen */
} XSFReader;

static int open_xsf(XSFReader *r, const char *path) {
    memset(r, 0, sizeof *r);
    r->periodic_dim = 3;
    return open_lines(&r->in, path);
}

/* Reads "Z x y z" or "Symbol x y z". Returns what is wrong with the line, or NULL. */
static const char *read_xsf_atom(const char *line, MolEnvAtom *atom) {
    char name[16];
    double x, y, z;
    if (sscanf(line, "%15s %lf %lf %lf", name, &x, &y, &z) < 4)
        return "an atom needs an element and three coordinates";
    if (!in_float_range(x) || !in_float_range(y) || !in_float_range(z))
        return "a coordinate is not a finite number";
    char *end = NULL;
    long number = strtol(name, &end, 10);
    if (*end == '\0') {
        atom->atomic_number = (number >= 1 && number <= 118) ? (int)number : 0;
        snprintf(atom->label, sizeof atom->label, "%ld", number);
    } else {
        atom->atomic_number = molenv_symbol_to_z(name);
        snprintf(atom->label, sizeof atom->label, "%s", name);
    }
    atom->coord[0] = (float)x;
    atom->coord[1] = (float)y;
    atom->coord[2] = (float)z;
    return NULL;
}

/* PRIMCOORD: the number of atoms, then one line for each. */
static int read_primcoord(XSFReader *r, MolEnvScene *out) {
    LineReader *in = &r->in;
    char word[64];
    long count = 0;
    if (!next_data_line(in)) return line_error(in, "the file ends after PRIMCOORD");
    if (sscanf(in->text, "%63s", word) != 1 || !parse_bounded_long(word, 1, 500000, &count))
        return line_error(in, "the number of atoms is not between 1 and 500000");

    MolEnvAtom *atoms = NULL;
    if (out && !(atoms = calloc((size_t)count, sizeof *atoms))) return line_error(in, "out of memory");
    for (long i = 0; i < count; i++) {
        const char *problem = NULL;
        if (!next_data_line(in)) problem = "the file ends inside a list of atoms";
        else if (atoms) problem = read_xsf_atom(in->text, &atoms[i]);
        else if (!is_atom_row(in->text)) problem = "the list of atoms is shorter than announced";
        if (problem) { free(atoms); return line_error(in, problem); }
    }
    if (out) { out->atoms = atoms; out->natoms = (int)count; }
    return 1;
}

/* Turns fractional coordinates into Cartesian ones. */
static int place_in_cell(double cell[3][3], MolEnvAtom *atom, const char *line) {
    double f[3];
    if (sscanf(line, "%*s %lf %lf %lf", &f[0], &f[1], &f[2]) < 3) return 0;
    for (int axis = 0; axis < 3; axis++) {
        double x = f[0] * cell[0][axis] + f[1] * cell[1][axis] + f[2] * cell[2][axis];
        if (!in_float_range(x)) return 0;
        atom->coord[axis] = (float)x;
    }
    return 1;
}

/* ATOMS, ATOMS_FRAC: one line for each atom, up to the first line that is not one. */
static int read_atom_list(XSFReader *r, MolEnvScene *out, int fractional) {
    LineReader *in = &r->in;
    if (fractional && !r->have_cell) return line_error(in, "ATOMS_FRAC before PRIMVEC");
    MolEnvAtom *atoms = NULL;
    int count = 0, capacity = 0;
    const char *problem = NULL;
    while (!problem && next_data_line(in)) {
        if (!is_atom_row(in->text)) { unread_line(in); break; }
        if (!out) continue;
        if (count == capacity) {
            capacity = capacity ? 2 * capacity : 64;
            MolEnvAtom *grown = count < 500000 ? realloc(atoms, (size_t)capacity * sizeof *atoms) : NULL;
            if (!grown) { problem = "too many atoms"; break; }
            atoms = grown;
        }
        problem = read_xsf_atom(in->text, &atoms[count]);
        if (!problem && fractional && !place_in_cell(r->cell, &atoms[count], in->text))
            problem = "a coordinate is not a finite number";
        count++;
    }
    if (problem) { free(atoms); return line_error(in, problem); }
    if (out) { out->atoms = atoms; out->natoms = count; }
    return 1;
}

static int read_primvec(XSFReader *r) {
    for (int row = 0; row < 3; row++) {
        double v[3];
        if (!next_data_line(&r->in)) return line_error(&r->in, "the file ends inside PRIMVEC");
        if (sscanf(r->in.text, "%lf %lf %lf", &v[0], &v[1], &v[2]) < 3)
            return line_error(&r->in, "a cell vector needs three numbers");
        for (int axis = 0; axis < 3; axis++) {
            if (!in_float_range(v[axis])) return line_error(&r->in, "a cell vector is not finite");
            r->cell[row][axis] = v[axis];
        }
    }
    r->have_cell = 1;
    return 1;
}

static int skip_lines(LineReader *in, long count) {
    while (count-- > 0) if (!next_line(in)) return line_error(in, "the file ends too early");
    return 1;
}

/* CONVCOORD: "atoms cells", then atoms x cells lines. They repeat the atoms of PRIMCOORD. */
static int skip_convcoord(LineReader *in) {
    char atoms_text[64], cells_text[64];
    long atoms = 0, cells = 0;
    if (!next_data_line(in)) return line_error(in, "the file ends after CONVCOORD");
    if (sscanf(in->text, "%63s %63s", atoms_text, cells_text) != 2 ||
        !parse_bounded_long(atoms_text, 1, 500000, &atoms) ||
        !parse_bounded_long(cells_text, 0, 500000, &cells))
        return line_error(in, "CONVCOORD needs the number of atoms and of cells");
    return skip_lines(in, atoms * cells);
}

/* A scene keeps its first grid; all others are passed over. */
static int read_or_skip_grid(LineReader *in, const char *key, MolEnvScene *out) {
    if (!out || out->grid) {
        skip_past(in, "END_DATAGRID_3D", "END_DATAGRID_2D");
        return 1;
    }
    out->grid = calloc(1, sizeof *out->grid);
    if (!out->grid) return line_error(in, "out of memory");
    return read_grid(in, key, out->grid);
}

/* DIM-GROUP: the number of periodic directions and the group. */
static int read_dimension(XSFReader *r) {
    int dimension = -1;
    if (next_data_line(&r->in)) sscanf(r->in.text, "%d", &dimension);
    if (dimension < 0 || dimension > 3) return line_error(&r->in, "the dimension is not between 0 and 3");
    r->periodic_dim = dimension;
    return 1;
}

/* Reads up to and including the next list of atoms. `out` gets the atoms and a
   grid that comes before them. Without `out` they are passed over, which is how
   the frames of an animation are found. */
static int read_xsf_atoms(XSFReader *r, MolEnvScene *out) {
    LineReader *in = &r->in;
    char key[64];
    int ok = 1;
    while (ok && next_data_line(in)) {
        first_tok(in->text, key, sizeof key);
        if (opens_grid(key)) { ok = read_or_skip_grid(in, key, out); continue; }
        if (strcmp(key, "INFO") == 0 || strcmp(key, "BEGIN_INFO") == 0) {
            skip_past(in, "END_INFO", "INFO_END");
            continue;
        }
        int before = r->has_structure;
        r->has_structure = 1;
        if (strcmp(key, "PRIMCOORD") == 0) return read_primcoord(r, out);
        if (strcmp(key, "ATOMS") == 0) return read_atom_list(r, out, 0);
        if (strcmp(key, "ATOMS_FRAC") == 0) return read_atom_list(r, out, 1);
        if (strcmp(key, "CRYSTAL") == 0) r->periodic_dim = 3;
        else if (strcmp(key, "SLAB") == 0) r->periodic_dim = 2;
        else if (strcmp(key, "POLYMER") == 0) r->periodic_dim = 1;
        else if (strcmp(key, "MOLECULE") == 0) r->periodic_dim = 0;
        else if (strcmp(key, "DIM-GROUP") == 0) ok = read_dimension(r);
        else if (strcmp(key, "PRIMVEC") == 0) ok = read_primvec(r);
        else if (strcmp(key, "CONVVEC") == 0) ok = skip_lines(in, 3);
        else if (strcmp(key, "CONVCOORD") == 0) ok = skip_convcoord(in);
        else r->has_structure = before;   /* a keyword that is of no use here */
    }
    if (ok) set_error(in->path, 0, "no atoms found (PRIMCOORD or ATOMS)");
    return 0;
}

static int finish_xsf(const XSFReader *r, MolEnvScene *s) {
    s->periodic_dim = r->periodic_dim;
    s->is_crystal = r->have_cell;
    for (int i = 0; i < 3; i++)
        for (int j = 0; j < 3; j++) s->cell[i][j] = (float)r->cell[i][j];
    if (!r->have_cell || cell_rank_usable(r->cell, r->periodic_dim)) return 1;
    set_error(r->in.path, 0, "singular periodic cell");
    return 0;
}

/* The grid of a structure usually follows its atoms. */
static int read_grid_after_atoms(XSFReader *r, MolEnvScene *s) {
    char key[64];
    while (!s->grid && next_data_line(&r->in)) {
        first_tok(r->in.text, key, sizeof key);
        if (opens_grid(key) && !read_or_skip_grid(&r->in, key, s)) return 0;
    }
    return 1;
}

MolEnvScene* parse_xsf(const char *path) {
    last_error[0] = '\0';
    XSFReader r;
    if (!open_xsf(&r, path)) return NULL;
    MolEnvScene *s = new_scene(path);
    int ok = 0;
    if (s && read_xsf_atoms(&r, s)) {
        ok = read_grid_after_atoms(&r, s) && finish_xsf(&r, s);
    } else if (s && s->grid && s->grid->values && !r.has_structure) {
        /* a data grid on its own */
        s->periodic_dim = 0;
        snprintf(s->title, sizeof s->title, "grid data");
        ok = 1;
    }
    close_lines(&r.in);
    if (ok) return s;
    molenv_scene_free(s);
    return NULL;
}

/* ANIMSTEPS precedes the first atoms. Returns the number of frames that the file
   announces, 0 with an error set when it is no animation. */
static long read_animsteps(LineReader *in) {
    char key[64], word[64];
    long steps = 0;
    while (next_data_line(in)) {
        first_tok(in->text, key, sizeof key);
        if (strcmp(key, "ANIMSTEPS") == 0) {
            if (sscanf(in->text, "%*s %63s", word) != 1 || !parse_bounded_long(word, 1, 500000, &steps))
                return line_error(in, "the number of frames is not between 1 and 500000");
            return steps;
        }
        if (strcmp(key, "PRIMCOORD") == 0 || strncmp(key, "ATOMS", 5) == 0 || opens_grid(key)) break;
    }
    set_error(in->path, 0, "the file has no ANIMSTEPS line and so no frames");
    return 0;
}

int molenv_index_axsf(const char *path, MolEnvFrames *out) {
    last_error[0] = '\0';
    memset(out, 0, sizeof *out);
    XSFReader r;
    if (!open_xsf(&r, path)) return 0;
    out->announced = (int)read_animsteps(&r.in);
    close_lines(&r.in);
    if (out->announced == 0 || !open_xsf(&r, path)) return 0;
    while (out->count < out->announced) {
        MolEnvFrame frame = frame_here(&r.in);
        memcpy(frame.cell, r.cell, sizeof frame.cell);
        frame.have_cell = r.have_cell;
        frame.periodic_dim = r.periodic_dim;
        if (!read_xsf_atoms(&r, NULL)) break;   /* the frames before this one are still good */
        frame.end = r.in.next;
        if (!add_frame(out, &frame)) { set_error(path, 0, "out of memory"); break; }
    }
    close_lines(&r.in);
    return out->count;
}

MolEnvScene* molenv_read_axsf_frame(const char *path, const MolEnvFrame *frame) {
    last_error[0] = '\0';
    XSFReader r;
    if (!open_xsf(&r, path)) return NULL;
    memcpy(r.cell, frame->cell, sizeof r.cell);
    r.have_cell = frame->have_cell;
    r.periodic_dim = frame->periodic_dim;
    MolEnvScene *s = go_to_frame(&r.in, frame) ? new_scene(path) : NULL;
    if (s && !(read_xsf_atoms(&r, s) && finish_xsf(&r, s))) {
        molenv_scene_free(s);
        s = NULL;
    }
    close_lines(&r.in);
    return s;
}

/* ----- XYZ -----

   A frame is the number of atoms, a line of text, and "name x y z" for each atom.
   Columns after these, such as forces or charges, are ignored, and so are blank lines
   before a frame and between its atoms.

   In extended XYZ files, which ASE and OVITO write, the line of text has the cell and the columns:
   Lattice="ax ay az bx by bz cx cy cz" Properties=species:S:1:pos:R:3 pbc="T T F" */

typedef struct {
    int is_extended;
    int name, position;    /* columns, counted from 0 */
    int periodic_dim;      /* 0 without a cell */
    double cell[3][3];
} XYZHeader;

/* The value of a key in such a line, without quotes. Returns 0 when the line does not have the key. */
static int xyz_value(const char *line, const char *key, char *value, size_t size) {
    while (*line) {
        line += strspn(line, " \t\r\n");
        size_t length = strcspn(line, "= \t\r\n");
        int is_key = length == strlen(key) && strncasecmp(line, key, length) == 0;
        line += length;
        if (*line != '=') continue;
        line++;
        int is_quoted = *line == '"' || *line == '\'';
        char quote[2] = {*line, '\0'};
        line += is_quoted;
        length = strcspn(line, is_quoted ? quote : " \t\r\n");
        if (is_key) { snprintf(value, size, "%.*s", (int)length, line); return 1; }
        line += length;
        if (is_quoted && *line) line++;
    }
    return 0;
}

/* "T T F" is a slab and "T F F" a polymer. Without the key, and for axes in another order, the
   structure repeats along all of them. */
static int xyz_periodic_dim(const char *line) {
    char text[64], flags[3][8];
    if (!xyz_value(line, "pbc", text, sizeof text) ||
        sscanf(text, "%7s %7s %7s", flags[0], flags[1], flags[2]) != 3) return 3;
    int repeats[3];
    for (int i = 0; i < 3; i++) repeats[i] = flags[i][0] == 'T' || flags[i][0] == 't' || flags[i][0] == '1';
    if (!repeats[0] && !repeats[1] && !repeats[2]) return 0;
    if (repeats[0] && !repeats[2]) return repeats[1] ? 2 : 1;
    return 3;
}

/* Reads the current line, which is the text of a frame. */
static int read_xyz_header(LineReader *in, XYZHeader *head) {
    char text[1024];
    memset(head, 0, sizeof *head);
    head->position = 1;
    if (xyz_value(in->text, "Properties", text, sizeof text)) {
        char name[32], kind;
        int column = 0, width = 0, used = 0;
        head->is_extended = 1;
        head->name = head->position = -1;
        for (const char *p = text; sscanf(p, "%31[^:]:%c:%d%n", name, &kind, &width, &used) == 3;
             p += used + (p[used] == ':')) {
            if (width < 1 || width > 1000) break;
            int is_name = strcasecmp(name, "species") == 0 || strcasecmp(name, "element") == 0 || strcasecmp(name, "Z") == 0;
            if (is_name && head->name < 0) head->name = column;
            if (strcasecmp(name, "pos") == 0 && width == 3) head->position = column;
            column += width;
        }
        if (head->name < 0 || head->position < 0) return line_error(in, "Properties has no columns for species and pos");
    }
    if (xyz_value(in->text, "Lattice", text, sizeof text)) {
        double (*c)[3] = head->cell;
        head->is_extended = 1;
        if (sscanf(text, "%lf %lf %lf %lf %lf %lf %lf %lf %lf", &c[0][0], &c[0][1], &c[0][2], &c[1][0], &c[1][1],
                   &c[1][2], &c[2][0], &c[2][1], &c[2][2]) != 9) return line_error(in, "the Lattice is not nine numbers");
        int is_zero = 1;
        for (int i = 0; i < 9; i++) {
            if (!in_float_range(c[i / 3][i % 3])) return line_error(in, "the Lattice is not nine finite numbers");
            is_zero = is_zero && c[i / 3][i % 3] == 0.0;
        }
        if (!is_zero && !cell_rank_usable(head->cell, 3)) return line_error(in, "the Lattice has no volume");
        head->periodic_dim = is_zero ? 0 : xyz_periodic_dim(in->text);
    }
    return 1;
}

/* The number of atoms, which is the first word of a frame. */
static int read_xyz_count(LineReader *in, int *count) {
    char word[64];
    long value = 0;
    if (sscanf(in->text, "%63s", word) != 1 || !parse_bounded_long(word, 1, 500000, &value))
        return line_error(in, "no atom count: a frame starts with the number of its atoms, from 1 to 500000");
    *count = (int)value;
    return next_line(in) || line_error(in, "the file ends after the number of atoms");
}

static int next_xyz_row(LineReader *in) {
    while (next_line(in)) {
        if (in->text[strspn(in->text, " \t\r\n")] != '\0') return 1;
    }
    return line_error(in, "the file ends before the last atom");
}

int molenv_index_xyz(const char *path, MolEnvFrames *out) {
    last_error[0] = '\0';
    memset(out, 0, sizeof *out);
    LineReader in;
    if (!open_lines(&in, path)) return 0;
    while (next_line(&in)) {
        if (in.text[strspn(in.text, " \t\r\n")] == '\0') continue;
        unread_line(&in);
        MolEnvFrame frame = frame_here(&in);
        next_line(&in);
        XYZHeader head;
        int ok = read_xyz_count(&in, &frame.natoms) && read_xyz_header(&in, &head);
        for (int i = 0; ok && i < frame.natoms; i++) {
            ok = next_xyz_row(&in) &&
                 (has_name_and_numbers(in.text, head.name, head.position) ||
                  line_error(&in, "an atom needs a name and three coordinates"));
        }
        if (!ok) break;   /* the frames before this one are still good */
        frame.end = in.next;
        if (!add_frame(out, &frame)) { set_error(path, 0, "out of memory"); break; }
    }
    if (out->count == 0 && last_error[0] == '\0') set_error(path, 0, "the file is empty");
    close_lines(&in);
    return out->count;
}

static int read_xyz_atoms(LineReader *in, MolEnvScene *out) {
    int count = 0;
    XYZHeader head;
    if (!next_line(in) || !read_xyz_count(in, &count) || !read_xyz_header(in, &head)) return 0;
    if (!head.is_extended) snprintf(out->title, sizeof out->title, "%.*s", (int)strcspn(in->text, "\r\n"), in->text);
    out->periodic_dim = head.periodic_dim;
    out->is_crystal = head.periodic_dim > 0;
    for (int i = 0; i < 3; i++)
        for (int j = 0; j < 3; j++) out->cell[i][j] = (float)head.cell[i][j];
    out->atoms = calloc((size_t)count, sizeof *out->atoms);
    if (!out->atoms) return line_error(in, "out of memory");
    out->natoms = count;
    for (int i = 0; i < count; i++) {
        MolEnvAtom *atom = &out->atoms[i];
        char name[16];
        double p[3];
        if (!next_xyz_row(in)) return 0;
        if (sscanf(column_at(in->text, head.name), "%15s", name) != 1 ||
            sscanf(column_at(in->text, head.position), "%lf %lf %lf", &p[0], &p[1], &p[2]) != 3)
            return line_error(in, "an atom needs a name and three coordinates");
        for (int axis = 0; axis < 3; axis++) {
            if (!in_float_range(p[axis])) return line_error(in, "a coordinate is not a finite number");
            atom->coord[axis] = (float)p[axis];
        }
        snprintf(atom->label, sizeof atom->label, "%s", name);
        atom->atomic_number = molenv_element_of_label(name);
    }
    return 1;
}

MolEnvScene* molenv_read_xyz_frame(const char *path, const MolEnvFrame *frame) {
    last_error[0] = '\0';
    LineReader in;
    if (!open_lines(&in, path)) return NULL;
    MolEnvScene *s = go_to_frame(&in, frame) ? new_scene(path) : NULL;
    if (s && !read_xyz_atoms(&in, s)) { molenv_scene_free(s); s = NULL; }
    close_lines(&in);
    return s;
}

/* ----- PDB -----

   A frame is a run of ATOM and HETATM records up to MODEL, ENDMDL or END. Some programs
   write only END between the steps of a trajectory. */

static int is_pdb_atom(const char *line) {
    return strncmp(line, "ATOM  ", 6) == 0 || strncmp(line, "HETATM", 6) == 0;
}

static int ends_pdb_model(const char *line) {
    return strncmp(line, "END", 3) == 0 || strncmp(line, "MODEL ", 6) == 0;
}

/* Copies the columns `first` to `last`, counted from 1, without the blanks around them. */
static void pdb_field(const char *line, int first, int last, char *out) {
    size_t length = strcspn(line, "\r\n");
    size_t start = (size_t)first - 1, end = length < (size_t)last ? length : (size_t)last;
    while (start < end && line[start] == ' ') start++;
    while (end > start && line[end - 1] == ' ') end--;
    if (start < end) memcpy(out, line + start, end - start);
    out[start < end ? end - start : 0] = '\0';
}

/* The residues of proteins and nucleic acids hold no element with a symbol of two letters,
   so there "HG11" is hydrogen and "CA" is carbon, in whichever column the name starts. */
static int is_biological(const char *residue) {
    static const char *names = " ALA ARG ASN ASP CYS GLN GLU GLY HIS ILE LEU LYS MET PHE PRO SER THR TRP TYR VAL"
                               " A C G U I DA DC DG DT DU DI ";
    char key[8];
    snprintf(key, sizeof key, " %s ", residue);
    return residue[0] != '\0' && strstr(names, key) != NULL;
}

/* The element is in columns 77 and 78. Older files leave them empty or have other text
   there; then it follows from the name of the atom, whose symbol ends in column 14. */
static int pdb_element(const char *line) {
    char element[4], name[8], residue[4];
    pdb_field(line, 77, 78, element);
    int z = isalpha((unsigned char)element[0]) ? molenv_symbol_to_z(element) : 0;
    if (z > 0) return z;
    if (strcasecmp(element, "D") == 0) return 1;
    pdb_field(line, 13, 16, name);
    pdb_field(line, 18, 20, residue);
    const char *letters = name + strspn(name, "0123456789");   /* as in "1HB" */
    char symbol[3] = {letters[0], '\0', '\0'};
    int one_letter = line[12] == ' ' || letters != name || is_biological(residue);
    /* An ion has its own name as residue: "ZN    ZN". */
    if (!one_letter || strcasecmp(name, residue) == 0) symbol[1] = letters[0] ? letters[1] : '\0';
    return molenv_element_of_label(symbol);
}

static int read_pdb_atom(LineReader *in, MolEnvAtom *atom) {
    static const int columns[3] = {31, 39, 47};
    for (int axis = 0; axis < 3; axis++) {
        char text[12], *end = NULL;
        pdb_field(in->text, columns[axis], columns[axis] + 7, text);
        double value = strtod(text, &end);
        if (end == text || *end != '\0' || !in_float_range(value))
            return line_error(in, "columns 31 to 54 of an atom must hold its coordinates");
        atom->coord[axis] = (float)value;
    }
    atom->atomic_number = pdb_element(in->text);
    pdb_field(in->text, 13, 16, atom->label);
    return 1;
}

/* CRYST1 with the group P 1: the atoms fill the cell. With another group the file has only
   the asymmetric unit, which is shown as a molecule. Without a cell a program writes 1 1 1. */
static void read_pdb_cell(const char *line, MolEnvFrame *frame) {
    char text[12], group[12];
    double edge[3], angle[3];
    for (int i = 0; i < 3; i++) {
        pdb_field(line, 7 + 9 * i, 15 + 9 * i, text);
        edge[i] = atof(text);
        pdb_field(line, 34 + 7 * i, 40 + 7 * i, text);
        angle[i] = atof(text) * M_PI / 180;
    }
    pdb_field(line, 56, 66, group);
    frame->have_cell = 0;
    if ((group[0] && strcmp(group, "P 1") != 0 && strcmp(group, "P1") != 0) || edge[0] <= 1.5) return;
    double y = (cos(angle[0]) - cos(angle[1]) * cos(angle[2])) / sin(angle[2]);
    double z = sqrt(1 - cos(angle[1]) * cos(angle[1]) - y * y);
    double cell[3][3] = {{edge[0], 0, 0},
                         {edge[1] * cos(angle[2]), edge[1] * sin(angle[2]), 0},
                         {edge[2] * cos(angle[1]), edge[2] * y, edge[2] * z}};
    memcpy(frame->cell, cell, sizeof cell);
    frame->have_cell = cell_rank_usable(cell, 3);
}

int molenv_index_pdb(const char *path, MolEnvFrames *out) {
    last_error[0] = '\0';
    memset(out, 0, sizeof *out);
    LineReader in;
    if (!open_lines(&in, path)) return 0;
    MolEnvFrame cell;
    memset(&cell, 0, sizeof cell);
    int in_model = 0;
    while (next_line(&in)) {
        if (strncmp(in.text, "CRYST1", 6) == 0) read_pdb_cell(in.text, &cell);
        if (ends_pdb_model(in.text)) in_model = 0;
        if (!is_pdb_atom(in.text)) continue;
        if (!in_model) {
            unread_line(&in);
            MolEnvFrame frame = frame_here(&in);
            next_line(&in);
            memcpy(frame.cell, cell.cell, sizeof frame.cell);
            frame.have_cell = cell.have_cell;
            if (!add_frame(out, &frame)) { set_error(path, 0, "out of memory"); break; }
            in_model = 1;
        }
        MolEnvFrame *frame = &out->frames[out->count - 1];
        frame->natoms++;
        frame->end = in.next;
        if (frame->natoms > 500000) { line_error(&in, "more than 500000 atoms"); out->count--; break; }
    }
    if (out->count == 0 && last_error[0] == '\0') set_error(path, 0, "the file has no ATOM or HETATM records");
    close_lines(&in);
    return out->count;
}

/* The title, or what a file without one has in its place. */
static void read_pdb_title(const char *path, char title[256]) {
    static const char *records[] = {"TITLE ", "COMPND", "HEADER"};
    LineReader in;
    int best = 3;
    if (!open_lines(&in, path)) return;
    while (best > 0 && next_line(&in) && !is_pdb_atom(in.text)) {
        for (int i = 0; i < best; i++) {
            if (strncmp(in.text, records[i], 6) != 0 || strlen(in.text) < 11) continue;
            pdb_field(in.text, 11, 80, title);
            if (title[0]) best = i;
        }
    }
    close_lines(&in);
}

MolEnvScene* molenv_read_pdb_frame(const char *path, const MolEnvFrame *frame) {
    last_error[0] = '\0';
    LineReader in;
    if (!open_lines(&in, path)) return NULL;
    MolEnvScene *s = go_to_frame(&in, frame) ? new_scene(path) : NULL;
    int ok = 0;
    if (s) {
        read_pdb_title(path, s->title);
        s->is_crystal = frame->have_cell;
        s->periodic_dim = frame->have_cell ? 3 : 0;
        for (int i = 0; i < 3; i++)
            for (int j = 0; j < 3; j++) s->cell[i][j] = (float)frame->cell[i][j];
        s->atoms = calloc((size_t)frame->natoms, sizeof *s->atoms);
        ok = s->atoms != NULL;
        while (ok && s->natoms < frame->natoms) {
            ok = next_line(&in) || line_error(&in, "the file has changed since it was opened");
            if (ok && is_pdb_atom(in.text)) ok = read_pdb_atom(&in, &s->atoms[s->natoms++]);
        }
    }
    close_lines(&in);
    if (ok) return s;
    molenv_scene_free(s);
    return NULL;
}

/* ----- Quantum Espresso PWscf output (.pwo, .out) -----

   Every list of the atoms is a frame: the one at the top of the output, with the
   starting structure, and then one for each step. The cell of a step comes from the
   latest CELL_PARAMETERS block, or from the crystal axes at the top. The forces and the
   energy of a step are read in Swift, from the same part of the file. */

/* 1 bohr in angstrom. */
#define BOHR_TO_ANG 0.529177210903f

/* What a PWscf output has said so far about the run and the cell. */
typedef struct {
    LineReader in;
    double alat;         /* lattice parameter in bohr; 0 until it is given */
    int natoms;          /* 0 until it is given */
    double cell[3][3];   /* in angstrom */
    int have_cell;
} PWOReader;

static int open_pwo(PWOReader *r, const char *path) {
    memset(r, 0, sizeof *r);
    return open_lines(&r->in, path);
}

/* Dispatch a unit token (alat|angstrom|bohr|crystal). Sets *scale (multiplier to
   Angstroms) and, for crystal, *frac=1. alat scales by alat_ang (Bohr->Å).
   Returns 0 on success, -1 if the unit is unknown (not bohr/angstrom/alat/crystal).
   Uses strcasecmp so valid uppercase tokens like (BOHR) are not silently ignored. */
static int unit_scales(const char *unit, double alat_ang, double *scale, int *frac) {
    *scale = 1.0; *frac = 0;
    if (strcasecmp(unit, "bohr") == 0) *scale = BOHR_TO_ANG;
    else if (strcasecmp(unit, "alat") == 0) {
        if (!isfinite(alat_ang) || alat_ang <= 0.0) return -1;
        *scale = alat_ang;
    }
    else if (strcasecmp(unit, "crystal") == 0) { *scale = 1.0; *frac = 1; }
    else if (strcasecmp(unit, "angstrom") == 0) { /* scale already 1 */ }
    else return -1;
    return 0;
}

/* The unit after a card name: "(angstrom)", "angstrom" or "(alat= 10.2)", which
   also sets *alat. A card without one is in units of alat. */
static void read_unit(const char *after_name, char unit[16], double *alat) {
    const char *p = after_name + strspn(after_name, " \t({");
    size_t length = strcspn(p, " \t=)}\r\n");
    if (length == 0) { p = "alat"; length = 4; }
    snprintf(unit, 16, "%.*s", (int)(length < 15 ? length : 15), p);
    const char *equals = strchr(after_name, '=');
    double value = equals ? atof(equals + 1) : 0;
    if (value > 0 && isfinite(value)) *alat = value;
}

/* Reads three vectors, written as "x y z" or "a(1) = ( x y z )". */
static int read_vectors(PWOReader *r, double scale, const char *what) {
    double cell[3][3];
    for (int row = 0; row < 3; row++) {
        if (!next_line(&r->in)) return line_error(&r->in, what);
        const char *values = strrchr(r->in.text, '(');
        values = strchr(r->in.text, '=') && values ? values + 1 : r->in.text;
        double *v = cell[row];
        if (sscanf(values, "%lf %lf %lf", &v[0], &v[1], &v[2]) < 3) return line_error(&r->in, what);
        for (int axis = 0; axis < 3; axis++) {
            v[axis] *= scale;
            if (!in_float_range(v[axis])) return line_error(&r->in, what);
        }
    }
    memcpy(r->cell, cell, sizeof r->cell);
    r->have_cell = 1;
    return 1;
}

/* Takes in a line about the run or the cell and ignores any other. Returns 0
   with an error set when such a line makes no sense. */
static int read_run_data(PWOReader *r, const char *line) {
    if (strncmp(line, "lattice parameter (a", 20) == 0) {
        const char *equals = strchr(line, '=');
        double alat = equals ? atof(equals + 1) : 0;
        if (!isfinite(alat) || alat <= 0) return line_error(&r->in, "the lattice parameter is not a positive number");
        r->alat = alat;
    } else if (strncmp(line, "celldm(1)=", 10) == 0) {
        /* the same number with more digits, but 0 when only A was given */
        double alat = atof(line + 10);
        if (r->alat > 0 && fabs(alat - r->alat) < 1e-4 * r->alat) r->alat = alat;
    } else if (strncmp(line, "number of atoms/cell", 20) == 0) {
        const char *equals = strrchr(line, '=');
        char word[64];
        long count = 0;
        r->natoms = equals && sscanf(equals + 1, "%63s", word) == 1 &&
                    parse_bounded_long(word, 1, 500000, &count) ? (int)count : 0;
    } else if (strncmp(line, "crystal axes", 12) == 0) {
        return r->alat <= 0 || read_vectors(r, r->alat * (double)BOHR_TO_ANG, "malformed crystal axes");
    } else if (strncmp(line, "CELL_PARAMETERS", 15) == 0) {
        char unit[16];
        double alat = r->alat, scale = 1;
        int fractional = 0;
        read_unit(line + 15, unit, &alat);
        if (unit_scales(unit, alat * (double)BOHR_TO_ANG, &scale, &fractional) != 0 || fractional)
            return line_error(&r->in, "unknown unit of CELL_PARAMETERS");
        return read_vectors(r, scale, "malformed CELL_PARAMETERS");
    }
    return 1;
}

static const char *after_blanks(const char *text) { return text + strspn(text, " \t"); }

/* ----- Lists of the atoms ----- */

typedef enum {
    NO_ATOMS,
    POSITIONS_CARD,     /* ATOMIC_POSITIONS (unit), then "H  0.1 0.2 0.3" */
    FIRST_POSITIONS,    /* at the top: "1  H  tau( 1) = ( 0.1 0.2 0.3 )", in units of alat */
    OLD_STEP            /* PWscf 1.x: "H  0.1 0.2 0.3" or "0.1 0.2 0.3  2", in units of alat */
} AtomList;

static AtomList atom_list(const char *line) {
    if (strncmp(line, "ATOMIC_POSITIONS", 16) == 0) return POSITIONS_CARD;
    if (strncmp(line, "site n.", 7) == 0 && (strstr(line, "a_0 units") || strstr(line, "alat units")))
        return FIRST_POSITIONS;
    if (strncmp(line, "Search of equilibrium positions", 31) == 0 ||
        strncmp(line, "Final estimate of positions", 27) == 0 ||
        strncmp(line, "Entering Dynamics", 17) == 0) return OLD_STEP;
    return NO_ATOMS;
}

/* Reads an atom in any of these forms. The name stays empty when the line has only the
   number of the type. Returns 0 when the line is no atom. */
static int read_pwo_atom(const char *line, char name[16], double p[3]) {
    const char *list = strstr(line, "tau(");
    name[0] = '\0';
    if (list) {
        list = strstr(list, "= (");
        return list && sscanf(line, "%*s %15s", name) == 1 &&
               sscanf(list + 3, "%lf %lf %lf", &p[0], &p[1], &p[2]) == 3;
    }
    if (isalpha((unsigned char)*after_blanks(line)))
        return sscanf(line, "%15s %lf %lf %lf", name, &p[0], &p[1], &p[2]) == 4;
    int type = 0;
    return sscanf(line, "%lf %lf %lf %d", &p[0], &p[1], &p[2], &type) == 4 && type > 0;
}

/* Moves from the title of a list to its first atom. The title of an old step has other
   lines after it; in later versions an ATOMIC_POSITIONS block follows instead. */
static int go_to_atoms(PWOReader *r, AtomList list) {
    char name[16];
    double p[3];
    for (int others = 0; list == OLD_STEP && others < 6; others++) {
        if (!next_line(&r->in)) return 0;
        int found = read_pwo_atom(r->in.text, name, p);
        if (found || atom_list(after_blanks(r->in.text)) != NO_ATOMS) {
            unread_line(&r->in);
            return found;
        }
    }
    return list != OLD_STEP;
}

/* Passes over the atoms of a list. Returns 0 when some are missing. */
static int skip_atoms(PWOReader *r, AtomList list) {
    char name[16];
    double p[3];
    if (!go_to_atoms(r, list)) return 0;
    for (int i = 0; i < r->natoms; i++) {
        if (!next_line(&r->in)) return 0;
        int found = list == POSITIONS_CARD ? is_atom_row(r->in.text) : read_pwo_atom(r->in.text, name, p);
        if (!found) { unread_line(&r->in); return 0; }
    }
    return r->natoms > 0;
}

/* The names of the atoms, from the list at the top. */
static int read_names(const PWOReader *steps, MolEnvScene *out) {
    PWOReader r;
    if (!open_pwo(&r, steps->in.path)) return 0;
    while (next_line(&r.in) && atom_list(after_blanks(r.in.text)) != FIRST_POSITIONS) {}
    char name[16];
    double p[3];
    int count = 0;
    while (count < out->natoms && next_line(&r.in) && read_pwo_atom(r.in.text, name, p) && name[0]) {
        MolEnvAtom *atom = &out->atoms[count++];
        snprintf(atom->label, sizeof atom->label, "%s", name);
        atom->atomic_number = molenv_element_of_label(name);
    }
    close_lines(&r.in);
    return count == out->natoms || line_error(&steps->in, "the output does not name the atoms");
}

/* Reads a list of the atoms; its title is the current line. */
static int read_positions(PWOReader *r, MolEnvScene *out) {
    LineReader *in = &r->in;
    AtomList list = atom_list(after_blanks(in->text));
    char unit[16] = "alat";
    double alat = r->alat, scale = 1;
    int fractional = 0, named = 1;
    if (list == POSITIONS_CARD) read_unit(after_blanks(in->text) + 16, unit, &alat);
    if (unit_scales(unit, alat * (double)BOHR_TO_ANG, &scale, &fractional) != 0)
        return line_error(in, "unknown unit of ATOMIC_POSITIONS");
    if (fractional && !r->have_cell) return line_error(in, "fractional positions without a cell");
    if (r->natoms < 1) return line_error(in, "the number of atoms is not known");
    if (!go_to_atoms(r, list)) return line_error(in, "a step without atoms");

    out->atoms = calloc((size_t)r->natoms, sizeof *out->atoms);
    if (!out->atoms) return line_error(in, "out of memory");
    out->natoms = r->natoms;
    for (int i = 0; i < r->natoms; i++) {
        MolEnvAtom *atom = &out->atoms[i];
        char name[16];
        double p[3];
        if (!next_line(in) || !read_pwo_atom(in->text, name, p))
            return line_error(in, "a step has fewer atoms than the calculation");
        for (int axis = 0; axis < 3; axis++) {
            double x = scale * p[axis];
            if (fractional) x = p[0] * r->cell[0][axis] + p[1] * r->cell[1][axis] + p[2] * r->cell[2][axis];
            if (!in_float_range(x)) return line_error(in, "a coordinate is not a finite number");
            atom->coord[axis] = (float)x;
        }
        snprintf(atom->label, sizeof atom->label, "%s", name);
        atom->atomic_number = molenv_element_of_label(name);
        if (!name[0]) named = 0;
    }
    return named || read_names(r, out);
}

int molenv_index_pwo(const char *path, MolEnvFrames *out) {
    last_error[0] = '\0';
    memset(out, 0, sizeof *out);
    PWOReader r;
    if (!open_pwo(&r, path)) return 0;
    int ok = 1;
    while (ok && next_line(&r.in)) {
        const char *line = after_blanks(r.in.text);
        AtomList list = atom_list(line);
        /* A last calculation at the relaxed cell prints the top of the output again. */
        if (list == FIRST_POSITIONS && out->count > 0) continue;
        if (list != NO_ATOMS) {
            end_last_frame(out, r.in.start);
            unread_line(&r.in);
            MolEnvFrame frame = frame_here(&r.in);
            memcpy(frame.cell, r.cell, sizeof frame.cell);
            frame.have_cell = r.have_cell;
            frame.alat = r.alat;
            frame.natoms = r.natoms;
            /* A step that is being written, or was cut off, is no frame yet. */
            ok = next_line(&r.in) && (!skip_atoms(&r, list) || add_frame(out, &frame));
        } else if (strstr(line, "Forces acting on atoms")) {
            out->force_blocks++;
        } else if (strstr(line, "bands (ev)")) {
            out->has_bands = 1;
        } else {
            ok = read_run_data(&r, line);
        }
    }
    end_last_frame(out, r.in.next);
    close_lines(&r.in);
    return out->count;
}

MolEnvScene* molenv_read_pwo_frame(const char *path, const MolEnvFrame *frame) {
    last_error[0] = '\0';
    PWOReader r;
    if (!open_pwo(&r, path)) return NULL;
    memcpy(r.cell, frame->cell, sizeof r.cell);
    r.have_cell = frame->have_cell;
    r.alat = frame->alat;
    r.natoms = frame->natoms;
    MolEnvScene *s = NULL;
    if (go_to_frame(&r.in, frame) && next_line(&r.in) && (s = new_scene(path))) {
        s->is_crystal = r.have_cell;
        for (int i = 0; i < 3; i++)
            for (int j = 0; j < 3; j++) s->cell[i][j] = (float)r.cell[i][j];
        snprintf(s->title, sizeof s->title, "QE PWscf output");
        int ok = read_positions(&r, s);
        if (ok && r.have_cell && !cell_rank_usable(r.cell, 3)) {
            set_error(path, 0, "singular cell");
            ok = 0;
        }
        if (!ok) { molenv_scene_free(s); s = NULL; }
    }
    close_lines(&r.in);
    return s;
}

/* ----- POSCAR / CONTCAR / VASP ----- */

/* Split a line into whitespace-delimited tokens, respecting single- and
   double-quoted strings (a quoted value never splits on internal spaces).
   Tokens point into the (mutated) line buffer. Returns token count on
   success, or -1 if an unterminated quoted string is encountered. */
static int split_tokens(char *p, char **toks, int maxtoks) {
    int n = 0;
    while (*p && n < maxtoks) {
        while (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r') p++;
        if (*p == '\0') break;
        char *start;
        if (*p == '\'' || *p == '"') {
            char q = *p++; start = p;
            while (*p && *p != q && *p != '\n' && *p != '\r') p++;
            if (*p == q) { *p++ = '\0'; }
            else { return -1; }
        } else {
            start = p;
            while (*p && *p != ' ' && *p != '\t' && *p != '\n' && *p != '\r') p++;
            if (*p) { *p++ = '\0'; }
        }
        toks[n++] = start;
    }
    return n;
}

/* Strictly parse a non-negative decimal integer token. Returns 1 on success
   (value written to *out), 0 on any malformed / non-integer / negative /
   out-of-range input. A token like "1abc" or "1.5" is rejected (must be
   fully consumed). */
static int parse_nonneg_int(const char *tok, int *out) {
    char *endp = NULL;
    long v = strtol(tok, &endp, 10);
    if (endp == tok || *endp != '\0') return 0;       /* not a pure integer */
    if (v < 0) return 0;                               /* negative count */
    if (v > 500000L) return 0;                          /* per-species cap */
    *out = (int)v;
    return 1;
}

static int parse_finite_double(const char *tok, double *out) {
    char *endp = NULL;
    double v = strtod(tok, &endp);
    if (endp == tok || *endp != '\0' || !isfinite(v)) return 0;
    *out = v;
    return 1;
}

/* VASP files name potentials: "Si_pv" is silicon, and VASP 6 adds a hash, "Si_pv/1a2b3c". */
static void poscar_name(const char *word, char *name, size_t size) {
    snprintf(name, size, "%.*s", (int)strcspn(word, "_/"), word);
}

/* VASP 4 files have no line for the elements, but often name them in the title. */
static int names_in_title(const char *title, int count, char names[][8]) {
    char text[256], *words[34];
    snprintf(text, sizeof text, "%s", title);
    if (split_tokens(text, words, 34) != count) return 0;
    for (int i = 0; i < count; i++) {
        poscar_name(words[i], names[i], sizeof names[i]);
        if (molenv_symbol_to_z(names[i]) == 0) return 0;
    }
    return 1;
}

MolEnvScene* parse_poscar(const char *path) {
    last_error[0] = '\0';
    FILE *fp = fopen(path, "r");
    if (!fp) { set_error(path, 0, "cannot open file"); return NULL; }
    molenv_skip_bom(fp);

    char line[1024], title[256] = {0};
    int ln = 0;

    /* line 1: comment / title */
    if (!fgets(line, sizeof(line), fp)) {
        fclose(fp); set_error(path, 1, "unexpected end of file"); return NULL;
    }
    ln++;
    size_t tlen = strlen(line);
    while (tlen > 0 && (line[tlen-1] == '\n' || line[tlen-1] == '\r' || line[tlen-1] == ' ')) line[--tlen] = '\0';
    snprintf(title, sizeof(title), "%s", line);

    /* line 2: a factor for everything, the volume of the cell as a negative number, or a factor for each of
       x, y and z */
    if (!fgets(line, sizeof(line), fp)) {
        fclose(fp); set_error(path, ln, "unexpected end at scaling factor"); return NULL;
    }
    ln++;
    double scale = 1.0, scales[3];
    char *scale_tok[4];
    int scale_nt = split_tokens(line, scale_tok, 4);
    if (scale_nt < 1 || !parse_finite_double(scale_tok[0], &scale) || scale == 0.0) {
        fclose(fp); set_error(path, ln, "malformed scaling factor"); return NULL;
    }
    scales[0] = scale;
    int has_three = scale_nt >= 3 && parse_finite_double(scale_tok[1], &scales[1]) && parse_finite_double(scale_tok[2], &scales[2]);
    if (has_three && !(scales[0] > 0 && scales[1] > 0 && scales[2] > 0)) {
        fclose(fp); set_error(path, ln, "three scaling factors must be positive"); return NULL;
    }

    /* lines 3-5: lattice vectors, read RAW (unscaled) so we can apply the VASP
       volume convention uniformly. */
    double cellv[3][3];
    for (int r = 0; r < 3; r++) {
        if (!fgets(line, sizeof(line), fp)) {
            fclose(fp); set_error(path, ln, "unexpected end in lattice"); return NULL;
        }
        ln++;
        double u, v, w;
        if (sscanf(line, "%lf %lf %lf", &u, &v, &w) < 3 ||
            !isfinite(u) || !isfinite(v) || !isfinite(w)) {
            fclose(fp); set_error(path, ln, "malformed lattice vector"); return NULL;
        }
        cellv[r][0] = u; cellv[r][1] = v; cellv[r][2] = w;
    }

    /* Resolve the effective (always-positive) per-axis lattice scale.
       VASP convention: a negative scaling factor is the target CELL VOLUME,
       not a negative multiplier. We scale the lattice so that det(cell) equals
       the desired volume: s = (|targetVol| / |det(raw)|)^(1/3). A positive
       factor stays a uniform multiplicative scale as before. */
    double latScale = scale;
    if (scale < 0.0) {
        double det = cellv[0][0] * (cellv[1][1] * cellv[2][2] - cellv[2][1] * cellv[1][2])
                   - cellv[0][1] * (cellv[1][0] * cellv[2][2] - cellv[2][0] * cellv[1][2])
                   + cellv[0][2] * (cellv[1][0] * cellv[2][1] - cellv[2][0] * cellv[1][1]);
        double v0 = fabs(det);
        if (!isfinite(v0) || v0 <= 0.0) {
            fclose(fp); set_error(path, ln, "negative POSCAR scale requires a non-singular lattice"); return NULL;
        }
        latScale = cbrt(fabs(scale) / v0);
    }
    /* Validate latScale: cbrt of a non-finite or negative value can produce NaN/inf
       which silently corrupts the cell. */
    if (!isfinite(latScale) || latScale <= 0.0) {
        fclose(fp); set_error(path, ln, "non-finite lattice scale in POSCAR"); return NULL;
    }
    if (!has_three) scales[0] = scales[1] = scales[2] = latScale;
    for (int r = 0; r < 3; r++)
        for (int c = 0; c < 3; c++) {
            cellv[r][c] *= scales[c];
            if (!in_float_range(cellv[r][c])) {
                fclose(fp); set_error(path, ln, "non-finite cell vector in POSCAR"); return NULL;
            }
        }
    if (!cell_rank_usable(cellv, 3)) {
        fclose(fp); set_error(path, ln, "singular cell in POSCAR"); return NULL;
    }

    /* line 6: element symbols (VASP 5+) or counts (VASP 4). Strict 32-token
       cap: the species/counts arrays are fixed at 32, so a surplus-token line is
       malformed input, not silently truncated data. */
    if (!fgets(line, sizeof(line), fp)) {
        fclose(fp); set_error(path, ln, "unexpected end at species"); return NULL;
    }
    ln++;
    char *stoks[64];
    int snt = split_tokens(line, stoks, 64);
    if (snt > 32) {
        fclose(fp); set_error(path, ln, "too many species tokens in POSCAR (max 32)"); return NULL;
    }
    int vasp5 = 0;
    char species[32][8];
    int nspecies = 0;
    int counts[32] = {0};
    int ncounts = 0;

    /* VASP 5 carries a species line of non-numeric tokens; VASP 4 is all ints. */
    if (snt > 0 && !(snt == 1 && isdigit((unsigned char)stoks[0][0]))) {
        /* Heuristic: if the first token parses as a bare integer AND the line is
           the only species line, treat it as VASP 4 counts instead. */
        char *end = NULL;
        long test = strtol(stoks[0], &end, 10);
        (void)test;
        if (end && *end == '\0') {
            /* first token is a pure integer: VASP 4 counts line */
            vasp5 = 0;
        } else {
            vasp5 = 1;
        }
    }

    if (vasp5) {
        for (int i = 0; i < snt && i < 32; i++) {
            poscar_name(stoks[i], species[i], sizeof(species[0]));
            nspecies++;
        }
        /* read the counts line */
        if (!fgets(line, sizeof(line), fp)) {
            fclose(fp); set_error(path, ln, "unexpected end at counts"); return NULL;
        }
        ln++;
        int nt = split_tokens(line, stoks, 64);
        /* VASP5 cardinality: counts must match the number of declared species. */
        if (nt != nspecies) {
            fclose(fp); set_error(path, ln, "POSCAR species/count mismatch"); return NULL;
        }
        for (int i = 0; i < nt && i < 32; i++) {
            int c;
            if (!parse_nonneg_int(stoks[i], &c)) {
                fclose(fp); set_error(path, ln, "malformed POSCAR species count"); return NULL;
            }
            counts[i] = c; ncounts++;
        }
    } else {
        for (int i = 0; i < snt && i < 32; i++) {
            int c;
            if (!parse_nonneg_int(stoks[i], &c)) {
                fclose(fp); set_error(path, ln, "malformed POSCAR species count"); return NULL;
            }
            counts[i] = c; ncounts++;
        };
        if (names_in_title(title, ncounts, species)) nspecies = ncounts;
    }

    long long total = 0;
    for (int i = 0; i < ncounts; i++) total += counts[i];
    if (total <= 0 || total > 500000LL) {
        fclose(fp); set_error(path, ln, "unreasonable atom count in POSCAR"); return NULL;
    }

    /* Optional "Selective dynamics" line, then the coordinate mode line. */
    if (!fgets(line, sizeof(line), fp)) {
        fclose(fp); set_error(path, ln, "unexpected end at coord mode"); return NULL;
    }
    ln++;
    {
        char *q = line;
        while (*q == ' ' || *q == '\t') q++;
        if (*q == 'S' || *q == 's') { /* Selective dynamics -> next line is mode */
            if (!fgets(line, sizeof(line), fp)) {
                fclose(fp); set_error(path, ln, "unexpected end at coord mode"); return NULL;
            }
            ln++;
        }
        q = line;
        while (*q == ' ' || *q == '\t') q++;
        if (!((*q == 'D' || *q == 'd' || *q == 'F' || *q == 'f') ||
              *q == 'C' || *q == 'c' || *q == 'K' || *q == 'k')) {
            fclose(fp); set_error(path, ln, "malformed POSCAR coordinate mode"); return NULL;
        }
    }
    int is_frac = 1;
    {
        char *q = line;
        while (*q == ' ' || *q == '\t') q++;
        if (*q == 'C' || *q == 'c' || *q == 'K' || *q == 'k') is_frac = 0; /* Cartesian */
        /* D/d/F/f or anything else => fractional (Direct) */
    }

    MolEnvScene *s = new_scene(path);
    if (!s) { fclose(fp); return NULL; }
    s->atoms = calloc(total, sizeof(MolEnvAtom));
    if (!s->atoms) { fclose(fp); set_error(path, 0, "out of memory"); molenv_scene_free(s); return NULL; }
    snprintf(s->title, sizeof(s->title), "%s", title);
    for (int i = 0; i < 3; i++) for (int j = 0; j < 3; j++) s->cell[i][j] = (float)cellv[i][j];
    s->is_crystal = 1;
    s->periodic_dim = 3;

    int ai = 0;
    for (int sp = 0; sp < ncounts; sp++) {
        for (int k = 0; k < counts[sp]; k++) {
            if (!fgets(line, sizeof(line), fp)) {
                fclose(fp); set_error(path, ln, "unexpected end in coordinates");
                molenv_scene_free(s); return NULL;
            }
            ln++;
            char *ctoks[8];
            int nt = split_tokens(line, ctoks, 8);
            if (nt < 3) {
                fclose(fp); set_error(path, ln, "malformed coordinate");
                molenv_scene_free(s); return NULL;
            }
            double px, py, pz;
            if (!parse_finite_double(ctoks[0], &px) ||
                !parse_finite_double(ctoks[1], &py) ||
                !parse_finite_double(ctoks[2], &pz)) {
                fclose(fp); set_error(path, ln, "malformed coordinate");
                molenv_scene_free(s); return NULL;
            }
            double cx, cy, cz;
            if (is_frac) {
                cx = px*cellv[0][0] + py*cellv[1][0] + pz*cellv[2][0];
                cy = px*cellv[0][1] + py*cellv[1][1] + pz*cellv[2][1];
                cz = px*cellv[0][2] + py*cellv[1][2] + pz*cellv[2][2];
            } else {
                // Cartesian: scaled like the cell, by factors that are always positive.
                cx = px * scales[0]; cy = py * scales[1]; cz = pz * scales[2];
            }
            if (!in_float_range(cx) || !in_float_range(cy) || !in_float_range(cz)) {
                fclose(fp); set_error(path, ln, "non-finite atom coordinate in POSCAR");
                molenv_scene_free(s); return NULL;
            }
            MolEnvAtom *a = &s->atoms[ai];
            a->coord[0] = (float)cx; a->coord[1] = (float)cy; a->coord[2] = (float)cz;
            if (sp < nspecies) {
                snprintf(a->label, sizeof(a->label), "%s", species[sp]);
                a->atomic_number = molenv_element_of_label(species[sp]);
            } else {
                snprintf(a->label, sizeof(a->label), "atom_%d", ai + 1);
                a->atomic_number = 0;
            }
            ai++;
        }
    }
    fclose(fp);
    s->natoms = ai;
    return s;
}
