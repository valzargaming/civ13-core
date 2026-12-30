// Components: behaviour attached to a datum at run time instead of written into its type.
//
//   var/datum/component/heat/H = thing.AddComponent(/datum/component/heat, 40)
//   thing.GetComponent(/datum/component/heat)
//   qdel(H) // detaches it
//
// A component keeps its parent, registers for the parent's signals in RegisterWithParent() and
// lets go in UnregisterFromParent(). Destroying the parent destroys its components.
//
// Differences from tg, on purpose: components are found by their dupe_key (their own type unless
// set), not by every parent type, so GetComponent never walks the type tree; and AddComponent
// takes the arguments straight, with no wrapper list.

/datum
	// dupe_key -> the component, or a list of them for COMPONENT_DUPE_ALLOWED.
	var/tmp/list/_components = null

/datum/component
	var/tmp/datum/parent = null
	var/dupe_mode = COMPONENT_DUPE_HIGHLANDER
	// The key AddComponent and GetComponent use; the component's own type when null.
	var/dupe_key = null

/// Sets the component up for parent with AddComponent's arguments. Return COMPONENT_INCOMPATIBLE to refuse.
/datum/component/proc/Initialize()
	return 0

/// Registers for the parent's signals. Called once the component is attached.
/datum/component/proc/RegisterWithParent()
	return

/// Unregisters from the parent's signals. Called before the component is detached.
/datum/component/proc/UnregisterFromParent()
	return

/// Called on the component that stays when another of its key is added: with the old one (highlander,
/// original FALSE) or with the new arguments (unique_passargs, original TRUE).
/datum/component/proc/InheritComponent(datum/component/other, original)
	return

/datum/component/Destroy(force = FALSE)
	_detach()
	return ..()

/datum/component/proc/_detach()
	var/datum/P = parent
	if (!P)
		return
	UnregisterFromParent()
	SEND_SIGNAL(P, COMSIG_COMPONENT_REMOVING, src)
	var/key = dupe_key || type
	var/current = P._components ? P._components[key] : null
	if (current == src)
		P._components -= key
	else if (islist(current))
		var/list/found = current
		found -= src
		if (!found.len)
			P._components -= key
	if (P._components && !P._components.len)
		P._components = null
	parent = null

/// The key a component type is filed under.
/proc/component_key(component_type)
	var/datum/component/C = component_type
	return initial(C.dupe_key) || component_type

/// Attaches a new component of component_type, passing the other arguments to its Initialize().
/// Returns the component the parent now has under that key, or null when it refused.
/datum/proc/AddComponent(component_type)
	if (QDELETED(src) || !ispath(component_type, /datum/component))
		return null
	var/datum/component/T = component_type
	var/key = initial(T.dupe_key) || component_type
	var/mode = initial(T.dupe_mode)
	var/datum/component/old = null
	if (_components)
		var/old_current = _components[key]
		if (islist(old_current))
			var/list/old_found = old_current
			old = old_found.len ? old_found[1] : null
		else
			old = old_current
	if (old && mode == COMPONENT_DUPE_UNIQUE)
		return old
	var/list/arguments = args.len > 1 ? args.Copy(2) : null
	if (old && mode == COMPONENT_DUPE_UNIQUE_PASSARGS)
		if (arguments)
			arguments.Insert(1, TRUE)
			arguments.Insert(1, null)
			old.InheritComponent(arglist(arguments))
		else
			old.InheritComponent(null, TRUE)
		return old
	var/datum/component/C = new component_type
	C.parent = src
	var/init_result = arguments ? C.Initialize(arglist(arguments)) : C.Initialize()
	if (init_result == COMPONENT_INCOMPATIBLE)
		C.parent = null
		qdel(C, TRUE)
		return null
	if (old && mode == COMPONENT_DUPE_HIGHLANDER)
		C.InheritComponent(old, FALSE)
		qdel(old)
	LAZYINITLIST(_components)
	if (mode == COMPONENT_DUPE_ALLOWED && _components[key])
		var/current = _components[key]
		if (islist(current))
			var/list/found = current
			found += C
		else
			_components[key] = list(current, C)
	else
		_components[key] = C
	C.RegisterWithParent()
	SEND_SIGNAL(src, COMSIG_COMPONENT_ADDED, C)
	return C

/// The component filed under component_type's key (the first one when several are allowed), or null.
/datum/proc/GetComponent(component_type)
	if (!_components)
		return null
	var/current = _components[component_key(component_type)]
	if (islist(current))
		var/list/found = current
		return found.len ? found[1] : null
	return current

/// Every component filed under component_type's key.
/datum/proc/GetComponents(component_type)
	if (!_components)
		return list()
	var/current = _components[component_key(component_type)]
	if (islist(current))
		var/list/found = current
		return found.Copy()
	return current ? list(current) : list()

/// Destroys every component of src. qdel() calls it.
/datum/proc/_clear_components(force)
	if (!_components)
		return
	for (var/key in _components.Copy())
		var/list/found = list()
		var/current = _components ? _components[key] : null
		if (islist(current))
			var/list/many = current
			found = many.Copy()
		else if (current)
			found += current
		for (var/datum/component/C in found)
			qdel(C, force)
	_components = null
