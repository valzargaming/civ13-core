// Trade between two people, both sides shown before both agree (/datum/trade_table).
//
// trade_ask(M, other) asks other for a trade; when other asks back, or answers the line in the chat, a table opens for both.
// Each lays out things they carry, which stay on them until both have agreed to the same two offers: every change takes
// both agreements back. The browser page shows the table itself (public/trade.js), everybody else gets a small window.
// The game says who can trade, what they can lay out and how a thing leaves and reaches a person: the trade_* hooks in
// core/datums/hooks.dm. Nothing here is saved.

#define CORE_HAS_TRADE 1

#define TRADE_ASK_STANDS 600 // how long an ask can be answered
#define TRADE_LOOK_AGAIN 20 // after a change nobody can agree at once, so an offer can't be swapped under a click
#define TRADE_MOST 12 // things one side can lay out

var/global/datum/trade_desk/trade_desk_instance = null

/// All trades that go on, and who has asked whom.
/proc/trade_desk()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/trade_desk
#endif
	if (!trade_desk_instance)
		trade_desk_instance = new
	return trade_desk_instance

/datum/trade_desk
	/// Every /datum/trade_table that is open.
	var/tmp/list/tables = list()
	/// "asker ref to asked ref" -> world.time until when the ask stands.
	var/tmp/list/asks = list()

/// The table M sits at, or null.
/datum/trade_desk/proc/table_of(mob/M)
	for (var/datum/trade_table/table as anything in tables)
		if (M in table.people)
			return table
	return null

/// M asks other for a trade, or takes up what other asked. Returns the table when one opened.
/datum/trade_desk/proc/ask(mob/M, mob/other)
	var/datum/core_hooks/hooks = core_hooks()
	if (!M || !other || M == other)
		return null
	var/datum/trade_table/table = table_of(M)
	if (table)
		if (other in table.people)
			table.show(M)
			return table
		hooks.tell(M, "<span class='warning'>You are trading with somebody already.</span>")
		return null
	var/why = hooks.trade_refusal(M, other)
	if (!why && table_of(other))
		why = "[other] is trading with somebody else."
	if (why)
		hooks.tell(M, "<span class='warning'>[why]</span>")
		return null
	for (var/key in asks.Copy())
		if (asks[key] < world.time)
			asks -= key
	var/theirs = "\ref[other] to \ref[M]"
	if (asks[theirs])
		asks -= theirs
		asks -= "\ref[M] to \ref[other]"
		return new /datum/trade_table(M, other)
	if (asks["\ref[M] to \ref[other]"])
		hooks.tell(M, "<span class='notice'>You have asked [other] already. They can answer for a minute.</span>")
		return null
	asks["\ref[M] to \ref[other]"] = world.time + TRADE_ASK_STANDS
	hooks.tell(M, "<span class='notice'>You ask [other] to trade.</span>")
	hooks.tell(other, "<span class='notice'>[M] would like to trade with you. <a href='byond://?src=\ref[src];trade=\ref[M]'>Trade with [M]</a></span>")
	return null

/datum/trade_desk/Topic(href, href_list)
	var/mob/M = usr
	if (!M)
		return
	if (href_list["trade"])
		var/mob/other = locate(href_list["trade"])
		if (istype(other) && asks["\ref[other] to \ref[M]"] >= world.time)
			ask(M, other)
		else
			core_hooks().tell(M, "<span class='warning'>That offer to trade is over.</span>")
		return
	var/datum/trade_table/table = table_of(M)
	if (table && href_list["act"])
		table.act(M, href_list["act"], href_list["item"] ? locate(href_list["item"]) : null, text2num(href_list["rev"]))

/// One trade between two people.
/datum/trade_table
#ifdef CORE_HAS_DISCORD_ACTIVITY
	parent_type = /datum/page_table
#endif
	/// The two people.
	var/tmp/list/people = list()
	/// Person -> list of the things they laid out. The things stay on the person.
	var/tmp/list/offers = list()
	/// Those who agreed to the offers as they are.
	var/tmp/list/agreed = list()
	/// Grows with every change, so that somebody agrees only to what they saw.
	var/tmp/revision = 1
	/// world.time from which the trade can be agreed to after a change.
	var/tmp/settled = 0
	var/tmp/over = FALSE
	/// Person -> what their offer was made up of when it last changed, down to what lies inside.
	var/tmp/list/marks = list()
	/// Those who have it in a window.
	var/tmp/list/windows = list()

/datum/trade_table/New(mob/A, mob/B)
	..()
	people = list(A, B)
	offers[A] = list()
	offers[B] = list()
	trade_desk().tables += src
	for (var/mob/M as anything in people)
		core_hooks().tell(M, "<span class='notice'>You trade with [other(M)]. Nothing changes hands until you both agree.</span>")
		show(M)
	watch()

/datum/trade_table/Destroy(force)
	over = TRUE
	trade_desk().tables -= src
	people = null
	offers = null
	agreed = null
	return ..()

