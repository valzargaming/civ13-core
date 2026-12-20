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

/// The key of an element type with arguments.
/proc/element_key(element_type, list/arguments)
	var/datum/element/E = element_type
	if (!initial(E.bespoke) || !length(arguments))
		return "[element_type]"
	var/list/parts = list("[element_type]")
	for (var/value in arguments)
		parts += istype(value, /datum) ? REF(value) : "[value]"
	return jointext(parts, "|")

/// Starts giving target the element's behaviour. Return ELEMENT_INCOMPATIBLE to refuse it.
/datum/element/proc/Attach(datum/target)
	RegisterSignal(target, COMSIG_QDELETING, PROC_REF(on_target_qdeleting), TRUE)
	return 0

/// Stops giving target the element's behaviour.
/datum/element/proc/Detach(datum/target)
	UnregisterSignal(target, COMSIG_QDELETING)

/datum/element/proc/on_target_qdeleting(datum/source, force)
	SIGNAL_HANDLER
	Detach(source)

/// Attaches the element element_type (with the other arguments) to src. Returns the element, or
/// null when it refused src.
/datum/proc/AddElement(element_type)
	if (QDELETED(src) || !ispath(element_type, /datum/element))
		return null
	var/list/arguments = args.Copy(2)
	var/list/instances = element_instances()
	var/key = element_key(element_type, arguments)
	var/datum/element/E = instances[key]
	if (!E)
		E = new element_type
		instances[key] = E
	if (E.Attach(arglist(list(src) + arguments)) == ELEMENT_INCOMPATIBLE)
		return null
	return E

/// Detaches the element element_type (with the same arguments it was added with) from src.
/datum/proc/RemoveElement(element_type)
	var/list/arguments = args.Copy(2)
	var/datum/element/E = element_instances()[element_key(element_type, arguments)]
	if (E)
		E.Detach(src)
