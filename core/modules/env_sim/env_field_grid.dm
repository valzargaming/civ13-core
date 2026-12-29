// Coarse 2D atmospheric field grid (/datum/env_field_grid).
// Stores all fields in flat 1D scalar lists with resumable survey/step slices,
// wrap_x-aware bilinear interpolation and geostrophic wind blending, a wet-precip/drying
// soil moisture curve, glaze cell tracking, and pure-scalar serialization.

#define ENV_WEATHER_MIN_TEMP_C -120
#define ENV_WEATHER_MAX_TEMP_C 120
#define ENV_WEATHER_MAX_WIND 100
#define ENV_WEATHER_WIND_RATE 0.2
#define ENV_WEATHER_PRECIP_RATE_RELAX 0.25
#define ENV_WEATHER_GEO_SCALE 0.25
#define ENV_WEATHER_SMOOTH_CAP 0.15
#define ENV_WEATHER_GLAZE_THAW_C 1.5

/datum/env_field_grid
	var/z = 1
	var/cols = 1
	var/rows = 1
	var/cell_size = ENV_WEATHER_CELL_SIZE
	var/wrap_x = FALSE
	var/survey_cursor = 1
	var/survey_done = FALSE
	var/step_cursor = 1
	var/steps = 0
	var/glaze_cells_active = 0
	// Flat 1D scalar lists of length cols * rows (1-based index via index(cx, cy)).
	var/list/temp_c = null
	var/list/dew_c = null
	var/list/pressure_hpa = null
	var/list/cloud = null
	var/list/wind_x = null
	var/list/wind_y = null
	var/list/precip_rate = null
	var/list/precip_kind = null
	var/list/soil_moisture = null
	var/list/water_frac = null
	var/list/elevation = null
	var/list/glaze_epoch = null

/datum/env_field_grid/New(z_level = 1, map_w = 0, map_h = 0, csize = ENV_WEATHER_CELL_SIZE, do_wrap_x = null)
	..()
	z = (isnum(z_level) && z_level >= 1) ? round(z_level) : 1
	cell_size = (isnum(csize) && csize >= 1) ? round(csize) : ENV_WEATHER_CELL_SIZE
	var/w = (isnum(map_w) && map_w >= 1) ? round(map_w) : max(1, world.maxx)
	var/h = (isnum(map_h) && map_h >= 1) ? round(map_h) : max(1, world.maxy)
	cols = max(1, round((w + cell_size - 1) / cell_size))
	rows = max(1, round((h + cell_size - 1) / cell_size))
	if (isnull(do_wrap_x))
		wrap_x = core_hooks().env_weather_wrap_x(z) ? TRUE : FALSE
	else
		wrap_x = do_wrap_x ? TRUE : FALSE
	_allocate_fields(cols * rows)

/datum/env_field_grid/Destroy(force = FALSE)
	if (SSenv_weather && !QDELETED(SSenv_weather) && SSenv_weather.get_grid(z) == src)
		SSenv_weather.unregister_grid(z)
	temp_c = null
	dew_c = null
	pressure_hpa = null
	cloud = null
	wind_x = null
	wind_y = null
	precip_rate = null
	precip_kind = null
	soil_moisture = null
	water_frac = null
	elevation = null
	glaze_epoch = null
	glaze_cells_active = 0
	return ..()

/// Allocates and initializes all flat 1D scalar field lists to standard sea-level defaults.
/datum/env_field_grid/proc/_allocate_fields(count)
	var/n = max(1, round(count))
	temp_c = new /list(n)
	dew_c = new /list(n)
	pressure_hpa = new /list(n)
	cloud = new /list(n)
	wind_x = new /list(n)
	wind_y = new /list(n)
	precip_rate = new /list(n)
	precip_kind = new /list(n)
	soil_moisture = new /list(n)
	water_frac = new /list(n)
	elevation = new /list(n)
	glaze_epoch = new /list(n)
	for (var/i in 1 to n)
		temp_c[i] = 20
		dew_c[i] = 10
		pressure_hpa[i] = ENV_WEATHER_SEA_LEVEL_HPA
		cloud[i] = 0
		wind_x[i] = 0
		wind_y[i] = 0
		precip_rate[i] = 0
		precip_kind[i] = ENV_PRECIP_NONE
		soil_moisture[i] = 0
		water_frac[i] = 0
		elevation[i] = 0
		glaze_epoch[i] = 0
	survey_cursor = 1
	survey_done = FALSE
	step_cursor = 1
	steps = 0
	glaze_cells_active = 0

