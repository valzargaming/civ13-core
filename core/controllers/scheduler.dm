// The subsystem scheduler: runs every subsystem's periodic work inside a share of each tick.
//
// Modelled on tg's master controller, written for the core:
// - Every subtype of /datum/subsystem with a name is made at start(); a game turns one off with
//   can_fire = FALSE or flags.
// - Initialize() runs once, highest init_order first, before anything fires.
// - Each tick, subsystems that paused last tick resume first, then due ones run, highest
//   priority first, until world.tick_usage passes tick_limit(). Background subsystems go last.
// - Each one gets a share of the tick by its priority, so a long job never keeps the others (the
//   timers, say) from running. Time the others leave goes to those that ran out of their share.
// - fire() never sleeps. Long work checks MC_TICK_CHECK and picks up where it stopped when
//   fire(TRUE) is called next tick. One that sleeps anyway is reported and holds up nobody else.
// - A fire() that throws is logged; failure_limit in a row stop that subsystem and tell staff, and
//   the rest keep running.
// - A watch loop restarts the scheduler's own loop if it ever dies.
//
// The game calls scheduler().start() once its world is ready (from world/New(), say).

// Percent of a tick the scheduler may use before it waits for the next one. It uses less while
// sending the map is expensive (tick_limit()).
var/global/scheduler_tick_limit = 70
// Percent of a tick CHECK_TICK / wait_for_tick() may use while the scheduler is still initializing.
var/global/scheduler_init_tick_limit = 95
// Where the running subsystem's share of this tick ends. The scheduler sets it.
var/global/scheduler_share_limit = 70
// The scheduler always gets this many percent, however busy the tick already is when it wakes.
var/global/scheduler_minimum_share = 10
var/global/scheduler_type = /datum/scheduler
var/global/datum/scheduler/scheduler_instance = null

/// Returns the scheduler, made on first use.
/proc/scheduler()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/scheduler // checked by DreamChecker; nothing at compile time
#endif
	if (!scheduler_instance)
		scheduler_instance = new scheduler_type
	return scheduler_instance

/// Waits for a tick with time left: one tick during init, or one tick plus up to six more while the server is still busy after init. CHECK_TICK calls it.
/proc/wait_for_tick()
	sleep(world.tick_lag)
	if (!scheduler_instance?.initialized)
		return
	if (world.tick_usage > scheduler_tick_limit)
		sleep(world.tick_lag * 2)
		if (world.tick_usage > scheduler_tick_limit)
			sleep(world.tick_lag * 4)

/datum/subsystem
	// Shown in reports; a subtype without one is abstract and never made.
	var/name = null
	var/flags = 0
	// Deciseconds from the start of one round of work to the start of the next; 0 fires every tick.
	var/wait = 10
	// Higher fires first within a tick and gets a larger share of it.
	var/priority = 50
	// Higher initializes first.
	var/init_order = 0
	var/can_fire = TRUE
	// Failed fires in a row that stop it; 0 = it is never stopped.
	var/failure_limit = 3
	var/tmp/initialized = FALSE
	var/tmp/state = SS_IDLE
	var/tmp/next_fire = 0
	var/tmp/last_fire = 0
	var/tmp/times_fired = 0
	// world.time when this round of work began (kept while paused) and when fire() was last called.
	var/tmp/round_started = 0
	var/tmp/fire_started = 0
	// TRUE when it paused because its share was spent, so it may go on with time the others left.
	var/tmp/wants_more = FALSE
	// TRUE once the log has said that fire() sleeps, and once staff heard that it is stuck.
	var/tmp/told_slept = FALSE
	var/tmp/told_stuck = FALSE
	// Percent of a tick the last round of work used, pauses included, and a running average.
	var/tmp/cost = 0
	var/tmp/cost_average = 0
	var/tmp/init_seconds = 0
	var/tmp/failures = 0
	var/tmp/overruns = 0

/// Sets the subsystem up once, before anything fires. Returns SS_INIT_SUCCESS, SS_INIT_FAILURE or SS_INIT_NO_NEED.
/datum/subsystem/proc/Initialize()
	return SS_INIT_SUCCESS

/// Does one round of work. resumed is TRUE when it paused last tick (MC_TICK_CHECK). Never sleeps.
/datum/subsystem/proc/fire(resumed = FALSE)
	SHOULD_NOT_SLEEP(TRUE)
	return

/// Stops this fire for the tick; fire(TRUE) is called first next tick.
/datum/subsystem/proc/pause()
	state = SS_PAUSING
	return TRUE

/// Pauses because this tick's share is spent. MC_TICK_CHECK calls it.
/datum/subsystem/proc/share_spent()
	wants_more = TRUE
	return pause()

