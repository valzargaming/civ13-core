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

#ifndef CORE_HAS_LIMBS
#define CORE_HAS_LIMBS 1
#endif

/// Most degrees a piece turns in one straight tween. Longer turns are split so that joints stay together.
#define LIMB_TWEEN_DEGREES 30
/// How many poses and moves are kept before forgetting the older half.
#define LIMB_KEPT_MOST 6000
/// How full a tick, in percent, may be before a routine waits for the next, and how many ticks it waits at most.
#define LIMB_BUSY 60
#define LIMB_LATE_TICKS 4
/// How far, in pixels, a piece may stray from its true path to be sent as one movement instead of several.
#define LIMB_STRAY 0.7
/// The place over all of limb_order(), for a held thing at rest.
#define LIMB_HELD_TOP 17
/// How many pixels a full breath lifts the shoulders, and how much deeper it makes the chest, as a share.
#define LIMB_BREATH_LIFT 1.25
#define LIMB_BREATH_DEEP 0.09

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
	/// Optional slot anchor in limb_order() ("FIRST" or a standard piece name) for extra pieces so direct_vis and render_target modes share z-order.
	var/tmp/insert_before = null
	/// Optional layer sub-offset added after insert_before positioning in render_target mode (e.g. drumsticks over an instrument).
	var/tmp/insert_offset = 0
	/// The flags its transforms are animated with: 0 for a piece of the body, which keeps its size as it turns. What is held or played goes straight from one transform to the next, because the client loses a picture that is turned over left to right on the way between two turns: it shrinks to nothing.
	var/tmp/turning = ANIMATION_LINEAR_TRANSFORM

/// TRUE when what the piece shows has to be drawn into one picture before it turns: several pictures, or one that is set aside, such as hair on a high head, which the client would otherwise set aside along the screen instead of along the piece.
/obj/effect/limb_piece/proc/drawn_as_one()
	switch (length(overlays))
		if (0)
			return FALSE
		if (1)
			var/image/I = overlays[1]
			return !!(I.pixel_x || I.pixel_y || I.pixel_w || I.pixel_z)
	return TRUE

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
	/// Set when source.appearance was assigned from a non-icon state.body so switching back to an icon clears stale appearance fields.
	var/tmp/source_was_appearance = FALSE
	var/tmp/obj/effect/limb_body/body = null // owned
	var/tmp/obj/effect/limb_shadow/shadow = null // owned
	/// Piece name = /obj/effect/limb_piece
	var/tmp/list/pieces = null
	/// Active (visible) pieces currently in body.vis_contents, ordered by limb_order(facing).
	var/tmp/list/active_pieces = null
	/// Whether shadow is currently attached to rig.vis_contents.
	var/tmp/shadow_shown = FALSE
	var/tmp/facing = SOUTH
	var/tmp/base_layer = MOB_LAYER
	/// The last pose sent to the players. The list may be shared: nobody may change it.
	var/tmp/list/pose = null
	/// Cached limb_pose_key(pose_key_for) and the exact pose reference it belongs to.
	var/tmp/pose_key = null
	var/tmp/list/pose_key_for = null
	/// Cached static prefix of pose_holder_key() and the scalar fields it was computed from.
	var/tmp/holder_key_prefix = null
	var/tmp/hk_joints_type = null
	var/tmp/hk_facing = 0
	var/tmp/hk_mode = null
	var/tmp/hk_grip = null
	var/tmp/hk_wrist = null
	var/tmp/hk_hem_kind = 0
	var/tmp/hk_wide = FALSE
	/// Set when face() ran while unhung, deferring piece dir/layer/color updates until hang(TRUE).
	var/tmp/face_dirty = FALSE
	/// Set after face() has configured piece dirs/layers/colors at least once while hung.
	var/tmp/faced_once = FALSE
	/// TRUE while drawn directly inside a client image's vis_contents without a render_target.
	var/tmp/direct_vis = FALSE
	/// world.time when a non-direct viewer forced render_target mode (prevents multi-client direct_vis ping-pong).
	var/tmp/direct_denied_at = -100
	/// Re-entrancy guard while notifying owner.limbs_view_changed() after leaving direct_vis.
	var/tmp/direct_notifying = FALSE
	/// Remembers whether to_picture(TRUE) was requested (for falling back out of direct_vis).
	var/tmp/is_picture = FALSE
	/// Piece name = the transform it was last sent to, null for one on a loop and 0 for one that is out of use.
	var/tmp/list/struck = null
	/// TRUE when every active piece and body currently match struck for struck_pose, allowing static-joint skips.
	var/tmp/struck_exact = FALSE
	var/tmp/list/struck_pose = null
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
	/// The way the owner rests on the ground (limb_moves_floor.dm), or null, and a number raised by each change of it.
	var/tmp/low = null
	var/tmp/floor_run = 0
	/// Set from the moment they go down until they stand again: what would hang below the ground is hidden.
	var/tmp/on_ground = FALSE
	/// How a sitter sits when the arms are doing nothing else.
	var/tmp/list/seat_pose = null
	/// The filters of what is worn, without the rig's own.
	var/tmp/worn_filters = null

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

/// Returns a lookup table of the 16 standard limb piece names.
/proc/limb_standard_parts()
	var/static/list/parts = null
	if (!parts)
		parts = list(
			"fill" = TRUE, "torso" = TRUE, "l_skirt" = TRUE, "r_skirt" = TRUE,
			"head" = TRUE, "gear" = TRUE, "r_upper" = TRUE, "r_fore" = TRUE,
			"r_held" = TRUE, "l_upper" = TRUE, "l_fore" = TRUE, "l_held" = TRUE,
			"r_thigh" = TRUE, "r_shin" = TRUE, "l_thigh" = TRUE, "l_shin" = TRUE)
	return parts

/// state is how M looks, read now when left out. turned makes the rig for players whose map is turned by so many degrees (seen_from).
/obj/effect/limb_rig/New(loc, mob/M, datum/limb_state/state = null, turned = 0, hang_now = TRUE)
	..(null)
	var/datum/core_hooks/hooks = core_hooks()
	owner = M
	by = turned
	by_dir = limb_angle_dir(by)
	hung = hang_now
	name = M.name
	joints = hooks.limb_joints(M)
	mask_icon = hooks.limb_mask_icon(M)
	facing = turn(limb_facing(M.dir), by)
	base_layer = body_layer()
	layer = base_layer
	pose = list()
	struck = list()
	holds = list()
	pieces = list()
	active_pieces = list()
	body = new(null)
	shadow = new(null)
	shadow.icon = mask_icon
	shadow.layer = base_layer - 0.001
	vis_contents += body
	for (var/part in limb_standard_parts())
		var/obj/effect/limb_piece/P = new(null)
		P.appearance_flags = PIXEL_SCALE
		P.joint = part == "gear" ? "head" : part
		if (part != "r_held" && part != "l_held")
			P.turning = 0
			if (part != "gear")
				P.mask = part == "l_skirt" || part == "r_skirt" ? "lower" : part
		pieces[part] = P
	if (by)
		return // seen_from() does the rest
	if (!state)
		state = hooks.limb_state(M)
		if (!state)
			qdel(src)
			return
	if (hung)
		M.vis_contents += src
	dress(state)
	face(facing)
	take_over()

/// Allocates the hidden render-target pictures on first use (skipped completely for outfits that are already cut).
/obj/effect/limb_rig/proc/ensure_sources()
	if (!source)
		source = new(null)
		source.render_target = "*limbs-\ref[src]"
		source.dir = turn(facing, -by)
	if (!bare_source)
		bare_source = new(null)
		bare_source.render_target = "*limbs-bare-\ref[src]"
		bare_source.dir = source.dir
	if (!cut_up)
		for (var/part in pieces)
			var/obj/effect/limb_piece/P = pieces[part]
			if (P.mask && !P.render_source)
				P.render_source = part == "fill" && plain_source ? plain_source.render_target : source.render_target

/// Returns TRUE when piece part currently has something visible to draw.
/obj/effect/limb_rig/proc/piece_active(part, obj/effect/limb_piece/P)
	if (!P)
		return FALSE
	if (cut_up)
		if (part == "fill")
			return FALSE
		if (part == "gear" && outfit?.headgear)
			return FALSE
	if (!hem && (part == "l_skirt" || part == "r_skirt"))
		return FALSE
	if (!P.icon && !length(P.overlays) && !P.render_source)
		return FALSE
	if (!P.mask && part != "gear" && !P.alpha)
		return FALSE
	return TRUE

/// Syncs body.vis_contents and active_pieces to only visible pieces in limb_order(facing) order, stripping unneeded KEEP_TOGETHER.
/obj/effect/limb_rig/proc/sync_pieces()
	if (!body || !pieces)
		return
	var/list/next_active = list()
	var/list/vis = list()
	var/list/order = limb_order(facing)
	var/list/std = limb_standard_parts()
	var/list/before_first = null
	var/list/before_part = null
	var/list/tail = null
	var/list/resting = null
	if (pieces.len > std.len)
		for (var/part in pieces)
			if (std[part])
				continue
			var/obj/effect/limb_piece/P = pieces[part]
			if (!piece_active(part, P))
				continue
			next_active[part] = P
			if (P.insert_before == "FIRST")
				LAZYADD(before_first, P)
			else if (P.insert_before && (P.insert_before in order))
				LAZYINITLIST(before_part)
				var/list/bucket = before_part[P.insert_before]
				if (!bucket)
					bucket = list()
					before_part[P.insert_before] = bucket
				bucket += P
			else
				LAZYADD(tail, P)
	if (before_first)
		vis += before_first
	for (var/i = 1 to order.len)
		var/part = order[i]
		if (before_part?[part])
			vis += before_part[part]
		var/obj/effect/limb_piece/P = pieces[part]
		if (!P)
			continue
		if (piece_active(part, P))
			if (!cut_up && P.mask)
				P.appearance_flags |= KEEP_TOGETHER
			else if (!P.mask && !(part == "gear" && outfit?.headgear))
				if (P.drawn_as_one())
					P.appearance_flags |= KEEP_TOGETHER
				else
					P.appearance_flags &= ~KEEP_TOGETHER
			else
				P.appearance_flags &= ~KEEP_TOGETHER
			next_active[part] = P
			if (limb_held_parts()[part] && held_rests(limb_held_parts()[part]))
				LAZYADD(resting, P)
			else
				vis += P
		else
			P.appearance_flags &= ~KEEP_TOGETHER
	if (resting)
		vis += resting
	if (tail)
		vis += tail
	active_pieces = next_active
	var/list/cur_vis = body.vis_contents
	var/same_vis = cur_vis.len == vis.len
	if (same_vis)
		for (var/i = 1 to vis.len)
			if (cur_vis[i] != vis[i])
				same_vis = FALSE
				break
	if (!same_vis)
		body.vis_contents = vis
	if (direct_vis && !can_direct())
		to_direct(FALSE)

