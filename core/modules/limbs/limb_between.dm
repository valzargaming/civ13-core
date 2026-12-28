// Moving limbs seen from between two quarters (limb_views.dm has the quarters themselves).
//
// A character's icon has four ways and a pose is drawn for the front or for the side, so a rig shows one of four sides. A
// player whose view is turned by, say, 30 degrees sees something between two of them. That is put together from the rigs for
// the quarters next to it: each joint goes where the two place it in space, and the pieces' pictures are turned to that angle
// (limb_between_cuts.dm). Those two rigs go through every pose as always, so whatever moves the limbs need not know of this.
//
// The two are told apart from it by tell(): each says what it has just done, and once both have, the view does the same.
// The game asks for a view with seen_between(). It has none yet while the pictures are made and sent to the players, and none
// at all for somebody whose outfit can't be cut: the nearest quarter (seen_from()) is shown then.
//
// Somebody who stands still has no rig. They get one picture of the whole body and what they hold (/obj/effect/limb_still).

/// Tenths of a second an active view is kept after the last player looked from there.
#define LIMB_BETWEEN_KEPT 20
/// Tenths of a second a paused view is kept warm for in-place reuse across turns before deletion.
#define LIMB_BETWEEN_PAUSED_KEPT 100
/// Tenths of a second an outfit that nobody can see any more is still waited for.
#define LIMB_BETWEEN_PATIENCE 100
/// Most between-quarter moves kept before forgetting the older half.
#define LIMB_BETWEEN_MOVES_MOST 4000

/mob
	/// The pictures of this mob standing still, seen from between two quarters.
	var/tmp/list/limb_stills = null // owned
	/// Degrees past a quarter that pictures of its outfit are being waited for.
	var/tmp/list/limb_views_due = null
	/// world.time before which there is no use in trying to show this mob from between: its outfit can't be cut.
	var/tmp/limb_views_after = 0

/// Called when players who look from between two quarters may have to be shown something else: a view can be shown now that could not before, or one is gone. The game overrides it.
/mob/proc/limbs_view_changed()
	return

/// Returns the hidden picture (a render_target) of this mob for players whose map is turned by so many degrees, any number of them, or null when only the quarters can be shown now. The game calls it for as long as one of them looks. top is the degrees their client itself turns pictures by, and who a text of its own for each of them.
/mob/proc/limbs_seen_between(degrees, top = 0, who = null)
	var/atom/movable/V = limbs_between_view(degrees, top, who, FALSE)
	if (istype(V, /obj/effect/limb_between))
		var/obj/effect/limb_between/B = V
		if (B.direct_vis)
			B.direct_denied_at = world.time
			B.to_direct(FALSE)
		return B.render_target
	if (istype(V, /obj/effect/limb_still))
		var/obj/effect/limb_still/S = V
		if (S.direct_vis)
			S.direct_denied_at = world.time
			S.to_direct(FALSE)
		return S.render_target
	return null

/// Returns the view atom (/obj/effect/limb_between or /obj/effect/limb_still) of this mob for degrees, or null. With direct = TRUE it enters direct vis_contents mode when eligible.
/mob/proc/limbs_between_view(degrees, top = 0, who = null, direct = FALSE)
	degrees = ((degrees %% 360) + 360) %% 360
	var/past = degrees %% 90
	if (!past)
		return null
	if (limb_rig)
		return limb_rig.seen_between(degrees, top, who, direct)
	for (var/obj/effect/limb_still/S in limb_stills)
		if (S.by == degrees && (S.top == top || ((who in S.lookers) && limb_only_looker(S.lookers, who))))
			if (who)
				limbs_drop_other_stills(who, S)
			if (S.top != top)
				S.top = top
				S.face(TRUE)
			if (direct && S.can_direct())
				S.to_direct(TRUE)
			else if (!direct && S.direct_vis)
				S.direct_denied_at = world.time
				S.to_direct(FALSE)
			else if (!S.direct_vis && src)
				vis_contents |= S
			S.look(who)
			return S
	if ((past in limb_views_due) || world.time < limb_views_after)
		return null
	var/datum/core_hooks/hooks = core_hooks()
	var/mask_icon = hooks.limb_mask_icon(src)
	var/datum/limb_joints/joints = hooks.limb_joints(src)
	var/datum/limb_state/state = mask_icon && joints ? hooks.limb_state(src) : null
	if (!state)
		return null
	var/datum/limb_outfit/O = limb_outfit_of(state, joints.over_hands(state.skirts), mask_icon, joints, joints.hem_of(state.skirts))
	if (!O || O.whole)
		limb_views_after = world.time + LIMB_BETWEEN_PATIENCE
		return null
	var/icon = O.icon ? O.between_icon(past) : null
	if (!icon)
		limbs_wait_between(O, past)
		return null
	if (who && limb_stills)
		for (var/obj/effect/limb_still/S in limb_stills)
			if (S.outfit == O && (who in S.lookers) && limb_only_looker(S.lookers, who))
				limbs_drop_other_stills(who, S)
				S.retarget(degrees, top, icon, state, direct)
				S.look(who)
				return S
		limbs_drop_other_stills(who, null)
	var/obj/effect/limb_still/S = new(null, src, O, state, degrees, top, icon, direct)
	S.look(who)
	return S

/// Releases player who from any between-quarter view or still on this mob (e.g. when they return to a cardinal quarter).
/mob/proc/limbs_left_between(who)
	if (!who)
		return
	if (limb_rig?.betweens)
		for (var/obj/effect/limb_between/B as anything in limb_rig.betweens)
			if (!B.paused && B.lookers && (who in B.lookers))
				if (!limb_drop_looker(B.lookers, who))
					B.pause()
	if (limb_stills)
		limbs_drop_other_stills(who, null)

/mob/proc/limbs_drop_other_stills(who, obj/effect/limb_still/keep)
	for (var/obj/effect/limb_still/S in limb_stills?.Copy())
		if (S != keep && S.lookers && (who in S.lookers))
			if (!limb_drop_looker(S.lookers, who))
				qdel(S)

/// Notes in lookers, a list of who = when, that who looks now, and returns that list.
/proc/limb_note_looker(list/lookers, who)
	. = lookers || list()
	.[who || "nobody"] = world.time

/// Removes who from lookers and returns TRUE if any other recent looker remains.
/proc/limb_drop_looker(list/lookers, who)
	if (!lookers)
		return FALSE
	lookers -= who
	for (var/other in lookers)
		if (world.time <= lookers[other] + LIMB_BETWEEN_KEPT)
			return TRUE
	return FALSE

/// Returns whether nobody but who has looked lately.
/proc/limb_only_looker(list/lookers, who)
	for (var/other in lookers)
		if (other != who && world.time <= lookers[other] + LIMB_BETWEEN_KEPT)
			return FALSE
	return !!who

/// Has the pictures of outfit O for so many degrees past a quarter made and sent to the players near, and then tells the game to ask again.
/mob/proc/limbs_wait_between(datum/limb_outfit/O, past)
	set waitfor = FALSE
	if (past in limb_views_due)
		return
	LAZYADD(limb_views_due, past)
	var/obj/effect/limb_source/sent = null
	var/icon = null
	var/until = world.time + LIMB_BETWEEN_PATIENCE
	while (!gc_destroyed && !O.whole && world.time < until)
		if (limb_rig && limb_rig.outfit != O)
			break
		var/list/made = O.between?["[past]"]
		if (limb_cuts_full() && !made)
			break
		if (O.icon)
			icon = O.between_icon(past)
			if (icon)
				break
			made = O.between?["[past]"]
			if (made || ((past in O.between_due) && (O in limb_betweens_due)))
				until = max(until, world.time + LIMB_BETWEEN_PATIENCE / 2)
		else
			O.want(TRUE)
			if (O.due)
				until = world.time + LIMB_BETWEEN_PATIENCE // in line behind others
		if (made && !sent)
			sent = new(null)
			sent.render_target = "*limbs-between-sent-\ref[src]-[past]"
			sent.icon = made[1]
			sent.icon_state = "torso-[SOUTH]"
			vis_contents += sent
		sleep(3)
	if (sent)
		if (!gc_destroyed)
			vis_contents -= sent
		qdel(sent)
	LAZYREMOVE(limb_views_due, past)
	if (!gc_destroyed && icon)
		limbs_view_changed()

/// Brings the pictures of somebody who stands still up to date when they turn, and turns their limbs while they breathe. The game calls it.
/mob/proc/limbs_turned()
	for (var/obj/effect/limb_still/S in limb_stills)
		S.face()
	limb_rig?.breath_look()

/// Lets go of the pictures of somebody who stands still: something moves their limbs now.
/mob/proc/limbs_drop_stills()
	for (var/obj/effect/limb_still/S in limb_stills?.Copy())
		qdel(S)

