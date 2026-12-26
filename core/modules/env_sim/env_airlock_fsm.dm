// Game-agnostic 7-state airlock finite state machine (/datum/env_airlock_fsm).
// Supports both "vacuum" (space/planetary) and "wet_dry" (underwater) cycling modes,
// returning ENV_AIRLOCK_ACT_* bitmasks with zero game-object coupling.

/datum/env_airlock_fsm
	var/state = ENV_AIRLOCK_IDLE_CLOSED
	var/mode = "vacuum"
	var/target_pressure_kpa = ENV_ONE_ATM_KPA
	var/datum/env_zone/chamber = null
	var/to_exterior = FALSE
	var/pressure_tolerance_kpa = 5.0
	var/water_dry_threshold = 0.02
	var/water_flood_threshold = 0.90

/datum/env_airlock_fsm/New(datum/env_zone/chamber_zone = null, lock_mode = "vacuum", target_kpa = ENV_ONE_ATM_KPA)
	..()
	if (istype(chamber_zone))
		chamber = chamber_zone
	if (istext(lock_mode))
		mode = lock_mode
	if (isnum(target_kpa) && target_kpa >= 0)
		target_pressure_kpa = target_kpa

/datum/env_airlock_fsm/Destroy(force = FALSE)
	chamber = null
	return ..()

/// Requests a cycle toward the exterior (to_exterior = TRUE) or interior (to_exterior = FALSE).
/// Returns TRUE if a transition was initiated or already at the requested open state.
/datum/env_airlock_fsm/proc/request_cycle(to_exterior = TRUE)
	src.to_exterior = to_exterior ? TRUE : FALSE
	if (src.to_exterior)
		if (state == ENV_AIRLOCK_OPEN_OUT)
			return TRUE
		if (mode == "wet_dry")
			state = ENV_AIRLOCK_FLOODING
		else
			state = ENV_AIRLOCK_CYCLING_OUT
		return TRUE

	if (state == ENV_AIRLOCK_OPEN_IN)
		return TRUE
	if (mode == "wet_dry" || (istype(chamber) && !QDELETED(chamber) && chamber.water_fill() > water_dry_threshold))
		state = ENV_AIRLOCK_DRAINING
	else
		state = ENV_AIRLOCK_CYCLING_IN
	return TRUE

/// Closes both doors and returns the FSM to ENV_AIRLOCK_IDLE_CLOSED.
/datum/env_airlock_fsm/proc/close_doors()
	state = ENV_AIRLOCK_IDLE_CLOSED
	return TRUE

/// Evaluates current chamber state against exterior conditions and returns an ENV_AIRLOCK_ACT_*
/// action bitmask for the game's airlock controller to execute.
/// Named step_fsm (BYOND DM reserves bare "step" as a built-in keyword).
/datum/env_airlock_fsm/proc/step_fsm(dt = 1, ext_pressure_kpa = 0, ext_is_liquid = FALSE)
	if (state == ENV_AIRLOCK_IDLE_CLOSED)
		return 0
	if (state == ENV_AIRLOCK_OPEN_IN)
		return ENV_AIRLOCK_ACT_OPEN_IN
	if (state == ENV_AIRLOCK_OPEN_OUT)
		return ENV_AIRLOCK_ACT_OPEN_OUT

	if (!istype(chamber) || QDELETED(chamber))
		return 0

	var/p = chamber.pressure_kpa()
	var/wf = chamber.water_fill()
	var/tol = max(ENV_EPSILON_KPA, pressure_tolerance_kpa)
	var/ext_p = isnum(ext_pressure_kpa) ? max(0, ext_pressure_kpa) : 0
	var/target_p = max(0, target_pressure_kpa)

	switch (state)
		if (ENV_AIRLOCK_FLOODING)
			// If exterior is not liquid (e.g. surfaced vessel), fall back to dry exterior cycling.
			if (!ext_is_liquid && mode != "wet_dry")
				state = ENV_AIRLOCK_CYCLING_OUT
				return _step_cycling_out(p, wf, ext_p, tol)
			if (!ext_is_liquid && ext_p <= target_p + tol)
				state = ENV_AIRLOCK_CYCLING_OUT
				return _step_cycling_out(p, wf, ext_p, tol)
			// Ready to open outer hatch once flooded or pressure-equalized while predominantly wet.
			if (wf >= water_flood_threshold || (wf >= 0.5 && ext_p > 0 && p >= ext_p - max(tol, ext_p * 0.05)))
				state = ENV_AIRLOCK_OPEN_OUT
				return ENV_AIRLOCK_ACT_OPEN_OUT
			// Recover trapped air into buffer while flooding so chamber reaches full flood cleanly.
			if (chamber.total_moles() > 0)
				return ENV_AIRLOCK_ACT_FLOOD | ENV_AIRLOCK_ACT_PUMP_OUT
			return ENV_AIRLOCK_ACT_FLOOD

		if (ENV_AIRLOCK_DRAINING)
			if (wf > water_dry_threshold)
				return ENV_AIRLOCK_ACT_DRAIN
			state = ENV_AIRLOCK_CYCLING_IN
			return _step_cycling_in(p, wf, target_p, tol)

		if (ENV_AIRLOCK_CYCLING_OUT)
			if (ext_is_liquid && mode == "wet_dry")
				state = ENV_AIRLOCK_FLOODING
				return step_fsm(dt, ext_p, ext_is_liquid)
			return _step_cycling_out(p, wf, ext_p, tol)

		if (ENV_AIRLOCK_CYCLING_IN)
			if (wf > water_dry_threshold)
				state = ENV_AIRLOCK_DRAINING
				return ENV_AIRLOCK_ACT_DRAIN
			return _step_cycling_in(p, wf, target_p, tol)

	return 0

/datum/env_airlock_fsm/proc/_step_cycling_out(p, wf, ext_p, tol)
	if (wf > water_dry_threshold)
		return ENV_AIRLOCK_ACT_DRAIN
	if (p > ext_p + tol)
		return ENV_AIRLOCK_ACT_PUMP_OUT
	if (p < ext_p - tol)
		return ENV_AIRLOCK_ACT_PUMP_IN
	state = ENV_AIRLOCK_OPEN_OUT
	return ENV_AIRLOCK_ACT_OPEN_OUT

/datum/env_airlock_fsm/proc/_step_cycling_in(p, wf, target_p, tol)
	if (wf > water_dry_threshold)
		return ENV_AIRLOCK_ACT_DRAIN
	if (p < target_p - tol)
		return ENV_AIRLOCK_ACT_PUMP_IN
	if (p > target_p + tol)
		return ENV_AIRLOCK_ACT_PUMP_OUT
	state = ENV_AIRLOCK_OPEN_IN
	return ENV_AIRLOCK_ACT_OPEN_IN
