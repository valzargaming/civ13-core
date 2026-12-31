# Moving limbs

`core/modules/limbs` lets a mob's arms, legs, trunk and head move apart from each other, in whatever it wears. It needs no new character frames. Civ13 uses it for walking, work, vehicles, music, fights and dances.

## How it draws

The game says what somebody looks like. The core draws that once onto a hidden picture (a render target) and shows it through masks as separate pieces. Only the pieces' transforms are animated, on the players' own machines. Hats and hair are drawn with the head, held things with the hand.

The pieces hang on the mob in `vis_contents`, so its steps, slides and other animations carry them along. While they are there, the mob's own `alpha` is 0. The rig puts it back when it goes.

### Pieces cut once

Cutting along the masks is work for the players' machines in every frame. So once an outfit has been worn on moving limbs for 2 seconds, the server draws it into one icon and cuts that along the same masks (`limb_cuts.dm`). Everybody who looks the same shares the result. The rigs change over about 1.5 seconds after it is made, when the players have had time to fetch it, and look the same as before, but for one thing: side on, a pack or a cloak stays on the back when the near arm leaves its place, where the masks leave a gap one pixel wide.

- `rig.cut_up` tells whether a rig shows such pieces. Change what somebody looks like only through `limbs_dress()`; do not draw on the pieces. The pieces are new objects after the change, so look one up in `rig.pieces` each time instead of keeping it.
- Something stays on the masks when it can't be one still icon: a body given as an appearance instead of an icon, or a picture with frames, filters, a turn, a colour matrix or a plane of its own.
- One outfit takes the server about 50 ms, spread over several ticks, and about 5 kB that are not freed before the world ends. After 5000 outfits no more are cut.

## What the game supplies

Subtype `/datum/core_hooks`:

| Hook | The game returns |
| --- | --- |
| `limb_mask_icon(M)` | The mask icon for M, or null when M has no limbs. The default is null, so nothing runs until a game overrides it |
| `limb_state(M)` | A new `/datum/limb_state` with the body, the clothes, what goes with the head and what each hand holds, and in `hanging` what hangs at one spot of the clothes, such as a lantern on the belt; null when the limbs can't be drawn now |
| `limb_joints(M)` | Where the joints are. The default suits a 32 by 32 SS13 human |
| `limb_rig_type(M)` | The kind of rig M gets. Return a subtype of `/obj/effect/limb_rig` to change how it behaves (below) |
| `limb_gaits()` | The ways of moving, by name. Copy the default and add to it |
| `limb_active_quarters()` | Bitmask of cardinal directions (`NORTH`, `SOUTH`, `EAST`, `WEST`) currently viewed directly by any player on a turned map, `LIMB_QUARTERS_NONE` when tracked but all viewers are on diagonal angles, or `0` to keep all viewed quarters active |
| `limb_tracks_watched()` | `TRUE` while an external viewer (such as a browser page) records piece animations through `on_track_played()`, `on_piece_placed()` and `on_piece_looped()` |

