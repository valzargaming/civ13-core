// Region hosting: the directory of a region group.
//
// A region group is several worlds (DreamDaemon processes), each with its own
// map and saves, that players and objects travel between. Each world learns
// the group from a settings list (the host writes it, usually as JSON), keeps
// one record per peer region and polls the peers for their state. A host
// helper ("doorman") may know which regions sleep; a sleeping world is never
// polled directly, because a connection to it wakes it.
//
// Game-neutral: the directory knows ids, names, kinds, addresses and states.
// A game subtypes /datum/region_directory to accept its own region kinds and
// settings, add to its answer and read extra fields from a peer's answer, and
// sets region_directory_type before start-up.
//
// Ported from Civ13's shard group (code/modules/persistence/shard_group.dm).

// How long one direct poll of a peer may take (deciseconds). A frozen world
// holds its port open and never answers, so a poll must give up on its own.
#define REGION_POLL_TIMEOUT 100
// A doorman's cached answer older than this (seconds) means it lost the world.
#define REGION_DOORMAN_FRESH_SECONDS 90
#define REGION_MAX_REGIONS 512

var/global/region_directory_type = /datum/region_directory
var/global/datum/region_directory/region_directory_instance = null

/// Returns this world's region directory, made on first use.
/proc/region_directory()
	if (!region_directory_instance)
		region_directory_instance = new region_directory_type
	return region_directory_instance

/// TRUE for a region or group id: 1 to 32 of a-z, 0-9, - and _.
/proc/region_id_valid(value)
	if (!istext(value) || !length(value) || length(value) > 32)
		return FALSE
	for (var/i = 1, i <= length(value), i++)
		var/c = text2ascii(value, i)
		if (!((c >= 48 && c <= 57) || (c >= 97 && c <= 122) || c == 45 || c == 95))
			return FALSE
	return TRUE

/// TRUE for host:port with a plain host name or IPv4 address; no scheme, path or query.
/proc/region_address_valid(value)
	if (!istext(value) || length(value) > 80)
		return FALSE
	var/colon = findlasttext(value, ":")
	if (colon < 2)
		return FALSE
	var/port = text2num(copytext(value, colon + 1))
	if (!isnum(port) || port < 1 || port > 65535 || "[port]" != copytext(value, colon + 1))
		return FALSE
	for (var/i = 1, i < colon, i++)
		var/c = text2ascii(value, i)
		if (!((c >= 48 && c <= 57) || (c >= 97 && c <= 122) || (c >= 65 && c <= 90) || c == 45 || c == 46))
			return FALSE
	return TRUE

/// The port of a host:port address.
/proc/region_address_port(address)
	return text2num(copytext(address, findlasttext(address, ":") + 1))

/datum/region_directory
	var/enabled = FALSE
	var/group = null
	var/region = null
	var/name = null
	var/kind = null
	var/address = null
	// The group's main region, and where new characters start (the mainland unless named).
	var/mainland = null
	var/start_region = null
	// host:port of the host's doorman, or null when the host runs none.
	var/doorman = null
	var/doorman_answering = TRUE
	// id -> list("name", "kind", "address", "state", "players", "checked", ...game fields)
	var/list/peers = list()
	var/list/order = list()
	var/last_error = null
	var/last_poll = 0
	// Bumped by each reload, so a poll that started before it is dropped.
	var/generation = 0
	// id -> the direct poll still waiting on it.
	var/list/polls_waiting = null

// ---------------------------------------------------------------------------
// Game hooks

/// TRUE when kind is a region kind this game runs. The base accepts any upper-case word.
/datum/region_directory/proc/kind_valid(kind)
	if (!istext(kind) || !length(kind) || length(kind) > 32)
		return FALSE
	for (var/i = 1, i <= length(kind), i++)
		var/c = text2ascii(kind, i)
		if (!((c >= 65 && c <= 90) || c == 95))
			return FALSE
	return TRUE

/// Reads the game's own settings. Returns null when they are fine, or why they are refused.
/datum/region_directory/proc/configure_game(list/settings, list/self)
	return null

/// Reads the game's own settings again on a reload. Never refuses: a bad game setting turns only that part off.
/datum/region_directory/proc/reload_game(list/settings)
	return

/// Adds the game's fields to this world's answer to a peer's poll.
/datum/region_directory/proc/describe_game(list/answer)
	return

/// Copies the game's fields from an up peer's answer into its record.
/datum/region_directory/proc/record_game(id, list/peer, list/reply)
	return