/// Attaches or detaches shadow on rig.vis_contents so non-hopping mobs carry zero idle shadow atoms.
/obj/effect/limb_rig/proc/sync_shadow(show)
	if (show == shadow_shown || !body || !shadow)
		return
	if (show && direct_vis && (shadow.appearance_flags & KEEP_APART))
		to_direct(FALSE)
	shadow_shown = show
	vis_contents = show ? list(shadow, body) : list(body)

/// Returns TRUE when this rig can render directly inside a client image's vis_contents without a render_target.
/obj/effect/limb_rig/proc/can_direct()
	if (!cut_up || length(filters) || world.time < direct_denied_at + 20)
		return FALSE
	if (!by && core_hooks().limb_tracks_watched())
		return FALSE
	if (shadow && (shadow.appearance_flags & KEEP_APART))
		return FALSE
	return TRUE

/// Switches between direct vis_contents mode (no render_target, VIS_INHERIT_LAYER, sorted body.vis_contents) and normal/render_target mode. Returns the resulting direct_vis state.
/obj/effect/limb_rig/proc/to_direct(on, notify = TRUE)
	if (on && !can_direct())
		on = FALSE
	if (direct_vis == on)
		return direct_vis
	direct_vis = on
	if (on)
		render_target = null
		appearance_flags = PIXEL_SCALE
		vis_flags = VIS_INHERIT_ID | VIS_INHERIT_PLANE | VIS_INHERIT_LAYER
		layer = FLOAT_LAYER
		if (body)
			body.vis_flags = VIS_INHERIT_ID | VIS_INHERIT_PLANE | VIS_INHERIT_LAYER
			body.layer = FLOAT_LAYER
		if (shadow)
			shadow.vis_flags = VIS_INHERIT_PLANE | VIS_INHERIT_LAYER
			shadow.layer = FLOAT_LAYER
		for (var/part in pieces)
			var/obj/effect/limb_piece/P = pieces[part]
			P.vis_flags = VIS_INHERIT_ID | VIS_INHERIT_PLANE | VIS_INHERIT_LAYER
			P.layer = FLOAT_LAYER
		if (owner)
			owner.vis_contents -= hidden_pictures() + src
		sync_pieces()
		breath_resend()
	else
		vis_flags = VIS_INHERIT_ID | VIS_INHERIT_PLANE
		appearance_flags = KEEP_TOGETHER | RESET_ALPHA | PIXEL_SCALE | (is_picture ? KEEP_APART : 0)
		render_target = is_picture ? "*limb-rig-\ref[src]" : null
		layer = base_layer
		if (body)
			body.vis_flags = VIS_INHERIT_ID | VIS_INHERIT_PLANE
			body.layer = initial(body.layer)
		if (shadow)
			shadow.vis_flags = VIS_INHERIT_PLANE
			shadow.layer = base_layer - 0.001
		var/list/order = limb_order(facing)
		for (var/i = 1 to order.len)
			var/obj/effect/limb_piece/P = pieces[order[i]]
			if (P)
				P.vis_flags = VIS_INHERIT_ID | VIS_INHERIT_PLANE
				P.layer = part_layer(order[i], i)
		if (pieces.len > order.len)
			var/list/std = limb_standard_parts()
			for (var/part in pieces)
				if (!std[part])
					var/obj/effect/limb_piece/P = pieces[part]
					P.vis_flags = VIS_INHERIT_ID | VIS_INHERIT_PLANE
					if (P.insert_before)
						var/idx = P.insert_before == "FIRST" ? 1 : order.Find(P.insert_before)
						P.layer = (idx ? (base_layer + idx * 0.0001 - 0.00005) : (base_layer + 0.00005)) + P.insert_offset
					else if (P.layer == FLOAT_LAYER)
						P.layer = base_layer + 0.00005
		group_pieces()
		breath_resend()
		if (hung && owner)
			owner.vis_contents |= cut_up ? list(src) : hidden_pictures() + src
		if (notify && owner && !direct_notifying)
			direct_notifying = TRUE
			owner.limbs_view_changed()
			direct_notifying = FALSE
	return direct_vis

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
	active_betweens = 0
	if (owner)
		owner.vis_contents -= hidden_pictures() + src
		if (owner.limb_rig == src)
			give_back()
		owner = null
	vis_contents.Cut()
	if (body)
		body.vis_contents.Cut()
	for (var/part in pieces)
		qdel(pieces[part])
	pieces = null
	active_pieces = null
	struck = null
	holds = null
	strapped = null
	steps = null
	move_now = null
	pose = null
	pose_key_for = null
	struck_pose = null
	held_images = null
	outfit = null
	joints = null
	qdel(body)
	qdel(shadow)
	if (source)
		qdel(source)
	if (bare_source)
		qdel(bare_source)
	if (plain_source)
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

/// TRUE while a hand holds its thing as it does at rest. In-hand pictures are drawn for that, to lie over the whole body, so its piece then lies over all others instead of at its place in limb_order().
/obj/effect/limb_rig/proc/held_rests(s)
	return FALSE

/// The degrees clockwise a held thing is turned. fore is how far the forearm is, and sign is 1 when clockwise raises that arm.
/obj/effect/limb_rig/proc/held_turn(s, list/P, fore, sign)
	var/side = facing & (EAST | WEST)
	if (s == level_hand())
		return P["tip"] * (side ? ((facing == WEST) ? 1 : -1) : -sign)
	if (!side && !isnull(wrist))
		return -wrist * sign * max(0, sign * fore)
	return fore * grip

/// The transform of a held thing whose pose points it (r_aim, l_aim). hold is where it is taken hold of, at where that goes, turn what held_turn() said and slide how many pixels farther it reaches.
/obj/effect/limb_rig/proc/held_pointed(s, list/hold, list/at, turn, amount, angle, sign, slide)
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
	return step_pose(which, angle) || limb_gait_pose(which, angle, facing)

/// TRUE while the owner, who stands and does nothing, should be seen to breathe (limb_breath.dm). Asked several times a second.
/obj/effect/limb_rig/proc/breathes()
	return FALSE

/// Called when a piece's track is animated while core_hooks().limb_tracks_watched() is TRUE (main rig only).
/obj/effect/limb_rig/proc/on_track_played(part, list/track, time, kind)
	return

/// Called when a piece is snapped to a matrix while core_hooks().limb_tracks_watched() is TRUE (main rig only).
/obj/effect/limb_rig/proc/on_piece_placed(part, matrix/at)
	return

/// Called when a piece starts a looping track while core_hooks().limb_tracks_watched() is TRUE (main rig only).
/obj/effect/limb_rig/proc/on_piece_looped(part, list/tracks, joint, phase, time)
	return

/// Returns a text for all that shapes this body's poses besides the pose itself, or null when they can't be shared.
/// A game's rig adds whatever its own answers above go by. P and other are the poses it is for.
/obj/effect/limb_rig/proc/pose_holder_key(list/P, list/other)
	if (!owner)
		return null
	var/hem_kind = hem ? (hem > joints.long_hem ? 2 : 1) : 0
	var/jtype = joints.type
	if (!holder_key_prefix || hk_joints_type != jtype || hk_facing != facing || hk_mode != mode || hk_grip != grip || hk_wrist != wrist || hk_hem_kind != hem_kind || hk_wide != wide)
		hk_joints_type = jtype
		hk_facing = facing
		hk_mode = mode
		hk_grip = grip
		hk_wrist = wrist
		hk_hem_kind = hem_kind
		hk_wide = wide
		holder_key_prefix = "[jtype] [facing] [mode] [grip] [wrist] [hem_kind == 2 ? "long" : (hem_kind == 1 ? "short" : null)][wide] "
	. = holder_key_prefix
	if (length(holds))
		var/list/hold = holds["r"]
		if (hold)
			. += "r[hold[1]],[hold[2]] [("r" in strapped) ? 1 : 0] [held_over("r")] "
		hold = holds["l"]
		if (hold)
			. += "l[hold[1]],[hold[2]] [("l" in strapped) ? 1 : 0] [held_over("l")] "
	var/level = level_hand()
	if (level)
		. += "level[level] "

// ---- Looks ----

/// Draws the hidden picture and the head and hand pieces from how the mob looks, for every side it is seen from or only for the rig of one.
/obj/effect/limb_rig/proc/dress(datum/limb_state/state, obj/effect/limb_rig/one = null)
	if (!owner || !state)
		return
	if (!one && views)
		for (var/obj/effect/limb_rig/V in views)
			if (V.paused)
				V.needs_dress = TRUE
	if (!one && base_layer != body_layer())
		face_all(facing, FALSE)
	var/new_hem = joints.hem_of(state.skirts)
	var/list/over_hands = joints.over_hands(state.skirts)
	for (var/obj/effect/limb_rig/R in one ? list(one) : rigs())
		R.worn_filters = state.filters
		R.filters = R.all_filters()
		if (R.direct_vis && length(R.filters))
			R.to_direct(FALSE)
		R.put_on(state, over_hands, new_hem)
	if (!one && low)
		hands_changed()
	if (!one && betweens)
		for (var/obj/effect/limb_between/B in betweens.Copy())
			if (B.paused && B.outfit != outfit)
				qdel(B)
	if (!one && loop_running)
		breath_again() // a piece on a loop keeps its old look until it is sent another

