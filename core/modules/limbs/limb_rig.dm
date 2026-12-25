// Moving limbs: arms, legs, trunk and head that move apart from each other, for any body in any clothes.
//
// Somebody is drawn once, dressed as they are, onto a hidden picture (a render target) and shown through
// masks as separate pieces. Only the pieces' transforms are animated, so clothes, hair and held things
// move without one new icon frame. Hats and hair go with the head, held things with the hand.
// An outfit that is worn for a while gets its pieces cut once, for good (limb_cuts.dm).
//
// The pieces hang on the mob (vis_contents), so steps, slides and the game's own animations of the mob
// carry them along. Meanwhile the mob's own picture is see-through (alpha 0).
//
// The game answers three hooks (limb_poses.dm): limb_mask_icon(), limb_joints() and limb_state(). Until it does,
// limbs() returns null and nothing here runs. A game that does more with limbs returns its own subtype of the rig
// from limb_rig_type(). See docs/limbs.md.
//
// Players whose map is turned see somebody through rigs of their own (limb_views.dm), so what moves the limbs
// loops over rigs() and picks each pose for that rig's own facing.

/// Most degrees a piece turns in one straight tween. Longer turns are split so that joints stay together.
#define LIMB_TWEEN_DEGREES 30
/// How many poses and moves are kept before starting afresh.
#define LIMB_KEPT_MOST 3000
/// How full a tick, in percent, may be before a routine waits for the next, and how many ticks it waits at most.
#define LIMB_BUSY 60
#define LIMB_LATE_TICKS 4
/// How far, in pixels, a piece may stray from its true path to be sent as one movement instead of several.
#define LIMB_STRAY 0.7

/mob
	/// The pieces this mob is drawn with while its limbs move, or null.
	var/tmp/obj/effect/limb_rig/limb_rig = null // owned

/// What somebody looks like now, from core_hooks().limb_state(). Overlay lists hold images or appearances.
/datum/limb_state
	/// The naked body's icon, or an appearance for a body that is more than an icon.
	var/body = null
	/// Overlays drawn into the hidden picture: clothes, belts, wounds.
	var/list/worn = null
	/// Overlays that go with the head: hair, hats, masks.
	var/list/head = null
	/// Images of what each hand holds. The first one decides where it is taken hold of.
	var/list/r_held = null
	var/list/l_held = null
	/// The arms ("r", "l") with a shield strapped to them: it goes with the forearm by its middle and never turns.
	var/list/strapped = null
	/// Those images of worn that may be a skirt, a robe or a long coat. The core reads the hem from their pixels.
	var/list/skirts = null
	/// Those images of worn that hang at one spot, such as a lantern on the belt. Side on, the trunk behind the near arm is filled in with the clothes beside it, without these.
	var/list/hanging = null
	/// Filters for the whole figure, such as the line of the water somebody stands in, or null.
	var/filters = null

/// One moving piece of a body.
/obj/effect/limb_piece
	density = FALSE
	vis_flags = VIS_INHERIT_ID | VIS_INHERIT_PLANE
	appearance_flags = KEEP_TOGETHER | PIXEL_SCALE
	/// Which joint moves it: a key of what pose_matrices() returns.
	var/tmp/joint = null
	/// Its state in the mask icon, or null for a piece with pictures of its own.
	var/tmp/mask = null

/// The hidden picture the pieces are cut from.
/obj/effect/limb_source
	density = FALSE
	mouse_opacity = 0
	// Without KEEP_TOGETHER the clothes, which carry layers of their own, are drawn beside the picture instead of into it.
	appearance_flags = KEEP_TOGETHER | RESET_ALPHA | RESET_COLOR | RESET_TRANSFORM
	vis_flags = VIS_INHERIT_PLANE

/// Holds every piece, so that a flip, a spin or a hop moves them all at once.
/obj/effect/limb_body
	density = FALSE
	vis_flags = VIS_INHERIT_ID | VIS_INHERIT_PLANE

/// The spot of shade under somebody who is off the ground.
/obj/effect/limb_shadow
	icon_state = "shadow"
	density = FALSE
	mouse_opacity = 0
	alpha = 0
	color = "#000000"
	vis_flags = VIS_INHERIT_PLANE

/obj/effect/limb_rig
	density = FALSE
	vis_flags = VIS_INHERIT_ID | VIS_INHERIT_PLANE
	appearance_flags = KEEP_TOGETHER | RESET_ALPHA | PIXEL_SCALE
	var/tmp/mob/owner = null // holder
	var/tmp/datum/limb_joints/joints = null
	/// The game's masks: one state per piece.
	var/tmp/mask_icon = null
	var/tmp/obj/effect/limb_source/source = null // owned
	/// A second picture without the skirt, for the forearms of somebody whose skirt covers their hands.
	var/tmp/obj/effect/limb_source/bare_source = null // owned
	/// A third without what hangs on the clothes, for the gap under the near arm. Only there when something does.
	var/tmp/obj/effect/limb_source/plain_source = null // owned
	var/tmp/obj/effect/limb_body/body = null // owned
	var/tmp/obj/effect/limb_shadow/shadow = null // owned
	/// Piece name = /obj/effect/limb_piece
	var/tmp/list/pieces = null
	var/tmp/facing = SOUTH
	var/tmp/base_layer = MOB_LAYER
	/// The last pose sent to the players. The list may be shared: nobody may change it.
	var/tmp/list/pose = null
	/// Piece name = the transform it was last sent to, null for one on a loop and 0 for one that is out of use.
	var/tmp/list/struck = null
	/// First row from the top under the hem of a skirt or long coat, or 0 for trousers; wide when it covers the hands.
	var/tmp/hem = 0
	var/tmp/wide = FALSE
	/// The mob's own alpha, given back when the rig goes.
	var/tmp/kept_alpha = 255
	/// Set while nobody can see a routine: the pieces stay where they are, and face_due is the way they should face by now.
	var/tmp/unseen = FALSE
	var/tmp/face_due = null
	/// What the rig is doing: a LIMBS_ define or one of the game's own.
	var/tmp/mode = LIMBS_IDLE
	/// Raised whenever something new starts, which ends the loop of what went on before.
	var/tmp/run = 0
	/// How far a held thing turns with the forearm, 0 to 1. Less than 0 leaves it with the trunk, as a wheel in front of a driver.
	var/tmp/grip = 1
	/// How far it turns back as an arm is raised to the side, seen from the front or back; null to go by grip there too.
	var/tmp/wrist = null
	/// "r" and "l" = list(x, y) of where a held thing is taken hold of, for the way the body faces; none for an empty hand.
	var/tmp/list/holds = null
	var/tmp/list/held_images = null
	var/tmp/list/strapped = null
	/// The routine going on, its beat in tenths of a second, when its round began, how many beats that has and how many are done.
	var/tmp/datum/limb_routine/routine = null
	var/tmp/beat = 4
	var/tmp/round_start = 0
	var/tmp/round_beats = 0
	var/tmp/rounds = 0
	/// The steps of the round going on, for the side this rig shows, and which of them it is at.
	var/tmp/list/steps = null
	var/tmp/step_now = 0
	/// The move going on, as list(from, to, time, easing, when it began), or null.
	var/tmp/list/move_now = null
	/// Tenths of a second the rig stays after the limbs come to rest, in case they move again.
	var/tmp/linger = 6