/// Somebody who stands still, seen from between two quarters.
/obj/effect/limb_still
	density = FALSE
	vis_flags = VIS_INHERIT_ID | VIS_INHERIT_PLANE
	appearance_flags = KEEP_TOGETHER | KEEP_APART | PIXEL_SCALE
	var/tmp/mob/owner = null // holder
	var/tmp/datum/limb_outfit/outfit = null
	/// How far clockwise the map is turned for the players it is for, and how far the client turns pictures itself.
	var/tmp/by = 0
	var/tmp/top = 0
	var/tmp/facing = 0
	/// Images of what each hand holds.
	var/tmp/list/r_held = null
	var/tmp/list/l_held = null
	/// When a player last looked from here, and who = when each did.
	var/tmp/looked = 0
	var/tmp/list/lookers = null
	/// TRUE while drawn directly inside a client image's vis_contents without a render_target.
	var/tmp/direct_vis = FALSE
	/// world.time when a non-direct viewer forced render_target mode (prevents multi-client direct_vis ping-pong).
	var/tmp/direct_denied_at = -100
	var/tmp/direct_notifying = FALSE

/obj/effect/limb_still/New(loc, mob/M, datum/limb_outfit/O, datum/limb_state/state, degrees, turned, icon/made, direct = FALSE)
	..(null)
	owner = M
	outfit = O
	by = degrees
	top = turned
	icon = made
	name = M.name
	looked = world.time
	render_target = "*limb-still-\ref[src]"
	take(state)
	face()
	LAZYADD(M.limb_stills, src)
	if (direct && can_direct())
		to_direct(TRUE)
	else
		M.vis_contents += src
	RegisterSignal(M, COMSIG_QDELETING, PROC_REF(on_owner_gone))
	wait_for_end()

/// Reuses this still in-place for a new angle without atom allocation churn.
/obj/effect/limb_still/proc/retarget(degrees, turned, icon/made, datum/limb_state/state, direct = FALSE)
	by = degrees
	top = turned
	icon = made
	looked = world.time
	lookers = null
	take(state, FALSE)
	face(TRUE)
	if (direct && can_direct())
		to_direct(TRUE)
	else if (direct_vis)
		if (!direct)
			direct_denied_at = world.time
		to_direct(FALSE, FALSE)

/// Returns TRUE when this still can render directly inside a client image's vis_contents without a render_target.
/obj/effect/limb_still/proc/can_direct()
	return !length(filters) && world.time >= direct_denied_at + 20

/// Switches between direct vis_contents mode and render_target mode.
/obj/effect/limb_still/proc/to_direct(on, notify = TRUE)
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
		if (owner)
			owner.vis_contents -= src
	else
		vis_flags = VIS_INHERIT_ID | VIS_INHERIT_PLANE
		appearance_flags = KEEP_TOGETHER | KEEP_APART | PIXEL_SCALE
		render_target = "*limb-still-\ref[src]"
		layer = initial(layer)
		if (owner)
			owner.vis_contents |= src
		if (notify && owner && !direct_notifying)
			direct_notifying = TRUE
			owner.limbs_view_changed()
			direct_notifying = FALSE
	return direct_vis

/obj/effect/limb_still/Destroy(force = FALSE)
	if (owner)
		UnregisterSignal(owner, COMSIG_QDELETING)
		LAZYREMOVE(owner.limb_stills, src)
		owner.vis_contents -= src
		owner = null
	outfit = null
	r_held = null
	l_held = null
	lookers = null
	return ..()

/obj/effect/limb_still/proc/on_owner_gone(datum/D)
	SIGNAL_HANDLER
	qdel(src)

/// Notes that a player looks from here.
/obj/effect/limb_still/proc/look(who)
	looked = world.time
	lookers = limb_note_looker(lookers, who)
	face()

/// Goes once nobody has looked for a while.
/obj/effect/limb_still/proc/wait_for_end()
	set waitfor = FALSE
	while (owner && world.time <= looked + LIMB_BETWEEN_KEPT)
		sleep(LIMB_BETWEEN_KEPT)
	if (owner)
		qdel(src)

/obj/effect/limb_still/proc/take(datum/limb_state/state, notify = TRUE)
	filters = state.filters
	if (direct_vis && length(filters))
		to_direct(FALSE, notify)
	r_held = state.r_held
	l_held = state.l_held

/// Takes up what the body wears and holds now. Other clothes end it, until there are pictures of those.
/obj/effect/limb_still/proc/look_again()
	var/datum/limb_state/state = core_hooks().limb_state(owner)
	if (state)
		var/datum/limb_joints/J = outfit.joints
		if (limb_outfit_of(state, J.over_hands(state.skirts), outfit.mask_icon, J, J.hem_of(state.skirts)) == outfit)
			take(state)
			face(TRUE)
			return
	var/mob/M = owner
	qdel(src)
	M.limbs_view_changed()

/// Returns list(x, y) of where held picture I is taken hold of by hand s of a body that faces so, or that hand's place when that can't be told.
/proc/limb_grip(image/I, s, facing, datum/limb_joints/J)
	return limb_picture_hold(I, facing, J.hand_x(s, facing), J.fist_y, J.icon_size) || list(J.hand_x(s, facing), J.fist_y)

/// Turns the body the way its owner faces now.
/obj/effect/limb_still/proc/face(again = FALSE)
	var/quarter = round(by / 90) * 90
	var/way = turn(limb_facing(owner.dir), quarter)
	if (way == facing && !again)
		return
	facing = way
	icon_state = "whole-[way]"
	// What is held shows as from the side, where the hand is from here.
	var/next = turn(way, 90)
	var/side = (way & (EAST | WEST)) ? way : next
	var/datum/limb_joints/J = outfit.joints
	dir = turn(side, -top)
	var/w1 = cos(by - quarter)
	var/w2 = sin(by - quarter)
	overlays.Cut()
	underlays.Cut()
	var/static/list/still_sides = null
	if (!still_sides)
		still_sides = list("r", "l")
	for (var/s in still_sides)
		var/list/held = s == "r" ? r_held : l_held
		if (!length(held))
			continue
		// A picture from the side can have its handle well in front of the hand, so it is the handle that is put where it goes.
		var/list/from_way = limb_grip(held[1], s, way, J)
		var/list/from_next = limb_grip(held[1], s, next, J)
		var/list/from_side = side == way ? from_way : from_next
		var/shift = round(w1 * (from_way[1] - J.joint_x("middle", s, way)) + w2 * (from_next[1] - J.joint_x("middle", s, next)) - from_side[1] + 0.5)
		var/raise = round(w1 * w1 * from_way[2] + w2 * w2 * from_next[2] - from_side[2] + 0.5)
		var/near = s == (side == EAST ? "r" : "l")
		var/list/shown = list()
		for (var/thing in held)
			var/mutable_appearance/A = new(thing)
			A.pixel_w += shift
			A.pixel_z += raise
			A.layer = FLOAT_LAYER
			shown += A
		if (near)
			overlays += shown
		else
			underlays = shown

/obj/effect/limb_rig
	/// The views between two quarters: the first rig has them.
	var/tmp/list/betweens = null // owned
	/// Count of non-paused limb_between views owned by this main rig (O(1) fast path for has_active_betweens).
	var/tmp/active_betweens = 0
	/// Set while this rig does something the views between are not to follow.
	var/tmp/quiet = FALSE

/// Returns TRUE when at least one non-paused limb_between listens to this rig.
/obj/effect/limb_rig/proc/has_active_betweens()
	var/obj/effect/limb_rig/main = by ? owner?.limb_rig : src
	if (!main || !main.active_betweens || !main.betweens || quiet)
		return FALSE
	if (main.betweens.len == 1)
		var/obj/effect/limb_between/V = main.betweens[1]
		return !V.paused && (V.first == src || V.second == src)
	for (var/obj/effect/limb_between/V as anything in main.betweens)
		if (!V.paused && (V.first == src || V.second == src))
			return TRUE
	return FALSE

/// Removes player who from every limb_between except keep, pausing any view with no remaining lookers.
/obj/effect/limb_rig/proc/drop_other_betweens(who, obj/effect/limb_between/keep)
	if (!who || !betweens)
		return
	for (var/obj/effect/limb_between/B as anything in betweens)
		if (B != keep && !B.paused && B.lookers && (who in B.lookers))
			if (!limb_drop_looker(B.lookers, who))
				B.pause()

