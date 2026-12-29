// Resumable coarse 2D ocean dynamics grid (/datum/env_ocean_grid).
// Solves geographic basin currents + Ekman wind drift, fetch/duration wave build-up,
// wrap_x-aware E-W periodic upwind swell advection, lee-shore wave sheltering,
// calm decay, and barometric + sustained onshore wind storm surge using flat 1D scalar lists.

// File-local physical solver constants (undef'd at EOF).
#define ENV_OCEAN_EKMAN_COS 0.866025
#define ENV_OCEAN_EKMAN_SIN 0.5
#define ENV_OCEAN_PM_COEFF 0.0246
#define ENV_OCEAN_WIND_SURGE_COEFF 0.004
#define ENV_OCEAN_MIN_SURGE_M -0.5

/datum/env_ocean_grid
	var/z = 1
	var/cols = 0
	var/rows = 0
	var/cell_size = ENV_OCEAN_CELL_SIZE
	var/wrap_x = FALSE
	var/survey_cursor = 1
	var/survey_done = FALSE
	var/step_cursor = 1
	var/active_ocean_cells = 0
	var/steps = 0
	// Flat 1D scalar lists (length = cols * rows; allocated in New / _allocate).
	var/list/water_frac = null
	var/list/base_cx = null
	var/list/base_cy = null
	var/list/cur_x = null
	var/list/cur_y = null
	var/list/wave_h = null
	var/list/wave_period = null
	var/list/swell_x = null
	var/list/swell_y = null
	var/list/surge_m = null
	// Scratch scalar registers reused per cell during step_slice (zero hot-loop allocations).
	var/tmp/_tmp_wx = 0
	var/tmp/_tmp_wy = 0
	var/tmp/_tmp_pressure = ENV_OCEAN_REF_PRESSURE_HPA
	var/tmp/_sweep_active = 0

/datum/env_ocean_grid/New(z_level = 1, csize = ENV_OCEAN_CELL_SIZE, grid_cols = 0, grid_rows = 0, do_wrap_x = null)
	..()
	z = isnum(z_level) ? max(1, round(z_level)) : 1
	cell_size = (isnum(csize) && csize >= 1) ? round(csize) : ENV_OCEAN_CELL_SIZE
	var/c = (isnum(grid_cols) && grid_cols >= 1) ? round(grid_cols) : max(1, round((max(1, world.maxx) + cell_size - 1) / cell_size))
	var/r = (isnum(grid_rows) && grid_rows >= 1) ? round(grid_rows) : max(1, round((max(1, world.maxy) + cell_size - 1) / cell_size))
	if (isnull(do_wrap_x))
		wrap_x = core_hooks().env_ocean_wrap_x(z) ? TRUE : FALSE
	else
		wrap_x = do_wrap_x ? TRUE : FALSE
	_allocate(c, r)

/datum/env_ocean_grid/Destroy(force = FALSE)
	if (SSenv_ocean && !QDELETED(SSenv_ocean) && SSenv_ocean.grids && SSenv_ocean.grids["[z]"] == src)
		LAZYREMOVE(SSenv_ocean.grids, "[z]")
	water_frac = null
	base_cx = null
	base_cy = null
	cur_x = null
	cur_y = null
	wave_h = null
	wave_period = null
	swell_x = null
	swell_y = null
	surge_m = null
	active_ocean_cells = 0
	return ..()

/// Allocates zeroed flat 1D scalar lists of size new_cols * new_rows and resets cursors.
/datum/env_ocean_grid/proc/_allocate(new_cols, new_rows)
	cols = max(1, round(new_cols))
	rows = max(1, round(new_rows))
	var/total = cols * rows
	var/list/zeros = list()
	zeros.len = total
	for (var/i in 1 to total)
		zeros[i] = 0
	water_frac = zeros.Copy()
	base_cx = zeros.Copy()
	base_cy = zeros.Copy()
	cur_x = zeros.Copy()
	cur_y = zeros.Copy()
	wave_h = zeros.Copy()
	wave_period = zeros.Copy()
	swell_x = zeros.Copy()
	swell_y = zeros.Copy()
	surge_m = zeros.Copy()
	survey_cursor = 1
	survey_done = FALSE
	step_cursor = 1
	active_ocean_cells = 0
	steps = 0
	_sweep_active = 0

/// Resets survey progress so subsequent survey_slice() calls re-read geometry and basin currents.
/datum/env_ocean_grid/proc/reset_survey()
	survey_cursor = 1
	survey_done = FALSE
	active_ocean_cells = 0