/// Returns this mob's rig, made now if need be, or null when the game has no limbs for it.
/mob/proc/limbs()
	if (limb_rig)
		return limb_rig
	if (gc_destroyed)
		return null
	var/datum/core_hooks/hooks = core_hooks()
	if (!hooks.limb_mask_icon(src) || !hooks.limb_joints(src))
		return null
	var/datum/limb_state/state = hooks.limb_state(src)
	if (!state)
		return null
	var/rig_type = hooks.limb_rig_type(src)
	return new rig_type(null, src, state)

/// Brings the limbs of somebody who comes into a player's sight to where their routine has got to. The game calls it when it shows a hidden mob.
/mob/proc/limbs_revealed()
	if (!limb_rig)
		return
	for (var/obj/effect/limb_rig/R in limb_rig.rigs())
		if (R.unseen)
			R.catch_up()

/// Draws the limbs again from what this mob wears and holds now. The game calls it when that changes.
/mob/proc/limbs_dress()
	limb_views_after = 0
	for (var/obj/effect/limb_still/S in limb_stills?.Copy())
		S.look_again()
	if (!limb_rig)
		return
	var/datum/limb_state/state = core_hooks().limb_state(src)
	if (state)
		limb_rig.dress(state)
	else
		qdel(limb_rig)

/// state is how M looks, read now when left out. turned makes the rig for players whose map is turned by so many degrees (seen_from).
/obj/effect/limb_rig/New(loc, mob/M, datum/limb_state/state = null, turned = 0)
	..(null)
	var/datum/core_hooks/hooks = core_hooks()
	owner = M
	by = turned
	name = M.name
	joints = hooks.limb_joints(M)
	mask_icon = hooks.limb_mask_icon(M)
	facing = turn(limb_facing(M.dir), by)
	base_layer = body_layer()
	layer = base_layer
	pose = list()
	struck = list()
	pieces = list()
	source = new(null)
	source.render_target = "*limbs-\ref[src]"
	bare_source = new(null)
	bare_source.render_target = "*limbs-bare-\ref[src]"
	body = new(null)
	shadow = new(null)
	shadow.icon = mask_icon
	shadow.layer = base_layer - 0.001
	vis_contents += list(shadow, body)
	for (var/part in list("fill", "torso", "l_skirt", "r_skirt", "head", "gear", "r_upper", "r_fore", "r_held", "l_upper", "l_fore", "l_held", "r_thigh", "r_shin", "l_thigh", "l_shin"))
		var/obj/effect/limb_piece/P = new(null)
		P.joint = part == "gear" ? "head" : part
		if (part != "gear" && part != "r_held" && part != "l_held")
			P.mask = part == "l_skirt" || part == "r_skirt" ? "lower" : part
			P.render_source = source.render_target
		pieces[part] = P
		body.vis_contents += P
	M.vis_contents += list(source, bare_source, src)
	if (by)
		return // seen_from() does the rest
	dress(state || hooks.limb_state(M))
	face(facing)
	take_over()

/// The rig is ready: hides the mob's own picture behind it.
/obj/effect/limb_rig/proc/take_over()
	owner.limb_rig = src
	owner.limbs_drop_stills()
	kept_alpha = owner.alpha
	owner.alpha = 0
	RegisterSignal(owner, COMSIG_QDELETING, PROC_REF(on_owner_gone))

/// The rig goes: gives the mob its own picture back.
/obj/effect/limb_rig/proc/give_back()
	UnregisterSignal(owner, COMSIG_QDELETING)
	owner.limb_rig = null
	owner.alpha = kept_alpha

/obj/effect/limb_rig/proc/on_owner_gone(datum/D)
	SIGNAL_HANDLER
	qdel(src)

/obj/effect/limb_rig/Destroy(force = FALSE)
	run++
	end_routine()
	for (var/obj/effect/limb_rig/V in views?.Copy())
		qdel(V)
	views = null
	for (var/obj/effect/limb_between/V in betweens?.Copy())
		qdel(V)
	betweens = null
	if (owner)
		owner.vis_contents -= hidden_pictures() + src
		if (owner.limb_rig == src)
			give_back()
		owner = null
	vis_contents.Cut()
	body.vis_contents.Cut()
	for (var/part in pieces)
		qdel(pieces[part])
	pieces = null
	held_images = null
	outfit = null
	qdel(body)
	qdel(shadow)
	qdel(source)
	qdel(bare_source)
	qdel(plain_source)
	body = null
	shadow = null
	source = null
	bare_source = null
	plain_source = null
	return ..()

// ---- What a game's own rig may answer ----

/// The layer the body is drawn on.
/obj/effect/limb_rig/proc/body_layer()
	return owner.layer

/// FALSE while nobody can see the limbs. Asked before each step of a routine, which then keeps its time and is not sent.
/obj/effect/limb_rig/proc/watched()
	return TRUE

/// FALSE once the owner can't be drawn with moving limbs any more, which ends a walk at once.
/obj/effect/limb_rig/proc/can_show()
	return TRUE

/// TRUE while the arms do something of their own over a walk, which then moves only the legs.
/obj/effect/limb_rig/proc/arms_busy()
	return FALSE

/// The walk ended: the last step is done and no other came.
/obj/effect/limb_rig/proc/gait_over()
	rest(2)

/// The walker turned another way.
/obj/effect/limb_rig/proc/turned_away()
	return

/// TRUE when held things are out of sight, FALSE when they show, null to leave them as they are.
/obj/effect/limb_rig/proc/hides_held()
	return routine && routine.hands_free ? TRUE : FALSE

/// The hand ("r" or "l") whose thing stays upright however the arm moves, such as a drink, or null.
/obj/effect/limb_rig/proc/level_hand()
	return null

/// The facing whose picture is drawn in a hand. In-hand pictures are cut away where a standing body hides them, so a game may show another.
/obj/effect/limb_rig/proc/held_look(s)
	return facing

/// TRUE when the picture in a hand is turned over left to right.
/obj/effect/limb_rig/proc/held_over(s)
	return FALSE

/// The degrees clockwise a held thing is turned. fore is how far the forearm is, and sign is 1 when clockwise raises that arm.
/obj/effect/limb_rig/proc/held_turn(s, list/P, fore, sign)
	var/side = facing & (EAST | WEST)
	if (s == level_hand())
		return P["tip"] * (side ? ((facing == WEST) ? 1 : -1) : -sign)
	if (!side && !isnull(wrist))
		return -wrist * sign * max(0, sign * fore)
	return fore * grip