/// Maps 1-based coarse cell coordinates (cx, cy) to a flat 1D index (1..cols*rows).
/// Wraps cx periodically when wrap_x is TRUE; clamps otherwise.
/datum/env_field_grid/proc/index(cx, cy)
	if (cols <= 0 || rows <= 0)
		return 0
	var/ix = isnum(cx) ? round(cx) : 1
	var/iy = isnum(cy) ? round(cy) : 1
	if (wrap_x)
		ix = (((ix - 1) % cols) + cols) % cols + 1
	else
		ix = clamp(ix, 1, cols)
	iy = clamp(iy, 1, rows)
	return (iy - 1) * cols + ix

/// Maps 1-based world tile coordinates (x, y) to the containing coarse cell's flat 1D index.
/datum/env_field_grid/proc/cell_of(x, y)
	if (cols <= 0 || rows <= 0 || cell_size <= 0)
		return 0
	var/tx = isnum(x) ? x : 1
	var/ty = isnum(y) ? y : 1
	var/cx = round((tx - 1) / cell_size) + 1
	var/cy = round((ty - 1) / cell_size) + 1
	return index(cx, cy)

/// Resets the survey cursor so the next survey_slice() calls re-seed all cells from hooks.
/datum/env_field_grid/proc/reset_survey()
	survey_cursor = 1
	survey_done = FALSE

/// TRUE when precipitation at cell idx actively deposits surface ice glaze.
/datum/env_field_grid/proc/_cell_deposits_glaze(idx)
	var/pr = precip_rate[idx]
	if (pr <= 0.05)
		return FALSE
	var/pk = precip_kind[idx]
	if (pk == ENV_PRECIP_FREEZING_RAIN)
		return TRUE
	if ((pk == ENV_PRECIP_RAIN || pk == ENV_PRECIP_DRIZZLE || pk == ENV_PRECIP_SLEET) && temp_c[idx] <= 0)
		return TRUE
	return FALSE

/// Recomputes glaze_cells_active from glaze_epoch across all cells.
/datum/env_field_grid/proc/_recount_glaze()
	var/total = cols * rows
	var/active = 0
	if (islist(glaze_epoch) && glaze_epoch.len >= total)
		for (var/i in 1 to total)
			if (glaze_epoch[i] > 0)
				active++
	glaze_cells_active = active
	return active

/// Incrementally surveys up to budget cells from core_hooks().env_weather_cell_target().
/// Returns the number of cells surveyed in this slice (0 once survey_done is TRUE).
/datum/env_field_grid/proc/survey_slice(budget = ENV_WEATHER_SURVEY_BUDGET)
	var/total = cols * rows
	if (survey_done || total <= 0)
		survey_done = TRUE
		return 0
	var/limit = (isnum(budget) && budget >= 1) ? round(budget) : ENV_WEATHER_SURVEY_BUDGET
	var/datum/core_hooks/hooks = core_hooks()
	var/processed = 0
	if (survey_cursor < 1)
		survey_cursor = 1
	while (processed < limit && survey_cursor <= total)
		var/idx = survey_cursor
		var/cx = ((idx - 1) % cols) + 1
		var/cy = round((idx - 1) / cols) + 1
		var/list/target = hooks.env_weather_cell_target(cx, cy, z, cell_size)
		if (islist(target))
			if (isnum(target["temp_c"]))
				temp_c[idx] = clamp(target["temp_c"], ENV_WEATHER_MIN_TEMP_C, ENV_WEATHER_MAX_TEMP_C)
			if (isnum(target["dew_c"]))
				dew_c[idx] = clamp(target["dew_c"], ENV_WEATHER_MIN_TEMP_C, temp_c[idx])
			else if (dew_c[idx] > temp_c[idx])
				dew_c[idx] = temp_c[idx]
			if (isnum(target["pressure_hpa"]))
				pressure_hpa[idx] = clamp(target["pressure_hpa"], ENV_WEATHER_MIN_HPA, ENV_WEATHER_MAX_HPA)
			if (isnum(target["cloud"]))
				cloud[idx] = clamp(target["cloud"], 0, 1)
			if (isnum(target["wind_x"]))
				wind_x[idx] = clamp(target["wind_x"], -ENV_WEATHER_MAX_WIND, ENV_WEATHER_MAX_WIND)
			if (isnum(target["wind_y"]))
				wind_y[idx] = clamp(target["wind_y"], -ENV_WEATHER_MAX_WIND, ENV_WEATHER_MAX_WIND)
			if (isnum(target["precip_rate"]))
				precip_rate[idx] = clamp(target["precip_rate"], 0, 1)
			if (isnum(target["precip_kind"]))
				precip_kind[idx] = clamp(round(target["precip_kind"]), ENV_PRECIP_NONE, ENV_PRECIP_SANDSTORM)
			if (isnum(target["soil_moisture"]))
				soil_moisture[idx] = clamp(target["soil_moisture"], 0, 1)
			if (isnum(target["water_frac"]))
				water_frac[idx] = clamp(target["water_frac"], 0, 1)
			if (isnum(target["elevation"]))
				elevation[idx] = target["elevation"]
			if (isnum(target["glaze_epoch"]))
				glaze_epoch[idx] = max(0, round(target["glaze_epoch"]))
			else if (_cell_deposits_glaze(idx))
				glaze_epoch[idx] = max(1, steps + 1)
		survey_cursor++
		processed++
	if (survey_cursor > total)
		survey_done = TRUE
		_recount_glaze()
	return processed