/// Maps 1-based cell coordinates (cx, cy) to flat 1D list index (1..cols*rows), or 0 if out of bounds.
/// Wraps cx periodically across 1..cols when wrap_x is TRUE (circumpolar ocean shards).
/datum/env_ocean_grid/proc/index(cx, cy)
	if (cols <= 0 || rows <= 0 || !isnum(cx) || !isnum(cy))
		return 0
	var/ix = round(cx)
	var/iy = round(cy)
	if (iy < 1 || iy > rows)
		return 0
	if (wrap_x)
		ix = ((ix - 1) % cols) + 1
		if (ix < 1)
			ix += cols
	else if (ix < 1 || ix > cols)
		return 0
	return (iy - 1) * cols + ix

/// Maps 1-based tile coordinates (x, y) to the containing flat 1D cell index (1..cols*rows).
/datum/env_ocean_grid/proc/cell_of(x, y)
	if (cols <= 0 || rows <= 0)
		return 0
	var/tx = isnum(x) ? x : 1
	var/ty = isnum(y) ? y : 1
	var/cx = round((tx - 1) / cell_size) + 1
	var/cy = clamp(round((ty - 1) / cell_size) + 1, 1, rows)
	if (wrap_x)
		cx = ((cx - 1) % cols) + 1
		if (cx < 1)
			cx += cols
	else
		cx = clamp(cx, 1, cols)
	return (cy - 1) * cols + cx

/// Bilinearly interpolates flat scalar list field at 1-based tile coordinates (x, y).
/// Wraps horizontally across the E-W seam when wrap_x is TRUE; clamps at boundaries otherwise.
/datum/env_ocean_grid/proc/bilinear(list/field, x, y)
	if (!islist(field) || !length(field) || cols <= 0 || rows <= 0)
		return 0
	var/tx_in = isnum(x) ? x : 1
	var/ty_in = isnum(y) ? y : 1
	var/fx = (tx_in - 0.5) / cell_size + 0.5
	var/fy = clamp((ty_in - 0.5) / cell_size + 0.5, 1, rows)
	if (!wrap_x)
		fx = clamp(fx, 1, cols)
	var/cx0 = round(fx)
	if (cx0 > fx)
		cx0--
	var/cy0 = round(fy)
	if (cy0 > fy)
		cy0--
	var/tx = clamp(fx - cx0, 0, 1)
	var/ty = clamp(fy - cy0, 0, 1)
	var/cx1 = wrap_x ? (cx0 + 1) : min(cols, cx0 + 1)
	var/cy1 = min(rows, cy0 + 1)
	var/i00 = index(cx0, cy0)
	var/i10 = index(cx1, cy0)
	var/i01 = index(cx0, cy1)
	var/i11 = index(cx1, cy1)
	var/v00 = i00 ? field[i00] : 0
	var/v10 = i10 ? field[i10] : v00
	var/v01 = i01 ? field[i01] : v00
	var/v11 = i11 ? field[i11] : v10
	var/v0 = v00 + (v10 - v00) * tx
	var/v1 = v01 + (v11 - v01) * tx
	return v0 + (v1 - v0) * ty

/// Samples water_frac in cell-index space (fx, fy), returning fallback beyond non-wrapping edges.
/datum/env_ocean_grid/proc/_water_frac_at_cell(fx, fy, fallback)
	if (!water_frac || cols <= 0 || rows <= 0)
		return fallback
	var/cx0 = round(fx)
	if (cx0 > fx)
		cx0--
	var/cy0 = round(fy)
	if (cy0 > fy)
		cy0--
	var/tx = clamp(fx - cx0, 0, 1)
	var/ty = clamp(fy - cy0, 0, 1)
	var/i00 = index(cx0, cy0)
	var/i10 = index(cx0 + 1, cy0)
	var/i01 = index(cx0, cy0 + 1)
	var/i11 = index(cx0 + 1, cy0 + 1)
	var/v00 = i00 ? water_frac[i00] : fallback
	var/v10 = i10 ? water_frac[i10] : fallback
	var/v01 = i01 ? water_frac[i01] : fallback
	var/v11 = i11 ? water_frac[i11] : fallback
	var/v0 = v00 + (v10 - v00) * tx
	var/v1 = v01 + (v11 - v01) * tx
	return v0 + (v1 - v0) * ty

/// Extracts a 2D vector from either an associative list or a 2-element indexed list into _tmp_wx/_tmp_wy.
/datum/env_ocean_grid/proc/_parse_vec2(list/L)
	_tmp_wx = 0
	_tmp_wy = 0
	if (!islist(L) || !length(L))
		return FALSE
	var/vx = L["x"]
	var/vy = L["y"]
	if (!isnum(vx))
		vx = L["cx"]
	if (!isnum(vy))
		vy = L["cy"]
	if (!isnum(vx))
		vx = L["vx"]
	if (!isnum(vy))
		vy = L["vy"]
	if (!isnum(vx))
		vx = L["cur_x"]
	if (!isnum(vy))
		vy = L["cur_y"]
	if (!isnum(vx))
		vx = L["dx"]
	if (!isnum(vy))
		vy = L["dy"]
	if (!isnum(vx) && !isnum(vy) && length(L) >= 2 && isnum(L[1]) && isnum(L[2]))
		vx = L[1]
		vy = L[2]
	_tmp_wx = isnum(vx) ? vx : 0
	_tmp_wy = isnum(vy) ? vy : 0
	return TRUE