/// The transform of a held thing whose pose points it (r_aim, l_aim). hold is where it is taken hold of, at where that goes and turn what held_turn() said.
/obj/effect/limb_rig/proc/held_pointed(s, list/hold, list/at, turn, amount, angle, sign)
	return limb_joint_matrix(hold[1], hold[2], at, turn)

/// Adds the transforms of a game's own pieces to out. fists has "r" and "l" = list(x, y) of the middle of each hand.
/obj/effect/limb_rig/proc/more_joints(list/out, list/fists)
	return

/// Draws a game's own pieces again, after a turn or when what is held changed.
/obj/effect/limb_rig/proc/place_more()
	return

/// How many pixels nearer the viewer than its tile a pose stands, for the order somebody is drawn in among others.
/obj/effect/limb_rig/proc/pose_depth(list/P)
	return -P["y"]

/// The pose of a gait at an angle of its round, for the way this rig faces.
/obj/effect/limb_rig/proc/gait_pose(which, angle)
	return limb_gait_pose(which, angle, facing)

/// Returns a text for all that shapes this body's poses besides the pose itself, or null when they can't be shared.
/// A game's rig adds whatever its own answers above go by. P and other are the poses it is for.
/obj/effect/limb_rig/proc/pose_holder_key(list/P, list/other)
	if (!owner)
		return null
	. = "[joints.type] [facing] [mode] [grip] [wrist] [hem ? (hem > joints.long_hem ? "long" : "short") : null][wide] "
	for (var/s in list("r", "l"))
		var/list/hold = holds[s]
		if (hold)
			. += "[s][hold[1]],[hold[2]] [(s in strapped) ? 1 : 0] [held_over(s)] "
	var/level = level_hand()
	if (level)
		. += "level[level] "

// ---- Looks ----

/// Draws the hidden picture and the head and hand pieces from how the mob looks, for every side it is seen from or only for the rig of one.
/obj/effect/limb_rig/proc/dress(datum/limb_state/state, obj/effect/limb_rig/one = null)
	if (!owner || !source || !state)
		return
	if (!one && base_layer != body_layer())
		face_all(facing, FALSE)
	var/new_hem = joints.hem_of(state.skirts)
	var/list/over_hands = joints.over_hands(state.skirts)
	for (var/obj/effect/limb_rig/R in one ? list(one) : rigs())
		R.filters = state.filters
		R.put_on(state, over_hands, new_hem)

/// Draws this rig's pictures. Those in over_hands cover the hands.
/obj/effect/limb_rig/proc/put_on(datum/limb_state/state, list/over_hands, new_hem)
	var/new_wide = length(over_hands) > 0
	var/other = new_hem != hem || new_wide != wide
	hem = new_hem
	wide = new_wide
	var/datum/limb_outfit/O = outfit_of(state, over_hands)
	var/obj/effect/limb_piece/P
	if (!O || !O.is_ready())
		draw_source(state, over_hands)
	if (!O || !O.is_ready() || !O.headgear)
		P = pieces["gear"]
		P.overlays = state.head
	P = pieces["r_held"]
	P.overlays = state.r_held
	P = pieces["l_held"]
	P.overlays = state.l_held
	held_images = list("r" = length(state.r_held) ? state.r_held[1] : null, "l" = length(state.l_held) ? state.l_held[1] : null)
	strapped = state.strapped
	note_holds()
	wear(O)
	if (other)
		cut()
		if (hem)
			var/list/at = pose_matrices(pose)
			for (var/part in list("r_skirt", "l_skirt"))
				place_piece(pieces[part], part, at[part])
	tell("dress")

/// Draws the hidden pictures the masks cut from.
/obj/effect/limb_rig/proc/draw_source(datum/limb_state/state, list/over_hands)
	if (isicon(state.body) || istext(state.body) || isfile(state.body))
		source.icon = state.body
	else
		source.appearance = state.body
		source.appearance_flags = initial(source.appearance_flags)
		source.vis_flags = initial(source.vis_flags)
		source.render_target = "*limbs-\ref[src]"
		source.dir = turn(facing, -by)
	source.overlays = state.worn
	bare_source.icon = wide ? source.icon : null
	bare_source.overlays = wide ? state.worn - over_hands : null
	if (!length(state.hanging))
		if (plain_source)
			owner.vis_contents -= plain_source
			qdel(plain_source)
			plain_source = null
	else
		if (!plain_source)
			plain_source = new(null)
			plain_source.render_target = "*limbs-plain-\ref[src]"
			if (hung)
				owner.vis_contents += plain_source
		plain_source.icon = source.icon
		plain_source.overlays = state.worn - state.hanging
		plain_source.dir = source.dir
	var/obj/effect/limb_piece/fill = pieces["fill"]
	if (!cut_up)
		fill.render_source = plain_source ? plain_source.render_target : source.render_target

/// Returns the pictures the pieces are cut from, which nobody sees by themselves.
/obj/effect/limb_rig/proc/hidden_pictures()
	return plain_source ? list(source, bare_source, plain_source) : list(source, bare_source)

/// Notes afresh what is in the hands, for every side the body is seen from.
/obj/effect/limb_rig/proc/find_holds()
	for (var/obj/effect/limb_rig/R in rigs())
		R.note_holds()

/// Notes where each held thing is taken hold of, for the way the body faces, and hides what a movement needs the hands free of.
/obj/effect/limb_rig/proc/note_holds()
	holds = list()
	if (!owner)
		return
	var/away = hides_held()
	for (var/s in list("r", "l"))
		var/obj/effect/limb_piece/held = pieces["[s]_held"]
		if (!isnull(away))
			held.alpha = away ? 0 : 255
		var/look = held_look(s)
		held.dir = turn(look, -by)
		var/image/I = held_images ? held_images[s] : null
		if (!istype(I))
			continue
		var/list/hold = (s in strapped) ? limb_picture_middle(I, look, joints.icon_size) : limb_picture_hold(I, look, joints.hand_x(s, look), joints.fist_y, joints.icon_size)
		if (!hold)
			continue
		holds[s] = held_over(s) ? list(-hold[1], hold[2]) : hold
		if (struck["[s]_held"] == 0)
			// Just taken up: into the hand, wherever the arm is.
			var/list/at = pose_matrices(pose)
			place_piece(held, "[s]_held", at["[s]_held"])
	place_more()
	tell("held")

/// Finds the holds again as something begins or ends that turns held pictures over, for every side the body is seen from.
/obj/effect/limb_rig/proc/held_again()
	for (var/obj/effect/limb_rig/R in rigs())
		R.held_turned()

/// Finds the holds again, and puts what is held in the hands at once if its picture was turned over or back.
/obj/effect/limb_rig/proc/held_turned()
	var/obj/effect/limb_piece/R = pieces["r_held"]
	var/obj/effect/limb_piece/L = pieces["l_held"]
	var/was = "[R.dir][L.dir]"
	note_holds()
	if (was == "[R.dir][L.dir]")
		return
	var/list/at = pose_matrices(pose)
	for (var/s in list("r", "l"))
		place_piece(pieces["[s]_held"], "[s]_held", at["[s]_held"])

