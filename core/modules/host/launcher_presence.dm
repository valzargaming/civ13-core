// Launcher Discord presence: which region and map a launcher's player is on.
//
// The launcher joins with byond://host:port?civ13_presence=<key>, a random
// per-join secret. Every region behind a relay shares one public port, so the
// launcher cannot tell from its connection where travel took the player. The
// key rides along on every link this world sends the player through
// (launcher_presence_link), and the launcher asks any world it can reach with
//   ?civ13_presence=<sha1 of "civ13-presence:" + key>
// The answer names the region and map only: never the key, ckey, character or
// position. A world answers for its own players at once, and delegates unknown
// poll ids to peer_where(poll_id) so multi-region games can answer from recent
// sends and peer presence lists (using double-hashed peer ids so peers never
// learn a poll id).
//
// Game-neutral: games override display_region(), display_map() and
// peer_where(poll_id) on a /datum/launcher_presence subtype and set
// launcher_presence_type before first use. Ported from Civ13's
// code/modules/launcher_presence/launcher_presence.dm.

#define CORE_HAS_LAUNCHER_PRESENCE 1
#define PRESENCE_KEY_MIN_LENGTH 32
#define PRESENCE_KEY_MAX_LENGTH 64
#define PRESENCE_ANSWER_GAP 50 // 5 seconds between answers for one poll id (deciseconds)
#define PRESENCE_SENT_KEEP 3000 // 5 minutes: how long a send here is believed (deciseconds)
#define PRESENCE_PEER_IDS_MAX 400

#ifndef PROC_REF
#define PROC_REF(X) (nameof(.proc/##X))
#endif

#ifndef CORE_LAUNCHER_PRESENCE_EXTERNAL_CLIENT_VAR
/client/var/tmp/presence_key = null // the launcher's presence secret, never logged
#endif

var/global/launcher_presence_type = /datum/launcher_presence
var/global/datum/launcher_presence/launcher_presence_instance = null

/// Returns the launcher presence service, made on first use.
/proc/launcher_presence()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/launcher_presence // checked by DreamChecker; nothing at compile time
#endif
	if (!launcher_presence_instance)
		launcher_presence_instance = new launcher_presence_type
	return launcher_presence_instance

/// Returns the presence key from a join link's topic if it is well formed, otherwise null.
/proc/presence_key_from_topic(topic)
	if (!istext(topic) || !length(topic) || length(topic) > 2048)
		return null
	var/list/params = params2list(topic)
	var/key = params["civ13_presence"]
	if (!istext(key) || length(key) < PRESENCE_KEY_MIN_LENGTH || length(key) > PRESENCE_KEY_MAX_LENGTH)
		return null
	var/static/regex/urlsafe = regex(@"^[A-Za-z0-9_-]+$")
	if (!urlsafe.Find(key))
		return null
	return key

/// Returns what the launcher sends when it asks: never the key itself.
/proc/presence_poll_id(key)
	return sha1("civ13-presence:[key]")

/// Returns what peers see of a poll id: one more hash, so a peer answer never hands one out.
/proc/presence_peer_id(poll_id)
	return sha1("civ13-presence-peer:[poll_id]")

/// Filters a peer's presence list down to well-formed 40-char lowercase hex peer ids.
/proc/launcher_presence_clean_ids(list/ids)
	. = list()
	if (!islist(ids))
		return
	var/static/regex/hex40 = regex(@"^[0-9a-f]{40}$")
	for (var/id in ids)
		if (istext(id) && hex40.Find(id))
			. += id
			if (length(.) >= PRESENCE_PEER_IDS_MAX)
				break

/// Returns url carrying C's launcher presence key when C has one, recording the destination region id.
/proc/launcher_presence_link(client/C, url, id = null)
	if (!C || !C.presence_key)
		return url
	return launcher_presence().carry(C.presence_key, url, id)

/datum/launcher_presence
	// poll id -> client here
	var/tmp/list/clients = list()
	// poll id -> list(region id, world.time) for players this world sent on
	var/tmp/list/sent = list()
	// poll id -> world.time of the next answer
	var/tmp/list/answer_next = list()

// ---------------------------------------------------------------------------
// Game hooks

/// Display name of this region, or null when this world is not part of a region group.
/datum/launcher_presence/proc/display_region()
	return null

/// Display name of the active map, or null to omit it.
/datum/launcher_presence/proc/display_map()
	return istext(world.name) && length(world.name) ? world.name : null

/// Resolves list("region", "map") for a poll id not currently connected here, or null.
/// Multi-region games override this (typically delegating to resolve_peer_where()).
/datum/launcher_presence/proc/peer_where(poll_id)
	return null

// ---------------------------------------------------------------------------

/datum/launcher_presence/proc/attach(client/C, key)
	if (!C || !istext(key) || !length(key))
		return
	detach(C)
	C.presence_key = key
	var/poll_id = presence_poll_id(key)
	if (!clients)
		clients = list()
	clients[poll_id] = C
	if (sent)
		sent -= poll_id

