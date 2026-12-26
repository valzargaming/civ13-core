// Signals: a datum tells whoever listens that something happened, without knowing who listens.
//
//   RegisterSignal(target, COMSIG_X, PROC_REF(on_x)) // src listens to target
//   SEND_SIGNAL(target, COMSIG_X, arg1, arg2)       // calls src.on_x(target, arg1, arg2)
//   UnregisterSignal(target, COMSIG_X)
//
// A listener has one handler per target and signal. Results from all handlers are OR'd, so a
// handler can return flags that change what the sender does. Handlers never sleep. One that fails is
// logged, and the sender and the other handlers go on. Both sides
// forget each other when either is destroyed (qdel()).

#define CORE_HAS_SIGNALS 1

/datum
	// Signal -> the listener, or a list of listeners, registered on this datum.
	var/tmp/list/_signal_listeners = null
	// Target -> (signal -> handler proc) this datum registered.
	var/tmp/list/_signal_procs = null

/// Registers src to handle sig (or each signal in a list) sent by target with proctype.
/// A second registration for the same target and signal replaces the first only with override.
/datum/proc/RegisterSignal(datum/target, sig, proctype, override = FALSE)
	if (QDELETED(src) || QDELETED(target) || !proctype)
		return
	var/is_multi = islist(sig)
	if (is_multi && !length(sig))
		return
	LAZYINITLIST(_signal_procs)
	var/list/procs = _signal_procs[target]
	if (!procs)
		procs = list()
		_signal_procs[target] = procs
	LAZYINITLIST(target._signal_listeners)
	var/list/target_listeners = target._signal_listeners
	if (!is_multi)
		if (procs[sig])
			if (!override)
				core_hooks().log_core("[type] registered [sig] on [target.type] twice; pass override to replace the handler.")
				return
			procs[sig] = proctype
			return
		procs[sig] = proctype
		var/current = target_listeners[sig]
		if (!current)
			target_listeners[sig] = src
		else if (islist(current))
			var/list/listeners = current
			listeners += src
		else
			target_listeners[sig] = list(current, src)
		return
	for (var/signal in sig)
		if (procs[signal])
			if (!override)
				core_hooks().log_core("[type] registered [signal] on [target.type] twice; pass override to replace the handler.")
				continue
			procs[signal] = proctype
			continue
		procs[signal] = proctype
		var/current = target_listeners[signal]
		if (!current)
			target_listeners[signal] = src
		else if (islist(current))
			var/list/listeners = current
			listeners += src
		else
			target_listeners[signal] = list(current, src)

/// Stops src handling sig (or each signal in a list) from target.
/datum/proc/UnregisterSignal(datum/target, sig)
	if (!target || !_signal_procs)
		return
	var/list/procs = _signal_procs[target]
	if (!procs)
		return
	var/list/target_listeners = target._signal_listeners
	if (!islist(sig))
		if (!procs[sig])
			return
		procs -= sig
		if (target_listeners)
			var/current = target_listeners[sig]
			if (current == src)
				target_listeners -= sig
			else if (islist(current))
				var/list/listeners = current
				listeners -= src
				if (listeners.len == 1)
					target_listeners[sig] = listeners[1]
				else if (!listeners.len)
					target_listeners -= sig
	else
		for (var/signal in sig)
			if (!procs[signal])
				continue
			procs -= signal
			if (target_listeners)
				var/current = target_listeners[signal]
				if (current == src)
					target_listeners -= signal
				else if (islist(current))
					var/list/listeners = current
					listeners -= src
					if (listeners.len == 1)
						target_listeners[signal] = listeners[1]
					else if (!listeners.len)
						target_listeners -= signal
	if (!procs.len)
		_signal_procs -= target
		if (!_signal_procs.len)
			_signal_procs = null
	if (target_listeners && !target_listeners.len)
		target._signal_listeners = null

/// TRUE when src handles sig from target.
/datum/proc/is_registered(datum/target, sig)
	return _signal_procs && _signal_procs[target] && _signal_procs[target][sig] ? TRUE : FALSE