/// Reads local wind vector and barometric pressure (hPa) for cell (cx, cy) into scratch registers.
/// Uses env_ocean_wind_at() first, falling back to SSenv_weather when CORE_HAS_ENV_WEATHER is compiled.
/datum/env_ocean_grid/proc/_read_wind_and_pressure(cx, cy, datum/core_hooks/hooks)
	_tmp_wx = 0
	_tmp_wy = 0
	_tmp_pressure = null
#ifdef CORE_HAS_ENV_WEATHER
	var/has_wind = FALSE
#endif
	var/list/wdata = hooks.env_ocean_wind_at(cx, cy, z, cell_size)
	if (islist(wdata) && length(wdata))
		var/wx = wdata["wind_x"]
		var/wy = wdata["wind_y"]
		if (!isnum(wx))
			wx = wdata["wx"]
		if (!isnum(wy))
			wy = wdata["wy"]
		if (!isnum(wx))
			wx = wdata["x"]
		if (!isnum(wy))
			wy = wdata["y"]
		if (!isnum(wx))
			wx = wdata["vx"]
		if (!isnum(wy))
			wy = wdata["vy"]
		if (!isnum(wx))
			wx = wdata["dx"]
		if (!isnum(wy))
			wy = wdata["dy"]
		if (!isnum(wx) && !isnum(wy) && length(wdata) >= 2 && isnum(wdata[1]) && isnum(wdata[2]))
			wx = wdata[1]
			wy = wdata[2]
		if (isnum(wx) || isnum(wy))
			_tmp_wx = isnum(wx) ? wx : 0
			_tmp_wy = isnum(wy) ? wy : 0
#ifdef CORE_HAS_ENV_WEATHER
			has_wind = TRUE
#endif
		if (isnum(wdata["pressure_hpa"]) && wdata["pressure_hpa"] > 0)
			_tmp_pressure = wdata["pressure_hpa"]
		else if (isnum(wdata["pressure_kpa"]) && wdata["pressure_kpa"] > 0)
			_tmp_pressure = wdata["pressure_kpa"] * 10

#ifdef CORE_HAS_ENV_WEATHER
	if ((!has_wind || isnull(_tmp_pressure)) && SSenv_weather && !QDELETED(SSenv_weather))
		var/datum/env_field_grid/WG = env_weather_grid_for(z, FALSE)
		if (WG)
			var/tile_x = (cx - 0.5) * cell_size + 0.5
			var/tile_y = (cy - 0.5) * cell_size + 0.5
			if (isnull(_tmp_pressure))
				var/wp = WG.pressure_hpa_at(tile_x, tile_y)
				if (isnum(wp) && wp > 0)
					_tmp_pressure = wp
			if (!has_wind)
				var/list/ww = WG.wind_at(tile_x, tile_y)
				if (islist(ww))
					var/wwx = isnum(ww["x"]) ? ww["x"] : (isnum(ww["wind_x"]) ? ww["wind_x"] : (length(ww) >= 2 && isnum(ww[1]) ? ww[1] : 0))
					var/wwy = isnum(ww["y"]) ? ww["y"] : (isnum(ww["wind_y"]) ? ww["wind_y"] : (length(ww) >= 2 && isnum(ww[2]) ? ww[2] : 0))
					_tmp_wx = wwx
					_tmp_wy = wwy
#endif

	if (isnull(_tmp_pressure))
		_tmp_pressure = ENV_OCEAN_REF_PRESSURE_HPA