/// Masks, piece, facing and the skirt = the filters that cut a piece out, worked out once each.
var/global/list/limb_cuts_kept = null

/// Returns the filters that cut a piece out of the hidden picture.
/obj/effect/limb_rig/proc/cuts_for(part, mask)
	LAZYINITLIST(limb_cuts_kept)
	var/key = "\ref[mask_icon] [joints.type] [part] [facing] [hem] [wide]"
	if (limb_cuts_kept[key])
		return limb_cuts_kept[key]
	var/skirt = part == "r_skirt" || part == "l_skirt"
	var/size = joints.icon_size
	var/list/cuts = list(filter(type = "alpha", icon = icon(mask_icon, skirt && wide ? "lower_wide" : mask, facing), x = fill_shift(part)))
	// Legs show under the hem, the skirt over it.
	if (skirt)
		cuts += filter(type = "alpha", icon = icon(mask_icon, "solid", SOUTH), y = size - hem)
	else if (hem && (part == "r_thigh" || part == "l_thigh" || part == "r_shin" || part == "l_shin"))
		cuts += filter(type = "alpha", icon = icon(mask_icon, "solid", SOUTH), y = -hem)
	else if (part == "torso" && wide)
		// The skirt pieces have everything from the hands down.
		cuts += filter(type = "alpha", icon = icon(mask_icon, "solid", SOUTH), y = size - joints.wide_row)
	limb_cuts_kept[key] = cuts
	return cuts

// Side on, the near arm's gap in the trunk is filled from the clothes just in front of it.
/// Returns how many pixels to the right the picture of a piece is taken from.
/obj/effect/limb_rig/proc/fill_shift(part)
	if (part != "fill" || !(facing & (EAST | WEST)))
		return 0
	return facing == EAST ? joints.fill_shift : -joints.fill_shift

/// Sets every piece's masks for the way the body faces.
/obj/effect/limb_rig/proc/cut()
	if (cut_up)
		return // the pieces have pictures of their own (limb_cuts.dm)
	for (var/part in pieces)
		var/obj/effect/limb_piece/P = pieces[part]
		if (!P.mask)
			continue
		if (part == "r_skirt" || part == "l_skirt")
			P.render_source = hem ? source.render_target : null
			P.filters = hem ? cuts_for(part, P.mask) : null
			continue
		if (part == "r_fore" || part == "l_fore")
			P.render_source = wide ? bare_source.render_target : source.render_target
		P.pixel_w = -fill_shift(part)
		P.filters = cuts_for(part, P.mask)

/// Turns the body, for every side it is seen from, and with settled puts the limbs at the last pose as it looks now.
/obj/effect/limb_rig/proc/face_all(new_dir, settled = TRUE)
	for (var/obj/effect/limb_rig/R in rigs())
		if (settled || new_dir != facing)
			R.face_due = null
		R.face(turn(new_dir, R.by))
		if (settled)
			R.settle()

/// Returns the pieces of a body that faces new_dir, the farthest first.
/proc/limb_order(new_dir)
	switch (new_dir)
		if (NORTH)
			return list("r_held", "l_held", "r_fore", "l_fore", "r_upper", "l_upper", "r_thigh", "l_thigh", "r_shin", "l_shin", "fill", "torso", "l_skirt", "r_skirt", "head", "gear")
		if (EAST)
			return list("l_thigh", "l_shin", "l_held", "l_upper", "l_fore", "r_thigh", "r_shin", "fill", "torso", "l_skirt", "r_skirt", "head", "gear", "r_upper", "r_fore", "r_held")
		if (WEST)
			return list("r_thigh", "r_shin", "r_held", "r_upper", "r_fore", "l_thigh", "l_shin", "fill", "torso", "r_skirt", "l_skirt", "head", "gear", "l_upper", "l_fore", "l_held")
	return list("r_thigh", "l_thigh", "r_shin", "l_shin", "fill", "torso", "l_skirt", "r_skirt", "head", "gear", "r_upper", "l_upper", "r_fore", "l_fore", "r_held", "l_held")

/// Turns the body on this side only: picks the masks, the pictures and which pieces lie in front.
/obj/effect/limb_rig/proc/face(new_dir)
	if (new_dir == face_due)
		face_due = null
	facing = new_dir
	base_layer = body_layer()
	layer = base_layer
	shadow.layer = base_layer - 0.001
	// The client turns these with the map.
	var/drawn = turn(new_dir, -by)
	source.dir = drawn
	bare_source.dir = drawn
	if (plain_source)
		plain_source.dir = drawn
	note_holds()
	for (var/part in pieces)
		var/obj/effect/limb_piece/P = pieces[part]
		if (part != "r_held" && part != "l_held") // note_holds() turned those
			P.dir = drawn
	var/list/order = limb_order(new_dir)
	for (var/i = 1 to order.len)
		var/obj/effect/limb_piece/P = pieces[order[i]]
		P.layer = base_layer + i * 0.0001
		// Side on, the far arm and leg are copies of the near ones, a little darker, and so is the far half of a skirt.
		P.color = (new_dir & (EAST | WEST)) && i <= 5 && P.mask ? "#c4c4c4" : null
		if (order[i] == (new_dir == EAST ? "l_skirt" : (new_dir == WEST ? "r_skirt" : null)))
			P.color = "#dcdcdc"
	cut()
	place_more()
	tell("face")

// ---- Poses ----

/// Who and pose = joint name = transform.
var/global/list/limb_poses_kept = null
/// Who, pose, next pose and easing = joint name = list of list(transform, share of the time), one for a piece that goes straight there.
var/global/list/limb_moves_kept = null

// Working out a move costs far more than showing it, and a crowd makes the same few
// moves again and again, so poses and moves are kept and shared by everybody.
/// Returns the poses worked out so far, starting afresh when there are very many.
/proc/limb_kept_poses()
	LAZYINITLIST(limb_poses_kept)
	if (limb_poses_kept.len > LIMB_KEPT_MOST)
		limb_poses_kept.Cut()
	return limb_poses_kept

/// Returns the moves worked out so far, starting afresh when there are very many.
/proc/limb_kept_moves()
	LAZYINITLIST(limb_moves_kept)
	if (limb_moves_kept.len > LIMB_KEPT_MOST)
		limb_moves_kept.Cut()
	return limb_moves_kept

/// Returns joint name = transform for a pose, for the way the body faces. The list is shared: nobody may change it.
/obj/effect/limb_rig/proc/pose_matrices(list/P)
	var/key = pose_holder_key(P)
	if (!key)
		return work_out_pose(P)
	key += limb_pose_key(P)
	var/list/kept = limb_kept_poses()
	return kept[key] || (kept[key] = work_out_pose(P))

