// Sparse Bubble Atlas definitions (core/modules/sparse_atlas/).
// Virtualizes huge logical maps onto compact physical bubble slots (VIRTUAL mode)
// and tracks active 1:1 interest bubbles for dormant-region culling on fixed maps (OVERLAY mode).

#define CORE_HAS_SPARSE_ATLAS 1

// Operating modes returned by core_hooks().sparse_atlas_mode(z).
#define SPARSE_ATLAS_MODE_DISABLED 0
#define SPARSE_ATLAS_MODE_VIRTUAL 1
#define SPARSE_ATLAS_MODE_OVERLAY 2

// Default geometry parameters (in squares of square_size tiles, or tiles where noted).
#define SPARSE_ATLAS_DEFAULT_SQUARE 32
#define SPARSE_ATLAS_MICRO_SLOT_SQUARES 10
#define SPARSE_ATLAS_MACRO_SLOT_SQUARES 20
#define SPARSE_ATLAS_DEFAULT_SLOT_SQUARES SPARSE_ATLAS_MICRO_SLOT_SQUARES
#define SPARSE_ATLAS_DEFAULT_GUTTER_SQUARES 2
#define SPARSE_ATLAS_DEFAULT_MERGE_GAP 6
#define SPARSE_ATLAS_DEFAULT_PAD_SQUARES 4
#define SPARSE_ATLAS_DEFAULT_MIN_GRID 32
#define SPARSE_ATLAS_DEFAULT_GRID_STEP 256
#define SPARSE_ATLAS_DEFAULT_GRID_RIM 64

// Background solver stride for dormant coarse cells outside active OVERLAY bubbles.
#define SPARSE_ATLAS_DORMANT_STRIDE 8