/// Resumably surveys up to budget cells via core_hooks(), populating water_frac and base currents.
/// Returns the number of cells surveyed in this slice (0 once survey_done is TRUE).
/datum/env_ocean_grid/proc/survey_slice(budget = ENV_OCEAN_STEP_BUDGET)
	if (survey_done || !water_frac || cols <= 0 || rows <= 0)
		return 0
	var/limit = (isnum(budget) && budget > 0) ? round(budget) : ENV_OCEAN_STEP_BUDGET
	var/total = cols * rows
	if (survey_cursor < 1)
		survey_cursor = 1
	var/datum/core_hooks/hooks = core_hooks()
	var/done = 0
	while (done < limit && survey_cursor <= total)
		var/idx = survey_cursor
		var/cx = ((idx - 1) % cols) + 1
		var/cy = round((idx - 1) / cols) + 1
		var/wf = hooks.env_ocean_cell_water_frac(cx, cy, z, cell_size)
		wf = isnum(wf) ? clamp(wf, 0, 1) : 0
		water_frac[idx] = wf
		if (wf > 0)
			active_ocean_cells++
			var/list/bc = hooks.env_ocean_base_current(cx, cy, z, cell_size)
			if (_parse_vec2(bc))
				var/bx = _tmp_wx
				var/by = _tmp_wy
				var/bspd = sqrt(bx * bx + by * by)
				if (bspd > ENV_OCEAN_MAX_CURRENT)
					var/bscale = ENV_OCEAN_MAX_CURRENT / bspd
					bx *= bscale
					by *= bscale
				base_cx[idx] = bx
				base_cy[idx] = by
				cur_x[idx] = bx
				cur_y[idx] = by
			else
				base_cx[idx] = 0
				base_cy[idx] = 0
				cur_x[idx] = 0
				cur_y[idx] = 0
		else
			base_cx[idx] = 0
			base_cy[idx] = 0
			cur_x[idx] = 0
			cur_y[idx] = 0
			wave_h[idx] = 0
			wave_period[idx] = 0
			swell_x[idx] = 0
			swell_y[idx] = 0
			surge_m[idx] = 0
		survey_cursor++
		done++
	if (survey_cursor > total)
		survey_done = TRUE
	return done

