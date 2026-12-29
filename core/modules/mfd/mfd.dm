// Multi-function displays: optional pop-out windows of pages for whoever works something (a
// vehicle, a machine, an assembly, their own status), with soft keys round the screen. Each
// display is a window of its own, so it can be dragged onto a second monitor; a player may have
// `slots` open at once, each on its own page.
//
// Any /datum (including /atom) offers displays by answering the mfd_* procs below, or by
// returning composable /datum/mfd_page_provider instances from mfd_providers(user). The frame
// owns the windows, the timed readings (via TIMER_LOOP), page changes, client-ready handshake,
// md5 change diffing, revisioned static payloads, and the pace of orders; the source decides who
// may watch, what each page reads and what an order does, so its own checks, costs and refusals
// stand.
//
// The window's page is the game's (mfd_frame().page_html(): its look is game UI). It holds
// @@DATA@@ where the frame puts {"REF", "FIRST": reading}, sends ?src=REF;mfd=<order>;p=<page>;v=<value>
// (or close=1, or mfd=mfd_ready to complete the client-ready handshake, or payload=<json>),
// and the frame answers through mfdData(json of reading()) and mfdSay(text).
// Nothing here is saved.
// Ported from Civ13's MFD frame (code/modules/mfd/mfd.dm).

#define CORE_HAS_MFD 1
#define CORE_HAS_MFD_V2 1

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

/// Escapes JSON text for safe embedding inside an HTML script tag: escapes `<`, U+2028 and U+2029.
/proc/mfd_escape_embedded_json(json)
	if (!istext(json))
		return ""
	var/static/u2028 = null
	var/static/u2029 = null
	if (isnull(u2028))
		u2028 = json_decode("\"\\u2028\"")
		u2029 = json_decode("\"\\u2029\"")
	json = replacetext(json, "<", "\\u003c")
	if (istext(u2028) && length(u2028))
		json = replacetext(json, u2028, "\\u2028")
	if (istext(u2029) && length(u2029))
		json = replacetext(json, u2029, "\\u2029")
	return json

// ---------------------------------------------------------------------------
// Composable page provider protocol

/// Composable MFD page contributor. A /datum source returns providers from mfd_providers(user)
/// so multi-component objects and assemblies automatically compose pages from their parts.
/datum/mfd_page_provider
	var/provider_id = null
	var/priority = 100 // lower sorts earlier in soft-key order
	var/list/pages = null // optional default page ids (e.g. list("STATUS"))

/// TRUE while this provider should contribute pages on source for user.
/datum/mfd_page_provider/proc/provider_usable(datum/source, mob/user)
	return !QDELETED(src)

/// TRUE when every reading/page change contributed by this provider emits COMSIG_MFD_DIRTY on source.
/datum/mfd_page_provider/proc/provider_event_driven(datum/source)
	return FALSE

/// Returns the page ids this provider contributes on source for user.
/datum/mfd_page_provider/proc/provider_pages(datum/source, mob/user)
	return islist(pages) ? pages.Copy() : list()

/// TRUE when this provider owns page on source for user.
/datum/mfd_page_provider/proc/provider_handles(datum/source, page, mob/user)
	if (!page || !provider_usable(source, user))
		return FALSE
	var/list/P = provider_pages(source, user)
	return islist(P) && (page in P)

/// Returns the dynamic reading associative list for page on source.
/datum/mfd_page_provider/proc/provider_reading(datum/source, page, mob/user, datum/mfd/view)
	return list()

/// Optional static revision token (number or text) for page on source, or null when unused.
/datum/mfd_page_provider/proc/provider_static_revision(datum/source, page, mob/user, datum/mfd/view)
	return null

/// Optional static payload for page on source, sent only on open, revision change, or re-sync.
/datum/mfd_page_provider/proc/provider_static(datum/source, page, mob/user, datum/mfd/view)
	return null

