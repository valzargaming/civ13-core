// Game-neutral volumetric fog physics and client viewport renderer.
// Provides:
// - env_fog_density() and /datum/env_field_grid/proc/fog_at() for atmospheric radiation/sea fog;
// - /datum/fog_view for multi-layer wind-drifting misty wisps, radial depth haze, directional
//   flashlight/headlamp cutout masks, and additive volumetric light-cone scattering.
//
// Games supply their compiled fog icon sheet, density, wind vector, atmospheric tint, and active
// light beam through /datum/core_hooks (core/datums/hooks.dm).

var/global/list/fog_view_cutout_cache = null

// ---------------------------------------------------------------------------
// Atmospheric fog density physics

/// Computes outdoor fog density in 0..1 from temperature, dew point, cloud cover, wind speed (m/s),
/// water fraction (0..1), valley drop (<= -1 boosts radiation fog), sun factor (1 night, 0.7 morning, 0 day),
/// and midday flag.
/proc/env_fog_density(temp_c, dew_c, cloud, wind_speed, water_frac = 0, elevation_drop = 0, sun_factor = 1, is_midday = FALSE)
	if (wind_speed >= ENV_FOG_WIND_CLEAR || cloud >= 0.8)
		return 0
	var/spread = temp_c - dew_c
	var/density = 0
	// Radiation fog: clear, calm air within 2 C of saturation; valleys pool thicker fog.
	if (sun_factor > 0 && cloud < 0.4 && wind_speed < ENV_FOG_WIND_LIGHT && spread <= 2)
		var/calm = clamp((ENV_FOG_WIND_LIGHT - wind_speed) / (ENV_FOG_WIND_LIGHT - ENV_FOG_WIND_CALM), 0, 1)
		var/valley = elevation_drop <= -1 ? 0.25 : 0
		density = clamp((1 - spread / 2) * calm + valley, 0, 1) * sun_factor
	// Sea fog: near-saturated air over water or along the shore.
	if (water_frac > 0.2 && spread <= 1)
		var/sea = clamp(1 - spread, 0, 1) * clamp((ENV_FOG_WIND_CLEAR - wind_speed) / 3, 0, 1)
		if (water_frac < 0.5)
			sea *= 0.6
		if (is_midday)
			sea *= 0.5
		density = max(density, sea)
	// Rain / heavy cloud washes fog out.
	density *= 1 - clamp(cloud - 0.4, 0, 0.4) / 0.4
	return clamp(density, 0, 1)

#ifdef CORE_HAS_ENV_WEATHER
/// Samples bilinear outdoor fog density in 0..1 at world tile (x, y) from this weather field grid.
/datum/env_field_grid/proc/fog_at(x, y, sun_factor = 1, is_midday = FALSE)
	if (!survey_done)
		return 0
	var/t = temp_at(x, y)
	var/d = bilinear(dew_c, x, y)
	var/c = clamp(bilinear(cloud, x, y), 0, 1)
	var/wx = bilinear(wind_x, x, y)
	var/wy = bilinear(wind_y, x, y)
	var/wind = sqrt(wx * wx + wy * wy)
	var/wf = clamp(bilinear(water_frac, x, y), 0, 1)
	return env_fog_density(t, d, c, wind, wf, 0, sun_factor, is_midday)
#endif

// ---------------------------------------------------------------------------
// Volumetric view math helpers

/// Maps a BYOND direction constant to clockwise rotation degrees for turn() (NORTH = 0).
/proc/fog_view_dir_angle(dir)
	switch (dir)
		if (NORTH)
			return 0
		if (NORTHEAST)
			return 45
		if (EAST)
			return 90
		if (SOUTHEAST)
			return 135
		if (SOUTH)
			return 180
		if (SOUTHWEST)
			return 225
		if (WEST)
			return 270
		if (NORTHWEST)
			return 315
	return 180

/// Returns per-layer target alpha values for rolling mist wisps and subtle atmospheric depth wash.
/proc/fog_view_layer_alphas(density)
	var/f = clamp(isnum(density) ? density : 0, 0, 1)
	var/mist_a = f > 0.2 ? round(75 * clamp((f - 0.2) / 0.3, 0, 1)) : 0
	var/fog_a = f > 0.5 ? round(95 * clamp((f - 0.5) / 0.35, 0, 1)) : 0
	var/wisp_a = f > 0.12 ? round(215 * clamp((f - 0.12) / 0.68, 0, 1)) : 0
	var/wisp_b = f > 0.18 ? round(185 * clamp((f - 0.18) / 0.68, 0, 1)) : 0
	return list("mist" = mist_a, "fog" = fog_a, "wisp_a" = wisp_a, "wisp_b" = wisp_b)