/// Works out joint name = transform for a pose.
/obj/effect/limb_rig/proc/work_out_pose(list/P)
	var/datum/limb_joints/J = joints
	var/side = facing & (EAST | WEST)
	var/mirror = (facing == NORTH || facing == WEST) ? -1 : 1
	var/mid = side ? 0 : J.middle
	// Clockwise raises the limb on the left of the screen, and a limb pointing west.
	var/list/sign = side ? list("r" = -mirror, "l" = -mirror) : list("r" = mirror, "l" = -mirror)
	var/list/out = list()
	var/sway = P["hip"]
	var/sway_turn = arcsin(max(-0.9, min(0.9, sway / (J.hip_y - J.foot_y))))
	var/list/legs = list()
	var/low = 1000
	for (var/s in list("r", "l"))
		var/hip_x = side ? -J.hip_back * mirror : mid + (s == "r" ? -J.hip_out : J.hip_out) * mirror
		var/thigh = sign[s] * P["[s]_leg"] + sway_turn
		var/shin = thigh + sign[s] * P["[s]_knee"]
		var/length = 1 - P["[s]_short"] / (J.hip_y - J.foot_y)
		if (P["steady"] == 1)
			length *= min(1.12, 1 / max(0.8, cos(thigh)))
		var/thigh_length = side ? length : length + P["[s]_lift"] / (J.knee_y - J.hip_y)
		var/list/knee = limb_turned(0, (J.knee_y - J.hip_y) * thigh_length, thigh)
		knee[1] += hip_x + sway
		knee[2] += J.hip_y
		var/list/foot = limb_turned(0, (J.foot_y - J.knee_y) * length, shin)
		low = min(low, knee[2] + foot[2])
		legs[s] = list(hip_x, thigh, shin, knee, list(knee[1] + foot[1], knee[2] + foot[2]), length, max(0.2, thigh_length))
	var/drop = P["steady"] ? 0 : (J.foot_y - low) * (1 - P["float"])
	// Every end of the body, to find what touches the ground in a spin.
	var/list/ends = list()
	for (var/s in legs)
		var/list/L = legs[s]
		var/list/knee = L[4]
		ends += list(list(L[5][1], L[5][2] + drop), list(knee[1], knee[2] + drop))
		out["[s]_thigh"] = limb_joint_matrix(L[1], J.hip_y, list(L[1] + sway, J.hip_y + drop), L[2], 1, L[7])
		out["[s]_shin"] = limb_joint_matrix(L[1], J.knee_y, list(knee[1], knee[2] + drop), L[3], P["[s]_lift"] && !side ? max(1, L[6]) : 1, L[6]) // a boot lifted at the viewer is nearer
	var/list/waist = list(mid + sway, J.waist_y + drop)
	var/lean = P["lean"]
	out["torso"] = limb_joint_matrix(mid, J.waist_y, waist, lean)
	out["fill"] = out["torso"]
	// A skirt is drawn twice, one over each leg: the waist stays put and the hem goes the way that leg does, so a stride spreads it.
	for (var/s in legs)
		var/list/L = legs[s]
		var/hang = tan(lean * 0.3 + P["swish"])
		if (hem)
			var/list/knee = L[4]
			var/list/foot = L[5]
			var/slope = (L[1] + sway - knee[1]) / max(2, J.hip_y - knee[2])
			if (hem > J.long_hem)
				// Down to the ankles it hangs from the knee and is pushed by the foot.
				slope = (slope + (L[1] + sway - foot[1]) / max(4, J.hip_y - foot[2])) / 2
			hang += max(-0.8, min(0.8, slope)) * (wide ? 0.3 : 0.9)
		var/matrix/M = matrix()
		M.Translate(-mid, -J.waist_y)
		M.Scale(1 + P["flare"] * 0.35, 1)
		M.Multiply(matrix(1, hang, 0, 0, 1, 0))
		M.Translate(waist[1], waist[2])
		out["[s]_skirt"] = M
	var/list/neck = limb_turned(0, J.neck_y - J.waist_y, lean)
	var/list/crown = limb_turned(0, J.crown_y - J.neck_y, lean + P["head"])
	ends += list(list(neck[1] + waist[1] + crown[1], neck[2] + waist[2] + crown[2]))
	out["head"] = limb_joint_matrix(mid, J.neck_y, list(neck[1] + waist[1], neck[2] + waist[2] - P["nod"]), lean + P["head"])
	var/list/fists = list()
	for (var/s in list("r", "l"))
		var/shoulder_x = side ? -J.shoulder_back * mirror : mid + (s == "r" ? -J.shoulder_out : J.shoulder_out) * mirror
		var/elbow_x = J.hand_x(s, facing)
		var/length = 1 - P["[s]_ashort"] / (J.shoulder_y - J.hand_y)
		var/upper = lean + sign[s] * P["[s]_arm"]
		var/fore = upper + sign[s] * P["[s]_elbow"]
		var/list/shoulder = limb_turned(shoulder_x - mid, J.shoulder_y - J.waist_y, lean)
		shoulder[1] += waist[1]
		shoulder[2] += waist[2]
		out["[s]_upper"] = limb_joint_matrix(shoulder_x, J.shoulder_y, shoulder, upper, 1, length)
		var/list/elbow = limb_turned(elbow_x - shoulder_x, (J.elbow_y - J.shoulder_y) * length, upper)
		elbow[1] += shoulder[1]
		elbow[2] += shoulder[2]
		out["[s]_fore"] = limb_joint_matrix(elbow_x, J.elbow_y, elbow, fore, 1, length)
		var/list/hand = limb_turned(0, (J.hand_y - J.elbow_y) * length, fore)
		hand[1] += elbow[1]
		hand[2] += elbow[2]
		var/list/fist = limb_turned(0, (J.fist_y - J.elbow_y) * length, fore)
		fist[1] += elbow[1]
		fist[2] += elbow[2]
		fists[s] = fist
		ends += list(shoulder, hand)
		if (grip < 0)
			out["[s]_held"] = out["torso"]
			continue
		var/list/hold = holds[s] || list(elbow_x, J.fist_y)
		// At rest it hangs where the standing picture has it, and is in the hand once the arm has moved a little.
		var/apart = max(0, 1 - (abs(P["[s]_arm"]) + abs(P["[s]_elbow"])) / 40)
		var/matrix/held
		if (s in strapped)
			// It stays upright, its middle on the forearm, wherever the arm goes.
			var/list/strap = limb_turned((hold[1] - elbow_x) * apart, (J.fist_y - J.elbow_y) * (1 - apart) + (hold[2] - J.elbow_y) * apart, fore)
			held = limb_joint_matrix(hold[1], hold[2], list(elbow[1] + strap[1], elbow[2] + strap[2]), 0)
		else
			var/turn = held_turn(s, P, fore, sign[s])
			var/list/at = list(fist[1] + (hold[1] - elbow_x) * apart, fist[2] + (hold[2] - J.fist_y) * apart)
			held = P["[s]_aim"] ? held_pointed(s, hold, at, turn, P["[s]_aim"], P["[s]_angle"], sign[s]) : limb_joint_matrix(hold[1], hold[2], at, turn)
		out["[s]_held"] = held_over(s) ? matrix(-1, 0, 0, 0, 1, 0) * held : held
	more_joints(out, fists)
	// The whole body: turned about the waist, then set down so that whatever is lowest touches the ground.
	var/spin = P["spin"]
	var/ground = J.foot_y
	if (spin % 360)
		ground = 1000
		for (var/list/end in ends)
			var/list/at = limb_turned(end[1] - waist[1], end[2] - waist[2], spin)
			ground = min(ground, at[2] + waist[2])
	ground += (J.foot_y - ground) * P["float"]
	var/matrix/whole = matrix()
	whole.Translate(-waist[1], -waist[2])
	whole.Turn(spin)
	whole.Translate(waist[1], waist[2] - ground)
	whole.Scale(1 + P["squash"] * 0.6, 1 - P["squash"])
	whole.Translate(0, J.foot_y + P["hop"])
	out["body"] = whole
	return out