/// Handles one string-valued order pressed on page. Returns refusal text, or null on success.
/datum/mfd_page_provider/proc/provider_order(datum/source, page, order, value, mob/user, datum/mfd/view)
	return "Nothing answers."

/// Handles one structured payload order pressed on page. Defaults to provider_order().
/datum/mfd_page_provider/proc/provider_order_payload(datum/source, page, order, list/payload, value, mob/user, datum/mfd/view)
	return provider_order(source, page, order, value, user, view)

// ---------------------------------------------------------------------------
// What a source answers (/datum base, inherited by /atom)

/// Optional composable /datum/mfd_page_provider list contributed by this source for user.
/datum/proc/mfd_providers(mob/user)
	return null

/// Returns active providers from mfd_providers(user) stably sorted by ascending priority.
/datum/proc/mfd_sorted_providers(mob/user)
	var/list/raw = mfd_providers(user)
	if (!islist(raw) || !raw.len)
		return null
	var/list/sorted = list()
	for (var/datum/mfd_page_provider/P in raw)
		if (!istype(P) || QDELETED(P) || !P.provider_usable(src, user))
			continue
		if (P in sorted)
			continue
		var/pos = sorted.len + 1
		for (var/i in 1 to sorted.len)
			var/datum/mfd_page_provider/other = sorted[i]
			if (P.priority < other.priority)
				pos = i
				break
		sorted.Insert(pos, P)
	return sorted.len ? sorted : null

/// Returns the highest-priority provider that handles page for user, or null.
/datum/proc/mfd_provider_for_page(page, mob/user)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/mfd_page_provider // checked by DreamChecker; nothing at compile time
#endif
	if (!page)
		return null
	var/list/providers = mfd_sorted_providers(user)
	if (!providers)
		return null
	for (var/datum/mfd_page_provider/P in providers)
		if (P.provider_handles(src, page, user))
			return P
	return null

/// The pages this datum offers user, in the order of the soft keys, or null when it offers none.
/// Page ids are short upper-case words ("DRIVE"). Aggregates mfd_providers(user) by default.
/datum/proc/mfd_pages(mob/user)
	var/list/providers = mfd_sorted_providers(user)
	if (!providers)
		return null
	var/list/out = list()
	for (var/datum/mfd_page_provider/P in providers)
		var/list/pp = P.provider_pages(src, user)
		if (!islist(pp))
			continue
		for (var/page_id in pp)
			if (istext(page_id) && length(page_id) && !(page_id in out))
				out += page_id
	return out.len ? out : null

/// Which family of page layouts draws its pages ("train", "hull"): two sources may both have a
/// page called DRIVE that look nothing alike.
/datum/proc/mfd_kind()
	return ""

/// The name shown at the top of this datum's displays.
/datum/proc/mfd_title(mob/user)
	return ""

/atom/mfd_title(mob/user)
	return "[name]"

/// TRUE while user may keep a display of it open (where they stand, whether they are awake).
/// Checked before every reading and every order.
/datum/proc/mfd_usable(mob/user)
	return FALSE

/// TRUE when this source pushes COMSIG_MFD_DIRTY on every reading/page mutation and needs no 5 ds polling loop once ready.
/datum/proc/mfd_event_driven()
	return FALSE

/// Signals open event-driven displays on this source to coalesce and push a fresh reading.
/datum/proc/mfd_notify_dirty()
	SEND_SIGNAL(src, COMSIG_MFD_DIRTY)

/// What page shows now: an associative list the window draws. view keeps the page's own
/// settings (view.setting()). Delegates to mfd_providers(user) when present.
/datum/proc/mfd_reading(page, mob/user, datum/mfd/view)
	var/datum/mfd_page_provider/P = mfd_provider_for_page(page, user)
	if (P)
		return P.provider_reading(src, page, user, view)
	return list()

