package views

import "core:math"
import "cosmos:render"
import "cosmos:ui"

// One tiled pane of a tab whose view shows a single pane, for the glyph and the thumbnails that show every
// tiled pane.
Hidden_Pane :: struct {
	// Where the pane sits in the tab, as fractions of the tiled area.
	rect:   render.Rect,
	// The pane's body below its header in pixels, whose shape its thumbnail keeps.
	size:   [2]f32,
	title:  string,
	status: Status_Mark,
	// The pane's badge, as its header shows it: a content icon, else a keycap glyph or program art.
	icon:   ui.Icon,
	glyph:  string,
	atlas:  render.Rect,
	// The pane the view shows.
	shown:  bool,
}

// One tile of the thumbnails flyout, as the taskbar previews a window: the whole tile takes the hover, a
// row names the pane, and the pane's thumbnail sits under it.
Hidden_Panes_Tile :: struct {
	rect, title, thumbnail: render.Rect,
}

// The header glyph: the layout in miniature, in a compact box that takes the hover.
HIDDEN_PANES_GLYPH :: [2]f32{20, 14}
HIDDEN_PANES_GLYPH_BOX :: [2]f32{28, ui.HEIGHT_COMPACT}
// The box every thumbnail fits into, keeping its pane's shape, and the narrowest a tile's thumbnail column
// gets, so a tall pane's title still has room. Both in DIPs at full size.
@(private = "file")
HIDDEN_PANES_THUMBNAIL :: [2]f32{200, 125}
@(private = "file")
HIDDEN_PANES_COLUMN_MIN :: f32(140)
// Tiles shrink this far to stay in one row, then wrap into rows, which shrink no further than the last.
@(private = "file")
HIDDEN_PANES_ROW_MIN :: f32(0.6)
@(private = "file")
HIDDEN_PANES_WRAP_MIN :: f32(0.3)
@(private = "file")
HIDDEN_PANES_DOT :: f32(6)

// Where a cell of `size` lands inside `area`, `gap` short of its neighbours.
@(private = "file")
hidden_panes_place :: proc(area: render.Rect, r: render.Rect, gap: f32) -> render.Rect {
	return {
		area.x + r.x * area.width + gap / 2,
		area.y + r.y * area.height + gap / 2,
		max(0, r.width * area.width - gap),
		max(0, r.height * area.height - gap),
	}
}

// The glyph inside `box`: the shown pane filled in the accent, a pane with a status outlined in its colour,
// the rest outlined faintly. `open` draws the box pressed while the thumbnails show.
hidden_panes_glyph_draw :: proc(
	list: ^render.Draw_List,
	theme: Theme,
	box: render.Rect,
	panes: []Hidden_Pane,
	open: bool,
	scale: f32,
) {
	if open {ui.draw_rect(list, {rect = box, color = theme.pressed, radius = ui.RADIUS_CONTROL * scale})}
	size := HIDDEN_PANES_GLYPH * scale
	area := render.Rect{box.x + (box.width - size.x) / 2, box.y + (box.height - size.y) / 2, size.x, size.y}
	for pane in panes {
		r := hidden_panes_place(area, pane.rect, scale)
		radius := min(1.5 * scale, r.width / 2, r.height / 2)
		if pane.shown {
			ui.draw_rect(list, {rect = r, color = theme.accent, radius = radius})
			continue
		}
		edge := pane.status.glyph != .None ? status_color(theme, pane.status.glyph) : theme.faint
		ui.draw_rect(list, {rect = r, color = edge, radius = radius, stroke = scale})
	}
}

// The flyout under the glyph `box`, its right edge just past the glyph's, kept inside a `width` by `height`
// window, and in `out` a tile for each of `panes` in order, the shown pane's among them, as the taskbar
// previews the active window with the rest. Tiles sit in one row, shrinking to fit the window, and wrap
// into rows once they would get too small.
hidden_panes_flyout_layout :: proc(
	box: render.Rect,
	panes: []Hidden_Pane,
	width, height, scale: f32,
	out: []Hidden_Panes_Tile,
) -> render.Rect {
	inset := ui.SPACE_1 * scale
	edge := ui.SPACE_1 * scale
	top := box.y + box.height + inset
	room := [2]f32{max(0, width - 2 * inset - 2 * edge), max(0, height - top - inset - 2 * edge)}
	factor, wrap := f32(1), false
	size: [2]f32
	for {
		size = hidden_panes_flow(panes, factor, scale, wrap ? room.x : math.F32_MAX, out)
		if size.x <= room.x && size.y <= room.y {break}
		if !wrap && factor <= HIDDEN_PANES_ROW_MIN {wrap = true; continue}
		if factor <= HIDDEN_PANES_WRAP_MIN {break}
		factor = max(wrap ? HIDDEN_PANES_WRAP_MIN : HIDDEN_PANES_ROW_MIN, factor * 0.85)
	}
	surface := size + 2 * edge
	x := clamp(box.x + box.width + inset - surface.x, inset, max(inset, width - surface.x - inset))
	origin := [2]f32{math.round(x + edge), math.round(top + edge)}
	for &tile in out[:min(len(out), len(panes))] {
		tile.rect.x += origin.x
		tile.rect.y += origin.y
		tile.title.x += origin.x
		tile.title.y += origin.y
		tile.thumbnail.x += origin.x
		tile.thumbnail.y += origin.y
	}
	return {origin.x - edge, origin.y - edge, surface.x, surface.y}
}

