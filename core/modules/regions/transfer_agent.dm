// Region transfers: the client for the region's transfer agent.
//
// Things that leave one region and arrive in another (characters, goods,
// vehicles) move through a transfer agent, a small service beside each world
// that keeps a journal (a ledger) of transfer effects. The protocol keeps a
// transfer exactly-once across crashes:
//
// 1. An effect (a removal, a credit, a return) is applied only after the agent
//    records it as tentative: begin_effect().
// 2. Each world save lists the effects applied since the last confirmed save
//    (capture()). Once the save is complete, report_save() tells the agent,
//    which confirms them; a crash before that voids them.
// 3. After a load, reconcile() gives the agent the loaded save's capture. The
//    agent answers with the ledger position and the confirmed effects that the
//    loaded save does not hold yet, which are replayed (replay_effect()).
// 4. Until reconciliation succeeds, no effect may be applied, and saves repeat
//    the loaded capture. A refused reconciliation puts transfers on hold.
// 5. A "fast" effect is confirmed as soon as it is recorded, so an answer that
//    never arrives does not mean that nothing happened. An agent that answers
//    /load with "settles" takes a "request" id with each fast effect and tells
//    /effect/settle what became of it: the recorded effect, or null, after
//    which it refuses that request for good. Until it has told, no other
//    effect is begun.
//
// Game-neutral: the game decides what an effect does. It subtypes
// /datum/transfer_agent to replay effects and to poll for arrivals, and sets
// transfer_agent_type before start-up.
//
// Ported from Civ13's transfer bridge (code/modules/persistence/transfer_bridge.dm).

#define TRANSFER_CAPTURE_MAX 1024
// Deciseconds between reminders to staff that transfers are on hold.
#define TRANSFER_HOLD_REMIND 18000

var/global/transfer_agent_type = /datum/transfer_agent
var/global/datum/transfer_agent/transfer_agent_instance = null

/// Returns this world's transfer agent client, made on first use.
/proc/transfer_agent()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/transfer_agent // checked by DreamChecker; nothing at compile time
#endif
	if (!transfer_agent_instance)
		transfer_agent_instance = new transfer_agent_type
	return transfer_agent_instance

/// TRUE for a save capture the agent can read: generation, effects and ledger_seq, nothing else.
/proc/transfer_capture_valid(list/capture)
	if (!islist(capture) || capture.len != 3 || !("generation" in capture) || !("effects" in capture) || !("ledger_seq" in capture))
		return FALSE
	var/generation = capture["generation"]
	if (!istext(generation) || !length(generation) || length(generation) > 128)
		return FALSE
	var/seq = capture["ledger_seq"]
	if (!isnum(seq) || seq < 0 || seq != round(seq) || seq > 1e12)
		return FALSE
	var/list/effects = capture["effects"]
	if (!islist(effects) || effects.len > TRANSFER_CAPTURE_MAX)
		return FALSE
	for (var/effect in effects)
		if (!istext(effect) || !length(effect) || length(effect) > 96)
			return FALSE
	return TRUE

/datum/transfer_agent
	var/port = 0
	var/token = null
	// Regions this world may send to; the agent still refuses any peer the operator has not enrolled.
	var/list/peers = null
	// Deciseconds between arrival polls.
	var/poll_interval = 300
	// Ledger position the agent last acknowledged; null until the loaded world is reconciled.
	var/ledger_base = null
	// Effect ids applied since ledger_base.
	var/list/applied = null
	// The loaded save's capture, repeated by saves made before reconciliation.
	var/list/loaded_capture = null
	// The loaded save's capture, kept by a world running without its agent.
	var/list/carried_capture = null
	var/hold_reason = null
	// TRUE once the agent says it can settle a request whose answer was lost.
	var/settles = FALSE
	// Ids of fast requests whose outcome is not known yet, or null.
	var/list/unsettled = null
	var/tmp/request_serial = 0
	// world.time before which staff are not reminded of the hold again.
	var/tmp/hold_warned_until = 0
	var/reconciling = FALSE
	var/polling = FALSE
	var/tmp/poll_busy = FALSE

// ---------------------------------------------------------------------------
// Game hooks

/// Applies one confirmed effect that the loaded save does not hold yet: "effect_id", "kind" ("remove",
/// "credit" or "return") and "payloads". Never sleeps.
/// The base replays character trips (region_travel.dm); a game with other cargo extends it.
/datum/transfer_agent/proc/replay_effect(list/entry)
	region_travel().replay(entry)

/// Adds the game's fields to a reconciliation request.
/datum/transfer_agent/proc/reconcile_extra(list/asked)
	return

/// Called once the agent confirmed a save, with its capture and the agent's result.
/datum/transfer_agent/proc/save_confirmed(list/capture, list/result)
	return