/// Returns the view for players whose map is turned by so many degrees, any number of them, or null when it can't be shown now. The game calls it for as long as one of them looks. top is the degrees their client itself turns pictures by.
/obj/effect/limb_rig/proc/seen_between(degrees, top = 0, who = null, direct = FALSE)
	if (!owner || by)
		return null
	degrees = ((degrees %% 360) + 360) %% 360
	var/quarter = round(degrees / 90) * 90
	var/past = degrees - quarter
	if (!past || !outfit || outfit.whole)
		return null
	for (var/obj/effect/limb_between/V as anything in betweens)
		if (!V.paused && V.by == degrees && (V.top == top || ((who in V.lookers) && limb_only_looker(V.lookers, who))))
			drop_other_betweens(who, V)
			V.first.fallback_until = 0
			V.second.fallback_until = 0
			if (V.top != top)
				V.turn_top(top)
			if (direct && V.can_direct())
				V.to_direct(TRUE)
			else if (!direct && V.direct_vis)
				V.direct_denied_at = world.time
				V.to_direct(FALSE)
			else if (!V.direct_vis && owner)
				owner.vis_contents |= V
			V.looked = world.time
			V.lookers = limb_note_looker(V.lookers, who)
			return V
	var/icon = outfit.icon ? outfit.between_icon(past) : null
	if (!icon)
		owner.limbs_wait_between(outfit, past)
		return null
	var/obj/effect/limb_rig/first = side_rig(quarter)
	var/obj/effect/limb_rig/second = side_rig((quarter + 90) % 360)
	if (!first || !second || first == second || first.outfit != second.outfit)
		return null
	// Reuse a paused view or an active view owned solely by who in-place instead of qdel+new churn across turns.
	var/obj/effect/limb_between/reuse = null
	if (betweens)
		for (var/obj/effect/limb_between/V as anything in betweens)
			if (V.outfit != outfit)
				continue
			if (V.paused)
				reuse = V
				if (V.by == degrees)
					break
			else if (!reuse && who && (who in V.lookers) && limb_only_looker(V.lookers, who))
				reuse = V
	if (reuse)
		drop_other_betweens(who, reuse)
		first.fallback_until = 0
		second.fallback_until = 0
		reuse.lookers = limb_note_looker(null, who)
		reuse.retarget(first, second, degrees, top, icon, direct)
		return reuse
	drop_other_betweens(who, null)
	first.fallback_until = 0
	second.fallback_until = 0
	var/obj/effect/limb_between/V = new(null, src, first, second, degrees, top, icon, direct)
	V.lookers = limb_note_looker(null, who)
	LAZYADD(betweens, V)
	active_betweens++
	V.take_up(FALSE)
	if (direct && V.can_direct())
		V.to_direct(TRUE)
	else
		owner.vis_contents |= V
	return V

/// Returns the rig for a quarter, which no player gets if it had to be made for this.
/obj/effect/limb_rig/proc/side_rig(degrees)
	if (!degrees)
		if (face_dirty)
			note_holds(FALSE, FALSE)
		return src
	for (var/obj/effect/limb_rig/V as anything in views)
		if (V.by == degrees)
			V.needed = world.time
			if (V.paused)
				V.unpause(src)
			else if (V.face_dirty)
				V.note_holds(FALSE, FALSE)
			return V
	var/obj/effect/limb_rig/V = seen_from(degrees, FALSE)
	if (V == src)
		return null
	V.looked = -1000
	V.needed = world.time
	return V

/// Tells the views that go by this rig what it has just done.
/obj/effect/limb_rig/proc/tell(what, list/how = null)
	var/obj/effect/limb_rig/main = by ? owner?.limb_rig : src
	if (!main || !main.betweens || quiet)
		return
	var/list/targets = main.betweens.len > 1 ? main.betweens.Copy() : main.betweens
	for (var/obj/effect/limb_between/V as anything in targets)
		if (!V.paused && (V.first == src || V.second == src))
			V.hear(src, what, how)

/obj/effect/limb_between
	density = FALSE
	vis_flags = VIS_INHERIT_ID | VIS_INHERIT_PLANE
	appearance_flags = KEEP_TOGETHER | KEEP_APART | RESET_ALPHA | PIXEL_SCALE
	var/tmp/obj/effect/limb_rig/main = null // holder
	/// The rigs for the quarters before and after it, and which of them sees the body from the side.
	var/tmp/obj/effect/limb_rig/first = null // holder: they go when main does
	var/tmp/obj/effect/limb_rig/second = null // holder: they go when main does
	var/tmp/obj/effect/limb_rig/side = null // holder: they go when main does
	/// How far clockwise the map is turned for the players it is for, how far that is past the first quarter, and how far the client turns pictures itself.
	var/tmp/by = 0
	var/tmp/past = 0
	var/tmp/top = 0
	/// How much of a place across counts from each of the two, and their squares.
	var/tmp/w1 = 1
	var/tmp/w2 = 0
	var/tmp/ww1 = 1
	var/tmp/ww2 = 0
	var/tmp/datum/limb_outfit/outfit = null
	/// Current cut-between icon resource on the pieces.
	var/tmp/between_icon = null
	var/tmp/obj/effect/limb_body/body = null // owned
	var/tmp/obj/effect/limb_shadow/shadow = null // owned
	/// Whether shadow is currently attached to vis_contents.
	var/tmp/shadow_shown = FALSE
	/// Piece name = /obj/effect/limb_piece
	var/tmp/list/pieces = null // owned
	/// Active visible pieces currently in body.vis_contents, ordered by limb_order(side.facing).
	var/tmp/list/active_pieces = null
	/// TRUE when active_pieces includes any game-specific piece outside limb_standard_parts().
	var/tmp/has_extra_pieces = FALSE
	/// Count of non-standard game pieces currently in pieces (fast-path guard for sync_pieces/to_direct).
	var/tmp/extra_piece_count = 0
	/// First quarter facing last applied by face(), used to invalidate struck_exact on facing changes.
	var/tmp/last_facing = 0
	/// Piece name = the transform it was last sent to, or null.
	var/tmp/list/struck = null
	/// TRUE when active_pieces and body currently match struck for the latest poses, allowing static-joint skips.
	var/tmp/struck_exact = FALSE
	/// Cached pose keys from the last strike() to halve limb_pose_key() calls.
	var/tmp/list/last_first_pose = null
	var/tmp/last_first_key = null
	var/tmp/list/last_second_pose = null
	var/tmp/last_second_key = null
	/// What each of the two did that the other hasn't yet, as list(what, how), and when.
	var/tmp/list/heard_first = null
	var/tmp/list/heard_second = null
	var/tmp/heard_at = 0
	/// When a player last looked from here, and who = when each did.
	var/tmp/looked = 0
	var/tmp/list/lookers = null
	/// TRUE while detached and idle waiting for in-place reuse or timeout deletion.
	var/tmp/paused = FALSE
	var/tmp/paused_at = 0
	/// TRUE while drawn directly inside a client image's vis_contents without a render_target.
	var/tmp/direct_vis = FALSE
	/// world.time when a non-direct viewer forced render_target mode (prevents multi-client direct_vis ping-pong).
	var/tmp/direct_denied_at = -100
	var/tmp/direct_notifying = FALSE

/obj/effect/limb_between/New(loc, obj/effect/limb_rig/rig, obj/effect/limb_rig/one, obj/effect/limb_rig/two, degrees, turned, icon/made, direct = FALSE)
	..(null)
	main = rig
	first = one
	second = two
	by = degrees
	past = (degrees - one.by + 360) %% 360
	top = turned
	w1 = cos(past)
	w2 = sin(past)
	ww1 = w1 * w1
	ww2 = w2 * w2
	name = rig.name
	looked = world.time
	outfit = one.outfit
	between_icon = made
	render_target = "*limb-between-\ref[src]"
	heard_first = list()
	heard_second = list()
	pieces = list()
	active_pieces = list()
	struck = list()
	body = new(null)
	shadow = new(null)
	shadow.icon = rig.mask_icon
	vis_contents += body
	for (var/part in list("torso", "l_skirt", "r_skirt", "head", "r_upper", "r_fore", "r_held", "l_upper", "l_fore", "l_held", "r_thigh", "r_shin", "l_thigh", "l_shin"))
		var/obj/effect/limb_piece/P = new(null)
		P.appearance_flags = PIXEL_SCALE
		P.joint = part
		if (part != "r_held" && part != "l_held")
			P.icon = made
			P.mask = part
			P.turning = 0
		pieces[part] = P
	if (!outfit.headgear)
		// Something on the head that is no plain picture is shown as from the side.
		var/obj/effect/limb_piece/P = new(null)
		P.appearance_flags = PIXEL_SCALE
		P.joint = "head"
		P.turning = 0
		pieces["gear"] = P

/obj/effect/limb_between/Destroy(force = FALSE)
	if (main)
		if (!paused)
			main.active_betweens = max(0, main.active_betweens - 1)
		LAZYREMOVE(main.betweens, src)
		if (main.owner)
			main.owner.vis_contents -= src
	main = null
	first = null
	second = null
	side = null
	outfit = null
	between_icon = null
	vis_contents.Cut()
	if (body)
		body.vis_contents.Cut()
	for (var/part in pieces)
		qdel(pieces[part])
	pieces = null
	active_pieces = null
	struck = null
	heard_first = null
	heard_second = null
	lookers = null
	last_first_pose = null
	last_second_pose = null
	qdel(body)
	qdel(shadow)
	body = null
	shadow = null
	return ..()

