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
