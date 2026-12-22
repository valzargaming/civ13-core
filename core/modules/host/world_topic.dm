// world/Topic routing: what the launcher, the host tools, bots and peer regions ask a world.
//
// The game's /world/Topic(T, addr) returns world_topic_router().route(T, addr). A request names
// its handler by a keyword in its parameters (?status, ?ping&format=json, ?shard_region&peers=1).
// Handlers are /datum/world_topic subtypes with a keyword; a game adds its own by subtyping.
//
// Callers not on the trusted list are flood-guarded: an over-long request or a second request
// inside min_interval bans that address from Topic calls until the world restarts. Private
// handlers (those that carry credentials) are never written to the log, and answer before any other
// keyword in the same request.
//
// Core handlers: ping, status (the launcher's status poll: players, map_name,
// round_duration_in_ticks, plus game fields), shard_region (the region directory, also as
// region_directory) and agent_control (the agent API).
// Ported from Civ13's /world/Topic and world_topic.dm.

var/global/world_topic_router_type = /datum/world_topic_router
var/global/datum/world_topic_router/world_topic_router_instance = null

/// Returns the Topic router, made on first use.
/proc/world_topic_router()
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
	// Deciseconds an untrusted address must wait between requests.
	var/min_interval = 20
	var/tmp/list/handlers = null
	var/tmp/list/banned = null
	var/tmp/list/next_allowed = null

/// The game's extra status fields (map, round, mode) for the status handler.
/datum/world_topic_router/proc/status_extra(list/out)
	return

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
	if (banned && banned[host])
		return null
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
	if (!(host in trusted) && !is_private)
		if (length(T) >= max_length)
			ban(host, "too long a request")
			return null
		LAZYINITLIST(next_allowed)
		if (next_allowed[host] && world.time < next_allowed[host])
			ban(host, "too frequent requests")
			return null
		next_allowed[host] = world.time + min_interval
	if (!handler_type)
		return null
	if (initial(handler_type.log) && !is_private)
		core_hooks().log_core("TOPIC: \"[T]\" from [addr]")
	var/datum/world_topic/handler = new handler_type
	input -= "key"
	. = handler.Run(input, addr)
	if (islist(.))
		. = input["format"] == "json" ? json_encode(.) : list2params(.)

/datum/world_topic_router/proc/ban(host, why)
	LAZYSET(banned, host, TRUE)
	core_hooks().log_core("TOPIC: [host] is banned from Topic calls until restart: [why].")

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

/datum/world_topic/shard_region
	keyword = "shard_region"

/datum/world_topic/shard_region/Run(list/input, addr)
	return region_directory_topic(input)

// What core worlds from before 2026-12-22 ask their peers.
/datum/world_topic/shard_region/old_name
	keyword = "region_directory"

/datum/world_topic/agent_control
	keyword = "agent_control"
	private = TRUE

/datum/world_topic/agent_control/Run(list/input, addr)
	return agent_api().handle(input, addr)
