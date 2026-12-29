// Lazy fields, weak fields, lazy lists and the save guard.
//
// A field that points at something elsewhere in the world (a ladder's other end, a followed mob)
// is declared with LAZY_VAR(type, name). Code reads the field as usual; writes go through
// SET_LAZY(name, value), which also keeps name_ref, the lazy reference that is saved. After a
// load, lazy_ref_note_restored() binds the field again, now or the moment its target arrives.
// Once the target's Destroy() is done, the field is cleared so it can't keep a deleted object alive.
//
// A tmp field for someone busy right now (the user of a progress bar) is set with
// SET_WEAK(name, value): the field is cleared the same way.
//
// A field that still points straight at something elsewhere reaches the saver as a raw pointer.
// The game's saver passes every field holding a movable through lazy_ref_guard(), which saves a
// lazy reference instead and notes the field in lazy_ref_report(); the loader passes the value
// back through lazy_ref_guard_restore(), which binds the field again. tools/refs reads the report
// and fixes the code.

// ---------------------------------------------------------------------------
// Lazy fields

#define CORE_HAS_LAZY_FIELDS 1

#ifndef PROC_REF
#define PROC_REF(X) (nameof(.proc/##X))
#endif

/// Sets the LAZY_VAR field named field to value (a movable, or null) and keeps its saved reference.
/datum/proc/set_lazy_field(field, value)
	var/ref_field = "[field]_ref"
	if (!(field in vars) || !(ref_field in vars))
		CRASH("[type] has no lazy field [field] (declare it with LAZY_VAR)")
	var/datum/lazy_ref/old = vars[ref_field]
	if (istype(old))
		old.unbind()
	var/datum/lazy_ref/R = lazy_ref(value)
	vars[ref_field] = R
	if (R)
		R.bind(src, field)
	else
		vars[field] = value

/// The LAZY_VAR fields of a type (fields whose name_ref sits beside them), cached per type.
/proc/lazy_fields_of(datum/D)
	var/static/list/by_type
	if (!by_type)
		by_type = list()
	var/list/fields = by_type[D.type]
	if (!fields)
		fields = list()
		for (var/name in D.vars)
			if (length(name) > 4 && copytext(name, -4) == "_ref")
				var/field = copytext(name, 1, -4)
				if ((field in D.vars) && !issaved(D.vars[field]))
					fields += field
		by_type[D.type] = fields
	return fields

/// Binds every LAZY_VAR field of a restored datum to its saved reference.
/proc/lazy_fields_restore(datum/D)
	for (var/field in lazy_fields_of(D))
		var/datum/lazy_ref/R = D.vars["[field]_ref"]
		if (istype(R))
			R.bind(D, field)

// A save made before a field became a LAZY_VAR field holds the field itself and no name_ref. The
// loader sets such a field to its saved target, then hands it to lazy_fields_adopt(), which gives
// it a lazy reference, so converting a field never costs an existing save its links.

/// TRUE when an entry that saved these field names holds the LAZY_VAR field of D itself, from before it was one.
/proc/lazy_field_saved_raw(datum/D, field, list/saved_fields)
	return (field in lazy_fields_of(D)) && !("[field]_ref" in saved_fields)

// list(datum, field) rows waiting for the current world load to end.
var/global/list/lazy_fields_to_adopt = null

/// Gives fields the loader set straight to their target a lazy reference. During a world load it waits
/// for the end: until then a target may still be without the persistent id its own entry holds.
/proc/lazy_fields_adopt(datum/D, list/fields)
	for (var/field in fields)
		LAZYADD(lazy_fields_to_adopt, list(list(D, field)))
	if (!core_hooks().load_in_progress())
		lazy_fields_adopt_waiting()

/// Runs when a world load ends (lazy_ref_settle_waiting()).
/proc/lazy_fields_adopt_waiting()
	var/list/rows = lazy_fields_to_adopt
	lazy_fields_to_adopt = null
	for (var/list/row in rows)
		var/datum/D = row[1]
		var/field = row[2]
		if (QDELETED(D) || !D.vars[field])
			continue
		// A link the object set again as it was rebuilt stays; one its New() made is replaced by the saved target.
		var/datum/lazy_ref/R = D.vars["[field]_ref"]
		if (istype(R) && R.names(D.vars[field]))
			continue
		D.set_lazy_field(field, istype(D.vars[field], /atom/movable) ? D.vars[field] : null)