/// Draws this rig's pictures. Those in over_hands cover the hands.
/obj/effect/limb_rig/proc/put_on(datum/limb_state/state, list/over_hands, new_hem)
	var/new_wide = length(over_hands) > 0
	var/other = new_hem != hem || new_wide != wide
	hem = new_hem
	wide = new_wide
	var/datum/limb_outfit/O = outfit_of(state, over_hands)
	var/obj/effect/limb_piece/P
	// A new look can't wait for the pieces to stand still: until then it shows through the masks.
	var/by_cuts = O && O.is_ready() && (O == outfit || !cuts_wait())
	if (!by_cuts)
		draw_source(state, over_hands)
	if (!by_cuts || !O.headgear)
		P = pieces["gear"]
		P.overlays = state.head
	P = pieces["r_held"]
	P.overlays = state.r_held
	P = pieces["l_held"]
	P.overlays = state.l_held
	var/r_img = length(state.r_held) ? state.r_held[1] : null
	var/l_img = length(state.l_held) ? state.l_held[1] : null
	held_images = (r_img || l_img) ? list("r" = r_img, "l" = l_img) : null
	strapped = state.strapped
	struck_exact = FALSE
	note_holds(FALSE, FALSE)
	wear(O)
	if (other)
		cut()
		if (hem)
			var/list/at = pose_matrices(pose)
			for (var/part in list("r_skirt", "l_skirt"))
				if (at[part])
					place_piece(pieces[part], part, at[part])
	sync_pieces()
	group_pieces()
	if (has_active_betweens())
		tell("dress")

/// Draws the hidden pictures the masks cut from.
/obj/effect/limb_rig/proc/draw_source(datum/limb_state/state, list/over_hands)
	ensure_sources()
	if (isicon(state.body) || istext(state.body) || isfile(state.body))
		if (source_was_appearance)
			source_was_appearance = FALSE
			source.appearance = null
			source.appearance_flags = initial(source.appearance_flags)
			source.vis_flags = initial(source.vis_flags)
			source.mouse_opacity = 0
			source.render_target = "*limbs-\ref[src]"
			source.dir = turn(facing, -by)
		source.icon = state.body
	else
		source_was_appearance = TRUE
		source.appearance = state.body
		source.appearance_flags = initial(source.appearance_flags)
		source.vis_flags = initial(source.vis_flags)
		source.mouse_opacity = 0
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
			if (hung && !cut_up && !direct_vis)
				owner.vis_contents += plain_source
		plain_source.icon = source.icon
		plain_source.overlays = state.worn - state.hanging
		plain_source.dir = source.dir
	var/obj/effect/limb_piece/fill = pieces["fill"]
	if (!cut_up)
		fill.render_source = plain_source ? plain_source.render_target : source.render_target

/// Returns the pictures the pieces are cut from, which nobody sees by themselves.
/obj/effect/limb_rig/proc/hidden_pictures()
	. = list()
	if (source)
		. += source
	if (bare_source)
		. += bare_source
	if (plain_source)
		. += plain_source

/// Notes afresh what is in the hands, for every side the body is seen from.
/obj/effect/limb_rig/proc/find_holds()
	for (var/obj/effect/limb_rig/R in rigs())
		R.note_holds()
	if (loop_running)
		breath_again()

/// Notes where each held thing is taken hold of, for the way the body faces, and hides what a movement needs the hands free of.
/obj/effect/limb_rig/proc/note_holds(sync = TRUE, notify = TRUE)
	var/list/old_holds = holds
	holds = list()
	if (!owner)
		return
	var/away = hides_held()
	var/alpha_changed = FALSE
	var/holds_changed = FALSE
	var/list/at = null
	var/static/list/sides = null
	if (!sides)
		sides = list("r", "l")
	for (var/s in sides)
		var/obj/effect/limb_piece/held = pieces["[s]_held"]
		if (!isnull(away))
			var/want_alpha = away ? 0 : 255
			if (held.alpha != want_alpha)
				held.alpha = want_alpha
				alpha_changed = TRUE
			if (away)
				struck["[s]_held"] = 0
		var/image/I = held_images ? held_images[s] : null
		if (!istype(I))
			if (old_holds?[s])
				holds_changed = TRUE
			struck["[s]_held"] = 0
			continue
		var/look = held_look(s)
		held.dir = turn(look, -by)
		if (!direct_vis)
			var/list/order = limb_order(facing)
			held.layer = part_layer("[s]_held", order.Find("[s]_held"))
		var/list/hold = (s in strapped) ? limb_picture_middle(I, look, joints.icon_size) : limb_picture_hold(I, look, joints.hand_x(s, look), joints.fist_y, joints.icon_size)
		if (!hold)
			if (old_holds?[s])
				holds_changed = TRUE
			struck["[s]_held"] = 0
			continue
		var/list/new_hold = held_over(s) ? list(-hold[1], hold[2]) : hold
		var/list/old_hold = old_holds?[s]
		var/moved_hold = !old_hold || old_hold[1] != new_hold[1] || old_hold[2] != new_hold[2]
		if (moved_hold)
			holds_changed = TRUE
		holds[s] = new_hold
		if (!away && held.alpha && (struck["[s]_held"] == 0 || moved_hold))
			// Just taken up or hold shifted: into the hand, wherever the arm is.
			struck_exact = FALSE
			if (!at)
				at = pose_matrices(pose)
			if (at["[s]_held"])
				place_piece(held, "[s]_held", at["[s]_held"])
	if (alpha_changed || holds_changed)
		struck_exact = FALSE
	place_more()
	if (sync && (alpha_changed || holds_changed || length(holds) || pieces.len > 16))
		sync_pieces()
	if (notify && has_active_betweens())
		tell("held")

/// Returns list(x, y) of where the handle of what hand s holds is in a pose made of the joint matrices in at, or null when it holds nothing.
/obj/effect/limb_rig/proc/held_at(s, list/at)
	var/list/hold = holds?[s]
	var/matrix/M = at["[s]_held"]
	return hold && M ? limb_put(M, held_over(s) ? -hold[1] : hold[1], hold[2]) : null

/// Finds the holds again as something begins or ends that turns held pictures over, for every side the body is seen from.
/obj/effect/limb_rig/proc/held_again()
	for (var/obj/effect/limb_rig/R in rigs())
		R.held_turned()

/// Finds the holds again, and puts what is held in the hands at once if its picture was turned over or back.
/obj/effect/limb_rig/proc/held_turned()
	var/obj/effect/limb_piece/R = pieces["r_held"]
	var/obj/effect/limb_piece/L = pieces["l_held"]
	var/was_r = R.dir
	var/was_l = L.dir
	note_holds()
	if (was_r == R.dir && was_l == L.dir)
		return
	var/list/at = pose_matrices(pose)
	if (was_r != R.dir && R.alpha && at["r_held"])
		place_piece(R, "r_held", at["r_held"])
	if (was_l != L.dir && L.alpha && at["l_held"])
		place_piece(L, "l_held", at["l_held"])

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
	ensure_sources()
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
		if (R.low && turn(new_dir, R.by) != R.facing)
			R.seat_to(turn(new_dir, R.by))
		R.face(turn(new_dir, R.by))
		if (settled)
			R.settle()

/// Returns the pieces of a body that faces new_dir, the farthest first.
/proc/limb_order(new_dir)
	var/static/list/order_n = null
	var/static/list/order_e = null
	var/static/list/order_w = null
	var/static/list/order_s = null
	switch (new_dir)
		if (NORTH)
			if (!order_n)
				order_n = list("r_held", "l_held", "r_fore", "l_fore", "r_upper", "l_upper", "r_thigh", "l_thigh", "r_shin", "l_shin", "fill", "torso", "l_skirt", "r_skirt", "head", "gear")
			return order_n
		if (EAST)
			if (!order_e)
				order_e = list("l_thigh", "l_shin", "l_held", "l_upper", "l_fore", "r_thigh", "r_shin", "fill", "torso", "l_skirt", "r_skirt", "head", "gear", "r_upper", "r_fore", "r_held")
			return order_e
		if (WEST)
			if (!order_w)
				order_w = list("r_thigh", "r_shin", "r_held", "r_upper", "r_fore", "l_thigh", "l_shin", "fill", "torso", "r_skirt", "l_skirt", "head", "gear", "l_upper", "l_fore", "l_held")
			return order_w
	if (!order_s)
		order_s = list("r_thigh", "l_thigh", "r_shin", "l_shin", "fill", "torso", "l_skirt", "r_skirt", "head", "gear", "r_upper", "l_upper", "r_fore", "l_fore", "r_held", "l_held")
	return order_s

/// Returns the held pieces, as piece = "r" or "l".
/proc/limb_held_parts()
	var/static/list/parts = list("r_held" = "r", "l_held" = "l")
	return parts

/// Returns the layer of a piece at place i of limb_order(), for a rig that isn't drawn directly.
/obj/effect/limb_rig/proc/part_layer(part, i)
	var/s = limb_held_parts()[part]
	return base_layer + (s && held_rests(s) ? LIMB_HELD_TOP : i) * 0.0001