// Lays the tiles out from the origin at `factor` of their full size, starting a new row where a tile would
// pass `limit`. Returns the size they take.
@(private = "file")
hidden_panes_flow :: proc(
	panes: []Hidden_Pane,
	factor, scale, limit: f32,
	out: []Hidden_Panes_Tile,
) -> [2]f32 {
	pad := ui.SPACE_2 * scale
	gap := ui.SPACE_1 * scale
	row := ui.HEIGHT_COMPACT * scale
	room := HIDDEN_PANES_THUMBNAIL * scale * factor
	height := math.round(ui.SPACE_1 * scale + row + room.y + pad)
	x, y, widest: f32
	for pane, i in panes {
		if i >= len(out) {break}
		fit := pane.size.x > 0 && pane.size.y > 0 ? min(room.x / pane.size.x, room.y / pane.size.y) : 0
		thumb := [2]f32{math.round(pane.size.x * fit), math.round(pane.size.y * fit)}
		column := max(thumb.x, math.round(HIDDEN_PANES_COLUMN_MIN * scale * factor))
		tile := column + 2 * pad
		if x > 0 && x + tile > limit {
			x = 0
			y += height + gap
		}
		under := ui.SPACE_1 * scale + row
		out[i] = {
			rect      = {x, y, tile, height},
			title     = {x + pad, y + ui.SPACE_1 * scale, column, row},
			thumbnail = {
				x + pad + math.round((column - thumb.x) / 2),
				y + under + math.round((room.y - thumb.y) / 2),
				thumb.x,
				thumb.y,
			},
		}
		widest = max(widest, x + tile)
		x += tile + gap
	}
	return {widest, widest > 0 ? y + height : 0}
}

// A thumbnail's corner radius.
hidden_panes_thumbnail_radius :: proc(scale: f32) -> f32 {
	return ui.RADIUS_CONTROL * scale
}

// Opens the flyout: its frame, the hovered tile's highlight, and each tile's row of the pane's badge,
// title and status dot. False when the list has no room, and the caller draws nothing more. The panes'
// thumbnails go into their tiles next, then hidden_panes_flyout_finish.
hidden_panes_flyout_open :: proc(
	list: ^render.Draw_List,
	text: ^ui.Text,
	theme: Theme,
	surface: render.Rect,
	tiles: []Hidden_Panes_Tile,
	panes: []Hidden_Pane,
	hovered: int,
	width, height, scale: f32,
) -> (
	open: bool,
	result: render.Build_Status,
) {
	if !ui.popover_open(list, surface, theme, width, height, scale) {return}
	dot := HIDDEN_PANES_DOT * scale
	badge := ui.ICON_BUTTON * scale
	gap := ui.SPACE_2 * scale
	for pane, i in panes {
		if i >= len(tiles) {continue}
		tile := tiles[i]
		if i == hovered {
			radius := ui.RADIUS_CONTROL * scale
			ui.draw_rect(list, {rect = tile.rect, color = theme.hover, radius = radius})
			if theme.hover_edge.a > 0 {
				ui.draw_rect(list, {rect = tile.rect, color = theme.hover_edge, radius = radius, stroke = scale})
			}
		}
		row := tile.title
		mark := render.Rect{row.x, math.round(row.y + (row.height - badge) / 2), badge, badge}
		if pane.icon != .None {
			ui.icon_draw(list, pane.icon, mark, theme.text, ui.ICON_BUTTON, scale)
		} else if result = ui.badge_draw(list, text, theme, mark, pane.glyph, scale, pane.atlas); result != .Ok {
			return
		}
		status := render.Rect{row.x + row.width - dot, row.y + (row.height - dot) / 2, dot, dot}
		if pane.status.glyph == .None || pane.status.glyph == .Idle {
			ui.draw_rect(list, {rect = status, color = theme.faint, radius = dot / 2, stroke = scale})
		} else {
			ui.draw_rect(list, {rect = status, color = status_color(theme, pane.status.glyph), radius = dot / 2})
		}
		title_x := mark.x + badge + gap
		baseline := math.round(row.y + (row.height - text.line_height) / 2) + text.ascent
		result = ui.draw_fading_text(text, list, pane.title, title_x, baseline, theme.text,
			max(0, status.x - gap - title_x))
		if result != .Ok {return}
	}
	return true, .Ok
}

// Finishes the flyout over the thumbnails: a hairline round each, so a pane the colour of the flyout still
// reads as a window, and an accent ring round the shown pane's.
hidden_panes_flyout_finish :: proc(
	list: ^render.Draw_List,
	theme: Theme,
	surface: render.Rect,
	tiles: []Hidden_Panes_Tile,
	panes: []Hidden_Pane,
	scale: f32,
) {
	if render.push_layer(list, surface, ui.RADIUS_OVERLAY * scale) != .None {return}
	radius := hidden_panes_thumbnail_radius(scale)
	for pane, i in panes {
		if i >= len(tiles) || tiles[i].thumbnail.width < 1 {continue}
		if pane.shown {
			ring := 1.5 * scale
			r := tiles[i].thumbnail
			r = {r.x - ring, r.y - ring, r.width + 2 * ring, r.height + 2 * ring}
			ui.draw_rect(list, {rect = r, color = theme.accent, radius = radius + ring, stroke = ring})
		} else {
			ui.draw_rect(list, {rect = tiles[i].thumbnail, color = theme.border, radius = radius, stroke = 1})
		}
	}
}