/// Advances one ocean grid cell over dt seconds: Ekman drift, upwind swell advection,
/// fetch/lee-shore wave build-up, calm decay, and inverted-barometer + onshore-wind surge.
/datum/env_ocean_grid/proc/_step_cell(cx, cy, idx, dt, datum/core_hooks/hooks)
	var/wf = water_frac[idx]
	if (wf <= 0)
		cur_x[idx] = 0
		cur_y[idx] = 0
		wave_h[idx] = 0
		wave_period[idx] = 0
		swell_x[idx] = 0
		swell_y[idx] = 0
		surge_m[idx] = 0
		return

	_sweep_active++
	_read_wind_and_pressure(cx, cy, hooks)
	var/wx = _tmp_wx
	var/wy = _tmp_wy
	var/pressure_hpa = _tmp_pressure
	var/wind_spd = sqrt(wx * wx + wy * wy)
	var/ux = 0
	var/uy = 0
	if (wind_spd > 0.001)
		ux = wx / wind_spd
		uy = wy / wind_spd

	// 1. Geographic base current + Ekman wind drift (30 deg clockwise deflection).
	var/ek_x = ENV_OCEAN_EKMAN_COEFF * (wx * ENV_OCEAN_EKMAN_COS + wy * ENV_OCEAN_EKMAN_SIN) * wf
	var/ek_y = ENV_OCEAN_EKMAN_COEFF * (-wx * ENV_OCEAN_EKMAN_SIN + wy * ENV_OCEAN_EKMAN_COS) * wf
	var/tcx = base_cx[idx] + ek_x
	var/tcy = base_cy[idx] + ek_y
	var/tspd = sqrt(tcx * tcx + tcy * tcy)
	if (tspd > ENV_OCEAN_MAX_CURRENT)
		var/tscale = ENV_OCEAN_MAX_CURRENT / tspd
		tcx *= tscale
		tcy *= tscale
	var/c_alpha = clamp(dt / (dt + 4), 0.1, 0.5)
	var/ncx = cur_x[idx] + (tcx - cur_x[idx]) * c_alpha
	var/ncy = cur_y[idx] + (tcy - cur_y[idx]) * c_alpha
	var/nspd = sqrt(ncx * ncx + ncy * ncy)
	if (nspd > ENV_OCEAN_MAX_CURRENT)
		var/nscale = ENV_OCEAN_MAX_CURRENT / nspd
		ncx *= nscale
		ncy *= nscale
	cur_x[idx] = ncx
	cur_y[idx] = ncy

	// 2. Donor-cell upwind swell advection across 4 neighbors (wrap_x-aware on E-W edges).
	var/w_in = 0
	var/h_acc = 0
	var/p_acc = 0
	var/sx_acc = 0
	var/sy_acc = 0

	var/iw = index(cx - 1, cy)
	if (iw && water_frac[iw] > 0 && wave_h[iw] > ENV_OCEAN_MIN_WAVE_H && swell_x[iw] > 0)
		var/sm_w = sqrt(swell_x[iw] * swell_x[iw] + swell_y[iw] * swell_y[iw])
		if (sm_w > 0.0001)
			var/ux_w = swell_x[iw] / sm_w
			var/uy_w = swell_y[iw] / sm_w
			var/ww_in = water_frac[iw] * ux_w
			w_in += ww_in
			h_acc += ww_in * wave_h[iw]
			p_acc += ww_in * wave_period[iw]
			sx_acc += ww_in * ux_w
			sy_acc += ww_in * uy_w

	var/ie = index(cx + 1, cy)
	if (ie && water_frac[ie] > 0 && wave_h[ie] > ENV_OCEAN_MIN_WAVE_H && swell_x[ie] < 0)
		var/sm_e = sqrt(swell_x[ie] * swell_x[ie] + swell_y[ie] * swell_y[ie])
		if (sm_e > 0.0001)
			var/ux_e = swell_x[ie] / sm_e
			var/uy_e = swell_y[ie] / sm_e
			var/we_in = water_frac[ie] * (-ux_e)
			w_in += we_in
			h_acc += we_in * wave_h[ie]
			p_acc += we_in * wave_period[ie]
			sx_acc += we_in * ux_e
			sy_acc += we_in * uy_e

	var/is = index(cx, cy - 1)
	if (is && water_frac[is] > 0 && wave_h[is] > ENV_OCEAN_MIN_WAVE_H && swell_y[is] > 0)
		var/sm_s = sqrt(swell_x[is] * swell_x[is] + swell_y[is] * swell_y[is])
		if (sm_s > 0.0001)
			var/ux_s = swell_x[is] / sm_s
			var/uy_s = swell_y[is] / sm_s
			var/ws_in = water_frac[is] * uy_s
			w_in += ws_in
			h_acc += ws_in * wave_h[is]
			p_acc += ws_in * wave_period[is]
			sx_acc += ws_in * ux_s
			sy_acc += ws_in * uy_s

	var/in_idx = index(cx, cy + 1)
	if (in_idx && water_frac[in_idx] > 0 && wave_h[in_idx] > ENV_OCEAN_MIN_WAVE_H && swell_y[in_idx] < 0)
		var/sm_n = sqrt(swell_x[in_idx] * swell_x[in_idx] + swell_y[in_idx] * swell_y[in_idx])
		if (sm_n > 0.0001)
			var/ux_n = swell_x[in_idx] / sm_n
			var/uy_n = swell_y[in_idx] / sm_n
			var/wn_in = water_frac[in_idx] * (-uy_n)
			w_in += wn_in
			h_acc += wn_in * wave_h[in_idx]
			p_acc += wn_in * wave_period[in_idx]
			sx_acc += wn_in * ux_n
			sy_acc += wn_in * uy_n

	var/h_self = wave_h[idx]
	var/p_self = wave_period[idx]
	var/sx_self = swell_x[idx]
	var/sy_self = swell_y[idx]
	var/h_adv = h_self
	var/p_adv = p_self
	var/sx_adv = sx_self
	var/sy_adv = sy_self

	if (w_in > 0)
		var/h_in = h_acc / w_in
		var/p_in = p_acc / w_in
		var/in_mag = sqrt(sx_acc * sx_acc + sy_acc * sy_acc)
		var/sx_in = in_mag > 0.0001 ? (sx_acc / in_mag) : 0
		var/sy_in = in_mag > 0.0001 ? (sy_acc / in_mag) : 0
		var/adv = clamp(ENV_OCEAN_SWELL_ADVECT * min(1, w_in) * (dt / 2), 0, 0.5)
		h_adv = h_self * (1 - adv) + h_in * adv
		if (h_adv > 0.0001)
			p_adv = (p_self * h_self * (1 - adv) + p_in * h_in * adv) / h_adv
			var/msx = sx_self * h_self * (1 - adv) + sx_in * h_in * adv
			var/msy = sy_self * h_self * (1 - adv) + sy_in * h_in * adv
			var/mmag = sqrt(msx * msx + msy * msy)
			sx_adv = mmag > 0.0001 ? (msx / mmag) : sx_in
			sy_adv = mmag > 0.0001 ? (msy / mmag) : sy_in

	// 3. Fetch/lee-shore sheltered wind-wave build-up and calm decay.
	var/h_target = 0
	var/p_target = 0
	if (wind_spd > 0.001)
		var/wf1 = _water_frac_at_cell(cx - ux, cy - uy, wf)
		var/wf2 = _water_frac_at_cell(cx - 2 * ux, cy - 2 * uy, wf)
		var/fetch = clamp(0.15 + 0.60 * wf1 + 0.25 * wf1 * wf2, 0.15, 1.0) * wf
		h_target = clamp(ENV_OCEAN_PM_COEFF * wind_spd * wind_spd * fetch, 0, ENV_OCEAN_MAX_WAVE_H)
		p_target = clamp(2.0 + 0.5 * wind_spd * sqrt(fetch), 2.0, 18.0)

	var/h_next
	var/p_next
	var/sx_next
	var/sy_next
	if (h_target > h_adv)
		var/build_alpha = clamp(dt / (dt + 10), 0.05, 0.5)
		var/dh = (h_target - h_adv) * build_alpha
		h_next = h_adv + dh
		p_next = h_next > 0.0001 ? ((p_adv * h_adv + p_target * dh) / h_next) : p_target
		var/bsx = sx_adv * h_adv + ux * dh
		var/bsy = sy_adv * h_adv + uy * dh
		var/bmag = sqrt(bsx * bsx + bsy * bsy)
		sx_next = bmag > 0.0001 ? (bsx / bmag) : ux
		sy_next = bmag > 0.0001 ? (bsy / bmag) : uy
	else
		var/decay = ENV_OCEAN_WAVE_DECAY ** (dt / 2)
		h_next = h_target + (h_adv - h_target) * decay
		p_next = p_adv
		sx_next = sx_adv
		sy_next = sy_adv

	if (h_next < ENV_OCEAN_MIN_WAVE_H)
		wave_h[idx] = 0
		wave_period[idx] = 0
		swell_x[idx] = 0
		swell_y[idx] = 0
	else
		wave_h[idx] = clamp(h_next, 0, ENV_OCEAN_MAX_WAVE_H)
		wave_period[idx] = clamp(p_next, 0, 25)
		swell_x[idx] = sx_next
		swell_y[idx] = sy_next

	// 4. Coastal storm surge: inverted barometer + sustained onshore wind setup.
	var/baro_surge = (ENV_OCEAN_REF_PRESSURE_HPA - pressure_hpa) * ENV_OCEAN_INV_BARO_M_PER_HPA
	var/wind_surge = 0
	if (wind_spd > 0.001)
		var/down_wf = _water_frac_at_cell(cx + ux, cy + uy, wf)
		var/onshore = clamp((wf - down_wf) + (1 - wf) * 0.5, 0, 1)
		wind_surge = ENV_OCEAN_WIND_SURGE_COEFF * wind_spd * wind_spd * onshore
	var/target_surge = clamp(baro_surge + wind_surge, ENV_OCEAN_MIN_SURGE_M, ENV_OCEAN_MAX_SURGE_M)
	var/surge_alpha = clamp(dt / (dt + 6), 0.1, 0.5)
	var/next_surge = clamp(surge_m[idx] + (target_surge - surge_m[idx]) * surge_alpha, ENV_OCEAN_MIN_SURGE_M, ENV_OCEAN_MAX_SURGE_M)
	if (abs(next_surge) < 0.0005 && abs(target_surge) < 0.0005)
		next_surge = 0
	surge_m[idx] = next_surge