/// Turns the body on this side only: picks the masks, the pictures and which pieces lie in front.
/obj/effect/limb_rig/proc/face(new_dir)
	if (new_dir == face_due)
		face_due = null
	var/same_facing = new_dir == facing
	var/new_layer = body_layer()
	if (hung && faced_once && !face_dirty && same_facing && new_layer == base_layer)
		var/between = has_active_betweens()
		if (between || held_images?["r"] || held_images?["l"] || length(holds) || pieces.len > 16)
			note_holds(TRUE, FALSE)
		if (between)
			tell("face")
		return
	facing = new_dir
	base_layer = new_layer
	if (!hung)
		face_dirty = TRUE
		var/between = has_active_betweens()
		if (between || held_images?["r"] || held_images?["l"] || length(holds) || pieces.len > 16)
			note_holds(FALSE, FALSE)
		if (between)
			tell("face")
		return
	face_dirty = FALSE
	faced_once = TRUE
	if (!direct_vis)
		if (layer != base_layer)
			layer = base_layer
		shadow.layer = base_layer - 0.001
	// The client turns these with the map.
	var/drawn = turn(new_dir, -by)
	if (source)
		source.dir = drawn
	if (bare_source)
		bare_source.dir = drawn
	if (plain_source)
		plain_source.dir = drawn
	var/list/order = limb_order(new_dir)
	var/is_side = new_dir & (EAST | WEST)
	var/far_skirt = new_dir == EAST ? "l_skirt" : (new_dir == WEST ? "r_skirt" : null)
	for (var/i = 1 to order.len)
		var/part = order[i]
		var/obj/effect/limb_piece/P = pieces[part]
		if (part != "r_held" && part != "l_held") // note_holds() turns those
			P.dir = drawn
		if (!direct_vis)
			P.layer = part_layer(part, i)
		// Side on, the far arm and leg are copies of the near ones, a little darker, and so is the far half of a skirt.
		P.color = is_side && i <= 5 && P.mask ? "#c4c4c4" : (part == far_skirt ? "#dcdcdc" : null)
	cut()
	note_holds(FALSE, FALSE) // also calls place_more() with updated piece layers
	sync_pieces()
	if (has_active_betweens())
		tell("face")

// ---- Poses ----

/// Who and pose = joint name = transform.
var/global/list/limb_poses_kept = null
/// Who, pose, next pose and easing = joint name = list of list(transform, share of the time), one for a piece that goes straight there.
var/global/list/limb_moves_kept = null
/// Cached tracks list -> list of only the joint names whose transform actually changes during that move.
var/global/list/limb_tracks_moving = null

// Working out a move costs far more than showing it, and a crowd makes the same few
// moves again and again, so poses and moves are kept and shared by everybody.
/// Returns the poses worked out so far, forgetting the older half when there are very many.
/proc/limb_kept_poses()
	LAZYINITLIST(limb_poses_kept)
	if (limb_poses_kept.len > LIMB_KEPT_MOST)
		limb_poses_kept.Cut(1, LIMB_KEPT_MOST / 2)
	return limb_poses_kept

/// Returns the moves worked out so far, forgetting the older half when there are very many.
/proc/limb_kept_moves()
	LAZYINITLIST(limb_moves_kept)
	if (limb_moves_kept.len > LIMB_KEPT_MOST)
		limb_moves_kept.Cut(1, LIMB_KEPT_MOST / 2)
	return limb_moves_kept

/// Returns joint name = transform for a pose, for the way the body faces. The list is shared: nobody may change it.
/obj/effect/limb_rig/proc/pose_matrices(list/P)
	var/key = pose_holder_key(P)
	if (!key)
		return work_out_pose(P)
	var/pkey
	if (P == pose_key_for && !isnull(pose_key))
		pkey = pose_key
	else
		pkey = limb_pose_key(P)
		if (P == pose)
			pose_key = pkey
			pose_key_for = P
	key += pkey
	var/list/kept = limb_kept_poses()
	return kept[key] || (kept[key] = work_out_pose(P))

/// Works out joint name = transform for a pose.
/obj/effect/limb_rig/proc/work_out_pose(list/P)
	var/datum/limb_joints/J = joints
	var/side = facing & (EAST | WEST)
	var/mirror = (facing == NORTH || facing == WEST) ? -1 : 1
	var/mid = side ? 0 : J.middle
	var/sign_r = side ? -mirror : mirror
	var/sign_l = -mirror
	var/list/out = list()
	var/sway = P["hip"]
	var/hip_foot = J.hip_y - J.foot_y
	var/knee_hip = J.knee_y - J.hip_y
	var/foot_knee = J.foot_y - J.knee_y
	var/sway_turn = sway ? arcsin(max(-0.9, min(0.9, sway / hip_foot))) : 0
	var/steady = P["steady"]
	var/spin = P["spin"]
	var/has_spin = (spin % 360) != 0

	// Right leg
	var/r_hip_x = side ? -J.hip_back * mirror : mid - J.hip_out * mirror
	var/r_thigh = sign_r * P["r_leg"] + sway_turn
	var/r_shin = r_thigh + sign_r * P["r_knee"]
	var/r_len = 1 - P["r_short"] / hip_foot
	if (steady == 1)
		r_len *= min(1.12, 1 / max(0.8, cos(r_thigh)))
	var/r_tlen = side ? r_len : r_len + P["r_lift"] / knee_hip
	var/r_kdist = knee_hip * r_tlen
	var/r_kx = r_kdist * sin(r_thigh) + r_hip_x + sway
	var/r_ky = r_kdist * cos(r_thigh) + J.hip_y
	var/r_fdist = foot_knee * r_len
	var/r_fx = r_kx + r_fdist * sin(r_shin)
	var/r_fy = r_ky + r_fdist * cos(r_shin)

	// Left leg
	var/l_hip_x = side ? -J.hip_back * mirror : mid + J.hip_out * mirror
	var/l_thigh = sign_l * P["l_leg"] + sway_turn
	var/l_shin = l_thigh + sign_l * P["l_knee"]
	var/l_len = 1 - P["l_short"] / hip_foot
	if (steady == 1)
		l_len *= min(1.12, 1 / max(0.8, cos(l_thigh)))
	var/l_tlen = side ? l_len : l_len + P["l_lift"] / knee_hip
	var/l_kdist = knee_hip * l_tlen
	var/l_kx = l_kdist * sin(l_thigh) + l_hip_x + sway
	var/l_ky = l_kdist * cos(l_thigh) + J.hip_y
	var/l_fdist = foot_knee * l_len
	var/l_fx = l_kx + l_fdist * sin(l_shin)
	var/l_fy = l_ky + l_fdist * cos(l_shin)

	var/low = min(r_fy, l_fy)
	var/drop = steady ? 0 : (J.foot_y - low) * (1 - P["float"])
	var/list/ends = has_spin ? list(
		list(r_fx, r_fy + drop), list(r_kx, r_ky + drop),
		list(l_fx, l_fy + drop), list(l_kx, l_ky + drop)) : null

	out["r_thigh"] = limb_joint_matrix_xy(r_hip_x, J.hip_y, r_hip_x + sway, J.hip_y + drop, r_thigh, 1, max(0.2, r_tlen))
	out["r_shin"] = limb_joint_matrix_xy(r_hip_x, J.knee_y, r_kx, r_ky + drop, r_shin, P["r_lift"] && !side ? max(1, r_len) : 1, r_len)
	out["l_thigh"] = limb_joint_matrix_xy(l_hip_x, J.hip_y, l_hip_x + sway, J.hip_y + drop, l_thigh, 1, max(0.2, l_tlen))
	out["l_shin"] = limb_joint_matrix_xy(l_hip_x, J.knee_y, l_kx, l_ky + drop, l_shin, P["l_lift"] && !side ? max(1, l_len) : 1, l_len)

	var/waist_x = mid + sway
	var/waist_y = J.waist_y + drop
	var/lean = P["lean"]
	var/lean_sin = sin(lean)
	var/lean_cos = cos(lean)
	// A full chest is higher from the waist up. Side on it also comes forward, and the back stays where it is.
	var/breath = P["breath"]
	var/swell_x = side ? 1 + LIMB_BREATH_DEEP * breath : 1
	var/swell_y = 1 + LIMB_BREATH_LIFT * breath / (J.shoulder_y - J.waist_y)
	var/back = breath && side ? -J.shoulder_back * mirror : 0
	out["torso"] = limb_joint_matrix_xy(mid + back, J.waist_y, waist_x + back * lean_cos, waist_y - back * lean_sin, lean, swell_x, swell_y)
	out["fill"] = out["torso"]

	// A skirt is drawn twice, one over each leg: the waist stays put and the hem goes the way that leg does, so a stride spreads it.
	// From the front it goes as far down the screen as the leg, which would show a gap under it otherwise.
	if (hem)
		var/base_hang = tan(lean * 0.3 + P["swish"])
		var/flare_scale = 1 + P["flare"] * 0.35
		// Folded down on the ground it is lower and spreads less far.
		var/fold = 1 - P["gather"]
		var/skirt_mul = (wide ? 0.3 : 0.9) * (0.6 + 0.4 * fold)
		var/r_slope = (r_hip_x + sway - r_kx) / max(2, J.hip_y - r_ky)
		if (hem > J.long_hem)
			r_slope = (r_slope + (r_hip_x + sway - r_fx) / max(4, J.hip_y - r_fy)) / 2
		var/r_sh = base_hang + max(-0.8, min(0.8, r_slope)) * skirt_mul
		var/r_fall = side ? fold : fold * max(1, r_len)
		out["r_skirt"] = matrix(flare_scale, r_sh, waist_x - flare_scale * mid - r_sh * J.waist_y, 0, r_fall, drop + (1 - r_fall) * J.waist_y)
		var/l_slope = (l_hip_x + sway - l_kx) / max(2, J.hip_y - l_ky)
		if (hem > J.long_hem)
			l_slope = (l_slope + (l_hip_x + sway - l_fx) / max(4, J.hip_y - l_fy)) / 2
		var/l_sh = base_hang + max(-0.8, min(0.8, l_slope)) * skirt_mul
		var/l_fall = side ? fold : fold * max(1, l_len)
		out["l_skirt"] = matrix(flare_scale, l_sh, waist_x - flare_scale * mid - l_sh * J.waist_y, 0, l_fall, drop + (1 - l_fall) * J.waist_y)

	var/neck_dy = (J.neck_y - J.waist_y) * swell_y
	var/neck_x = neck_dy * lean_sin + waist_x
	var/neck_y = neck_dy * lean_cos + waist_y
	var/head_ang = lean + P["head"]
	if (has_spin)
		var/crown_dy = J.crown_y - J.neck_y
		ends += list(list(neck_x + crown_dy * sin(head_ang), neck_y + crown_dy * cos(head_ang)))
	out["head"] = limb_joint_matrix_xy(mid, J.neck_y, neck_x, neck_y - P["nod"], head_ang)

	var/list/fists = list()
	// Shoulders turned against the hips: side on one goes forward and the other back, from the front they come nearer to each other.
	var/twist = P["twist"]
	var/sh_ahead = twist && side ? J.shoulder_out * sin(twist) * mirror : 0
	var/sh_wide = twist && !side ? cos(twist) : 1
	var/sh_hand = J.shoulder_y - J.hand_y
	var/sh_dy = (J.shoulder_y - J.waist_y) * swell_y
	var/el_sh = J.elbow_y - J.shoulder_y
	var/hand_el = J.hand_y - J.elbow_y
	var/fist_el = J.fist_y - J.elbow_y
	var/static/list/arm_sides = null
	if (!arm_sides)
		arm_sides = list("r", "l")
	for (var/s in arm_sides)
		var/sgn = s == "r" ? sign_r : sign_l
		var/shoulder_x = side ? -J.shoulder_back * mirror : mid + (s == "r" ? -J.shoulder_out : J.shoulder_out) * mirror
		var/elbow_x = J.hand_x(s, facing)
		var/length = 1 - P["[s]_ashort"] / sh_hand
		var/fore_length = length
		var/upper = lean + sgn * P["[s]_arm"]
		var/fore = upper + sgn * P["[s]_elbow"]
		var/raised = side ? 0 : abs(P["[s]_ahead"]) + abs(P["[s]_bend"])
		if (raised)
			var/list/seen = limb_arm_seen(P["[s]_arm"], P["[s]_elbow"], P["[s]_ahead"], P["[s]_bend"], facing == SOUTH)
			if (facing == NORTH && cos(seen[2]) < 0 && P["[s]_elbow"] < 20 && !P["r_aim"] && !P["l_aim"] && !P["x"] && !P["y"])
				// From behind a hand held before the chest would show as a scrap over the shoulder. It is drawn level with the elbow, unless it is on a handle or a thing.
				var/hand_far = (fist_el + hand_el) / 2 * seen[4]
				var/hand_up = el_sh * seen[3] * cos(seen[1]) + hand_far * cos(seen[2])
				if (hand_up > -2.2 && hand_up < 1.5 && -el_sh * seen[3] * sin(seen[1]) - hand_far * sin(seen[2]) < 2.5)
					var/raise = min(P["[s]_ahead"], 45)
					seen = limb_arm_seen(P["[s]_arm"], P["[s]_elbow"], raise, min(P["[s]_bend"], 72 - raise), FALSE)
			upper = lean + sgn * seen[1]
			fore = lean + sgn * seen[2]
			fore_length *= seen[4]
			length *= seen[3]
		var/sh_dx = (shoulder_x - mid) * sh_wide + (s == "l" ? sh_ahead : -sh_ahead)
		var/sx = sh_dx * lean_cos + sh_dy * lean_sin + waist_x
		var/sy = sh_dy * lean_cos - sh_dx * lean_sin + waist_y
		out["[s]_upper"] = limb_joint_matrix_xy(shoulder_x, J.shoulder_y, sx, sy, upper, 1, length)
		var/el_dx = elbow_x - shoulder_x
		var/el_dy = el_sh * length
		var/us = sin(upper)
		var/uc = cos(upper)
		var/ex = el_dx * uc + el_dy * us + sx
		var/ey = el_dy * uc - el_dx * us + sy
		out["[s]_fore"] = limb_joint_matrix_xy(elbow_x, J.elbow_y, ex, ey, fore, 1, fore_length)
		var/fs = sin(fore)
		var/fc = cos(fore)
		var/fist_dy = fist_el * fore_length
		var/fx = fist_dy * fs + ex
		var/fy = fist_dy * fc + ey
		fists[s] = list(fx, fy)
		if (has_spin)
			var/hand_dy = hand_el * fore_length
			ends += list(list(sx, sy), list(hand_dy * fs + ex, hand_dy * fc + ey))
		if (grip < 0)
			out["[s]_held"] = out["torso"]
			continue
		var/list/hold = holds?[s]
		if (!hold)
			continue
		// At rest it hangs where the standing picture has it, and is in the hand once the arm has moved a little.
		var/apart = max(0, 1 - (abs(P["[s]_arm"]) + abs(P["[s]_elbow"]) + raised) / 40)
		var/matrix/held
		if (s in strapped)
			// It stays upright, its middle on the forearm, wherever the arm goes.
			var/st_dx = (hold[1] - elbow_x) * apart
			var/st_dy = fist_el * (1 - apart) + (hold[2] - J.elbow_y) * apart
			held = limb_joint_matrix_xy(hold[1], hold[2], ex + st_dx * fc + st_dy * fs, ey + st_dy * fc - st_dx * fs, 0)
		else
			var/turn = held_turn(s, P, fore, sgn)
			var/tx = fx + (hold[1] - elbow_x) * apart
			var/ty = fy + (hold[2] - J.fist_y) * apart
			held = P["[s]_aim"] ? held_pointed(s, hold, list(tx, ty), turn, P["[s]_aim"], P["[s]_angle"], sgn, P["[s]_slide"]) : limb_joint_matrix_xy(hold[1], hold[2], tx, ty, turn)
		if (held_over(s))
			// Flip left-to-right before applying held (same as matrix(-1, 0, 0, 0, 1, 0) * held).
			held.a = -held.a
			held.d = -held.d
		out["[s]_held"] = held
	more_joints(out, fists)
	// The whole body: turned about the waist, then set down so that whatever is lowest touches the ground.
	var/squash = P["squash"]
	var/hop = P["hop"]
	if (!has_spin && !squash && !hop)
		out["body"] = matrix()
		return out
	var/ground = J.foot_y
	if (has_spin)
		var/sp_s = sin(spin)
		var/sp_c = cos(spin)
		ground = 1000
		for (var/list/end as anything in ends)
			var/ed_y = (end[2] - waist_y) * sp_c - (end[1] - waist_x) * sp_s + waist_y
			if (ed_y < ground)
				ground = ed_y
	ground += (J.foot_y - ground) * P["float"]
	if (!has_spin && !squash)
		out["body"] = matrix(1, 0, 0, 0, 1, J.foot_y - ground + hop)
		return out
	var/matrix/whole = matrix()
	whole.Translate(-waist_x, -waist_y)
	if (has_spin)
		whole.Turn(spin)
	whole.Translate(waist_x, waist_y - ground)
	if (squash)
		whole.Scale(1 + squash * 0.6, 1 - squash)
	whole.Translate(0, J.foot_y + hop)
	out["body"] = whole
	return out