/// Optional revision token (number or text) for page's static payload, or null when unused.
/// When non-null, mfd_static() is embedded on open and resent only when the revision or page changes.
/datum/proc/mfd_static_revision(page, mob/user, datum/mfd/view)
	var/datum/mfd_page_provider/P = mfd_provider_for_page(page, user)
	if (P)
		return P.provider_static_revision(src, page, user, view)
	return null

/// Optional static payload for page (sent only when mfd_static_revision() is non-null and changes).
/datum/proc/mfd_static(page, mob/user, datum/mfd/view)
	var/datum/mfd_page_provider/P = mfd_provider_for_page(page, user)
	if (P)
		return P.provider_static(src, page, user, view)
	return null

/// Optional per-source or per-order cap on string value length, or null to use the frame default.
/datum/proc/mfd_max_value_length(page, order, mob/user)
	return null

/// Carries out order with value, pressed on page. Returns a refusal text, or null.
/datum/proc/mfd_order(page, order, value, mob/user, datum/mfd/view)
	var/datum/mfd_page_provider/P = mfd_provider_for_page(page, user)
	if (P)
		return P.provider_order(src, page, order, value, user, view)
	return "Nothing answers."

/// Carries out order with a structured JSON-decoded payload list (and optional value string).
/// Falls back to provider_order_payload() or mfd_order() when not overridden.
/datum/proc/mfd_order_payload(page, order, list/payload, value, mob/user, datum/mfd/view)
	var/datum/mfd_page_provider/P = mfd_provider_for_page(page, user)
	if (P)
		return P.provider_order_payload(src, page, order, payload, value, user, view)
	return mfd_order(page, order, value, user, view)

// ---------------------------------------------------------------------------
// The frame

/datum/mfd_frame
	var/window_prefix = "mfd"
	var/slots = 2 // displays one player may have open at once
	var/step = 5 // deciseconds between readings
	var/repeat = 50 // resend a steady reading after this long while client_ready is FALSE
	var/order_gap = 2 // deciseconds between orders from one display: a held key repeats no faster
	var/max_value_length = 256 // default safe cap on href_list["v"] length (configurable per frame/source)
	var/max_payload_length = 4096 // default safe cap on structured JSON href_list["payload"] length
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
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/mfd // checked by DreamChecker; nothing at compile time
#endif
	return open ? open["\ref[M]#[slot]"] : null

/// Returns every open display belonging to M across all slots (including extra slots past `slots`).
/datum/mfd_frame/proc/displays_of(mob/M)
	var/list/found = list()
	if (!M || !open)
		return found
	var/prefix = "\ref[M]#"
	var/prefix_len = length(prefix)
	for (var/key in open)
		var/datum/mfd/D = open[key]
		if (!D || QDELETED(D))
			continue
		if (D.viewer == M || copytext(key, 1, prefix_len + 1) == prefix)
			found += D
	return found

/// Opens a display of source (any /datum or /atom) for M. slot 0 takes the first free one; a page
/// not given is the first one no other display of M already shows. Returns null when it opened, or
/// a refusal text.
/datum/mfd_frame/proc/open_display(mob/M, datum/source, slot = 0, page = null)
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
	var/datum/mfd/existing = display_of(M, slot)
	if (existing && existing != D && !QDELETED(existing))
		qdel(existing)
	SET_WEAK_ON(D, viewer, M)
	D.slot = slot
	D.open_key = "\ref[M]#[slot]"
	D.client_ready = FALSE
	D.last_static_key = null
	D.event_driven = !!(D.source && D.source.mfd_event_driven())
	if (D.event_driven)
		D.RegisterSignal(D.source, COMSIG_MFD_DIRTY, TYPE_PROC_REF(/datum/mfd, on_source_dirty))
	LAZYSET(open, D.open_key, D)
	var/list/first = D.reading()
	var/first_json = json_encode(first)
	// Initialize digest from the initial reading so the first timer tick does not duplicate-push.
	D.last_reading_digest = md5(first_json)
	D.last_reading_sent = world.time
	D.attach_static(first, TRUE)
	var/list/data = list("REF" = "\ref[D]", "FIRST" = first)
	// Names are players' words: escape "<", U+2028, and U+2029 inside embedded script JSON.
	var/json = mfd_escape_embedded_json(json_encode(data))
	show_window(M, replacetext(page_html(), "@@DATA@@", json), D.window())
	opened(M, D)
	D.start_timer()