The mask icon has one four-way state per piece, white where the piece shows: `torso`, `lower`, `lower_wide`, `head`, `r_upper`, `r_fore`, `l_upper`, `l_fore`, `r_thigh`, `r_shin`, `l_thigh`, `l_shin` and `fill` (the trunk behind the near arm, side on). Keep the hand off the end of `r_upper` and `l_upper`, or a bent arm shows a scrap of it at the elbow. It also has a full tile, `solid`, and a dark oval, `shadow`. The art stays with the game. Civ13 builds its masks from its own limb icons with `tests/sprites/create_dance_masks.py`.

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
- A walk, a jog and a sprint are made of steps (`limb_step_pose()`). A foot stays where it lands: the knee and hip follow from it, and the round is worked out from the ground the body covers. A rig that overrides `gait_pose()` starts with `step_pose(which, angle) ||`, which is null for every other gait. The table in `limb_step_size()` holds each step's length, pace, lean and arm swing.
- Sneaking, hauling, towing, limping, wading and strolling are steps too (`limb_way_steps()`). A game's own gait becomes one with the `limb_steps()` hook: return name = `limb_step_like("walk", list(what is different))`, and pass `step_pose(which, angle)` on to `limb_way_pose()` as its last argument. `crouch` lowers the hips with the feet where they are, and `bad` makes one leg limp. A gait that only swings its legs slides at every speed but one.
- Give several people the same routine datum, beat and `start_at` and they move together.
- Easing is `in` (speeds up), `out` (slows down), `line` (even) or `ease`. For a blow there are `whip`, in which the hips and trunk go first, then the upper arm, the forearm and the held thing, and `follow`, in which they come to rest in that order. Both need a stage of 1 or more.
- `twist` turns the shoulders against the hips. In a pose with two hands on one handle the hands go with the shoulders, so leave it out there.
- For a blow with planted feet, `limb_feet()` and `limb_feet_ahead()` (`limb_moves_fight.dm`) work the legs out from where the feet are. A foot that is 0 ahead in every pose stays put.
- While `watched()` is FALSE a routine keeps its time and sends nothing. Call `limbs_revealed()` when your game shows a mob it had hidden from a player, or its limbs stay put until the next step.
- The numbers of a pose are listed at the top of `limb_poses.dm`.
- From the front and from behind an arm bends out of the picture. Give such a pose `r_ahead` and `r_bend`, the arm and elbow of the same moment side on, and `r_arm` for how far out it is held; `limb_arms_of()` (`limb_moves_fight.dm`) copies them. `limb_arm_seen()` works out how long and at what angle it then shows. A forearm drawn flat with `r_elbow` looks like an elbow bent the wrong way. Acts and work written as list(time, easing, side on, from the front, from behind) get this by themselves (`limb_faced_round()`), with the hands about where they are written. For a pose of your own use `limb_arm_held(P, "r", side, ahead, bend, out)`, which sets an arm for either view, or `limb_arms_rounded()`, which works both arms out from the pose side on. For hands on something of a known width ahead (a wheel, a ladder, a cart to push) call `limb_hands_apart(P, side, r_out, l_out, behind)` first: a hand held up beside the head or the trunk looks like a wave, and from behind the back hides it.
- A foot that is somewhere else at the end of a movement is lifted and set down there, one after the other when both have to go (`feet_stepping()`). A pose with `steady` 2 keeps its feet as they are written.
- `limb_fight_moves()` finishes every blow: what goes `in` becomes a `whip`, what follows it a `follow`, and the shoulders turn after the hand that strikes. Write `twist` yourself for another turn.
- A game's own rig modes start at 10. Call `start(mode)` first; it ends whatever went on before and returns the run number to compare with `run` after each sleep.

## A game's own rig

`limb_rig_type(M)` can name a subtype of `/obj/effect/limb_rig`. These procs are there to be overridden:

| Proc | What it decides |
| --- | --- |
| `take_over()`, `give_back()` | What else happens as the pieces replace the mob's own picture, and as it comes back |
| `can_show()`, `watched()` | Whether the mob can be drawn with limbs now, and whether anyone can see it, asked at each step of a routine |
| `arms_busy()`, `gait_over()`, `turned_away()` | Whether something else moves the arms while the legs walk, and what follows a gait or a turn |
| `breathes()`, `breath_time()`, `breath_ends()` | Whether the mob stands about and is seen to breathe, asked several times a second, how long one breath takes, and what happens once it no longer does |
| `gait_pose(which, angle)` | The pose of a step, for example with one hand kept still around a cup |
| `hides_held()`, `level_hand()` | Whether held things are put away, and which hand keeps its thing upright |
| `held_look(s)`, `held_over(s)`, `held_turn(...)`, `held_pointed(...)` | How a held thing is drawn, turned over, turned in the hand and pointed. A piece that may be turned over left to right needs `turning = ANIMATION_LINEAR_TRANSFORM`, as pieces have from the start, or the client loses it for moments while it turns |
| `held_rests(s)` | Whether a hand holds its thing as at rest. In-hand pictures are drawn to lie over the whole body, which hides nothing more of them, so the piece then lies over all others and not at its place in `limb_order()` |
| `more_joints(...)`, `place_more()` | Pieces of the game's own that move with the hands |
| `pose_depth(P)`, `body_layer()` | How high it is drawn among other things |
| `pose_holder_key(...)` | What else a pose's transforms depend on. Transforms are worked out once for each key, so name everything the overrides above look at. Null keeps nothing |
| `on_cut_state_changed(is_cut)` | Called after switching between cut-up pieces (`TRUE`) and masked render-source pieces (`FALSE`) |
| `on_track_played(...)`, `on_piece_placed(...)`, `on_piece_looped(...)` | Called on the main rig when `limb_tracks_watched()` is `TRUE` |

