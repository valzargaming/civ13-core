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
//
// Game-neutral: the game decides what an effect does. It subtypes
// /datum/transfer_agent to replay effects and to poll for arrivals, and sets
// transfer_agent_type before start-up.
//
// Ported from Civ13's transfer bridge (code/modules/persistence/transfer_bridge.dm).

#define TRANSFER_CAPTURE_MAX 1024

var/global/transfer_agent_type = /datum/transfer_agent
var/global/datum/transfer_agent/transfer_agent_instance = null

/// Returns this world's transfer agent client, made on first use.
/proc/transfer_agent()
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
	var/reconciling = FALSE
	var/polling = FALSE

// ---------------------------------------------------------------------------
// Game hooks

/// Applies one confirmed effect that the loaded save does not hold yet. Never sleeps.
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

/// Takes the agent's settings: port (1024-65535), token (32+ characters), poll_seconds (1-300), peers.
/// Returns TRUE when transfers are on.
/datum/transfer_agent/proc/configure(list/settings, token_text)
	port = 0
	token = null
	if (!islist(settings) || !isnum(settings["port"]) || settings["port"] < 1024 || settings["port"] > 65535)
		core_hooks().log_core("Transfer agent: the settings need a port from 1024 to 65535; transfers stay off.")
		return FALSE
	if (!istext(token_text) || length(token_text) < 32)
		core_hooks().log_core("Transfer agent: the token is missing or shorter than 32 characters; transfers stay off.")
		return FALSE
	port = settings["port"]
	token = token_text
	if (isnum(settings["poll_seconds"]) && settings["poll_seconds"] >= 1 && settings["poll_seconds"] <= 300)
		poll_interval = round(settings["poll_seconds"] * 10)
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

/// Records an effect with the agent before the world applies it. Returns the agent's result, or null
/// when the effect must not happen now. Never apply the effect when this returns null.
/datum/transfer_agent/proc/begin_effect(path, list/body)
	if (!ready() || core_hooks().save_in_progress() || length(applied) >= TRANSFER_CAPTURE_MAX / 2)
		return null
	var/list/answer = request(path, body)
	if (!answer || !answer["ok"])
		return null
	var/list/result = answer["result"]
	if (!islist(result) || !istext(result["effect_id"]))
		return null
	// A save may have started while the request was in flight; the effect stays tentative and is voided.
	if (core_hooks().save_in_progress())
		return null
	LAZYADD(applied, result["effect_id"])
	return result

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

/// Retries reconciliation until the agent answers.
/datum/transfer_agent/proc/reconcile_loop()
	set waitfor = FALSE
	while (enabled())
		var/result = reconcile_once()
		if (!isnull(result))
			break
		sleep(600)
	reconciling = FALSE

/// One reconciliation request. Returns TRUE when reconciled, FALSE when refused (on hold), null when the agent did not answer. Sleeps.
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
	ledger_base = result["ledger_seq"]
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
		LAZYADD(applied, effect_id)
		.++
		try
			replay_effect(entry)
		catch (var/exception/E)
			core_hooks().alert_staff("Transfer agent: replaying [effect_id] failed: [E].")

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
			poll_tick()
	polling = FALSE

#undef TRANSFER_CAPTURE_MAX