/// Returns the pose now with one half of the body, "upper" or "lower", from another pose.
/obj/effect/limb_rig/proc/half_pose(list/target, half)
	var/static/list/upper = limb_upper_numbers()
	var/list/P = half == "upper" ? pose.Copy() : target.Copy()
	var/list/arms = half == "upper" ? target : pose
	for (var/k in upper)
		var/v = arms[k]
		if (!isnull(v) || !isnull(P[k]))
			P[k] = v
	if (!seat_pose || !low || target == seat_pose)
		return P
	var/lies = limb_floor_lies(low)
	if (half != "upper")
		if (lies)
			P["lean"] = target["lean"]
			P["head"] = target["head"]
		return P
	// An arm with nothing to do stays where it rests, under the head or on the ground. One who lounges leans on an elbow unless both hands are wanted.
	var/arms_rest = 0
	for (var/s in list("r", "l"))
		var/leans_on = s == "l" && low == "lounging" && max(abs(target["l_arm"]), abs(target["l_ahead"])) <= max(abs(target["r_arm"]), abs(target["r_ahead"]))
		if (!leans_on && !limb_arm_idle(target, s))
			continue
		arms_rest++
		for (var/k in list("arm", "elbow", "ashort", "ahead", "bend"))
			P["[s]_[k]"] = seat_pose["[s]_[k]"]
	// Whoever lies down does things lying, and nobody sits up for a breath.
	if (lies || arms_rest == 2)
		P["lean"] = seat_pose["lean"]
		P["head"] = seat_pose["head"] + target["head"]
	return P

/// TRUE when an arm, "r" or "l", hangs at rest in a pose, but for a breath or a shift of the weight.
/proc/limb_arm_idle(list/pose, s)
	return abs(pose["[s]_arm"]) <= 12 && abs(pose["[s]_elbow"]) <= 12 && abs(pose["[s]_ahead"]) <= 12 && abs(pose["[s]_bend"]) <= 12

/// The numbers of a pose that belong to the trunk, the head and the arms.
/proc/limb_upper_numbers()
	var/static/list/numbers = list("lean", "head", "nod", "tip", "twist", "r_arm", "r_elbow", "l_arm", "l_elbow", "r_ashort", "l_ashort", "r_aim", "l_aim", "r_angle", "l_angle", "r_slide", "l_slide", "r_ahead", "l_ahead", "r_bend", "l_bend", "breath")
	return numbers

/// Moves the pieces to one pose for every side the body is seen from.
/obj/effect/limb_rig/proc/strike_all(list/target, time, kind, only = null)
	for (var/obj/effect/limb_rig/R in rigs())
		R.strike(target, time, kind, only)

