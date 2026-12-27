// Per-screen creature depth ordering for turned cameras.
//
// BYOND sorts atoms on one layer in world-row order (south last) regardless of client.dir.
// On a turned camera a farther mob would draw over a nearer one. Mobs near any turned
// client hide behind a "*" render_target while keeping FLOAT_LAYER on themselves (storing
// their real layer in creature_depth_layer_kept) and show through live per-direction
// depth images whose render_source points at that target.
//
// Game-neutral foundation extracted from Civ13's code/modules/visibility/creature_depth.dm.
// All game-specific policy lives on /datum/core_hooks (zero same-type overrides on /mob
// or /client, zero hardcoded clients global, zero hardcoded GAME_PLANE or .dmi literals).

#define CORE_HAS_CREATURE_DEPTH 1

#ifndef CREATURE_DEPTH_STEP
#define CREATURE_DEPTH_STEP 0.0002
#define CREATURE_DEPTH_SUBLAYER 0.004
#define CREATURE_DEPTH_INSIDE 0.2
#define CREATURE_DEPTH_WRAP 64
#define CREATURE_DEPTH_MARGIN 3
#define CREATURE_DEPTH_BAND 0.05
#endif

// ---------------------------------------------------------------------------
// Core hooks for per-screen creature depth

/// Returns the active list of connected clients (e.g. clients in Civ13 or GLOB.clients in tg).
/datum/core_hooks/proc/free_view_clients()
	return list()

/// Returns the layer band around which mobs at layer own sort (default MOB_LAYER).
/// Games with loft/vehicle deck bands override this (e.g. LOFT_WALKER_LAYER, VEHICLE_DECK_LAYER).
/datum/core_hooks/proc/creature_depth_band(own)
	return MOB_LAYER

/// Returns TRUE when mob M qualifies for live per-screen depth images.
/datum/core_hooks/proc/creature_depth_fits(mob/M)
	if (QDELETED(M) || !isturf(M.loc) || M.plane != free_view_game_plane() || !M.icon)
		return FALSE
	if (M.render_target && !M.creature_depth_hidden)
		return FALSE
	var/own = creature_depth_true_layer(M)
	return abs(own - creature_depth_band(own)) <= CREATURE_DEPTH_BAND

/// Returns TRUE while client C has a turned view (default C.dir != NORTH).
/datum/core_hooks/proc/creature_depth_turned(client/C)
	return C && C.dir != NORTH

/// Returns the cardinal direction at the top of client C's screen.
/datum/core_hooks/proc/creature_depth_top(client/C)
	return C ? C.dir : NORTH

/// Returns the render_target string to show for hidden mob M from cardinal direction d.
/datum/core_hooks/proc/creature_depth_source(mob/M, d = NORTH)
	return M ? M.render_target : null

/// Returns an associative list (mob = TRUE) of mobs hidden/blanked for client C, or null.
/datum/core_hooks/proc/creature_depth_blanked(client/C)
	return null

/// Returns an associative list (atom = truthy) of creatures currently hidden from client C by line of sight, or null.
/// Unlike creature_depth_blanked(), these stay in creature_depth_shown so creature_depth_sight() can reveal/hide them live.
/datum/core_hooks/proc/creature_depth_unseen(client/C)
	return null

/// Resolves the depth image for hidden mob M on client C (cardinal d), or returns null
/// to skip/cull M on this pass (e.g. blanked by storey filter or outside 2.5D frustum).
/// Single per-mob dispatch point for hot crowd refreshes.
/datum/core_hooks/proc/creature_depth_resolve_mob(client/C, mob/M, d, list/blanked)
	if (blanked && blanked[M])
		return null
	return M.creature_depth_image(d)

/// Hook called by creature_depth_retarget() for each client showing M. Return TRUE if handled.
/datum/core_hooks/proc/creature_depth_on_retarget(client/C, mob/M, image/I)
	return FALSE

/// Hook called at the end of creature_depth_refresh() with the new want map (mob -> image).
/datum/core_hooks/proc/creature_depth_on_refresh_done(client/C, list/want)
	return

/// Hook called when mob M enters (is_hidden = TRUE) or leaves (FALSE) depth-hidden mode.
/datum/core_hooks/proc/creature_depth_on_hid(mob/M, is_hidden)
	return

/// Returns TRUE when mob M currently has an active moving-limbs rig.
/datum/core_hooks/proc/creature_depth_has_limbs(mob/M)
#ifdef CORE_HAS_LIMBS
	return M && !!M.limb_rig
#else
	return FALSE
#endif