/// Pauses and detaches this view so it costs nothing while idle and can be retargeted in-place on the next turn.
/obj/effect/limb_between/proc/pause()
	if (paused)
		return
	paused = TRUE
	paused_at = world.time
	if (main)
		main.active_betweens = max(0, main.active_betweens - 1)
	heard_first.Cut()
	heard_second.Cut()
	if (!direct_vis && main?.owner)
		main.owner.vis_contents -= src

/// Retargets this view in-place to a new angle and quarter pair without atom allocation or deletion.
/obj/effect/limb_between/proc/retarget(obj/effect/limb_rig/one, obj/effect/limb_rig/two, degrees, turned, icon/made, direct = FALSE)
	if (paused)
		paused = FALSE
		if (main)
			main.active_betweens++
	first = one
	second = two
	by = degrees
	past = (degrees - one.by + 360) %% 360
	top = turned
	w1 = cos(past)
	w2 = sin(past)
	ww1 = w1 * w1
	ww2 = w2 * w2
	looked = world.time
	heard_first.Cut()
	heard_second.Cut()
	struck.Cut()
	struck_exact = FALSE
	last_facing = 0
	last_first_pose = null
	last_first_key = null
	last_second_pose = null
	last_second_key = null
	if (between_icon != made)
		between_icon = made
		for (var/part in pieces)
			var/obj/effect/limb_piece/P = pieces[part]
			if (P.mask)
				animate(P)
				P.icon = made
	take_up(FALSE)
	if (direct && can_direct())
		to_direct(TRUE)
	else
		if (direct_vis)
			if (!direct)
				direct_denied_at = world.time
			to_direct(FALSE, FALSE)
		if (main?.owner)
			main.owner.vis_contents |= src

/// Returns TRUE when piece part currently has something visible to draw.
/obj/effect/limb_between/proc/piece_active(part, obj/effect/limb_piece/P)
	if (!P)
		return FALSE
	if (!first?.hem && (part == "l_skirt" || part == "r_skirt"))
		return FALSE
	if (part == "r_held" || part == "l_held")
		return !empty_hand(part) && P.alpha > 0 && (P.icon || length(P.overlays))
	if (!P.mask && part != "gear")
		return P.alpha > 0 && (P.icon || length(P.overlays))
	return !!(P.icon || length(P.overlays))

/// Syncs body.vis_contents and active_pieces to only visible pieces in limb_order(side.facing) order.
/obj/effect/limb_between/proc/sync_pieces()
	if (!body || !pieces || !side)
		return
	var/list/next_active = list()
	var/list/vis = list()
	var/list/order = limb_order(side.facing)
	var/list/std = limb_standard_parts()
	var/list/before_first = null
	var/list/before_part = null
	var/list/tail = null
	has_extra_pieces = FALSE
	if (extra_piece_count)
		for (var/part in pieces)
			if (std[part])
				continue
			var/obj/effect/limb_piece/P = pieces[part]
			if (!piece_active(part, P))
				continue
			has_extra_pieces = TRUE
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
			if (!P.mask)
				if (P.drawn_as_one())
					P.appearance_flags |= KEEP_TOGETHER
				else
					P.appearance_flags &= ~KEEP_TOGETHER
			else
				P.appearance_flags &= ~KEEP_TOGETHER
			next_active[part] = P
			vis += P
		else
			P.appearance_flags &= ~KEEP_TOGETHER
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

/// Attaches or detaches shadow on vis_contents so non-hopping mobs carry zero idle shadow atoms.
/obj/effect/limb_between/proc/sync_shadow(show)
	if (show == shadow_shown || !body || !shadow)
		return
	shadow_shown = show
	vis_contents = show ? list(shadow, body) : list(body)

/// Returns TRUE when this view can render directly inside a client image's vis_contents without a render_target.
/obj/effect/limb_between/proc/can_direct()
	if (length(filters) || world.time < direct_denied_at + 20)
		return FALSE
	return TRUE

/// Switches between direct vis_contents mode and render_target mode. Returns the resulting direct_vis state.
/obj/effect/limb_between/proc/to_direct(on, notify = TRUE)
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
		if (main?.owner)
			main.owner.vis_contents -= src
		sync_pieces()
		breathe_along()
	else
		vis_flags = VIS_INHERIT_ID | VIS_INHERIT_PLANE
		appearance_flags = KEEP_TOGETHER | KEEP_APART | RESET_ALPHA | PIXEL_SCALE
		render_target = "*limb-between-\ref[src]"
		layer = side ? side.base_layer : initial(layer)
		if (body)
			body.vis_flags = VIS_INHERIT_ID | VIS_INHERIT_PLANE
			body.layer = initial(body.layer)
		if (shadow)
			shadow.vis_flags = VIS_INHERIT_PLANE
			shadow.layer = side ? (side.base_layer - 0.001) : initial(shadow.layer)
		if (side)
			var/list/order = limb_order(side.facing)
			for (var/i = 1 to order.len)
				var/obj/effect/limb_piece/P = pieces[order[i]]
				if (P)
					P.vis_flags = VIS_INHERIT_ID | VIS_INHERIT_PLANE
					P.layer = side.base_layer + i * 0.0001
			if (extra_piece_count)
				var/list/std = limb_standard_parts()
				for (var/part in pieces)
					if (!std[part])
						var/obj/effect/limb_piece/P = pieces[part]
						P.vis_flags = VIS_INHERIT_ID | VIS_INHERIT_PLANE
						if (P.insert_before)
							var/idx = P.insert_before == "FIRST" ? 1 : order.Find(P.insert_before)
							P.layer = (idx ? (side.base_layer + idx * 0.0001 - 0.00005) : (side.base_layer + 0.00005)) + P.insert_offset
						else if (P.layer == FLOAT_LAYER)
							P.layer = side.base_layer + 0.00005
		breathe_along()
		if (!paused && main?.owner)
			main.owner.vis_contents |= src
		if (notify && main?.owner && !direct_notifying)
			direct_notifying = TRUE
			main.owner.limbs_view_changed()
			direct_notifying = FALSE
	return direct_vis

/// Keeps the rigs this view goes by, pauses views nobody has looked at, or deletes long-paused views.
/obj/effect/limb_between/proc/keep()
	if (paused)
		if (world.time > paused_at + LIMB_BETWEEN_PAUSED_KEPT)
			qdel(src)
		return
	if (world.time > looked + LIMB_BETWEEN_KEPT)
		if (!direct_vis && core_hooks().limb_view_watched(src))
			looked = world.time
		else
			pause()
			return
	var/datum/core_hooks/hooks = core_hooks()
	var/active = hooks.limb_active_quarters()
	first.needed = world.time
	// Nobody has to be sent a side that no player looks from any more.
	if ((first.by || first.is_picture) && first.hung && !first.direct_vis && world.time > first.looked + LIMB_BETWEEN_KEPT && world.time > first.fallback_until && (!active || !(first.by_dir & active)) && (first.by || !hooks.limb_tracks_watched()) && !hooks.limb_view_watched(first))
		first.hang(FALSE)
	second.needed = world.time
	if ((second.by || second.is_picture) && second.hung && !second.direct_vis && world.time > second.looked + LIMB_BETWEEN_KEPT && world.time > second.fallback_until && (!active || !(second.by_dir & active)) && (second.by || !hooks.limb_tracks_watched()) && !hooks.limb_view_watched(second))
		second.hang(FALSE)

/// Notes what one of the two rigs has done, and does the same once both have.
/obj/effect/limb_between/proc/hear(obj/effect/limb_rig/from, what, list/how)
	if (heard_at != world.time)
		heard_at = world.time
		if (heard_first.len || heard_second.len)
			// Only one of them did something, which should not happen.
			heard_first.Cut()
			heard_second.Cut()
			settle()
	// Fast path for the common case where the second rig completes a single paired event on the same tick.
	if (from == second && heard_first.len == 1 && !heard_second.len)
		var/list/one = heard_first[1]
		heard_first.Cut()
		if (one[1] != what)
			if (one[1] == "dress" || what == "dress")
				if (!dress())
					return
			face()
			settle()
			return
		switch (what)
			if ("held")
				hold()
			if ("dress")
				dress()
			if ("face")
				face()
			if ("settle")
				settle()
			if ("strike")
				strike(one[2], how)
			if ("loop")
				loop(one[2], how)
		return
	if (from == first && heard_second.len == 1 && !heard_first.len)
		var/list/two = heard_second[1]
		heard_second.Cut()
		if (two[1] != what)
			if (two[1] == "dress" || what == "dress")
				if (!dress())
					return
			face()
			settle()
			return
		switch (what)
			if ("held")
				hold()
			if ("dress")
				dress()
			if ("face")
				face()
			if ("settle")
				settle()
			if ("strike")
				strike(how, two[2])
			if ("loop")
				loop(how, two[2])
		return
	if (from == first)
		heard_first += list(list(what, how))
	else
		heard_second += list(list(what, how))
	while (heard_first.len && heard_second.len)
		var/list/one = heard_first[1]
		var/list/two = heard_second[1]
		heard_first.Cut(1, 2)
		heard_second.Cut(1, 2)
		if (one[1] != two[1])
			heard_first.Cut()
			heard_second.Cut()
			if (one[1] == "dress" || two[1] == "dress")
				if (!dress())
					return
			face()
			settle()
			return
		switch (one[1])
			if ("held")
				hold()
			if ("dress")
				if (!dress())
					return
			if ("face")
				face()
			if ("settle")
				settle()
			if ("strike")
				strike(one[2], two[2])
			if ("loop")
				loop(one[2], two[2])

