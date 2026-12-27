// Whole-body transform motion (core/modules/body_motion).
//
// Animates a mob's transform around a foot pivot using short parallel animate()
// sequences, ending back on the mob's rest transform. Keeps pixel_x/pixel_y and
// pixel_w/pixel_z channels untouched so lunges and movement glides are never cut.
//
// Game-neutral foundation extracted from Civ13's body_motion.dm.
// All game-specific policy (config level, client/LOS watcher checks, posture
// transforms, limb rig view leans, combat/locomotion triggers) lives on
// /datum/core_hooks or in the game's own callers.

// ---------------------------------------------------------------------------
// Core hooks for whole-body motion

/// Returns the active body motion level (BODY_MOTION_OFF, BODY_MOTION_REDUCED or BODY_MOTION_FULL).
/datum/core_hooks/proc/body_motion_level()
	return BODY_MOTION_FULL

/// Returns TRUE when a viewer is close enough to see mob M move, so animating is worthwhile.
/datum/core_hooks/proc/body_motion_watched(mob/M)
	return M && !!M.client

/// Returns the rest transform matrix mob M settles back to after a body motion ends.
/datum/core_hooks/proc/body_motion_rest_transform(mob/M)
	return matrix()

/// Returns TRUE when mob M is currently drawn turned on its side (such as lying or prone).
/datum/core_hooks/proc/body_motion_is_turned(mob/M)
	return FALSE

/// Returns TRUE when mob M is dead and should not start new active motions.
/datum/core_hooks/proc/body_motion_is_dead(mob/M)
	return FALSE

/// Hook called whenever mob M claims a new body motion of priority and duration, settling to rest.
/datum/core_hooks/proc/body_motion_on_claim(mob/M, priority, duration, matrix/rest)
	return

/// Hook called when a directional motion plays on mob M with precomputed turned-view leans (associative map from "90", "180", "270" to keyframe lists).
/datum/core_hooks/proc/body_motion_on_way_play(mob/M, list/leans, delay = 0)
	return

// ---------------------------------------------------------------------------
// Mob state vars

#ifndef CORE_BODY_MOTION_EXTERNAL_VARS
/mob
	/// world.time the running body motion ends; transform belongs to it until then.
	var/tmp/body_motion_until = 0
	/// Priority of the currently running body motion.
	var/tmp/body_motion_priority = 0
	/// world.time the last body motion started.
	var/tmp/body_motion_started = -100
	/// Monotonic counter of motion claims on this mob.
	var/tmp/body_motion_serial = 0
	/// The rest transform the running body motion settles back to.
	var/tmp/matrix/body_motion_rest = null
#endif

// ---------------------------------------------------------------------------
// Pure transform and keyframe math

/// Returns TRUE when two transform matrices have identical affine components.
/proc/body_motion_matrix_same(matrix/A, matrix/B)
	if (!A || !B)
		return FALSE
	return A.a == B.a && A.b == B.b && A.c == B.c && A.d == B.d && A.e == B.e && A.f == B.f

/// Returns a transform based on rest, pivoted at pivot_y pixels below centre, squashed vertically by squash_y, turned clockwise by degrees and shifted by dx, dy.
/proc/body_motion_matrix(matrix/rest, dx = 0, dy = 0, degrees = 0, squash_y = 1, pivot_y = 16)
	var/matrix/M = rest ? matrix(rest) : matrix()
	if (degrees || squash_y != 1)
		M.Translate(0, pivot_y)
		if (squash_y != 1)
			M.Scale(1, squash_y)
		if (degrees)
			M.Turn(degrees)
		M.Translate(0, -pivot_y)
	if (dx || dy)
		M.Translate(dx, dy)
	return M

/// Returns the x, y and roll steps for a facing direction as list(x, y, roll). East and west lean by turning; north and south shift without rolling.
/proc/body_motion_forward(direction)
	var/x = (direction & EAST) ? 1 : ((direction & WEST) ? -1 : 0)
	var/y = (direction & NORTH) ? 1 : ((direction & SOUTH) ? -1 : 0)
	if (x)
		return list(x, 0, x)
	return list(0, y, 0)

/// Returns the transform of one keyframe list(dx, dy, degrees, squash_y, time, easing, optional north_south_squash_y) against rest. When way is set, shift and lean follow that map direction.
/proc/body_motion_key(matrix/rest, list/key, way = null, pivot_y = 16)
	if (isnull(way))
		return body_motion_matrix(rest, key[1], key[2], key[3], key[4], pivot_y)
	var/list/f = body_motion_forward(way)
	return body_motion_matrix(rest, key[1] * f[1], key[1] * f[2] + key[2], key[3] * f[3], (key.len > 6 && !f[3]) ? key[7] : key[4], pivot_y)

