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
