// Multi-function displays: optional pop-out windows of pages for whoever works something (a
// vehicle, a machine, their own status), with soft keys round the screen. Each display is a window
// of its own, so it can be dragged onto a second monitor; a player may have `slots` open at once,
// each on its own page.
//
// Any atom offers displays by answering the mfd_* procs below. The frame owns the windows, the
// timed readings, page changes and the pace of orders; the source decides who may watch, what
// each page reads and what an order does, so its own checks, costs and refusals stand.
//
// The window's page is the game's (mfd_frame().page_html(): its look is game UI). It holds
// @@DATA@@ where the frame puts {"REF", "FIRST": reading}, sends ?src=REF;mfd=<order>;p=<page>;v=<value>
// (or close=1), and the frame answers through mfdData(json of reading()) and mfdSay(text).
// Nothing here is saved.
// Ported from Civ13's MFD frame (code/modules/mfd/mfd.dm).

var/global/mfd_frame_type = /datum/mfd_frame
var/global/datum/mfd_frame/mfd_frame_instance = null

/// Returns the display frame, made on first use.
/proc/mfd_frame()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/mfd_frame // checked by DreamChecker; nothing at compile time
#endif
	if (!mfd_frame_instance)
		mfd_frame_instance = new mfd_frame_type
	return mfd_frame_instance

// ---------------------------------------------------------------------------
// What a source answers

/// The pages this object offers user, in the order of the soft keys, or null when it offers none.
/// Page ids are short upper-case words ("DRIVE").
/atom/proc/mfd_pages(mob/user)
	return null

/// Which family of page layouts draws its pages ("train", "hull"): two sources may both have a
/// page called DRIVE that look nothing alike.
/atom/proc/mfd_kind()
	return ""

/// The name shown at the top of this object's displays.
/atom/proc/mfd_title(mob/user)
	return "[name]"

/// TRUE while user may keep a display of it open (where they stand, whether they are awake).
/// Checked before every reading and every order.
/atom/proc/mfd_usable(mob/user)
	return FALSE

/// What page shows now: an associative list the window draws. view keeps the page's own
/// settings (view.setting()).
/atom/proc/mfd_reading(page, mob/user, datum/mfd/view)
	return list()

/// Carries out order with value, pressed on page. Returns a refusal text, or null.
/atom/proc/mfd_order(page, order, value, mob/user, datum/mfd/view)
	return "Nothing answers."

// ---------------------------------------------------------------------------
// The frame

/datum/mfd_frame
	var/window_prefix = "mfd"
	var/slots = 2 // displays one player may have open at once
	var/step = 5 // deciseconds between readings
	var/repeat = 50 // resend a steady reading after this long
	var/order_gap = 2 // deciseconds between orders from one display: a held key repeats no faster
	var/size = "900x640"
	var/tmp/list/open = null // "\ref[mob]#slot" -> /datum/mfd

/// The window page, with @@DATA@@ where the first reading goes. The game's own UI.
/datum/mfd_frame/proc/page_html()
	return "<!DOCTYPE html><html><body><pre id='d'>@@DATA@@</pre></body></html>"

/// TRUE while M can hold a display open at all. The base asks only for a connected player; a game adds
/// its own rule, such as being awake.
/datum/mfd_frame/proc/viewer_ok(mob/M)
	return M && !QDELETED(M) && M.client

/// Shows the window to M.
/datum/mfd_frame/proc/show_window(mob/M, html, window)
	M << browse(html, "window=[window];size=[size]")

/// Shuts M's window.
/datum/mfd_frame/proc/close_window(mob/M, window)
	M << browse(null, "window=[window]")

/// Calls the window's script function fn with text.
/datum/mfd_frame/proc/push(mob/M, window, fn, text)
	M << output(list2params(list(text)), "[window].browser:[fn]")

/// Called once a window opened, for games that hook its closing (on-close verbs).
/datum/mfd_frame/proc/opened(mob/M, datum/mfd/D)
	return

/// M's open display in slot, or null.
/datum/mfd_frame/proc/display_of(mob/M, slot)
	return open ? open["\ref[M]#[slot]"] : null

/// Opens a display of source for M. slot 0 takes the first free one; a page not given is the first
/// one no other display of M already shows. Returns null when it opened, or a refusal text.
/datum/mfd_frame/proc/open_display(mob/M, atom/source, slot = 0, page = null)
	if (!viewer_ok(M) || !source || QDELETED(source))
		return "There is nothing to show."
	if (!source.mfd_usable(M))
		return "You are not where you could read it."
	var/list/P = source.mfd_pages(M)
	if (!islist(P) || !P.len)
		return "It has no display for you."
	if (!slot)
		for (var/i in 1 to slots)
			if (!display_of(M, i))
				slot = i
				break
		if (!slot)
			return "Every display is open already."
	if (slot < 1 || slot > slots)
		return "There is no such display."
	var/datum/mfd/old = display_of(M, slot)
	if (old)
		qdel(old)
	if (!(page in P))
		page = null
		var/list/shown = list()
		for (var/i in 1 to slots)
			var/datum/mfd/other = display_of(M, i)
			if (other && other.source == source)
				shown += other.page
		for (var/p in P)
			if (!(p in shown))
				page = p
				break
		if (!page)
			page = P[1]
	var/datum/mfd/D = new
	SET_WEAK_ON(D, source, source)
	D.page = page
	show_display(M, D, slot)
	return null