Use `strike(pose, time, easing, only)` with `only` set to `"upper"` or `"lower"` to move only the arms and trunk or only the legs.

## People at work, in fights and by day

`/obj/effect/limb_rig/person` is a rig that does what people do. Return it, or your own subtype, from `limb_rig_type(M)`.

| Call | What it does |
| --- | --- |
| `act(name, left)` | One movement from start to end: a blow, a wave, a hand on a lever. Walking, the legs go on and only the trunk and arms do it. Whoever sets off in the middle of one walks at once. Set `act_idle` afterwards for one that means nothing, such as a deep breath, and it ends there |
| `take_stance(name, left, time)`, `drop_stance(name)` | A pose kept up for a time, or for as long as `stance_ok()` says |
| `work(kind, target, left)`, `work_ended(number)` | Work in rounds, around a timed action. Give the number `work()` returned back to `work_ended()`. A step ends it too |
| `sit(pose_for)` | Sitting, in the pose a proc gives for each facing |
| `settle_down(name)`, `get_up()` | Resting on the ground, see below |
| `ready()` | Whether the limbs are free for any of these |

The movements are lists of poses, shared by every game and named in these files:

| File | Movements |
| --- | --- |
| `limb_moves_fight.dm` | `slash`, `chop`, `thrust`, `stab`, `jab`, `kick`, `shove`, `shield bash`, `shield up`, `parry`, `hit front`, `hit back` and more. Blows that belong to one kind of weapon: `great cut` (great sword), `rising cut` (sabre, or a blade on a pole), `lunge` (rapier), `cleave` (battle axe), `smash` (war hammer), `bash` (mace, club), `rap` (baton, cane), `flail`, `hook` (halberd), `mow` (scythe), `staff`, `overhand` (a spear in one hand), `spike` (pick), `crack` (whip), `round punch` (knuckles). A name with ` both` uses both hands |
| `limb_moves_shoot.dm` | `level`, `pistol`, `bow drawn`, `sling`, each with a ` shot`, and `bolt`, `cock`, `magazine`, `round` |
| `limb_moves_everyday.dm` | Gestures, and handling things: `throw`, `pick up`, `eat`, `open door`, `pull lever` |
| `limb_moves_furniture.dm` | Drawers, shelves, ovens, `weave`, `spin thread`, `pump handle` |
| `limb_instruments.dm` | An instrument drawn where it is played instead of in one hand: `perform(new /datum/limb_routine/tune("strings", instrument, lie), 2.5)` |
| `limb_moves_floor.dm` | `limb_floor_ways()`: the ways to rest on the ground, with the ways down, up and from one to another |
| `limb_moves_music.dm` | Where an instrument is held and what its strokes are (`limb_music_place()`, `limb_music_poses()`); `play strings`, `play fiddle`, `play pipe`, `play drum` and the like; the dances of `limb_dance_names()` for `perform(new /datum/limb_routine/dance("jig"), beat)`; `limb_sit_pose` for `sit()` |
| `limb_moves_work.dm` | Work: `chop`, `mine`, `dig`, `hammer`, `chisel`, `saw`, `till`, `reap`, `gather`, `grind`, `stir`, `sew`, `treat`, `haul`, `push` and more. Any act above can be work too |
| `limb_ways.dm` | More gaits: `haul`, `tow`, `limp`, `wade`, `swim`, `stroll`, `panic run`. Return `limb_way_sizes()` from `limb_gaits()` to have them |