/// Advances up to budget cells over dt seconds: target relaxation, wrap_x-aware smoothing,
/// geostrophic pressure-gradient wind blend, soil moisture wetting/drying, and glaze updates.
/// Returns the number of cells stepped in this slice.
/datum/env_field_grid/proc/step_slice(dt = 2, budget = ENV_WEATHER_STEP_BUDGET)
	var/total = cols * rows
	if (total <= 0)
		return 0
	var/step_dt = (isnum(dt) && dt > 0) ? dt : 2
	var/limit = (isnum(budget) && budget >= 1) ? min(round(budget), total) : min(ENV_WEATHER_STEP_BUDGET, total)
	var/a_temp = clamp(ENV_WEATHER_TEMP_RATE * step_dt, 0, 1)
	var/a_dew = clamp(ENV_WEATHER_DEW_RATE * step_dt, 0, 1)
	var/a_press = clamp(ENV_WEATHER_PRESSURE_RATE * step_dt, 0, 1)
	var/a_cloud = clamp(ENV_WEATHER_CLOUD_RATE * step_dt, 0, 1)
	var/a_wind = clamp(ENV_WEATHER_WIND_RATE * step_dt, 0, 1)
	var/a_precip = clamp(ENV_WEATHER_PRECIP_RATE_RELAX * step_dt, 0, 1)
	var/smooth_t = min(ENV_WEATHER_SMOOTH_CAP, a_temp * 0.25)
	var/smooth_p = min(ENV_WEATHER_SMOOTH_CAP, a_press * 0.25)
	var/multi_cell = (cols > 1 || rows > 1)
	var/datum/core_hooks/hooks = core_hooks()
	var/processed = 0

	if (step_cursor < 1 || step_cursor > total)
		step_cursor = 1

	while (processed < limit)
		var/idx = step_cursor
		var/cx = ((idx - 1) % cols) + 1
		var/cy = round((idx - 1) / cols) + 1
#ifdef CORE_HAS_SPARSE_ATLAS
		if (!sparse_atlas_should_step_cell(z, cx, cy, cell_size, steps))
			step_cursor++
			processed++
			if (step_cursor > total)
				step_cursor = 1
				steps++
				break
			continue