/// Moves every piece from the last pose to a new one over time (tenths of a second), or only the "upper" or "lower" half of the body. A null target holds the pose.
/obj/effect/limb_rig/proc/strike(list/target, time, kind, only = null)
	if (!target)
		if (!loop_running && (cuts_due || (!cut_up && outfit && outfit.is_ready())) && (world.time >= moving_until || (is_picture && !direct_vis)))
			show_cuts_now()
		return
	if (only)
		target = half_pose(target, only)
	if (unseen)
		if (mode == LIMBS_ROUTINE)
			if (!loop_running && (cuts_due || (!cut_up && outfit && outfit.is_ready())))
				show_cuts_now()
			pose = target // the routine keeps its time
			pose_key = null
			pose_key_for = null
			return
		catch_up()
	var/was_loop = loop_running
	if (!hung)
		struck_exact = FALSE
		if (!only)
			loop_running = FALSE
			moving_until = world.time + time
		else
			moving_until = max(moving_until, world.time + time)
		var/list/from_u = pose
		if (abs(from_u["spin"]) >= 360)
			from_u = pose.Copy()
			from_u["spin"] %= 360
		from_u = limb_arms_near(from_u, target)
		if (has_active_betweens())
			tell("strike", list(from_u, target, time, kind, only))
		move_now = list(from_u, target, time, kind, world.time)
		if (pose != target)
			pose = target
			pose_key = null
			pose_key_for = null
		return
	// Before this move's animates, so the pieces start it with their new pictures:
	// a whole-body move restarts every piece; half of one only when the rest stands still.
	if (!only || (!loop_running && world.time >= moving_until))
		if (cuts_due)
			show_due_cuts()
		else if (!cut_up && outfit && outfit.is_ready())
			show_cuts_now()
	if (!only)
		loop_running = FALSE
		moving_until = world.time + time
	else
		moving_until = max(moving_until, world.time + time)
		struck_exact = FALSE
		struck_pose = null
	var/list/from = pose
	var/spun = abs(from["spin"]) >= 360
	// A finished flip starts the next move from upright instead of unwinding.
	if (spun)
		from = pose.Copy()
		from["spin"] %= 360
	var/list/near = limb_arms_near(from, target)
	if (near != from)
		from = near
		spun = TRUE
	if (has_active_betweens())
		tell("strike", list(from, target, time, kind, only))
	move_now = list(from, target, time, kind, world.time)
	// Hold step: every piece is already at target.
	if (!only && !was_loop && !spun && struck_exact && from == struck_pose && from == target && struck.len)
		if (!from["hop"] && shadow_shown)
			sync_shadow(FALSE)
		return
	var/from_key = (!spun && from == pose_key_for && !isnull(pose_key)) ? pose_key : limb_pose_key(from)
	var/target_key = from == target ? from_key : limb_pose_key(target)
	var/holder = pose_holder_key(from, target)
	var/list/tracks
	if (holder)
		var/key = "[holder][from_key]>[target_key] [kind]"
		var/list/kept = limb_kept_moves()
		tracks = kept[key] || (kept[key] = work_out_move(from, target, kind))
	else
		tracks = work_out_move(from, target, kind)
	var/watching = !by && core_hooks().limb_tracks_watched()
	if (watching && direct_vis)
		to_direct(FALSE)
	var/only_upper = only == "upper"
	var/merged_head = cut_up && outfit?.headgear
	var/list/moving = (!watching && !only && !was_loop && !spun && struck_exact && from == struck_pose && pieces.len == 16) ? limb_tracks_moving?[tracks] : null
	if (moving)
		for (var/joint in moving)
			if (joint == "body")
				var/list/btrack = tracks["body"]
				if (!btrack)
					continue
				var/btlen = btrack.len
				var/list/blast = btrack[btlen]
				var/matrix/bgoal = blast[1]
				var/matrix/bnow = struck["body"]
				if (btlen == 1 && bnow && (bnow == bgoal || (abs(bnow.a - bgoal.a) <= 0.0005 && abs(bnow.b - bgoal.b) <= 0.0005 && abs(bnow.c - bgoal.c) <= 0.03 && abs(bnow.d - bgoal.d) <= 0.0005 && abs(bnow.e - bgoal.e) <= 0.0005 && abs(bnow.f - bgoal.f) <= 0.03)))
					continue
				if (btlen == 1)
					switch (kind)
						if ("line")
							animate(body, transform = bgoal, time = time)
						if ("in")
							animate(body, transform = bgoal, time = time, easing = QUAD_EASING | EASE_IN)
						if ("out")
							animate(body, transform = bgoal, time = time, easing = QUAD_EASING | EASE_OUT)
						else
							animate(body, transform = bgoal, time = time, easing = SINE_EASING)
				else
					var/list/bstretch = btrack[1]
					animate(body, transform = bstretch[1], time = time * bstretch[2])
					for (var/i = 2 to btlen)
						bstretch = btrack[i]
						animate(transform = bstretch[1], time = time * bstretch[2])
				struck["body"] = bgoal
				continue
			var/obj/effect/limb_piece/P = active_pieces[joint]
			var/list/track = tracks[joint]
			if (!track)
				continue
			var/tlen = track.len
			var/list/last_stretch = track[tlen]
			var/matrix/goal = last_stretch[1]
			if (P)
				var/matrix/now = struck[joint]
				if (!(tlen == 1 && now && (now == goal || (abs(now.a - goal.a) <= 0.0005 && abs(now.b - goal.b) <= 0.0005 && abs(now.c - goal.c) <= 0.03 && abs(now.d - goal.d) <= 0.0005 && abs(now.e - goal.e) <= 0.0005 && abs(now.f - goal.f) <= 0.03))))
					if (tlen == 1)
						switch (kind)
							if ("line")
								animate(P, transform = goal, time = time, flags = P.turning)
							if ("in")
								animate(P, transform = goal, time = time, easing = QUAD_EASING | EASE_IN, flags = P.turning)
							if ("out")
								animate(P, transform = goal, time = time, easing = QUAD_EASING | EASE_OUT, flags = P.turning)
							else
								animate(P, transform = goal, time = time, easing = SINE_EASING, flags = P.turning)
					else
						var/list/stretch = track[1]
						animate(P, transform = stretch[1], time = time * stretch[2], flags = P.turning)
						for (var/i = 2 to tlen)
							stretch = track[i]
							animate(transform = stretch[1], time = time * stretch[2], flags = P.turning)
					struck[joint] = goal
			if (joint == "head")
				var/obj/effect/limb_piece/G = active_pieces["gear"]
				if (G)
					var/matrix/gnow = struck["gear"]
					if (!(tlen == 1 && gnow && (gnow == goal || (abs(gnow.a - goal.a) <= 0.0005 && abs(gnow.b - goal.b) <= 0.0005 && abs(gnow.c - goal.c) <= 0.03 && abs(gnow.d - goal.d) <= 0.0005 && abs(gnow.e - goal.e) <= 0.0005 && abs(gnow.f - goal.f) <= 0.03))))
						if (tlen == 1)
							switch (kind)
								if ("line")
									animate(G, transform = goal, time = time)
								if ("in")
									animate(G, transform = goal, time = time, easing = QUAD_EASING | EASE_IN)
								if ("out")
									animate(G, transform = goal, time = time, easing = QUAD_EASING | EASE_OUT)
								else
									animate(G, transform = goal, time = time, easing = SINE_EASING)
						else
							var/list/gstretch = track[1]
							animate(G, transform = gstretch[1], time = time * gstretch[2])
							for (var/i = 2 to tlen)
								gstretch = track[i]
								animate(transform = gstretch[1], time = time * gstretch[2])
						struck["gear"] = goal
	else
		for (var/part in active_pieces)
			var/obj/effect/limb_piece/P = active_pieces[part]
			if (only && limb_upper(P.joint) != only_upper)
				continue
			var/list/track = tracks[P.joint]
			if (!track)
				continue
			var/tlen = track.len
			var/list/last_stretch = track[tlen]
			var/matrix/goal = last_stretch[1]
			var/matrix/now = struck[part]
			if (tlen == 1 && now && (now == goal || (abs(now.a - goal.a) <= 0.0005 && abs(now.b - goal.b) <= 0.0005 && abs(now.c - goal.c) <= 0.03 && abs(now.d - goal.d) <= 0.0005 && abs(now.e - goal.e) <= 0.0005 && abs(now.f - goal.f) <= 0.03)))
				continue
			if (tlen == 1)
				switch (kind)
					if ("line")
						animate(P, transform = goal, time = time, flags = P.turning)
					if ("in")
						animate(P, transform = goal, time = time, easing = QUAD_EASING | EASE_IN, flags = P.turning)
					if ("out")
						animate(P, transform = goal, time = time, easing = QUAD_EASING | EASE_OUT, flags = P.turning)
					else
						animate(P, transform = goal, time = time, easing = SINE_EASING, flags = P.turning)
			else
				var/list/stretch = track[1]
				animate(P, transform = stretch[1], time = time * stretch[2], flags = P.turning)
				for (var/i = 2 to tlen)
					stretch = track[i]
					animate(transform = stretch[1], time = time * stretch[2], flags = P.turning)
			struck[part] = goal
			if (watching)
				on_track_played(part, track, time, kind)
				if (part == "torso" && cut_up)
					on_track_played("fill", track, time, kind)
				else if (part == "head" && merged_head)
					on_track_played("gear", track, time, kind)
		if (!holds["r"])
			struck["r_held"] = 0
		if (!holds["l"])
			struck["l_held"] = 0
		if (!hem)
			struck["r_skirt"] = 0
			struck["l_skirt"] = 0
		if (only_upper)
			pose = target
			pose_key = target_key
			pose_key_for = target
			return
		var/list/btrack = tracks["body"]
		if (btrack)
			var/btlen = btrack.len
			var/list/blast = btrack[btlen]
			var/matrix/bgoal = blast[1]
			var/matrix/bnow = struck["body"]
			if (!(btlen == 1 && bnow && (bnow == bgoal || (abs(bnow.a - bgoal.a) <= 0.0005 && abs(bnow.b - bgoal.b) <= 0.0005 && abs(bnow.c - bgoal.c) <= 0.03 && abs(bnow.d - bgoal.d) <= 0.0005 && abs(bnow.e - bgoal.e) <= 0.0005 && abs(bnow.f - bgoal.f) <= 0.03))))
				if (btlen == 1)
					switch (kind)
						if ("line")
							animate(body, transform = bgoal, time = time)
						if ("in")
							animate(body, transform = bgoal, time = time, easing = QUAD_EASING | EASE_IN)
						if ("out")
							animate(body, transform = bgoal, time = time, easing = QUAD_EASING | EASE_OUT)
						else
							animate(body, transform = bgoal, time = time, easing = SINE_EASING)
				else
					var/list/bstretch = btrack[1]
					animate(body, transform = bstretch[1], time = time * bstretch[2])
					for (var/i = 2 to btlen)
						bstretch = btrack[i]
						animate(transform = bstretch[1], time = time * bstretch[2])
				struck["body"] = bgoal
				if (watching)
					on_track_played("body", btrack, time, kind)
	if (!only)
		struck_exact = TRUE
		struck_pose = target
	var/from_hop = from["hop"] || 0
	var/target_hop = target["hop"] || 0
	if (target_hop > 3)
		sync_shadow(TRUE)
		animate(shadow, alpha = 90, transform = matrix() * max(0.5, 1 - target_hop * 0.012), time = time)
	else if (from_hop || target_hop)
		if (shadow_shown)
			animate(shadow, alpha = 0, transform = matrix() * max(0.5, 1 - target_hop * 0.012), time = time)
	else if (shadow_shown)
		sync_shadow(FALSE)
	var/from_x = from["x"] || 0
	var/from_y = from["y"] || 0
	var/target_x = target["x"] || 0
	var/target_y = target["y"] || 0
	if (from_x != target_x || from_y != target_y)
		animate(src, pixel_w = target_x, pixel_z = target_y, time = time)
	if (!direct_vis)
		var/want_layer = base_layer + pose_depth(target) * 0.0001
		if (layer != want_layer)
			layer = want_layer
	pose = target
	pose_key = target_key
	pose_key_for = target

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
	pixel_w = pose["x"] || 0
	pixel_z = pose["y"] || 0
	var/hop = pose["hop"] || 0
	if (hop > 3)
		sync_shadow(TRUE)
		animate(shadow)
		shadow.alpha = 90
		shadow.transform = matrix() * max(0.5, 1 - hop * 0.012)
	else if (shadow_shown)
		animate(shadow)
		shadow.alpha = 0
		sync_shadow(FALSE)
	if (!direct_vis)
		var/want_layer = base_layer + pose_depth(pose) * 0.0001
		if (layer != want_layer)
			layer = want_layer