/datum/launcher_presence/proc/detach(client/C)
	if (!C || !C.presence_key)
		return
	var/poll_id = presence_poll_id(C.presence_key)
	if (clients && clients[poll_id] == C)
		clients -= poll_id
	C.presence_key = null

/datum/launcher_presence/proc/carry(key, url, id = null)
	if (!istext(url) || !length(url) || !istext(key) || !length(key))
		return url
	if (id)
		if (!sent)
			sent = list()
		else if (length(sent) > 2000)
			for (var/old_id in sent)
				var/list/old_rec = sent[old_id]
				if (!islist(old_rec) || world.time - old_rec[2] > PRESENCE_SENT_KEEP)
					sent -= old_id
			if (length(sent) > 2000)
				sent.Cut(1, length(sent) - 1000)
		sent[presence_poll_id(key)] = list(id, world.time)
	return "[url][findtext(url, "?") ? "&" : "?"]civ13_presence=[key]"

/// Peer ids of the presence players in this world, for peer status descriptions.
/datum/launcher_presence/proc/peer_ids()
	. = list()
	if (!clients)
		return
	for (var/poll_id in clients)
		var/client/C = clients[poll_id]
		if (!C)
			clients -= poll_id
			continue
		. += presence_peer_id(poll_id)
		if (length(.) >= PRESENCE_PEER_IDS_MAX)
			break

/// Helper for multi-region games: picks the newest of this world's own recent send and any UP peer
/// whose "presence" list contains presence_peer_id(poll_id). Returns list("region", "map") or null.
/datum/launcher_presence/proc/resolve_peer_where(poll_id, self_region, list/peers)
	if (!islist(peers))
		return null
	var/best_id = null
	var/best_time = -1
	var/list/record = sent ? sent[poll_id] : null
	if (islist(record))
		if (world.time - record[2] <= PRESENCE_SENT_KEEP)
			best_id = record[1]
			best_time = record[2]
		else
			sent -= poll_id
	var/peer_id = presence_peer_id(poll_id)
	for (var/id in peers)
		var/list/peer = peers[id]
		if (!islist(peer))
			continue
		var/list/ids = peer["presence"]
		if (peer["state"] != "UP" || !islist(ids) || !(peer_id in ids))
			continue
		var/checked = isnum(peer["checked"]) ? peer["checked"] : 0
		if (checked > best_time)
			best_id = id
			best_time = checked
	if (!best_id || best_id == self_region)
		return null
	var/list/peer = peers[best_id]
	if (!islist(peer))
		return null
	return list("region" = peer["name"], "map" = peer["map"])

/datum/launcher_presence/proc/where(poll_id)
	var/client/C = clients ? clients[poll_id] : null
	if (C)
		return list("region" = display_region(), "map" = display_map())
	return peer_where(poll_id)

/// Formats the JSON-serializable response map for a where() result (or null when not found).
/datum/launcher_presence/proc/build_payload(list/found)
	if (!islist(found))
		return list("v" = 1, "found" = 0)
	var/list/answer = list("v" = 1, "found" = 1)
	if (istext(found["region"]) && length(found["region"]))
		answer["region"] = copytext(found["region"], 1, 65)
	if (istext(found["map"]) && length(found["map"]))
		answer["map"] = copytext(found["map"], 1, 65)
	return answer

/// Handles a civ13_presence Topic request, returning JSON or "" when malformed or rate-limited.
/datum/launcher_presence/proc/handle(list/input, addr = null)
	if (!islist(input))
		return ""
	var/poll_id = input["civ13_presence"]
	var/static/regex/hex40 = regex(@"^[0-9a-f]{40}$")
	if (!istext(poll_id) || !hex40.Find(poll_id))
		return ""
	if (!answer_next)
		answer_next = list()
	var/next = answer_next[poll_id]
	if (isnum(next) && world.time < next && world.time >= next - PRESENCE_ANSWER_GAP)
		return ""
	if (length(answer_next) > 2000)
		answer_next.Cut()
	answer_next[poll_id] = world.time + PRESENCE_ANSWER_GAP
	return json_encode(build_payload(where(poll_id)))

/// Alias for callers that invoke handle_topic(input) directly before world_topic_router().
/datum/launcher_presence/proc/handle_topic(list/input)
	return handle(input)

#ifndef CORE_LAUNCHER_PRESENCE_EXTERNAL_TOPIC
/datum/world_topic/civ13_presence
	keyword = "civ13_presence"
	log = FALSE
	private = TRUE

/datum/world_topic/civ13_presence/Run(list/input, addr)
	return launcher_presence().handle(input, addr)
#endif

#undef PRESENCE_KEY_MIN_LENGTH
#undef PRESENCE_KEY_MAX_LENGTH
#undef PRESENCE_ANSWER_GAP
#undef PRESENCE_SENT_KEEP
#undef PRESENCE_PEER_IDS_MAX