#endif
		var/i_w = index(cx - 1, cy)
		var/i_e = index(cx + 1, cy)
		var/i_s = index(cx, cy - 1)
		var/i_n = index(cx, cy + 1)

		var/list/target = hooks.env_weather_cell_target(cx, cy, z, cell_size)
		var/has_target = islist(target)

		// 1. Temperature relaxation + mild wrap_x-aware spatial smoothing.
		var/cur_t = temp_c[idx]
		if (multi_cell)
			var/nbr_t = (temp_c[i_w] + temp_c[i_e] + temp_c[i_s] + temp_c[i_n]) * 0.25
			cur_t += (nbr_t - cur_t) * smooth_t
		if (has_target && isnum(target["temp_c"]))
			var/tgt_t = clamp(target["temp_c"], ENV_WEATHER_MIN_TEMP_C, ENV_WEATHER_MAX_TEMP_C)
			cur_t += (tgt_t - cur_t) * a_temp
		temp_c[idx] = clamp(cur_t, ENV_WEATHER_MIN_TEMP_C, ENV_WEATHER_MAX_TEMP_C)

		// 2. Dew point relaxation (never exceeds air temperature).
		var/cur_d = dew_c[idx]
		if (has_target && isnum(target["dew_c"]))
			var/tgt_d = clamp(target["dew_c"], ENV_WEATHER_MIN_TEMP_C, ENV_WEATHER_MAX_TEMP_C)
			cur_d += (tgt_d - cur_d) * a_dew
		dew_c[idx] = clamp(cur_d, ENV_WEATHER_MIN_TEMP_C, temp_c[idx])

		// 3. Pressure relaxation + wrap_x-aware smoothing.
		var/cur_p = pressure_hpa[idx]
		if (multi_cell)
			var/nbr_p = (pressure_hpa[i_w] + pressure_hpa[i_e] + pressure_hpa[i_s] + pressure_hpa[i_n]) * 0.25
			cur_p += (nbr_p - cur_p) * smooth_p
		if (has_target && isnum(target["pressure_hpa"]))
			var/tgt_p = clamp(target["pressure_hpa"], ENV_WEATHER_MIN_HPA, ENV_WEATHER_MAX_HPA)
			cur_p += (tgt_p - cur_p) * a_press
		pressure_hpa[idx] = clamp(cur_p, ENV_WEATHER_MIN_HPA, ENV_WEATHER_MAX_HPA)

		// 4. Cloud cover relaxation.
		var/cur_c = cloud[idx]
		if (has_target && isnum(target["cloud"]))
			cur_c += (clamp(target["cloud"], 0, 1) - cur_c) * a_cloud
		cloud[idx] = clamp(cur_c, 0, 1)

		// 5. Surface terrain scalars (if updated by hook).
		if (has_target)
			if (isnum(target["water_frac"]))
				water_frac[idx] = clamp(target["water_frac"], 0, 1)
			if (isnum(target["elevation"]))
				elevation[idx] = target["elevation"]

		// 6. Precipitation rate and kind.
		var/cur_pr = precip_rate[idx]
		if (has_target && isnum(target["precip_rate"]))
			cur_pr += (clamp(target["precip_rate"], 0, 1) - cur_pr) * a_precip
		if (cur_pr < 0.001)
			cur_pr = 0
		precip_rate[idx] = clamp(cur_pr, 0, 1)
		if (has_target && isnum(target["precip_kind"]))
			precip_kind[idx] = clamp(round(target["precip_kind"]), ENV_PRECIP_NONE, ENV_PRECIP_SANDSTORM)
		else if (precip_rate[idx] <= 0)
			precip_kind[idx] = ENV_PRECIP_NONE

		// 7. Geostrophic / pressure-gradient wind blended with target wind.
		var/dp_dx = (pressure_hpa[i_e] - pressure_hpa[i_w]) * 0.5
		var/dp_dy = (pressure_hpa[i_n] - pressure_hpa[i_s]) * 0.5
		var/geo_wx = (-dp_dx * 0.7 - dp_dy * 0.3) * ENV_WEATHER_GEO_SCALE
		var/geo_wy = (-dp_dy * 0.7 + dp_dx * 0.3) * ENV_WEATHER_GEO_SCALE
		var/base_wx = (has_target && isnum(target["wind_x"])) ? target["wind_x"] : wind_x[idx]
		var/base_wy = (has_target && isnum(target["wind_y"])) ? target["wind_y"] : wind_y[idx]
		var/goal_wx = clamp(base_wx + geo_wx, -ENV_WEATHER_MAX_WIND, ENV_WEATHER_MAX_WIND)
		var/goal_wy = clamp(base_wy + geo_wy, -ENV_WEATHER_MAX_WIND, ENV_WEATHER_MAX_WIND)
		wind_x[idx] = clamp(wind_x[idx] + (goal_wx - wind_x[idx]) * a_wind, -ENV_WEATHER_MAX_WIND, ENV_WEATHER_MAX_WIND)
		wind_y[idx] = clamp(wind_y[idx] + (goal_wy - wind_y[idx]) * a_wind, -ENV_WEATHER_MAX_WIND, ENV_WEATHER_MAX_WIND)

		// 8. Soil moisture wetting (wet precip only; dry sandstorms do not wet) and
		// solar/wind/temperature evaporation drying curve, clamped 0..1.
		var/wet_factor = 0
		var/pk = precip_kind[idx]
		var/pr = precip_rate[idx]
		if (pr > 0)
			switch (pk)
				if (ENV_PRECIP_RAIN)
					wet_factor = 1.0
				if (ENV_PRECIP_FREEZING_RAIN)
					wet_factor = 0.8
				if (ENV_PRECIP_SLEET)
					wet_factor = 0.7
				if (ENV_PRECIP_DRIZZLE)
					wet_factor = 0.55
				if (ENV_PRECIP_SNOW)
					if (temp_c[idx] > 0)
						wet_factor = 0.2
		var/wet_delta = ENV_WEATHER_SOIL_WET_RAIN * pr * wet_factor * step_dt
		var/dry_delta = 0
		if (soil_moisture[idx] > 0 || wet_delta > 0)
			var/temp_factor = clamp((temp_c[idx] + 5) / 25, 0.1, 2.5)
			var/sun_factor = 0.4 + 0.9 * (1 - cloud[idx])
			var/wind_spd = sqrt(wind_x[idx] * wind_x[idx] + wind_y[idx] * wind_y[idx])
			var/wind_factor = 1.0 + clamp(wind_spd * 0.05, 0, 1.5)
			var/dew_spread = max(0, temp_c[idx] - dew_c[idx])
			var/humid_factor = 0.5 + 0.5 * clamp(dew_spread / 10, 0, 1)
			dry_delta = ENV_WEATHER_SOIL_DRY_BASE * temp_factor * sun_factor * wind_factor * humid_factor * step_dt
		soil_moisture[idx] = clamp(soil_moisture[idx] + wet_delta - dry_delta, 0, 1)

		// 9. Surface glaze epoch & active glaze cell counter.
		var/was_glazed = glaze_epoch[idx] > 0
		if (_cell_deposits_glaze(idx))
			if (!was_glazed)
				glaze_epoch[idx] = max(1, steps + 1)
		else if (was_glazed && temp_c[idx] > ENV_WEATHER_GLAZE_THAW_C)
			glaze_epoch[idx] = 0
		var/is_glazed = glaze_epoch[idx] > 0
		if (is_glazed && !was_glazed)
			glaze_cells_active++
		else if (!is_glazed && was_glazed)
			glaze_cells_active = max(0, glaze_cells_active - 1)

		step_cursor++
		processed++
		if (step_cursor > total)
			step_cursor = 1
			steps++
			break

	return processed