/// Goes on with the breath the two rigs are in the middle of. Returns FALSE when they don't breathe.
/obj/effect/limb_between/proc/breathe_along()
	if (!first?.breathing || !first.loop_running || !second)
		return FALSE
	settle()
	var/phase = main.breath_phase()
	var/time = main.breath_round / LIMB_KEYS
	loop(list(first.breath_track(), phase, time, null), list(second.breath_track(), phase, time, null))
	return TRUE

/// Begins as the two rigs are now, in the middle of whatever they do.
/obj/effect/limb_between/proc/take_up(notify = TRUE)
	filters = first.filters
	if (direct_vis && length(filters))
		to_direct(FALSE, notify)
	face()
	if (first.mode == LIMBS_GAIT && first.gait && first.loop_running)
		settle()
		var/busy = main.arms_busy() ? "lower" : null
		var/phase = main.gait_phase()
		var/time = main.gait_round / LIMB_KEYS
		loop(list(first.gait_track(first.gait), phase, time, busy), list(second.gait_track(second.gait), phase, time, busy))
		return
	if (breathe_along())
		return
	var/list/one = first.move_now
	var/list/two = second.move_now
	if (!one || !two || one[5] != two[5] || one[3] <= 0 || world.time >= one[5] + one[3])
		settle()
		return
	var/u = clamp((world.time - one[5]) / one[3], 0, 1)
	var/left = one[5] + one[3] - world.time
	var/kind = one[4]
	if (u >= 0.95 || (one[1] == one[2] && two[1] == two[2]))
		var/list/end_at = blend_cached(first.pose_matrices(one[2]), second.pose_matrices(two[2]))
		place_all(end_at)
		place_at(one[2], two[2])
		last_first_pose = null
		last_first_key = null
		last_second_pose = null
		last_second_key = null
		return
	// Sample directly along the cached full-move tracks so angle changes never run uncached work_out_pose / blend / limb_tracks.
	var/list/start_at = blend_cached(first.pose_matrices(one[1]), second.pose_matrices(two[1]))
	var/list/tracks = resolve_move_tracks(one, two, TRUE)
	var/eased_u = limb_ease(u, kind)
	var/total_time = one[3]
	for (var/part in active_pieces)
		var/obj/effect/limb_piece/P = active_pieces[part]
		var/list/track = tracks[P.joint]
		var/matrix/M0 = start_at[P.joint]
		if (!track || !M0)
			continue
		var/tlen = track.len
		var/matrix/goal = track[tlen][1]
		if (tlen == 1)
			var/matrix/cur = (M0 == goal || eased_u <= 0.01) ? M0 : matrix(M0.a + (goal.a - M0.a) * eased_u, M0.b + (goal.b - M0.b) * eased_u, M0.c + (goal.c - M0.c) * eased_u, M0.d + (goal.d - M0.d) * eased_u, M0.e + (goal.e - M0.e) * eased_u, M0.f + (goal.f - M0.f) * eased_u)
			animate(P)
			P.transform = cur
			if (cur == goal || (abs(cur.a - goal.a) <= 0.0005 && abs(cur.b - goal.b) <= 0.0005 && abs(cur.c - goal.c) <= 0.03 && abs(cur.d - goal.d) <= 0.0005 && abs(cur.e - goal.e) <= 0.0005 && abs(cur.f - goal.f) <= 0.03))
				struck[part] = cur
				continue
			animate(P, transform = goal, time = left, flags = P.turning)
			struck[part] = goal
		else
			var/acc = 0
			var/matrix/prev_M = M0
			var/idx = tlen
			for (var/j = 1 to tlen)
				var/list/seg = track[j]
				if (acc + seg[2] > u || j == tlen)
					idx = j
					break
				acc += seg[2]
				prev_M = seg[1]
			var/list/cur_seg = track[idx]
			var/dt = cur_seg[2]
			var/local_t = dt > 0 ? clamp((u - acc) / dt, 0, 1) : 1
			var/matrix/next_M = cur_seg[1]
			var/matrix/cur = (prev_M == next_M || local_t >= 1) ? next_M : matrix(prev_M.a + (next_M.a - prev_M.a) * local_t, prev_M.b + (next_M.b - prev_M.b) * local_t, prev_M.c + (next_M.c - prev_M.c) * local_t, prev_M.d + (next_M.d - prev_M.d) * local_t, prev_M.e + (next_M.e - prev_M.e) * local_t, prev_M.f + (next_M.f - prev_M.f) * local_t)
			animate(P)
			P.transform = cur
			var/rem = max(0, (acc + dt - u) * total_time)
			var/started = FALSE
			if (rem > 0.01 && !limb_same_matrix(cur, next_M))
				animate(P, transform = next_M, time = rem, flags = P.turning)
				started = TRUE
			for (var/j = idx + 1 to tlen)
				var/list/seg = track[j]
				if (!started)
					animate(P, transform = seg[1], time = total_time * seg[2], flags = P.turning)
					started = TRUE
				else
					animate(transform = seg[1], time = total_time * seg[2], flags = P.turning)
			struck[part] = started ? goal : cur
	var/list/btrack = tracks["body"]
	var/matrix/B0 = start_at["body"]
	if (btrack && B0)
		var/btlen = btrack.len
		var/matrix/bgoal = btrack[btlen][1]
		if (btlen == 1)
			var/matrix/bcur = (B0 == bgoal || eased_u <= 0.01) ? B0 : matrix(B0.a + (bgoal.a - B0.a) * eased_u, B0.b + (bgoal.b - B0.b) * eased_u, B0.c + (bgoal.c - B0.c) * eased_u, B0.d + (bgoal.d - B0.d) * eased_u, B0.e + (bgoal.e - B0.e) * eased_u, B0.f + (bgoal.f - B0.f) * eased_u)
			animate(body)
			body.transform = bcur
			if (bcur == bgoal || (abs(bcur.a - bgoal.a) <= 0.0005 && abs(bcur.b - bgoal.b) <= 0.0005 && abs(bcur.c - bgoal.c) <= 0.03 && abs(bcur.d - bgoal.d) <= 0.0005 && abs(bcur.e - bgoal.e) <= 0.0005 && abs(bcur.f - bgoal.f) <= 0.03))
				struck["body"] = bcur
			else
				animate(body, transform = bgoal, time = left)
				struck["body"] = bgoal
		else
			var/bacc = 0
			var/matrix/bprev = B0
			var/bidx = btlen
			for (var/j = 1 to btlen)
				var/list/bseg = btrack[j]
				if (bacc + bseg[2] > u || j == btlen)
					bidx = j
					break
				bacc += bseg[2]
				bprev = bseg[1]
			var/list/bcur_seg = btrack[bidx]
			var/bdt = bcur_seg[2]
			var/blocal = bdt > 0 ? clamp((u - bacc) / bdt, 0, 1) : 1
			var/matrix/bnext = bcur_seg[1]
			var/matrix/bcur = (bprev == bnext || blocal >= 1) ? bnext : matrix(bprev.a + (bnext.a - bprev.a) * blocal, bprev.b + (bnext.b - bprev.b) * blocal, bprev.c + (bnext.c - bprev.c) * blocal, bprev.d + (bnext.d - bprev.d) * blocal, bprev.e + (bnext.e - bprev.e) * blocal, bprev.f + (bnext.f - bprev.f) * blocal)
			animate(body)
			body.transform = bcur
			var/brem = max(0, (bacc + bdt - u) * total_time)
			var/bstarted = FALSE
			if (brem > 0.01 && !limb_same_matrix(bcur, bnext))
				animate(body, transform = bnext, time = brem)
				bstarted = TRUE
			for (var/j = bidx + 1 to btlen)
				var/list/bseg = btrack[j]
				if (!bstarted)
					animate(body, transform = bseg[1], time = total_time * bseg[2])
					bstarted = TRUE
				else
					animate(transform = bseg[1], time = total_time * bseg[2])
			struck["body"] = bstarted ? bgoal : bcur
	animate(src)
	pixel_w = w1 * (one[1]["x"] + (one[2]["x"] - one[1]["x"]) * u) + w2 * (two[1]["x"] + (two[2]["x"] - two[1]["x"]) * u)
	pixel_z = w1 * (one[1]["y"] + (one[2]["y"] - one[1]["y"]) * u) + w2 * (two[1]["y"] + (two[2]["y"] - two[1]["y"]) * u)
	var/now_hop = one[1]["hop"] + (one[2]["hop"] - one[1]["hop"]) * u
	if (now_hop > 3)
		sync_shadow(TRUE)
		animate(shadow)
		shadow.alpha = 90
		shadow.transform = matrix() * max(0.5, 1 - now_hop * 0.012)
	else if (shadow_shown)
		animate(shadow)
		shadow.alpha = 0
		sync_shadow(FALSE)
	finish_strike_body(one[1], one[2], two[2], left)
	struck_exact = TRUE