/// Called when a peer moved to another address: what was learned from the old one no longer holds.
/datum/region_directory/proc/forget_game(id, list/peer)
	return

/// One GET of a host helper on this machine as a decoded list, or null. Sleeps. The base has no HTTP client.
/datum/region_directory/proc/local_query(address, query)
	return null

// ---------------------------------------------------------------------------
// Configuration

/// Disables the directory and says why. Returns FALSE.
/datum/region_directory/proc/refuse(reason)
	enabled = FALSE
	peers = list()
	order = list()
	last_error = reason
	core_hooks().log_core("Region group: [reason]; this world runs on its own.")
	return FALSE

/// Takes the group from decoded settings. Returns TRUE when the world is in a group.
/datum/region_directory/proc/configure(list/settings)
	if (!islist(settings) || !region_id_valid(settings["group"]) || !region_id_valid(settings["region"]) || !islist(settings["regions"]))
		return refuse("the region settings need group, region and regions")
	var/list/regions = settings["regions"]
	if (regions.len < 1 || regions.len > REGION_MAX_REGIONS)
		return refuse("a group has 1 to [REGION_MAX_REGIONS] regions")
	var/list/found = list()
	var/list/seen_addresses = list()
	var/list/self = null
	for (var/list/entry in regions)
		if (!islist(entry) || !region_id_valid(entry["id"]) || (entry["id"] in found))
			return refuse("every region needs a unique id")
		if (!istext(entry["name"]) || !length(entry["name"]) || length(entry["name"]) > 64)
			return refuse("region [entry["id"]] needs a name of 1 to 64 characters")
		if (!kind_valid(entry["kind"]))
			return refuse("region [entry["id"]] has an unknown kind")
		if (!region_address_valid(entry["address"]) || (entry["address"] in seen_addresses))
			return refuse("region [entry["id"]] needs a unique host:port address")
		found += entry["id"]
		seen_addresses += entry["address"]
		if (entry["id"] == settings["region"])
			self = entry
	if (!self)
		return refuse("this region is not in its own region list")
	doorman = null
	if (!isnull(settings["doorman"]))
		if (!region_address_valid(settings["doorman"]))
			return refuse("doorman must be a host:port address")
		doorman = settings["doorman"]
	var/list/first = regions[1]
	mainland = first["id"]
	if (!isnull(settings["mainland"]))
		if (!(settings["mainland"] in found))
			return refuse("mainland must be one of the region ids")
		mainland = settings["mainland"]
	start_region = mainland
	if (!isnull(settings["start_region"]))
		if (!(settings["start_region"] in found))
			return refuse("start_region must be one of the region ids")
		start_region = settings["start_region"]
	var/game_refusal = configure_game(settings, self)
	if (game_refusal)
		return refuse(game_refusal)
	group = settings["group"]
	region = self["id"]
	name = self["name"]
	kind = self["kind"]
	address = self["address"]
	peers = list()
	order = list()
	for (var/list/entry in regions)
		if (entry["id"] != region)
			add_peer(entry)
	enabled = TRUE
	last_error = null
	return TRUE

/datum/region_directory/proc/add_peer(list/entry)
	order += entry["id"]
	peers[entry["id"]] = list("name" = entry["name"], "kind" = entry["kind"], "address" = entry["address"], "state" = "UNKNOWN", "players" = null, "checked" = null)

/// Takes new addresses and regions from settings while the world runs, keeping what is known of each peer.
/// A file for another group or region, or one that does not validate, changes nothing.
/// Returns "reloaded" or "refused:<reason>".
/datum/region_directory/proc/reload(list/settings)
	if (!enabled)
		return "refused:not_in_a_group"
	if (!islist(settings) || settings["group"] != group || settings["region"] != region || !islist(settings["regions"]))
		return "refused:another_region"
	var/list/regions = settings["regions"]
	if (regions.len < 1 || regions.len > REGION_MAX_REGIONS)
		return "refused:region_count"
	var/list/found = list()
	var/list/seen_addresses = list()
	for (var/list/entry in regions)
		if (!islist(entry) || !region_id_valid(entry["id"]) || (entry["id"] in found) || !istext(entry["name"]) || !length(entry["name"]) || length(entry["name"]) > 64 || !kind_valid(entry["kind"]))
			return "refused:bad_region"
		if (!region_address_valid(entry["address"]) || (entry["address"] in seen_addresses))
			return "refused:bad_address"
		found += entry["id"]
		seen_addresses += entry["address"]
	if (!(region in found))
		return "refused:another_region"
	generation++
	for (var/list/entry in regions)
		if (entry["id"] == region)
			address = entry["address"]
			continue
		var/list/peer = peers[entry["id"]]
		if (!peer)
			add_peer(entry)
			continue
		if (peer["address"] != entry["address"])
			peer["address"] = entry["address"]
			// Whatever answered on the old port was another world: ask again.
			peer["state"] = "UNKNOWN"
			peer["checked"] = null
			peer["transfers_held"] = FALSE
			forget_game(entry["id"], peer)
	if (istext(settings["mainland"]) && (settings["mainland"] in found))
		mainland = settings["mainland"]
	if (istext(settings["start_region"]) && (settings["start_region"] in found))
		start_region = settings["start_region"]
	reload_game(settings)
	core_hooks().log_core("Region group: directory reloaded.")
	return "reloaded"