/// Bilinearly interpolates flat scalar list field at 1-based world coordinates (x, y).
/// Respects wrap_x periodically along the east-west axis and clamps along north-south.
/datum/env_field_grid/proc/bilinear(list/field, x, y)
	if (!islist(field) || cols <= 0 || rows <= 0 || cell_size <= 0)
		return 0
	var/total = cols * rows
	if (field.len < total)
		return 0
	var/wx = isnum(x) ? x : 1
	var/wy = isnum(y) ? y : 1
	var/fx = (wx - 0.5) / cell_size + 0.5
	if (wrap_x)
		var/shifted = fx - 1
		var/turns = round(shifted / cols)
		shifted -= turns * cols
		if (shifted < 0)
			shifted += cols
		else if (shifted >= cols)
			shifted -= cols
		fx = shifted + 1
	else
		fx = clamp(fx, 1, cols)
	var/fy = clamp((wy - 0.5) / cell_size + 0.5, 1, rows)
	var/cx0 = round(fx)
	var/cy0 = round(fy)
	var/ux = clamp(fx - cx0, 0, 1)
	var/uy = clamp(fy - cy0, 0, 1)
	var/cx1 = cx0 + 1
	var/cy1 = min(rows, cy0 + 1)
	var/v00 = field[index(cx0, cy0)]
	var/v10 = field[index(cx1, cy0)]
	var/v01 = field[index(cx0, cy1)]
	var/v11 = field[index(cx1, cy1)]
	var/bot = v00 + (v10 - v00) * ux
	var/top = v01 + (v11 - v01) * ux
	return bot + (top - bot) * uy

/// Returns bilinearly interpolated dry-bulb air temperature in degrees Celsius at (x, y).
/datum/env_field_grid/proc/temp_at(x, y)
	return bilinear(temp_c, x, y)

/// Returns bilinearly interpolated atmospheric pressure in hPa at (x, y).
/datum/env_field_grid/proc/pressure_hpa_at(x, y)
	return bilinear(pressure_hpa, x, y)

/// Returns bilinearly interpolated surface soil moisture fraction (0..1) at (x, y).
/datum/env_field_grid/proc/soil_moisture_at(x, y)
	return clamp(bilinear(soil_moisture, x, y), 0, 1)

/// Returns bilinearly interpolated surface wind vector at (x, y) as list("x" = wx, "y" = wy).
/datum/env_field_grid/proc/wind_at(x, y)
	if (cols <= 0 || rows <= 0 || cell_size <= 0)
		return list("x" = 0, "y" = 0)
	var/total = cols * rows
	var/wx_in = isnum(x) ? x : 1
	var/wy_in = isnum(y) ? y : 1
	var/fx = (wx_in - 0.5) / cell_size + 0.5
	if (wrap_x)
		var/shifted = fx - 1
		var/turns = round(shifted / cols)
		shifted -= turns * cols
		if (shifted < 0)
			shifted += cols
		else if (shifted >= cols)
			shifted -= cols
		fx = shifted + 1
	else
		fx = clamp(fx, 1, cols)
	var/fy = clamp((wy_in - 0.5) / cell_size + 0.5, 1, rows)
	var/cx0 = round(fx)
	var/cy0 = round(fy)
	var/ux = clamp(fx - cx0, 0, 1)
	var/uy = clamp(fy - cy0, 0, 1)
	var/cx1 = cx0 + 1
	var/cy1 = min(rows, cy0 + 1)
	var/i00 = index(cx0, cy0)
	var/i10 = index(cx1, cy0)
	var/i01 = index(cx0, cy1)
	var/i11 = index(cx1, cy1)
	var/omx = 1 - ux
	var/omy = 1 - uy
	var/w00 = omx * omy
	var/w10 = ux * omy
	var/w01 = omx * uy
	var/w11 = ux * uy
	var/wx = (islist(wind_x) && wind_x.len >= total) ? (wind_x[i00] * w00 + wind_x[i10] * w10 + wind_x[i01] * w01 + wind_x[i11] * w11) : 0
	var/wy = (islist(wind_y) && wind_y.len >= total) ? (wind_y[i00] * w00 + wind_y[i10] * w10 + wind_y[i01] * w01 + wind_y[i11] * w11) : 0
	return list(
		"x" = wx,
		"y" = wy,
	)

