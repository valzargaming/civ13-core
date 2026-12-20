// Text helpers the core uses.

/// text without leading or trailing whitespace (spaces, tabs, carriage returns, line feeds).
/proc/trim(text)
	if (!istext(text))
		return text
	var/start = 1
	var/end = length(text)
	while (start <= end && (text2ascii(text, start) in list(9, 10, 13, 32)))
		start++
	while (end >= start && (text2ascii(text, end) in list(9, 10, 13, 32)))
		end--
	return copytext(text, start, end + 1)