// ---------------------------------------------------------------------------
// Answers and peer records

/// This world's answer to a peer's poll.
/datum/region_directory/proc/describe()
	. = list("group" = group, "region" = region, "name" = name, "kind" = kind, "players" = clients_count())
	// Nothing can arrive while the transfer agent here is on hold (transfer_agent.dm): peers stop sending.
	if (transfer_agent().held())
		.["transfers_held"] = 1
		transfer_agent().warn_held()
	describe_game(.)

/// How many players are connected. Games with their own client list may override it.
/datum/region_directory/proc/clients_count()
	. = 0
	for (var/client/C)
		.++

/// Reads one peer's answer. A world that answers for another group or region is never shown as that region.
/datum/region_directory/proc/record(id, answer, now)
	var/list/peer = peers ? peers[id] : null
	if (!peer)
		return FALSE
	peer["checked"] = now
	var/list/reply = null
	if (islist(answer))
		reply = answer
	else if (istext(answer))
		try
			reply = json_decode(answer)
		catch
			reply = null
	if (!islist(reply))
		peer["state"] = "DOWN"
		peer["players"] = null
		return FALSE
	if (reply["group"] != group || reply["region"] != id)
		peer["state"] = "MISMATCH"
		peer["players"] = null
		return FALSE
	peer["state"] = "UP"
	peer["players"] = isnum(reply["players"]) ? reply["players"] : null
	var/was_held = peer["transfers_held"]
	peer["transfers_held"] = reply["transfers_held"] ? TRUE : FALSE
	if (peer["transfers_held"] && !was_held)
		core_hooks().alert_staff("Travel to [peer["name"]] is paused: its transfer agent is on hold. Nobody is sent there from here until an operator clears it.")
	record_game(id, peer, reply)
	return TRUE

/// A peer the doorman reports as not awake: asleep (frozen), cold (stopped, started from its save on wake), waking, stopped or down.
/datum/region_directory/proc/record_sleeping(id, list/entry, now)
	var/list/peer = peers ? peers[id] : null
	if (!peer || !islist(entry))
		return FALSE
	peer["checked"] = now
	peer["players"] = 0
	peer["startable"] = entry["startable"] ? TRUE : FALSE
	peer["preparing"] = entry["preparing"] ? TRUE : FALSE
	peer["phase"] = istext(entry["phase"]) ? copytext(entry["phase"], 1, 41) : null
	peer["cold"] = entry["cold"] ? TRUE : FALSE
	switch (entry["state"])
		if ("asleep")
			peer["state"] = entry["cold"] ? "COLD" : "ASLEEP"
		if ("waking")
			peer["state"] = "WAKING"
		if ("stopped")
			peer["state"] = "STOPPED"
			peer["players"] = null
		else
			peer["state"] = "DOWN"
			peer["players"] = null
	return TRUE

/// TRUE when region id last said its transfer agent is on hold: it would refuse anything sent.
/datum/region_directory/proc/peer_transfers_held(id)
	var/list/peer = peers[id]
	return peer && peer["transfers_held"] ? TRUE : FALSE

/// A region's display name: this one, a peer's, or the id when unknown.
/datum/region_directory/proc/region_name(id)
	if (id == region)
		return name
	var/list/peer = peers[id]
	return peer ? peer["name"] : id

/// Where this world reaches a peer: over loopback when the peer shares this world's host.
/datum/region_directory/proc/peer_address(list/peer)
	var/target = peer ? peer["address"] : null
	if (!istext(target) || !istext(address))
		return target
	var/host = copytext(address, 1, findlasttext(address, ":"))
	if (host == copytext(target, 1, findlasttext(target, ":")))
		return "127.0.0.1:[region_address_port(target)]"
	return target

