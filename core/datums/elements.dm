// Elements: one shared datum giving the same behaviour to many targets, for behaviour that keeps
// no per-target state (a component would cost one datum per target).
//
//   thing.AddElement(/datum/element/slippery, 4)
//   thing.RemoveElement(/datum/element/slippery, 4)
//
// An element registers for its targets' signals in Attach() and lets go in Detach(). A bespoke
// element keeps one instance per set of arguments (the arguments are part of its key); a plain
// one has a single instance and ignores later arguments. A target that is destroyed is detached.
// Modelled on tg's elements; the registry is made on first use.

/datum/element
	// One instance per set of arguments instead of one per type.
	var/bespoke = FALSE

/// Every element instance, by key, made on first use.
/proc/element_instances()
	var/static/list/instances
	if (!instances)
		instances = list()
	return instances

/// Serializes one argument value deterministically for a bespoke element key.
/proc/element_arg_key(value, depth = 0)
	if (isnull(value))
		return "n"
	if (isnum(value))
		return "d:[num2text(value, 20)]"
	if (istext(value))
		return "s:[json_encode(value)]"
	if (ispath(value))
		return "p:[value]"
	if (istype(value, /datum))
		return "r:[REF(value)]"
	if (islist(value))
		if (depth >= 8)
			return "l:depth"
		var/list/L = value
		var/list/items = list()
		for (var/item in L)
			var/assoc_value = (isnum(item) || isnull(item)) ? null : L[item]
			if (!isnull(assoc_value))
				items += "[element_arg_key(item, depth + 1)]=[element_arg_key(assoc_value, depth + 1)]"
			else
				items += element_arg_key(item, depth + 1)
		return "l:\[[jointext(items, ",")]\]"
	return "o:[value]"

/// The key of an element type with arguments.
/proc/element_key(element_type, list/arguments)
	var/datum/element/E = element_type
	if (!initial(E.bespoke))
		return element_type
	if (!length(arguments))
		return "[element_type]"
	var/list/parts = list("[element_type]")
	for (var/value in arguments)
		parts += element_arg_key(value)
	return jointext(parts, "|")

/// Starts giving target the element's behaviour. Return ELEMENT_INCOMPATIBLE to refuse it.
/datum/element/proc/Attach(datum/target)
	RegisterSignal(target, COMSIG_QDELETED, PROC_REF(on_target_qdeleted), TRUE)
	return 0

/// Stops giving target the element's behaviour.
/datum/element/proc/Detach(datum/target)
	UnregisterSignal(target, COMSIG_QDELETED)

/datum/element/proc/on_target_qdeleted(datum/source, force)
	SIGNAL_HANDLER
	Detach(source)

/// Attaches the element element_type (with the other arguments) to src. Returns the element, or
/// null when it refused src.
/datum/proc/AddElement(element_type)
	if (QDELETED(src) || !ispath(element_type, /datum/element))
		return null
	var/list/instances = element_instances()
	var/datum/element/probe = element_type
	var/is_bespoke = initial(probe.bespoke)
	var/list/arguments = args.len > 1 ? args.Copy(2) : null
	var/key = is_bespoke ? element_key(element_type, arguments) : element_type
	var/datum/element/E = instances[key]
	var/created = FALSE
	if (!E)
		E = new element_type
		created = TRUE
	var/attach_result
	if (arguments)
		arguments.Insert(1, src)
		attach_result = E.Attach(arglist(arguments))
	else
		attach_result = E.Attach(src)
	if (attach_result == ELEMENT_INCOMPATIBLE)
		if (created)
			qdel(E)
		return null
	if (created)
		instances[key] = E
	return E

/// Detaches the element element_type (with the same arguments it was added with) from src.
/datum/proc/RemoveElement(element_type)
	if (!ispath(element_type, /datum/element))
		return
	var/datum/element/probe = element_type
	var/list/instances = element_instances()
	var/datum/element/E
	if (!initial(probe.bespoke))
		E = instances[element_type]
	else
		var/list/arguments = args.len > 1 ? args.Copy(2) : null
		E = instances[element_key(element_type, arguments)]
	if (E)
		E.Detach(src)