/// Works out joint name = list of list(transform, share of the time) for a move from one pose to another.
/obj/effect/limb_rig/proc/work_out_move(list/from, list/target, kind)
	return limb_tracks(pose_matrices(from), move_stages(from, target, kind, limb_move_steps(from, target, kind)), kind)

/// Returns how many steps a move is worked out in.
/proc/limb_move_steps(list/from, list/target, kind)
	var/widest = max(
		abs(target["spin"] - from["spin"]),
		abs(target["r_arm"] - from["r_arm"]),
		abs(target["r_arm"] + target["r_elbow"] - from["r_arm"] - from["r_elbow"]),
		abs(target["l_arm"] - from["l_arm"]),
		abs(target["l_arm"] + target["l_elbow"] - from["l_arm"] - from["l_elbow"]),
		abs(target["r_ahead"] - from["r_ahead"]),
		abs(target["r_ahead"] + target["r_bend"] - from["r_ahead"] - from["r_bend"]),
		abs(target["l_ahead"] - from["l_ahead"]),
		abs(target["l_ahead"] + target["l_bend"] - from["l_ahead"] - from["l_bend"]),
		abs(target["r_leg"] - from["r_leg"]),
		abs(target["r_leg"] + target["r_knee"] - from["r_leg"] - from["r_knee"]),
		abs(target["l_leg"] - from["l_leg"]),
		abs(target["l_leg"] + target["l_knee"] - from["l_leg"] - from["l_knee"]))
	. = max(kind == "line" ? 1 : ((kind == "whip" || kind == "follow") ? 8 : 4), round(widest / LIMB_TWEEN_DEGREES) + 1)
	// A step (feet_stepping()) needs its foot shown on the way up and down.
	if (. < 8 && (from["x"] != target["x"] || max(abs(target["r_leg"] - from["r_leg"]), abs(target["r_knee"] - from["r_knee"]), abs(target["l_leg"] - from["l_leg"]), abs(target["l_knee"] - from["l_knee"])) > 6))
		return 8

/// Returns list(how far a foot is from the hip, ahead side on or out to its own side from the front, how far below it) for one leg of a pose.
/obj/effect/limb_rig/proc/foot_of(list/P, s)
	var/leg = P["[s]_leg"]
	var/shin = leg + P["[s]_knee"]
	var/thigh = joints.hip_y - joints.knee_y
	var/low = joints.knee_y - joints.foot_y
	return list(thigh * sin(leg) + low * sin(shin), thigh * cos(leg) + low * cos(shin) - P["[s]_short"])

/// Returns the feet that take a step in a move between two poses, or null. A foot that is somewhere else afterwards would slide there over the ground:
/// it is lifted and set down instead, one after the other when both have to go. Each is list("r" or "l", from and to which share of the time it is off
/// the ground, where it is before and after, which way that counts on the screen, pixels it is lifted).
/obj/effect/limb_rig/proc/feet_stepping(list/from, list/target)
	if (from["r_leg"] == target["r_leg"] && from["l_leg"] == target["l_leg"] && from["r_knee"] == target["r_knee"] && from["l_knee"] == target["l_knee"] && from["x"] == target["x"])
		return null
	var/static/list/unlike = list("spin", "hop", "float", "squash", "gather")
	for (var/k in unlike)
		if (from[k] || target[k])
			return null
	// Those who climb or sit are not on their feet.
	if (from["steady"] == 2 || target["steady"] == 2)
		return null
	var/side = facing & (EAST | WEST)
	var/list/before = list("r" = foot_of(from, "r"), "l" = foot_of(from, "l"))
	var/list/after = list("r" = foot_of(target, "r"), "l" = foot_of(target, "l"))
	for (var/s in list("r", "l"))
		var/other = s == "r" ? "l" : "r"
		var/up_before = before[s][2] < before[other][2] - 1.5
		var/up_after = after[s][2] < after[other][2] - 1.5
		// One that is in the air all the while goes as it is written, and so does the one somebody stands on meanwhile.
		if (up_before && up_after)
			return null
		var/way = side ? (facing == EAST ? 1 : -1) : ((s == "r") == (facing == NORTH) ? 1 : -1)
		var/was = before[s][1] + way * from["x"]
		var/goes = after[s][1] + way * target["x"]
		var/far = abs(goes - was)
		if (far < 1.2)
			continue
		// The one that is up lands first or leaves last, and else the one with farther to go goes first.
		var/list/one = list(s, up_after ? 0.45 : 0, up_before ? 0.55 : 1, was, goes, way, min(1.8, 0.6 + far / 4))
		if (!.)
			. = list(one)
			continue
		var/list/two = .[1]
		if (up_before || (two[2] && !up_after) || (two[3] == 1 && !two[2] && !up_after && far > abs(two[5] - two[4])))
			. = list(one, two)
		else
			. += list(one)
		one = .[1]
		one[2] = 0
		one[3] = 0.55
		one = .[2]
		one[2] = 0.45
		one[3] = 1

/// Puts the legs of the pose at a share t of a move between two others where their steps have got to (feet_stepping()). A foot that is down stays where it is.
/obj/effect/limb_rig/proc/feet_step(list/P, list/from, list/target, list/stepping, t)
	var/side = facing & (EAST | WEST)
	var/thigh = joints.hip_y - joints.knee_y
	var/low = joints.knee_y - joints.foot_y
	var/x = from["x"] + (target["x"] - from["x"]) * t
	for (var/list/foot in stepping)
		var/s = foot[1]
		var/u = max(0, min(1, (t - foot[2]) / (foot[3] - foot[2])))
		var/up = sin(180 * u)
		u = (1 - cos(180 * u)) / 2
		var/at = foot[4] + (foot[5] - foot[4]) * u - foot[6] * x
		// The knee bends as the foot leaves the ground, and the thigh follows from where the foot is.
		var/knee = P["[s]_knee"]
		if (side)
			knee -= up * 40 * foot[7]
		else
			P["[s]_lift"] = P["[s]_lift"] + up * foot[7]
		var/far = sqrt(thigh * thigh + low * low + 2 * thigh * low * cos(knee))
		P["[s]_knee"] = knee
		P["[s]_leg"] = arcsin(max(-1, min(1, at / far))) - arctan(thigh + low * cos(knee), low * sin(knee))

/// Returns the pose a move to target starts from, with each arm counted the shorter way round. An arm raised past straight up comes down across the body, and hangs at 360 as it does at 0.
/proc/limb_arms_near(list/from, list/target)
	. = from
	var/static/list/arms = null
	if (!arms)
		arms = list("r_arm", "l_arm")
	for (var/k in arms)
		var/a = from[k]
		var/b = target[k]
		if ((a > 190 || b > 190) && abs(b - a) > 180)
			if (. == from)
				. = from.Copy()
			.[k] = a + (b > a ? 360 : -360)

/// Returns the pose so far along a move, 0 to 1.
/proc/limb_pose_between(list/from, list/target, t)
	. = list()
	for (var/k in from)
		var/a = from[k]
		var/b = target[k]
		if (a || b)
			.[k] = a + (b - a) * t
	for (var/k in target)
		if (!(k in from))
			var/b = target[k]
			if (b)
				.[k] = b * t

/// Returns joint name = transform after each step of a move.
/obj/effect/limb_rig/proc/move_stages(list/from, list/target, kind, steps)
	. = list()
	var/whipped = kind == "whip" || kind == "follow"
	var/list/stepping = feet_stepping(from, target)
	for (var/i = 1 to steps - 1)
		var/list/P = whipped ? limb_pose_whipped(from, target, i / steps, kind) : limb_pose_between(from, target, limb_ease(i / steps, kind))
		if (stepping)
			feet_step(P, from, target, stepping, i / steps)
		. += list(work_out_pose(P))
	. += list(pose_matrices(target))