/// Computes seamless single-period drift offsets (dx, dy) in screen pixels and loop duration (deciseconds).
/proc/fog_view_drift_params(wx, wy, scale, period_px = FOG_VIEW_WISP_PERIOD, speed_mult = 1)
	var/vx = isnum(wx) ? wx : 0
	var/vy = isnum(wy) ? wy : 0
	var/speed = sqrt(vx * vx + vy * vy)
	var/period_screen = max(1, round(period_px * scale))
	var/dx = 0
	var/dy = 0
	if (speed < 0.15)
		// Calm air: slow organic cross-drift so fog still feels alive.
		dx = period_screen
		dy = round(period_screen * 0.5)
		if (speed_mult < 1)
			dx = -period_screen
			dy = round(period_screen * 0.5)
	else
		// Quantize drift vector to integer multiples of period_screen along dominant axis for seamless wrap.
		var/nx = vx / speed
		var/ny = vy / speed
		dx = (abs(nx) >= 0.35) ? (nx >= 0 ? period_screen : -period_screen) : 0
		dy = (abs(ny) >= 0.35) ? (ny >= 0 ? period_screen : -period_screen) : 0
		if (!dx && !dy)
			dx = period_screen
	var/norm = clamp(speed / ENV_FOG_WIND_CLEAR, 0, 1)
	var/base_time = FOG_VIEW_DRIFT_MAX_TIME - (FOG_VIEW_DRIFT_MAX_TIME - FOG_VIEW_DRIFT_MIN_TIME) * norm
	var/loop_time = max(40, round(base_time / max(0.35, speed_mult)))
	return list("dx" = dx, "dy" = dy, "time" = loop_time)

/// Lazily caches an alpha-mask cutout icon for the given icon file, direction, and directional flag.
/proc/fog_view_cutout_icon(icon_file, dir, directional = TRUE)
	if (!icon_file)
		return null
	var/d = directional ? dir : SOUTH
	var/state = directional ? "beam_cutout" : "radial_cutout"
	var/key = "[icon_file]|[state]|[d]"
	if (!fog_view_cutout_cache)
		fog_view_cutout_cache = list()
	var/icon/cached = fog_view_cutout_cache[key]
	if (!cached)
		cached = icon(icon_file, state, d)
		fog_view_cutout_cache[key] = cached
	return cached

// ---------------------------------------------------------------------------
// Screen overlay objects

/obj/screen/fog_view_layer
	name = "fog"
	screen_loc = "CENTER:-48,CENTER:-48"
	plane = FOG_VIEW_DEFAULT_PLANE
	layer = FOG_VIEW_VEIL_LAYER
	mouse_opacity = 0
	alpha = 0
	appearance_flags = PIXEL_SCALE
	var/scale = FOG_VIEW_FOG_SCALE
	var/on_screen = FALSE

/obj/screen/fog_view_layer/New(loc, icon_file, state, layer_num, scale_num, plane_num)
	..()
	if (icon_file)
		icon = icon_file
	if (state)
		icon_state = state
	if (!isnull(layer_num))
		layer = layer_num
	if (!isnull(scale_num))
		scale = scale_num
	if (!isnull(plane_num))
		plane = plane_num
	transform = matrix(scale, 0, 0, 0, scale, 0)

/obj/screen/fog_view_wisp_scroll
	name = "fog wisp"
	mouse_opacity = 0
	vis_flags = VIS_INHERIT_PLANE | VIS_INHERIT_LAYER
	appearance_flags = PIXEL_SCALE
	var/scale = FOG_VIEW_WISP_A_SCALE
	var/last_dx = 0
	var/last_dy = 0
	var/last_time = 0

/obj/screen/fog_view_wisp_scroll/New(loc, icon_file, state, scale_num)
	..()
	if (icon_file)
		icon = icon_file
	if (state)
		icon_state = state
	if (!isnull(scale_num))
		scale = scale_num
	transform = matrix(scale, 0, 0, 0, scale, 0)

