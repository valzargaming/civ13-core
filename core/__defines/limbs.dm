// Moving limbs (core/modules/limbs).

#define CORE_HAS_LIMBS 1

// /obj/effect/limb_rig/var/mode: what the rig is doing. A game's own modes start at 10.
#define LIMBS_IDLE 0 // standing: breathing (limb_breath.dm), or about to be dropped
#define LIMBS_GAIT 1 // walking and the like
#define LIMBS_ONCE 2 // a single movement
#define LIMBS_ROUTINE 3 // a /datum/limb_routine
#define LIMBS_WORKING 4 // timed work, in rounds (/obj/effect/limb_rig/person)
#define LIMBS_SITTING 5 // sitting (/obj/effect/limb_rig/person)

// What /obj/effect/limb_rig/person/held_shape() says of the thing in a hand.
#define LIMB_HELD_GUN 1 // it has a barrel and a stock
#define LIMB_HELD_HAFT 2 // its head sits across its handle: an axe, a pick, a hammer
#define LIMB_HELD_BOW 4 // it is drawn upright, whole from the front only
#define LIMB_HELD_EDGE 8 // one side of it cuts, so the wrist turns that side into the stroke
#define LIMB_HELD_LONG 16 // a long gun, seen nearly end on when it points at the viewer

/// Keys in one round of a looping movement.
#define LIMB_KEYS 8

/// Returned by core_hooks().limb_active_quarters() when active quarters are tracked and no player currently views any cardinal quarter directly (for example, all viewers are on diagonal between-quarter angles).
#define LIMB_QUARTERS_NONE 16