// ---------------------------------------------------------------------------
// Mob and client vars

#ifndef CORE_CREATURE_DEPTH_EXTERNAL_VARS
/// Direction text ("1", "2", "4", "8") -> live depth image shared by clients turned that way.
/mob/var/tmp/list/creature_depth_images = null
/// TRUE while this mob draws only through depth images.
/mob/var/tmp/creature_depth_hidden = FALSE
/// TRUE while hidden if the mob lacked KEEP_TOGETHER beforehand.
/mob/var/tmp/creature_depth_loose = FALSE
/// Remembers whether the mob was grouped before moving limbs attached.
/mob/var/tmp/limbs_grouped = FALSE
/// Stored real layer while this mob's own layer is FLOAT_LAYER.
/mob/var/tmp/creature_depth_layer_kept = MOB_LAYER
/// Mob -> depth image currently in this client's images.
/client/var/tmp/list/creature_depth_shown = null
#endif

/// Lazy global set: mob -> TRUE for every mob currently hidden behind depth images.
var/global/list/creature_depth_hidden_list = null

/// Returns the global set of mobs currently drawn through depth images.
/proc/creature_depth_hidden_mobs()
	if (!creature_depth_hidden_list)
		creature_depth_hidden_list = list()
	return creature_depth_hidden_list

// ---------------------------------------------------------------------------
// Depth key and layer math

/// Returns how near the bottom of a screen turned to d the tile of A lies (larger is nearer).
/proc/creature_depth_key(atom/A, d)
	switch (d)
		if (SOUTH)
			return A.y
		if (EAST)
			return -A.x
		if (WEST)
			return A.x
	return -A.y

/// Returns A's true layer, unwrapping FLOAT_LAYER for depth-hidden mobs.
/proc/creature_depth_true_layer(atom/A)
	if (!A)
		return 0
	if (ismob(A))
		var/mob/M = A
		if (M.creature_depth_hidden && M.layer == FLOAT_LAYER)
			return M.creature_depth_layer_kept
	return A.layer

/// Returns how much of a tile nearer the bottom of a screen turned to d movable A stands
/// due to step_x/step_y inside its tile, bounded within CREATURE_DEPTH_INSIDE of a row.
/proc/creature_depth_inside(atom/movable/A, d)
	switch (d)
		if (SOUTH)
			. = A.step_y
		if (EAST)
			. = -A.step_x
		if (WEST)
			. = A.step_x
		else
			. = -A.step_y
	return clamp(. / 32, -1, 1) * CREATURE_DEPTH_INSIDE

/// Returns the depth-sorted layer for A on a screen turned to cardinal direction d.
/proc/creature_depth_layer(atom/A, d)
	return creature_depth_layer_at(A, creature_depth_key(A, d)) + (istype(A, /atom/movable) ? creature_depth_inside(A, d) * CREATURE_DEPTH_STEP : 0)

/// Returns the depth-sorted layer for A at arbitrary depth tiles down the screen.
/proc/creature_depth_layer_at(atom/A, depth)
	var/key = ((depth %% CREATURE_DEPTH_WRAP) + CREATURE_DEPTH_WRAP) %% CREATURE_DEPTH_WRAP
	var/own = creature_depth_true_layer(A)
	var/band = core_hooks().creature_depth_band(own)
	return band + (key - CREATURE_DEPTH_WRAP / 2) * CREATURE_DEPTH_STEP + (own - band) * CREATURE_DEPTH_SUBLAYER

// ---------------------------------------------------------------------------
// Direct3D 9 render_target terminator overlay

/// Returns an empty KEEP_APART overlay drawn right after a depth image so a colored
/// render_source is never the last draw call (prevents D3D9 device-reset plane loss on resize).
/// Uses core_hooks().free_view_tiles_icon() when supplied, or lazily paints a blank icon from sample.
/proc/creature_depth_after(sample = null)
	var/static/mutable_appearance/after = null
	if (!after)
		var/ic = core_hooks().free_view_tiles_icon()
		if (!ic && sample)
			var/list/states = icon_states(sample)
			var/first = length(states) ? states[1] : ""
			var/icon/blank = icon(sample, first, SOUTH, 1)
			blank.Scale(32, 32)
			blank.DrawBox(null, 1, 1, 32, 32)
			ic = blank
		if (!ic)
			return null
		after = new
		after.icon = ic
		after.icon_state = ""
		after.plane = FLOAT_PLANE
		after.layer = FLOAT_LAYER
		after.appearance_flags = KEEP_APART
		after.mouse_opacity = 0
	return after

// ---------------------------------------------------------------------------
// Mob depth image lifecycle

