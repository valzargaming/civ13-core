// Text helpers the core uses.

/// text without leading or trailing whitespace.
/proc/trim(text)
	var/static/regex/edges = regex(@"^\s+|\s+$", "g")
	return edges.Replace(text, "")
