// Game-neutral solar astronomy, daylight strength, and sky tint math.
// No map globals, season enums, or game types: callers pass latitude,
// axial tilt, declination, day share, and sky kind explicitly.

/// Returns TRUE when two sun angle pairs (azimuth, elevation) match, or both are null.
/proc/shadow_same_angles(list/a, list/b)
	if (!a && !b)
		return TRUE
	if (!a || !b)
		return FALSE
	return a[1] == b[1] && a[2] == b[2]

/// Returns azimuth wrapped to 0..359 after rotating the viewer's map clockwise by turn_degrees.
/proc/shadow_turned_azimuth(azimuth, turn_degrees)
	var/wrapped = (azimuth - turn_degrees) % 360
	return wrapped < 0 ? wrapped + 360 : wrapped

/// Returns the solar declination in degrees for latitude, axial_tilt, and season_sign (+1 summer/wet, -1 winter/dry, 0 equinox).
/proc/shadow_sun_declination(latitude, season_sign, axial_tilt = SHADOW_SUN_AXIAL_TILT)
	if (!season_sign)
		return 0
	var/hemisphere = latitude < 0 ? -1 : 1
	return (season_sign > 0 ? axial_tilt : -axial_tilt) * hemisphere

/// Returns list(azimuth, elevation) in degrees clockwise from north for latitude, declination, and day_share (0 sunrise to 1 sunset), or null if the sun does not rise.
/proc/shadow_sun_position(latitude, declination, day_share)
	var/rise = -tan(latitude) * tan(declination)
	if (rise >= 1)
		return null
	var/half_day = rise <= -1 ? 180 : arccos(rise)
	var/hour = -half_day + 2 * half_day * day_share
	var/elevation = arcsin(clamp(sin(latitude) * sin(declination) + cos(latitude) * cos(declination) * cos(hour), -1, 1))
	var/from_south = arctan(cos(hour) * sin(latitude) - tan(declination) * cos(latitude), sin(hour))
	var/azimuth = (from_south + 180) % 360
	if (azimuth < 0)
		azimuth += 360
	return list(round(azimuth, 1) % 360, round(elevation, 1))

/// Returns the sun's height in degrees above (positive) or below (negative) the horizon for a given day_share. Set is_night TRUE for midnight-sun/night checks.
/proc/shadow_sun_height(latitude, declination, day_share, is_night = FALSE)
	var/hour = 180
	if (!is_night)
		var/rise = -tan(latitude) * tan(declination)
		var/half_day = abs(rise) >= 1 ? 180 : arccos(rise)
		hour = -half_day + 2 * half_day * day_share
	return arcsin(clamp(sin(latitude) * sin(declination) + cos(latitude) * cos(declination) * cos(hour), -1, 1))

/// Returns the share (0 to 1) of usual_sine strength at solar elevation height, or 0 below the horizon.
/proc/shadow_sun_strength(height, usual_sine)
	if (isnull(height) || height <= 0 || usual_sine <= 0)
		return 0
	return min(1, sin(height) / usual_sine)

/// Returns ambient daylight (0 to 1) from solar height, reference usual_light, night_light, usual_sine, is_night, and moon_fullness (0 to 1).
/proc/shadow_sun_light(height, usual_light, night_light, usual_sine, is_night = FALSE, moon_fullness = 0)
	if (isnull(height))
		return usual_light
	if (height <= 0)
		var/night = night_light + SHADOW_SUN_FULL_MOON_LIGHT * moon_fullness
		return round(night + (SHADOW_SUN_TWILIGHT_LIGHT - night) * max(0, 1 + height / SHADOW_SUN_TWILIGHT_DEPTH), 0.01)
	var/base = is_night ? SHADOW_SUN_MIDNIGHT_LIGHT : usual_light
	var/strength = shadow_sun_strength(height, usual_sine)
	return round(base * (SHADOW_SUN_LIGHT_FLOOR + (1 - SHADOW_SUN_LIGHT_FLOOR) * strength), 0.01)

/// Returns a cool night multiplier list(red, green, blue), allocated lazily on first call.
/proc/shadow_night_tint()
	var/static/list/tint = null
	if (!tint)
		tint = list(0.84, 0.93, 1.14)
	return tint

/// Returns cached list(red, green, blue) daylight tint multipliers for solar elevation and sky kind (SUN_SKY_*).
/proc/shadow_sun_elevation_tint(elevation, sky = SUN_SKY_AIR)
	var/static/list/cache = null
	if (!cache)
		cache = list()
	var/el = sky == SUN_SKY_NONE ? SHADOW_SUN_TINT_NEUTRAL_EL : elevation
	var/key = "[sky]|[el]"
	var/list/tint = cache[key]
	if (!tint)
		var/low = clamp((SHADOW_SUN_TINT_NEUTRAL_EL - el) / SHADOW_SUN_TINT_NEUTRAL_EL, 0, 1)
		if (sky == SUN_SKY_DUST)
			tint = list(
				round(SHADOW_SUN_TINT_DUST_HIGH_R + (SHADOW_SUN_TINT_DUST_LOW_R - SHADOW_SUN_TINT_DUST_HIGH_R) * low, 0.01),
				round(SHADOW_SUN_TINT_DUST_HIGH_G + (SHADOW_SUN_TINT_DUST_LOW_G - SHADOW_SUN_TINT_DUST_HIGH_G) * low, 0.01),
				round(SHADOW_SUN_TINT_DUST_HIGH_B + (SHADOW_SUN_TINT_DUST_LOW_B - SHADOW_SUN_TINT_DUST_HIGH_B) * low, 0.01))
		else
			tint = list(
				round(1 + (SHADOW_SUN_TINT_LOW_R - 1) * low, 0.01),
				round(1 + (SHADOW_SUN_TINT_LOW_G - 1) * low, 0.01),
				round(1 + (SHADOW_SUN_TINT_LOW_B - 1) * low, 0.01))
		cache[key] = tint
	return tint

/// Returns a rounded horizontal ambient shadow offset away from azimuth for the given scale.
/proc/shadow_ambient_offset_x(azimuth, scale = 4)
	if (isnull(azimuth))
		return 0
	return round(-sin(azimuth) * scale, 1)
