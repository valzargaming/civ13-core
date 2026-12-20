// Boot smoke test: the core starts a world and its systems work end to end.
// tools/ci/smoke.py builds it with core.dme and runs it in DreamDaemon.

/world
	maxx = 4
	maxy = 4
	maxz = 1
	turf = /turf

/obj/smoke_item

/datum/smoke_entry
	var/id = null
	var/colour = null

/datum/smoke_entry/New(id, colour)
	..()
	src.id = id
	src.colour = colour

/datum/repository/smoke
	var/loads = 0

/datum/repository/smoke/load(id)
	if (findtext(id, "saved-") == 1)
		loads++
		return new /datum/smoke_entry(id, "saved")
	return null

/datum/unloaded_store/smoke
	var/kept_id = null

/datum/unloaded_store/smoke/has(id)
	return id == kept_id

/datum/transfer_agent/smoke
	var/list/paths = null
	var/list/replayed = null
	var/load_answer = null
	var/next_effect = 0
	var/escrowed = null

/mob/smoke_traveller

/datum/region_travel/smoke/pack(mob/M)
	return list("owner" = M.ckey, "name" = M.name)

/datum/region_travel/smoke/build(list/payload, incoming)
	var/mob/smoke_traveller/M = new(locate(2, 2, 1))
	M.name = payload["name"]
	return M

/datum/transfer_agent/smoke/send(path, payload)
	LAZYADD(paths, path)
	switch (path)
		if ("/load")
			return load_answer
		if ("/move")
			next_effect++
			return json_encode(list("ok" = TRUE, "result" = list("effect_id" = "e[next_effect]")))
		if ("/escrow")
			next_effect++
			escrowed = payload
			return json_encode(list("ok" = TRUE, "result" = list("effect_id" = "e[next_effect]")))
		if ("/status")
			return json_encode(list("ok" = TRUE, "result" = list("pending_transfers" = list("t1", "t2"), "active" = list(list("transfer_id" = "t1", "direction" = "in"), list("transfer_id" = "t2", "direction" = "in")), "pending_kinds" = list("t1" = list("character"), "t2" = list("freight")))))
		if ("/import")
			next_effect++
			return json_encode(list("ok" = TRUE, "result" = list("effect_id" = "e[next_effect]", "payloads" = list(json_encode(list("owner" = "arriver", "name" = "Ada"))))))
		if ("/account")
			return json_encode(list("ok" = TRUE, "result" = list("verdict" = "ELSEWHERE", "home" = "south")))
		if ("/save")
			var/list/body = json_decode(payload)
			return json_encode(list("ok" = TRUE, "result" = list("ledger_seq" = body["ledger_seq"] + length(body["effects"]))))
	return null

/datum/region_travel/smoke

/datum/transfer_agent/smoke/replay_effect(list/entry)
	LAZYADD(replayed, entry["effect_id"])

var/global/smoke_failed = FALSE

/proc/smoke_check(condition, message)
	if (!condition && !smoke_failed)
		smoke_failed = TRUE
		text2file("FAIL: [message]\n", "smoke_result.txt")

/world/Error(exception/e, datum/e_src)
	smoke_check(FALSE, "runtime [e] on [e.file]:[e.line]")

/world/New()
	..()
	spawn(0)
		smoke_run()
		if (!smoke_failed)
			text2file("PASS\n", "smoke_result.txt")
		del(world)

