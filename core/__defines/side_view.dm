// How the side view draws a thing (core/modules/camera/side_view.dm).
#define SIDE_VIEW_HIDE 0 // left out
#define SIDE_VIEW_FLOOR 1 // a floor: squashed flat into the slab its storey stands on
#define SIDE_VIEW_WALL 2 // solid from floor to ceiling: hides whatever is behind it
#define SIDE_VIEW_STAND 3 // stands on the floor, as its icon is drawn
#define SIDE_VIEW_LADDER 4 // a ladder or hatch, drawn from its floor to the one it leads to
#define SIDE_VIEW_STAIRS 5 // stairs, drawn the same way, climbing the way they face