/// Returns the pose now with one half of the body, "upper" or "lower", from another pose.
/obj/effect/limb_rig/proc/half_pose(list/target, half)
	var/static/list/upper = list("lean", "head", "nod", "tip", "r_arm", "r_elbow", "l_arm", "l_elbow", "r_ashort", "l_ashort", "r_aim", "l_aim", "r_angle", "l_angle")
	var/list/P = half == "upper" ? pose.Copy() : target.Copy()
	var/list/arms = half == "upper" ? target : pose
	for (var/k in upper)
		P[k] = arms[k]
	return P

/// Moves the pieces to one pose for every side the body is seen from.
/obj/effect/limb_rig/proc/strike_all(list/target, time, kind, only = null)
	for (var/obj/effect/limb_rig/R in rigs())
		R.strike(target, time, kind, only)

/// Moves every piece from the last pose to a new one over time (tenths of a second), or only the "upper" or "lower" half of the body. A null target holds the pose.
/obj/effect/limb_rig/proc/strike(list/target, time, kind, only = null)
	if (!target)
		return
	if (only)
		target = half_pose(target, only)
	if (unseen)
		if (mode == LIMBS_ROUTINE)
			pose = target // the routine keeps its time
			return
		catch_up()
	// Before this move's animates, so the pieces start it with their new pictures:
	// a whole-body move restarts every piece; half of one only when the rest stands still.
	if (!only || (!loop_running && world.time >= moving_until))
		show_due_cuts()
	if (!only)
		loop_running = FALSE
		moving_until = world.time + time
	else
		moving_until = max(moving_until, world.time + time)
	var/list/from = pose
	// A finished flip starts the next move from upright instead of unwinding.
	if (abs(from["spin"]) >= 360)
		from = pose.Copy()
		from["spin"] %= 360
	tell("strike", list(from, target, time, kind, only))
	move_now = list(from, target, time, kind, world.time)
	if (!hung)
		pose = target // nobody sees the pieces: hang() puts them right
		return
	var/key = move_key(from, target, kind)
	var/list/tracks
	if (key)
		var/list/kept = limb_kept_moves()
		tracks = kept[key] || (kept[key] = work_out_move(from, target, kind))
	else
		tracks = work_out_move(from, target, kind)
	for (var/part in pieces)
		var/obj/effect/limb_piece/P = pieces[part]
		if ((part == "r_held" && !holds["r"]) || (part == "l_held" && !holds["l"]))
			struck[part] = 0 // an empty hand: note_holds() places what it takes up
			continue
		if (!hem && (part == "r_skirt" || part == "l_skirt"))
			struck[part] = 0
			continue
		if (!only || limb_upper(P.joint) == (only == "upper"))
			play_track(P, part, tracks[P.joint], time, kind)
	if (only == "upper")
		pose = target
		return
	play_track(body, "body", tracks["body"], time, kind)
	if (from["hop"] || target["hop"])
		animate(shadow, alpha = target["hop"] > 3 ? 90 : 0, transform = matrix() * max(0.5, 1 - target["hop"] * 0.012), time = time)
	if (from["x"] != target["x"] || from["y"] != target["y"])
		animate(src, pixel_w = target["x"], pixel_z = target["y"], time = time)
	layer = base_layer + pose_depth(target) * 0.0001
	pose = target

/// Returns a text that is the same for two moves that look the same, or null when this one can't be shared.
/obj/effect/limb_rig/proc/move_key(list/from, list/target, kind)
	. = pose_holder_key(from, target)
	if (.)
		. += "[limb_pose_key(from)]>[limb_pose_key(target)] [kind]"

/// Notes whether anybody can see the limbs. Pieces that nobody saw are put where the routine has got to.
/obj/effect/limb_rig/proc/note_seen()
	if (!watched())
		unseen = TRUE
	else if (unseen)
		catch_up()

/// Puts pieces that nobody saw where the routine has got to.
/obj/effect/limb_rig/proc/catch_up()
	unseen = FALSE
	if (face_due)
		face(face_due)
	settle()
	animate(src)
	pixel_w = pose["x"]
	pixel_z = pose["y"]
	animate(shadow)
	shadow.alpha = pose["hop"] > 3 ? 90 : 0
	layer = base_layer + pose_depth(pose) * 0.0001

/// Works out joint name = list of list(transform, share of the time) for a move from one pose to another.
/obj/effect/limb_rig/proc/work_out_move(list/from, list/target, kind)
	return limb_tracks(pose_matrices(from), move_stages(from, target, kind, limb_move_steps(from, target, kind)), kind)

/// Returns how many steps a move is worked out in.
/proc/limb_move_steps(list/from, list/target, kind)
	var/widest = abs(target["spin"] - from["spin"])
	for (var/s in list("r", "l"))
		widest = max(widest, abs(target["[s]_arm"] - from["[s]_arm"]), abs(target["[s]_arm"] + target["[s]_elbow"] - from["[s]_arm"] - from["[s]_elbow"]))
		widest = max(widest, abs(target["[s]_leg"] - from["[s]_leg"]), abs(target["[s]_leg"] + target["[s]_knee"] - from["[s]_leg"] - from["[s]_knee"]))
	return max(kind == "line" ? 1 : 4, round(widest / LIMB_TWEEN_DEGREES) + 1)

/// Returns the pose so far along a move, 0 to 1.
/proc/limb_pose_between(list/from, list/target, t)
	. = list()
	for (var/k in limb_pose_numbers())
		.[k] = from[k] + (target[k] - from[k]) * t

/// Returns joint name = transform after each step of a move.
/obj/effect/limb_rig/proc/move_stages(list/from, list/target, kind, steps)
	. = list()
	for (var/i = 1 to steps - 1)
		. += list(work_out_pose(limb_pose_between(from, target, limb_ease(i / steps, kind))))
	. += list(pose_matrices(target))

