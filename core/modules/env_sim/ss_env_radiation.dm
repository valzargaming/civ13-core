// Radiation subsystem: solar wind baseline, CME flare state machine,
// pull-based dose sampling, and Geiger LPFILTER smoothing.

#define ENV_SOLAR_MULT_CALM 1.0
#define ENV_SOLAR_MULT_ELEVATED 2.5
#define ENV_SOLAR_MULT_CME_WARNING 4.0
#define ENV_SOLAR_MULT_CME_STORM 12.0

// Uninitialized global pointer: zero opcodes in BYOND's global initialiser.
var/global/datum/subsystem/env_radiation/SSenv_radiation

/// Returns the radiation subsystem singleton, resolving via scheduler() or lazy creation.
/proc/env_radiation_ss()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/subsystem/env_radiation
#endif
	if (SSenv_radiation && !QDELETED(SSenv_radiation))
		return SSenv_radiation
	var/datum/scheduler/M = scheduler()
	if (M && M.subsystems)
		var/datum/subsystem/env_radiation/found = M.get(/datum/subsystem/env_radiation)
		if (found && !QDELETED(found))
			SSenv_radiation = found
			if (!SSenv_radiation.initialized)
				SSenv_radiation.Initialize()
				SSenv_radiation.initialized = TRUE
			return SSenv_radiation
	SSenv_radiation = new /datum/subsystem/env_radiation
	SSenv_radiation.Initialize()
	SSenv_radiation.initialized = TRUE
	return SSenv_radiation

/datum/subsystem/env_radiation
	name = "Env Radiation"
	wait = 10
	priority = 35
	// Solar wind and CME flare state machine.
	var/solar_state = ENV_SOLAR_CALM
	var/solar_flux_multiplier = ENV_SOLAR_MULT_CALM
	// world.time when the active timed solar state transitions; 0 = steady/idle.
	var/solar_state_ends = 0
	// When FALSE and solar_state_ends == 0, fire() idles at 0 work.
	var/auto_cycle_enabled = FALSE
	// Default durations (deciseconds) for automatic CME escalation and cooldown.
	var/cme_warning_duration_ds = 600
	var/cme_storm_duration_ds = 1200
	var/calm_cycle_duration_ds = 6000
	// Lazy z-bucketed local sources: "[z]" -> list(/datum/env_rad_source).
	var/list/sources_by_z = null
	// Lazy per-z magnetosphere shield bonus: "[z]" -> bonus (0..1).
	var/list/z_mag_bonus = null
	// Count of ticks where fire()/step_once() actually performed state work (0 while idle).
	var/tmp/ticks_active = 0

/datum/subsystem/env_radiation/Initialize()
	if (SSenv_radiation && SSenv_radiation != src)
		sources_by_z = SSenv_radiation.sources_by_z
		z_mag_bonus = SSenv_radiation.z_mag_bonus
		solar_state = SSenv_radiation.solar_state
		solar_flux_multiplier = SSenv_radiation.solar_flux_multiplier
		solar_state_ends = SSenv_radiation.solar_state_ends
		auto_cycle_enabled = SSenv_radiation.auto_cycle_enabled
	SSenv_radiation = src
	solar_flux_multiplier = multiplier_for_state(solar_state)
	return SS_INIT_SUCCESS

/datum/subsystem/env_radiation/on_scheduler_ready()
	_sync_next_fire()

/datum/subsystem/env_radiation/schedule_next_fire()
	_sync_next_fire()

/datum/subsystem/env_radiation/proc/_sync_next_fire()
	if (needs_tick())
		next_fire = max(round_started + wait, world.time)
	else
		next_fire = SS_IDLE_NEXT_FIRE

/// Enables or disables automatic CME solar cycling and wakes the subsystem when enabled.
/datum/subsystem/env_radiation/proc/set_auto_cycle(enabled)
	auto_cycle_enabled = enabled ? TRUE : FALSE
	if (auto_cycle_enabled)
		wake()
	else if (!needs_tick() && state == SS_IDLE)
		next_fire = SS_IDLE_NEXT_FIRE
	return auto_cycle_enabled

/// Returns the flux multiplier for solar state s.
/datum/subsystem/env_radiation/proc/multiplier_for_state(s)
	switch (s)
		if (ENV_SOLAR_ELEVATED)
			return ENV_SOLAR_MULT_ELEVATED
		if (ENV_SOLAR_CME_WARNING)
			return ENV_SOLAR_MULT_CME_WARNING
		if (ENV_SOLAR_CME_STORM)
			return ENV_SOLAR_MULT_CME_STORM
	return ENV_SOLAR_MULT_CALM

/// Deterministically sets the solar state (and optional duration in deciseconds) for events or probes.
/datum/subsystem/env_radiation/proc/force_solar_state(state, duration_ds = 0)
	solar_state = clamp(isnum(state) ? state : ENV_SOLAR_CALM, ENV_SOLAR_CALM, ENV_SOLAR_CME_STORM)
	solar_flux_multiplier = multiplier_for_state(solar_state)
	if (isnum(duration_ds) && duration_ds > 0)
		solar_state_ends = world.time + duration_ds
		wake()
	else
		solar_state_ends = 0
		if (!needs_tick() && state == SS_IDLE)
			next_fire = SS_IDLE_NEXT_FIRE
	return solar_state

/// Sets or clears a z-level magnetosphere shield bonus (0..1; null clears).
/datum/subsystem/env_radiation/proc/set_z_mag_bonus(z, bonus)
	if (!isnum(z) || z < 1)
		return null
	var/zkey = "[z]"
	if (isnull(bonus) || bonus <= 0)
		LAZYREMOVE(z_mag_bonus, zkey)
		return 0
	var/clamped = clamp(bonus, 0, 1)
	LAZYSET(z_mag_bonus, zkey, clamped)
	return clamped

