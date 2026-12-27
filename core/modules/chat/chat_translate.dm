// Chat translation: players read other players' words in their own language.
//
// The chat window asks the server to translate a line it already received (only the parts marked
// with chat_translate_mark()); the world asks a translator service on the host (an HTTP service
// answering POST <url>/translate {"text", "target"} with {"source", "translation"}) and answers that
// one client. Nothing is stored on disk. Off until configure() is given a service URL.
//
// Page contract (the game's chat window implements it):
// - Requests arrive as a Topic: chat_translate=<id>&lang=<code>&text=<plain text>. The game passes
//   them to chat_translator().handle_topic(client, href_list).
// - Every request is answered once, by deliver() (default: output to browser_chat:receiveTranslation
//   with id, source language, translation; translation "" when none is needed).
// - announce() tells the page whether this world translates and the reader's saved choice.
//
// Game-neutral: where the reader's choice is saved and how answers reach the page are hooks.
// Ported from Civ13's chat translator (code/modules/chat/chat_translate.dm).

#define CHAT_TRANSLATE_MAX_CHARS 500
#define CHAT_TRANSLATE_QUEUE_LIMIT 40
#define CHAT_TRANSLATE_CACHE_LIMIT 1000
#define CHAT_TRANSLATE_CLIENT_PER_MINUTE 40
#define CHAT_TRANSLATE_FAILURE_LIMIT 3
#define CHAT_TRANSLATE_PAUSE 3000

var/global/chat_translator_type = /datum/chat_translator
var/global/datum/chat_translator/chat_translator_instance = null

/// Returns the chat translator, made on first use.
/proc/chat_translator()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/chat_translator // checked by DreamChecker; nothing at compile time
#endif
	if (!chat_translator_instance)
		chat_translator_instance = new chat_translator_type
	return chat_translator_instance

/// Wraps words a player said so the chat window may translate them, or marks them as not understood
/// (never translated). Lines with neither mark are game messages and stay as they are. ooc_body adds
/// the "message" class the chat window styles an out-of-character line's words with.
/proc/chat_translate_mark(message, understood, sender = null, ooc_body = FALSE)
	if (!understood)
		return "<span class='chat-notr'>[message]</span>"
	var/classes = ooc_body ? "message chat-tr" : "chat-tr"
	return sender ? "<span class='[classes]' data-chat-translate-sender='[sender]'>[message]</span>" : "<span class='[classes]'>[message]</span>"

/datum/chat_translator
	var/url = null
	// Language code -> English name: the languages a reader may pick.
	var/list/languages = list(
		"en" = "English", "es" = "Spanish", "pt" = "Portuguese", "fr" = "French", "de" = "German",
		"it" = "Italian", "nl" = "Dutch", "pl" = "Polish", "ru" = "Russian", "uk" = "Ukrainian",
		"tr" = "Turkish", "sv" = "Swedish", "fi" = "Finnish", "cs" = "Czech", "ro" = "Romanian",
		"el" = "Greek", "ar" = "Arabic", "hi" = "Hindi", "id" = "Indonesian", "vi" = "Vietnamese",
		"th" = "Thai", "zh" = "Chinese", "ja" = "Japanese", "ko" = "Korean")
	// Common English words: a plain-letter line where a quarter of the words are here never reaches the service.
	var/list/english_words = list(
		"the", "a", "an", "and", "or", "but", "is", "are", "was", "were", "be", "been", "am",
		"i", "you", "he", "she", "it", "we", "they", "me", "him", "her", "us", "them",
		"my", "your", "his", "its", "our", "their", "this", "that", "these", "those",
		"to", "of", "in", "on", "at", "for", "with", "from", "by", "up", "down", "out", "into",
		"what", "where", "when", "why", "how", "who", "which", "do", "does", "did", "dont",
		"have", "has", "had", "can", "cant", "will", "would", "should", "could", "not", "no",
		"yes", "yeah", "ok", "okay", "hi", "hey", "hello", "thanks", "thank", "please", "lol",
		"go", "come", "get", "got", "need", "want", "know", "just", "here", "there", "now",
		"im", "whats", "lets", "some", "all", "any", "one", "if", "so", "too", "very")
	var/tmp/list/queue = null // keys waiting for the service, oldest first
	var/tmp/list/waiting = null // key -> list of list(client, id)
	var/tmp/datum/cache_backend/memory/cache = null // key -> list(source, translation)
	var/tmp/running = FALSE
	var/tmp/failures = 0
	var/tmp/paused_until = 0
	var/tmp/translated = 0
	var/tmp/dropped = 0
	var/tmp/list/rate = null // client ref -> requests this minute
	var/tmp/rate_window = 0