/// Returns the recoil transform of a body knocked in direction from rest. When turned is TRUE, the body only shifts without rolling.
/proc/body_motion_away_matrix(matrix/rest, direction, turned = FALSE, pivot_y = 16)
	var/dx = (direction & EAST) ? 1 : ((direction & WEST) ? -1 : 0)
	var/dy = (direction & NORTH) ? 1 : ((direction & SOUTH) ? -1 : 0)
	if (turned)
		return body_motion_matrix(rest, dx * 2, dy * 2, 0, 1, pivot_y)
	// Positive turns are clockwise: pushed east, the head leans east.
	return body_motion_matrix(rest, dx * 3, dy * 3, dx * 8, 1, pivot_y)

/// Returns the total duration in deciseconds of a keyframe list.
/proc/body_motion_keys_duration(list/keys)
	if (!keys || !keys.len)
		return 0
	var/total = 0
	for (var/list/key in keys)
		total += key[5]
	return total

/// Returns relative lean keyframe lists keyed by "90", "180", "270" for turned-map views following a directional motion along way.
/proc/body_motion_turned_leans(matrix/rest, list/keys, way, list/base_mats = null, pivot_y = 16)
	if (!way || !keys || !keys.len)
		return null
	if (!base_mats)
		base_mats = list()
		for (var/list/key in keys)
			base_mats += body_motion_key(rest, key, way, pivot_y)
	var/list/inv_mats = list()
	for (var/matrix/M as anything in base_mats)
		inv_mats += ~M
	var/list/leans = list()
	for (var/by in list(90, 180, 270))
		var/turned_way = turn(way, by)
		var/list/moves = list()
		for (var/i = 1 to keys.len)
			var/list/key = keys[i]
			moves += list(list(body_motion_key(rest, key, turned_way, pivot_y) * inv_mats[i], key[5], key[6]))
		leans["[by]"] = moves
	return leans

/// Returns relative lean keyframe lists keyed by "90", "180", "270" for turned-map views following a hit recoil along direction.
/proc/body_motion_recoil_leans(matrix/rest, direction, turned = FALSE, matrix/away = null, pivot_y = 16)
	if (!direction)
		return null
	if (!away)
		away = body_motion_away_matrix(rest, direction, turned, pivot_y)
	var/matrix/inv_away = ~away
	var/list/leans = list()
	for (var/by in list(90, 180, 270))
		var/matrix/over = body_motion_away_matrix(rest, turn(direction, by), turned, pivot_y) * inv_away
		leans["[by]"] = list(list(over, 1, LINEAR_EASING), list(matrix(), 2, SINE_EASING | EASE_IN))
	return leans

// ---------------------------------------------------------------------------
// Standard game-neutral keyframe presets

/// Returns a keyframe list for a standard whole-body emote (nod, shake, bow, shrug, wave, cough, sneeze, salute) facing direction, or null if unknown.
/proc/body_motion_emote_keys(act, direction = SOUTH)
	var/list/f = body_motion_forward(direction)
	switch (act)
		if ("nod")
			return list(
				list(0, -1, 0, 1, 1, SINE_EASING),
				list(0, 0, 0, 1, 1, SINE_EASING),
				list(0, -1, 0, 1, 1, SINE_EASING),
				list(0, 0, 0, 1, 1, SINE_EASING),
			)
		if ("shake")
			return list(
				list(-1, 0, 0, 1, 1, SINE_EASING),
				list(1, 0, 0, 1, 2, SINE_EASING),
				list(0, 0, 0, 1, 1, SINE_EASING),
			)
		if ("bow")
			var/squash = f[3] ? 1 : 0.9
			return list(
				list(2 * f[1], 2 * f[2], 12 * f[3], squash, 2, SINE_EASING),
				list(2 * f[1], 2 * f[2], 12 * f[3], squash, 2, LINEAR_EASING),
				list(0, 0, 0, 1, 2, SINE_EASING | EASE_OUT),
			)
		if ("shrug")
			return list(
				list(0, 2, 0, 1, 1, QUAD_EASING | EASE_OUT),
				list(0, 2, 0, 1, 1, LINEAR_EASING),
				list(0, 0, 0, 1, 2, SINE_EASING | EASE_IN),
			)
		if ("wave")
			return list(
				list(0, 1, 0, 1, 1, QUAD_EASING | EASE_OUT),
				list(0, 1, 0, 1, 3, LINEAR_EASING),
				list(0, 0, 0, 1, 1, SINE_EASING),
			)
		if ("cough")
			return list(
				list(f[1], f[2], 6 * f[3], 0.96, 1, QUAD_EASING | EASE_OUT),
				list(0, 0, 0, 1, 1, SINE_EASING),
				list(f[1], f[2], 6 * f[3], 0.96, 1, QUAD_EASING | EASE_OUT),
				list(0, 0, 0, 1, 2, SINE_EASING | EASE_IN),
			)
		if ("sneeze")
			return list(
				list(-f[1], 1 - f[2], 0, 1, 2, SINE_EASING),
				list(2 * f[1], 2 * f[2], 8 * f[3], 0.94, 1, QUAD_EASING | EASE_IN),
				list(0, 0, 0, 1, 2, SINE_EASING | EASE_OUT),
			)
		if ("salute")
			return list(
				list(0, 1, 0, 1, 1, QUAD_EASING | EASE_OUT),
				list(0, 1, 0, 1, 4, LINEAR_EASING),
				list(0, 0, 0, 1, 1, SINE_EASING),
			)
	return null

