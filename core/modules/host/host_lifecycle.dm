// Host lifecycle control: how the launcher and host scripts on this machine ask a world for its
// state, warn its players and stop it cleanly for an update or restart.
//
// It is a finite local supervisor interface, not a remote admin console: requests come only from
// 127.0.0.1 and carry the host's token, read from token_path (32 hex digits). It stays off until
// the host also writes the build's revision (a 40-digit commit id) to revision_path.
//
// A request is world/Topic parameters: <keyword>=1&token=...&action=<name> plus the action's own
// parameters, nothing more. Actions are /datum/host_action subtypes. One that starts work names a
// fresh operation id (32 hex digits) and the world's boot session (from status), so a request
// meant for an earlier boot or replayed later is refused. Every answer is the status snapshot as
// JSON, with "ok" and "error".
//
// Core actions: status, planned_notice (count players down to an update), cancel_notice and
// save_shutdown (warn, save through the game's hook, then stop). A game adds its own actions
// (handovers, player moves) by subtyping /datum/host_action, and its status fields, save and stop
// by subtyping /datum/host_lifecycle and setting host_lifecycle_type.
// Ported from Civ13's lifecycle control (nomads_lifecycle.dm).

#ifndef PROC_REF
#define PROC_REF(X) (nameof(.proc/##X))
#endif

var/global/host_lifecycle_type = /datum/host_lifecycle
var/global/datum/host_lifecycle/host_lifecycle_instance = null

/// Returns the host lifecycle control, made on first use.
/proc/host_lifecycle()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/host_lifecycle // checked by DreamChecker; nothing at compile time
#endif
	if (!host_lifecycle_instance)
		host_lifecycle_instance = new host_lifecycle_type
	return host_lifecycle_instance

/datum/host_lifecycle
	var/default_keyword = "host_lifecycle"
	var/token_path = "config/lifecycle-token.txt"
	var/revision_path = "config/lifecycle-revision.txt"
	var/tmp/session = null
	var/tmp/operation = null // the running operation's id
	var/tmp/busy = FALSE
	var/tmp/last_error = null
	var/tmp/error_save = null // the last completed save when last_error was set
	var/stop_wait = HOST_STOP_WAIT
	var/tmp/list/used_operations = null
	var/tmp/list/actions = null

// ---------------------------------------------------------------------------
// Game hooks

/// The game's extra status fields (map, round, save generation).
/datum/host_lifecycle/proc/status_extra(list/state)
	return

/// TRUE once the world has finished starting. No save and stop is accepted before: it would save a
/// half-loaded world over the good save.
/datum/host_lifecycle/proc/world_ready()
	return !core_hooks().load_in_progress()

/// Something else holds the world (a save or a load already running).
/datum/host_lifecycle/proc/held_elsewhere()
	return core_hooks().save_in_progress() || core_hooks().load_in_progress()

/// The id of the last completed save, or null when the game keeps none. A failed save is reported in
/// the status until a later one completes.
/datum/host_lifecycle/proc/save_generation()
	return null

/// Saves the world before a stop. Sleeps. Return TRUE when the save completed.
/datum/host_lifecycle/proc/save_for_stop(operation)
	return TRUE

/// Stops the world once it saved. The host starts it again for a restart or update. A world still
/// running stop_wait after this returns plays on, with error "stop_failed".
/datum/host_lifecycle/proc/stop_world(operation)
	shutdown()

/// Populates the players list in state for the "players" action.
/datum/host_lifecycle/proc/players_info(list/state)
	var/list/players = list()
	for (var/client/C)
		players += list(list("ckey" = C.ckey, "key" = C.key, "name" = C.mob ? C.mob.name : null))
	state["players"] = players

/// Handles dynamic custom actions not registered as /datum/host_action subtypes.
/// Return a response list to encode as JSON, or null for malformed_request.
/datum/host_lifecycle/proc/extra_action(action, list/input)
	return null

// ---------------------------------------------------------------------------

/// TRUE when value is text of exactly size lowercase hex digits.
/proc/host_lifecycle_hex(value, size)
	if (!istext(value) || length(value) != size)
		return FALSE
	for (var/i in 1 to size)
		if (!findtext("0123456789abcdef", copytext(value, i, i + 1)))
			return FALSE
	return TRUE

/datum/host_lifecycle/proc/read_file(path)
	if (!fexists(path))
		return null
	var/raw = file2text(path)
	return istext(raw) ? trim(raw) : null

/datum/host_lifecycle/proc/read_token()
	return read_file(token_path)

/datum/host_lifecycle/proc/read_revision()
	return read_file(revision_path)