/datum/chat_translator/New()
	..()
	cache = new(0, CHAT_TRANSLATE_CACHE_LIMIT)

// ---------------------------------------------------------------------------
// Game hooks

/// The reader's saved choice: list(mode, lang, scope), each "" when unknown.
/// mode is off, demand or auto; lang is system or a code; scope is all or selected.
/datum/chat_translator/proc/reader_choice(client/C)
	return list("", "", "")

/// Saves the reader's choice (already checked) with their preferences.
/datum/chat_translator/proc/save_choice(client/C, mode, lang, scope)
	return

/// Sends one answer to the reader's chat window.
/datum/chat_translator/proc/deliver(client/C, id, source, translation)
	if (istype(C, /client))
		C << output(list2params(list("[id]", source, translation)), "browser_chat:receiveTranslation")

/// Sends the request body to the service and returns its reply text, or null. Sleeps.
/datum/chat_translator/proc/post(body)
	return core_hooks().http_post("[url]/translate", body, list("Content-Type" = "application/json"))

// ---------------------------------------------------------------------------
// Settings and the reader's choice

/// Turns translation on with the service at service_url, or off when it is empty. TRUE when on.
/datum/chat_translator/proc/configure(service_url)
	url = null
	if (istext(service_url) && length(service_url))
		url = copytext(service_url, -1) == "/" ? copytext(service_url, 1, -1) : service_url
	return enabled()

/datum/chat_translator/proc/enabled()
	return url ? TRUE : FALSE

/datum/chat_translator/proc/clean_mode(mode)
	var/static/list/modes = list("off", "demand", "auto")
	return (mode in modes) ? mode : ""

/datum/chat_translator/proc/clean_language_choice(lang)
	return istext(lang) && (lang == "system" || languages[lang]) ? lang : ""

/datum/chat_translator/proc/clean_scope(scope)
	var/static/list/scopes = list("all", "selected")
	return (scope in scopes) ? scope : ""

/// Tells client C's chat window the reader's saved choice and whether this world translates.
/datum/chat_translator/proc/announce(client/C)
	if (!C)
		return
	var/list/choice = reader_choice(C)
	C << output(list2params(list(clean_mode(choice[1]), clean_language_choice(choice[2]), clean_scope(choice[3]))), "browser_chat:setTranslatePrefs")
	C << output((enabled() && world.time >= paused_until) ? "1" : "0", "browser_chat:setTranslateServer")

/// Saves the reader's choice from the chat window, when it is valid and changed.
/datum/chat_translator/proc/save_reader_choice(client/C, mode, lang, scope)
	mode = clean_mode(mode)
	lang = clean_language_choice(lang)
	if (!C || !mode || !lang)
		return FALSE
	var/list/old = reader_choice(C)
	scope = clean_scope(scope) || old[3]
	if (old[1] == mode && old[2] == lang && old[3] == scope)
		return FALSE
	save_choice(C, mode, lang, scope)
	return TRUE

// ---------------------------------------------------------------------------
// Requests

/// Handles chat_translate=<id>&lang=<code>&text=<text> from client C's chat window.
/datum/chat_translator/proc/handle_topic(client/C, list/href_list)
	if (!C)
		return
	var/id = text2num(href_list["chat_translate"])
	var/lang = href_list["lang"]
	var/text = href_list["text"]
	if (!isnum(id) || id < 1 || id > 1000000000 || round(id) != id)
		return
	if (!istext(lang) || !languages[lang] || !istext(text))
		return
	// From here every request is answered, so the page moves on to its next line.
	text = clean_text(text)
	var/list/choice = reader_choice(C)
	if (!text || !enabled() || world.time < paused_until || choice[1] == "off")
		deliver(C, id, lang, "")
		return
	var/key = "[lang]\n[text]"
	var/list/hit = cache.get(key)
	if (hit)
		deliver(C, id, hit[1], hit[2])
		return
	if (lang == "en" && looks_english(text))
		cache.set_value(key, list("en", ""))
		deliver(C, id, "en", "")
		return
	if (waiting && waiting[key])
		var/list/W = waiting[key]
		W += list(list(C, id))
		return
	if (!allow(C))
		deliver(C, id, lang, "")
		return
	LAZYINITLIST(waiting)
	LAZYINITLIST(queue)
	if (queue.len >= CHAT_TRANSLATE_QUEUE_LIMIT)
		// Under a burst, drop the oldest waiting text rather than fall behind.
		var/oldest = queue[1]
		queue.Cut(1, 2)
		answer_all(waiting[oldest], "", "")
		waiting -= oldest
		dropped++
	queue += key
	waiting[key] = list(list(C, id))
	if (!running)
		running = TRUE
		drain()

