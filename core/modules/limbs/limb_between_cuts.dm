// Pictures of an outfit for players who see a body between two quarters (limb_between.dm).
//
// A character's icon has four ways. What a body looks like in between is made from the two pictures beside it, a piece at a
// time, so no clothes need new sprites. The two together give the outline: every row of a piece is taken for an ellipse, as wide
// as the row in the one picture and as deep as in the other.
//
// The colours of a piece all come from the nearer picture, or from the front or back halfway between the two. The four ways are
// shaded each for itself, light down the middle and dark at the edges, so half a leg of the one beside half a leg of the other
// looks like two legs. Limbs keep their shading where it is. On the trunk and the head, what is in the middle (buttons, a tie,
// the face) moves to the side the body is turned to. Only the head shows some of the other picture: a strip at the side that
// comes into view, with the hair beside the face, or the cheek beside the back of the head.

/// Tenths of a second such pictures are sent to the players before they are shown.
#define LIMB_BETWEEN_SENT 15
/// Lower tick_usage caps so optional between-quarter cutting never spikes busy turn ticks.
#define LIMB_BETWEEN_BUSY 30
#define LIMB_BETWEEN_PACK_BUSY 25
/// How far the middle of the trunk and the head moves, as a share of where an ellipse would have it. All the way, the far eye would be round the corner.
#define LIMB_BETWEEN_SLIDE 0.62
/// Columns of the side picture left out at its edge before the strip a turned head shows of it: the back of the head, and the brow, eye and nose.
#define LIMB_BETWEEN_NAPE 1
#define LIMB_BETWEEN_BROW 3
/// A row of the trunk or the head with fewer columns than this grows no wider. On the back of the head it hangs, as a ponytail does, and moves as a whole.
#define LIMB_BETWEEN_HANGING 5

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
			var/icon/piece = between_picture(part, way, next, degrees, src_icon, w1, w2)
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
/datum/limb_outfit/proc/between_picture(part, one, two, degrees, icon/src_icon = null, w1 = null, w2 = null)
	var/size = joints.icon_size
	var/icon/made = icon(limb_blank_icon(mask_icon))
	if (isnull(w1))
		w1 = cos(degrees)
		w2 = sin(degrees)
	// Which of the two gives the colours. What is in the middle of the first moves to the right on the way to the second.
	var/of_first = degrees == 45 ? !!(one & (NORTH | SOUTH)) : degrees < 45
	var/way = of_first ? one : two
	var/list/colours = pixels_of(part, way, src_icon)
	var/list/others = pixels_of(part, of_first ? two : one, src_icon)
	var/near = of_first ? w1 : w2
	var/far = of_first ? w2 : w1
	var/upright = way & (NORTH | SOUTH)
	var/near_axis = upright ? joints.middle : 0
	var/far_axis = upright ? 0 : joints.middle
	var/half = size / 2
	var/head = part == "head"
	var/round_part = head || part == "torso"
	var/from_behind = head && way == NORTH
	var/slide = 0
	var/moved = 0
	if (round_part && upright)
		// The same for every row, or a face would come apart.
		var/rows = 0
		var/depth = 0
		for (var/y = 1 to size)
			var/list/A = colours[y]
			var/list/B = others[y]
			if (A && B)
				rows++
				depth += B[2] - B[1] + 1
				// How far the middle of this row moves, for the back of the head.
				moved += near * ((A[1] + A[2] - 1) / 2 - half - near_axis) + far * ((B[1] + B[2] - 1) / 2 - half - far_axis) - ((A[1] + A[2] - 1) / 2 - half)
		if (rows)
			slide = round(far * depth / rows / 2 * LIMB_BETWEEN_SLIDE, 1)
			if (!of_first)
				slide = -slide
			moved = round(moved / rows, 1)
	for (var/y = 1 to size)
		var/list/A = colours[y]
		var/list/B = others[y]
		if (!A && (!B || round_part))
			continue // what hangs in front of a head is not seen from behind it, and where the trunk has nothing another piece shows
		// The row with the colours.
		var/list/row = A || B
		var/first = row[1]
		var/last = row[2] - first
		var/narrow = round_part && last + 1 < LIMB_BETWEEN_HANGING
		var/hanging = from_behind && narrow
		var/from
		var/upto
		if (from_behind)
			// The brow and the nose of the side picture would stick out beside the hair, so this keeps the outline of the back.
			from = first + moved + (hanging ? slide : 0)
			upto = from + last
		else
			// A row that shows in one of them only is as deep as it is wide.
			var/a = (row[2] - row[1] + 1) / 2
			var/list/deep = B || A
			var/b = (deep[2] - deep[1] + 1) / 2
			// The middle of the row from the middle of the icon.
			var/near_middle = A ? (A[1] + A[2] - 1) / 2 - half : near_axis
			var/far_middle = B ? (B[1] + B[2] - 1) / 2 - half : far_axis
			var/middle = half + near * (near_middle - near_axis) + far * (far_middle - far_axis)
			var/radius = narrow ? a : sqrt(near * near * a * a + far * far * b * b)
			// A row that ends halfway across a column takes it in, on either side.
			from = 1 - round(radius - middle + 0.01, 1)
			upto = max(round(middle + radius, 1), round(middle, 1) + 1)
		var/wide = upto - from
		var/plain = !round_part || hanging || wide < 2 || last < 2
		var/spare = (wide - last) / 2
		// The strip of the other picture that comes into view.
		var/strip = 0
		var/strip_wide = 0
		if (head && slide && !plain && B)
			strip_wide = B[2] - B[1] + 1
			if (abs(strip_wide - last - 1) <= 2 && last + 1 >= LIMB_BETWEEN_HANGING)
				strip = from_behind ? LIMB_BETWEEN_BROW : LIMB_BETWEEN_NAPE
		var/run_from = 0
		var/run_colour = null
		for (var/x = max(1, from) to min(size, upto) + 1)
			var/colour = null
			if (x <= upto && x <= size)
				var/column = x - from
				if (plain)
					column = min(last, round((column + 0.5) * (last + 1) / (wide + 1)))
				else
					var/slid = column - slide - spare
					slid = slide >= 0 ? round(slid + 0.5) : -round(0.5 - slid)
					if (strip && (slide > 0 ? slid < 1 : slid >= last))
						var/off = strip + (slide > 0 ? column : wide - column)
						if (off < strip_wide)
							colour = B[slide > 0 ? 3 + off : 2 + strip_wide - off]
					if (from_behind)
						column = clamp(slid, 0, last)
					else if (column && column < wide)
						column = clamp(slid, 1, last - 1)
					else if (column)
						column = last // the edges keep their shade
				if (!colour)
					colour = row[3 + column]
			if (colour == run_colour)
				continue
			if (run_colour)
				made.DrawBox(run_colour, run_from, y, x - 1, y)
			run_from = x
			run_colour = colour
	return made

#undef LIMB_BETWEEN_SLIDE
#undef LIMB_BETWEEN_NAPE
#undef LIMB_BETWEEN_BROW
#undef LIMB_BETWEEN_HANGING
#undef LIMB_BETWEEN_SENT
#undef LIMB_BETWEEN_BUSY
#undef LIMB_BETWEEN_PACK_BUSY
