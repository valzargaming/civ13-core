// Region travel and the gateway: characters moving between the regions of one group.
//
// A character travels as a payload, a list the game packs from the body and
// rebuilds on the other side. The trip goes through the transfer agent
// (transfer_agent.dm), so it is exactly-once across crashes:
//
// 1. depart(): the game packs the body; the agent records the escrow
//    ("/escrow", effect kind "remove"); only then is the body removed and the
//    player sent to the destination region.
// 2. The destination polls the agent ("/status") and imports the trip
//    ("/import", kind "credit"); a refused trip comes back to the source
//    ("/return", kind "return"). The game builds the body, which waits for
//    its player and is handed over at login (claim()).
// 3. A world that reloads an older save replays these effects: a departure
//    removes the body again, an arrival or return builds it again.
//
// The gateway is a small world on the group's public port that hosts no play:
// every player who joins it is sent on to the region their character lives in
// ("/account" claim), or to the start region when they have none.
//
// Game-neutral: the game subtypes /datum/region_travel for pack(), build(),
// remove_traveller() and hand_over(), and sets region_travel_type before start-up.
// Ported from Civ13's region travel and gateway (code/modules/persistence/region_travel.dm,
// region_gateway.dm, region_relay.dm).

#define REGION_TRAVEL_PAYLOAD_MAX 131072
#define REGION_TRAVEL_GATEWAY_RETRY 50
#define REGION_TRAVEL_GATEWAY_WAIT 1200

var/global/region_travel_type = /datum/region_travel
var/global/datum/region_travel/region_travel_instance = null

/// Returns this world's region travel service, made on first use.
/proc/region_travel()
	if (!region_travel_instance)
		region_travel_instance = new region_travel_type
	return region_travel_instance

/datum/region_travel
	// Account (ckey) -> body that arrived and waits for its player.
	var/list/waiting = null
	// Accounts the gateway is sending on now.
	var/list/forwarding = null

// ---------------------------------------------------------------------------
// Game hooks

/// Packs a body for travel. Returns the payload (a list holding at least "owner", the account), or
/// text saying why it cannot travel (something it carries cannot be rebuilt, say).
/datum/region_travel/proc/pack(mob/M)
	return "This world has no way to pack a traveller."

/// Builds a body from a payload, for an arrival (incoming) or a refused trip coming back. Never sleeps.
/// Returns the body, or null when the payload cannot be built here.
/datum/region_travel/proc/build(list/payload, incoming)
	return null

/// Takes a body that left (or whose departure was replayed) out of the world. Never sleeps.
/datum/region_travel/proc/remove_traveller(mob/M)
	qdel(M)

/// Finds the body a replayed departure removes again, or null.
/datum/region_travel/proc/find_traveller(list/payload)
	for (var/mob/M in world)
		if (M.ckey == payload["owner"] && !QDELETED(M))
			return M
	return null

/// Gives a waiting body to its player's client. Returns TRUE when the client now plays it.
/datum/region_travel/proc/hand_over(client/C, mob/M)
	M.key = C.key
	return C.mob == M

/// TRUE when this world has somewhere to build arrivals now (a gate, a join point).
/datum/region_travel/proc/can_receive()
	return TRUE

/// The link that sends client C to region id. Games behind a relay override it.
/datum/region_travel/proc/player_link(client/C, id)
	var/datum/region_directory/D = region_directory()
	var/list/peer = D.peers ? D.peers[id] : null
	if (!peer || !peer["address"])
		return null
	return "byond://[peer["address"]]"

/// Tells a client something about their trip.
/datum/region_travel/proc/tell(client/C, message)
	C << message

// ---------------------------------------------------------------------------
// Departures

/// The payload as the agent carries it, or null when it is not a valid payload.
/datum/region_travel/proc/encode(list/payload)
	if (!islist(payload) || !istext(payload["owner"]) || !length(payload["owner"]))
		return null
	var/text = json_encode(payload)
	return length(text) <= REGION_TRAVEL_PAYLOAD_MAX ? text : null

/datum/region_travel/proc/decode(text)
	if (!istext(text) || length(text) > REGION_TRAVEL_PAYLOAD_MAX)
		return null
	var/list/payload = null
	try
		payload = json_decode(text)
	catch
		return null
	if (!islist(payload) || !istext(payload["owner"]) || !length(payload["owner"]))
		return null
	return payload

/// TRUE when region id can take travellers from here.
/datum/region_travel/proc/peer_open(id)
	var/datum/transfer_agent/A = transfer_agent()
	var/datum/region_directory/D = region_directory()
	return A.ready() && (id in A.peers) && D.peers && D.peers[id] && id != D.region

/// Sends body M to region id. Returns null when it left, or text saying why it did not. Sleeps while
/// the agent records the trip: the game keeps the body still meanwhile (in a gate, say), so what was
/// packed is what leaves.
/datum/region_travel/proc/depart(mob/M, id)
	if (!M || QDELETED(M) || !M.ckey)
		return "Only a player's character can travel."
	if (!peer_open(id))
		return "The way to that land is closed right now."
	var/list/payload = pack(M)
	if (istext(payload))
		return payload
	var/text = encode(payload)
	if (!text || payload["owner"] != M.ckey)
		return "This character cannot be packed for the trip."
	var/client/C = M.client
	var/list/result = transfer_agent().begin_effect("/escrow", list("peer" = id, "payloads" = list(text), "fast" = 1))
	if (!result)
		return "The trip could not be recorded. Nothing left; try again in a minute."
	// The escrow is recorded: the body leaves now, without sleeping.
	remove_traveller(M)
	if (C)
		send_player(C, id)
	return null

/// Sends client C to region id. TRUE when linked.
/datum/region_travel/proc/send_player(client/C, id)
	var/url = C ? player_link(C, id) : null
	if (!url)
		return FALSE
	C << link(url)
	return TRUE

