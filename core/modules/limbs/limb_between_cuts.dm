// Pictures of an outfit for players who see a body between two quarters (limb_between.dm).
//
// A character's icon has four ways. What a body looks like in between is made from the two pictures beside it, a piece at a
// time: every row of a piece is taken for an ellipse, as wide as the row in the one picture and as deep as in the other. Turned,
// each column shows the spot of the ellipse nearest the viewer, with the colour of whichever picture sees that spot better.
// So no clothes need new sprites.

/// Tenths of a second such pictures are sent to the players before they are shown.
#define LIMB_BETWEEN_SENT 15
/// Lower tick_usage caps so optional between-quarter cutting never spikes busy turn ticks.
#define LIMB_BETWEEN_BUSY 30
#define LIMB_BETWEEN_PACK_BUSY 25

/datum/limb_outfit
	/// Degrees between two quarters = list(icon with a state "piece-way" for each way of the first quarter, when every player has had time to fetch it).
	var/list/between = null
	/// Degrees still to be made.
	var/list/between_due = null
	/// Piece and way = its pixels (pixels_of()), kept while some are being made.
	var/list/pixels = null

/// Returns the icon for so many degrees past a quarter once it can be shown; null until then, when it is made if need be.
/datum/limb_outfit/proc/between_icon(degrees)
	if (whole)
		return null
	var/list/made = between?["[degrees]"]
	if (made)
		return world.time >= made[2] ? made[1] : null
	if (limb_cuts_full())
		return null
	if (!(degrees in between_due))
		LAZYADD(between_due, degrees)
		if (icon)
			if (!(src in limb_betweens_due))
				LAZYADD(limb_betweens_due, src)
		else if (!due)
			due = TRUE
			LAZYADD(limb_outfits_due, src)
	limb_cut_due()
	return null

/// Makes the pictures for so many degrees past a quarter.
/datum/limb_outfit/proc/cut_between(degrees)
	if (between?["[degrees]"] || limb_cuts_full())
		return
	var/list/parts = icon_states(icon)
	var/list/finished = list()
	// Decode the compressed outfit resource once instead of 48+ times inside pixels_of().
	var/icon/src_icon = icon(icon)
	if (!pixels)
		pixels = list()
	var/w1 = cos(degrees)
	var/w2 = sin(degrees)
	var/reach = tan(90 - degrees)
	var/static/list/cardinals = null
	if (!cardinals)
		cardinals = list(SOUTH, EAST, NORTH, WEST)
	for (var/way in cardinals)
		var/next = turn(way, 90)
		var/list/pictures = list()
		for (var/part in parts)
			if (part == "gear")
				continue // on the head
			if ((part == "r_skirt" && pictures["l_skirt"]) || (part == "l_skirt" && pictures["r_skirt"]))
				var/icon/skirt_pic = pictures["l_skirt"] || pictures["r_skirt"]
				finished["[part]-[way]"] = skirt_pic
				pictures[part] = skirt_pic
				continue
			limb_cut_pause(LIMB_BETWEEN_BUSY, 30)
			var/icon/piece = between_picture(part, way, next, degrees, src_icon, w1, w2, reach)
			finished["[part]-[way]"] = piece
			pictures[part] = piece
		// The whole body too, for somebody who stands still.
		var/icon/body = null
		var/list/order = limb_order((way & (EAST | WEST)) ? way : next)
		for (var/i = 1 to order.len)
			var/part = order[i]
			var/icon/piece = pictures[part]
			if (!piece)
				continue
			var/shade = limb_between_shade(part, i)
			if (shade)
				piece = icon(piece)
				piece.Blend(shade, ICON_MULTIPLY)
			if (body)
				body.Blend(piece, ICON_OVERLAY)
			else
				body = icon(piece)
		finished["whole-[way]"] = body
		limb_cut_pause(LIMB_BETWEEN_BUSY, 30)
	// Put together in one go, as in cut().
	limb_cut_pause(LIMB_BETWEEN_PACK_BUSY, 30)
	var/icon/made = new
	for (var/state in finished)
		made.Insert(finished[state], state)
	if (!length(between_due))
		pixels = null
	limb_outfits_cut++
	LAZYSET(between, "[degrees]", list(fcopy_rsc(made), world.time + LIMB_BETWEEN_SENT))