/// Returns a 5-decisecond working lunge keyframe list toward direction.
/proc/body_motion_work_keys(direction = SOUTH)
	var/list/f = body_motion_forward(direction)
	return list(
		list(-f[1], -f[2], -4 * f[3], 1, 1, LINEAR_EASING),
		list(2 * f[1], 2 * f[2], 6 * f[3], 1, 2, QUAD_EASING | EASE_IN),
		list(0, 0, 0, 1, 2, SINE_EASING | EASE_OUT),
	)

/// Returns a 3-decisecond settling dip keyframe list (such as sitting down).
/proc/body_motion_settle_keys()
	return list(
		list(0, -2, 0, 0.9, 1, QUAD_EASING | EASE_IN),
		list(0, 0, 0, 1, 2, SINE_EASING | EASE_OUT),
	)

// ---------------------------------------------------------------------------
// Generic /mob motion playback engine

/// Returns TRUE when a body motion of priority and min_level may start now on this mob.
/mob/proc/body_motion_can_play(priority, min_level = BODY_MOTION_REDUCED)
	var/datum/core_hooks/H = core_hooks()
	if (H.body_motion_level() < min_level || QDELETED(src) || !isturf(loc))
		return FALSE
	if (!H.body_motion_watched(src))
		return FALSE
	if (world.time < body_motion_until && priority < body_motion_priority)
		return FALSE
	if (priority < BODY_MOTION_PRIORITY_POSTURE && priority <= body_motion_priority && world.time < body_motion_started + BODY_MOTION_MIN_GAP)
		return FALSE
	return TRUE

/// Records a body motion claim of priority and duration on this mob, remembering rest.
/mob/proc/body_motion_claim(priority, duration, matrix/rest)
	body_motion_priority = priority
	body_motion_started = world.time
	body_motion_serial++
	body_motion_until = world.time + duration
	body_motion_rest = rest
	core_hooks().body_motion_on_claim(src, priority, duration, rest)

/// Plays a sequence of body motion keyframes on this mob if allowed. Returns TRUE when started.
/mob/proc/body_motion_play(priority, min_level, list/keys, turned_ok = FALSE, way = null, pivot_y = 16)
	var/datum/core_hooks/H = core_hooks()
	if (!keys || !keys.len || (H.body_motion_is_turned(src) && !turned_ok) || H.body_motion_is_dead(src))
		return FALSE
	if (!body_motion_can_play(priority, min_level))
		return FALSE
	var/matrix/rest = H.body_motion_rest_transform(src)
	var/total = body_motion_keys_duration(keys)
	body_motion_claim(priority, total, rest)
	var/list/base_mats = list()
	for (var/list/key in keys)
		base_mats += body_motion_key(rest, key, way, pivot_y)
	if (way)
		var/list/leans = body_motion_turned_leans(rest, keys, way, base_mats, pivot_y)
		if (leans)
			H.body_motion_on_way_play(src, leans, 0)
	var/first = TRUE
	for (var/i = 1 to keys.len)
		var/list/key = keys[i]
		var/matrix/M = base_mats[i]
		if (first)
			animate(src, transform = M, time = key[5], easing = key[6], flags = ANIMATION_PARALLEL, tag = BODY_MOTION_TAG)
			first = FALSE
		else
			animate(transform = M, time = key[5], easing = key[6])
	return TRUE

/// Plays a combat hit recoil along direction (optionally delayed by delay deciseconds) on this mob. Returns TRUE when started.
/mob/proc/body_motion_recoil_play(direction, delay = 0, pivot_y = 16)
	var/datum/core_hooks/H = core_hooks()
	if (!direction || H.body_motion_is_dead(src))
		return FALSE
	if (!body_motion_can_play(BODY_MOTION_PRIORITY_COMBAT))
		return FALSE
	var/matrix/rest = H.body_motion_rest_transform(src)
	var/turned = H.body_motion_is_turned(src)
	var/matrix/away = body_motion_away_matrix(rest, direction, turned, pivot_y)
	body_motion_claim(BODY_MOTION_PRIORITY_COMBAT, 3 + delay, rest)
	var/list/leans = body_motion_recoil_leans(rest, direction, turned, away, pivot_y)
	if (leans)
		H.body_motion_on_way_play(src, leans, delay)
	if (delay)
		animate(src, transform = rest, time = delay, flags = ANIMATION_PARALLEL, tag = BODY_MOTION_TAG)
		animate(transform = away, time = 1, easing = LINEAR_EASING)
	else
		animate(src, transform = away, time = 1, easing = LINEAR_EASING, flags = ANIMATION_PARALLEL, tag = BODY_MOTION_TAG)
	animate(transform = rest, time = 2, easing = SINE_EASING | EASE_IN)
	return TRUE

/// Clears this mob's running body motion claim and optionally restores its transform to rest.
/mob/proc/body_motion_stop(matrix/rest = null)
	body_motion_until = 0
	body_motion_priority = 0
	body_motion_rest = null
	if (rest)
		transform = rest
