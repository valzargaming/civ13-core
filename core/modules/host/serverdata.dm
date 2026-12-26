// CivilizationBot serverdata.txt status record writer.
//
// Writes the semicolon-delimited status record that CivilizationBot reads passively from disk
// (realtime moves while the world is up). Games subtype /datum/serverdata_writer, set
// serverdata_writer_type before first use, and override the map/gamemode/timer/extra_fields hooks.

#define CORE_HAS_SERVERDATA 1

var/global/serverdata_writer_type = /datum/serverdata_writer
var/global/datum/serverdata_writer/serverdata_writer_instance = null

/// Returns the serverdata.txt writer, made on first use.
/proc/serverdata_writer()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/serverdata_writer // checked by DreamChecker; nothing at compile time
#endif
	if (!serverdata_writer_instance)
		serverdata_writer_instance = new serverdata_writer_type
	return serverdata_writer_instance

/datum/serverdata_writer
	var/file_path = "serverdata.txt"

/// Replaces field separators and line breaks so a field cannot split or break the record.
/datum/serverdata_writer/proc/sanitize_field(value)
	if (isnull(value))
		return ""
	var/text_val = istext(value) ? value : "[value]"
	text_val = replacetext(text_val, ";", ",")
	text_val = replacetext(text_val, "\n", " ")
	text_val = replacetext(text_val, ascii2text(13), " ")
	return text_val

/// Formats elapsed deciseconds as "hh:mm" (floored whole minutes, minimum "00:00").
/datum/serverdata_writer/proc/format_round_timer(elapsed_ds)
	var/ds = isnum(elapsed_ds) ? elapsed_ds : 0
	var/minutes = max(0, round(ds / 600))
	var/hours = round(minutes / 60)
	minutes -= hours * 60
	return "[hours < 10 ? "0" : ""][hours]:[minutes < 10 ? "0" : ""][minutes]"

/// Returns the list of online client ckeys.
/datum/serverdata_writer/proc/ckey_list()
	var/list/ckeys = list()
	for (var/client/C)
		if (C.ckey)
			ckeys += C.ckey
	return ckeys

/// Formats the ckey_list=... field. Games with legacy list2params() formatting may override.
/datum/serverdata_writer/proc/format_ckey_list()
	var/list/ckeys = ckey_list()
	return "ckey_list=[islist(ckeys) ? jointext(ckeys, "&") : ""]"

/// Number of players reported in the Players field.
/datum/serverdata_writer/proc/player_count()
	var/list/ckeys = ckey_list()
	return islist(ckeys) ? length(ckeys) : 0

// ---------------------------------------------------------------------------
// Game hooks

/datum/serverdata_writer/proc/server_title()
	return world.name || "???"

/datum/serverdata_writer/proc/gamemode()
	return "???"

/datum/serverdata_writer/proc/epoch()
	return "-"

/datum/serverdata_writer/proc/season()
	return "-"

/datum/serverdata_writer/proc/elapsed_ds()
	return world.time

/datum/serverdata_writer/proc/allow_vote_restart()
	return FALSE

/datum/serverdata_writer/proc/is_approved_only()
	return FALSE

/datum/serverdata_writer/proc/has_map()
	return TRUE

/// Appends game-specific trailing fields to fields before joining.
/datum/serverdata_writer/proc/extra_fields(list/fields)
	return

/datum/serverdata_writer/proc/should_write()
	return TRUE

/// Replaces file_path with text (deleting first so text2file() never appends).
/datum/serverdata_writer/proc/write_file(text)
	if (!istext(file_path) || !length(file_path) || !istext(text))
		return FALSE
	if (fexists(file_path) && !fdel(file_path))
		return FALSE
	return text2file(text, file_path) ? TRUE : FALSE

// ---------------------------------------------------------------------------

/// Builds the semicolon-delimited CivilizationBot status record with a trailing semicolon.
/datum/serverdata_writer/proc/build()
	var/title = sanitize_field(server_title())
	var/mode = sanitize_field(gamemode())
	var/list/fields = list(
		"<b>Server Status</b>: Online",
		"<b>Address</b>: byond://[world.internet_address]:[world.port]",
		"<b>Map</b>: [title]",
		"<b>Gamemode</b>: [mode]",
		"<b>Players</b>: [player_count()]",
	)
	if (is_approved_only())
		fields += "<b>Approved only</b>: Enabled"
	fields += "realtime=[num2text(world.realtime, 20)]"
	fields += "world.address=[sanitize_field(world.address)]"
	fields += "round_timer=[format_round_timer(elapsed_ds())]"
	if (has_map())
		fields += "map=[title]"
		fields += "epoch=[sanitize_field(epoch())]"
		fields += "season=[sanitize_field(season())]"
	fields += format_ckey_list()
	fields += "allow_vote_restart=[allow_vote_restart() ? "1" : "0"]"
	extra_fields(fields)
	return jointext(fields, ";") + ";"

/// Builds and writes the status record when should_write() is TRUE.
/datum/serverdata_writer/proc/write()
	if (!should_write())
		return FALSE
	return write_file(build())