/// Returns joint name = list of list(transform, share of the time) for a move from first through stages.
/proc/limb_tracks(list/first, list/stages, kind)
	var/steps = stages.len
	var/list/tracks = list()
	var/list/last = stages[steps]
	for (var/joint in last)
		var/list/track = list()
		if (limb_goes_straight(first[joint], stages, joint, kind))
			track += list(list(last[joint], 1))
		else
			// As few straight stretches as follow the curve.
			var/matrix/at = first[joint]
			var/done = 0
			while (done < steps)
				var/upto = steps
				while (upto > done + 1 && !limb_goes_straight(at, stages.Copy(done + 1, upto + 1), joint, "line"))
					upto--
				var/list/stage = stages[upto]
				at = stage[joint]
				track += list(list(at, (upto - done) / steps))
				done = upto
		tracks[joint] = track
	return tracks

/// Returns TRUE when a piece's path is so nearly straight, or its turn so small, that one eased movement shows it.
/proc/limb_goes_straight(matrix/first, list/stages, joint, kind)
	var/list/end = stages[stages.len]
	var/matrix/last = end[joint]
	if (!first || !last)
		return FALSE
	for (var/i = 1 to stages.len - 1)
		var/list/stage = stages[i]
		var/matrix/M = stage[joint]
		var/t = limb_ease(i / stages.len, kind)
		// The parts of a piece reach 16 pixels from its middle.
		if (abs(first.c + (last.c - first.c) * t - M.c) + 16 * (abs(first.a + (last.a - first.a) * t - M.a) + abs(first.b + (last.b - first.b) * t - M.b)) > LIMB_STRAY)
			return FALSE
		if (abs(first.f + (last.f - first.f) * t - M.f) + 16 * (abs(first.d + (last.d - first.d) * t - M.d) + abs(first.e + (last.e - first.e) * t - M.e)) > LIMB_STRAY)
			return FALSE
	return TRUE

/// Moves one piece through its transforms, unless it is where it should be already.
/obj/effect/limb_rig/proc/play_track(atom/movable/P, part, list/track, time, kind)
	var/list/stretch = track[track.len]
	var/matrix/goal = stretch[1]
	if (track.len == 1 && limb_same_matrix(struck[part], goal))
		return
	limb_play(P, track, time, kind)
	struck[part] = goal

/// Returns TRUE when two transforms are the same. The first may be missing.
/proc/limb_same_matrix(matrix/now, matrix/goal)
	return now && (now == goal || (now.a == goal.a && now.b == goal.b && now.c == goal.c && now.d == goal.d && now.e == goal.e && now.f == goal.f))

/// Runs a piece through its transforms.
/proc/limb_play(atom/movable/P, list/track, time, kind)
	var/list/stretch = track[1]
	if (track.len == 1)
		switch (kind)
			if ("line")
				animate(P, transform = stretch[1], time = time)
			if ("in")
				animate(P, transform = stretch[1], time = time, easing = QUAD_EASING | EASE_IN)
			if ("out")
				animate(P, transform = stretch[1], time = time, easing = QUAD_EASING | EASE_OUT)
			else
				animate(P, transform = stretch[1], time = time, easing = SINE_EASING)
		return
	animate(P, transform = stretch[1], time = time * stretch[2])
	for (var/i = 2 to track.len)
		stretch = track[i]
		animate(transform = stretch[1], time = time * stretch[2])

/// Puts one piece at a transform at once.
/obj/effect/limb_rig/proc/place_piece(atom/movable/P, part, matrix/at)
	animate(P)
	P.transform = at
	struck[part] = at

/// Puts every piece at the last pose at once, after a turn.
/obj/effect/limb_rig/proc/settle()
	if (hung)
		var/list/at = pose_matrices(pose)
		for (var/part in pieces)
			var/obj/effect/limb_piece/P = pieces[part]
			place_piece(P, part, at[P.joint])
		place_piece(body, "body", at["body"])
	moving_until = 0
	loop_running = FALSE
	move_now = null
	show_due_cuts()
	tell("settle")

// ---- What the limbs do ----

/// Starts something new: ends what went on before and returns the run number, which stays the rig's while this goes on.
/obj/effect/limb_rig/proc/start(new_mode, hold = 1, new_wrist = null, datum/limb_routine/what = null)
	. = ++run
	end_routine()
	routine = what
	mode = new_mode
	grip = hold
	wrist = new_wrist
	held_again()

/// Brings the limbs to rest and drops the rig a little later, unless something moves them first.
/obj/effect/limb_rig/proc/rest(time = 1.5)
	set waitfor = FALSE
	var/me = start(LIMBS_IDLE)
	strike_all(list(), time, "out")
	sleep(time)
	if (run != me)
		return
	if (world.time >= moving_until && !loop_running)
		show_due_cuts()
	held_again()
	for (var/left = linger, left > 0, left -= 1)
		if (run != me)
			return
		if (facing != limb_facing(owner.dir))
			face_all(limb_facing(owner.dir))
		sleep(1)
	if (run == me)
		qdel(src)

/// Plays one movement, a list of list(time, easing, pose), then rests.
/obj/effect/limb_rig/proc/once(list/moves, hold = 1, new_wrist = null)
	set waitfor = FALSE
	var/me = start(LIMBS_ONCE, hold, new_wrist)
	face_all(limb_facing(owner.dir))
	for (var/list/move in moves)
		strike_all(move[3], move[1], move[2])
		sleep(move[1])
		if (run != me)
			return
	rest(3)

/// Something that goes on in rounds until it is stopped: a dance, a kind of work. One datum may serve several
/// rigs at once, which then keep time together.
/datum/limb_routine
	/// How far held things turn with the forearm, and whether they are put out of sight.
	var/hold = 1
	/// How far they turn back as an arm is raised to the side, seen from the front or back (0.3 suits a dance); null to go by hold.
	var/wrist = null
	var/hands_free = FALSE

/// Returns one round for this rig, for the way it is seen (R.by), as a list of list(beats, easing, way to face or 0, pose or null to hold still, cue or nothing). An empty round ends it.
/datum/limb_routine/proc/round_for(obj/effect/limb_rig/R)
	return null

/// A new round is about to be planned for this rig and those of players whose map is turned.
/datum/limb_routine/proc/new_round(obj/effect/limb_rig/R)
	return

/// TRUE while this rig can go on. Asked before every move.
/datum/limb_routine/proc/can_go_on(obj/effect/limb_rig/R)
	return TRUE

/// A move with a cue began: a sound, a puff of dust, a step to the next tile.
/datum/limb_routine/proc/on_cue(obj/effect/limb_rig/R, cue)
	return

/// This rig has left the routine.
/datum/limb_routine/proc/left_by(obj/effect/limb_rig/R)
	return

/obj/effect/limb_rig/proc/end_routine()
	var/datum/limb_routine/was = routine
	routine = null
	if (was && !by)
		was.left_by(src)

