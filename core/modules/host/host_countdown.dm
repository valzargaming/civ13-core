// Planned stop countdowns: every planned restart, shutdown or update counts down in chat and can
// be called off by staff until the stop is under way.
//
// kind says what happens at the end:
//   "restart"     the world saves and restarts by itself
//   "shutdown"    the world saves and stays down until it is started again
//   "maintenance" the host stops the world (launcher, bot or host scripts)
//   "update"      the host moves the world to an updated build
//   "reboot"      a plain restart without a save first
//
// The game says how players hear it (say, say_cancelled), what Discord hears (announce) and whether the stop
// must wait for something first (before_stop), by subtyping /datum/host_countdown and setting
// host_countdown_type.
// Ported from Civ13's planned shutdown notices.

var/global/host_countdown_type = /datum/host_countdown
var/global/datum/host_countdown/host_countdown_instance = null

/// Returns the planned stop countdown, made on first use.
/proc/host_countdown()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/host_countdown // checked by DreamChecker; nothing at compile time
#endif
	if (!host_countdown_instance)
		host_countdown_instance = new host_countdown_type
	return host_countdown_instance

/datum/host_countdown
	// Seconds left at which players are reminded.
	var/list/marks = list(1800, 900, 600, 300, 120, 60, 30, 10)
	var/tmp/at = null // world.time the stop happens; null when none is planned
	var/tmp/kind = null
	var/tmp/cancellable = FALSE
	var/tmp/serial = 0 // bumped by every new countdown and by a cancel

/// "1 minute 5 seconds".
/datum/host_countdown/proc/time_text(seconds)
	seconds = max(0, round(seconds))
	var/minutes = round(seconds / 60)
	var/rest = seconds % 60
	if (!minutes)
		return "[rest] second[rest == 1 ? "" : "s"]"
	. = "[minutes] minute[minutes == 1 ? "" : "s"]"
	if (rest)
		. += " [rest] second[rest == 1 ? "" : "s"]"

/datum/host_countdown/proc/noun(kind)
	switch (kind)
		if ("shutdown", "maintenance")
			return "shutdown"
		if ("update")
			return "update"
	return "restart"

/datum/host_countdown/proc/headline(kind)
	switch (kind)
		if ("shutdown")
			return "The server will save the world and shut down"
		if ("maintenance")
			return "The server will save the world and go down for maintenance"
		if ("update")
			return "The server will move to an updated build"
		if ("reboot")
			return "The world will restart"
	return "The server will save the world and restart"

/datum/host_countdown/proc/detail(kind)
	switch (kind)
		if ("shutdown")
			return "Your progress will be kept for when it comes back."
		if ("maintenance")
			return "Your progress will be kept; reconnect when it is back."
		if ("update")
			return "Reconnect in a few minutes to play on the new build."
		if ("reboot")
			return "Reconnect in a minute or two."
	return "Your progress will be kept; reconnect in a few minutes to continue."

/// Tells every player. first is the opening warning; later ones are short reminders.
/datum/host_countdown/proc/say(kind, seconds, first = FALSE)
	if (first)
		world << "<b>Attention - [headline(kind)] in [time_text(seconds)]. [detail(kind)]</b>"
	else
		world << "<b>Attention - Server [noun(kind)] in [time_text(seconds)].</b>"

/// Tells every player that staff called the stop off.
/datum/host_countdown/proc/say_cancelled(kind)
	world << "<b>The planned server [noun(kind)] was called off. Play on.</b>"

/// Tells the outside world (Discord): event is "scheduled" or "cancelled". Must not sleep for long.
/datum/host_countdown/proc/announce(event, kind, seconds, reason)
	core_hooks().log_core("Planned [noun(kind)] ([kind]) [event][event == "scheduled" ? " in [seconds] s" : ""][istext(reason) ? ": [reason]" : ""].")

/// Runs when the time is up, before the stop. Return FALSE if the countdown was called off while
/// waiting (check serial against my_serial). The game may hold the stop here for a while.
/datum/host_countdown/proc/before_stop(kind, my_serial)
	return TRUE

/// Counts down and returns TRUE when the time is up, FALSE when it was called off or replaced by a
/// newer countdown. Sleeps. With nobody online the caller passes 0: the stop goes ahead at once.
/// warn_players FALSE leaves the chat to the caller.
/datum/host_countdown/proc/countdown(kind, seconds, reason = null, warn_players = TRUE, cancellable = TRUE)
	seconds = clamp(round(isnum(seconds) ? seconds : 0), 0, HOST_WARN_MAX_SECONDS)
	var/my_serial = ++serial
	var/end = world.time + seconds * 10
	at = end
	src.kind = kind
	src.cancellable = cancellable
	announce("scheduled", kind, seconds, reason)
	if (warn_players && seconds)
		say(kind, seconds, TRUE)
	for (var/mark in marks + 0)
		if (mark >= seconds)
			continue
		// Wake every second, so a called-off countdown hands back at once.
		while (world.time < end - mark * 10)
			sleep(min(10, end - mark * 10 - world.time))
			if (serial != my_serial)
				return FALSE
		if (warn_players && mark)
			say(kind, mark)
	if (!before_stop(kind, my_serial) || serial != my_serial)
		return FALSE
	src.cancellable = FALSE // the stop is under way now
	return TRUE

/// Calls off the countdown. A stop already under way cannot be. by names who, for Discord.
/datum/host_countdown/proc/cancel(by = null)
	if (isnull(at) || !cancellable)
		return FALSE
	var/old_kind = kind
	clear()
	say_cancelled(old_kind)
	announce("cancelled", old_kind, 0, istext(by) ? "called off by [by]" : null)
	return TRUE

/// Forgets the countdown once a stop failed or was called off; the world keeps running.
/datum/host_countdown/proc/clear()
	serial++
	at = null
	kind = null
	cancellable = FALSE

/// Seconds left, or null when nothing is planned.
/datum/host_countdown/proc/remaining()
	if (isnull(at))
		return null
	return max(0, round((at - world.time) / 10))

/// "4:05" for a status panel, "now" at the end, null when nothing is planned.
/datum/host_countdown/proc/status_text()
	var/left = remaining()
	if (isnull(left))
		return null
	if (!left)
		return "now"
	return "[round(left / 60)]:[left % 60 < 10 ? "0" : ""][left % 60]"