A game adds movements of its own through the `limb_act_moves(act)` hook, which is asked first. Say what is in a hand with `held_shape(s)`, so that a sword points where it strikes and a pick swings by its handle.

A round of work is written out for each way of facing, with the same number of strokes for all of them, because a turning view shows several sides at once. For two hands on a long handle add `limb_haft(right, left, reach)` to a stroke: it draws the arms longer or shorter so that the hands meet, and the thing longer, as if held nearer the end of its handle. An arm above 180 comes down across the body instead of out to the side.

### Breathing

Whoever stands and does nothing breathes: the chest fills, the shoulders and the arms go up with it, the head a moment later, and the hips, the legs and a skirt stay where they are (`limb_breath.dm`). It is one loop of eight keys that the players' own programs go on with, so a crowd that stands about sends nothing. Everybody has a pace of their own, 3.4 to 4.8 seconds for a breath, and starts somewhere else in it.

A game says who breathes with `breathes()` on its rig, which is `FALSE` for all until then, and calls `M.limbs_breathe()` now and then for whoever stands in somebody's sight. That makes the rig. A rig that comes to rest breathes by itself, so whoever stops walking or has just struck goes on breathing. The mode is `LIMBS_IDLE`, so acts, stances, work and steps begin as if there were no rig, and end the breath. Pass `R.breathing` to `limb_idle_moves()` for the small movements on top of it.

- The rig stays for as long as somebody stands, and the mob's own `alpha` is 0 all that time. Code that takes a picture of a mob, or asks whether it can be seen, has to go by `limbs_own_alpha(M)`.
- Call `limbs_turned()` when the mob turns on the spot, or it turns up to 2 tenths of a second late.
- In the flat view the pieces are drawn one by one without `KEEP_TOGETHER` (`group_pieces()`). Sixty people who breathe there leave 42 pictures a second without a graphics card, 27 with it, and 52 when they stand as one picture each. In a tilted view, where they are drawn directly, breathing costs no more than standing still.

### Resting on the ground

`limb_floor_ways()` names six ways to rest on bare ground: `cross-legged`, `legs out`, `knees up`, `kneeling`, `lounging` and `on the back`. `settle_down(name)` goes down into one with a hand to the ground, or shifts to it from another without standing up, and `get_up()` stands up again. The arms are free meanwhile: acts, stances and work go on over it as in a chair.

The game keeps the name of the way somebody rests, and says when it ends. It calls `settle_down(name)` again when they turn, and `settle_down(name, 0)` when the limbs come back into sight. `rest()` goes back to it, and `leave_floor()` ends it for somebody who jumps up. A walk, a dance or anything else that takes the whole body ends it too, unless a routine says that it goes on there (`on_ground`), as music does; `limb_over_seat(pose, R.seat_pose)` puts its poses over the legs. A rig that isn't `/obj/effect/limb_rig/person` gives the mode it sits in with `floor_mode()`.

The poses are written for a body with 11 pixels of leg and fitted to other legs by its `/datum/limb_joints`. Skirts fold down on the ground (`gather` in a pose), and coat tails are cut off at the ground's edge. From between two quarters, somebody lying down shows as from the nearer one.

### Falling and lying as they fell

`/datum/limb_fall` (`limb_falls.dm`) works out how somebody goes down, once, from plain numbers: which way they faced, the way, force and kind of the blow and the part it hit, which way and how fast they moved, how the ground slopes and what stands around them. `plan()` picks one of ten kinds of fall and rolls the rest, so no two are the same.

```dm
var/datum/limb_fall/F = new
F.facing = limb_facing(H.dir)
F.kind = "shot"
F.blow = 90 // degrees clockwise from north: it drives them east
F.force = 1.5
F.part = "chest"
F.plan()
for (var/list/move in F.moves) // on the rig: list(time, easing, pose)
	R.strike_all(move[3], move[1], move[2])
	sleep(move[1])
```

