// Callbacks: a proc to call later, with arguments fixed now.
//
//   var/datum/callback/C = CALLBACK(src, PROC_REF(open), TRUE)
//   C.Invoke()            // calls src.open(TRUE)
//   C.Invoke("extra")     // calls src.open(TRUE, "extra")
//   CALLBACK(GLOBAL_PROC, GLOBAL_PROC_REF(announce), "hello")
//
// A callback whose object was destroyed does nothing and returns null.

/datum/callback
	var/datum/object = GLOBAL_PROC
	var/delegate = null
	var/list/arguments = null

/datum/callback/New(thing, proc_to_call, ...)
	if (thing)
		object = thing
	delegate = proc_to_call
	if (length(args) > 2)
		arguments = args.Copy(3)

/// TRUE while the callback can still be called.
/datum/callback/proc/valid()
	return delegate && (object == GLOBAL_PROC || !QDELETED(object))

/// Calls the proc and returns its result; call-time arguments follow the stored ones.
/datum/callback/proc/Invoke(...)
	if (!valid())
		return null
	var/list/calling = arguments
	if (length(args))
		calling = length(arguments) ? arguments + args : args
	if (object == GLOBAL_PROC)
		return call(delegate)(arglist(calling))
	return call(object, delegate)(arglist(calling))

/// Like Invoke(), but returns at the proc's first sleep instead of waiting for it.
/datum/callback/proc/InvokeAsync(...)
	set waitfor = FALSE
	return Invoke(arglist(args))
