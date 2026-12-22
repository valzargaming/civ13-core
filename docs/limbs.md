# Moving limbs

`core/modules/limbs` lets a mob's arms, legs, trunk and head move apart from each other, in whatever it wears. It needs no new character frames. Civ13 uses the same design for walking, work, vehicles and dances.

## How it draws

The game says what somebody looks like. The core draws that once onto a hidden picture (a render target) and shows it through masks as fifteen pieces. Only the pieces' transforms are animated, on the players' own machines. Hats and hair are drawn with the head, held things with the hand.

The pieces hang on the mob in `vis_contents`, so its steps, slides and other animations carry them along. While they are there, the mob's own `alpha` is 0. The rig puts it back when it goes.

## What the game supplies

Subtype `/datum/core_hooks`:

| Hook | The game returns |
| --- | --- |
| `limb_mask_icon(M)` | The mask icon for M, or null when M has no limbs. The default is null, so nothing runs until a game overrides it |
| `limb_state(M)` | A new `/datum/limb_state` with the body, the clothes, what goes with the head and what each hand holds; null when the limbs can't be drawn now |
| `limb_joints(M)` | Where the joints are. The default suits a 32 by 32 SS13 human |

The mask icon has one four-way state per piece, white where the piece shows: `torso`, `lower`, `lower_wide`, `head`, `r_upper`, `r_fore`, `l_upper`, `l_fore`, `r_thigh`, `r_shin`, `l_thigh`, `l_shin` and `fill` (the trunk behind the near arm, side on). It also has a full tile, `solid`, and a dark oval, `shadow`. The art stays with the game. Civ13 builds its masks from its own limb icons with `tests/sprites/create_dance_masks.py`.

The masks should overlap a little at each joint, or a bent arm shows a gap.

## Using it

```dm
// A step was drawn: 32 pixels north over 4 tenths of a second.
H.limbs_moved("walk", 0, 32, 4)

// One movement: list(time, easing, pose).
var/obj/effect/limb_rig/R = H.limbs()
if (R)
	R.once(list(list(3, "out", limb_pose(ra = 150, re = 10)), list(6, "ease", limb_pose(ra = 150, re = -30))))

// Something that goes on until it is stopped.
/datum/limb_routine/chop/round_for(obj/effect/limb_rig/R)
	return list(list(3, "ease", 0, limb_pose(ra = 150, la = 140)), list(1, "in", 0, limb_pose(ra = 40, la = 40), "hit"))

R.perform(new /datum/limb_routine/chop, 2) // a beat is 2 tenths of a second
R.rest()
```

- `limbs()` returns null for a mob without limbs, so always check it.
- List an arm with a shield on it in the state's `strapped`. Give a dance `wrist = 0.3` so that a raised blade stays off the face.
- Call `limbs_dress()` whenever clothes or held things change.
- The gaits are `walk`, `jog`, `sprint`, `sneak`, `crawl` and `scramble`. The pace of the legs follows the speed of the move.
- Give several people the same routine datum, beat and `start_at` and they move together.
- Easing is `in` (speeds up), `out` (slows down), `line` (even) or `ease`.
- The numbers of a pose are listed at the top of `limb_poses.dm`.
- A game's own rig modes start at 10. Call `start(mode)` first; it ends whatever went on before and returns the run number to compare with `run` after each sleep.

## Limits

- Everything on the rig is `tmp`. A save made in the middle of a movement must store the mob's real `alpha`, which is `limb_rig.kept_alpha`.
- Each moving person costs the players about 16 more pictures with filters. Civ13 has not yet measured frame rates in a large crowd, so a game should move only people somebody can see.
- The smoke test has no client. Walking, jogging, sprinting, a routine, a movement and two kinds of skirt were also watched in Dream Seeker 516.1693 in a small test world with Civ13's icons.