/// Called every poll interval while transfers are ready. The base takes in arriving characters
/// (region_travel.dm); a game with other cargo extends it.
/datum/transfer_agent/proc/poll_tick()
	region_travel().poll()

/// Sends one request body to the agent and returns its answer as text, or null. Sleeps.
/datum/transfer_agent/proc/send(path, payload)
	return core_hooks().http_post("http://127.0.0.1:[port][path]", payload, list("Content-Type" = "application/json", "X-Transfer-Token" = token))

// ---------------------------------------------------------------------------
// Settings and state

/// Takes the agent's settings: port (1024-65535), token (32+ characters), poll_seconds (0.2-300), peers.
/// Returns TRUE when transfers are on.
/datum/transfer_agent/proc/configure(list/settings, token_text)
	port = 0
	token = null
	token_text = trim(token_text) // a token file usually ends in a line feed
	if (!islist(settings) || !isnum(settings["port"]) || settings["port"] < 1024 || settings["port"] > 65535)
		core_hooks().log_core("Transfer agent: the settings need a port from 1024 to 65535; transfers stay off.")
		return FALSE
	if (!istext(token_text) || length(token_text) < 32)
		core_hooks().log_core("Transfer agent: the token is missing or shorter than 32 characters; transfers stay off.")
		return FALSE
	port = settings["port"]
	token = token_text
	if (isnum(settings["poll_seconds"]) && settings["poll_seconds"] >= 0.2 && settings["poll_seconds"] <= 300)
		poll_interval = max(2, round(settings["poll_seconds"] * 10))
	peers = list()
	if (islist(settings["peers"]))
		for (var/peer in settings["peers"])
			if (region_id_valid(peer) && !(peer in peers))
				peers += peer
	return TRUE

/datum/transfer_agent/proc/enabled()
	return port && token

/// TRUE when effects may be applied: on, reconciled and not on hold.
/datum/transfer_agent/proc/ready()
	return enabled() && !isnull(ledger_base) && !hold_reason

/// TRUE while the agent refuses transfers until an operator clears it.
/datum/transfer_agent/proc/held()
	return enabled() && hold_reason ? TRUE : FALSE

/datum/transfer_agent/proc/hold(reason)
	hold_reason = reason || "on hold"
	region_directory().arrivals_held = CALLBACK(src, PROC_REF(held_for_peers))
	warn_held()

/// What the region directory asks before it answers a peer: TRUE while nothing can arrive here.
/datum/transfer_agent/proc/held_for_peers()
	warn_held()
	return held()

/// Tells staff once when the hold starts, and again every half hour while it lasts: a held world
/// looks healthy from inside, and nobody can arrive. Every refused request and peer poll comes here.
/datum/transfer_agent/proc/warn_held()
	if (!held() || world.time < hold_warned_until)
		return
	hold_warned_until = world.time + TRANSFER_HOLD_REMIND
	core_hooks().alert_staff("Transfers are paused: the transfer agent is on hold ([hold_reason]). Nothing can arrive or leave until an operator clears it.")

/// One request to the agent. Returns the decoded answer, or null when it cannot be reached. Sleeps.
/datum/transfer_agent/proc/request(path, list/body)
	if (!enabled())
		return null
	// An empty DM list encodes as a JSON array; the agent wants an object.
	var/text = send(path, length(body) ? json_encode(body) : "{}")
	if (!istext(text))
		return null
	var/list/answer = null
	try
		answer = json_decode(text)
	catch
		return null
	if (!islist(answer))
		return null
	if (answer["held"])
		hold(answer["error"])
	return answer

// ---------------------------------------------------------------------------
// Effects and saves

/// Why the agent would refuse a trip to region id now (for example the regions run builds that cannot
/// exchange characters), or null. An older agent that cannot say also gives null. Sleeps.
/datum/transfer_agent/proc/travel_problem(id)
	var/list/answer = request("/travel/build", list("peer" = id))
	var/list/result = answer && answer["ok"] ? answer["result"] : null
	return islist(result) && istext(result["problem"]) ? result["problem"] : null

