// Remote lookups: reading a thing that lives in another region of the group, by its persistent id.
//
// A lazy reference (core/datums/lazy_ref.dm) names its target by persistent id. When the target is
// neither live here nor in the unloaded store, it may have travelled to another region. Remote
// lookups find it and read the fields the game allows, without moving it:
//
//   var/list/answer = remote_lookup().read(ref.target_id, list("name", "health"))
//   // list("state" = "loaded", "region" = "north", "fields" = list("name" = "Ada", "health" = 80))
//   remote_lookup().where(ref.target_id) // "north", or null
//
// Finding the region: the last region it was found in (cached), then the game's index
// (core_hooks().locate_remote(id), for example a transfer agent that tracks moves), then the
// region that made the id (the id starts with its world id). Each world remembers where things it
// held went (note_departed(), called by the game's travel code), so a lookup follows them across
// at most REMOTE_LOOKUP_HOPS regions.
//
// Worlds answer each other through the private "remote_lookup" Topic keyword, with the group's
// shared token (configure()). Peer targets come from region_directory().peer_address(), so a
// region with a valid loopback tunnel_address is queried through that tunnel while legacy address
// routing stays unchanged when tunnel_address is absent. A world answers only fields
// core_hooks().remote_field_allowed() allows, and only text, numbers and null. Lookups sleep:
// never call them from a tick that can't.

#define REMOTE_LOOKUP_HOPS 4
#define REMOTE_LOOKUP_TIMEOUT 50
#define REMOTE_LOOKUP_FORWARDS_MAX 4096
#define REMOTE_LOOKUP_FIELDS_MAX 16
#define REMOTE_LOOKUP_FAILURES_MAX 5
#define REMOTE_LOOKUP_LOCKOUT 6000

var/global/remote_lookup_type = /datum/remote_lookup
var/global/datum/remote_lookup/remote_lookup_instance = null

/// This world's remote lookup service, made on first use.
/proc/remote_lookup()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/remote_lookup // checked by DreamChecker; nothing at compile time
#endif
	if (!remote_lookup_instance)
		remote_lookup_instance = new remote_lookup_type
	return remote_lookup_instance

/datum/remote_lookup
	var/token = null
	// Persistent id -> region it left for, oldest first.
	var/list/forwards = null
	// Persistent id -> region it was last found in.
	var/datum/cache_backend/memory/found_in = null
	// Host -> failed token checks and temporary lockout deadlines.
	var/tmp/list/failures = null
	var/tmp/list/locked_until = null

/datum/remote_lookup/New()
	..()
	found_in = new /datum/cache_backend/memory(6000, 1024)

/// Takes the group's shared token (32+ characters). Returns TRUE when lookups are on.
/datum/remote_lookup/proc/configure(token_text)
	token = null
	token_text = trim(token_text)
	if (!istext(token_text) || length(token_text) < 32)
		core_hooks().log_core("Remote lookups: the group token is missing or shorter than 32 characters; lookups stay off.")
		return FALSE
	token = token_text
	return TRUE

/datum/remote_lookup/proc/enabled()
	return token ? TRUE : FALSE

/// This world's region id.
/datum/remote_lookup/proc/local_region()
	var/datum/region_directory/D = region_directory()
	return D.region || core_hooks().world_id()

/// The region that made id, from the world id it starts with.
/datum/remote_lookup/proc/origin_region(id)
	if (!istext(id))
		return null
	var/dash = findtext(id, "-")
	if (dash <= 1)
		return null
	return core_hooks().region_of_world_id(copytext(id, 1, dash))

/// The game's travel code calls this when a thing with persistent id leaves for region.
/datum/remote_lookup/proc/note_departed(id, region)
	if (!istext(id) || !region_id_valid(region))
		return
	if (!forwards)
		forwards = list()
	forwards -= id
	forwards[id] = region
	while (forwards.len > REMOTE_LOOKUP_FORWARDS_MAX)
		forwards.Cut(1, 2)

/// The game's travel code calls this when a thing with persistent id arrives here.
/datum/remote_lookup/proc/note_arrived(id)
	if (forwards)
		forwards -= id
	found_in.remove(id)

/// Forward records for the game's save: list(id = region).
/datum/remote_lookup/proc/save_data()
	return forwards ? forwards.Copy() : list()

/datum/remote_lookup/proc/load_data(list/data)
	forwards = null
	if (!islist(data))
		return
	for (var/id in data)
		note_departed(id, data[id])

/// What this world knows about id: list("state" = loaded|unloaded|moved|gone, "region", "fields").
/datum/remote_lookup/proc/local_answer(id, list/fields)
	var/here = local_region()
	var/atom/movable/A = lazy_ref_live_object(id)
	if (A)
		return list("state" = "loaded", "region" = here, "fields" = read_fields(id, A, fields))
	var/datum/unloaded_store/S = lazy_ref_unloaded_store()
	if (S.has(id))
		return list("state" = "unloaded", "region" = here, "fields" = read_fields(id, null, fields))
	if (forwards && forwards[id])
		return list("state" = "moved", "region" = forwards[id])
	return list("state" = "gone", "region" = here)

/// The allowed fields of id (live as A, or from the unloaded store), as text, numbers or null.
/datum/remote_lookup/proc/read_fields(id, atom/movable/A, list/fields)
	var/list/out = list()
	var/datum/unloaded_store/S = A ? null : lazy_ref_unloaded_store()
	for (var/field in fields)
		if (!core_hooks().remote_field_allowed(field, A))
			continue
		var/value = A ? (A.vars.Find(field) ? A.vars[field] : null) : S.read(id, field)
		out[field] = (istext(value) || isnum(value)) ? value : null
	return out