/// Returns the colour that darkens the piece at place i of the order of a body seen from the side, or null: half of what face() gives the far limbs there.
/proc/limb_between_shade(part, i)
	if (part == "r_skirt" || part == "l_skirt")
		return i == 10 ? "#eeeeee" : null
	return i <= 5 && part != "r_held" && part != "l_held" ? "#e1e1e1" : null

/// Returns the pixels of a piece seen from one way, as list(first column, last column, colour, colour, ...) for each row from the bottom up, or null for an empty row.
/datum/limb_outfit/proc/pixels_of(part, way, icon/src_icon = null)
	var/key = "[part] [way]"
	if (pixels)
		. = pixels[key]
		if (.)
			return
	. = list()
	var/size = joints.icon_size
	var/list/box = list(1, 1, size, size)
	var/icon/I = null
	if (!src_icon)
		I = icon(icon, part, way)
	if (part == "l_skirt" || part == "r_skirt")
		box = mask_box(bare ? "lower_wide" : "lower", way)
		var/hem_y1 = size - hem + 1
		if (hem_y1 > box[2])
			box = list(box[1], hem_y1, box[3], box[4])
	else if (!(part == "head" && has_headgear))
		box = mask_box(part, way)
	var/x1 = box[1]
	var/y1 = box[2]
	var/x2 = box[3]
	var/y2 = box[4]
	if (I)
		for (var/y = 1 to size)
			var/list/row = null
			if (y >= y1 && y <= y2)
				var/last_x = 0
				for (var/x = x1 to x2)
					var/colour = I.GetPixel(x, y)
					if (colour)
						if (!row)
							row = list(x, x, colour)
						else
							if (x > last_x + 1) // a hole in the row
								row.len += x - last_x - 1
							row += colour
							row[2] = x
						last_x = x
			. += list(row)
	else
		for (var/y = 1 to size)
			var/list/row = null
			if (y >= y1 && y <= y2)
				var/last_x = 0
				for (var/x = x1 to x2)
					var/colour = src_icon.GetPixel(x, y, part, way)
					if (colour)
						if (!row)
							row = list(x, x, colour)
						else
							if (x > last_x + 1) // a hole in the row
								row.len += x - last_x - 1
							row += colour
							row[2] = x
						last_x = x
			. += list(row)
	if (pixels)
		pixels[key] = .
	limb_cut_pause(LIMB_BETWEEN_BUSY, 30)

/// Mask, piece and way = list(left, bottom, right, top) of what shows through it.
var/global/list/limb_mask_boxes = null

/datum/limb_outfit/proc/mask_box(part, way)
	LAZYINITLIST(limb_mask_boxes)
	var/key = "\ref[mask_icon] [part] [way]"
	. = limb_mask_boxes[key]
	if (.)
		return
	var/size = joints.icon_size
	var/icon/M = icon(mask_icon, part, way)
	. = list(size, size, 1, 1)
	for (var/x = 1 to size)
		for (var/y = 1 to size)
			if (M.GetPixel(x, y))
				.[1] = min(.[1], x)
				.[2] = min(.[2], y)
				.[3] = max(.[3], x)
				.[4] = max(.[4], y)
	if (part == "torso")
		// fill is baked underneath torso in outfit.icon; include its mask bounds and the 1px arm-edge back fill.
		var/list/fill_box = mask_box("fill", way)
		if (fill_box[1] <= fill_box[3])
			.[1] = min(.[1], fill_box[1])
			.[2] = min(.[2], fill_box[2])
			.[3] = max(.[3], fill_box[3])
			.[4] = max(.[4], fill_box[4])
		if (.[1] <= .[3])
			if (way == EAST)
				.[3] = min(size, .[3] + 1)
			else if (way == WEST)
				.[1] = max(1, .[1] - 1)
	limb_mask_boxes[key] = .