/// This boot's session id: a request that starts work must name it.
/datum/host_lifecycle/proc/boot_session()
	if (!session)
		session = md5("[world.realtime]-[world.time]-[rand(1, 1000000000)]-\ref[src]")
	return session

/// action name -> action, made on first use.
/datum/host_lifecycle/proc/action_list()
	if (!actions)
		actions = list()
		for (var/path in typesof(/datum/host_action))
			var/datum/host_action/A = path
			var/name = initial(A.name)
			if (!name)
				continue
			var/datum/host_action/kept = actions[name]
			if (kept)
				core_hooks().log_core("Host lifecycle: [path] and [kept.type] share the action [name]; keeping the first.")
				continue
			actions[name] = new path
	return actions

/datum/host_lifecycle/proc/is_busy()
	return busy || held_elsewhere()

/datum/host_lifecycle/proc/snapshot(ok = TRUE, error = null)
	var/players = 0
	for (var/client/C)
		players++
	var/locked = is_busy()
	var/datum/host_countdown/countdown = host_countdown()
	if (last_error && save_generation() != error_save)
		last_error = null // a later save completed
	var/list/state = list(
		"ok" = ok ? TRUE : FALSE,
		"error" = error || last_error,
		"revision" = read_revision(),
		"session" = boot_session(),
		"port" = world.port,
		"clients" = players,
		"ready" = (world_ready() && !locked) ? TRUE : FALSE,
		"busy" = locked ? TRUE : FALSE,
		"operation" = operation,
		"shutdown_in" = countdown.remaining(),
		"shutdown_kind" = countdown.kind,
		"actions" = action_names(),
	)
#ifdef CORE_HAS_ASSETS
	state["assets"] = asset_telemetry()
#endif
	status_extra(state)
	return state

/datum/host_lifecycle/proc/action_names()
	. = list()
	for (var/name in action_list())
		. += name

/// Answers one request. keyword is the Topic keyword that routed it here.
/datum/host_lifecycle/proc/handle(list/input, addr, keyword = null)
	if (!keyword)
		keyword = default_keyword
	// BYOND gives IPv4 peers as 127.0.0.1:port; IPv6 is not accepted.
	var/peer = istext(addr) ? splittext(addr, ":")[1] : ""
	var/token = peer == "127.0.0.1" ? read_token() : null // no file is read for another machine
	if (peer != "127.0.0.1" || !host_lifecycle_hex(token, 32) || input["token"] != token || !host_lifecycle_hex(read_revision(), 40))
		return json_encode(list("ok" = FALSE, "error" = "unauthorized_or_disabled"))
	if (input[keyword] != "1")
		return json_encode(snapshot(FALSE, "malformed_request"))
	var/action = input["action"]
	var/datum/host_action/A = action_list()[action]
	if (!A)
		var/list/custom = extra_action(action, input)
		if (islist(custom))
			return json_encode(custom)
		return json_encode(snapshot(FALSE, "malformed_request"))
	var/list/allowed = list(keyword, "token", "action")
	if (A.operation != HOST_OP_NONE)
		allowed += list("session", "operation")
	allowed += A.params
	for (var/key in allowed)
		if (!(key in input))
			return json_encode(snapshot(FALSE, "malformed_request"))
	for (var/key in input)
		if (!(key in allowed) && !(key in A.optional))
			return json_encode(snapshot(FALSE, "malformed_request"))
	if (A.operation != HOST_OP_NONE)
		var/op = input["operation"]
		if (input["session"] != boot_session() || !host_lifecycle_hex(op, 32))
			return json_encode(snapshot(FALSE, "invalid_session_or_operation"))
		if (A.operation == HOST_OP_CURRENT && (!busy || op != operation))
			return json_encode(snapshot(FALSE, "not_this_operation"))
		if (A.operation == HOST_OP_NEW && (op in used_operations))
			return json_encode(snapshot(FALSE, "operation_used"))
	var/list/state = snapshot()
	var/error = A.perform(src, input, state)
	if (error)
		state["ok"] = FALSE
		state["error"] = error
	return json_encode(state)

/// Takes an operation for an action that starts work. Returns FALSE when the world is busy.
/datum/host_lifecycle/proc/begin(op)
	if (is_busy())
		return FALSE
	LAZYADD(used_operations, op)
	operation = op
	busy = TRUE
	last_error = null
	return TRUE

/// Ends the running operation; error stays in the status for the host to read.
/datum/host_lifecycle/proc/finish(error = null)
	busy = FALSE
	operation = null
	last_error = error
	error_save = error ? save_generation() : null