/// Resumably advances up to budget cells over dt seconds, capping at one pass end per call.
/// Returns the number of cells processed in this slice.
/datum/env_ocean_grid/proc/step_slice(dt = 2, budget = ENV_OCEAN_STEP_BUDGET)
	if (!water_frac || cols <= 0 || rows <= 0)
		return 0
	var/step_dt = (isnum(dt) && dt > 0) ? dt : 2
	var/limit = (isnum(budget) && budget > 0) ? round(budget) : ENV_OCEAN_STEP_BUDGET
	var/total = cols * rows
	if (step_cursor < 1 || step_cursor > total)
		step_cursor = 1
	if (step_cursor == 1)
		_sweep_active = 0
	var/datum/core_hooks/hooks = core_hooks()
	var/done = 0
	while (done < limit && step_cursor <= total)
		var/idx = step_cursor
		var/cx = ((idx - 1) % cols) + 1
		var/cy = round((idx - 1) / cols) + 1
#ifdef CORE_HAS_SPARSE_ATLAS
		if (!sparse_atlas_should_step_cell(z, cx, cy, cell_size, steps))
			if (water_frac[idx] > 0)
				_sweep_active++
			step_cursor++
			done++
			continue
#endif
		_step_cell(cx, cy, idx, step_dt, hooks)
		step_cursor++
		done++
	if (step_cursor > total)
		step_cursor = 1
		active_ocean_cells = _sweep_active
		steps++
	return done

/// Returns bilinearly interpolated storm surge height in meters at tile (x, y) (0 allocations).
/datum/env_ocean_grid/proc/surge_at(x, y)
	return bilinear(surge_m, x, y)

/// Returns bilinearly interpolated significant wave height in meters at tile (x, y) (0 allocations).
/datum/env_ocean_grid/proc/wave_height_at(x, y)
	return bilinear(wave_h, x, y)