/obj/screen/fog_view_wisp_scroll/proc/set_drift(dx, dy, loop_time)
	if (dx == last_dx && dy == last_dy && abs(loop_time - last_time) < 20)
		return
	last_dx = dx
	last_dy = dy
	last_time = loop_time
	var/start_x = -round(dx * 0.5)
	var/start_y = -round(dy * 0.5)
	var/end_x = start_x + dx
	var/end_y = start_y + dy
	pixel_x = start_x
	pixel_y = start_y
	animate(src, pixel_x = end_x, pixel_y = end_y, time = loop_time, loop = -1)
	animate(pixel_x = start_x, pixel_y = start_y, time = 0)

/obj/screen/fog_view_wisp_host
	name = "fog"
	screen_loc = "CENTER:-48,CENTER:-48"
	plane = FOG_VIEW_DEFAULT_PLANE
	layer = FOG_VIEW_WISP_A_LAYER
	mouse_opacity = 0
	alpha = 0
	appearance_flags = KEEP_TOGETHER | PIXEL_SCALE
	var/on_screen = FALSE
	var/obj/screen/fog_view_wisp_scroll/scroller = null // owned

/obj/screen/fog_view_wisp_host/New(loc, icon_file, state, layer_num, scale_num, plane_num)
	..()
	if (!isnull(layer_num))
		layer = layer_num
	if (!isnull(plane_num))
		plane = plane_num
	scroller = new(null, icon_file, state, scale_num)
	vis_contents += scroller

/obj/screen/fog_view_wisp_host/Destroy(force = FALSE)
	vis_contents.Cut()
	if (scroller)
		qdel(scroller)
		scroller = null
	return ..()

/obj/screen/fog_view_beam
	name = "light beam"
	screen_loc = "CENTER:-48,CENTER:-48"
	plane = FOG_VIEW_DEFAULT_PLANE
	layer = FOG_VIEW_BEAM_LAYER
	blend_mode = BLEND_ADD
	mouse_opacity = 0
	alpha = 0
	appearance_flags = PIXEL_SCALE
	var/scale = FOG_VIEW_BEAM_SCALE
	var/on_screen = FALSE
	var/current_angle = 180
	var/current_directional = TRUE

/obj/screen/fog_view_beam/New(loc, icon_file, plane_num)
	..()
	if (icon_file)
		icon = icon_file
	icon_state = "beam_cone"
	if (!isnull(plane_num))
		plane = plane_num
	transform = turn(matrix(scale, 0, 0, 0, scale, 0), current_angle)

// ---------------------------------------------------------------------------
// Per-client volumetric fog controller

/client/var/tmp/datum/fog_view/fog_view = null

/datum/fog_view
	var/client/owner = null
	var/icon_file = null
	var/plane_num = FOG_VIEW_DEFAULT_PLANE
	var/last_density = 0
	var/last_tint = "#b8bfd4"
	var/last_cutout_key = null
	var/obj/screen/fog_view_layer/mist_veil = null // owned
	var/obj/screen/fog_view_layer/fog_veil = null // owned
	var/obj/screen/fog_view_wisp_host/wisp_a = null // owned
	var/obj/screen/fog_view_wisp_host/wisp_b = null // owned
	var/obj/screen/fog_view_beam/beam_overlay = null // owned

/datum/fog_view/New(client/C, icon_rsc, fog_plane = FOG_VIEW_DEFAULT_PLANE)
	..()
	owner = C
	icon_file = icon_rsc
	plane_num = fog_plane

/datum/fog_view/Destroy(force = FALSE)
	clear(TRUE)
	if (mist_veil)
		qdel(mist_veil)
		mist_veil = null
	if (fog_veil)
		qdel(fog_veil)
		fog_veil = null
	if (wisp_a)
		qdel(wisp_a)
		wisp_a = null
	if (wisp_b)
		qdel(wisp_b)
		wisp_b = null
	if (beam_overlay)
		qdel(beam_overlay)
		beam_overlay = null
	if (owner && owner.fog_view == src)
		owner.fog_view = null
	owner = null
	return ..()

/datum/fog_view/proc/_ensure_layers()
	if (!icon_file)
		icon_file = core_hooks().fog_view_icon()
	if (!icon_file)
		return FALSE
	if (!mist_veil)
		mist_veil = new(null, icon_file, "mist_view", FOG_VIEW_MIST_LAYER, FOG_VIEW_MIST_SCALE, plane_num)
		fog_veil = new(null, icon_file, "fog_view", FOG_VIEW_VEIL_LAYER, FOG_VIEW_FOG_SCALE, plane_num)
		wisp_a = new(null, icon_file, "fog_wisp_a", FOG_VIEW_WISP_A_LAYER, FOG_VIEW_WISP_A_SCALE, plane_num)
		wisp_b = new(null, icon_file, "fog_wisp_b", FOG_VIEW_WISP_B_LAYER, FOG_VIEW_WISP_B_SCALE, plane_num)
		beam_overlay = new(null, icon_file, plane_num)
	return TRUE