/proc/smoke_run()
	// Lifecycle and weak references.
	var/obj/smoke_item/I = new(locate(1, 1, 1))
	var/datum/weakref/W = WEAKREF(I)
	smoke_check(W.resolve() == I, "a weak reference resolves to its live target")
	qdel(I)
	smoke_check(QDELETED(I), "qdel marks a datum deleted")
	smoke_check(isnull(W.resolve()), "a deleted datum's weak reference stops resolving")
	smoke_check(isnull(I.loc), "qdel takes a movable off the map")

	// Memory backend.
	var/datum/cache_backend/memory/M = new(5)
	M.set_value("a", 1)
	smoke_check(M.get("a") == 1 && M.count() == 1, "a memory backend keeps a value")
	sleep(6)
	smoke_check(!M.has("a") && M.count() == 0, "a memory entry expires after its time to live")
	var/datum/cache_backend/memory/capped = new(0, 2)
	capped.set_value("a", 1)
	capped.set_value("b", 2)
	capped.get("a")
	capped.set_value("c", 3)
	smoke_check(capped.has("a") && !capped.has("b") && capped.has("c"), "a capped memory backend drops the least recently used entry")

	// Repository with a load hook.
	var/datum/repository/smoke/R = repository("smoke", /datum/repository/smoke)
	smoke_check(repository("smoke") == R, "repository() makes one repository per kind")
	var/datum/smoke_entry/red = new("red-1", "red")
	R.add(red)
	// The default backend is weak, so the test holds its own reference.
	var/datum/smoke_entry/blue = new("blue-1", "blue")
	R.add(blue)
	var/list/reds = R.where("colour", "red")
	smoke_check(R.get("red-1") == red && reds.len == 1 && R.count() == 2, "add, get and where find entries")
	var/datum/smoke_entry/saved = R.fetch("saved-1")
	smoke_check(saved && R.loads == 1 && R.fetch("saved-1") == saved && R.loads == 1, "fetch loads a missing entry once and keeps it")
	smoke_check(R.remove("red-1") && !R.has("red-1"), "remove forgets an entry")

	// Lazy references and the atom repository.
	var/datum/repository/atoms/atoms = atom_repository()
	var/obj/smoke_item/target = new(locate(3, 2, 1))
	var/datum/lazy_ref/link = lazy_ref(target)
	smoke_check(link.resolve() == target && link.state() == LAZY_REF_LOADED, "a lazy reference resolves to its live target")
	smoke_check(link.last_x == 3 && link.last_y == 2, "a lazy reference records where its target was seen")
	smoke_check(atoms.get(link.target_id) == target, "the atom repository finds an object a lazy reference named")
	var/datum/unloaded_store/smoke/store = new
	lazy_ref_store = store
	var/id = link.target_id
	store.kept_id = id
	qdel(target)
	smoke_check(link.state() == LAZY_REF_UNLOADED && atoms.exists(id) && isnull(atoms.get(id)), "an object kept by the unloaded store exists but is not held here")
	store.kept_id = null
	smoke_check(link.state() == LAZY_REF_GONE && !atoms.exists(id), "an object in neither the world nor the store is gone")
	lazy_ref_store = null

	// Region directory.
	var/datum/region_directory/D = new
	smoke_check(region_id_valid("north-1") && !region_id_valid("North") && region_address_valid("example.org:1714") && !region_address_valid("http://x:1") && region_address_port("10.0.0.2:4000") == 4000, "region ids and addresses validate")
	var/list/settings = list("group" = "earth", "region" = "north", "doorman" = "127.0.0.1:9000", "regions" = list(
		list("id" = "north", "name" = "North", "kind" = "SURFACE", "address" = "play.example.org:2000"),
		list("id" = "south", "name" = "South", "kind" = "SURFACE", "address" = "play.example.org:2001"),
		list("id" = "moon", "name" = "Moon", "kind" = "ORBIT", "address" = "far.example.org:3000")))
	smoke_check(D.configure(settings) && D.enabled && D.mainland == "north" && D.start_region == "north" && D.order.len == 2, "a valid group configures")
	smoke_check(D.peer_address(D.peers["south"]) == "127.0.0.1:2001" && D.peer_address(D.peers["moon"]) == "far.example.org:3000", "a peer on this world's host is reached over loopback")
	smoke_check(D.record("south", json_encode(list("group" = "earth", "region" = "south", "players" = 4)), 10) && D.peers["south"]["state"] == "UP" && D.peers["south"]["players"] == 4, "a peer answering as itself reads as up")
	smoke_check(!D.record("moon", list("group" = "other", "region" = "moon"), 10) && D.peers["moon"]["state"] == "MISMATCH", "a world answering for another group is never shown as the region")
	smoke_check(!D.record("moon", "not json", 10) && D.peers["moon"]["state"] == "DOWN", "a garbled answer reads as down")
	smoke_check(D.record_sleeping("moon", list("state" = "asleep", "cold" = TRUE, "startable" = TRUE), 11) && D.peers["moon"]["state"] == "COLD" && D.peers["moon"]["startable"], "the doorman's sleeping states are kept")
	settings["regions"][2]["address"] = "play.example.org:2005"
	settings["regions"] += list(list("id" = "isle", "name" = "Isle", "kind" = "SURFACE", "address" = "play.example.org:2002"))
	smoke_check(D.reload(settings) == "reloaded" && D.peers["south"]["state"] == "UNKNOWN" && D.peers["moon"]["state"] == "COLD" && ("isle" in D.order), "a reload keeps what is known, forgets moved peers and adds new ones")
	smoke_check(D.reload(list("group" = "other", "region" = "north", "regions" = list())) == "refused:another_region", "a reload for another group changes nothing")
	var/datum/region_directory/bad = new
	smoke_check(!bad.configure(list("group" = "earth", "region" = "x", "regions" = list(list("id" = "y", "name" = "Y", "kind" = "SURFACE", "address" = "h:1")))) && !bad.enabled && bad.last_error, "a group without this region is refused")
	region_directory_instance = D
	var/list/topic = json_decode(region_directory_topic(list("peers" = 1)))
	smoke_check(topic["group"] == "earth" && topic["region"] == "north" && topic["peers"]["moon"] == "COLD", "the topic answer describes this world and its peers")

	// Transfer agent client.
	var/token = "0123456789abcdef0123456789abcdef"
	var/datum/transfer_agent/smoke/T = new
	smoke_check(!T.configure(list("port" = 80), token) && !T.enabled(), "a transfer agent on a privileged port stays off")
	smoke_check(!T.configure(list("port" = 5000), "short") && !T.enabled(), "a transfer agent with a short token stays off")
	smoke_check(T.configure(list("port" = 5000, "poll_seconds" = 30, "peers" = list("south", "Bad", "south")), token) && T.enabled() && T.poll_interval == 300 && T.peers.len == 1, "a transfer agent configures and keeps valid peers once")
	smoke_check(!T.ready() && isnull(T.begin_effect("/move", list("who" = "a"))), "no effect is applied before reconciliation")
	var/list/saved_capture = list("generation" = "g1", "effects" = list("e0"), "ledger_seq" = 4)
	smoke_check(transfer_capture_valid(saved_capture) && !transfer_capture_valid(list("generation" = "g1", "effects" = list(), "ledger_seq" = -1)), "save captures validate")
	T.load_answer = json_encode(list("ok" = TRUE, "result" = list("ledger_seq" = 5, "replay" = list(list("effect_id" = "e0"), list("effect_id" = "r1")))))
	T.loaded(saved_capture, "g1")
	smoke_check(T.ready() && T.ledger_base == 5 && T.replayed && T.replayed.len == 2 && ("r1" in T.applied), "reconciliation sets the ledger position and replays confirmed effects")
	var/list/moved = T.begin_effect("/move", list("who" = "a"))
	smoke_check(moved && moved["effect_id"] == "e1" && ("e1" in T.applied), "an effect the agent recorded is listed as applied")
	var/list/cap = T.capture("g2")
	smoke_check(transfer_capture_valid(cap) && cap["ledger_seq"] == 5 && cap["effects"].len == 3, "a capture lists the effects applied since the ledger position")
	smoke_check(T.report_save(cap) && T.ledger_base == 8 && !length(T.applied), "a confirmed save advances the ledger and clears applied effects")
	var/datum/transfer_agent/smoke/refused = new
	refused.configure(list("port" = 5001), token)
	refused.load_answer = json_encode(list("ok" = FALSE, "held" = TRUE, "error" = "ledger mismatch"))
	refused.loaded(null, "g9")
	smoke_check(refused.held() && !refused.ready() && refused.hold_reason == "ledger mismatch" && refused.capture("g10")["generation"] == "g9", "a refused reconciliation puts transfers on hold and saves repeat the loaded capture")
	var/datum/transfer_agent/smoke/off = new
	off.loaded(saved_capture, "g1")
	smoke_check(off.capture("g2")["ledger_seq"] == 4 && !off.paths, "a world without its agent carries the loaded capture and sends nothing")

	// Region travel and the gateway.
	transfer_agent_instance = T
	var/datum/region_travel/smoke/V = new
	var/mob/smoke_traveller/walker = new(locate(1, 2, 1))
	walker.name = "Bea"
	walker.key = "walker"
	smoke_check(istext(V.depart(walker, "moon")) && !QDELETED(walker), "a trip to a region the agent does not serve is refused and the body stays")
	smoke_check(isnull(V.depart(walker, "south")) && QDELETED(walker) && findtext(T.escrowed, "Bea"), "a recorded trip removes the body after the agent holds its payload")
	smoke_check(V.poll() == 1 && V.waiting && V.waiting["arriver"] && V.waiting["arriver"].name == "Ada", "an arriving character is built and waits for its player")
	var/mob/smoke_traveller/ghost = new(locate(3, 3, 1))
	ghost.key = "ghost"
	V.replay(list("kind" = "remove", "payloads" = list(json_encode(list("owner" = "ghost")))))
	smoke_check(QDELETED(ghost), "a replayed departure removes the body again")
	V.replay(list("kind" = "return", "payloads" = list(json_encode(list("owner" = "back", "name" = "Cal")))))
	smoke_check(V.waiting["back"] && V.waiting["back"].name == "Cal", "a replayed return builds the body again")
	smoke_check(V.destination("someone")["home"] == "south" && V.player_link(null, "south") == "byond://play.example.org:2005", "the gateway finds a character's home region and its link")