/// Calls fire() and records how it went. Returns at once when fire() sleeps, with state still SS_RUNNING.
/datum/subsystem/proc/ignite(resumed)
	set waitfor = FALSE
	var/before = world.tick_usage
	var/failed = FALSE
	wants_more = FALSE
	fire_started = world.time
	if (!resumed)
		round_started = world.time
		cost = 0
	try
		fire(resumed)
	catch (var/exception/E)
		failed = TRUE
		core_hooks().caught_error(E, "Scheduler: [name]")
	if (fire_started != world.time)
		before = world.tick_usage // it slept, so what this tick used says nothing about it
	var/delta = max(0, world.tick_usage - before)
	cost += delta
	if (fire_started == world.time && ((state != SS_PAUSING && delta > max(0, scheduler_share_limit - before)) || world.tick_usage > scheduler_tick_limit))
		overruns++
	told_stuck = FALSE
	if (failed)
		failures++
		if (failure_limit && failures >= failure_limit)
			can_fire = FALSE
			core_hooks().alert_staff("[name] failed [failures] times in a row and was stopped.")
	else
		failures = 0
		if (state == SS_PAUSING)
			state = SS_PAUSED
			return
	state = SS_IDLE
	cost_average = times_fired ? cost_average * 0.8 + cost * 0.2 : cost
	times_fired++
	last_fire = world.time
	schedule_next_fire()

/// Sets initial next_fire when the scheduler finishes subsystem initialization.
/// Event-driven subsystems override this to sleep until work is queued.
/datum/subsystem/proc/on_scheduler_ready()
	next_fire = world.time

/// Computes next_fire after one completed round of work.
/datum/subsystem/proc/schedule_next_fire()
	// From the start of the round of work, so one that needs several ticks still keeps its pace.
	next_fire = max(((flags & SS_KEEP_TIMING) ? next_fire : round_started) + wait, world.time)

/// Moves the next fire later by delay deciseconds.
/datum/subsystem/proc/postpone(delay)
	next_fire += delay

/// Wakes an idle event-driven subsystem so it fires at (or after) world.time + delay_ds.
/datum/subsystem/proc/wake(delay_ds = 0)
	var/target = world.time + (isnum(delay_ds) && delay_ds > 0 ? delay_ds : 0)
	if (next_fire > target)
		next_fire = target

/// Puts an event-driven subsystem to sleep until wake() or an explicit next_fire update.
/datum/subsystem/proc/sleep_idle()
	next_fire = SS_IDLE_NEXT_FIRE

/// One line about the subsystem for staff panels.
/datum/subsystem/proc/stat_entry()
	if (!can_fire)
		return "[name]: stopped"
	if (flags & SS_NO_FIRE)
		return "[name]: no fire"
	var/extra = overruns > 0 ? " (overruns: [overruns])" : ""
	return "[name]: [round(cost_average, 0.1)]% of a tick, fired [times_fired] times[extra]"

/datum/scheduler
	// Subsystems by priority, highest first.
	var/list/subsystems = null
	// Cached timer subsystem pointer for O(1) timer_subsystem() lookups.
	var/tmp/datum/subsystem/timer_ss = null
	var/running = FALSE
	var/initialized = FALSE
	var/ticks = 0
	// Deciseconds between looks at whether the loop still runs.
	var/watch_wait = 100
	// Deciseconds a fire() may sleep before staff hear about it.
	var/stuck_wait = 600
	// A new one retires the loops of an earlier start().
	var/list/run_token = null
	// Reusable scratch queues for run_tick() (detached while running for re-entrancy safety).
	var/tmp/list/_tick_queue = null
	var/tmp/list/_tick_due = null
	var/tmp/list/_tick_background = null

/// Makes the subsystems, initializes them once and starts the loop. Returns at once.
/datum/scheduler/proc/start()
	set waitfor = FALSE
	if (running)
		return
	running = TRUE
	var/list/token = list()
	run_token = token
	if (!subsystems)
		make_subsystems()
	if (!initialized)
		initialize()
	if (run_token != token)
		return // stopped while the subsystems initialized
	watch(token)
	loop(token)

/// Stops firing after the current tick. start() carries on.
/datum/scheduler/proc/stop()
	running = FALSE
	run_token = null

/// The subsystem of type path, or null.
/datum/scheduler/proc/get(path)
	for (var/datum/subsystem/S in subsystems)
		if (S.type == path)
			return S
	return null

/datum/scheduler/proc/make_subsystems()
	timer_ss = null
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
		if (S.initialized)
			continue
		if (S.flags & SS_NO_INIT)
			S.initialized = TRUE
			continue
		var/started = world.timeofday
		var/result = SS_INIT_FAILURE
		try
			result = S.Initialize()
		catch (var/exception/E)
			core_hooks().caught_error(E, "Scheduler: [S.name] starting")
		S.init_seconds = (world.timeofday - started) / 10
		if (S.init_seconds < 0)
			S.init_seconds += 86400 // timeofday starts again at midnight
		S.initialized = result != SS_INIT_FAILURE
		if (!S.initialized)
			S.can_fire = FALSE
			core_hooks().alert_staff("[S.name] could not start and will not run.")
		else if (result == SS_INIT_SUCCESS)
			core_hooks().log_core("Scheduler: initialized [S.name] in [S.init_seconds]s.")
		CHECK_TICK
	for (var/datum/subsystem/S in subsystems)
		S.on_scheduler_ready()
	initialized = TRUE