/// Bilinearly interpolates field using precomputed corner indices and fractions, matching bilinear() fallbacks.
/datum/env_ocean_grid/proc/_bilerp_corners(list/field, i00, i10, i01, i11, tx, ty)
	if (!islist(field) || !length(field))
		return 0
	var/v00 = i00 ? field[i00] : 0
	var/v10 = i10 ? field[i10] : v00
	var/v01 = i01 ? field[i01] : v00
	var/v11 = i11 ? field[i11] : v10
	var/v0 = v00 + (v10 - v00) * tx
	var/v1 = v01 + (v11 - v01) * tx
	return v0 + (v1 - v0) * ty

/// Returns bilinearly interpolated surface current speed at tile (x, y) without allocating a list.
/datum/env_ocean_grid/proc/current_speed_at(x, y)
	if (cols <= 0 || rows <= 0 || cell_size <= 0)
		return 0
	var/tx_in = isnum(x) ? x : 1
	var/ty_in = isnum(y) ? y : 1
	var/fx = (tx_in - 0.5) / cell_size + 0.5
	var/fy = clamp((ty_in - 0.5) / cell_size + 0.5, 1, rows)
	if (!wrap_x)
		fx = clamp(fx, 1, cols)
	var/cx0 = round(fx)
	if (cx0 > fx)
		cx0--
	var/cy0 = round(fy)
	if (cy0 > fy)
		cy0--
	var/tx = clamp(fx - cx0, 0, 1)
	var/ty = clamp(fy - cy0, 0, 1)
	var/cx1 = wrap_x ? (cx0 + 1) : min(cols, cx0 + 1)
	var/cy1 = min(rows, cy0 + 1)
	var/i00 = index(cx0, cy0)
	var/i10 = index(cx1, cy0)
	var/i01 = index(cx0, cy1)
	var/i11 = index(cx1, cy1)
	var/cx_v = _bilerp_corners(cur_x, i00, i10, i01, i11, tx, ty)
	var/cy_v = _bilerp_corners(cur_y, i00, i10, i01, i11, tx, ty)
	return sqrt(cx_v * cx_v + cy_v * cy_v)

/// Returns an associative sample of bilinearly interpolated ocean state at tile (x, y).
/// Computes the 4 bilinear corner indices and fractions once across all fields.
/datum/env_ocean_grid/proc/sample_at(x, y)
	if (cols <= 0 || rows <= 0 || cell_size <= 0)
		return list(
			"water_frac" = 0,
			"cur_x" = 0,
			"cur_y" = 0,
			"cur_speed" = 0,
			"wave_h" = 0,
			"wave_period" = 0,
			"swell_x" = 0,
			"swell_y" = 0,
			"surge_m" = 0,
		)
	var/tx_in = isnum(x) ? x : 1
	var/ty_in = isnum(y) ? y : 1
	var/fx = (tx_in - 0.5) / cell_size + 0.5
	var/fy = clamp((ty_in - 0.5) / cell_size + 0.5, 1, rows)
	if (!wrap_x)
		fx = clamp(fx, 1, cols)
	var/cx0 = round(fx)
	if (cx0 > fx)
		cx0--
	var/cy0 = round(fy)
	if (cy0 > fy)
		cy0--
	var/tx = clamp(fx - cx0, 0, 1)
	var/ty = clamp(fy - cy0, 0, 1)
	var/cx1 = wrap_x ? (cx0 + 1) : min(cols, cx0 + 1)
	var/cy1 = min(rows, cy0 + 1)
	var/i00 = index(cx0, cy0)
	var/i10 = index(cx1, cy0)
	var/i01 = index(cx0, cy1)
	var/i11 = index(cx1, cy1)
	var/cx_v = _bilerp_corners(cur_x, i00, i10, i01, i11, tx, ty)
	var/cy_v = _bilerp_corners(cur_y, i00, i10, i01, i11, tx, ty)
	return list(
		"water_frac" = _bilerp_corners(water_frac, i00, i10, i01, i11, tx, ty),
		"cur_x" = cx_v,
		"cur_y" = cy_v,
		"cur_speed" = sqrt(cx_v * cx_v + cy_v * cy_v),
		"wave_h" = _bilerp_corners(wave_h, i00, i10, i01, i11, tx, ty),
		"wave_period" = _bilerp_corners(wave_period, i00, i10, i01, i11, tx, ty),
		"swell_x" = _bilerp_corners(swell_x, i00, i10, i01, i11, tx, ty),
		"swell_y" = _bilerp_corners(swell_y, i00, i10, i01, i11, tx, ty),
		"surge_m" = _bilerp_corners(surge_m, i00, i10, i01, i11, tx, ty),
	)