/// Finds id across the group and reads fields. Returns local_answer()'s shape, or null when a
/// region on the way can't be reached. Sleeps.
/datum/remote_lookup/proc/read(id, list/fields = null)
	if (!istext(id))
		return null
	fields = clean_fields(fields)
	var/here = local_region()
	var/list/answer = local_answer(id, fields)
	if (answer["state"] != "gone" && answer["state"] != "moved")
		return answer
	if (!enabled())
		return answer["state"] == "moved" ? answer : null
	var/list/tried = list(here)
	var/region = answer["state"] == "moved" ? answer["region"] : (found_in.get(id) || core_hooks().locate_remote(id) || origin_region(id))
	for (var/hop in 1 to REMOTE_LOOKUP_HOPS)
		if (!region || (region in tried))
			return answer
		tried += region
		var/list/reply = ask_region(region, id, fields)
		if (!islist(reply) || !istext(reply["state"]))
			return null
		answer = reply
		switch (reply["state"])
			if ("loaded", "unloaded")
				found_in.set_value(id, region)
				return reply
			if ("moved")
				region = reply["region"]
			else
				found_in.remove(id)
				return reply
	return answer

/// The region id is in, or null when it is gone or can't be reached. Sleeps.
/datum/remote_lookup/proc/where(id)
	var/list/answer = read(id)
	if (answer && (answer["state"] == "loaded" || answer["state"] == "unloaded"))
		return answer["region"]
	return null

/datum/remote_lookup/proc/clean_fields(list/fields)
	var/list/out = list()
	for (var/field in fields)
		if (out.len >= REMOTE_LOOKUP_FIELDS_MAX)
			break
		if (field_name_valid(field))
			out |= field
	return out

/datum/remote_lookup/proc/field_name_valid(field)
	if (!istext(field) || !length(field) || length(field) > 64)
		return FALSE
	for (var/i in 1 to length(field))
		var/c = text2ascii(field, i)
		if (!((c >= 97 && c <= 122) || (c >= 65 && c <= 90) || (c >= 48 && c <= 57) || c == 95))
			return FALSE
	return TRUE

/// The target host:port for region: loopback tunnel_address when valid, else directory routing.
/datum/remote_lookup/proc/peer_target(region)
	var/datum/region_directory/D = region_directory()
	var/list/peer = D.peers ? D.peers[region] : null
	if (!peer)
		return null
	return D.peer_address(peer)

/// Asks a peer region about id. Returns its decoded answer, or null. Sleeps.
/datum/remote_lookup/proc/ask_region(region, id, list/fields)
	var/address = peer_target(region)
	if (!istext(address))
		return null
	var/query = "remote_lookup=1&format=json&id=[url_encode(id)]&fields=[url_encode(jointext(fields, ","))]&token=[url_encode(token)]"
	var/text = export(address, query)
	if (!istext(text))
		return null
	var/list/reply = null
	try
		reply = json_decode(text)
	catch
		return null
	return islist(reply) ? reply : null

/// Sends one Topic to address and waits up to REMOTE_LOOKUP_TIMEOUT. Returns the text answer, or null.
/datum/remote_lookup/proc/export(address, query)
	var/datum/region_peer_poll/poll = new
	poll.ask("byond://[address]?[query]")
	var/deadline = world.time + REMOTE_LOOKUP_TIMEOUT
	while (!poll.done && world.time < deadline)
		sleep(1)
	return poll.done && istext(poll.answer) ? poll.answer : null

/// Answers a peer's "remote_lookup" Topic.
/datum/remote_lookup/proc/topic(list/input, addr)
	var/host = istext(addr) ? splittext(addr, ":")[1] : ""
	if (!enabled())
		return list("error" = "Remote lookups are off.")
	LAZYINITLIST(failures)
	LAZYINITLIST(locked_until)
	if (locked_until[host] && world.time < locked_until[host])
		return list("error" = "Locked out.")
	if (!token_matches(input["token"]))
		failures[host] = (failures[host] || 0) + 1
		if (failures[host] >= REMOTE_LOOKUP_FAILURES_MAX)
			locked_until[host] = world.time + REMOTE_LOOKUP_LOCKOUT
			failures -= host
			core_hooks().log_core("Remote lookups: [host] is locked out for ten minutes after [REMOTE_LOOKUP_FAILURES_MAX] bad tokens.")
		if (failures.len > 256)
			failures.Cut(1, 2)
		if (locked_until.len > 256)
			locked_until.Cut(1, 2)
		return list("error" = "Bad token.")
	failures -= host
	locked_until -= host
	var/id = input["id"]
	if (!istext(id) || !length(id) || length(id) > 128)
		return list("error" = "Bad id.")
	var/list/fields = istext(input["fields"]) && length(input["fields"]) ? splittext(input["fields"], ",") : list()
	return local_answer(id, clean_fields(fields))

/// Compares a token without stopping at the first difference.
/datum/remote_lookup/proc/token_matches(given)
	if (!istext(given) || length(given) != length(token))
		return FALSE
	var/diff = 0
	for (var/i in 1 to length(token))
		if (text2ascii(given, i) != text2ascii(token, i))
			diff++
	return diff == 0

/datum/world_topic/remote_lookup
	keyword = "remote_lookup"
	private = TRUE

/datum/world_topic/remote_lookup/Run(list/input, addr)
	input["format"] = "json"
	return remote_lookup().topic(input, addr)

#undef REMOTE_LOOKUP_HOPS
#undef REMOTE_LOOKUP_TIMEOUT
#undef REMOTE_LOOKUP_FORWARDS_MAX
#undef REMOTE_LOOKUP_FIELDS_MAX
#undef REMOTE_LOOKUP_FAILURES_MAX
#undef REMOTE_LOOKUP_LOCKOUT