/// Records an effect with the agent before the world applies it. Returns the agent's result, or null
/// when the effect must not happen now. Never apply the effect when this returns null.
/// "peer" in body names where something leaves for; "fast" asks the agent to confirm the effect at once.
/datum/transfer_agent/proc/begin_effect(path, list/body)
	if (!ready() || core_hooks().save_in_progress() || length(applied) >= TRANSFER_CAPTURE_MAX / 2)
		return null
	// A region whose own agent is on hold refuses everything sent to it, so what leaves here would
	// wait in this region's escrow with nobody to tell.
	if (body && body["peer"] && region_directory().peer_transfers_held(body["peer"]))
		return null
	if (length(unsettled))
		return null
	var/list/asked_under = loaded_capture
	var/ask = null
	if (settles && body && body["fast"])
		ask = md5("[world.realtime]|[world.time]|[++request_serial]|[rand(1, 2147483647)]|[rand(1, 2147483647)]")
		body["request"] = ask
	var/list/answer = request(path, body)
	// Without an answer a fast effect may be recorded and on its way: refusing it blindly would leave the
	// thing in both regions, or in neither.
	if (!answer && ask)
		answer = settle_request(ask)
	if (!answer || !answer["ok"])
		return null
	var/list/result = answer["result"]
	if (!islist(result) || !istext(result["effect_id"]))
		return null
	// A world loaded meanwhile may have been reconciled before this was recorded: the next poll asks.
	if (ask && (asked_under != loaded_capture || !ready() || (result["effect_id"] in applied)))
		unsettled = (unsettled || list()) | ask
		return null
	// A save may have started while the request was in flight. An ordinary effect stays tentative and is
	// voided. A fast one is already confirmed: refusing it here would leave the thing in both regions, so
	// it waits for the save, which does not list it, and is applied after.
	if (core_hooks().save_in_progress())
		if (!body || !body["fast"])
			return null
		while (core_hooks().save_in_progress())
			sleep(10)
	// A world loaded meanwhile gets this effect as a replay. One listed already is never applied twice.
	if (asked_under != loaded_capture || !ready() || (result["effect_id"] in applied))
		return null
	LAZYADD(applied, result["effect_id"])
	return result

/// TRUE while a fast request's outcome is not known: something may have left although begin_effect()
/// returned null.
/datum/transfer_agent/proc/outcome_unknown()
	return length(unsettled) ? TRUE : FALSE

/// Asks what became of a fast request that got no answer, twice at most. Returns an answer holding its
/// effect, or null when it was never recorded or the agent stays silent; the poll asks a silent agent
/// again. Sleeps.
/datum/transfer_agent/proc/settle_request(ask)
	for (var/attempt in 1 to 2)
		var/list/answer = request("/effect/settle", list("request" = ask))
		if (answer && answer["ok"] && islist(answer["result"]))
			// Null: nothing was recorded, and the agent refuses the request if it still arrives.
			return islist(answer["result"]["effect"]) ? list("ok" = TRUE, "result" = answer["result"]["effect"]) : null
		if (settling_unknown(answer))
			return null
		sleep(10)
	unsettled = (unsettled || list()) | ask
	core_hooks().log_core("Transfer agent: a trip's record is unknown because the agent does not answer. Trips wait until it does.")
	return null

/// TRUE when an older agent has taken this one's place and cannot settle anything.
/datum/transfer_agent/proc/settling_unknown(list/answer)
	if (!answer || answer["error"] != "unknown path")
		return FALSE
	settles = FALSE
	unsettled = null
	return TRUE

/// Applies effects that were recorded although this world never heard so. Sleeps.
/datum/transfer_agent/proc/settle_lost_effects()
	if (!length(unsettled))
		return
	for (var/ask in unsettled.Copy())
		var/polled_ledger = ledger_base
		var/list/polled_capture = loaded_capture
		var/list/answer = request("/effect/settle", list("request" = ask))
		if (settling_unknown(answer) || !answer || !answer["ok"] || !islist(answer["result"]))
			return
		// A save or a load in the meantime can make this answer old: the next poll asks again.
		if (!ready() || polled_ledger != ledger_base || polled_capture != loaded_capture || core_hooks().save_in_progress() || core_hooks().load_in_progress())
			return
		LAZYREMOVE(unsettled, ask)
		var/list/entry = answer["result"]["effect"]
		if (!islist(entry))
			continue
		core_hooks().log_core("Transfer agent: [entry["effect_id"]] was recorded although its answer was lost; it is applied now.")
		replay(list(entry))

/// The transfer state a world save must hold, for save generation `generation`.
/datum/transfer_agent/proc/capture(generation)
	if (!enabled())
		return carried_capture ? carried_capture.Copy() : null
	if (isnull(ledger_base))
		return loaded_capture ? loaded_capture.Copy() : null
	var/list/effects = applied ? applied.Copy() : list()
	if (effects.len > TRANSFER_CAPTURE_MAX)
		CRASH("Transfer capture exceeded its save limit")
	return list("generation" = generation, "effects" = effects, "ledger_seq" = ledger_base)

