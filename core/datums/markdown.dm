// Basic Markdown to safe HTML: a bounded display subset of CommonMark 0.31.2 for text the world
// did not write (model answers, player notes). Every character is escaped except the markup these
// procs make: paragraphs and line breaks, headings, bullet and numbered lines, fenced code, inline
// code, bold and italic, and web links. Images stay text, so nothing is fetched. Underscores inside
// names such as crude_twine stay literal.
//
// markdown_to_html(text) uses the shared renderer; a game sets link_prefixes on it (or makes its
// own /datum/markdown) to allow links only to its own sites.
// Ported from Civ13's Ask for Help answer renderer.

#define CORE_HAS_MARKDOWN 1

var/global/datum/markdown/markdown_instance = null

/// The shared Markdown renderer, made on first use.
/proc/markdown()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/markdown // checked by DreamChecker; nothing at compile time
#endif
	if (!markdown_instance)
		markdown_instance = new /datum/markdown
	return markdown_instance

/// text as safe HTML, or null when it is not text or is too long.
/proc/markdown_to_html(text)
	return markdown().render(text)

/datum/markdown
	// Longest text rendered.
	var/max_length = 4000
	// When set, only links starting with one of these become links; others stay text. End each with "/",
	// so a longer host name never matches.
	var/list/link_prefixes = null

/// Text as HTML, escaped.
/datum/markdown/proc/escape(value)
	return html_encode(value)

/// Returns TRUE when value contains only spaces and tabs.
/datum/markdown/proc/blank(value)
	for (var/i = 1, i <= length(value), i++)
		var/c = text2ascii(value, i)
		if (c != 9 && c != 32)
			return FALSE
	return TRUE

/// Returns TRUE when value is a safe web link that may be shown. A game limits links further with
/// link_prefixes (only links starting with one of them become links).
/datum/markdown/proc/safe_url(value)
	// Do not decode entities/percent escapes into a different scheme. Reject
	// controls, whitespace, quotes and backslashes before producing an attribute.
	if (!istext(value) || !(findtext(value, "https://") == 1 || findtext(value, "http://") == 1))
		return FALSE
	var/start = findtext(value, "://") + 3
	if (start > length(value))
		return FALSE
	for (var/i = 1, i <= length(value), i++)
		var/c = text2ascii(value, i)
		if (c <= 32 || c == 127 || c == 34 || c == 39 || c == 60 || c == 62 || c == 92)
			return FALSE
	if (length(link_prefixes))
		for (var/prefix in link_prefixes)
			if (findtext(value, prefix) == 1)
				return TRUE
		return FALSE
	return TRUE

/// Converts inline markdown in value to safe HTML, optionally allowing links.
/datum/markdown/proc/inline(value, depth = 0, links = TRUE)
	if (depth >= 8)
		return escape(value)
	var/result = ""
	var/plain = ""
	var/n = length(value)
	for (var/i = 1, i <= n, i++)
		var/c = text2ascii(value, i)
		// Backslash escapes ASCII punctuation; never turn escaped text into tags.
		if (c == 92 && i < n)
			var/next = text2ascii(value, i + 1)
			if ((next >= 33 && next <= 47) || (next >= 58 && next <= 64) || (next >= 91 && next <= 96) || (next >= 123 && next <= 126))
				plain += copytext(value, i + 1, i + 2)
				i++
				continue
		if (c == 96)
			var/run = 1
			while (i + run <= n && text2ascii(value, i + run) == 96)
				run++
			var/end = i + run
			while (end <= n)
				if (text2ascii(value, end) != 96)
					end++
					continue
				var/closing = 1
				while (end + closing <= n && text2ascii(value, end + closing) == 96)
					closing++
				if (closing == run)
					break
				end += closing
			if (end <= n)
				var/code = replacetext(copytext(value, i + run, end), "\n", " ")
				if (length(code) >= 2 && copytext(code, 1, 2) == " " && copytext(code, length(code)) == " " && !blank(code))
					code = copytext(code, 2, length(code))
				result += "[escape(plain)]<code>[escape(code)]</code>"
				plain = ""
				i = end + run - 1
				continue
			plain += copytext(value, i, i + run)
			i += run - 1
			continue
		// Balanced inline links. Images are kept as text, with no remote fetch.
		if (c == 91 && links && !(i > 1 && text2ascii(value, i - 1) == 33))
			var/end = i + 1
			var/brackets = 1
			while (end <= n && brackets)
				var/b = text2ascii(value, end)
				if (b == 92)
					end += 2
					continue
				if (b == 91)
					brackets++
				if (b == 93)
					brackets--
				end++
			if (!brackets && end <= n && text2ascii(value, end) == 40)
				var/close = end + 1
				var/parens = 1
				while (close <= n && parens)
					var/b = text2ascii(value, close)
					if (b == 40)
						parens++
					if (b == 41)
						parens--
					close++
				if (!parens)
					var/url = copytext(value, end + 1, close - 1)
					if (safe_url(url))
						result += "[escape(plain)]<a href=\"[html_encode(url)]\">[inline(copytext(value, i + 1, end - 1), depth + 1, FALSE)]</a>"
						plain = ""
						i = close - 1
						continue
		if (c == 42 || c == 95)
			// Underscores inside names such as crude_twine remain literal.
			var/previous = i > 1 ? text2ascii(value, i - 1) : 32
			var/run = 1
			while (i + run <= n && text2ascii(value, i + run) == c)
				run++
			if (run <= 3 && i + run <= n && text2ascii(value, i + run) > 32 && (c != 95 || previous <= 32 || previous == 40))
				var/mark = copytext(value, i, i + run)
				var/end = findtext(value, mark, i + run)
				while (end && (text2ascii(value, end - 1) <= 32 || text2ascii(value, end - 1) == 92))
					end = findtext(value, mark, end + run)
				if (end > i + run)
					var/open = run == 1 ? "<i>" : (run == 2 ? "<b>" : "<b><i>")
					var/shut = run == 1 ? "</i>" : (run == 2 ? "</b>" : "</i></b>")
					result += "[escape(plain)][open][inline(copytext(value, i + run, end), depth + 1, links)][shut]"
					plain = ""
					i = end + run - 1
					continue
		// Take the whole character: half of a multi-byte one reads back as a replacement character.
		var/bytes = c > 127 ? length(ascii2text(c)) : 1
		plain += copytext(value, i, i + bytes)
		i += bytes - 1
	return result + escape(plain)

