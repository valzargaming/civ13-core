// Gravity subsystem: stores per-z gravity overrides and drives the demand-driven
// zero-G drift queue, idling at zero CPU when no movables are drifting.

// Uninitialized global pointer: zero opcodes in BYOND's global initialiser.
var/global/datum/subsystem/env_gravity/SSenv_gravity

/// Returns the gravity subsystem singleton, resolving via scheduler() or lazy creation.
/proc/env_gravity_ss()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/subsystem/env_gravity
#endif
	if (SSenv_gravity && !QDELETED(SSenv_gravity))
		return SSenv_gravity
	var/datum/scheduler/M = scheduler()
	if (M && M.subsystems)
		var/datum/subsystem/env_gravity/found = M.get(/datum/subsystem/env_gravity)
		if (found && !QDELETED(found))
			SSenv_gravity = found
			if (!SSenv_gravity.initialized)
				SSenv_gravity.Initialize()
				SSenv_gravity.initialized = TRUE
			return SSenv_gravity
	SSenv_gravity = new /datum/subsystem/env_gravity
	SSenv_gravity.Initialize()
	SSenv_gravity.initialized = TRUE
	return SSenv_gravity

/datum/subsystem/env_gravity
	name = "Env Gravity"
	wait = 5
	priority = 45
	// Lazy per-z gravity overrides: "[z]" -> scalar G.
	var/list/z_gravity = null
	// Demand-driven zero-G drift queue: atom/movable -> direction bitmask.
	var/list/drifters = null
	// Resumable work snapshot for MC_TICK_CHECK across ticks.
	var/tmp/list/current_run = null
	// Telemetry counter: increments only when drifters is non-empty (0 while idle).
	var/tmp/ticks_active = 0

/datum/subsystem/env_gravity/Initialize()
	if (SSenv_gravity && SSenv_gravity != src)
		z_gravity = SSenv_gravity.z_gravity
		if (length(SSenv_gravity.drifters))
			var/list/prev = SSenv_gravity.drifters.Copy()
			for (var/atom/movable/AM in prev)
				var/d = prev[AM]
				SSenv_gravity.stop_drift(AM)
				if (!QDELETED(AM))
					start_drift(AM, d)
	SSenv_gravity = src
	return SS_INIT_SUCCESS

/datum/subsystem/env_gravity/on_scheduler_ready()
	_sync_next_fire()

/datum/subsystem/env_gravity/schedule_next_fire()
	_sync_next_fire()

/datum/subsystem/env_gravity/proc/_sync_next_fire()
	if (length(drifters))
		next_fire = max(round_started + wait, world.time)
	else
		next_fire = SS_IDLE_NEXT_FIRE

/// Sets or clears a z-level gravity override (null clears).
/datum/subsystem/env_gravity/proc/set_z_gravity(z, g)
	if (!isnum(z) || z < 1)
		return null
	var/zkey = "[z]"
	if (isnull(g))
		LAZYREMOVE(z_gravity, zkey)
		return null
	if (!isnum(g))
		return get_z_gravity(z)
	var/clamped = clamp(g, 0, ENV_GRAVITY_MAX)
	LAZYSET(z_gravity, zkey, clamped)
	return clamped

/// Returns the explicit z-level gravity override for z, or null when unset.
/datum/subsystem/env_gravity/proc/get_z_gravity(z)
	if (!z_gravity || !isnum(z))
		return null
	var/val = z_gravity["[z]"]
	return isnum(val) ? val : null

/// Adds or updates AM in the active zero-G drift queue.
/datum/subsystem/env_gravity/proc/start_drift(atom/movable/AM, dir)
	if (!istype(AM) || QDELETED(AM) || !isnum(dir) || !(dir & (NORTH | SOUTH | EAST | WEST)))
		return FALSE
	if (!is_registered(AM, COMSIG_QDELETED))
		RegisterSignal(AM, COMSIG_QDELETED, PROC_REF(on_drifter_qdeleted))
	LAZYSET(drifters, AM, dir)
	wake()
	return TRUE

/// Removes AM from the active zero-G drift queue.
/datum/subsystem/env_gravity/proc/stop_drift(atom/movable/AM)
	if (!drifters || !(AM in drifters))
		return FALSE
	LAZYREMOVE(drifters, AM)
	if (istype(AM) && !QDESTROYING(AM))
		UnregisterSignal(AM, COMSIG_QDELETED)
	return TRUE

/datum/subsystem/env_gravity/proc/on_drifter_qdeleted(datum/source, force)
	SIGNAL_HANDLER
	LAZYREMOVE(drifters, source)

/// Advances a single drifting movable by one step, auto-stopping on gravity, traction,
/// container entry, map edge, or obstacle collision. Returns TRUE if AM moved.
/datum/subsystem/env_gravity/proc/_step_drifter(atom/movable/AM)
	if (QDELETED(AM))
		LAZYREMOVE(drifters, AM)
		return FALSE
	var/turf/T = isturf(AM.loc) ? AM.loc : null
	if (!T)
		stop_drift(AM)
		return FALSE
	if (env_gravity_at(AM, T) > ENV_GRAVITY_ZERO_THRESHOLD || core_hooks().env_movable_has_traction(AM, T))
		stop_drift(AM)
		return FALSE
	var/drift_dir = drifters ? drifters[AM] : 0
	if (!drift_dir)
		stop_drift(AM)
		return FALSE
	var/turf/next_t = get_step(T, drift_dir)
	if (!next_t || next_t == T)
		stop_drift(AM)
		return FALSE
	var/moved = step(AM, drift_dir)
	if (!moved || AM.loc == T)
		stop_drift(AM)
		return FALSE
	var/turf/after_t = isturf(AM.loc) ? AM.loc : null
	if (!after_t || env_gravity_at(AM, after_t) > ENV_GRAVITY_ZERO_THRESHOLD || core_hooks().env_movable_has_traction(AM, after_t))
		stop_drift(AM)
	return TRUE

/// Deterministically advances all active zero-G drifters by one step.
/// Returns the number of movables that stepped (0 when idle).
/datum/subsystem/env_gravity/proc/step_once()
	if (!length(drifters))
		return 0
	ticks_active++
	var/list/batch = drifters.Copy()
	var/moved_count = 0
	for (var/atom/movable/AM in batch)
		if (!drifters || !(AM in drifters))
			continue
		if (_step_drifter(AM))
			moved_count++
	return moved_count

/datum/subsystem/env_gravity/fire(resumed = FALSE)
	if (core_hooks().save_in_progress() || core_hooks().load_in_progress())
		return
	if (!resumed)
		if (!length(drifters))
			return
		ticks_active++
		current_run = drifters.Copy()
	var/list/run = current_run
	while (length(run))
		var/atom/movable/AM = run[run.len]
		run.len--
		if (drifters && (AM in drifters))
			_step_drifter(AM)
		if (MC_TICK_CHECK)
			return
	current_run = null