/// Returns bilinearly interpolated surface wind speed at (x, y) without allocating a list.
/datum/env_field_grid/proc/wind_speed_at(x, y)
	if (cols <= 0 || rows <= 0 || cell_size <= 0)
		return 0
	var/total = cols * rows
	if (!islist(wind_x) || wind_x.len < total || !islist(wind_y) || wind_y.len < total)
		var/wx_only = islist(wind_x) && wind_x.len >= total ? bilinear(wind_x, x, y) : 0
		var/wy_only = islist(wind_y) && wind_y.len >= total ? bilinear(wind_y, x, y) : 0
		return sqrt(wx_only * wx_only + wy_only * wy_only)
	var/wx_in = isnum(x) ? x : 1
	var/wy_in = isnum(y) ? y : 1
	var/fx = (wx_in - 0.5) / cell_size + 0.5
	if (wrap_x)
		var/shifted = fx - 1
		var/turns = round(shifted / cols)
		shifted -= turns * cols
		if (shifted < 0)
			shifted += cols
		else if (shifted >= cols)
			shifted -= cols
		fx = shifted + 1
	else
		fx = clamp(fx, 1, cols)
	var/fy = clamp((wy_in - 0.5) / cell_size + 0.5, 1, rows)
	var/cx0 = round(fx)
	var/cy0 = round(fy)
	var/ux = clamp(fx - cx0, 0, 1)
	var/uy = clamp(fy - cy0, 0, 1)
	var/cx1 = cx0 + 1
	var/cy1 = min(rows, cy0 + 1)
	var/i00 = index(cx0, cy0)
	var/i10 = index(cx1, cy0)
	var/i01 = index(cx0, cy1)
	var/i11 = index(cx1, cy1)
	var/omx = 1 - ux
	var/omy = 1 - uy
	var/w00 = omx * omy
	var/w10 = ux * omy
	var/w01 = omx * uy
	var/w11 = ux * uy
	var/wx = wind_x[i00] * w00 + wind_x[i10] * w10 + wind_x[i01] * w01 + wind_x[i11] * w11
	var/wy = wind_y[i00] * w00 + wind_y[i10] * w10 + wind_y[i01] * w01 + wind_y[i11] * w11
	return sqrt(wx * wx + wy * wy)

/// TRUE when the cell covering (x, y) currently holds surface ice glaze. Short-circuits in O(1) when none are active.
/datum/env_field_grid/proc/is_glazed_at(x, y)
	if (!glaze_cells_active)
		return FALSE
	var/idx = cell_of(x, y)
	return (idx && islist(glaze_epoch) && idx <= glaze_epoch.len && glaze_epoch[idx] > 0) ? TRUE : FALSE