/datum/trade_table/proc/other(mob/M)
	return people[1] == M ? people[2] : people[1]

/// Looks after the trade while it goes on.
/datum/trade_table/proc/watch()
	set waitfor = FALSE
	while (!over)
		sleep(5)
		if (over || !check())
			return
#ifdef CORE_HAS_DISCORD_ACTIVITY
		for (var/mob/M as anything in people) // somebody may have opened the page anew, or gone over to it
			var/datum/discord_watch/W = page_of(M)
			if (W ? W.table != src : !(M in windows))
				show(M)
#endif

/// Ends the trade when the two can't go on, and takes away what somebody no longer has. Returns TRUE while it goes on.
/datum/trade_table/proc/check()
	if (over)
		return FALSE
	var/datum/core_hooks/hooks = core_hooks()
	for (var/mob/M as anything in people)
		var/mob/them = other(M)
		if (QDELETED(M) || QDELETED(them))
			finish("The trade is over.")
			return FALSE
		var/why = hooks.trade_refusal(M, them)
		if (why)
			finish("The trade is over.")
			return FALSE
	for (var/mob/M as anything in people)
		var/list/has = hooks.trade_goods(M)
		offers[M] &= has
		if (mark_of(offers[M]) != (marks[M] || "")) // a stack was split, or something taken out of an offered bag
			change(M)
	return TRUE

/// All that things are, so that no change to them goes unseen: which, how many, and what lies inside.
/datum/trade_table/proc/mark_of(list/things)
	. = ""
	for (var/atom/movable/thing as anything in things)
		. += "\ref[thing] [core_hooks().trade_name(thing)] ([mark_of(thing.contents)]);"

/// Whether thing lies inside one of things.
/datum/trade_table/proc/inside(atom/movable/thing, list/things)
	for (var/atom/holder = thing.loc, holder && !ismob(holder), holder = holder.loc)
		if (holder in things)
			return TRUE
	return FALSE

/// What M has left to lay out.
/datum/trade_table/proc/goods_left(mob/M)
	. = core_hooks().trade_goods(M) - offers[M]
	for (var/atom/movable/thing as anything in .)
		if (inside(thing, offers[M]))
			. -= thing

/// Both offers stand anew: M changed theirs.
/datum/trade_table/proc/change(mob/M)
	revision++
	marks[M] = mark_of(offers[M])
	settled = world.time + TRADE_LOOK_AGAIN
	if (length(agreed))
		agreed = list()
		core_hooks().tell(other(M), "<span class='warning'>[M] changed their offer.</span>")
	show_both()

/// What M did at the table: "offer" and "back" with a thing, "agree", "wait" to take an agreement back, or "leave". seen is the revision they looked at. Returns TRUE when it was done.
/datum/trade_table/proc/act(mob/M, act, atom/movable/thing, seen)
	if (over || !(M in people) || !check())
		return FALSE
	var/datum/core_hooks/hooks = core_hooks()
	var/list/mine = offers[M] // the list itself, so a change to it is one to the offer
	switch (act)
		if ("offer")
			if (!thing || !(thing in goods_left(M)))
				return FALSE
			if (length(mine) >= TRADE_MOST)
				hooks.tell(M, "<span class='warning'>You can't lay out more than [TRADE_MOST] things.</span>")
				return FALSE
			mine += thing
			for (var/atom/movable/other_thing as anything in mine)
				if (inside(other_thing, mine))
					mine -= other_thing // it goes with what it lies in
			change(M)
			return TRUE
		if ("back")
			if (!(thing in mine))
				return FALSE
			mine -= thing
			change(M)
			return TRUE
		if ("agree")
			if (seen != revision || world.time < settled)
				hooks.tell(M, "<span class='warning'>The offers just changed. Look at them again before you agree.</span>")
				show(M)
				return FALSE
			if (!length(mine) && !length(offers[other(M)]))
				return FALSE
			agreed |= M
			if (length(agreed) == 2)
				return swap()
			show_both()
			return TRUE
		if ("wait")
			if (!(M in agreed))
				return FALSE
			agreed -= M
			show_both()
			return TRUE
		if ("leave")
			finish("[M] ends the trade.")
			return TRUE
	return FALSE