/// Calls every handler of sigtype with arguments (src first). Use SEND_SIGNAL, which skips this when nobody listens.
/datum/proc/_send_signal(sigtype, list/arguments)
	var/current = _signal_listeners[sigtype]
	. = 0
	if (!islist(current))
		var/datum/listener = current
		if (!listener)
			if (_signal_listeners && (sigtype in _signal_listeners) && isnull(_signal_listeners[sigtype]))
				_signal_listeners -= sigtype
				if (!_signal_listeners.len)
					_signal_listeners = null
			return
		var/list/procs = listener._signal_procs ? listener._signal_procs[src] : null
		var/proctype = procs ? procs[sigtype] : null
		if (!proctype)
			return
		try
			. |= call(listener, proctype)(arglist(arguments))
		catch (var/exception/E)
			core_hooks().caught_error(E, "Signal [sigtype] from [type] to [listener ? listener.type : "deleted"]")
		return
	// A handler may unregister others; work from a copy and skip those that left.
	var/list/raw_listeners = current
	var/list/listeners = raw_listeners.Copy()
	var/saw_deleted = FALSE
	for (var/raw in listeners)
		var/datum/listener = raw
		if (!listener)
			saw_deleted = TRUE
			continue
		var/list/procs = listener._signal_procs ? listener._signal_procs[src] : null
		var/proctype = procs ? procs[sigtype] : null
		if (!proctype)
			continue
		try
			. |= call(listener, proctype)(arglist(arguments))
		catch (var/exception/E)
			core_hooks().caught_error(E, "Signal [sigtype] from [type] to [listener ? listener.type : "deleted"]")
	if (saw_deleted && _signal_listeners && (sigtype in _signal_listeners))
		var/remaining = _signal_listeners[sigtype]
		if (islist(remaining))
			var/list/kept = list()
			for (var/datum/alive in remaining)
				kept += alive
			if (kept.len == 1)
				_signal_listeners[sigtype] = kept[1]
			else if (kept.len > 1)
				_signal_listeners[sigtype] = kept
			else
				_signal_listeners -= sigtype
		else if (isnull(remaining))
			_signal_listeners -= sigtype
		if (!_signal_listeners.len)
			_signal_listeners = null

/// Drops every registration to and from src directly without .Copy() / UnregisterSignal() roundtrips. qdel() calls it.
/datum/proc/_clear_signals()
	var/list/outgoing = _signal_procs
	if (outgoing)
		_signal_procs = null
		for (var/datum/target in outgoing)
			if (!target)
				continue
			var/list/t_listeners = target._signal_listeners
			if (!t_listeners)
				continue
			var/list/procs = outgoing[target]
			if (!procs)
				continue
			for (var/signal in procs)
				var/current = t_listeners[signal]
				if (current == src)
					t_listeners -= signal
				else if (islist(current))
					var/list/listeners = current
					listeners -= src
					if (listeners.len == 1)
						t_listeners[signal] = listeners[1]
					else if (!listeners.len)
						t_listeners -= signal
			if (!t_listeners.len)
				target._signal_listeners = null
	var/list/incoming = _signal_listeners
	if (incoming)
		_signal_listeners = null
		for (var/signal in incoming)
			var/current = incoming[signal]
			if (!islist(current))
				var/datum/listener = current
				if (!listener)
					continue
				var/list/l_procs = listener._signal_procs
				if (!l_procs)
					continue
				var/list/procs = l_procs[src]
				if (!procs)
					continue
				procs -= signal
				if (!procs.len)
					l_procs -= src
					if (!l_procs.len)
						listener._signal_procs = null
			else
				var/list/listeners = current
				for (var/raw in listeners)
					var/datum/listener = raw
					if (!listener)
						continue
					var/list/l_procs = listener._signal_procs
					if (!l_procs)
						continue
					var/list/procs = l_procs[src]
					if (!procs)
						continue
					procs -= signal
					if (!procs.len)
						l_procs -= src
						if (!l_procs.len)
							listener._signal_procs = null