/// Pure-scalar serialization (zero datum refs, zero world.time) suitable for JSON persistence.
/datum/env_ocean_grid/proc/to_list()
	return list(
		"schema_version" = ENV_OCEAN_SCHEMA_VERSION,
		"z" = z,
		"cols" = cols,
		"rows" = rows,
		"cell_size" = cell_size,
		"wrap_x" = wrap_x ? TRUE : FALSE,
		"survey_cursor" = survey_cursor,
		"survey_done" = survey_done ? TRUE : FALSE,
		"step_cursor" = step_cursor,
		"active_ocean_cells" = active_ocean_cells,
		"steps" = steps,
		"water_frac" = water_frac ? water_frac.Copy() : list(),
		"base_cx" = base_cx ? base_cx.Copy() : list(),
		"base_cy" = base_cy ? base_cy.Copy() : list(),
		"cur_x" = cur_x ? cur_x.Copy() : list(),
		"cur_y" = cur_y ? cur_y.Copy() : list(),
		"wave_h" = wave_h ? wave_h.Copy() : list(),
		"wave_period" = wave_period ? wave_period.Copy() : list(),
		"swell_x" = swell_x ? swell_x.Copy() : list(),
		"swell_y" = swell_y ? swell_y.Copy() : list(),
		"surge_m" = surge_m ? surge_m.Copy() : list(),
	)

/// Copies a scalar list from src_list into dst_list, clamping each entry to min_v..max_v.
/datum/env_ocean_grid/proc/_copy_field(list/dst_list, list/src_list, total, min_v, max_v)
	if (!islist(src_list))
		return
	var/n = min(total, length(src_list))
	for (var/i in 1 to n)
		var/val = src_list[i]
		dst_list[i] = isnum(val) ? clamp(val, min_v, max_v) : 0

/// Restores pure-scalar state produced by to_list(). Returns TRUE on valid payload.
/datum/env_ocean_grid/proc/from_list(list/data)
	if (!islist(data))
		return FALSE
	if (!isnull(data["schema_version"]) && data["schema_version"] != ENV_OCEAN_SCHEMA_VERSION)
		return FALSE
	var/new_cols = isnum(data["cols"]) ? round(data["cols"]) : cols
	var/new_rows = isnum(data["rows"]) ? round(data["rows"]) : rows
	if (new_cols < 1 || new_rows < 1)
		return FALSE
	if (isnum(data["z"]) && data["z"] >= 1)
		z = round(data["z"])
	if (isnum(data["cell_size"]) && data["cell_size"] >= 1)
		cell_size = round(data["cell_size"])
	if (!isnull(data["wrap_x"]))
		wrap_x = data["wrap_x"] ? TRUE : FALSE

	_allocate(new_cols, new_rows)
	var/total = cols * rows
	_copy_field(water_frac, data["water_frac"], total, 0, 1)
	_copy_field(base_cx, data["base_cx"], total, -ENV_OCEAN_MAX_CURRENT, ENV_OCEAN_MAX_CURRENT)
	_copy_field(base_cy, data["base_cy"], total, -ENV_OCEAN_MAX_CURRENT, ENV_OCEAN_MAX_CURRENT)
	_copy_field(cur_x, data["cur_x"], total, -ENV_OCEAN_MAX_CURRENT, ENV_OCEAN_MAX_CURRENT)
	_copy_field(cur_y, data["cur_y"], total, -ENV_OCEAN_MAX_CURRENT, ENV_OCEAN_MAX_CURRENT)
	_copy_field(wave_h, data["wave_h"], total, 0, ENV_OCEAN_MAX_WAVE_H)
	_copy_field(wave_period, data["wave_period"], total, 0, 25)
	_copy_field(swell_x, data["swell_x"], total, -ENV_OCEAN_MAX_WAVE_H, ENV_OCEAN_MAX_WAVE_H)
	_copy_field(swell_y, data["swell_y"], total, -ENV_OCEAN_MAX_WAVE_H, ENV_OCEAN_MAX_WAVE_H)
	_copy_field(surge_m, data["surge_m"], total, ENV_OCEAN_MIN_SURGE_M, ENV_OCEAN_MAX_SURGE_M)

	if (isnum(data["survey_cursor"]))
		survey_cursor = clamp(round(data["survey_cursor"]), 1, total + 1)
	if (!isnull(data["survey_done"]))
		survey_done = data["survey_done"] ? TRUE : FALSE
	if (isnum(data["step_cursor"]))
		step_cursor = clamp(round(data["step_cursor"]), 1, total)
	if (isnum(data["steps"]))
		steps = max(0, round(data["steps"]))

	var/active = 0
	for (var/i in 1 to total)
		if (water_frac[i] > 0)
			active++
	active_ocean_cells = active
	return TRUE

#undef ENV_OCEAN_EKMAN_COS
#undef ENV_OCEAN_EKMAN_SIN
#undef ENV_OCEAN_PM_COEFF
#undef ENV_OCEAN_WIND_SURGE_COEFF
#undef ENV_OCEAN_MIN_SURGE_M