// ---- Looks ----

/// The client of the only player looking turns pictures by another quarter now, which only shows on what is held.
/obj/effect/limb_between/proc/turn_top(turned)
	top = turned
	var/found = FALSE
	for (var/part in pieces)
		var/obj/effect/limb_piece/P = pieces[part]
		if (P.mask || !(P.icon || length(P.overlays)))
			continue
		// One in the middle of a movement would keep its look until the next.
		var/obj/effect/limb_piece/fresh = new(null)
		fresh.appearance = P.appearance
		fresh.joint = P.joint
		fresh.insert_before = P.insert_before
		fresh.insert_offset = P.insert_offset
		fresh.turning = P.turning
		pieces[part] = fresh
		qdel(P)
		found = TRUE
	if (found)
		struck_exact = FALSE
		take_up()

/// Takes up a change of what is worn or held. Returns FALSE when that ends this view.
/obj/effect/limb_between/proc/dress()
	if (first.outfit == outfit && second.outfit == outfit)
		filters = first.filters
		if (direct_vis && length(filters))
			to_direct(FALSE)
		struck_exact = FALSE
		hold()
		return TRUE
	var/mob/M = main.owner
	qdel(src)
	M.limbs_view_changed()
	return FALSE

/// Turns the body: picks the pictures and which pieces lie in front.
/obj/effect/limb_between/proc/face()
	var/obj/effect/limb_rig/old_side = side
	side = (first.facing & (EAST | WEST)) ? first : second
	var/f1 = first.facing
	if (side != old_side || last_facing != f1)
		last_facing = f1
		struck_exact = FALSE
	if (!direct_vis)
		if (layer != side.base_layer)
			layer = side.base_layer
		shadow.layer = side.base_layer - 0.001
	var/list/order = limb_order(side.facing)
	var/has_hem = first.hem
	for (var/i = 1 to order.len)
		var/part = order[i]
		if (!has_hem && (part == "l_skirt" || part == "r_skirt"))
			continue
		var/obj/effect/limb_piece/P = pieces[part]
		if (!P?.mask)
			continue
		var/want_state = "[part]-[f1]"
		if (P.icon_state != want_state)
			P.icon_state = want_state
		if (!direct_vis)
			var/want_layer = side.base_layer + i * 0.0001
			if (P.layer != want_layer)
				P.layer = want_layer
		var/want_color = limb_between_shade(part, i)
		if (P.color != want_color)
			P.color = want_color
	hold()

/// Returns whether this piece is a hand with nothing in it.
/obj/effect/limb_between/proc/empty_hand(part)
	return (part == "r_held" && !side.holds["r"]) || (part == "l_held" && !side.holds["l"])

/// Shows what is held, and a game's own pieces, as from the side.
/obj/effect/limb_between/proc/hold()
	if (!side)
		return
	var/list/order = limb_order(side.facing)
	var/list/std = limb_standard_parts()
	var/list/now = null
	for (var/part in side.pieces)
		var/obj/effect/limb_piece/from = side.pieces[part]
		var/obj/effect/limb_piece/P = pieces[part]
		if (part == "gear" ? !P : (from.mask || P?.mask))
			continue
		// Skip empty hand/custom pieces when neither source nor target has anything to show.
		var/from_shown = from.icon || length(from.overlays)
		if (!from_shown && (!P || (!P.icon && !length(P.overlays))))
			if (P && empty_hand(part))
				struck[part] = null
			continue
		if (!P)
			P = new(null)
			P.appearance_flags = PIXEL_SCALE
			if (direct_vis)
				P.vis_flags = VIS_INHERIT_ID | VIS_INHERIT_PLANE | VIS_INHERIT_LAYER
				P.layer = FLOAT_LAYER
			pieces[part] = P
			if (!std[part])
				extra_piece_count++
		var/matrix/at = P.transform
		P.appearance = from.appearance
		P.insert_before = from.insert_before
		P.insert_offset = from.insert_offset
		if (direct_vis)
			P.vis_flags = VIS_INHERIT_ID | VIS_INHERIT_PLANE | VIS_INHERIT_LAYER
			P.layer = FLOAT_LAYER
		else
			P.vis_flags = VIS_INHERIT_ID | VIS_INHERIT_PLANE
			var/idx = order.Find(part)
			if (idx)
				P.layer = side.base_layer + idx * 0.0001
			else if (P.insert_before)
				var/anchor = P.insert_before == "FIRST" ? 1 : order.Find(P.insert_before)
				P.layer = (anchor ? (side.base_layer + anchor * 0.0001 - 0.00005) : (side.base_layer + 0.00005)) + P.insert_offset
			else if (P.layer == FLOAT_LAYER)
				P.layer = side.base_layer + 0.00005
		P.transform = at
		P.dir = part == "gear" ? turn(side.facing, -top) : turn(from.dir, side.by - top)
		P.joint = from.joint
		if (empty_hand(part))
			struck[part] = null
		else if (!first.loop_running && (isnull(struck[part]) || part == "r_held" || part == "l_held"))
			if (!now)
				now = pose_matrices()
			var/matrix/M = now[P.joint]
			if (M && !limb_same_matrix(struck[part], M))
				struck_exact = FALSE
				animate(P)
				P.transform = M
				struck[part] = M
	if (direct_vis && !can_direct())
		to_direct(FALSE)
	sync_pieces()

// ---- Poses ----

/// Returns where matrix M takes the point x, y.
/proc/limb_put(matrix/M, x, y)
	return list(M.a * x + M.b * y + M.c, M.d * x + M.e * y + M.f)

/// Returns how far right of the middle a joint is for the way a body faces: "hip", "shoulder", "elbow" or "middle", of side s.
/datum/limb_joints/proc/joint_x(joint, s, facing)
	var/mirror = (facing == NORTH || facing == WEST) ? -1 : 1
	var/hand = s == "r" ? -1 : 1
	var/across = facing & (EAST | WEST)
	switch (joint)
		if ("hip")
			return across ? -hip_back * mirror : middle + hip_out * hand * mirror
		if ("shoulder")
			return across ? -shoulder_back * mirror : middle + shoulder_out * hand * mirror
		if ("elbow")
			return hand_x(s, facing)
	return across ? 0 : middle

/// Cached blended poses keyed by immutable quarter pose lists (A -> B -> "past f1 f2 joints hem holds"), bounded to 600 outer entries.
var/global/list/limb_between_poses_kept = null

/// Returns blend(A, B), cached by shared immutable quarter pose lists (including skirts and held items).
/obj/effect/limb_between/proc/blend_cached(list/A, list/B)
	LAZYINITLIST(limb_between_poses_kept)
	if (limb_between_poses_kept.len > 600)
		limb_between_poses_kept.Cut(1, 300)
	var/list/others = limb_between_poses_kept[A]
	if (!others)
		others = list()
		limb_between_poses_kept[A] = others
	else if (others.len > 64)
		others.Cut(1, 32)
	var/list/kept = others[B]
	if (!kept)
		kept = list()
		others[B] = kept
	else if (kept.len > 32)
		kept.Cut(1, 16)
	var/key = "[past] [first.facing] [second.facing] [first.joints.type] [first.hem ? 1 : 0][side.holds["r"] ? 1 : 0][side.holds["l"] ? 1 : 0]"
	. = kept[key]
	if (!.)
		. = blend(A, B)
		kept[key] = .

/// Returns joint name = transform for the pose the two rigs are in.
/obj/effect/limb_between/proc/pose_matrices()
	return blend_cached(first.pose_matrices(first.pose), second.pose_matrices(second.pose))

