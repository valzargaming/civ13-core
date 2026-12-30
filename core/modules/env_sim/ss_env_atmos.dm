// Atmospheric and underwater subsystem (/datum/subsystem/env_atmos).
// Drives bounded dirty topology rebuilds, active-zone hull stress, zone-registered devices,
// and portal flux equalization while idling at O(0) CPU once zones converge to equilibrium.

// Uninitialized global pointer: zero opcodes in BYOND's global initialiser.
var/global/datum/subsystem/env_atmos/SSenv_atmos

/// Returns the atmospherics subsystem singleton, resolving via scheduler() or lazy creation.
/proc/env_atmos_ss()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/subsystem/env_atmos // checked by DreamChecker; nothing at compile time
#endif
	if (SSenv_atmos && !QDELETED(SSenv_atmos))
		return SSenv_atmos
	var/datum/scheduler/M = scheduler()
	if (M && M.subsystems)
		var/datum/subsystem/env_atmos/found = M.get(/datum/subsystem/env_atmos)
		if (found && !QDELETED(found))
			SSenv_atmos = found
			if (!SSenv_atmos.initialized)
				SSenv_atmos.Initialize()
				SSenv_atmos.initialized = TRUE
			return SSenv_atmos
	SSenv_atmos = new /datum/subsystem/env_atmos
	SSenv_atmos.Initialize()
	SSenv_atmos.initialized = TRUE
	return SSenv_atmos

/datum/subsystem/env_atmos
	name = "Env Atmos"
	wait = 5
	priority = 60
	init_order = 10
	// All live /datum/env_zone datums (lazy).
	var/list/zones = null
	// Non-quiescent zones needing solver work (lazy). Empty => 0 CPU per tick.
	var/list/active_zones = null
	// Coalesced pending topology edits: turf -> storey bitmask (lazy).
	var/list/dirty_cells = null
	// Resumable snapshot across MC_TICK_CHECK yields.
	var/tmp/list/current_run = null
	// Portals already stepped in the current round: portal -> active_bool.
	var/tmp/list/stepped_portals = null
	// 0 = topology rebuild phase, 1 = active zone/portal solver phase.
	var/tmp/run_phase = 0
	var/tmp/run_dt = 0.5
	var/tmp/dirty_processed_round = 0
	var/next_zone_id = 0
	var/tmp/ticks_active = 0
	var/tmp/steps_run = 0
	var/tmp/last_active_count = 0
	var/tmp/last_dirty_count = 0

/datum/subsystem/env_atmos/Initialize()
	if (SSenv_atmos && SSenv_atmos != src)
		zones = SSenv_atmos.zones
		active_zones = SSenv_atmos.active_zones
		dirty_cells = SSenv_atmos.dirty_cells
		next_zone_id = SSenv_atmos.next_zone_id
	SSenv_atmos = src
	return SS_INIT_SUCCESS

/datum/subsystem/env_atmos/on_scheduler_ready()
	_sync_next_fire()

/datum/subsystem/env_atmos/schedule_next_fire()
	_sync_next_fire()

/datum/subsystem/env_atmos/proc/_sync_next_fire()
	if (length(dirty_cells) || length(active_zones))
		next_fire = max(round_started + wait, world.time)
	else
		next_fire = SS_IDLE_NEXT_FIRE

/// Registers a newly created zone and assigns a monotonic scalar ID.
/datum/subsystem/env_atmos/proc/register_zone(datum/env_zone/Z)
	if (!istype(Z) || QDELETED(Z))
		return FALSE
	if (isnull(Z.id))
		next_zone_id++
		Z.id = "z[next_zone_id]"
	LAZYINITLIST(zones)
	if (!(Z in zones))
		zones += Z
	return TRUE

/// Unregisters a destroyed zone from live and active sets.
/datum/subsystem/env_atmos/proc/unregister_zone(datum/env_zone/Z)
	if (!Z)
		return
	LAZYREMOVE(active_zones, Z)
	LAZYREMOVE(zones, Z)

/// Places zone Z into the active solver set.
/datum/subsystem/env_atmos/proc/wake_zone(datum/env_zone/Z)
	if (!istype(Z) || QDELETED(Z))
		return FALSE
	Z.active = TRUE
	LAZYINITLIST(active_zones)
	if (!(Z in active_zones))
		active_zones += Z
	wake()
	return TRUE

/// Removes zone Z from the active solver set (quiescent O(0) idle).
/datum/subsystem/env_atmos/proc/sleep_zone(datum/env_zone/Z)
	if (!Z)
		return
	Z.active = FALSE
	LAZYREMOVE(active_zones, Z)

/// Coalesces a dirty turf and storey bitmask into the bounded topology rebuild queue.
/datum/subsystem/env_atmos/proc/mark_dirty(turf/T, storey_mask)
	if (!isturf(T) || !storey_mask)
		return
	LAZYINITLIST(dirty_cells)
	dirty_cells[T] = (dirty_cells[T] || 0) | storey_mask
	wake()