/// Samples all atmospheric fields at 1-based world coordinates (x, y).
/// Continuous fields share one set of bilinear corner indices and weights; discrete precip_kind and glaze_epoch use the local cell.
/datum/env_field_grid/proc/sample_at(x, y)
	if (cols <= 0 || rows <= 0 || cell_size <= 0)
		return list(
			"temp_c" = 0,
			"dew_c" = 0,
			"pressure_hpa" = 0,
			"pressure_kpa" = 0,
			"cloud" = 0,
			"wind_x" = 0,
			"wind_y" = 0,
			"precip_rate" = 0,
			"precip_kind" = ENV_PRECIP_NONE,
			"soil_moisture" = 0,
			"water_frac" = 0,
			"elevation" = 0,
			"glaze_epoch" = 0,
		)
	var/total = cols * rows
	var/idx = cell_of(x, y)
	var/wx_in = isnum(x) ? x : 1
	var/wy_in = isnum(y) ? y : 1
	var/fx = (wx_in - 0.5) / cell_size + 0.5
	if (wrap_x)
		var/shifted = fx - 1
		var/turns = round(shifted / cols)
		shifted -= turns * cols
		if (shifted < 0)
			shifted += cols
		else if (shifted >= cols)
			shifted -= cols
		fx = shifted + 1
	else
		fx = clamp(fx, 1, cols)
	var/fy = clamp((wy_in - 0.5) / cell_size + 0.5, 1, rows)
	var/cx0 = round(fx)
	var/cy0 = round(fy)
	var/ux = clamp(fx - cx0, 0, 1)
	var/uy = clamp(fy - cy0, 0, 1)
	var/cx1 = cx0 + 1
	var/cy1 = min(rows, cy0 + 1)
	var/i00 = index(cx0, cy0)
	var/i10 = index(cx1, cy0)
	var/i01 = index(cx0, cy1)
	var/i11 = index(cx1, cy1)
	var/omx = 1 - ux
	var/omy = 1 - uy
	var/w00 = omx * omy
	var/w10 = ux * omy
	var/w01 = omx * uy
	var/w11 = ux * uy
	var/t_val = (islist(temp_c) && temp_c.len >= total) ? (temp_c[i00] * w00 + temp_c[i10] * w10 + temp_c[i01] * w01 + temp_c[i11] * w11) : 0
	var/d_val = (islist(dew_c) && dew_c.len >= total) ? (dew_c[i00] * w00 + dew_c[i10] * w10 + dew_c[i01] * w01 + dew_c[i11] * w11) : 0
	var/p_hpa = (islist(pressure_hpa) && pressure_hpa.len >= total) ? (pressure_hpa[i00] * w00 + pressure_hpa[i10] * w10 + pressure_hpa[i01] * w01 + pressure_hpa[i11] * w11) : 0
	var/c_val = (islist(cloud) && cloud.len >= total) ? clamp(cloud[i00] * w00 + cloud[i10] * w10 + cloud[i01] * w01 + cloud[i11] * w11, 0, 1) : 0
	var/wx_val = (islist(wind_x) && wind_x.len >= total) ? (wind_x[i00] * w00 + wind_x[i10] * w10 + wind_x[i01] * w01 + wind_x[i11] * w11) : 0
	var/wy_val = (islist(wind_y) && wind_y.len >= total) ? (wind_y[i00] * w00 + wind_y[i10] * w10 + wind_y[i01] * w01 + wind_y[i11] * w11) : 0
	var/pr_val = (islist(precip_rate) && precip_rate.len >= total) ? clamp(precip_rate[i00] * w00 + precip_rate[i10] * w10 + precip_rate[i01] * w01 + precip_rate[i11] * w11, 0, 1) : 0
	var/sm_val = (islist(soil_moisture) && soil_moisture.len >= total) ? clamp(soil_moisture[i00] * w00 + soil_moisture[i10] * w10 + soil_moisture[i01] * w01 + soil_moisture[i11] * w11, 0, 1) : 0
	var/wf_val = (islist(water_frac) && water_frac.len >= total) ? clamp(water_frac[i00] * w00 + water_frac[i10] * w10 + water_frac[i01] * w01 + water_frac[i11] * w11, 0, 1) : 0
	var/el_val = (islist(elevation) && elevation.len >= total) ? (elevation[i00] * w00 + elevation[i10] * w10 + elevation[i01] * w01 + elevation[i11] * w11) : 0
	return list(
		"temp_c" = t_val,
		"dew_c" = d_val,
		"pressure_hpa" = p_hpa,
		"pressure_kpa" = p_hpa / 10,
		"cloud" = c_val,
		"wind_x" = wx_val,
		"wind_y" = wy_val,
		"precip_rate" = pr_val,
		"precip_kind" = idx ? precip_kind[idx] : ENV_PRECIP_NONE,
		"soil_moisture" = sm_val,
		"water_frac" = wf_val,
		"elevation" = el_val,
		"glaze_epoch" = idx ? glaze_epoch[idx] : 0,
	)

/// Helper to restore a flat scalar list safely with optional clamping and rounding.
/datum/env_field_grid/proc/_restore_list(list/dst, list/src_list, min_val = null, max_val = null, do_round = FALSE)
	if (!islist(dst) || !islist(src_list))
		return
	var/n = min(dst.len, src_list.len)
	for (var/i in 1 to n)
		var/val = src_list[i]
		if (!isnum(val))
			continue
		if (do_round)
			val = round(val)
		if (isnum(min_val) && val < min_val)
			val = min_val
		if (isnum(max_val) && val > max_val)
			val = max_val
		dst[i] = val