/// TRUE while client C is under its per-minute allowance; counts the request.
/datum/chat_translator/proc/allow(C)
	if (world.time >= rate_window + 600)
		rate_window = world.time
		rate = null
	LAZYINITLIST(rate)
	var/ref = REF(C)
	if (rate[ref] >= CHAT_TRANSLATE_CLIENT_PER_MINUTE)
		return FALSE
	rate[ref] = rate[ref] + 1
	return TRUE

/// The text trimmed, cut to length and on one line, or null when there is nothing to translate.
/datum/chat_translator/proc/clean_text(text)
	var/static/regex/latin_letter = regex(@"[A-Za-z]")
	var/static/list/controls = list("\n", ascii2text(13), "\t")
	text = copytext_char(text, 1, CHAT_TRANSLATE_MAX_CHARS + 1)
	for (var/control in controls)
		text = replacetext(text, control, " ")
	text = trim(text)
	if (!length(text) || (!findtext(text, latin_letter) && length(text) == length_char(text)))
		return null
	return text

/// TRUE when text looks like English, judged by common English words.
/datum/chat_translator/proc/looks_english(text)
	if (length(text) != length_char(text))
		return FALSE
	var/static/regex/word = regex(@"[A-Za-z']+", "g")
	var/total = 0
	var/common = 0
	var/position = 1
	while (word.Find(text, position))
		position = word.next
		total++
		if (lowertext(replacetext(word.match, "'", "")) in english_words)
			common++
	return total > 0 && common * 4 >= total

/datum/chat_translator/proc/answer_all(list/W, source, translation)
	for (var/list/entry in W)
		deliver(entry[1], entry[2], source, translation)

/// Works through the queue, one service call at a time.
/datum/chat_translator/proc/drain()
	set waitfor = FALSE
	while (length(queue) && enabled() && world.time >= paused_until)
		var/key = queue[1]
		queue.Cut(1, 2)
		var/split = findtext(key, "\n")
		var/lang = copytext(key, 1, split)
		var/text = copytext(key, split + 1)
		var/reply = null
		// A game's HTTP client may fail outright (its library is missing): that is a failed call, and
		// must not end this loop with running still set.
		try
			reply = post(json_encode(list("text" = text, "target" = lang)))
		catch (var/e)
			core_hooks().log_core("Chat translation: the request failed: [e].")
		var/list/result = parse_reply(reply, lang, text)
		var/list/W = waiting[key]
		waiting -= key
		if (!result)
			answer_all(W, "", "")
			if (++failures >= CHAT_TRANSLATE_FAILURE_LIMIT)
				paused_until = world.time + CHAT_TRANSLATE_PAUSE
				failures = 0
				core_hooks().log_core("Chat translation: the translator did not answer [CHAT_TRANSLATE_FAILURE_LIMIT] times in a row; paused for five minutes.")
			continue
		failures = 0
		// A cold language pack can answer with nothing; only cache an empty answer
		// when the line really is in the reader's language.
		if (result[2] || result[1] == lang)
			cache.set_value(key, result)
		if (result[2])
			translated++
		answer_all(W, result[1], result[2])
	for (var/left in queue)
		answer_all(waiting[left], "", "")
	queue = null
	waiting = null
	running = FALSE

/// list(source, translation) from a service reply, translation "" when none is needed; null when unusable.
/datum/chat_translator/proc/parse_reply(body, lang, text)
	if (!istext(body))
		return null
	var/list/answer = null
	try
		answer = json_decode(body)
	catch
		return null
	// An error answer ({"error": ...}) is a failure, not a line that needs no translation.
	if (!islist(answer) || !istext(answer["translation"]))
		return null
	var/source = lowertext(copytext("[answer["source"]]", 1, 3))
	var/translation = trim(copytext_char("[answer["translation"]]", 1, CHAT_TRANSLATE_MAX_CHARS * 2))
	var/static/regex/lang_code = regex(@"^[a-z]{2}$")
	if (!findtext(source, lang_code))
		source = "und"
	if (source == lang || !length(translation) || translation == text)
		translation = ""
	return list(source, translation)

/// One line for staff panels.
/datum/chat_translator/proc/summary()
	return "[enabled() ? "on" : "off"], queued [length(queue)], cached [cache.count()], translated [translated], dropped [dropped][world.time < paused_until ? ", paused" : ""]"

#undef CHAT_TRANSLATE_MAX_CHARS
#undef CHAT_TRANSLATE_QUEUE_LIMIT
#undef CHAT_TRANSLATE_CACHE_LIMIT
#undef CHAT_TRANSLATE_CLIENT_PER_MINUTE
#undef CHAT_TRANSLATE_FAILURE_LIMIT
#undef CHAT_TRANSLATE_PAUSE
