// Moving limbs (core/modules/limbs).

// /obj/effect/limb_rig/var/mode: what the rig is doing. A game's own modes start at 10.
#define LIMBS_IDLE 0 // standing, about to be dropped
#define LIMBS_GAIT 1 // walking and the like
#define LIMBS_ONCE 2 // a single movement
#define LIMBS_ROUTINE 3 // a /datum/limb_routine

/// Keys in one round of a looping movement.
#define LIMB_KEYS 8
