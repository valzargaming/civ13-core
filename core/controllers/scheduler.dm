// The subsystem scheduler: runs every subsystem's periodic work inside a share of each tick.
//
// Modelled on tg's master controller, written for the core:
// - Every subtype of /datum/subsystem with a name is made at start(); a game turns one off with
//   can_fire = FALSE or flags.
// - Initialize() runs once, highest init_order first, before anything fires.
// - Each tick, subsystems that paused last tick resume first, then due ones run, highest
//   priority first, until world.tick_usage passes scheduler_tick_limit. Background subsystems
//   go last.
// - fire() never sleeps. Long work checks MC_TICK_CHECK and picks up where it stopped when
//   fire(TRUE) is called next tick.
// - A fire() that throws is logged; three in a row stop that subsystem and tell staff, and the
//   rest keep running.
//
// The game calls scheduler().start() once its world is ready (from world/New(), say).

// Percent of a tick the scheduler may use before it waits for the next one.
var/global/scheduler_tick_limit = 70
var/global/scheduler_type = /datum/scheduler
var/global/datum/scheduler/scheduler_instance = null

/// Returns the scheduler, made on first use.
/proc/scheduler()
	if (!scheduler_instance)
		scheduler_instance = new scheduler_type
	return scheduler_instance

/datum/subsystem
	// Shown in reports; a subtype without one is abstract and never made.
	var/name = null
	var/flags = 0
	// Deciseconds between fires.
	var/wait = 10
	// Higher fires first within a tick.
	var/priority = 50
	// Higher initializes first.
	var/init_order = 0
	var/can_fire = TRUE
	var/tmp/initialized = FALSE
	var/tmp/state = SS_IDLE
	var/tmp/next_fire = 0
	var/tmp/last_fire = 0
	var/tmp/times_fired = 0
	// Percent of a tick the last fire used, and a running average.
	var/tmp/cost = 0
	var/tmp/cost_average = 0
	var/tmp/init_seconds = 0
	var/tmp/failures = 0

/// Sets the subsystem up once, before anything fires. Returns SS_INIT_SUCCESS, SS_INIT_FAILURE or SS_INIT_NO_NEED.
/datum/subsystem/proc/Initialize()
	return SS_INIT_SUCCESS

/// Does one round of work. resumed is TRUE when it paused last tick (MC_TICK_CHECK). Never sleeps.
/datum/subsystem/proc/fire(resumed = FALSE)
	SHOULD_NOT_SLEEP(TRUE)
	return

/// Stops this fire for the tick; fire(TRUE) is called first next tick. MC_TICK_CHECK calls it.
/datum/subsystem/proc/pause()
	state = SS_PAUSING
	return TRUE

/// Moves the next fire later by delay deciseconds.
/datum/subsystem/proc/postpone(delay)
	next_fire += delay

/// One line about the subsystem for staff panels.
/datum/subsystem/proc/stat_entry()
	if (!can_fire)
		return "[name]: stopped"
	if (flags & SS_NO_FIRE)
		return "[name]: no fire"
	return "[name]: [round(cost_average, 0.1)]% of a tick, fired [times_fired] times"

/datum/scheduler
	// Subsystems by priority, highest first.
	var/list/subsystems = null
	var/running = FALSE
	var/initialized = FALSE
	var/ticks = 0

/// Makes the subsystems, initializes them and starts the loop. Returns at once.
/datum/scheduler/proc/start()
	set waitfor = FALSE
	if (running)
		return
	running = TRUE
	if (!subsystems)
		make_subsystems()
	initialize()
	loop()

/// Stops firing after the current tick.
/datum/scheduler/proc/stop()
	running = FALSE

/// The subsystem of type path, or null.
/datum/scheduler/proc/get(path)
	for (var/datum/subsystem/S in subsystems)
		if (S.type == path)
			return S
	return null