/// Returns joint name = transform seen from here, from what the two rigs have for the same moment.
/obj/effect/limb_between/proc/blend(list/A, list/B)
	var/datum/limb_joints/J = first.joints
	var/f1 = first.facing
	var/f2 = second.facing
	var/m1 = J.joint_x("middle", null, f1)
	var/m2 = J.joint_x("middle", null, f2)
	var/static/list/sides = null
	if (!sides)
		sides = list("r", "l")
	var/matrix/B1 = A["body"]
	var/matrix/B2 = B["body"]
	if (B1.a * B2.a + B1.b * B2.b + B1.d * B2.d + B1.e * B2.e < 1)
		// Somebody lies, more than 60 degrees apart from the two sides. There is no way between them: they are seen as from the nearer.
		var/static/list/hangs = list("thigh" = "hip", "shin" = "hip", "upper" = "shoulder", "fore" = "elbow")
		var/near = w1 >= w2
		var/list/N = near ? A : B
		. = N.Copy()
		for (var/s in sides)
			for (var/joint in hangs)
				var/x1 = J.joint_x(hangs[joint], s, f1) - m1
				var/x2 = J.joint_x(hangs[joint], s, f2) - m2
				var/over = (near ? x1 : x2) - (w1 * x1 + w2 * x2)
				var/matrix/M = N["[s]_[joint]"]
				.["[s]_[joint]"] = matrix(M.a, M.b, M.c + M.a * over, M.d, M.e, M.f + M.d * over)
		return
	. = list()
	for (var/s in sides)
		var/x1 = J.joint_x("hip", s, f1)
		var/x2 = J.joint_x("hip", s, f2)
		.["[s]_thigh"] = blend_part(A["[s]_thigh"], B["[s]_thigh"], x1, x2, J.hip_y, J.knee_y, m1, m2)
		.["[s]_shin"] = blend_part(A["[s]_shin"], B["[s]_shin"], x1, x2, J.knee_y, J.foot_y, m1, m2)
		.["[s]_upper"] = blend_part(A["[s]_upper"], B["[s]_upper"], J.joint_x("shoulder", s, f1), J.joint_x("shoulder", s, f2), J.shoulder_y, J.elbow_y, m1, m2)
		.["[s]_fore"] = blend_part(A["[s]_fore"], B["[s]_fore"], J.hand_x(s, f1), J.hand_x(s, f2), J.elbow_y, J.hand_y, m1, m2)
	.["torso"] = blend_part(A["torso"], B["torso"], m1, m2, J.waist_y, J.neck_y, m1, m2)
	.["fill"] = .["torso"]
	.["head"] = blend_part(A["head"], B["head"], m1, m2, J.neck_y, J.crown_y, m1, m2)
	var/list/C = side == first ? A : B
	var/matrix/AT = A["torso"]
	var/matrix/BT = B["torso"]
	var/wy = J.waist_y
	var/waist_x = w1 * (AT.a * m1 + AT.b * wy + AT.c - m1) + w2 * (BT.a * m2 + BT.b * wy + BT.c - m2)
	var/waist_y = ww1 * (AT.d * m1 + AT.e * wy + AT.f) + ww2 * (BT.d * m2 + BT.e * wy + BT.f)
	if (first.hem)
		for (var/s in sides)
			var/matrix/S1 = A["[s]_skirt"]
			var/matrix/S2 = B["[s]_skirt"]
			if (S1 && S2)
				var/hang = w1 * S1.b + w2 * S2.b
				var/fold = ww1 * S1.e + ww2 * S2.e
				.["[s]_skirt"] = matrix(ww1 * S1.a + ww2 * S2.a, hang, waist_x - hang * wy, 0, fold, waist_y - fold * wy)
	if (length(side.holds))
		for (var/s in sides)
			if (!side.holds[s] || !C["[s]_held"])
				continue
			// What is held goes along with its handle, which the two sides may show in different places.
			var/list/grip1 = first.held_at(s, A)
			var/list/grip2 = second.held_at(s, B)
			if (grip1 && grip2)
				var/list/grip = side == first ? grip1 : grip2
				var/matrix/shown = matrix(C["[s]_held"])
				shown.Translate(w1 * (grip1[1] - m1) + w2 * (grip2[1] - m2) - grip[1], ww1 * grip1[2] + ww2 * grip2[2] - grip[2])
				.["[s]_held"] = shown
				continue
			// Or else with the hand.
			var/hx1 = J.hand_x(s, f1)
			var/hx2 = J.hand_x(s, f2)
			var/matrix/AF = A["[s]_fore"]
			var/matrix/BF = B["[s]_fore"]
			var/fist_x = w1 * (AF.a * hx1 + AF.b * J.fist_y + AF.c - m1) + w2 * (BF.a * hx2 + BF.b * J.fist_y + BF.c - m2)
			var/fist_y = ww1 * (AF.d * hx1 + AF.e * J.fist_y + AF.f) + ww2 * (BF.d * hx2 + BF.e * J.fist_y + BF.f)
			var/matrix/CF = C["[s]_fore"]
			var/shx = J.hand_x(s, side.facing)
			var/matrix/held = matrix(C["[s]_held"])
			held.Translate(fist_x - (CF.a * shx + CF.b * J.fist_y + CF.c), fist_y - (CF.d * shx + CF.e * J.fist_y + CF.f))
			.["[s]_held"] = held
	var/matrix/CT = C["torso"]
	var/sm = side == first ? m1 : m2
	var/was_x = CT.a * sm + CT.b * wy + CT.c
	var/was_y = CT.d * sm + CT.e * wy + CT.f
	for (var/joint in C)
		if (!.[joint] && joint != "body" && joint != "r_skirt" && joint != "l_skirt" && joint != "r_held" && joint != "l_held")
			var/matrix/own = matrix(C[joint])
			own.Translate(waist_x - was_x, waist_y - was_y)
			.[joint] = own
	.["body"] = limb_same_matrix(B1, B2) ? B1 : (B1 * ww1 + B2 * ww2)

/// Returns where the point of a piece at height y, at x1 in the one picture and x2 in the other, is from here.
/obj/effect/limb_between/proc/blend_point(matrix/A, matrix/B, x1, x2, y, m1, m2)
	return list(w1 * (A.a * x1 + A.b * y + A.c - m1) + w2 * (B.a * x2 + B.b * y + B.c - m2),\
		w1 * w1 * (A.d * x1 + A.e * y + A.f) + w2 * w2 * (B.d * x2 + B.e * y + B.f))

/// Returns the transform of a piece whose joint is at height y and whose far end at y2: from where the joint is seen from here to where that end is.
/obj/effect/limb_between/proc/blend_part(matrix/A, matrix/B, x1, x2, y, y2, m1, m2)
	if (A.a == 1 && !A.b && !A.c && !A.d && A.e == 1 && !A.f && B.a == 1 && !B.b && !B.c && !B.d && B.e == 1 && !B.f)
		return matrix()
	var/x = w1 * (x1 - m1) + w2 * (x2 - m2)
	var/ax1 = A.a * x1 + A.c - m1
	var/bx2 = B.a * x2 + B.c - m2
	var/ad1 = A.d * x1 + A.f
	var/bd2 = B.d * x2 + B.f
	var/fx = w1 * (ax1 + A.b * y) + w2 * (bx2 + B.b * y)
	var/fy = ww1 * (ad1 + A.e * y) + ww2 * (bd2 + B.e * y)
	var/ex = w1 * (ax1 + A.b * y2) + w2 * (bx2 + B.b * y2)
	var/ey = ww1 * (ad1 + A.e * y2) + ww2 * (bd2 + B.e * y2)
	var/up = y2 > y ? 1 : -1
	var/dx = (ex - fx) * up
	var/dy = (ey - fy) * up
	var/long = sqrt(dx * dx + dy * dy)
	var/c = 1
	var/s = 0
	if (long > 0.5)
		c = dy / long
		s = dx / long
	var/size = max(0.35, long / abs(y2 - y)) // one that points at the viewer still shows
	return matrix(c, s * size, fx - c * x - s * size * y, -s, c * size, fy + s * x - c * size * y)

/// Puts every piece at the pose the two rigs are in, at once.
/obj/effect/limb_between/proc/settle()
	place_all(pose_matrices())
	place_at(first.pose, second.pose)
	last_first_pose = null
	last_first_key = null
	last_second_pose = null
	last_second_key = null

/obj/effect/limb_between/proc/place_all(list/at)
	for (var/part in active_pieces)
		var/obj/effect/limb_piece/P = active_pieces[part]
		var/matrix/M = at[P.joint]
		if (!M)
			continue
		animate(P)
		P.transform = M
		struck[part] = M
	animate(body)
	body.transform = at["body"]
	struck["body"] = at["body"]
	struck_exact = TRUE