/// Sets a field named at run time (a codec that copies fields by name): through its lazy reference when it has one.
/datum/proc/set_link_field(field, value)
	if (field in lazy_fields_of(src))
		set_lazy_field(field, value)
	else
		vars[field] = value

// ---------------------------------------------------------------------------
// Weak fields

/datum
	// \ref of a weak field's target -> names of src's fields that point at it.
	var/tmp/list/_weak_fields = null

/// Sets the field named field to value and clears it when value is destroyed.
/datum/proc/set_weak_field(field, datum/value)
	// A misspelt field is a runtime error right here. "field in vars" would walk every variable of the owner.
	var/datum/old = vars[field]
	if (istype(old) && old != value)
		_drop_weak_field(old, field)
	vars[field] = value
	if (!istype(value) || QDELETED(value))
		if (QDELETED(value))
			vars[field] = null
		return
	var/key = REF(value)
	LAZYINITLIST(_weak_fields)
	var/list/fields = _weak_fields[key]
	if (!fields)
		fields = list()
		_weak_fields[key] = fields
	// Every time: a target deleted natively leaves its entry behind for the next thing with its \ref.
	RegisterSignal(value, COMSIG_QDELETED, PROC_REF(_weak_target_gone), TRUE)
	fields |= field

/datum/proc/_drop_weak_field(datum/target, field)
	var/key = REF(target)
	var/list/fields = _weak_fields ? _weak_fields[key] : null
	if (!fields)
		return
	fields -= field
	if (!fields.len)
		_weak_fields -= key
		if (!_weak_fields.len)
			_weak_fields = null
		UnregisterSignal(target, COMSIG_QDELETED)

/// Optional hook invoked right after a SET_WEAK field clears because its target was destroyed.
/datum/proc/on_weak_field_cleared(field, datum/old_target)
	return

/datum/proc/_weak_target_gone(datum/source, force)
	SIGNAL_HANDLER
	var/key = REF(source)
	var/list/fields = _weak_fields ? _weak_fields[key] : null
	if (!fields)
		return
	_weak_fields -= key
	if (!_weak_fields.len)
		_weak_fields = null
	for (var/field in fields)
		if (vars[field] == source)
			vars[field] = null
			on_weak_field_cleared(field, source)

// ---------------------------------------------------------------------------
// Clearing a lazy field when its target is destroyed

/datum/lazy_ref/proc/watch_target(atom/movable/A)
	var/datum/owner = bound_owner ? locate(bound_owner.reference) : null
	if (owner && owner.weak_reference == bound_owner && owner == A)
		return
	RegisterSignal(A, COMSIG_QDELETED, PROC_REF(on_target_destroyed), TRUE)

/datum/lazy_ref/proc/on_owner_destroyed(datum/source, force)
	SIGNAL_HANDLER
	if (bound_owner && source.weak_reference == bound_owner && bound_field && source.vars[bound_field] == source)
		source.vars[bound_field] = null
	unbind()

/datum/lazy_ref/proc/on_target_destroyed(datum/source, force)
	SIGNAL_HANDLER
	// Not resolve(): an owner that is being destroyed too (one that points at itself, or a pair
	// that destroy each other) must also let go.
	var/datum/owner = bound_owner ? locate(bound_owner.reference) : null
	if (owner && owner.weak_reference == bound_owner && bound_field && owner.vars[bound_field] == source)
		owner.vars[bound_field] = null

// ---------------------------------------------------------------------------
// Lazy lists

// A list of things elsewhere in the world, saved as lazy references.
/datum/lazy_list
	var/list/refs = null

/datum/lazy_list/proc/add(atom/movable/A)
	if (has(A))
		return FALSE
	var/datum/lazy_ref/R = lazy_ref(A)
	if (!R)
		return FALSE
	LAZYADD(refs, R)
	return TRUE

/datum/lazy_list/proc/remove(atom/movable/A)
	for (var/datum/lazy_ref/R in refs)
		if (R.names(A))
			refs -= R
			return TRUE
	return FALSE

/datum/lazy_list/proc/has(atom/movable/A)
	for (var/datum/lazy_ref/R in refs)
		if (R.names(A))
			return TRUE
	return FALSE