/// Pure-scalar serialization (zero datum references, zero world.time) suitable for JSON persistence.
/datum/env_field_grid/proc/to_list()
	return list(
		"schema" = ENV_WEATHER_SCHEMA_VERSION,
		"z" = z,
		"cols" = cols,
		"rows" = rows,
		"cell_size" = cell_size,
		"wrap_x" = wrap_x ? TRUE : FALSE,
		"survey_cursor" = survey_cursor,
		"survey_done" = survey_done ? TRUE : FALSE,
		"step_cursor" = step_cursor,
		"steps" = steps,
		"glaze_cells_active" = glaze_cells_active,
		"temp_c" = temp_c ? temp_c.Copy() : list(),
		"dew_c" = dew_c ? dew_c.Copy() : list(),
		"pressure_hpa" = pressure_hpa ? pressure_hpa.Copy() : list(),
		"cloud" = cloud ? cloud.Copy() : list(),
		"wind_x" = wind_x ? wind_x.Copy() : list(),
		"wind_y" = wind_y ? wind_y.Copy() : list(),
		"precip_rate" = precip_rate ? precip_rate.Copy() : list(),
		"precip_kind" = precip_kind ? precip_kind.Copy() : list(),
		"soil_moisture" = soil_moisture ? soil_moisture.Copy() : list(),
		"water_frac" = water_frac ? water_frac.Copy() : list(),
		"elevation" = elevation ? elevation.Copy() : list(),
		"glaze_epoch" = glaze_epoch ? glaze_epoch.Copy() : list(),
	)

/// Restores pure-scalar state produced by to_list(). Returns TRUE on valid input.
/datum/env_field_grid/proc/from_list(list/data)
	if (!islist(data))
		return FALSE
	if (isnum(data["schema"]) && round(data["schema"]) != ENV_WEATHER_SCHEMA_VERSION)
		return FALSE
	var/new_cols = isnum(data["cols"]) ? max(1, round(data["cols"])) : cols
	var/new_rows = isnum(data["rows"]) ? max(1, round(data["rows"])) : rows
	var/new_csize = isnum(data["cell_size"]) ? max(1, round(data["cell_size"])) : cell_size
	var/new_z = isnum(data["z"]) ? max(1, round(data["z"])) : z
	cols = new_cols
	rows = new_rows
	cell_size = new_csize
	z = new_z
	if (!isnull(data["wrap_x"]))
		wrap_x = data["wrap_x"] ? TRUE : FALSE
	var/total = cols * rows
	_allocate_fields(total)
	if (isnum(data["survey_cursor"]))
		survey_cursor = clamp(round(data["survey_cursor"]), 1, total + 1)
	if (!isnull(data["survey_done"]))
		survey_done = data["survey_done"] ? TRUE : FALSE
	if (isnum(data["step_cursor"]))
		step_cursor = clamp(round(data["step_cursor"]), 1, total)
	if (isnum(data["steps"]))
		steps = max(0, round(data["steps"]))
	_restore_list(temp_c, data["temp_c"], ENV_WEATHER_MIN_TEMP_C, ENV_WEATHER_MAX_TEMP_C)
	_restore_list(dew_c, data["dew_c"], ENV_WEATHER_MIN_TEMP_C, ENV_WEATHER_MAX_TEMP_C)
	_restore_list(pressure_hpa, data["pressure_hpa"], ENV_WEATHER_MIN_HPA, ENV_WEATHER_MAX_HPA)
	_restore_list(cloud, data["cloud"], 0, 1)
	_restore_list(wind_x, data["wind_x"], -ENV_WEATHER_MAX_WIND, ENV_WEATHER_MAX_WIND)
	_restore_list(wind_y, data["wind_y"], -ENV_WEATHER_MAX_WIND, ENV_WEATHER_MAX_WIND)
	_restore_list(precip_rate, data["precip_rate"], 0, 1)
	_restore_list(precip_kind, data["precip_kind"], ENV_PRECIP_NONE, ENV_PRECIP_SANDSTORM, TRUE)
	_restore_list(soil_moisture, data["soil_moisture"], 0, 1)
	_restore_list(water_frac, data["water_frac"], 0, 1)
	_restore_list(elevation, data["elevation"])
	_restore_list(glaze_epoch, data["glaze_epoch"], 0, null, TRUE)
	for (var/i in 1 to total)
		if (dew_c[i] > temp_c[i])
			dew_c[i] = temp_c[i]
	_recount_glaze()
	return TRUE

#undef ENV_WEATHER_MIN_TEMP_C
#undef ENV_WEATHER_MAX_TEMP_C
#undef ENV_WEATHER_MAX_WIND
#undef ENV_WEATHER_WIND_RATE
#undef ENV_WEATHER_PRECIP_RATE_RELAX
#undef ENV_WEATHER_GEO_SCALE
#undef ENV_WEATHER_SMOOTH_CAP
#undef ENV_WEATHER_GLAZE_THAW_C
