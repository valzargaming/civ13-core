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
// Deciseconds between start_polling()'s polls, and how soon refresh_now() may ask again.
#define REGION_POLL_INTERVAL 600
#define REGION_REFRESH_FLOOR 150

#ifndef PROC_REF
#define PROC_REF(X) (nameof(.proc/##X))
#endif

var/global/region_directory_type = /datum/region_directory
var/global/datum/region_directory/region_directory_instance = null

/// Returns this world's region directory, made on first use.
/proc/region_directory()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/region_directory // checked by DreamChecker; nothing at compile time
#endif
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

/// TRUE strictly for 127.0.0.1:<port> loopback with a canonical port 1-65535.
/proc/region_loopback_address_valid(value)
	if (!istext(value) || copytext(value, 1, 11) != "127.0.0.1:")
		return FALSE
	return region_address_valid(value)

/// TRUE for a mesh peer id matching `^[A-Za-z0-9._-]{1,64}$` with no "..".
/proc/region_mesh_peer_id_valid(value)
	if (!istext(value) || !length(value) || length(value) > 64)
		return FALSE
	if (findtext(value, ".."))
		return FALSE
	for (var/i = 1, i <= length(value), i++)
		var/c = text2ascii(value, i)
		if (!((c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 45 || c == 46 || c == 95))
			return FALSE
	return TRUE

/datum/region_directory
	var/enabled = FALSE
	var/group = null
	var/region = null
	var/name = null
	var/kind = null
	var/address = null
	// Optional id of the machine hosting this world (for multi-machine groups).
	var/host = null
	// Optional loopback tunnel address (127.0.0.1:<port>) and mesh node peer id for this world.
	var/tunnel_address = null
	var/mesh_peer_id = null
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
	var/polling = FALSE
	// Asked before each answer to a peer, when set: returns TRUE while nothing may arrive here.
	// The transfer agent sets it when it goes on hold.
	var/datum/callback/arrivals_held = null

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

/// One GET of a host helper on this machine as a decoded list, or null. Sleeps. Only loopback addresses are asked.
/datum/region_directory/proc/local_query(address, query)
	if (!istext(address) || copytext(address, 1, 11) != "127.0.0.1:")
		return null
	var/text = core_hooks().http_get("http://[address]/?[query]")
	if (!istext(text))
		return null
	var/list/reply = null
	try
		reply = json_decode(text)
	catch
		return null
	return islist(reply) ? reply : null

/// Runs after each poll of start_polling(), for the game's own refreshes. May sleep.
/datum/region_directory/proc/polled()
	return

/// Tells a player waiting for region id how it is getting on. phase is "waking", "ready" or "failed";
/// the caller of wake_peer() already gets the text of a failure, so the base says nothing for it.
/// A player who waited a minute or more may have looked away, so their window flashes once it is ready.
/// waited is in deciseconds.
/datum/region_directory/proc/wake_told(mob/notify, id, phase, line, waited = 0)
	if (!notify || !notify.client)
		return
	if (phase != "failed")
		core_hooks().tell(notify, line)
	if (phase == "ready" && waited >= 600)
		winset(notify.client, "mainwindow", "flash=2;")

/// What a player first hears when region id is woken for them. eta is in seconds.
/datum/region_directory/proc/wake_notice(id, eta, mob/notify = null)
	return "[region_name(id)] is [wait_state(id)].[eta >= 60 ? " It may take up to [round(eta / 60) + 1] minutes." : ""]"

// ---------------------------------------------------------------------------
// Configuration

/// Disables the directory and says why. Returns FALSE.
/datum/region_directory/proc/refuse(reason)
	enabled = FALSE
	group = null
	region = null
	name = null
	kind = null
	address = null
	host = null
	tunnel_address = null
	mesh_peer_id = null
	mainland = null
	start_region = null
	doorman = null
	doorman_answering = TRUE
	peers = list()
	order = list()
	polls_waiting = null
	last_error = reason
	core_hooks().log_core("Region group: [reason]; this world runs on its own.")
	return FALSE

/// Takes the group from decoded settings. Returns TRUE when the world is in a group.
/datum/region_directory/proc/configure(list/settings)
	if (!islist(settings) || !region_id_valid(settings["group"]) || !region_id_valid(settings["region"]) || !islist(settings["regions"]))
		return refuse("the region settings need group, region and regions")
	if (!isnull(settings["host"]) && !region_id_valid(settings["host"]))
		return refuse("host must be a valid region id")
	var/list/regions = settings["regions"]
	if (regions.len < 1 || regions.len > REGION_MAX_REGIONS)
		return refuse("a group has 1 to [REGION_MAX_REGIONS] regions")
	var/list/found = list()
	var/list/seen_addresses = list()
	var/list/seen_internal = list()
	var/list/seen_tunnels = list()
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
		if (!isnull(entry["host"]) && !region_id_valid(entry["host"]))
			return refuse("region [entry["id"]] has an invalid host")
		if (!isnull(entry["internal_address"]))
			if (!region_address_valid(entry["internal_address"]) || (entry["internal_address"] in seen_internal))
				return refuse("region [entry["id"]] needs a unique host:port internal address")
			seen_internal += entry["internal_address"]
		if (!isnull(entry["tunnel_address"]))
			if (!region_loopback_address_valid(entry["tunnel_address"]) || (entry["tunnel_address"] in seen_tunnels))
				return refuse("region [entry["id"]] needs a unique 127.0.0.1:port tunnel address")
			seen_tunnels += entry["tunnel_address"]
		if (!isnull(entry["mesh_peer_id"]) && !region_mesh_peer_id_valid(entry["mesh_peer_id"]))
			return refuse("region [entry["id"]] has an invalid mesh peer id")
		found += entry["id"]
		seen_addresses += entry["address"]
		if (entry["id"] == settings["region"])
			self = entry
	if (!self)
		return refuse("this region is not in its own region list")
	var/new_doorman = null
	if (!isnull(settings["doorman"]))
		if (!region_address_valid(settings["doorman"]))
			return refuse("doorman must be a host:port address")
		new_doorman = settings["doorman"]
	var/list/first = regions[1]
	var/new_mainland = first["id"]
	if (!isnull(settings["mainland"]))
		if (!(settings["mainland"] in found))
			return refuse("mainland must be one of the region ids")
		new_mainland = settings["mainland"]
	var/new_start_region = new_mainland
	if (!isnull(settings["start_region"]))
		if (!(settings["start_region"] in found))
			return refuse("start_region must be one of the region ids")
		new_start_region = settings["start_region"]
	var/game_refusal = configure_game(settings, self)
	if (game_refusal)
		return refuse(game_refusal)
	doorman = new_doorman
	doorman_answering = TRUE
	mainland = new_mainland
	start_region = new_start_region
	group = settings["group"]
	region = self["id"]
	name = self["name"]
	kind = self["kind"]
	address = self["address"]
	host = istext(self["host"]) ? self["host"] : (istext(settings["host"]) ? settings["host"] : null)
	tunnel_address = istext(self["tunnel_address"]) ? self["tunnel_address"] : null
	mesh_peer_id = istext(self["mesh_peer_id"]) ? self["mesh_peer_id"] : null
	peers = list()
	order = list()
	polls_waiting = null
	for (var/list/entry in regions)
		if (entry["id"] != region)
			add_peer(entry)
	enabled = TRUE
	last_error = null
	return TRUE

/datum/region_directory/proc/add_peer(list/entry)
	order += entry["id"]
	peers[entry["id"]] = list(
		"name" = entry["name"],
		"kind" = entry["kind"],
		"address" = entry["address"],
		"host" = istext(entry["host"]) ? entry["host"] : null,
		"internal_address" = istext(entry["internal_address"]) ? entry["internal_address"] : null,
		"tunnel_address" = istext(entry["tunnel_address"]) ? entry["tunnel_address"] : null,
		"mesh_peer_id" = istext(entry["mesh_peer_id"]) ? entry["mesh_peer_id"] : null,
		"state" = "UNKNOWN",
		"players" = null,
		"checked" = null,
	)

/// Takes new addresses and regions from settings while the world runs, keeping what is known of each peer.
/// A file for another group or region, or one that does not validate, changes nothing.
/// Returns "reloaded" or "refused:<reason>".
/datum/region_directory/proc/reload(list/settings)
	if (!enabled)
		return "refused:not_in_a_group"
	if (!islist(settings) || settings["group"] != group || settings["region"] != region || !islist(settings["regions"]))
		return "refused:another_region"
	if (!isnull(settings["host"]) && !region_id_valid(settings["host"]))
		return "refused:bad_host"
	var/list/regions = settings["regions"]
	if (regions.len < 1 || regions.len > REGION_MAX_REGIONS)
		return "refused:region_count"
	var/list/found = list()
	var/list/seen_addresses = list()
	var/list/seen_internal = list()
	var/list/seen_tunnels = list()
	// A kind this build does not know is taken: the host may be newer, and refusing it would leave every old address.
	for (var/list/entry in regions)
		if (!islist(entry) || !region_id_valid(entry["id"]) || (entry["id"] in found) || !istext(entry["name"]) || !length(entry["name"]) || length(entry["name"]) > 64)
			return "refused:bad_region"
		if (!region_address_valid(entry["address"]) || (entry["address"] in seen_addresses))
			return "refused:bad_address"
		if (!isnull(entry["host"]) && !region_id_valid(entry["host"]))
			return "refused:bad_region"
		if (!isnull(entry["internal_address"]))
			if (!region_address_valid(entry["internal_address"]) || (entry["internal_address"] in seen_internal))
				return "refused:bad_address"
			seen_internal += entry["internal_address"]
		if (!isnull(entry["tunnel_address"]))
			if (!region_loopback_address_valid(entry["tunnel_address"]) || (entry["tunnel_address"] in seen_tunnels))
				return "refused:bad_address"
			seen_tunnels += entry["tunnel_address"]
		if (!isnull(entry["mesh_peer_id"]) && !region_mesh_peer_id_valid(entry["mesh_peer_id"]))
			return "refused:bad_region"
		found += entry["id"]
		seen_addresses += entry["address"]
	if (!(region in found))
		return "refused:another_region"
	generation++
	for (var/list/entry in regions)
		if (entry["id"] == region)
			address = entry["address"]
			host = istext(entry["host"]) ? entry["host"] : (istext(settings["host"]) ? settings["host"] : null)
			tunnel_address = istext(entry["tunnel_address"]) ? entry["tunnel_address"] : null
			mesh_peer_id = istext(entry["mesh_peer_id"]) ? entry["mesh_peer_id"] : null
			continue
		var/list/peer = peers[entry["id"]]
		if (!peer)
			add_peer(entry)
			continue
		var/new_host = istext(entry["host"]) ? entry["host"] : peer["host"]
		var/new_internal = istext(entry["internal_address"]) ? entry["internal_address"] : null
		var/new_tunnel = istext(entry["tunnel_address"]) ? entry["tunnel_address"] : null
		var/new_mesh_peer = istext(entry["mesh_peer_id"]) ? entry["mesh_peer_id"] : null
		if (peer["address"] != entry["address"] || peer["internal_address"] != new_internal || peer["host"] != new_host || peer["tunnel_address"] != new_tunnel || peer["mesh_peer_id"] != new_mesh_peer)
			peer["address"] = entry["address"]
			peer["internal_address"] = new_internal
			peer["host"] = new_host
			peer["tunnel_address"] = new_tunnel
			peer["mesh_peer_id"] = new_mesh_peer
			if (polls_waiting)
				polls_waiting -= entry["id"]
			// Whatever answered on the old route was another world: ask again.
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
	if (istext(host))
		.["host"] = host
	if (istext(mesh_peer_id))
		.["mesh_peer_id"] = mesh_peer_id
	// Nothing can arrive while the transfer agent here is on hold (transfer_agent.dm): peers stop sending.
	if (arrivals_held && arrivals_held.Invoke())
		.["transfers_held"] = 1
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
	if (isnull(peer["host"]) && region_id_valid(reply["host"]))
		peer["host"] = reply["host"]
	if (isnull(peer["mesh_peer_id"]) && region_mesh_peer_id_valid(reply["mesh_peer_id"]))
		peer["mesh_peer_id"] = reply["mesh_peer_id"]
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
	if (isnull(peer["host"]) && region_id_valid(entry["host"]))
		peer["host"] = entry["host"]
	if (isnull(peer["mesh_peer_id"]) && region_mesh_peer_id_valid(entry["mesh_peer_id"]))
		peer["mesh_peer_id"] = entry["mesh_peer_id"]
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

/// TRUE when region id runs on the same machine as this world.
/datum/region_directory/proc/peer_is_local(id)
	if (id == region)
		return TRUE
	var/list/peer = peers ? peers[id] : null
	if (!peer)
		return FALSE
	if (istext(host) && istext(peer["host"]))
		return host == peer["host"]
	if (!istext(address) || !istext(peer["address"]))
		return FALSE
	return copytext(address, 1, findlasttext(address, ":")) == copytext(peer["address"], 1, findlasttext(peer["address"], ":"))

/// Effective address for a peer record (or this world when peer is null): tunnel_address if valid loopback, else address.
/datum/region_directory/proc/effective_address(list/peer = null)
	if (islist(peer))
		return region_loopback_address_valid(peer["tunnel_address"]) ? peer["tunnel_address"] : peer["address"]
	return region_loopback_address_valid(tunnel_address) ? tunnel_address : address

/// Where this world reaches a peer: tunnel_address when valid loopback, else internal_address when set, else loopback on the same host, else address.
/datum/region_directory/proc/peer_address(list/peer)
	if (!islist(peer))
		return null
	if (region_loopback_address_valid(peer["tunnel_address"]))
		return peer["tunnel_address"]
	if (istext(peer["internal_address"]))
		return peer["internal_address"]
	var/target = peer["address"]
	if (!istext(target))
		return target
	if (istext(host) && istext(peer["host"]))
		return host == peer["host"] ? "127.0.0.1:[region_address_port(target)]" : target
	if (!istext(address))
		return target
	var/self_host = copytext(address, 1, findlasttext(address, ":"))
	if (self_host == copytext(target, 1, findlasttext(target, ":")))
		return "127.0.0.1:[region_address_port(target)]"
	return target

/// The answer to a peer's "shard_region" topic, as a list.
/// With "peers" in input it also lists the state this world sees for each peer.
/proc/region_directory_topic(list/input)
	var/datum/region_directory/D = region_directory()
	if (!D.enabled)
		return list("group" = null)
	var/list/answer = D.describe()
	if (islist(input) && input["peers"])
		var/list/seen = list()
		for (var/id in D.order)
			var/list/peer = D.peers[id]
			seen[id] = peer["state"]
		answer["peers"] = seen
	return answer

/datum/world_topic/shard_region
	keyword = "shard_region"

/datum/world_topic/shard_region/Run(list/input, addr)
	return region_directory_topic(input)

// What core worlds from before 2026-12-22 ask their peers. They read JSON without asking for it.
/datum/world_topic/shard_region/old_name
	keyword = "region_directory"

/datum/world_topic/shard_region/old_name/Run(list/input, addr)
	return json_encode(..())

// ---------------------------------------------------------------------------
// Polling

/// The doorman's answer as a list, or null when there is none. Sleeps.
/datum/region_directory/proc/ask_doorman(query)
	return doorman ? local_query(doorman, query) : null

/// "port" -> the doorman's entry for every world it hosts, or null.
/datum/region_directory/proc/doorman_states()
	var/list/reply = ask_doorman("host_status=1")
	if (!islist(reply) || !islist(reply["instances"]))
		return null
	var/list/by_port = list()
	for (var/list/entry in reply["instances"])
		if (isnum(entry["port"]))
			by_port["[entry["port"]]"] = entry
	return by_port

/// What a direct poll asks the world at address. The shard_region Topic handler above answers it.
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
	if (!enabled)
		return
	last_poll = world.time
	var/list/hosted = doorman_states()
	if (doorman && (hosted ? !doorman_answering : doorman_answering))
		doorman_answering = !!hosted
		core_hooks().log_core(hosted ? "Region group: the host doorman answers again." : "Region group: the host doorman does not answer; sleeping regions read as down until it does.")
	for (var/id in order.Copy())
		var/list/peer = peers[id]
		if (!peer)
			continue
		var/local = peer_is_local(id)
		// Never direct-poll local peers when the configured doorman did not answer:
		// frozen worlds hold their ports open, stalling sequential polls and risking wakes.
		if (!hosted && doorman && local)
			continue
		var/list/entry = (hosted && local) ? hosted["[region_address_port(peer["address"])]"] : null
		if (islist(entry) && entry["state"] != "awake" && (entry["state"] != "waking" || !poll_peer(id)))
			record_sleeping(id, entry, world.time)
			continue
		if (islist(entry) && entry["state"] == "awake" && islist(entry["region"]) && isnum(entry["cached_age"]) && entry["cached_age"] <= REGION_DOORMAN_FRESH_SECONDS)
			record(id, entry["region"], world.time)
			continue
		if (!islist(entry) || entry["state"] == "awake")
			poll_peer(id)

/// Reads one peer's state afresh, before a player is sent there. The doorman is asked first: it knows
/// whether a world on this host sleeps, where a direct poll would fail and read it as down.
/// TRUE when the peer answers as up. Sleeps.
/datum/region_directory/proc/refresh_peer(id)
	var/list/peer = peers[id]
	if (!peer)
		return FALSE
	if (doorman && peer_is_local(id))
		var/list/hosted = doorman_states()
		if (!hosted)
			return FALSE
		var/list/entry = hosted["[region_address_port(peer["address"])]"]
		if (islist(entry) && entry["state"] != "awake")
			record_sleeping(id, entry, world.time)
			return FALSE
	return poll_peer(id)

/// The doorman's entry for a local peer it hosts, or null. Sleeps.
/datum/region_directory/proc/doorman_entry(list/peer, id = null)
	if (!peer)
		return null
	if (id)
		if (!peer_is_local(id))
			return null
	else
		for (var/peer_id in peers)
			if (peers[peer_id] == peer)
				id = peer_id
				break
		if (!id || !peer_is_local(id))
			return null
	var/list/hosted = doorman_states()
	var/list/entry = hosted ? hosted["[region_address_port(peer["address"])]"] : null
	return islist(entry) ? entry : null

/// Asks the peers again for a player's Refresh, unless they were asked moments ago. Sleeps.
/datum/region_directory/proc/refresh_now()
	if (!enabled || (last_poll && world.time - last_poll < REGION_REFRESH_FLOOR))
		return FALSE
	poll_once()
	return TRUE

/// Polls the peers once a minute for as long as this world is in a group. Call it once at start-up.
/datum/region_directory/proc/start_polling()
	set waitfor = FALSE
	if (!enabled || polling)
		return
	polling = TRUE
	sleep(0) // start-up goes on before the first poll
	while (enabled)
		poll_once()
		polled()
		sleep(REGION_POLL_INTERVAL)
	polling = FALSE

// ---------------------------------------------------------------------------
// Waking

/// TRUE for a local peer that sleeps, or is stopped but not kept down, and that the doorman can wake.
/datum/region_directory/proc/peer_wakeable(id)
	var/list/peer = peers[id]
	if (!doorman || !peer || !peer_is_local(id))
		return FALSE
	return (peer["state"] in list("ASLEEP", "COLD", "WAKING")) || (peer["state"] == "STOPPED" && peer["startable"])

/// TRUE for a stopped peer that no traveller may start: kept down on purpose, or without a doorman to start it.
/datum/region_directory/proc/peer_closed(id)
	var/list/peer = peers[id]
	return peer && peer["state"] == "STOPPED" && !peer_wakeable(id)

/// Asks the doorman to wake a peer, without waiting for it. Sleeps while the doorman is asked. A list:
/// "result" is "up", "refused" (nothing was woken; "reason" says why), "accepted" ("eta" in seconds) or
/// "ambiguous" (no reply: it may be waking, so wake nothing else).
/datum/region_directory/proc/ask_wake(id)
	var/list/peer = peers[id]
	if (!peer)
		return list("result" = "refused", "reason" = "That land is not known here.")
	if (peer["state"] == "UP")
		return list("result" = "up")
	if (peer_closed(id))
		return list("result" = "refused", "reason" = "[peer["name"]] is closed for now. It opens again once the land is back.")
	if (!peer_is_local(id) || !peer_wakeable(id))
		return list("result" = "refused", "reason" = "[peer["name"]] is not answering right now.")
	// start=1: a stopped world is started too. The doorman starts one already being prepared only once.
	var/list/reply = ask_doorman("wake=1&port=[region_address_port(peer["address"])]&start=1")
	if (!islist(reply))
		core_hooks().log_core("Region group: no reply from the doorman to waking [id]; it may be waking.")
		return list("result" = "ambiguous", "eta" = 60)
	if (!reply["ok"])
		core_hooks().log_core("Region group: waking [id] was refused: [reply["error"]][reply["reason"] ? " ([reply["reason"]])" : ""].")
		switch (reply["error"])
			if ("low memory")
				return list("result" = "refused", "reason" = "[peer["name"]] cannot be reached while its host is short of memory. Try again later.")
			if ("kept down")
				peer["startable"] = FALSE
				return list("result" = "refused", "reason" = "[peer["name"]] is closed for now. It opens again once the land is back.")
			if ("not startable")
				if (peer["state"] == "STOPPED")
					peer["startable"] = FALSE
		return list("result" = "refused", "reason" = "[peer["name"]] cannot be woken right now. Ask an admin.")
	if (reply["preparing"] && peer["state"] == "STOPPED")
		core_hooks().alert_staff("[peer["name"]] was not running, so it is being started for a traveller.")
	peer["state"] = "WAKING"
	peer["preparing"] = reply["preparing"] ? TRUE : FALSE
	return list("result" = "accepted", "eta" = isnum(reply["eta"]) ? clamp(reply["eta"], 0, peer["preparing"] ? 1800 : 900) : 60, "preparing" = peer["preparing"])

/// The state of a peer being woken or prepared, in words.
/datum/region_directory/proc/wait_state(id)
	var/list/peer = peers[id]
	if (!peer)
		return "not answering"
	if (peer["preparing"])
		var/phase = peer["phase"]
		if (istext(phase))
			if (findtext(phase, "waiting"))
				return "waiting its turn to be built"
			if (findtext(phase, "compil") || findtext(phase, "checking out") || findtext(phase, "install"))
				return "being built"
			if (findtext(phase, "start") || findtext(phase, "save"))
				return "starting up"
		return "being prepared"
	if (peer["state"] == "COLD" || peer["cold"])
		return "waking from a deep sleep"
	return "waking up"

/// Asks a waking peer every two seconds until it answers (TRUE), or until deadline (world.time), its start
/// ends without it, or still_wanted (optional) returns FALSE. notify hears how it is getting on about once a
/// minute, with the time left of eta seconds from now. Sleeps.
/datum/region_directory/proc/await_peer(id, deadline, mob/notify = null, eta = 0, datum/callback/still_wanted = null)
	var/started = world.time
	var/asks = 0
	var/said = null
	var/said_at = world.time
	while (world.time < deadline)
		sleep(20)
		if (still_wanted && !still_wanted.Invoke())
			return FALSE
		if (poll_peer(id))
			return TRUE
		// Every half minute the doorman is asked too: a start that failed reads as stopped again, so nobody waits out the deadline.
		if (++asks % 15)
			continue
		var/list/entry = doorman_entry(peers[id], id)
		if (entry && entry["state"] == "stopped")
			record_sleeping(id, entry, world.time)
			return FALSE
		// The player may be away for a moment: they hear the next line once they are back.
		if (!notify || !notify.client)
			continue
		var/left = round(eta - (world.time - started) / 10)
		var/line = "[region_name(id)]: [wait_state(id)]. [left > 90 ? "About [round(left / 60, 1)] minutes left." : left > 0 ? "Less than two minutes left." : "Taking longer than expected; still waiting."]"
		if (line != said || world.time - said_at >= 600)
			said = line
			said_at = world.time
			wake_told(notify, id, "waking", line)
	return FALSE

/// Makes sure region id answers, waking it through the doorman when it can. Returns null once it is up,
/// or why it is not. notify hears how long it takes. Sleeps, for minutes when a stopped world is started.
/datum/region_directory/proc/ready_peer(id, mob/notify = null, datum/callback/still_wanted = null)
	var/list/peer = peers[id]
	if (!peer)
		return "That land is not known here."
	if (peer["state"] == "UP")
		return null
	// The state here may be an old poll that failed: ask again first.
	if (!peer_wakeable(id) && refresh_peer(id))
		return null
	return wake_peer(id, notify, still_wanted)

/// Wakes a peer through the doorman and waits until it answers. Returns null once it is up, or why it is
/// not. notify hears how long it takes. Sleeps, for minutes when a stopped world is started.
/datum/region_directory/proc/wake_peer(id, mob/notify = null, datum/callback/still_wanted = null)
	var/list/asked = ask_wake(id)
	switch (asked["result"])
		if ("up")
			return null
		if ("refused")
			. = asked["reason"]
		if ("ambiguous")
			. = "Nobody answers the call to [region_name(id)] right now. Try again in a while."
	if (!.)
		var/eta = asked["eta"]
		wake_told(notify, id, "waking", wake_notice(id, eta, notify))
		var/started = world.time
		if (await_peer(id, world.time + (eta + 60) * 10, notify, eta, still_wanted))
			wake_told(notify, id, "ready", "[region_name(id)] is ready.", world.time - started)
			return null
		var/list/peer = peers[id]
		. = peer && peer["state"] == "STOPPED" ? "[region_name(id)] could not be made ready. Ask an admin." : "[region_name(id)] did not answer in time. Try again in a while."
	wake_told(notify, id, "failed", .)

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
#undef REGION_POLL_INTERVAL
#undef REGION_REFRESH_FLOOR