/// Warns the players for warn seconds, saves and stops. Sleeps; spawn it.
/datum/host_lifecycle/proc/run_save_shutdown(op, warn)
	var/stage = "error"
	try
		if (!host_countdown().countdown("shutdown", warn, "requested by the host"))
			finish("cancelled")
			return
		stage = "save_failed"
		if (!save_for_stop(op))
			host_countdown().clear()
			finish("save_failed")
			return
		stage = "stop_failed"
		stop_world(op)
		// A stop can return before the world closes, and one that failed must not leave the world busy for good.
		sleep(stop_wait)
		if (busy && operation == op)
			host_countdown().clear()
			finish("stop_failed")
	catch (var/exception/E)
		core_hooks().caught_error(E, "Host lifecycle save_shutdown [op]")
		if (busy && operation == op)
			host_countdown().clear()
			finish(stage)

// ---------------------------------------------------------------------------
// Actions

/datum/host_action
	var/name = null
	var/operation = HOST_OP_NONE
	// Parameters a request must carry, besides the keyword, token, action, session and operation.
	var/list/params = list()
	// Parameters it may carry.
	var/list/optional = list()

/// Does the action and adds its answer to state. Returns an error text, or null. Must not sleep:
/// spawn longer work and let the host follow it through status.
/datum/host_action/proc/perform(datum/host_lifecycle/L, list/input, list/state)
	return null

/// A whole number of seconds from min to max, or null.
/datum/host_action/proc/seconds_param(value, min = 0, max = HOST_WARN_MAX_SECONDS)
	var/seconds = istext(value) ? text2num(value) : null
	if (!isnum(seconds) || seconds != round(seconds) || seconds < min || seconds > max)
		return null
	return seconds

/datum/host_action/status
	name = "status"

/datum/host_action/players
	name = "players"
	operation = HOST_OP_NONE

/datum/host_action/players/perform(datum/host_lifecycle/L, list/input, list/state)
	L.players_info(state)

// Counts the players down to an update the host will carry out when it ends. Staff can call it
// off, which the host reads from shutdown_in going back to null.
/datum/host_action/planned_notice
	name = "planned_notice"
	params = list("seconds")
	optional = list("kind")

/datum/host_action/planned_notice/proc/start_countdown(kind, seconds)
	set waitfor = FALSE
	host_countdown().countdown(kind, seconds, "requested by the host")

/datum/host_action/planned_notice/perform(datum/host_lifecycle/L, list/input, list/state)
	var/seconds = seconds_param(input["seconds"], 1)
	if (isnull(seconds))
		return "refused:seconds"
	var/kind = input["kind"] || "update"
	if (!(kind in list("update", "restart", "maintenance", "shutdown")))
		return "refused:kind"
	if (L.is_busy())
		return "refused:busy"
	start_countdown(kind, seconds)
	state["notice"] = "started"
	state["shutdown_in"] = seconds
	state["shutdown_kind"] = kind

/datum/host_action/cancel_notice
	name = "cancel_notice"

/datum/host_action/cancel_notice/perform(datum/host_lifecycle/L, list/input, list/state)
	if (L.busy)
		return "refused:busy"
	if (!host_countdown().cancel("the host"))
		return "refused:nothing_to_cancel"
	state["shutdown_in"] = null
	state["shutdown_kind"] = null

// Warns the players (warn seconds, default 0), saves through the game and stops the world.
// A failed save leaves the world running with error "save_failed", a failed stop with "stop_failed".
/datum/host_action/save_shutdown
	name = "save_shutdown"
	operation = HOST_OP_NEW
	optional = list("warn")

/datum/host_action/save_shutdown/perform(datum/host_lifecycle/L, list/input, list/state)
	var/warn = 0
	if ("warn" in input)
		warn = seconds_param(input["warn"])
		if (isnull(warn))
			return "refused:warn"
	if (!L.world_ready())
		return "refused:not_ready"
	if (!L.begin(input["operation"]))
		return "refused:busy"
	var/op = input["operation"]
	spawn(0)
		L.run_save_shutdown(op, warn)
	state["busy"] = TRUE
	state["ready"] = FALSE
	state["operation"] = L.operation
	state["error"] = null

// ---------------------------------------------------------------------------

#ifndef CORE_HOST_LIFECYCLE_EXTERNAL_TOPIC
/datum/world_topic/host_lifecycle
	keyword = "host_lifecycle"
	private = TRUE

/datum/world_topic/host_lifecycle/Run(list/input, addr)
	return host_lifecycle().handle(input, addr, keyword)

/datum/world_topic/nomads_lifecycle
	keyword = "nomads_lifecycle"
	private = TRUE

/datum/world_topic/nomads_lifecycle/Run(list/input, addr)
	return host_lifecycle().handle(input, addr, keyword)
#endif