/// The answer to a peer's "shard_region" topic, as JSON (world_topic.dm).
/// With input["peers"] it also lists the state this world sees for each peer.
/proc/region_directory_topic(list/input)
	var/datum/region_directory/D = region_directory()
	if (!D.enabled)
		return json_encode(list("group" = null))
	var/list/answer = D.describe()
	if (islist(input) && input["peers"])
		var/list/seen = list()
		for (var/id in D.order)
			var/list/peer = D.peers[id]
			seen[id] = peer["state"]
		answer["peers"] = seen
	return json_encode(answer)

// ---------------------------------------------------------------------------
// Polling

/// "port" -> the doorman's entry for every world it hosts, or null.
/datum/region_directory/proc/doorman_states()
	if (!doorman)
		return null
	var/list/reply = local_query(doorman, "host_status=1")
	if (!islist(reply) || !islist(reply["instances"]))
		return null
	var/list/by_port = list()
	for (var/list/entry in reply["instances"])
		if (isnum(entry["port"]))
			by_port["[entry["port"]]"] = entry
	return by_port

/// What a direct poll asks the world at address. The shard_region Topic handler (world_topic.dm) answers it.
/datum/region_directory/proc/poll_url(address)
	return "byond://[address]?shard_region=1&format=json"

/// Asks one peer directly; TRUE when it answered as itself. A peer that does not answer within
/// REGION_POLL_TIMEOUT keeps its last state and is not asked again until that call ends. Sleeps.
/datum/region_directory/proc/poll_peer(id)
	var/list/peer = peers ? peers[id] : null
	if (!peer)
		return FALSE
	var/polled_generation = generation
	var/polled_address = peer_address(peer)
	var/datum/region_peer_poll/waiting = polls_waiting ? polls_waiting[id] : null
	if (waiting && !waiting.done)
		return FALSE
	var/datum/region_peer_poll/poll = new
	if (!polls_waiting)
		polls_waiting = list()
	polls_waiting[id] = poll
	poll.ask(poll_url(polled_address))
	var/deadline = world.time + REGION_POLL_TIMEOUT
	while (!poll.done && world.time < deadline)
		sleep(1)
	if (!poll.done)
		core_hooks().log_core("Region group: [id] did not answer a direct poll within [REGION_POLL_TIMEOUT / 10] seconds; it keeps its last state.")
		return FALSE
	if (!polls_waiting || polls_waiting[id] != poll)
		return FALSE
	polls_waiting -= id
	var/list/current = peers[id]
	if (current != peer || generation != polled_generation || peer_address(current) != polled_address)
		return FALSE
	return record(id, poll.answer, world.time)

/// Polls every peer once, reading sleeping and recently seen worlds from the doorman. Sleeps.
/datum/region_directory/proc/poll_once()
	last_poll = world.time
	var/list/hosted = doorman_states()
	if (doorman && (hosted ? !doorman_answering : doorman_answering))
		doorman_answering = !!hosted
		core_hooks().log_core(hosted ? "Region group: the host doorman answers again." : "Region group: the host doorman does not answer; sleeping regions read as down until it does.")
	for (var/id in order.Copy())
		var/list/peer = peers[id]
		if (!peer)
			continue
		var/list/entry = hosted ? hosted["[region_address_port(peer["address"])]"] : null
		if (islist(entry) && entry["state"] != "awake" && (entry["state"] != "waking" || !poll_peer(id)))
			record_sleeping(id, entry, world.time)
			continue
		if (islist(entry) && entry["state"] == "awake" && islist(entry["region"]) && isnum(entry["cached_age"]) && entry["cached_age"] <= REGION_DOORMAN_FRESH_SECONDS)
			record(id, entry["region"], world.time)
			continue
		if (!islist(entry) || entry["state"] == "awake")
			poll_peer(id)

// One world.Export to a peer, run apart so the caller can stop waiting.
/datum/region_peer_poll
	var/answer = null
	var/done = FALSE

/datum/region_peer_poll/proc/ask(target)
	set waitfor = FALSE
	var/result = null
	try
		result = world.Export(target)
	catch
		result = null
	answer = result
	done = TRUE

#undef REGION_POLL_TIMEOUT
#undef REGION_DOORMAN_FRESH_SECONDS
#undef REGION_MAX_REGIONS