/// Points depth image I of this hidden mob at the source for cardinal direction d.
/mob/proc/creature_depth_aim(image/I, d)
	var/source = core_hooks().creature_depth_source(src, d)
	if (I.render_source != source)
		I.render_source = source

/// Points every active depth image of this hidden mob at its current source.
/mob/proc/creature_depth_retarget()
	if (!creature_depth_hidden)
		return
	var/datum/core_hooks/H = core_hooks()
	for (var/client/C in H.free_view_clients())
		var/image/I = C.creature_depth_shown ? C.creature_depth_shown[src] : null
		if (!I)
			continue
		if (!H.creature_depth_on_retarget(C, src, I))
			creature_depth_aim(I, H.creature_depth_top(C))

/// Creates a live depth image of this hidden mob for cardinal direction d.
/mob/proc/creature_depth_picture(d)
	var/image/I = image(null, src)
	I.render_source = core_hooks().creature_depth_source(src, d)
	I.appearance_flags = RESET_COLOR | RESET_ALPHA | RESET_TRANSFORM | KEEP_TOGETHER | KEEP_APART
	var/mutable_appearance/after = creature_depth_after(icon)
	if (after)
		I.overlays += after
	return I

/// Returns this mob's shared depth image for cardinal direction d with updated plane and layer.
/mob/proc/creature_depth_image(d)
	var/key = "[d]"
	var/image/I = creature_depth_images ? creature_depth_images[key] : null
	if (!I)
		I = creature_depth_picture(d)
		if (!creature_depth_images)
			creature_depth_images = list()
		creature_depth_images[key] = I
	else
		creature_depth_aim(I, d)
	if (I.plane != plane)
		I.plane = plane
	var/want = creature_depth_layer(src, d)
	if (I.layer != want)
		I.layer = want
	return I

/// Stops this mob drawing itself; only depth images show it while hidden.
/mob/proc/creature_depth_hide()
	if (layer != FLOAT_LAYER)
		creature_depth_layer_kept = layer
		layer = FLOAT_LAYER
	if (creature_depth_hidden)
		return
	creature_depth_hidden = TRUE
	render_target = "*creature-\ref[src]"
	creature_depth_loose = !(appearance_flags & KEEP_TOGETHER)
	appearance_flags |= KEEP_TOGETHER
	core_hooks().creature_depth_on_hid(src, TRUE)

/// Sets this mob's real layer while keeping FLOAT_LAYER intact if depth-hidden.
/mob/proc/creature_depth_set_layer(value)
	if (creature_depth_hidden && layer == FLOAT_LAYER)
		creature_depth_layer_kept = value
	else if (layer != value)
		layer = value

/// Updates KEEP_TOGETHER without disturbing depth-hidden or moving-limb grouping.
/mob/proc/creature_depth_keep_together(together)
	if (creature_depth_hidden)
		creature_depth_loose = !together
#ifdef CORE_HAS_LIMBS
	else if (limb_rig)
		limbs_grouped = together
#else
	else if (core_hooks().creature_depth_has_limbs(src))
		limbs_grouped = together
#endif
	else if (together)
		appearance_flags |= KEEP_TOGETHER
	else
		appearance_flags &= ~KEEP_TOGETHER

/// Restores this mob to direct rendering and strips its depth images from every client.
/mob/proc/creature_depth_show()
	var/datum/core_hooks/H = core_hooks()
	if (creature_depth_hidden_list)
		creature_depth_hidden_list -= src
	if (creature_depth_images || creature_depth_hidden)
		for (var/client/C in H.free_view_clients())
			if (C.creature_depth_shown && C.creature_depth_shown[src])
				C.images -= C.creature_depth_shown[src]
				C.creature_depth_shown -= src
				if (!C.creature_depth_shown.len)
					C.creature_depth_shown = null
		creature_depth_images = null
	if (creature_depth_hidden)
		creature_depth_hidden = FALSE
		render_target = null
		if (creature_depth_loose)
			appearance_flags &= ~KEEP_TOGETHER
		if (layer == FLOAT_LAYER)
			layer = creature_depth_layer_kept
		H.creature_depth_on_hid(src, FALSE)

// ---------------------------------------------------------------------------
// Client depth image management and world pass

/// Returns how many tiles around its eye this client covers for depth images.
/client/proc/creature_depth_radius()
	var/list/size = map_turn_view_size(view)
	return max(round(size[1] / 2), round(size[2] / 2)) + CREATURE_DEPTH_MARGIN