/// Closes every display M has open of source, or of anything when source is null.
/// Covers all open slots for M, including extra slots past `slots`.
/datum/mfd_frame/proc/close_all(mob/M, datum/source = null)
	if (!M || !open)
		return
	for (var/datum/mfd/D in displays_of(M))
		if (!QDELETED(D) && (!source || D.source == source))
			D.close()

// ---------------------------------------------------------------------------
// One display

/datum/mfd
	// A display is never saved. Both let go of a viewer or source that is destroyed.
	var/tmp/mob/viewer = null
	var/tmp/datum/source = null
	// Its entry in the frame's open list, kept because the viewer may be gone before it closes.
	var/tmp/open_key = null
	var/slot = 1
	var/page = null
	// Settings a page keeps while the display is open, such as a range: key -> value.
	var/list/settings = null
	var/tmp/timer = null
	var/tmp/dirty_timer = null
	var/tmp/event_driven = FALSE
	var/tmp/last_order = -100
	var/tmp/last_reading_digest = null
	var/tmp/last_reading_sent = 0
	var/tmp/client_ready = FALSE
	var/tmp/last_static_key = null

/datum/mfd/Destroy()
	if (timer)
		deltimer(timer)
		timer = null
	if (dirty_timer)
		deltimer(dirty_timer)
		dirty_timer = null
	if (source && is_registered(source, COMSIG_MFD_DIRTY))
		UnregisterSignal(source, COMSIG_MFD_DIRTY)
	var/datum/mfd_frame/F = mfd_frame()
	if (open_key && F.open && F.open[open_key] == src)
		LAZYREMOVE(F.open, open_key)
	SET_WEAK(viewer, null)
	SET_WEAK(source, null)
	settings = null
	last_reading_digest = null
	last_static_key = null
	return ..()

/datum/mfd/on_weak_field_cleared(field, datum/old_target)
	if ((field == "source" || field == "viewer") && !QDELETED(src))
		close()

/// Starts (or restarts) this display's TIMER_LOOP polling timer.
/datum/mfd/proc/start_timer()
	if (timer)
		deltimer(timer)
		timer = null
	if (event_driven && client_ready)
		return
	timer = addtimer(CALLBACK(src, PROC_REF(tick)), mfd_frame().step, TIMER_LOOP | TIMER_STOPPABLE)

/// Queues a coalesced next-tick reading push when an event-driven source mutates.
/datum/mfd/proc/on_source_dirty(datum/src_datum)
	SIGNAL_HANDLER
	if (QDELETED(src))
		return
	if (!dirty_timer)
		dirty_timer = addtimer(CALLBACK(src, PROC_REF(flush_dirty)), 0, TIMER_STOPPABLE)

/// Flushes a coalesced dirty signal to the window.
/datum/mfd/proc/flush_dirty()
	dirty_timer = null
	if (QDELETED(src))
		return
	if (!usable())
		close()
		return
	send(FALSE)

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

/// Marks the client window ready so stationary displays stop periodic full-state rebroadcasts.
/// Event-driven displays also retire their polling TIMER_LOOP once the handshake completes.
/// Pass sync = TRUE to immediately push a full reading (including any static payload).
/datum/mfd/proc/mark_ready(sync = FALSE)
	client_ready = TRUE
	if (event_driven && timer)
		deltimer(timer)
		timer = null
	if (sync && usable())
		send(TRUE, TRUE)

/// TRUE while the viewer may keep this display open.
/datum/mfd/proc/usable()
	if (!mfd_frame().viewer_ok(viewer))
		return FALSE
	return source && !QDELETED(source) && source.mfd_usable(viewer)