/// Converts text written in basic markdown into safe HTML. Returns null for text that is not
/// text or is longer than max_length.
/datum/markdown/proc/render(text)
	if (!istext(text) || length(text) > max_length)
		return null
	var/carriage_return = ascii2text(13)
	text = replacetext(replacetext(text, "[carriage_return]\n", "\n"), carriage_return, "\n")
	var/list/lines = splittext(text, "\n")
	var/result = ""
	var/paragraph = FALSE
	var/fence = ""
	var/fence_length = 0
	var/code = ""
	var/regex/fences = regex("^ {0,3}(`{3,}|~{3,})(.*)$")
	var/regex/headings = regex("^ {0,3}(#{1,6})( +|$)(.*)$")
	var/regex/bullets = regex("^( *)(- |\\* |\\+ )(.+)$")
	var/regex/numbers = regex("^( *)(\[0-9]{1,9})(\\.|\\)) +(.+)$")
	var/line_number = 0
	for (var/line in lines)
		line_number++
		var/has_fence = fences.Find(line)
		if (length(fence))
			if (has_fence && copytext(fences.group[1], 1, 2) == fence && length(fences.group[1]) >= fence_length && blank(fences.group[2]))
				result += "<pre>[escape(code)]</pre>"
				fence = ""
				code = ""
			else
				code += "[line]\n"
			continue
		if (has_fence && !(copytext(fences.group[1], 1, 2) == "`" && findtext(fences.group[2], "`")))
			if (paragraph)
				result += "</p>"
				paragraph = FALSE
			fence = copytext(fences.group[1], 1, 2)
			fence_length = length(fences.group[1])
			continue
		if (blank(line))
			if (paragraph)
				result += "</p>"
				paragraph = FALSE
			continue
		if (headings.Find(line))
			if (paragraph)
				result += "</p>"
				paragraph = FALSE
			var/level = length(headings.group[1])
			result += "<h[level]>[inline(headings.group[3])]</h[level]>"
			continue
		var/prefix = ""
		var/content = line
		if (bullets.Find(line))
			prefix = "[replacetext(bullets.group[1], " ", "&nbsp;")]&bull; "
			content = bullets.group[3]
		else if (numbers.Find(line))
			prefix = "[replacetext(numbers.group[1], " ", "&nbsp;")][numbers.group[2]]. "
			content = numbers.group[4]
		if (length(prefix))
			if (paragraph)
				result += "</p>"
			paragraph = FALSE
			result += "<p>[prefix][inline(content)]</p>"
			continue
		if (!paragraph)
			result += "<p>"
			paragraph = TRUE
		else
			result += "<br>"
		// Keep explicit line breaks readable, including CommonMark hard breaks.
		if (line_number < lines.len)
			var/slashes = 0
			for (var/i = length(content), i >= 1 && text2ascii(content, i) == 92, i--)
				slashes++
			if (slashes % 2)
				content = copytext(content, 1, length(content))
		result += inline(content)
	if (paragraph)
		result += "</p>"
	if (length(fence))
		result += "<pre>[escape(code)]</pre>"
	return result