/// Returns joint name = list of list(transform, share of the time) for a move from first through stages.
/proc/limb_tracks(list/first, list/stages, kind)
	var/steps = stages.len
	var/list/tracks = list()
	var/list/moving = list()
	var/list/last = stages[steps]
	for (var/joint in last)
		if (joint == "fill")
			continue
		var/list/track = list()
		if (limb_goes_straight(first[joint], stages, joint, kind, 1, steps))
			var/matrix/goal = last[joint]
			track += list(list(goal, 1))
			if (!limb_same_matrix(first[joint], goal))
				moving += joint
		else
			// As few straight stretches as follow the curve.
			var/matrix/at = first[joint]
			var/done = 0
			while (done < steps)
				var/upto = steps
				while (upto > done + 1 && !limb_goes_straight(at, stages, joint, "line", done + 1, upto))
					upto--
				var/list/stage = stages[upto]
				at = stage[joint]
				track += list(list(at, (upto - done) / steps))
				done = upto
			moving += joint
		tracks[joint] = track
	if (tracks["torso"])
		tracks["fill"] = tracks["torso"]
		if ("torso" in moving)
			moving += "fill"
	LAZYINITLIST(limb_tracks_moving)
	if (limb_tracks_moving.len > LIMB_KEPT_MOST * 2)
		limb_tracks_moving.Cut(1, LIMB_KEPT_MOST)
	limb_tracks_moving[tracks] = moving
	return tracks

/// Returns TRUE when a piece's path across `stages` from `from_idx` to `to_idx` is so nearly straight, or its turn so small, that one eased movement shows it.
/proc/limb_goes_straight(matrix/first, list/stages, joint, kind, from_idx = 1, to_idx = 0)
	if (!to_idx)
		to_idx = stages.len
	var/list/end = stages[to_idx]
	var/matrix/last = end[joint]
	if (!first || !last)
		return FALSE
	var/span = to_idx - from_idx + 1
	if (span <= 1)
		return TRUE
	var/fa = first.a
	var/fb = first.b
	var/fc = first.c
	var/fd = first.d
	var/fe = first.e
	var/ff = first.f
	var/da = last.a - fa
	var/db = last.b - fb
	var/dc = last.c - fc
	var/dd = last.d - fd
	var/de = last.e - fe
	var/df = last.f - ff
	var/linear = kind == "line"
	for (var/i = 1 to span - 1)
		var/list/stage = stages[from_idx + i - 1]
		var/matrix/M = stage[joint]
		var/t = linear ? (i / span) : limb_ease(i / span, kind)
		// The parts of a piece reach 16 pixels from its middle.
		if (abs(fc + dc * t - M.c) + 16 * (abs(fa + da * t - M.a) + abs(fb + db * t - M.b)) > LIMB_STRAY)
			return FALSE
		if (abs(ff + df * t - M.f) + 16 * (abs(fd + dd * t - M.d) + abs(fe + de * t - M.e)) > LIMB_STRAY)
			return FALSE
	return TRUE

/// Moves one piece through its transforms, unless it is where it should be already.
/obj/effect/limb_rig/proc/play_track(atom/movable/P, part, list/track, time, kind)
	var/tlen = track.len
	var/list/stretch = track[tlen]
	var/matrix/goal = stretch[1]
	var/matrix/now = struck[part]
	if (tlen == 1 && now && (now == goal || (now.a == goal.a && now.b == goal.b && now.c == goal.c && now.d == goal.d && now.e == goal.e && now.f == goal.f)))
		return
	if (tlen == 1)
		switch (kind)
			if ("line")
				animate(P, transform = goal, time = time)
			if ("in")
				animate(P, transform = goal, time = time, easing = QUAD_EASING | EASE_IN)
			if ("out")
				animate(P, transform = goal, time = time, easing = QUAD_EASING | EASE_OUT)
			else
				animate(P, transform = goal, time = time, easing = SINE_EASING)
	else
		var/list/first_stretch = track[1]
		animate(P, transform = first_stretch[1], time = time * first_stretch[2])
		for (var/i = 2 to tlen)
			first_stretch = track[i]
			animate(transform = first_stretch[1], time = time * first_stretch[2])
	struck[part] = goal
	if (!by && core_hooks().limb_tracks_watched())
		on_track_played(part, track, time, kind)

/// Returns TRUE when two transforms are the same. Either may be missing.
/proc/limb_same_matrix(matrix/now, matrix/goal)
	return now && goal && (now == goal || (now.a == goal.a && now.b == goal.b && now.c == goal.c && now.d == goal.d && now.e == goal.e && now.f == goal.f))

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
	if (!by && core_hooks().limb_tracks_watched())
		on_piece_placed(part, at)

/// Puts every piece at the last pose at once, after a turn.
/obj/effect/limb_rig/proc/settle()
	if (hung)
		var/list/at = pose_matrices(pose)
		var/watching = !by && core_hooks().limb_tracks_watched()
		if (watching && direct_vis)
			to_direct(FALSE)
		var/merged_head = cut_up && outfit?.headgear
		var/still_idle = !loop_running && world.time >= moving_until
		for (var/part in active_pieces)
			var/obj/effect/limb_piece/P = active_pieces[part]
			var/matrix/M = at[P.joint]
			if (!M)
				continue
			if (still_idle && limb_same_matrix(struck[part], M))
				continue
			animate(P)
			P.transform = M
			struck[part] = M
			if (watching)
				on_piece_placed(part, M)
				if (part == "torso" && cut_up)
					on_piece_placed("fill", M)
				else if (part == "head" && merged_head)
					on_piece_placed("gear", M)
		if (!holds["r"])
			struck["r_held"] = 0
		if (!holds["l"])
			struck["l_held"] = 0
		if (!hem)
			struck["r_skirt"] = 0
			struck["l_skirt"] = 0
		var/matrix/B = at["body"]
		if (!(still_idle && limb_same_matrix(struck["body"], B)))
			animate(body)
			body.transform = B
			struck["body"] = B
			if (watching)
				on_piece_placed("body", B)
		struck_exact = TRUE
		struck_pose = pose
	else
		struck_exact = FALSE
		struck_pose = null
	moving_until = 0
	loop_running = FALSE
	move_now = null
	show_due_cuts()
	if (has_active_betweens())
		tell("settle")

// ---- What the limbs do ----

/// Starts something new: ends what went on before and returns the run number, which stays the rig's while this goes on.
/obj/effect/limb_rig/proc/start(new_mode, hold = 1, new_wrist = null, datum/limb_routine/what = null)
	. = ++run
	breathing = FALSE
	group_pieces()
	end_routine()
	if (on_ground && !stays_on_ground(new_mode, what))
		leave_floor() // jumped up to do something else
	routine = what
	mode = new_mode
	grip = hold
	wrist = new_wrist
	held_again()

/// Brings the limbs to rest and a little later, unless something moves them first, breathes (limb_breath.dm) or drops the rig. Whoever rests on the ground goes on with that; leave_floor() first ends it.
/obj/effect/limb_rig/proc/rest(time = 1.5)
	set waitfor = FALSE
	if (low)
		settle_down(low, max(time, 2))
		return
	var/me = start(LIMBS_IDLE)
	strike_all(list(), time, "out")
	sleep(time)
	if (run != me || !owner)
		return
	if (world.time >= moving_until && !loop_running)
		show_due_cuts()
	held_again()
	for (var/left = linger, left > 0, left -= 1)
		if (run != me || !owner)
			return
		if (facing != limb_facing(owner.dir))
			face_all(limb_facing(owner.dir))
		sleep(1)
	if (run != me)
		return
	if (breathes())
		breathe()
	else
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
	/// Whether it leaves whoever rests on the ground there. Its poses are then made with limb_over_seat(pose, R.seat_pose).
	var/on_ground = FALSE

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
			var/seen_now = watched()
			for (var/obj/effect/limb_rig/R in rigs())
				if (!R.steps || i > R.steps.len)
					continue
				var/list/seen = R.steps[i]
				if (!seen_now)
					R.unseen = TRUE
				else if (R.unseen)
					R.catch_up()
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
#undef LIMB_HELD_TOP
#undef LIMB_BREATH_DEEP
#undef LIMB_BREATH_LIFT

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
	var/key = "hold-\ref[I.icon]-[I.icon_state]-[facing]-[hand_x]-[hand_y]-[I.pixel_x]-[I.pixel_y]-[size]"
	if (isnull(limb_icon_facts[key]))
		var/icon/held = icon(I.icon, I.icon_state, facing, 1)
		var/w = held.Width() || size
		var/h = held.Height() || size
		var/middle = (size + 1) / 2
		var/at_x = round(hand_x + middle - I.pixel_x)
		var/at_y = round(hand_y + middle - I.pixel_y)
		var/best = 1000
		var/list/found = list()
		for (var/ring = 0 to 12)
			if (ring * ring >= best)
				break
			for (var/dx = -ring to ring)
				var/tx = at_x + dx
				if (tx <= 0 || tx > w)
					continue
				for (var/dy = -ring to ring step (abs(dx) == ring ? 1 : max(1, ring * 2)))
					var/ty = at_y + dy
					var/far = dx * dx + dy * dy
					if (far < best && ty > 0 && ty <= h && held.GetPixel(tx, ty))
						best = far
						found = list(tx - middle + I.pixel_x, ty - middle + I.pixel_y)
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
	var/key = "middle-\ref[I.icon]-[I.icon_state]-[facing]-[I.pixel_x]-[I.pixel_y]-[size]"
	if (isnull(limb_icon_facts[key]))
		var/icon/held = icon(I.icon, I.icon_state, facing, 1)
		var/w = held.Width() || size
		var/h = held.Height() || size
		var/middle = (size + 1) / 2
		var/sum_x = 0
		var/sum_y = 0
		var/many = 0
		for (var/px = 1 to w)
			for (var/py = 1 to h)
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

/// Returns those of these images that cover both hands of somebody standing as a wide skirt does. The sleeves of plate armour or a sealed suit do not count: they go with the arms.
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
			var/covers = TRUE
			for (var/column in hand_columns)
				if (!garment.GetPixel(column, row) || !garment.GetPixel(column, row - wide_below))
					covers = FALSE
			limb_icon_facts[key] = covers
		if (limb_icon_facts[key])
			. += I