/// The targets loaded now.
/datum/lazy_list/proc/live()
	var/list/out = list()
	for (var/datum/lazy_ref/R in refs)
		var/atom/movable/A = R.resolve()
		if (A)
			out += A
	return out

/// Drops references whose targets are gone for good. Returns how many were dropped.
/datum/lazy_list/proc/prune()
	var/dropped = 0
	for (var/datum/lazy_ref/R in refs?.Copy())
		if (!R.exists())
			refs -= R
			dropped++
	return dropped

/datum/lazy_list/proc/count()
	return length(refs)

// ---------------------------------------------------------------------------
// The save guard

/// TRUE when A is owner or sits inside owner (in its contents, at any depth).
/proc/lazy_ref_carried_by(atom/movable/A, datum/owner)
	if (!istype(owner, /atom))
		return FALSE
	var/atom/at = A
	for (var/depth in 1 to 32)
		if (!at)
			return FALSE
		if (at == owner)
			return TRUE
		at = at.loc
	return FALSE

/// What the saver writes for the owner's field holding value: the value itself, or a lazy reference when
/// value is a movable outside owner. Fields declared with LAZY_VAR never reach here (not saved).
/proc/lazy_ref_guard(datum/owner, field, value)
	if (!istype(value, /atom/movable))
		return value
	var/atom/movable/A = value
	if (QDELETED(A))
		return null
	if (lazy_ref_carried_by(A, owner) || core_hooks().lazy_guard_skip(owner, field, A))
		return value
	lazy_ref_report().note(owner, field, A)
	return lazy_ref(A)

/// What the loader assigns to the owner's field for a saved value: binds a lazy reference the
/// guard wrote, and returns the live target or null.
/proc/lazy_ref_guard_restore(datum/owner, field, value)
	if (!istype(value, /datum/lazy_ref) || copytext(field, -4) == "_ref")
		return value
	var/datum/lazy_ref/R = value
	// The field became a LAZY_VAR field since that save: this is its reference from now on.
	if (lazy_field_saved_raw(owner, field, null))
		owner.vars["[field]_ref"] = R
	R.bind(owner, field)
	return R.resolve()

/// After a load sets an object's fields: binds every field the save guard saved as a lazy reference.
/proc/lazy_ref_guard_restore_fields(datum/D, list/fields)
	for (var/field in fields)
		if (copytext(field, -4) == "_ref")
			continue
		// A try, not (field in D.vars): that walks every var for every field of every object a load restores.
		var/value
		try
			value = D.vars[field]
		catch
			continue
		if (istype(value, /datum/lazy_ref))
			D.vars[field] = lazy_ref_guard_restore(D, field, value)

var/global/datum/lazy_ref_report/lazy_ref_report_instance = null

/// The raw reference report, made on first use.
/proc/lazy_ref_report()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/lazy_ref_report // checked by DreamChecker; nothing at compile time
#endif
	if (!lazy_ref_report_instance)
		lazy_ref_report_instance = new
	return lazy_ref_report_instance

// Fields the save guard fixed: once per owner type and field, with a count. No values or names.
/datum/lazy_ref_report
	var/path = "data/logs/raw_refs.json"
	// "type|field" -> list("type", "field", "target_type", "count")
	var/list/entries = null
	var/dirty = FALSE

/datum/lazy_ref_report/proc/note(datum/owner, field, atom/movable/value)
	var/key = "[owner.type]|[field]"
	LAZYINITLIST(entries)
	var/list/entry = entries[key]
	if (!entry)
		entry = list("type" = "[owner.type]", "field" = "[field]", "target_type" = "[value.type]", "count" = 0)
		entries[key] = entry
		core_hooks().log_core("Lazy references: [owner.type].[field] points straight at [value.type]; saved as a lazy reference. Fix the code with tools/refs/check_refs.py --from-report.")
	entry["count"]++
	dirty = TRUE

/// The report as JSON text.
/datum/lazy_ref_report/proc/json()
	var/list/rows = list()
	for (var/key in entries)
		rows += list(entries[key])
	return json_encode(list("schema" = 1, "fields" = rows))

/// Writes the report to path when it changed. The game calls it after a save.
/datum/lazy_ref_report/proc/flush()
	if (!dirty)
		return FALSE
	if (fexists(path) && !fdel(path))
		return FALSE
	if (!text2file(json(), path))
		return FALSE
	dirty = FALSE
	return TRUE
