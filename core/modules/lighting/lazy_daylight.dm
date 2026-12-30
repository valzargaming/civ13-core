// Area-driven Lazy Daylight controller (/datum/lazy_daylight).
//
// Eliminates upfront per-turf lighting overlays and lighting corners across large fixed maps:
// - Each dynamic-lit /area receives one shared daylight image in area.overlays on the lighting plane.
// - Time-of-day transitions redraw O(#areas) images instead of sweeping 175k-500k turf overlays.
// - Individual turfs receive a pooled lighting overlay and corners only when a lamp reaches them,
//   and return the overlay to a population-scaled spare pool once the last lamp turns off.

var/global/datum/lazy_daylight/lazy_daylight_instance = null

/// Returns the global /datum/lazy_daylight singleton, creating it only when create is TRUE.
/proc/lazy_daylight_controller(create = FALSE)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/lazy_daylight
#endif
	if (lazy_daylight_instance && !QDELETED(lazy_daylight_instance))
		return lazy_daylight_instance
	if (!create)
		return null
	lazy_daylight_instance = new /datum/lazy_daylight
	return lazy_daylight_instance

/datum/lazy_daylight
	// Lazy assoc map: /area -> /image drawn on the lighting plane for all plain-daylight tiles in that area.
	var/list/daylit = null
	// Lazy assoc map: "[z]" -> TRUE for z-levels currently managed by area-driven lazy daylight.
	var/list/managed_z = null
	// Last rendered daylight state key returned by core_hooks().lazy_daylight_state_key().
	var/daylight_key = null
	// Population-scaled pool of detached lighting overlays ready for reuse by lamps.
	var/list/spare_overlays = null
	// Coalesced pending unlight checks: /turf -> TRUE so multi-corner light updates check each turf once.
	var/tmp/list/pending_unlights = null
	var/min_pool = LAZY_DAYLIGHT_MIN_POOL
	var/per_visitor_pool = LAZY_DAYLIGHT_PER_VISITOR_POOL
	var/max_pool = LAZY_DAYLIGHT_MAX_POOL
	// Telemetry counters.
	var/tmp/areas_lit = 0
	var/tmp/tiles_lit = 0
	var/tmp/tiles_unlit = 0
	var/tmp/unlights_coalesced = 0
	var/tmp/pool_hits = 0
	var/tmp/pool_trimmed = 0
	var/tmp/daylight_redraws = 0

/datum/lazy_daylight/Destroy(force = FALSE)
	pending_unlights = null
	drain_pool()
	if (daylit)
		for (var/area/A as anything in daylit)
			var/image/I = daylit[A]
			if (istype(A) && I)
				A.overlays -= I
		daylit = null
	managed_z = null
	if (lazy_daylight_instance == src)
		lazy_daylight_instance = null
	return ..()

/// Marks z-level z as managed (or unmanaged when enabled is FALSE).
/datum/lazy_daylight/proc/set_z_managed(z, enabled = TRUE)
	if (!isnum(z) || z < 1)
		return FALSE
	var/zkey = "[round(z)]"
	if (enabled)
		LAZYSET(managed_z, zkey, TRUE)
	else
		LAZYREMOVE(managed_z, zkey)
	return TRUE

/// TRUE when z-level z is managed by this controller.
/datum/lazy_daylight/proc/manages_z(z)
	if (!managed_z || !isnum(z) || z < 1)
		return FALSE
	return managed_z["[round(z)]"] ? TRUE : FALSE

/// TRUE when turf T lies on a managed z-level.
/datum/lazy_daylight/proc/manages_turf(turf/T)
	return isturf(T) && manages_z(T.z)

/// Computes the current spare overlay pool cap scaled by active online visitors.
/datum/lazy_daylight/proc/pool_cap()
	var/visitors = max(0, round(core_hooks().lazy_daylight_active_visitors()))
	if (visitors <= 0)
		return min_pool
	return clamp(min_pool + visitors * per_visitor_pool, min_pool, max_pool)