/datum/scheduler/proc/make_subsystems()
	subsystems = list()
	for (var/path in typesof(/datum/subsystem))
		var/datum/subsystem/T = path
		if (initial(T.name))
			subsystems += new path
	subsystems = sort_subsystems(subsystems, "priority")

/// Returns list L sorted by field, highest first; equal ones keep their order.
/datum/scheduler/proc/sort_subsystems(list/L, field)
	var/list/sorted = list()
	for (var/datum/subsystem/S in L)
		var/at = sorted.len + 1
		for (var/i in 1 to sorted.len)
			var/datum/subsystem/other = sorted[i]
			if (S.vars[field] > other.vars[field])
				at = i
				break
		sorted.Insert(at, S)
	return sorted

/datum/scheduler/proc/initialize()
	for (var/datum/subsystem/S in sort_subsystems(subsystems, "init_order"))
		if (S.flags & SS_NO_INIT)
			S.initialized = TRUE
			continue
		var/started = world.timeofday
		var/result = SS_INIT_FAILURE
		try
			result = S.Initialize()
		catch (var/exception/E)
			core_hooks().log_core("Scheduler: [S.name] failed to initialize: [E] ([E.file]:[E.line]).")
		S.init_seconds = (world.timeofday - started) / 10
		S.initialized = result != SS_INIT_FAILURE
		if (!S.initialized)
			S.can_fire = FALSE
			core_hooks().alert_staff("[S.name] could not start and will not run.")
		else if (result == SS_INIT_SUCCESS)
			core_hooks().log_core("Scheduler: initialized [S.name] in [S.init_seconds]s.")
		CHECK_TICK
	for (var/datum/subsystem/S in subsystems)
		S.next_fire = world.time
	initialized = TRUE

/datum/scheduler/proc/loop()
	while (running)
		ticks++
		run_tick()
		sleep(world.tick_lag)

/// Runs this tick's subsystems: paused ones first, then due ones by priority, background ones last.
/datum/scheduler/proc/run_tick()
	var/list/queue = list()
	var/list/background = list()
	for (var/datum/subsystem/S in subsystems)
		if (S.state == SS_PAUSED)
			queue += S
	for (var/datum/subsystem/S in subsystems)
		if (S.state != SS_IDLE || !S.can_fire || !S.initialized || (S.flags & SS_NO_FIRE) || world.time < S.next_fire)
			continue
		if (S.flags & SS_BACKGROUND)
			background += S
		else
			queue += S
	for (var/datum/subsystem/S in queue + background)
		if (world.tick_usage > scheduler_tick_limit)
			break
		run_one(S)

/datum/scheduler/proc/run_one(datum/subsystem/S)
	var/resumed = S.state == SS_PAUSED
	S.state = SS_RUNNING
	var/before = world.tick_usage
	var/failed = FALSE
	try
		S.fire(resumed)
	catch (var/exception/E)
		failed = TRUE
		S.failures++
		core_hooks().log_core("Scheduler: [S.name] failed: [E] ([E.file]:[E.line]).")
	S.cost = max(0, world.tick_usage - before)
	S.cost_average = S.times_fired ? S.cost_average * 0.8 + S.cost * 0.2 : S.cost
	if (failed)
		S.state = SS_IDLE
		if (S.failures >= 3)
			S.can_fire = FALSE
			core_hooks().alert_staff("[S.name] failed three times in a row and was stopped.")
	else
		S.failures = 0
		if (S.state == SS_PAUSING)
			S.state = SS_PAUSED
			return
		S.state = SS_IDLE
	S.times_fired++
	S.last_fire = world.time
	S.next_fire = (S.flags & SS_KEEP_TIMING) ? max(S.next_fire + S.wait, world.time) : world.time + S.wait

/// One line per subsystem for staff panels.
/datum/scheduler/proc/report()
	. = list()
	for (var/datum/subsystem/S in subsystems)
		. += S.stat_entry()