// ---------------------------------------------------------------------------
// Arrivals

/// Asks the agent for trips waiting here and takes the character ones in. Sleeps.
/datum/region_travel/proc/poll()
	var/datum/transfer_agent/A = transfer_agent()
	if (!A.ready() || !can_receive())
		return 0
	var/list/answer = A.request("/status", null)
	var/list/state = answer && answer["ok"] ? answer["result"] : null
	if (!islist(state) || !islist(state["pending_transfers"]) || !islist(state["active"]))
		return 0
	var/list/directions = list()
	for (var/list/row in state["active"])
		if (istext(row["transfer_id"]))
			directions[row["transfer_id"]] = row["direction"]
	var/list/kinds = islist(state["pending_kinds"]) ? state["pending_kinds"] : list()
	. = 0
	for (var/transfer_id in state["pending_transfers"])
		var/list/transfer_kinds = istext(transfer_id) ? kinds[transfer_id] : null
		if (!islist(transfer_kinds) || !("character" in transfer_kinds))
			continue
		var/incoming = directions[transfer_id] == "in"
		var/list/result = A.begin_effect(incoming ? "/import" : "/return", list("transfer_id" = transfer_id, "fast" = 1))
		if (!result)
			continue
		// The effect is recorded: build now, without sleeping.
		. += arrive(result["payloads"], incoming)

/// Builds each payload and leaves the body waiting for its player. Returns how many were built. Never sleeps.
/datum/region_travel/proc/arrive(list/payloads, incoming)
	. = 0
	if (!islist(payloads))
		return
	for (var/text in payloads)
		var/list/payload = decode(text)
		var/mob/M = payload ? build(payload, incoming) : null
		if (!M)
			core_hooks().alert_staff("Region travel: [payload ? payload["owner"] : "an unreadable"] character could not be built here and was dropped.")
			continue
		LAZYSET(waiting, payload["owner"], M)
		.++
		offer(payload["owner"])

/// Hands a waiting body to its player if they are connected.
/datum/region_travel/proc/offer(account)
	for (var/client/C)
		if (C.ckey == account)
			claim(C)
			return

/// Gives client C the body waiting for them. TRUE when they now play it.
/datum/region_travel/proc/claim(client/C)
	if (!C || !waiting)
		return FALSE
	var/mob/M = waiting[C.ckey]
	if (!M || QDELETED(M))
		LAZYREMOVE(waiting, C.ckey)
		return FALSE
	if (!hand_over(C, M))
		return FALSE
	LAZYREMOVE(waiting, C.ckey)
	return TRUE

/// Replays one confirmed effect a reloaded save does not hold yet (from the transfer agent).
/datum/region_travel/proc/replay(list/entry)
	var/kind = entry["kind"]
	if (!islist(entry["payloads"]))
		return
	if (kind == "remove")
		for (var/text in entry["payloads"])
			var/list/payload = decode(text)
			var/mob/M = payload ? find_traveller(payload) : null
			if (M)
				var/client/C = M.client
				remove_traveller(M)
				if (C)
					tell(C, "Your character already left for another land. Join it there.")
	else if (kind == "credit" || kind == "return")
		arrive(entry["payloads"], kind == "credit")

// ---------------------------------------------------------------------------
// Gateway

/// Where the gateway sends account next: list("home" = region id), or list("wait" = what to tell them). Sleeps.
/datum/region_travel/proc/destination(account)
	var/datum/region_directory/D = region_directory()
	var/datum/transfer_agent/A = transfer_agent()
	if (!A.enabled())
		return list("home" = D.start_region)
	var/list/answer = A.request("/account", list("ckey" = account, "op" = "claim"))
	var/list/result = answer && answer["ok"] && islist(answer["result"]) ? answer["result"] : null
	if (!result)
		return list("wait" = "The world directory is not answering yet. Waiting for it...")
	switch (result["verdict"])
		if ("ELSEWHERE")
			var/home = result["home"]
			if (istext(home) && D.peers && D.peers[home] && home != D.region)
				return list("home" = home)
			core_hooks().log_core("Gateway: [account]'s home [home] is not a region of this group.")
			return list("wait" = "Your land is not known here. Ask an admin.")
		if ("PENDING")
			return list("wait" = "Your account is being settled. Waiting for the world directory...")
		if ("TRAVELLING")
			return list("wait" = "Your character is still on its way between lands. You are sent on once it arrives.")
		if ("HOME", "NEW")
			return list("home" = D.start_region)
	return list("wait" = "The world directory gave no answer yet. Waiting...")

/// Sends client C on from the gateway, trying for a while. TRUE when linked.
/datum/region_travel/proc/forward(client/C)
	set waitfor = FALSE
	if (!C || (C.ckey in forwarding))
		return FALSE
	var/account = C.ckey
	LAZYADD(forwarding, account)
	var/deadline = world.time + REGION_TRAVEL_GATEWAY_WAIT
	var/last_said = null
	. = FALSE
	while (C && world.time < deadline)
		var/list/route = destination(account)
		if (!C)
			break
		if (route["home"] && send_player(C, route["home"]))
			. = TRUE
			break
		var/said = route["wait"] || "The way on is not open yet. Waiting..."
		if (said != last_said)
			tell(C, said)
			last_said = said
		sleep(REGION_TRAVEL_GATEWAY_RETRY)
	if (!. && C)
		tell(C, "You could not be sent on yet. Reconnect to try again.")
	LAZYREMOVE(forwarding, account)

#undef REGION_TRAVEL_PAYLOAD_MAX
#undef REGION_TRAVEL_GATEWAY_RETRY
#undef REGION_TRAVEL_GATEWAY_WAIT
