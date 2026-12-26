// world/Topic routing: what the launcher, the host tools, bots and peer regions ask a world.
//
// The game's /world/Topic(T, addr) returns world_topic_router().route(T, addr). A request names
// its handler by a keyword in its parameters (?status, ?ping&format=json, ?shard_region&peers=1).
// Handlers are /datum/world_topic subtypes with a keyword; a game adds its own by subtyping.
//
// Callers that aren't trusted are flood-guarded: an over-long request gets no answer, and neither
// does an address that has already asked max_requests times in the current window. Nobody is banned,
// since several launchers can share one address. Private handlers (those that carry credentials) are
// never written to the log, and answer before any other keyword in the same request.
//
// Core handlers here: ping and status (the launcher's status poll: players and map_name, plus game
// fields). Other modules bring their own beside their code: shard_region (region_directory.dm),
// agent_control (agent_api.dm), host_lifecycle and remote_lookup. So this file needs only
// core_base.dme.
// Ported from Civ13's /world/Topic and world_topic.dm.

var/global/world_topic_router_type = /datum/world_topic_router
var/global/datum/world_topic_router/world_topic_router_instance = null

/// Returns the Topic router, made on first use.
/proc/world_topic_router()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/world_topic_router // checked by DreamChecker; nothing at compile time
#endif
	if (!world_topic_router_instance)
		world_topic_router_instance = new world_topic_router_type
	return world_topic_router_instance

/datum/world_topic
	var/keyword = null
	// Written to the log when it runs.
	var/log = FALSE
	// Carries credentials and has its own limits: never logged, skips the flood guard.
	var/private = FALSE

/// Answers one request. Return text, or a list sent as JSON (format=json) or parameters.
/datum/world_topic/proc/Run(list/input, addr)
	return null

/datum/world_topic_router
	// Hosts that skip the flood guard (the launcher, host tools).
	var/list/trusted = list("127.0.0.1")
	var/max_length = 1024
	// Requests an untrusted address may make in one window, and the window's length in deciseconds.
	var/max_requests = 20
	var/window = 100
	var/tmp/list/handlers = null
	// Untrusted address -> requests in this window; made anew for each window.
	var/tmp/list/asked = null
	var/tmp/window_ends = 0

/// The game's extra status fields (map, round, mode) for the status handler.
/datum/world_topic_router/proc/status_extra(list/out)
	return

/// Whether a host (an address without its port) skips the flood guard. A game may ask its settings instead.
/datum/world_topic_router/proc/trusts(host)
	return host in trusted

/// keyword -> handler type, made on first use.
/datum/world_topic_router/proc/handler_types()
	if (!handlers)
		handlers = list()
		for (var/path in typesof(/datum/world_topic))
			var/datum/world_topic/T = path
			var/keyword = initial(T.keyword)
			// route() drops "key" from every request, so it can't name a handler.
			if (!keyword || keyword == "key")
				continue
			if (handlers[keyword])
				core_hooks().log_core("Topic: [path] and [handlers[keyword]] share the keyword [keyword]; keeping the first.")
				continue
			handlers[keyword] = path
	return handlers

/// Answers world/Topic(T, addr).
/datum/world_topic_router/proc/route(T, addr)
	if (!istext(T))
		return null
	var/host = istext(addr) ? splittext(addr, ":")[1] : ""
	var/list/input = params2list(T)
	var/datum/world_topic/handler_type = null
	var/list/types = handler_types()
	// A private handler wins over any other keyword, so its credentials never reach the log.
	for (var/key in input)
		var/datum/world_topic/found = types[key]
		if (!found)
			continue
		if (initial(found.private))
			handler_type = found
			break
		if (!handler_type)
			handler_type = found
	var/is_private = handler_type && initial(handler_type.private)
	// Private handlers have their own limits (the agent API locks out failed logins).
	if (!is_private && !trusts(host) && flooding(host, length(T)))
		return null
	if (!handler_type)
		return null
	if (initial(handler_type.log) && !is_private)
		core_hooks().log_core("TOPIC: \"[T]\" from [addr]")
	var/datum/world_topic/handler = new handler_type
	input -= "key"
	. = handler.Run(input, addr)
	if (islist(.))
		. = input["format"] == "json" ? json_encode(.) : list2params(.)

/// Counts a request from an untrusted host. Returns TRUE when it must not be answered.
/datum/world_topic_router/proc/flooding(host, size)
	if (size >= max_length)
		return TRUE
	if (!asked || world.time >= window_ends)
		asked = list()
		window_ends = world.time + window
	asked[host] += 1
	if (asked[host] == max_requests + 1)
		core_hooks().log_core("TOPIC: [host] asks too often and gets no answer for up to [window / 10] seconds.")
	return asked[host] > max_requests

// ---------------------------------------------------------------------------
// Core handlers

/datum/world_topic/ping
	keyword = "ping"

/datum/world_topic/ping/Run(list/input, addr)
	return "pong"

/datum/world_topic/status
	keyword = "status"

/datum/world_topic/status/Run(list/input, addr)
	var/players = 0
	for (var/client/C)
		players++
	var/list/out = list("players" = players, "host" = world.host || null, "hub" = world.visibility ? 1 : 0, "map_name" = world.name)
	world_topic_router().status_extra(out)
	return out