/datum/fog_view/proc/_set_overlay(obj/screen/V, target_alpha, tint, is_host = FALSE)
	if (!V || !owner)
		return
	var/was_on = is_host ? V:on_screen : V:on_screen
	if (target_alpha <= 0)
		if (V.alpha)
			animate(V, alpha = 0, time = FOG_VIEW_FADE_TIME)
		else if (was_on)
			owner.screen -= V
			V:on_screen = FALSE
		return
	if (!was_on)
		owner.screen |= V
		V:on_screen = TRUE
	if (V.alpha != target_alpha)
		animate(V, alpha = target_alpha, color = tint, time = FOG_VIEW_FADE_TIME)
	else if (V.color != tint)
		animate(V, color = tint, time = FOG_VIEW_TINT_TIME)

/datum/fog_view/proc/_apply_cutout(list/beam)
	if (!fog_veil)
		return
	if (!islist(beam) || !beam["power"] || last_density <= 0.15)
		if (last_cutout_key)
			last_cutout_key = null
			fog_veil.filters = null
			mist_veil.filters = null
			wisp_a.filters = null
			wisp_b.filters = null
		return
	var/directional = beam["directional"] ? TRUE : FALSE
	var/dir = directional ? (beam["dir"] || SOUTH) : SOUTH
	var/key = "[directional]|[dir]"
	if (key == last_cutout_key)
		return
	last_cutout_key = key
	var/icon/mask = fog_view_cutout_icon(icon_file, dir, directional)
	if (!mask)
		return
	var/cut = filter(type = "alpha", icon = mask, flags = MASK_INVERSE)
	fog_veil.filters = cut
	mist_veil.filters = cut
	wisp_a.filters = cut
	wisp_b.filters = cut

/datum/fog_view/proc/_update_beam_overlay(list/beam)
	if (!beam_overlay || !owner)
		return
	if (!islist(beam) || !beam["power"] || last_density <= 0.15)
		if (beam_overlay.alpha)
			animate(beam_overlay, alpha = 0, time = 4)
		else if (beam_overlay.on_screen)
			owner.screen -= beam_overlay
			beam_overlay.on_screen = FALSE
		return
	var/directional = beam["directional"] ? TRUE : FALSE
	var/dir = beam["dir"] || SOUTH
	var/power = clamp(isnum(beam["power"]) ? beam["power"] : 0.8, 0, 1.5)
	var/range_tiles = clamp(isnum(beam["range"]) ? beam["range"] : 6, 2, 12)
	var/beam_color = beam["color"] || "#dff6f0"
	// Tyndall volumetric scatter grows with fog density and light power.
	var/target_alpha = clamp(round((75 + 115 * last_density) * min(power, 1.2)), 0, 210)
	var/target_scale = FOG_VIEW_BEAM_SCALE * (range_tiles / 6)
	var/target_state = directional ? "beam_cone" : "ambient_glow"
	var/target_angle = directional ? fog_view_dir_angle(dir) : 0
	if (beam_overlay.icon_state != target_state)
		beam_overlay.icon_state = target_state
	if (!beam_overlay.on_screen)
		owner.screen |= beam_overlay
		beam_overlay.on_screen = TRUE
		beam_overlay.current_angle = target_angle
		beam_overlay.current_directional = directional
		beam_overlay.scale = target_scale
		beam_overlay.transform = turn(matrix(target_scale, 0, 0, 0, target_scale, 0), target_angle)
		beam_overlay.color = beam_color
		animate(beam_overlay, alpha = target_alpha, time = 4)
		return
	var/matrix/M = turn(matrix(target_scale, 0, 0, 0, target_scale, 0), target_angle)
	var/turn_time = (directional && beam_overlay.current_directional && beam_overlay.current_angle != target_angle) ? FOG_VIEW_BEAM_TURN_TIME : 4
	beam_overlay.current_angle = target_angle
	beam_overlay.current_directional = directional
	beam_overlay.scale = target_scale
	animate(beam_overlay, transform = M, alpha = target_alpha, color = beam_color, time = turn_time)