/// Pops one reusable overlay from spare_overlays, or returns null when the pool is empty.
/datum/lazy_daylight/proc/take_overlay()
	if (!length(spare_overlays))
		return null
	var/atom/movable/O = spare_overlays[spare_overlays.len]
	spare_overlays.len--
	if (!O || QDELETED(O))
		return null
	pool_hits++
	return O

/// Parks detached overlay O in spare_overlays when under pool_cap(), or deletes it when full.
/datum/lazy_daylight/proc/park_overlay(atom/movable/O)
	if (!istype(O) || QDELETED(O))
		return FALSE
	O.loc = null
	if (length(spare_overlays) < pool_cap())
		LAZYADD(spare_overlays, O)
		return TRUE
	qdel(O)
	return FALSE

/// Trims spare_overlays down to target_cap (defaults to current population-scaled pool_cap()).
/datum/lazy_daylight/proc/trim_pool(target_cap = -1)
	if (!length(spare_overlays))
		return 0
	var/cap = target_cap >= 0 ? round(target_cap) : pool_cap()
	var/trimmed = 0
	while (spare_overlays && spare_overlays.len > cap)
		var/atom/movable/O = spare_overlays[spare_overlays.len]
		spare_overlays.len--
		if (O && !QDELETED(O))
			qdel(O)
		trimmed++
	if (spare_overlays && !spare_overlays.len)
		spare_overlays = null
	pool_trimmed += trimmed
	return trimmed

/// Releases all parked spare overlays immediately.
/datum/lazy_daylight/proc/drain_pool()
	return trim_pool(0)

/// Ensures dynamic-lit area A carries its shared daylight image and draws its current daylight appearance.
/datum/lazy_daylight/proc/ensure_area(area/A)
	if (!istype(A))
		return FALSE
	var/datum/core_hooks/hooks = core_hooks()
	if (!hooks.lazy_daylight_area_dynamic(A))
		return FALSE
	if (daylit && daylit[A])
		return TRUE
	var/image/I = hooks.lazy_daylight_make_area_image(A)
	if (!I)
		return FALSE
	if (!daylit)
		daylit = list()
	daylit[A] = I
	areas_lit = daylit.len
	draw_area(A)
	return TRUE

/// Redraws area A's shared daylight image for the current time of day.
/datum/lazy_daylight/proc/draw_area(area/A)
	if (!daylit || !istype(A))
		return FALSE
	var/image/I = daylit[A]
	if (!I)
		return FALSE
	A.overlays -= I
	core_hooks().lazy_daylight_update_area_image(A, I)
	A.overlays += I
	return TRUE

/// Discovers managed z-levels from core_hooks().lazy_daylight_enabled(z) and lights all dynamic areas with turfs on them.
/datum/lazy_daylight/proc/sync_world_areas(max_z = 0)
	var/datum/core_hooks/hooks = core_hooks()
	var/top_z = (isnum(max_z) && max_z >= 1) ? min(world.maxz, round(max_z)) : world.maxz
	var/any_managed = FALSE
	for (var/z in 1 to top_z)
		if (hooks.lazy_daylight_enabled(z))
			set_z_managed(z, TRUE)
			any_managed = TRUE
	if (!any_managed)
		return 0
	var/added = 0
	for (var/area/A in world)
		if (!A.x && !A.z)
			continue
		if (!hooks.lazy_daylight_area_dynamic(A))
			continue
		// An area whose contents include any turf on a managed z-level receives its area daylight image.
		var/on_managed = manages_z(A.z)
		if (!on_managed)
			for (var/turf/T in A)
				if (manages_z(T.z))
					on_managed = TRUE
					break
		if (on_managed && (!daylit || !daylit[A]))
			if (ensure_area(A))
				added++
	daylight_key = hooks.lazy_daylight_state_key()
	return added