- The whole body turns by `fall_keys()`, a list of list(transform, time, easing) that ends in `rest_matrix()`. Animate the mob with it beside the limbs.
- After `turn_after` moves the body shows its other side: turn the rig and the mob to `shown`.
- `rest` is the pose it is left in. `written()` makes a short text of it for a save, and `limb_fall_read()` reads that back.
- `lie_as(shown, angle)` before `plan()` is for somebody who lies there already and only goes limp.

`M.limbs_laid(pose, shown, state)` (`limb_lay.dm`) returns a pose as about ten still overlays, made from the outfit's cut pieces, null while those aren't made (ask again a few ticks later), or FALSE when they can't be. They have only the side the body lies on, so they stay together on a turned map. Give the mob an icon that shows nothing and these overlays, then delete the rig. A body that lies like that has no objects, no animation and no loop, and whatever draws the mob's own picture shows the pose. In Civ13's game code a fall takes the server about 4 ms once, 2 ms more than one fall for all, and bodies at rest cost it nothing.

## Turned views

A player whose map is turned sees another side of everybody. `rig.seen_from(degrees, hang_now, direct)` returns the rig for that side, made when it is first asked for. Loop over `rigs()` and give each rig the pose for its own `facing`; `strike_all()` does this for a pose that is the same from every side. `to_picture(hidden)` draws the pieces to a render target, for a game that shows its mobs through one. When `limb_active_quarters()` returns the viewed cardinal bitmask, unviewed quarter rigs pause and unhang automatically, and `rig.sync_viewed_rigs()` pauses them immediately on a quarter change.

A cut-up rig, between-quarter view or still without filters can also render directly inside a player's depth image `vis_contents` via `can_direct()` / `to_direct(TRUE)` (clearing `render_target` and `KEEP_TOGETHER`, setting `VIS_INHERIT_LAYER`, and keeping `body.vis_contents` sorted in `limb_order()` order), falling back automatically to `render_target` mode and calling `limbs_view_changed()` if filters or masks reappear.

A view turned by anything else, say 30 degrees, is put together from the two quarters beside it. `M.limbs_seen_between(degrees, top, who)` returns the render target to show, `M.limbs_between_view(degrees, top, who, direct)` returns the `/obj/effect/limb_between` or `/obj/effect/limb_still` atom itself, and `M.limbs_left_between(who)` releases `who` immediately when returning to a cardinal quarter so views pause and retarget in-place across turns instead of being deleted and recreated. Keep asking at least every two seconds while looking; a view nobody asks for pauses and eventually goes. `top` is the way the player's `client.dir` turns pictures, in degrees, and `who` a text for the player, such as their ckey.

- The pictures come from the four ways the outfit has, so no clothes need new sprites: the outline of a piece comes from the two ways beside the angle, each row taken for an ellipse, and its colours from the nearer one alone, or from the front or back at 45 degrees (`limb_between_cuts.dm`). Never mix the colours of two ways on one piece: each is shaded for itself, and two halves of a leg look like two legs.
- A mob with a rig is drawn as pieces (`/obj/effect/limb_between`). It listens to the rigs of the two quarters (`tell()`), so whatever moves the limbs need not know of it.
- A mob without one is drawn as one picture and what it holds (`/obj/effect/limb_still`). Call `limbs_turned()` when it turns on the spot.
- A game's own pieces and held things show as from the side, moved to where the hand is.

## Limits

- Everything on the rig is `tmp`. A save made in the middle of a movement must store the mob's real `alpha`, which is `limb_rig.kept_alpha`.
- Each moving person costs the players about 16 more pictures, with filters until their outfit is cut. With 40 people dancing, Dream Seeker 516.1693 on software drawing showed 3 frames a second through the masks and 25, the world's own rate, with cut pieces; 80 people came to about 15. A game should still move only people somebody can see.
- One angle of one outfit takes the server 50 to 70 ms, spread over ticks. Two quarter rigs are kept for each angle, which no player is sent.
- The smoke test has no client. Walking, jogging, sprinting, a routine, a movement and two kinds of skirt were also watched in Dream Seeker 516.1693 in a small test world with Civ13's icons.