/// Hands both offers over: all of it, or none of it.
/datum/trade_table/proc/swap()
	var/datum/core_hooks/hooks = core_hooks()
	var/mob/A = people[1]
	var/mob/B = people[2]
	var/list/from_a = offers[A]
	var/list/from_b = offers[B]
	var/list/taken = list() // thing -> whose it was
	var/list/words = list(hooks.trade_words(from_a), hooks.trade_words(from_b))
	hooks.trade_shown(A, B, from_a, from_b)
	for (var/mob/M as anything in people)
		for (var/atom/movable/thing as anything in offers[M])
			if (hooks.trade_take(M, thing))
				taken[thing] = M
				continue
			for (var/atom/movable/back as anything in taken)
				hooks.trade_give(taken[back], back)
			offers[M] -= thing
			change(M)
			for (var/mob/told as anything in people)
				hooks.tell(told, "<span class='warning'>[M] can't let go of the [hooks.trade_name(thing)]. Nothing changed hands.</span>")
			return FALSE
	for (var/atom/movable/thing as anything in taken)
		hooks.trade_give(other(taken[thing]), thing)
	hooks.trade_done(A, B, words[1], words[2])
	hooks.tell(A, "<span class='notice'>You gave [B]: [words[1]]. You got: [words[2]].</span>")
	hooks.tell(B, "<span class='notice'>You gave [A]: [words[2]]. You got: [words[1]].</span>")
	finish(null)
	return TRUE

/// Ends the trade. Everybody keeps what they have.
/datum/trade_table/proc/finish(why)
	if (over)
		return
	over = TRUE
	for (var/mob/M in people)
		if (why)
			core_hooks().tell(M, "<span class='notice'>[why]</span>")
		if (M in windows)
			core_hooks().trade_window(M, null)
	qdel(src)

/datum/trade_table/proc/show_both()
	for (var/mob/M as anything in people)
		show(M)

/// Shows M the table: on the browser page by itself, else in a window.
/datum/trade_table/proc/show(mob/M)
#ifdef CORE_HAS_DISCORD_ACTIVITY
	var/datum/discord_watch/W = page_of(M)
	if (W)
		W.table = src
		W.panel_due = 0
		if (M in windows)
			windows -= M
			core_hooks().trade_window(M, null)
		return
#endif
	windows |= M
	core_hooks().trade_window(M, window_html(M))

#ifdef CORE_HAS_DISCORD_ACTIVITY
/// The browser page M plays on, where it has side tabs, or null.
/datum/trade_table/proc/page_of(mob/M)
	var/datum/discord_watch/W = discord_activity()?.watch_for_mob(M)
	return W && !isnull(W.panel) ? W : null

/datum/trade_table/page_view(datum/discord_activity/page, datum/discord_watch/W, mob/M)
	if (over || !(M in people))
		return null
	var/mob/them = other(M)
	var/list/mine = offers[M]
	. = list("with" = "[them]", "rev" = revision, "agreed" = (M in agreed) ? 1 : 0, "they" = (them in agreed) ? 1 : 0, "mine" = list(), "theirs" = list(), "goods" = list())
	for (var/thing in mine)
		.["mine"] += list(page.page_item(W, thing))
	for (var/thing in offers[them])
		.["theirs"] += list(page.page_item(W, thing))
	for (var/thing in goods_left(M))
		.["goods"] += list(page.page_item(W, thing))

/datum/trade_table/page_input(datum/discord_watch/W, mob/M, list/row)
	return act(M, row["act"], W.resolve_thing(row["id"]), row["rev"])
#endif

/// M's window.
/datum/trade_table/proc/window_html(mob/M)
	var/datum/core_hooks/hooks = core_hooks()
	var/mob/them = other(M)
	var/desk = "byond://?src=\ref[trade_desk()]"
	var/list/mine = offers[M]
	var/list/theirs = offers[them]
	. = "<html><head><meta charset='utf-8'><title>Trade with [html_encode("[them]")]</title><style>body{font-family:Verdana,sans-serif;font-size:12px;background:#1b1611;color:#e6dcc3}a{color:#e6b85c}td{vertical-align:top;width:50%;padding:6px;border:1px solid #5a4a30}h3{margin:0 0 6px}</style></head><body><table width='100%'><tr><td><h3>You give</h3>"
	for (var/atom/movable/thing as anything in mine)
		. += "<div>[html_encode(hooks.trade_name(thing))] <a href='[desk];act=back;item=\ref[thing]'>Take back</a></div>"
	. += "[length(mine) ? "" : "Nothing"]</td><td><h3>[html_encode("[them]")] gives</h3>"
	for (var/atom/movable/thing as anything in theirs)
		. += "<div>[html_encode(hooks.trade_name(thing))]</div>"
	. += "[length(theirs) ? "" : "Nothing"]</td></tr></table><p>"
	if (M in agreed)
		. += "You agreed. Waiting for [html_encode("[them]")]. <a href='[desk];act=wait'>Change your mind</a>"
	else if (length(mine) || length(theirs))
		. += "[(them in agreed) ? "[html_encode("[them]")] agreed. " : ""]<a href='[desk];act=agree;rev=[revision]'>Agree</a>"
	. += " <a href='[desk];act=leave'>End the trade</a></p><h3>What you have</h3>"
	for (var/atom/movable/thing as anything in goods_left(M))
		. += "<div><a href='[desk];act=offer;item=\ref[thing]'>[html_encode(hooks.trade_name(thing))]</a></div>"
	. += "</body></html>"

#undef TRADE_ASK_STANDS
#undef TRADE_LOOK_AGAIN
#undef TRADE_MOST
