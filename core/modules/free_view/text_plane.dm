// Overhead text has a plane of its own, turned with the ground. The client draws every turned plane as a hidden picture
// larger than the screen, also an empty one, so a game leaves this plane out of turned_planes() while text_plane_on is
// FALSE. Text that comes in through stand_text() wakes it at once, any other picture at the next look. Whatever else a
// game draws there, such as screen objects, calls text_plane_use().

#define TEXT_PLANE_KEPT 30 // deciseconds the plane stays turned after its last use, so lines of talk don't switch it on and off

/datum/free_view
	var/text_plane_on = FALSE // TRUE while the plane of overhead text is turned with the ground
	var/text_plane_until = 0 // the world.time until which it was asked for

/// Keeps the plane of overhead text turned with the ground for time deciseconds.
/datum/free_view/proc/text_plane_use(time = TEXT_PLANE_KEPT)
	text_plane_until = max(text_plane_until, world.time + time)
	if (!text_plane_on)
		sync_plane_masters()

/// Returns TRUE while something is, or was just now, on the plane of overhead text.
/datum/free_view/proc/text_plane_wanted()
	return length(texts) || world.time < text_plane_until

/// Turns the plane of overhead text on or off as wanted, at the end of a look.
/datum/free_view/proc/text_plane_look()
	if (length(texts))
		text_plane_until = max(text_plane_until, world.time + TEXT_PLANE_KEPT)
	if (text_plane_on != !!text_plane_wanted())
		sync_plane_masters()

#undef TEXT_PLANE_KEPT