/// Shows D, a new display that has its source, to M in slot and starts its readings. A game's own kind of
/// display may use a slot past `slots`, clear of the ordinary ones.
/datum/mfd_frame/proc/show_display(mob/M, datum/mfd/D, slot)
	SET_WEAK_ON(D, viewer, M)
	D.slot = slot
	D.open_key = "\ref[M]#[slot]"
	LAZYSET(open, D.open_key, D)
	var/list/data = list("REF" = "\ref[D]", "FIRST" = D.reading())
	// Names are players' words: no "<" may close the page's script block.
	var/json = replacetext(json_encode(data), "<", "\\u003c")
	show_window(M, replacetext(page_html(), "@@DATA@@", json), D.window())
	opened(M, D)
	D.timer = addtimer(CALLBACK(D, TYPE_PROC_REF(/datum/mfd, tick)), step, TIMER_STOPPABLE)

/// Closes every display M has open of source, or of anything when source is null.
/datum/mfd_frame/proc/close_all(mob/M, atom/source = null)
	for (var/i in 1 to slots)
		var/datum/mfd/D = display_of(M, i)
		if (D && (!source || D.source == source))
			D.close()

// ---------------------------------------------------------------------------
// One display

/datum/mfd
	// A display is never saved. Both let go of a viewer or source that is destroyed.
	var/tmp/mob/viewer = null
	var/tmp/atom/source = null
	// Its entry in the frame's open list, kept because the viewer may be gone before it closes.
	var/tmp/open_key = null
	var/slot = 1
	var/page = null
	// Settings a page keeps while the display is open, such as a range: key -> value.
	var/list/settings = null
	var/tmp/timer = null
	var/tmp/last_order = -100
	var/tmp/last_reading_json = null
	var/tmp/last_reading_sent = 0

/datum/mfd/Destroy()
	if (timer)
		deltimer(timer)
		timer = null
	var/datum/mfd_frame/F = mfd_frame()
	if (open_key && F.open && F.open[open_key] == src)
		LAZYREMOVE(F.open, open_key)
	SET_WEAK(viewer, null)
	SET_WEAK(source, null)
	settings = null
	return ..()

/// This display's window id.
/datum/mfd/proc/window()
	return "[mfd_frame().window_prefix][slot]"

/// The page setting key, or default when it was never set.
/datum/mfd/proc/setting(key, default = null)
	if (settings && !isnull(settings[key]))
		return settings[key]
	return default

/// Keeps value as the page setting key while the display is open.
/datum/mfd/proc/set_setting(key, value)
	LAZYSET(settings, key, value)

/// TRUE while the viewer may keep this display open.
/datum/mfd/proc/usable()
	if (!mfd_frame().viewer_ok(viewer))
		return FALSE
	return source && !QDELETED(source) && source.mfd_usable(viewer)

/// The pages the source offers the viewer now.
/datum/mfd/proc/pages()
	var/list/P = source.mfd_pages(viewer)
	return islist(P) ? P : list()

/// What the window shows now.
/datum/mfd/proc/reading()
	var/datum/mfd_frame/F = mfd_frame()
	var/list/P = pages()
	if (!(page in P))
		page = P.len ? P[1] : null
	var/other = FALSE
	for (var/i in 1 to F.slots)
		if (i != slot && F.display_of(viewer, i))
			other = TRUE
	var/list/R = list(
		"title" = source.mfd_title(viewer),
		"kind" = source.mfd_kind(),
		"slot" = slot,
		"slots" = F.slots,
		"page" = page,
		"pages" = P,
		"other" = other,
	)
	R["d"] = page ? source.mfd_reading(page, viewer, src) : list()
	return R

/// Sends a reading to the window. Only timed identical readings are skipped: the page can still be
/// loading when one goes out, so a steady reading is resent every `repeat`.
/datum/mfd/proc/send(force = TRUE)
	var/datum/mfd_frame/F = mfd_frame()
	var/json = json_encode(reading())
	if (!force && json == last_reading_json && world.time - last_reading_sent < F.repeat)
		return
	last_reading_json = json
	last_reading_sent = world.time
	F.push(viewer, window(), "mfdData", json)

/// Shows a line of text in the window.
/datum/mfd/proc/say(text)
	mfd_frame().push(viewer, window(), "mfdSay", "[text]")

/// Closes the window and ends the display.
/datum/mfd/proc/close()
	if (viewer)
		mfd_frame().close_window(viewer, window())
	qdel(src)

/// Polls for a changed reading, or shuts the display.
/datum/mfd/proc/tick()
	timer = null
	if (!usable())
		close()
		return
	send(FALSE)
	timer = addtimer(CALLBACK(src, PROC_REF(tick)), mfd_frame().step, TIMER_STOPPABLE)

/datum/mfd/Topic(href, list/href_list)
	handle(usr, href_list)

/// Answers one press from the window by M.
/datum/mfd/proc/handle(mob/M, list/href_list)
	var/datum/mfd_frame/F = mfd_frame()
	if (!M || M != viewer || F.display_of(M, slot) != src)
		return
	if (href_list["close"])
		qdel(src)
		return
	var/order = href_list["mfd"]
	if (!order || !usable())
		return
	var/value = href_list["v"]
	if (!isnull(value) && (!istext(value) || length(value) > 60))
		return
	switch (order)
		// Turning pages and opening another display cost nothing and are never held back.
		if ("page")
			if (value in pages())
				page = value
				send()
			return
		if ("other")
			if (slot > F.slots || F.slots < 1)
				say("There is no other display.")
				return
			var/next = slot % F.slots + 1
			var/why = next == slot ? "There is no other display." : F.open_display(M, source, next)
			if (why)
				say(why)
			else
				send()
			return
	// An order pressed on a page that is no longer shown is dropped.
	if (href_list["p"] != page)
		return
	if (world.time < last_order + F.order_gap)
		return
	last_order = world.time
	var/why = source.mfd_order(page, order, value, M, src)
	if (QDELETED(src))
		return
	say(why ? "[why]" : "")
	send()