/// Puts the whole body where it stands from its spot in a pose, seen from the one quarter and from the other.
/obj/effect/limb_between/proc/place_at(list/P1, list/P2)
	animate(src)
	pixel_w = w1 * P1["x"] + w2 * P2["x"]
	pixel_z = w1 * P1["y"] + w2 * P2["y"]
	var/hop = P1["hop"]
	if (hop > 3)
		sync_shadow(TRUE)
		animate(shadow)
		shadow.alpha = 90
		shadow.transform = matrix() * max(0.5, 1 - hop * 0.012)
	else if (shadow_shown)
		animate(shadow)
		shadow.alpha = 0
		sync_shadow(FALSE)
	if (!direct_vis && side)
		var/want_layer = side.base_layer + (ww1 * first.pose_depth(P1) + ww2 * second.pose_depth(P2)) * 0.0001
		if (layer != want_layer)
			layer = want_layer

/// Between-quarter move cache, separate from limb_moves_kept so diagonal turns never evict cardinal moves.
var/global/list/limb_between_moves_kept = null

/proc/limb_kept_between_moves()
	LAZYINITLIST(limb_between_moves_kept)
	if (limb_between_moves_kept.len > LIMB_BETWEEN_MOVES_MOST)
		limb_between_moves_kept.Cut(1, LIMB_BETWEEN_MOVES_MOST / 2)
	return limb_between_moves_kept

/// Updates shadow, pixel offsets and layer at the end of a strike or tail tween.
/obj/effect/limb_between/proc/finish_strike_body(list/from, list/target, list/other, time)
	var/target_hop = target["hop"]
	if (target_hop > 3)
		sync_shadow(TRUE)
		animate(shadow, alpha = 90, transform = matrix() * max(0.5, 1 - target_hop * 0.012), time = time)
	else if (from["hop"] || target_hop)
		if (shadow_shown)
			animate(shadow, alpha = 0, transform = matrix() * max(0.5, 1 - target_hop * 0.012), time = time)
	else if (shadow_shown)
		sync_shadow(FALSE)
	var/x = w1 * target["x"] + w2 * other["x"]
	var/y = w1 * target["y"] + w2 * other["y"]
	if (x != pixel_w || y != pixel_z)
		animate(src, pixel_w = x, pixel_z = y, time = time)
	if (!direct_vis)
		var/want_layer = side.base_layer + (w1 * w1 * first.pose_depth(target) + w2 * w2 * second.pose_depth(other)) * 0.0001
		if (layer != want_layer)
			layer = want_layer

/// Looks up or computes the blended piecewise tracks for a move between one and two, caching when holder keys allow.
/obj/effect/limb_between/proc/resolve_move_tracks(list/one, list/two, cache_tracks = TRUE)
	var/kind = one[4]
	var/list/tracks = null
	var/key = null
	var/more = FALSE
	if (cache_tracks)
		var/h1 = first.pose_holder_key(one[1], one[2])
		var/h2 = h1 ? second.pose_holder_key(two[1], two[2]) : null
		if (h2)
			var/p1a = (one[1] == last_first_pose && !isnull(last_first_key)) ? last_first_key : limb_pose_key(one[1])
			var/p1b = one[2] == one[1] ? p1a : (one[2] == first.pose_key_for && !isnull(first.pose_key) ? first.pose_key : limb_pose_key(one[2]))
			var/p2a = two[1] == one[1] ? p1a : ((two[1] == last_second_pose && !isnull(last_second_key)) ? last_second_key : limb_pose_key(two[1]))
			var/p2b = two[2] == one[2] ? p1b : (two[2] == two[1] ? p2a : (two[2] == second.pose_key_for && !isnull(second.pose_key) ? second.pose_key : limb_pose_key(two[2])))
			last_first_pose = one[2]
			last_first_key = p1b
			last_second_pose = two[2]
			last_second_key = p2b
			key = "[past] [kind] [h1][p1a]>[p1b] / [h2][p2a]>[p2b]"
			more = TRUE
			tracks = limb_kept_between_moves()[key]
	if (!tracks)
		var/steps = max(limb_move_steps(one[1], one[2], kind), limb_move_steps(two[1], two[2], kind))
		var/list/stages = list()
		var/list/A = first.move_stages(one[1], one[2], kind, steps)
		var/list/B = second.move_stages(two[1], two[2], kind, steps)
		for (var/i = 1 to steps - 1)
			stages += list(blend(A[i], B[i]))
		stages += list(blend_cached(A[steps], B[steps]))
		tracks = limb_tracks(blend_cached(first.pose_matrices(one[1]), second.pose_matrices(two[1])), stages, kind)
		if (more)
			limb_kept_between_moves()[key] = tracks
	return tracks

/// Moves the pieces as the two rigs do. Each of one and two is list(from, to, time, easing, half of the body or null).
/obj/effect/limb_between/proc/strike(list/one, list/two, cache_tracks = TRUE)
	var/time = one[3]
	var/kind = one[4]
	var/only = one[5]
	// Hold step: both rigs stayed on the exact same pose reference and pieces are already placed.
	if (!only && struck_exact && one[1] == one[2] && two[1] == two[2] && one[1] == last_first_pose && two[1] == last_second_pose && struck.len)
		if (!one[1]["hop"] && shadow_shown)
			sync_shadow(FALSE)
		return
	var/prev_first = last_first_pose
	var/prev_second = last_second_pose
	var/list/tracks = resolve_move_tracks(one, two, cache_tracks)
	var/only_upper = only == "upper"
	if (only)
		struck_exact = FALSE
	var/list/moving = (!only && struck_exact && one[1] == prev_first && two[1] == prev_second && !has_extra_pieces) ? limb_tracks_moving?[tracks] : null
	if (moving)
		for (var/joint in moving)
			if (joint == "body")
				carry(body, "body", tracks["body"], time, kind)
				continue
			if (joint == "fill")
				continue
			var/obj/effect/limb_piece/P = active_pieces[joint]
			if (!P && joint != "head")
				continue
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
		finish_strike_body(one[1], one[2], two[2], time)
		return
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
	if (!side.holds["r"])
		struck["r_held"] = null
	if (!side.holds["l"])
		struck["l_held"] = null
	if (only_upper)
		return
	carry(body, "body", tracks["body"], time, kind)
	finish_strike_body(one[1], one[2], two[2], time)
	if (!only)
		struck_exact = TRUE

/// Moves one piece through its transforms, unless it is where it should be already.
/obj/effect/limb_between/proc/carry(atom/movable/P, part, list/track, time, kind)
	if (!track)
		return
	var/tlen = track.len
	var/list/stretch = track[tlen]
	var/matrix/goal = stretch[1]
	var/matrix/now = struck[part]
	if (tlen == 1 && now && (now == goal || (abs(now.a - goal.a) <= 0.0005 && abs(now.b - goal.b) <= 0.0005 && abs(now.c - goal.c) <= 0.03 && abs(now.d - goal.d) <= 0.0005 && abs(now.e - goal.e) <= 0.0005 && abs(now.f - goal.f) <= 0.03)))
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

/// Tracks of the one quarter = list(tracks of the other = list("degrees past" = tracks seen from there)).
var/global/list/limb_between_loops = null

/// Runs the pieces round and round as the two rigs do. Each of one and two is list(tracks, phase, time, half of the body or null).
/obj/effect/limb_between/proc/loop(list/one, list/two)
	LAZYINITLIST(limb_between_loops)
	if (limb_between_loops.len > 200)
		limb_between_loops.Cut(1, 100)
	var/list/A = one[1]
	var/list/B = two[1]
	if (!limb_between_loops[A])
		limb_between_loops[A] = list()
	var/list/others = limb_between_loops[A]
	if (others.len > 64)
		others.Cut(1, 32)
	if (!others[B])
		others[B] = list()
	var/list/kept = others[B]
	var/key = "[past] [first.facing]"
	var/list/tracks = kept[key]
	if (!tracks)
		tracks = list()
		for (var/i = 1 to min(A.len, B.len))
			tracks += list(blend(A[i], B[i]))
		kept[key] = tracks
	var/only = one[4]
	var/only_upper = only == "upper"
	struck_exact = FALSE
	for (var/part in active_pieces)
		var/obj/effect/limb_piece/P = active_pieces[part]
		if (only && limb_upper(P.joint) != only_upper)
			continue
		if (!tracks[1][P.joint])
			continue
		if (limb_loop(P, tracks, P.joint, one[2], one[3]))
			struck[part] = null
		else
			struck[part] = tracks[one[2] + 1][P.joint]
	if (!only_upper)
		if (limb_loop(body, tracks, "body", one[2], one[3]))
			struck["body"] = null
		else
			struck["body"] = tracks[one[2] + 1]["body"]
	if (shadow_shown)
		animate(shadow)
		shadow.alpha = 0
		sync_shadow(FALSE)
	if (pixel_w || pixel_z)
		animate(src, pixel_w = 0, pixel_z = 0, time = 1)

#undef LIMB_BETWEEN_KEPT
#undef LIMB_BETWEEN_PAUSED_KEPT
#undef LIMB_BETWEEN_PATIENCE
#undef LIMB_BETWEEN_MOVES_MOST