/// Cached transparent blank icon per mask_icon so between_picture() skips repeating Blend("#00000000", ICON_MULTIPLY).
var/global/list/limb_blank_icons = null

/proc/limb_blank_icon(mask_icon)
	LAZYINITLIST(limb_blank_icons)
	var/key = "\ref[mask_icon]"
	. = limb_blank_icons[key]
	if (!.)
		var/icon/I = icon(mask_icon, "solid", SOUTH)
		I.Blend("#00000000", ICON_MULTIPLY)
		limb_blank_icons[key] = I
		. = I

/// Returns the picture of a piece seen from degrees past the quarter where it shows way one, on the way to the next, where it shows way two.
/datum/limb_outfit/proc/between_picture(part, one, two, degrees, icon/src_icon = null, w1 = null, w2 = null, reach = null)
	var/size = joints.icon_size
	var/icon/made = icon(limb_blank_icon(mask_icon))
	var/list/first = pixels_of(part, one, src_icon)
	var/list/second = pixels_of(part, two, src_icon)
	if (isnull(w1))
		w1 = cos(degrees)
		w2 = sin(degrees)
		// The picture that is nearer shows more of the way round, or the eye of the other one would come on top of its own two.
		reach = tan(90 - degrees)
	var/axis1 = (one & (EAST | WEST)) ? 0 : joints.middle
	var/axis2 = (two & (EAST | WEST)) ? 0 : joints.middle
	var/half = size / 2
	for (var/y = 1 to size)
		var/list/A = first[y]
		var/list/B = second[y]
		if (!A && !B)
			continue
		// A row that shows in one of them only is as deep as it is wide.
		var/list/row = A || B
		var/a = (row[2] - row[1] + 1) / 2
		row = B || A
		var/b = (row[2] - row[1] + 1) / 2
		var/r1 = w1 * a
		var/r2 = w2 * b
		var/R = sqrt(r1 * r1 + r2 * r2)
		var/inv_R = 1 / R
		var/ar1 = a * inv_R * r1
		var/ar2 = a * inv_R * r2
		var/br2 = b * inv_R * r2
		var/br1 = b * inv_R * r1
		var/p_split = -2
		if (A && B)
			var/ratio = reach * a / b
			ratio *= ratio
			p_split = (1 - ratio) / (1 + ratio)
		else if (!A)
			p_split = 2
		// The middle of the row from the middle of the icon.
		var/mid1 = A ? (A[1] + A[2] - 1) / 2 - half : axis1
		var/mid2 = B ? (B[1] + B[2] - 1) / 2 - half : axis2
		var/at = w1 * (mid1 - axis1) + w2 * (mid2 - axis2)
		var/half_at = half + at
		var/from = max(1, round(half_at - R, 1) + 1)
		var/upto = min(size, max(round(half_at + R, 1), round(half_at, 1) + 1))
		var/A1 = A ? A[1] : 0
		var/A2 = A ? A[2] : 0
		var/B1 = B ? B[1] : 0
		var/B2 = B ? B[2] : 0
		var/offA = 3 - A1
		var/offB = 3 - B1
		var/mid1_p = mid1 + half + 1
		var/mid2_p = mid2 + half + 1
		var/run_from = 0
		var/run_colour = null
		for (var/x = from to upto + 1)
			var/colour = null
			if (x <= upto)
				// Where this column cuts the ellipse: twice, and the nearer spot shows.
				var/p = clamp((x - 0.5 - half_at) * inv_R, -1, 1)
				var/q = sqrt(1 - p * p)
				if (p >= p_split)
					colour = A[offA + clamp(round(mid1_p + p * ar1 - q * ar2), A1, A2)]
				else
					colour = B[offB + clamp(round(mid2_p + p * br2 + q * br1), B1, B2)]
			if (colour == run_colour)
				continue
			if (run_colour)
				made.DrawBox(run_colour, run_from, y, x - 1, y)
			run_from = x
			run_colour = colour
	return made

#undef LIMB_BETWEEN_SENT
#undef LIMB_BETWEEN_BUSY
#undef LIMB_BETWEEN_PACK_BUSY