/// Handles a turf moving into new_area on a managed z-level. Returns FALSE when T is not managed.
/datum/lazy_daylight/proc/light_new_area(turf/T, area/new_area)
	if (!manages_turf(T))
		return FALSE
	if (istype(new_area))
		ensure_area(new_area)
	return TRUE

/// Redraws all managed area daylight images whenever the game's daylight state key changes (or when force is TRUE).
/datum/lazy_daylight/proc/follow_daylight(force = FALSE)
	if (!length(managed_z))
		return FALSE
	var/datum/core_hooks/hooks = core_hooks()
	var/key = hooks.lazy_daylight_state_key()
	if (!force && !isnull(daylight_key) && key == daylight_key)
		return FALSE
	daylight_key = key
	if (daylit)
		for (var/area/A as anything in daylit)
			if (istype(A))
				draw_area(A)
	daylight_redraws++
	trim_pool()
	return TRUE

/// Allocates or reuses a per-turf lighting overlay and corners on T for an active light source.
/datum/lazy_daylight/proc/light_tile(turf/T)
	if (!manages_turf(T))
		return FALSE
	if (pending_unlights && pending_unlights[T])
		pending_unlights -= T
		if (!pending_unlights.len)
			pending_unlights = null
	if (istype(T.loc, /area))
		ensure_area(T.loc)
	if (core_hooks().lazy_daylight_light_turf(T, src))
		tiles_lit++
		return TRUE
	return FALSE

/// Reclaims T's lighting overlay back into spare_overlays once no light source reaches T or its corners.
/datum/lazy_daylight/proc/unlight_tile(turf/T)
	if (!manages_turf(T))
		return FALSE
	if (pending_unlights && pending_unlights[T])
		pending_unlights -= T
		if (!pending_unlights.len)
			pending_unlights = null
	if (core_hooks().lazy_daylight_unlight_turf(T, src))
		tiles_unlit++
		return TRUE
	return FALSE

/// Queues turf T for a coalesced unlight check during flush_unlights().
/// A lamp touching 4 shared corners of up to 49 turfs calls this per corner without re-checking T 4 times.
/datum/lazy_daylight/proc/queue_unlight(turf/T)
	if (!manages_turf(T))
		return FALSE
	if (!pending_unlights)
		pending_unlights = list()
	else if (pending_unlights[T])
		unlights_coalesced++
		return TRUE
	pending_unlights[T] = TRUE
	return TRUE

/// Drains up to budget (0 = all) queued turfs from pending_unlights and reclaims any no-longer-lit overlays.
/// Returns the number of turfs reclaimed.
/datum/lazy_daylight/proc/flush_unlights(budget = 0)
	if (!length(pending_unlights))
		pending_unlights = null
		return 0
	var/limit = (isnum(budget) && budget >= 1) ? round(budget) : 0
	var/processed = 0
	var/reclaimed = 0
	while (pending_unlights && pending_unlights.len && (!limit || processed < limit))
		var/turf/T = pending_unlights[1]
		pending_unlights -= T
		processed++
		if (isturf(T) && manages_z(T.z) && core_hooks().lazy_daylight_unlight_turf(T, src))
			tiles_unlit++
			reclaimed++
	if (pending_unlights && !pending_unlights.len)
		pending_unlights = null
	return reclaimed

/// Compact diagnostic snapshot for agent and lifecycle telemetry.
/datum/lazy_daylight/proc/telemetry()
	var/list/zlist = list()
	if (managed_z)
		for (var/zkey in managed_z)
			zlist += text2num(zkey)
	return list(
		"managed_z" = zlist,
		"areas_lit" = length(daylit),
		"daylight_key" = daylight_key,
		"spare_overlays" = length(spare_overlays),
		"pending_unlights" = length(pending_unlights),
		"pool_cap" = pool_cap(),
		"tiles_lit" = tiles_lit,
		"tiles_unlit" = tiles_unlit,
		"unlights_coalesced" = unlights_coalesced,
		"pool_hits" = pool_hits,
		"pool_trimmed" = pool_trimmed,
		"daylight_redraws" = daylight_redraws,
	)