/// Goes through a routine's rounds until something stops it. new_beat is in tenths of a second and need not be a
/// whole number of ticks. Everybody given the same start_at (a world.time) moves together.
/obj/effect/limb_rig/proc/perform(datum/limb_routine/what, new_beat = 4, start_at = 0)
	set waitfor = FALSE
	var/me = start(LIMBS_ROUTINE, what.hold, what.wrist, what)
	beat = max(0.1, new_beat)
	rounds = 0
	// Every move ends at a time counted from the start, so an uneven beat never drifts.
	var/at = start_at || world.time
	while (run == me)
		what.new_round(src)
		for (var/obj/effect/limb_rig/R in rigs())
			R.steps = what.round_for(R)
		var/list/moves = steps
		round_beats = 0
		for (var/list/move in moves)
			round_beats += move[1]
		if (round_beats <= 0)
			rest()
			return
		// A server that fell far behind starts afresh instead of rushing to catch up.
		if (world.time > at + round_beats * beat)
			at = world.time
		round_start = at
		for (var/i = 1 to moves.len)
			var/list/move = moves[i]
			step_now = i
			var/end = at + move[1] * beat
			at = end
			if (end <= world.time)
				continue
			while (world.time < end - move[1] * beat - world.tick_lag / 2)
				sleep(world.tick_lag)
				if (run != me)
					return
			// A big crowd takes a few ticks over it. Whoever starts late moves faster, so they all end on the beat.
			for (var/late = 1 to LIMB_LATE_TICKS)
				// The room that other work, which stops short of it, leaves in a tick beside the map's.
				if (world.tick_usage < max(LIMB_BUSY, 100 - world.map_cpu) || end - world.time < 2 * world.tick_lag)
					break
				sleep(world.tick_lag)
				if (run != me)
					return
			if (!what.can_go_on(src))
				if (run == me)
					rest()
				return
			for (var/obj/effect/limb_rig/R in rigs())
				var/list/seen = R.steps[i]
				R.note_seen()
				if (R.unseen)
					R.face_due = seen[3] || R.face_due
				else if (seen[3] && seen[3] != R.facing)
					R.face(seen[3])
					R.settle()
				R.strike(seen[4], end - world.time, seen[2])
			if (move.len > 4 && move[5])
				what.on_cue(src, move[5])
				if (run != me)
					return
			sleep(max(world.tick_lag, end - world.time))
			if (run != me)
				return
		rounds++
		// A round shorter than a tick still gives way.
		if (world.time >= at)
			sleep(0)

#undef LIMB_TWEEN_DEGREES
#undef LIMB_KEPT_MOST
#undef LIMB_BUSY
#undef LIMB_LATE_TICKS
#undef LIMB_STRAY

// What a picture's own pixels say. Each is read once.

/// "kind-icon-state" = what was read from it.
var/global/list/limb_icon_facts = null

/// Returns list(x, y), from the middle of the icon, of where a held thing is held: the hand at hand_x, hand_y if its
/// picture reaches that, else its nearest spot, or null. Side on, the far hand's thing is drawn some way from that hand, so it has to turn about
/// its own handle.
/proc/limb_picture_hold(image/I, facing, hand_x, hand_y, size = 32)
	if (!I.icon)
		return null
	LAZYINITLIST(limb_icon_facts)
	var/key = "hold-\ref[I.icon]-[I.icon_state]-[facing]-[hand_x]-[hand_y]-[I.pixel_x]-[I.pixel_y]"
	if (isnull(limb_icon_facts[key]))
		var/icon/held = icon(I.icon, I.icon_state, facing, 1)
		var/middle = (size + 1) / 2
		var/at_x = round(hand_x + middle - I.pixel_x)
		var/at_y = round(hand_y + middle - I.pixel_y)
		var/best = 1000
		var/list/found = list()
		for (var/ring = 0 to 12)
			if (ring * ring >= best)
				break
			for (var/dx = -ring to ring)
				for (var/dy = -ring to ring step (abs(dx) == ring ? 1 : max(1, ring * 2)))
					var/far = dx * dx + dy * dy
					if (far < best && at_x + dx > 0 && at_y + dy > 0 && held.GetPixel(at_x + dx, at_y + dy))
						best = far
						found = list(at_x + dx - middle + I.pixel_x, at_y + dy - middle + I.pixel_y)
		// Pictures leave out the part of the handle inside the fist, so one this near is held right where the hand is.
		if (best <= 12)
			found = list(hand_x, hand_y)
		limb_icon_facts[key] = found
	var/list/found = limb_icon_facts[key]
	return found.len ? found : null

/// Returns list(x, y), from the middle of the icon, of the middle of a held thing's picture, or null.
/proc/limb_picture_middle(image/I, facing, size = 32)
	if (!I.icon)
		return null
	LAZYINITLIST(limb_icon_facts)
	var/key = "middle-\ref[I.icon]-[I.icon_state]-[facing]-[I.pixel_x]-[I.pixel_y]"
	if (isnull(limb_icon_facts[key]))
		var/icon/held = icon(I.icon, I.icon_state, facing, 1)
		var/middle = (size + 1) / 2
		var/sum_x = 0
		var/sum_y = 0
		var/many = 0
		for (var/px = 1 to size)
			for (var/py = 1 to size)
				if (held.GetPixel(px, py))
					sum_x += px
					sum_y += py
					many++
		limb_icon_facts[key] = many ? list(round(sum_x / many, 0.5) - middle + I.pixel_x, round(sum_y / many, 0.5) - middle + I.pixel_y) : list()
	var/list/found = limb_icon_facts[key]
	return found.len ? found : null

/// Returns the first row from the top under the longest skirt among these images, or 0 for none. Trousers show a
/// gap between the legs; a skirt, a robe or a long coat does not.
/datum/limb_joints/proc/hem_of(list/garments)
	. = 0
	for (var/image/I in garments)
		if (!I.icon)
			continue
		LAZYINITLIST(limb_icon_facts)
		var/key = "hem-[type]-\ref[I.icon]-[I.icon_state]"
		if (isnull(limb_icon_facts[key]))
			var/icon/garment = icon(I.icon, I.icon_state, SOUTH, 1)
			var/found = 0
			for (var/row = hem_from to hem_to)
				if (!garment.GetPixel(hem_columns[1], icon_size - row) || !garment.GetPixel(hem_columns[2], icon_size - row))
					break
				found = row + 1
			limb_icon_facts[key] = found
		. = max(., limb_icon_facts[key])

/// Returns those of these images that cover both hands of somebody standing, which only a wide skirt does.
/datum/limb_joints/proc/over_hands(list/garments)
	. = list()
	for (var/image/I in garments)
		if (!I.icon)
			continue
		LAZYINITLIST(limb_icon_facts)
		var/key = "hands-[type]-\ref[I.icon]-[I.icon_state]"
		if (isnull(limb_icon_facts[key]))
			var/icon/garment = icon(I.icon, I.icon_state, SOUTH, 1)
			var/row = icon_size - wide_row + 1
			limb_icon_facts[key] = garment.GetPixel(hand_columns[1], row) && garment.GetPixel(hand_columns[2], row) ? TRUE : FALSE
		if (limb_icon_facts[key])
			. += I