/// Processes up to budget queued dirty turfs. When resumable is TRUE, yields via MC_TICK_CHECK.
/// Returns TRUE if paused mid-phase, FALSE when budget or queue is complete.
/datum/subsystem/env_atmos/proc/_process_dirty_queue(budget, resumable = FALSE)
	while (length(dirty_cells) && dirty_processed_round < budget)
		var/turf/T = dirty_cells[1]
		var/mask = dirty_cells[T]
		dirty_cells -= T
		if (!length(dirty_cells))
			dirty_cells = null
		dirty_processed_round++
		if (isturf(T) && mask)
			env_process_dirty_turf(T, mask)
		if (resumable && MC_TICK_CHECK)
			return TRUE
	return FALSE

/// Steps a single active zone: hull structural stress, registered devices, portals, and quiescence.
/datum/subsystem/env_atmos/proc/_step_zone(datum/env_zone/Z, dt)
	if (!istype(Z) || QDELETED(Z))
		LAZYREMOVE(active_zones, Z)
		return FALSE

	var/prev_p = Z.pressure_kpa()
	var/prev_t = Z.temp_k
	var/prev_w = Z.water_tiles
	var/still_busy = FALSE

	// 1. Underwater hull structural stress check (creates/updates proportional leak portal).
	var/had_leak = (Z.hull_leak_portal && !QDELETED(Z.hull_leak_portal))
	var/stressed = env_underwater_check_hull_stress(Z)
	if (stressed && !had_leak)
		still_busy = TRUE

	// 2. Step zone-registered devices via game-neutral hascall("env_step") dispatch.
	if (length(Z.devices))
		var/list/devs = Z.devices.Copy()
		for (var/datum/D in devs)
			if (QDELETED(D))
				LAZYREMOVE(Z.devices, D)
				continue
			if (hascall(D, "env_step"))
				if (call(D, "env_step")(dt))
					still_busy = TRUE

	// 3. Step attached portals (deduplicated once per round across both endpoints).
	if (length(Z.portals))
		LAZYINITLIST(stepped_portals)
		var/list/plist = Z.portals.Copy()
		for (var/datum/env_portal/P in plist)
			if (QDELETED(P))
				LAZYREMOVE(Z.portals, P)
				continue
			if (P in stepped_portals)
				if (stepped_portals[P])
					still_busy = TRUE
				continue
			var/p_active = P.step_flux(dt) ? TRUE : FALSE
			stepped_portals[P] = p_active
			if (p_active)
				still_busy = TRUE

	// 4. Quiescence check: if zone state changed beyond epsilon, keep awake another tick.
	if (!still_busy)
		if (abs(Z.pressure_kpa() - prev_p) > ENV_EPSILON_KPA || abs(Z.temp_k - prev_t) > ENV_EPSILON_K || abs(Z.water_tiles - prev_w) > ENV_EPSILON_WATER)
			still_busy = TRUE

	if (!still_busy)
		sleep_zone(Z)
	return still_busy

/// Deterministically executes one full topology + active-zone simulation step over dt seconds.
/// Returns the count of zones remaining active after the step.
/datum/subsystem/env_atmos/proc/step_once(dt = 1)
	var/step_dt = (isnum(dt) && dt > 0) ? dt : 1
	steps_run++
	last_dirty_count = length(dirty_cells)
	last_active_count = length(active_zones)
	if (!last_dirty_count && !last_active_count)
		return 0

	ticks_active++
	dirty_processed_round = 0
	if (length(dirty_cells))
		_process_dirty_queue(ENV_TOPOLOGY_BUDGET_PER_TICK, FALSE)

	last_active_count = length(active_zones)
	if (length(active_zones))
		stepped_portals = list()
		var/list/batch = active_zones.Copy()
		for (var/datum/env_zone/Z in batch)
			if (QDELETED(Z) || !Z.active)
				continue
			_step_zone(Z, step_dt)
		stepped_portals = null

	return length(active_zones)

/datum/subsystem/env_atmos/fire(resumed = FALSE)
	if (core_hooks().save_in_progress() || core_hooks().load_in_progress())
		return
	if (!resumed)
		last_dirty_count = length(dirty_cells)
		last_active_count = length(active_zones)
		if (!last_dirty_count && !last_active_count)
			return
		ticks_active++
		steps_run++
		run_phase = 0
		dirty_processed_round = 0
		run_dt = max(0.1, wait / 10)
		current_run = null
		stepped_portals = null

	// Phase 0: Bounded incremental topology rebuild.
	if (run_phase == 0)
		if (_process_dirty_queue(ENV_TOPOLOGY_BUDGET_PER_TICK, TRUE))
			return
		run_phase = 1
		if (length(active_zones))
			current_run = active_zones.Copy()
			stepped_portals = list()
		else
			current_run = null
			stepped_portals = null

	// Phase 1: Active zones, hull stress, devices and portal flux.
	if (run_phase == 1)
		var/list/run = current_run
		while (length(run))
			var/datum/env_zone/Z = run[run.len]
			run.len--
			if (!QDELETED(Z) && Z.active)
				_step_zone(Z, run_dt)
			if (MC_TICK_CHECK)
				return
		current_run = null
		stepped_portals = null
		run_phase = 0

/datum/subsystem/env_atmos/stat_entry()
	return "[..()] | zones: [length(zones)], active: [length(active_zones)], dirty: [length(dirty_cells)]"