/// Returns the extra magnetosphere shield bonus configured for z-level z (0..1).
/datum/subsystem/env_radiation/proc/get_z_mag_bonus(z)
	if (!z_mag_bonus || !isnum(z))
		return 0
	var/val = z_mag_bonus["[z]"]
	return isnum(val) ? clamp(val, 0, 1) : 0

/// TRUE only when a timed solar state transition or automatic solar cycle requires ticking.
/datum/subsystem/env_radiation/proc/needs_tick()
	return solar_state_ends > 0 || auto_cycle_enabled

/// Advances the solar state machine once at timestamp now (defaults to world.time).
/// Returns TRUE if active work ran, FALSE when idling at zero cost.
/datum/subsystem/env_radiation/proc/step_once(now = null)
	if (!needs_tick())
		return FALSE
	var/t = isnum(now) ? now : world.time
	ticks_active++
	if (solar_state_ends <= 0)
		if (auto_cycle_enabled)
			solar_state_ends = t + max(10, calm_cycle_duration_ds)
		return TRUE
	if (t < solar_state_ends)
		return TRUE
	switch (solar_state)
		if (ENV_SOLAR_CALM)
			if (auto_cycle_enabled)
				solar_state = ENV_SOLAR_ELEVATED
				solar_flux_multiplier = ENV_SOLAR_MULT_ELEVATED
				solar_state_ends = t + max(10, cme_warning_duration_ds)
			else
				solar_state_ends = 0
		if (ENV_SOLAR_ELEVATED)
			if (auto_cycle_enabled && cme_warning_duration_ds > 0)
				solar_state = ENV_SOLAR_CME_WARNING
				solar_flux_multiplier = ENV_SOLAR_MULT_CME_WARNING
				solar_state_ends = t + max(10, cme_warning_duration_ds)
			else
				solar_state = ENV_SOLAR_CALM
				solar_flux_multiplier = ENV_SOLAR_MULT_CALM
				solar_state_ends = 0
		if (ENV_SOLAR_CME_WARNING)
			solar_state = ENV_SOLAR_CME_STORM
			solar_flux_multiplier = ENV_SOLAR_MULT_CME_STORM
			solar_state_ends = t + max(10, cme_storm_duration_ds)
		if (ENV_SOLAR_CME_STORM)
			var/cooldown = round(cme_warning_duration_ds / 2)
			if (cooldown > 0)
				solar_state = ENV_SOLAR_ELEVATED
				solar_flux_multiplier = ENV_SOLAR_MULT_ELEVATED
				solar_state_ends = t + cooldown
			else
				solar_state = ENV_SOLAR_CALM
				solar_flux_multiplier = ENV_SOLAR_MULT_CALM
				solar_state_ends = 0
	return TRUE

/datum/subsystem/env_radiation/fire(resumed = FALSE)
	if (core_hooks().save_in_progress() || core_hooks().load_in_progress())
		return
	if (!needs_tick())
		return
	if (MC_TICK_CHECK)
		return
	step_once(world.time)

/// Pull-based radiation sample at (T, storey).
/// Returns list("solar_rate", "local_rate", "total_rate", "shield", "solar_state").
/proc/env_rad_sample_at(turf/T, storey = 0)
	if (!isturf(T))
		return list(
			"solar_rate" = 0,
			"local_rate" = 0,
			"total_rate" = 0,
			"shield" = 0,
			"solar_state" = ENV_SOLAR_CALM,
		)
	var/datum/subsystem/env_radiation/R = env_radiation_ss()
	var/state = R.solar_state
	var/shield = env_rad_shield_at(T, storey)
	var/datum/env_rad_profile/P = env_rad_resolve_profile(T, storey)
	var/solar_rate = 0
	if (P)
		var/mag_bonus = R.get_z_mag_bonus(T.z)
		var/unshielded = P.solar_rate_unshielded(state, R.solar_flux_multiplier, mag_bonus)
		solar_rate = unshielded * (1 - shield)
	var/local_rate = env_rad_local_rate_at(T, storey)
	return list(
		"solar_rate" = solar_rate,
		"local_rate" = local_rate,
		"total_rate" = solar_rate + local_rate,
		"shield" = shield,
		"solar_state" = state,
	)

/// LPFILTER-style discrete first-order low-pass dosimeter smoothing with time constant ENV_RAD_GEIGER_RC.
/// Unconditionally stable for all dt >= 0 (never overshoots target).
/proc/env_rad_geiger_smooth(current, target, dt = 1)
	if (!isnum(current))
		current = 0
	if (!isnum(target))
		target = 0
	if (!isnum(dt) || dt <= 0)
		return current
	var/alpha = clamp(dt / (ENV_RAD_GEIGER_RC + dt), 0, 1)
	return current + (target - current) * alpha

/// Maps a dose rate to one of the discrete ENV_RAD_TIER_* levels.
/proc/env_rad_classify_tier(rate)
	if (!isnum(rate) || rate < ENV_RAD_RATE_ELEVATED)
		return ENV_RAD_TIER_SAFE
	if (rate < ENV_RAD_RATE_HAZARD)
		return ENV_RAD_TIER_ELEVATED
	if (rate < ENV_RAD_RATE_CRITICAL)
		return ENV_RAD_TIER_HAZARD
	return ENV_RAD_TIER_CRITICAL

#undef ENV_SOLAR_MULT_CALM
#undef ENV_SOLAR_MULT_ELEVATED
#undef ENV_SOLAR_MULT_CME_WARNING
#undef ENV_SOLAR_MULT_CME_STORM
