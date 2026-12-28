// Shared 2.5D free-view, viewport rotation, and per-screen creature depth defines
// (core/modules/free_view/). Games include this before free_view modules and provide
// game-specific plane numbers through /datum/core_hooks and /datum/map_turn overrides.

#define CORE_HAS_FREE_VIEW_FOUNDATION 1

// ---------------------------------------------------------------------------
// 2.5D projection geometry and layer ordering

/// Pixels from one storey's floor to the next on a tilted screen.
#define TILT_STOREY 64
/// Fraction of a tile's vertical depth kept on a tilted screen (1 looks straight down).
#define TILT_SQUASH 0.625
#define TILT_LAYER 5 // layer of the row in the middle of a tilted screen
#define TILT_ROW 0.01 // layers from one row of tiles to the next
#define TILT_LEVEL 0.0015 // layers from one storey of a tile to the next
#define TILT_PART 0.0003 // layers from one part of a storey to the next
#define TILT_ROW_PARTS (TILT_ROW / TILT_PART)
#define TILT_FOOT 10 // pixels a standing picture is raised so its feet sit on the middle of its tile
#define TILT_DRIFT 20 // rows the player walks before the ordering origin moves to them

/// Ground on a layer below this one mirrors what stands beside it on a tilted screen (mirrors.dm). All other ground lies above it.
#define FREE_VIEW_MIRROR_LAYER 1.96

// Back-to-front ordering within one storey of a tile.
#define TILT_FACE 0
#define TILT_TOP 1
#define TILT_THINGS 2
#define TILT_CREATURES 3

/// Pixels a tilted screen raises the ground per terrain height level, and the max offset up or down.
#define TILT_HILL 12
#define TILT_HILL_MOST 127
/// Deciseconds the view takes to tip between flat and tilted.
#define TIP_TIME 7
/// Straight segments used to tween standing pictures on a turning craft.
#define TILT_SWING_PARTS 6

// 2.5D solid shapes for furniture and structures.
#define TILT_SHAPE_TABLE 1 // flat top on legs
#define TILT_SHAPE_BOX 2 // front, back, sides, and lid
#define TILT_SHAPE_FACE 3 // upright face through the middle of the tile, along neighbours
#define TILT_SHAPE_EDGE 4 // upright face on the side of the tile it faces
#define TILT_SHAPE_SOFA 5 // low front, seat, and deep back
#define TILT_SHAPE_CLIMB 6 // stairs, ramps, ladders, and raised decks
#define TILT_SHAPE_CHAIR 7 // sofa shape sized to its sprite with a thin back
#define TILT_SHAPE_STOOL 8 // sofa shape sized to its sprite with a thick back
#define TILT_SHAPE_PIT 9 // recessed ground with far sides in sight
#define TILT_SHAPE_OWN 10 // custom faces listed by tilt_faces()
#define TILT_SHAPE_DOOR 11 // upright face along a wall when no raised wall draws it
#define TILT_SHAPE_CAR 12 // raised vehicle frame box
#define TILT_SHAPE_LIFT 13 // raised lift platform slab
#define TILT_DOOR 42 // pixels a door is tall
#define TILT_SEAT_UP 9 // pixels from the floor to a seat

// How a turned view draws a thing.
#define FREE_VIEW_LIES 1
#define FREE_VIEW_STANDS 2

// Indices into a picture record list (free_view.shown).
#define FREE_PIC_IMAGE 1
#define FREE_PIC_LOOK 2
#define FREE_PIC_NONE "none"
#define FREE_PIC_DIR 3
#define FREE_PIC_STANDS 4
#define FREE_PIC_RISE 5
#define FREE_PIC_MODEL 6
#define FREE_PIC_AT 7

// Climb record kinds and indices (climb.dm).
#define CLIMB_STEPS "steps"
#define CLIMB_SLOPE "slope"
#define CLIMB_LADDER "ladder"
#define CLIMB_FLOOR "floor"
#define CLIMB_KIND 1
#define CLIMB_FROM 2
#define CLIMB_TO 3
#define CLIMB_WAY 4
#define CLIMB_LAST 5

// ---------------------------------------------------------------------------
// Viewport map rotation defaults (map_turn.dm)

#define MAP_TURN_TILE 32 // pixels per tile
#define MAP_TURN_SPLIT 90 // turns larger than this go through their midpoint
#define MAP_TURN_BLEND 15 // degrees of turn over which pivot shift blends in
#define MAP_TURN_VIEW_MAX 41 // max grown view side in tiles when flat
#define MAP_TURN_VIEW_TILT_MAX 47 // max grown view side in tiles when tilted
#define MAP_TURN_SPARE 3 // spare tiles past the view diagonal
#define MAP_TURN_SWEEP 2 // deciseconds between HUD edge-shift sweeps while grown
#define MAP_TURN_SETTLE 1 // deciseconds given for a grown view to reach the client before turning

// ---------------------------------------------------------------------------
// Per-screen creature depth defaults (creature_depth.dm)

#define CREATURE_DEPTH_STEP 0.0002
#define CREATURE_DEPTH_SUBLAYER 0.004
/// Sub-row depth fraction for step_x/step_y inside a tile.
#define CREATURE_DEPTH_INSIDE 0.2
#define CREATURE_DEPTH_WRAP 64
/// Tiles past the edge of the view covered so a mob walking in already has its depth image.
#define CREATURE_DEPTH_MARGIN 3
/// Mobs whose own layer sits farther than this from a depth band keep their own layer.
#define CREATURE_DEPTH_BAND 0.05