/// The pages the source offers the viewer now.
/datum/mfd/proc/pages()
	if (!source || QDELETED(source))
		return list()
	var/list/P = source.mfd_pages(viewer)
	return islist(P) ? P : list()

/// What the window shows now (base reading without heavy static payloads).
/datum/mfd/proc/reading()
	if (!source || QDELETED(source))
		return list()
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
	if (page)
		var/srev = source.mfd_static_revision(page, viewer, src)
		if (!isnull(srev))
			R["static_rev"] = srev
	return R

/// Attaches the revisioned static payload to R when required (initial open, revision/page change,
/// pre-ready retry, or forced sync). Returns TRUE when R was augmented with a static payload.
/datum/mfd/proc/attach_static(list/R, force_static = FALSE)
	if (!islist(R) || !page || !source || QDELETED(source))
		return FALSE
	var/srev = R["static_rev"]
	if (isnull(srev))
		last_static_key = null
		return FALSE
	var/skey = "[REF(source)]|[page]|[srev]"
	if (!force_static && skey == last_static_key)
		return FALSE
	var/sdata = source.mfd_static(page, viewer, src)
	last_static_key = skey
	if (!isnull(sdata))
		R["static"] = sdata
		return TRUE
	return FALSE

/// Sends a reading to the window when forced, when its md5 digest changed, or (before client_ready)
/// after `repeat` deciseconds. Once mark_ready() is called, identical readings are never resent.
/// Returns TRUE if a reading was pushed, FALSE when skipped.
/datum/mfd/proc/send(force = TRUE, force_static = FALSE)
	if (dirty_timer)
		deltimer(dirty_timer)
		dirty_timer = null
	var/datum/mfd_frame/F = mfd_frame()
	var/list/R = reading()
	var/base_json = json_encode(R)
	var/digest = md5(base_json)
	var/is_repeat = (!force && digest == last_reading_digest)
	if (is_repeat && (client_ready || world.time - last_reading_sent < F.repeat))
		return FALSE
	last_reading_digest = digest
	last_reading_sent = world.time
	var/json = attach_static(R, force_static || is_repeat) ? json_encode(R) : base_json
	F.push(viewer, window(), "mfdData", json)
	return TRUE

/// Shows a line of text in the window.
/datum/mfd/proc/say(text)
	mfd_frame().push(viewer, window(), "mfdSay", "[text]")

/// Closes the window and ends the display.
/datum/mfd/proc/close()
	if (viewer)
		mfd_frame().close_window(viewer, window())
	qdel(src)

/// Polls for a changed reading, or shuts the display. Invoked repeatedly by TIMER_LOOP.
/datum/mfd/proc/tick()
	if (QDELETED(src))
		return
	if (!usable())
		close()
		return
	send(FALSE)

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
	if (!istext(order) || !length(order) || !usable())
		return
	// Client-ready handshake: never throttled and independent of active page.
	if (order == "mfd_ready")
		mark_ready(href_list["sync"] == "1")
		return
	var/page_arg = istext(href_list["p"]) ? href_list["p"] : null
	var/max_len = source.mfd_max_value_length(page_arg, order, M)
	if (!isnum(max_len) || max_len < 1)
		max_len = F.max_value_length
	var/value = href_list["v"]
	if (!isnull(value) && (!istext(value) || length(value) > max_len))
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
	var/raw_payload = href_list["payload"]
	var/list/payload = null
	var/has_payload = !isnull(raw_payload)
	if (has_payload)
		if (!istext(raw_payload) || length(raw_payload) > F.max_payload_length)
			return
		try
			payload = json_decode(raw_payload)
		catch
			return
		if (!islist(payload))
			return
	last_order = world.time
	var/why = has_payload ? source.mfd_order_payload(page, order, payload, value, M, src) : source.mfd_order(page, order, value, M, src)
	if (QDELETED(src))
		return
	say(why ? "[why]" : "")
	send()