/// Updates all volumetric fog layers, wind drift, atmospheric tint, and active light beam.
/datum/fog_view/proc/update(density, tint = "#b8bfd4", list/wind = null, list/beam = null)
	if (!owner)
		return
	var/f = clamp(isnum(density) ? density : 0, 0, 1)
	last_density = f
	last_tint = tint || "#b8bfd4"
	var/list/alphas = fog_view_layer_alphas(f)
	var/any_visible = alphas["mist"] || alphas["fog"] || alphas["wisp_a"] || alphas["wisp_b"]
	if (!any_visible)
		if (mist_veil)
			_set_overlay(mist_veil, 0, last_tint)
			_set_overlay(fog_veil, 0, last_tint)
			_set_overlay(wisp_a, 0, last_tint, TRUE)
			_set_overlay(wisp_b, 0, last_tint, TRUE)
			_apply_cutout(null)
			_update_beam_overlay(null)
		return
	if (!_ensure_layers())
		return
	core_hooks().fog_view_client_prepare(owner)
	var/wx = (islist(wind) && wind.len >= 1) ? wind[1] : 0
	var/wy = (islist(wind) && wind.len >= 2) ? wind[2] : 0
	var/list/drift_a = fog_view_drift_params(wx, wy, FOG_VIEW_WISP_A_SCALE, FOG_VIEW_WISP_PERIOD, 1.0)
	var/list/drift_b = fog_view_drift_params(wx, wy, FOG_VIEW_WISP_B_SCALE, FOG_VIEW_WISP_PERIOD, 0.68)
	wisp_a.scroller.set_drift(drift_a["dx"], drift_a["dy"], drift_a["time"])
	wisp_b.scroller.set_drift(drift_b["dx"], drift_b["dy"], drift_b["time"])
	_set_overlay(wisp_a, alphas["wisp_a"], last_tint, TRUE)
	_set_overlay(wisp_b, alphas["wisp_b"], last_tint, TRUE)
	_set_overlay(mist_veil, alphas["mist"], last_tint)
	_set_overlay(fog_veil, alphas["fog"], last_tint)
	_apply_cutout(beam)
	_update_beam_overlay(beam)

/// Fast-path update for directional flashlight turns or light toggles without waiting for weather ticks.
/datum/fog_view/proc/update_beam(list/beam, density = null)
	if (!owner || !mist_veil)
		return
	if (!isnull(density))
		last_density = clamp(density, 0, 1)
	if (last_density <= 0.15)
		_apply_cutout(null)
		_update_beam_overlay(null)
		return
	_apply_cutout(beam)
	_update_beam_overlay(beam)

/// Removes or fades out all fog overlays for this client.
/datum/fog_view/proc/clear(immediate = FALSE)
	last_density = 0
	last_cutout_key = null
	if (!owner)
		return
	var/list/layers = list(mist_veil, fog_veil, wisp_a, wisp_b, beam_overlay)
	for (var/obj/screen/V in layers)
		if (!V)
			continue
		if (immediate)
			owner.screen -= V
			V.alpha = 0
			V.filters = null
			V:on_screen = FALSE
		else if (V.alpha)
			animate(V, alpha = 0, time = FOG_VIEW_FADE_TIME)
		else if (V:on_screen)
			owner.screen -= V
			V:on_screen = FALSE

// ---------------------------------------------------------------------------
// Convenience entry points

/// Updates client C's volumetric fog view from /datum/core_hooks.
/proc/fog_view_step_client(client/C)
	if (!C)
		return
	var/datum/core_hooks/H = core_hooks()
	var/mob/M = C.mob
	var/density = (M && C.eye == M) ? H.fog_view_density_at(M) : 0
	if (density <= 0.15 && !C.fog_view)
		return
	if (!C.fog_view)
		var/icon_rsc = H.fog_view_icon()
		if (!icon_rsc)
			return
		C.fog_view = new(C, icon_rsc, H.fog_view_plane())
	var/tint = H.fog_view_tint(M)
	var/list/wind = (density > 0.15 && M) ? H.fog_view_wind_at(M) : null
	var/list/beam = (density > 0.15 && M) ? H.fog_view_light_beam(M) : null
	C.fog_view.update(density, tint, wind, beam)

/// Fast-path refresh of M's active light beam in fog (call on dir change or light toggle).
/proc/fog_view_refresh_beam(mob/M)
	if (!M || !M.client || !M.client.fog_view)
		return
	var/datum/fog_view/FV = M.client.fog_view
	if (FV.last_density <= 0.15)
		return
	FV.update_beam(core_hooks().fog_view_light_beam(M))