/// Returns the turf this client's view is centered on, or null.
/client/proc/creature_depth_centre()
	return eye ? map_turn_atom_turf(eye) : null

/// Strips every depth image from this client.
/client/proc/creature_depth_clear()
	if (!creature_depth_shown)
		return
	var/list/gone = list()
	for (var/mob/M as anything in creature_depth_shown)
		var/image/I = creature_depth_shown[M]
		if (I)
			gone += I
	if (gone.len)
		images -= gone
	creature_depth_shown = null

/// Returns TRUE when any hidden mob is within this client's depth radius.
/client/proc/creature_depth_sees_any(list/hidden)
	var/turf/centre = creature_depth_centre()
	if (!centre)
		return FALSE
	var/radius = creature_depth_radius()
	for (var/mob/M as anything in hidden)
		if (!M || QDELETED(M))
			continue
		if (M.z == centre.z && get_dist(M, centre) <= radius)
			return TRUE
	return FALSE

/// Computes list(gone, fresh) image diffs for creature_depth_refresh(), withholding unseen mobs from fresh
/// while keeping them in want so creature_depth_sight() can reveal or hide them live.
/proc/creature_depth_refresh_delta(list/shown, list/want, list/unseen = null)
	var/list/gone = null
	if (shown)
		for (var/mob/M as anything in shown)
			if (!M || want[M] != shown[M])
				if (!gone)
					gone = list()
				gone += shown[M]
	var/list/fresh = null
	for (var/mob/M as anything in want)
		if (M && (!shown || shown[M] != want[M]) && !(unseen && unseen[M]))
			if (!fresh)
				fresh = list()
			fresh += want[M]
	return list(gone, fresh)

/// Syncs depth images on this client for hidden mobs around its eye.
/client/proc/creature_depth_refresh(list/near_mobs = null)
	var/turf/centre = creature_depth_centre()
	if (!mob || !centre)
		creature_depth_clear()
		return
	var/datum/core_hooks/H = core_hooks()
	var/d = dir
	var/list/blanked = H.creature_depth_blanked(src)
	var/list/want = list()
	var/list/candidates = near_mobs
	if (!candidates)
		candidates = list()
		for (var/mob/M in range(creature_depth_radius(), centre))
			if (M.creature_depth_hidden)
				candidates += M
	for (var/mob/M as anything in candidates)
		if (!M || QDELETED(M) || !M.creature_depth_hidden)
			continue
		var/image/I = H.creature_depth_resolve_mob(src, M, d, blanked)
		if (I)
			want[M] = I
	var/list/delta = creature_depth_refresh_delta(creature_depth_shown, want, H.creature_depth_unseen(src))
	var/list/gone = delta[1]
	var/list/fresh = delta[2]
	if (gone)
		images -= gone
	if (fresh)
		images += fresh
	H.creature_depth_on_refresh_done(src, want)
	creature_depth_shown = want.len ? want : null

/// Gives this client the picture it has of creature A as A comes into sight, or takes it away: moving limbs draw apart from the body that line of sight blanks, and would show through walls.
/client/proc/creature_depth_sight(atom/A, seen)
	var/image/I = creature_depth_shown ? creature_depth_shown[A] : null
	if (!I)
		return
	if (seen)
		images |= I
	else
		images -= I

/// World pass: hides mobs near any turned client, un-hides the rest, and refreshes all clients.
/proc/creature_depth_update(list/hidden = creature_depth_hidden_mobs())
	var/datum/core_hooks/H = core_hooks()
	var/list/active = H.free_view_clients()
	var/list/near = list()
	var/list/by_client = list()
	for (var/client/C in active)
		if (!H.creature_depth_turned(C) || !C.mob)
			continue
		var/turf/centre = C.creature_depth_centre()
		if (!centre)
			continue
		var/list/seen = list()
		for (var/mob/M in range(C.creature_depth_radius(), centre))
			if (H.creature_depth_fits(M))
				near[M] = TRUE
				seen += M
		by_client[C] = seen
	for (var/mob/M as anything in hidden)
		if (!M || QDELETED(M))
			hidden -= M
		else if (!near[M])
			hidden -= M
			M.creature_depth_show()
	for (var/mob/M in near)
		hidden[M] = TRUE
		M.creature_depth_hide()
	for (var/client/C in active)
		if (!hidden.len)
			if (C.creature_depth_shown)
				C.creature_depth_clear()
		else if (by_client[C])
			C.creature_depth_refresh(by_client[C])
		else if (H.creature_depth_turned(C) || C.creature_depth_shown || C.creature_depth_sees_any(hidden))
			C.creature_depth_refresh()