/datum/scheduler/proc/loop(list/token)
	set waitfor = FALSE
	while (running && run_token == token)
		ticks++
		try
			run_tick()
		catch (var/exception/E)
			core_hooks().caught_error(E, "Scheduler: a tick")
		sleep(world.tick_lag)

/// Starts the loop again when it stopped counting ticks, and reports a fire() that sleeps for long.
/datum/scheduler/proc/watch(list/token)
	set waitfor = FALSE
	while (running && run_token == token)
		var/seen = ticks
		sleep(watch_wait)
		if (!running || run_token != token)
			return
		for (var/datum/subsystem/S in subsystems)
			if (S.state == SS_SLEEPING && !S.told_stuck && world.time - S.fire_started >= stuck_wait)
				S.told_stuck = TRUE
				core_hooks().alert_staff("[S.name] has been stuck in one run for [round((world.time - S.fire_started) / 10)] seconds.")
		if (ticks == seen)
			token = list()
			run_token = token
			core_hooks().alert_staff("The scheduler stopped running and was restarted.")
			loop(token)

/// Percent of this tick the scheduler fills up to: less while sending the map is expensive.
/datum/scheduler/proc/tick_limit()
	return min(scheduler_tick_limit, max(40, 95 - world.map_cpu))

/// Runs this tick's subsystems: paused ones first, then due ones by priority, background ones last.
/datum/scheduler/proc/run_tick()
	var/list/queue = _tick_queue
	var/list/due = _tick_due
	var/list/background = _tick_background
	_tick_queue = null
	_tick_due = null
	_tick_background = null
	// A little ahead, so a rounding error in next_fire doesn't cost a subsystem a whole tick.
	var/now = world.time + world.tick_lag * 0.1
	for (var/datum/subsystem/S as anything in subsystems)
		var/st = S.state
		if (st == SS_RUNNING || st == SS_PAUSING)
			st = SS_IDLE // the loop died inside its fire()
			S.state = SS_IDLE
		if (!S.can_fire)
			continue
		if (st == SS_PAUSED)
			if (!queue)
				queue = list(S)
			else
				queue += S
		else if (st == SS_IDLE && S.initialized && !(S.flags & SS_NO_FIRE) && now >= S.next_fire)
			if (S.flags & SS_BACKGROUND)
				if (!background)
					background = list(S)
				else
					background += S
			else
				if (!due)
					due = list(S)
				else
					due += S
	if (due?.len)
		if (queue?.len)
			queue += due
			due.Cut()
		else
			var/list/swap = queue
			queue = due
			due = swap
	if (queue?.len || background?.len)
		var/limit = tick_limit()
		// A server that is always busy when the loop wakes must not keep the scheduler from ever running.
		if (queue?.len)
			run_queue(queue, max(limit, world.tick_usage + scheduler_minimum_share))
		if (background?.len)
			run_queue(background, limit)
		// Time the others left goes to those that spent their share.
		if (queue?.len && world.tick_usage < limit)
			for (var/datum/subsystem/S as anything in queue)
				if (world.tick_usage >= limit)
					break
				if (S.state == SS_PAUSED && S.wants_more && S.can_fire)
					scheduler_share_limit = limit
					run_one(S)
		if (background?.len && world.tick_usage < limit)
			for (var/datum/subsystem/S as anything in background)
				if (world.tick_usage >= limit)
					break
				if (S.state == SS_PAUSED && S.wants_more && S.can_fire)
					scheduler_share_limit = limit
					run_one(S)
		if (queue?.len)
			queue.Cut()
		if (background?.len)
			background.Cut()
	scheduler_share_limit = scheduler_tick_limit
	if (queue)
		_tick_queue = queue
	if (due)
		_tick_due = due
	if (background)
		_tick_background = background

/// Runs each subsystem in queue once, sharing what is left of the tick up to limit by priority.
/datum/scheduler/proc/run_queue(list/queue, limit)
	var/weight = 0
	for (var/datum/subsystem/S in queue)
		weight += max(S.priority, 1)
	for (var/datum/subsystem/S in queue)
		var/used = world.tick_usage
		if (used >= limit)
			return
		scheduler_share_limit = used + (limit - used) * max(S.priority, 1) / weight
		weight -= max(S.priority, 1)
		run_one(S)

/datum/scheduler/proc/run_one(datum/subsystem/S)
	var/resumed = S.state == SS_PAUSED
	S.state = SS_RUNNING
	S.ignite(resumed)
	if (S.state == SS_RUNNING)
		S.state = SS_SLEEPING
		if (S.told_slept)
			return
		S.told_slept = TRUE
		core_hooks().log_core("Scheduler: [S.name] slept in fire(); the others go on without it.")

/// One line per subsystem for staff panels.
/datum/scheduler/proc/report()
	. = list()
	for (var/datum/subsystem/S in subsystems)
		. += S.stat_entry()