/// Tells the agent a save holding capture is complete, so it confirms those effects. Sleeps.
/datum/transfer_agent/proc/report_save(list/capture)
	if (isnull(ledger_base) || !transfer_capture_valid(capture) || capture["ledger_seq"] > ledger_base)
		return FALSE
	var/list/answer = request("/save", capture)
	var/list/result = answer && answer["ok"] ? answer["result"] : null
	if (!islist(result) || !isnum(result["ledger_seq"]))
		return FALSE
	ledger_base = max(ledger_base, result["ledger_seq"])
	if (applied)
		applied -= capture["effects"]
	save_confirmed(capture, result)
	return TRUE

// ---------------------------------------------------------------------------
// Loads

/// Called once a world load finished, with the loaded save's capture (or null) and generation.
/// Starts reconciliation; no effect can be applied until it succeeds.
/datum/transfer_agent/proc/loaded(list/capture, generation)
	if (!enabled())
		carried_capture = transfer_capture_valid(capture) ? capture.Copy() : null
		return
	ledger_base = null
	applied = null
	if (!transfer_capture_valid(capture))
		capture = list("generation" = istext(generation) && length(generation) ? generation : "unsaved", "effects" = list(), "ledger_seq" = 0)
	loaded_capture = capture
	if (!reconciling)
		reconciling = TRUE
		reconcile_loop()

/// Retries reconciliation until the agent answers. A save loaded meanwhile is asked about at once.
/datum/transfer_agent/proc/reconcile_loop()
	set waitfor = FALSE
	while (enabled())
		var/list/capture = loaded_capture
		var/done = null
		try
			done = reconcile_once()
		catch (var/exception/E)
			core_hooks().caught_error(E, "Transfer agent reconcile")
		if (!isnull(done))
			break
		if (capture == loaded_capture)
			sleep(600)
	reconciling = FALSE

/// One reconciliation request. Returns TRUE when reconciled, FALSE when refused (on hold), null when the
/// agent did not answer or another save was loaded meanwhile. Sleeps.
/datum/transfer_agent/proc/reconcile_once()
	var/list/capture = loaded_capture
	var/list/asked = capture.Copy()
	reconcile_extra(asked)
	var/list/answer = request("/load", asked)
	if (capture != loaded_capture || !answer)
		return null
	var/list/result = answer["ok"] ? answer["result"] : null
	if (!islist(result) || !isnum(result["ledger_seq"]))
		hold(answer["error"] || "reconcile refused")
		return FALSE
	// A save running now must not list replayed effects it did not capture.
	while (core_hooks().save_in_progress() || core_hooks().load_in_progress())
		sleep(10)
	if (capture != loaded_capture)
		return null
	ledger_base = result["ledger_seq"]
	settles = result["settles"] ? TRUE : FALSE
	replay(result["replay"])
	start_polling()
	return TRUE

/// Applies journaled effects the loaded save does not hold, in order, listing each before its change.
/datum/transfer_agent/proc/replay(list/entries)
	if (!islist(entries))
		return 0
	. = 0
	for (var/list/entry in entries)
		var/effect_id = entry["effect_id"]
		if (!istext(effect_id) || (effect_id in applied))
			continue
		// Listing an effect this world cannot apply would confirm it with the next save and lose it.
		if (!(entry["kind"] in list("remove", "credit", "return")) || !islist(entry["payloads"]))
			core_hooks().log_core("Transfer agent: [effect_id] is not an effect this world can replay; it was left with the agent.")
			continue
		LAZYADD(applied, effect_id)
		.++
		try
			replay_effect(entry)
		catch (var/exception/E)
			core_hooks().alert_staff("Transfer agent: replaying [effect_id] failed: [E].")
	if (.)
		core_hooks().log_core("Transfer agent: replayed [.] effect\s the loaded save did not hold yet.")

/datum/transfer_agent/proc/start_polling()
	if (polling)
		return
	polling = TRUE
	poll_loop()

/datum/transfer_agent/proc/poll_loop()
	set waitfor = FALSE
	while (enabled())
		sleep(poll_interval)
		if (ready() && !core_hooks().save_in_progress())
			if (poll_busy)
				continue
			poll_busy = TRUE
			try
				settle_lost_effects()
				poll_tick()
			catch (var/exception/E)
				poll_busy = FALSE
				core_hooks().caught_error(E, "Transfer agent poll")
				continue
			poll_busy = FALSE
	polling = FALSE

/// Runs one arrival poll immediately if ready and not already polling. Sleeps.
/datum/transfer_agent/proc/poll_now()
	if (!ready() || core_hooks().save_in_progress() || poll_busy)
		return FALSE
	poll_busy = TRUE
	try
		settle_lost_effects()
		poll_tick()
	catch (var/exception/E)
		poll_busy = FALSE
		core_hooks().caught_error(E, "Transfer agent poll")
		return FALSE
	poll_busy = FALSE
	return TRUE

#undef TRANSFER_CAPTURE_MAX
#undef TRANSFER_HOLD_REMIND
