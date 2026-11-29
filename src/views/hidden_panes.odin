package views

import "cosmos:render"
import "cosmos:ui"

// One tiled pane of a tab whose view shows part of it, for the glyph and map that show the rest.
Hidden_Pane :: struct {
	// Where the pane sits in the tab, as fractions of the tiled area.
	rect:   render.Rect,
	title:  string,
	status: Status_Mark,
	// The pane's badge, as its header shows it: a content icon, else a keycap glyph or program art.
	icon:   ui.Icon,
	glyph:  string,
	atlas:  render.Rect,
	// A pane the view shows.
	shown:  bool,
}

// A place with tabs among the tiled panes: its strip, as fractions of the tiled area, how many tabs it has,
// the one it shows, and whether the view shows the place.
Hidden_Place :: struct {
	strip:       render.Rect,
	tabs, shown: int,
	current:     bool,
}

// The header glyph: the layout in miniature, in a compact box that takes the hover.
HIDDEN_PANES_GLYPH :: [2]f32{20, 14}
HIDDEN_PANES_GLYPH_BOX :: [2]f32{28, ui.HEIGHT_COMPACT}
// The map's width; its height follows the tiled area's shape, so every card has one scale (D-089).
@(private = "file")
HIDDEN_PANES_MAP_WIDTH :: f32(340)
@(private = "file")
HIDDEN_PANES_CELL_GAP :: f32(2)
@(private = "file")
HIDDEN_PANES_DOT :: f32(6)
// The widest a tab's tick over a place grows, and the tallest it stands on the map.
@(private = "file")
HIDDEN_PANES_TICK :: f32(24)
@(private = "file")
HIDDEN_PANES_TICK_HEIGHT :: f32(5)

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

// The glyph inside `box`: the shown panes filled in the accent, a pane with a status outlined in its
// colour, the rest outlined faintly, and over each place with tabs a tick per tab, its shown tab's filled.
// `open` draws the box pressed while the map shows.
hidden_panes_glyph_draw :: proc(
	list: ^render.Draw_List,
	theme: Theme,
	box: render.Rect,
	panes: []Hidden_Pane,
	places: []Hidden_Place,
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
	for place in places {
		strip := hidden_panes_place(area, place.strip, 0)
		strip.y, strip.height = strip.y + strip.height / 2 - scale / 2, scale
		hidden_panes_ticks_draw(list, theme, strip, place, scale, scale)
	}
}

// A tick per tab of `place` along `strip`, left to right, `gap` apart and at most HIDDEN_PANES_TICK wide:
// the shown tab's filled, in the accent while the view shows the place, the others outlined faintly.
@(private = "file")
hidden_panes_ticks_draw :: proc(
	list: ^render.Draw_List,
	theme: Theme,
	strip: render.Rect,
	place: Hidden_Place,
	gap, scale: f32,
) {
	if place.tabs < 1 || strip.width <= 0 || strip.height <= 0 {return}
	n := f32(place.tabs)
	width := min((strip.width - (n - 1) * gap) / n, HIDDEN_PANES_TICK * scale)
	if width < scale {return}
	radius := min(1.5 * scale, width / 2, strip.height / 2)
	for i in 0 ..< place.tabs {
		r := render.Rect{strip.x + f32(i) * (width + gap), strip.y, width, strip.height}
		if i == place.shown {
			ui.draw_rect(list, {rect = r, color = place.current ? theme.accent : theme.muted, radius = radius})
		} else {
			ui.draw_rect(list, {rect = r, color = theme.faint, radius = radius, stroke = min(scale, strip.height)})
		}
	}
}

// Over each place with tabs in the map, a tick per tab across its strip, its shown tab's filled.
hidden_panes_map_places :: proc(
	list: ^render.Draw_List,
	theme: Theme,
	surface: render.Rect,
	places: []Hidden_Place,
	scale: f32,
) {
	inner := hidden_panes_map_inner(surface, scale)
	pad := HIDDEN_PANES_CELL_GAP * scale
	for place in places {
		strip := hidden_panes_place(inner, place.strip, 0)
		height := clamp(strip.height - 2 * pad, scale, HIDDEN_PANES_TICK_HEIGHT * scale)
		strip = {strip.x + pad, strip.y + (strip.height - height) / 2, strip.width - 2 * pad, height}
		hidden_panes_ticks_draw(list, theme, strip, place, pad, scale)
	}
}

// The map under the glyph `box`, its right edge just past the glyph's, kept inside a `width` by `height`
// window. Inside its padding it has the shape of the tiled `area`, narrowing when the window has too little
// room below the glyph.
hidden_panes_map_rect :: proc(box: render.Rect, area: [2]f32, width, height, scale: f32) -> render.Rect {
	pad := ui.SPACE_2 * scale
	inset := ui.SPACE_1 * scale
	y := box.y + box.height + inset
	shape := area.x > 0 ? area.y / area.x : 0
	inner := [2]f32{HIDDEN_PANES_MAP_WIDTH * scale - 2 * pad, 0}
	inner.y = inner.x * shape
	room := max(0, height - y - inset - 2 * pad)
	if inner.y > room {inner = {shape > 0 ? room / shape : 0, room}}
	size := inner + 2 * pad
	x := clamp(box.x + box.width + inset - size.x, inset, max(inset, width - size.x - inset))
	return {x, y, size.x, size.y}
}

// The map's area inside its padding, which the tiled area's fractions fill.
@(private = "file")
hidden_panes_map_inner :: proc(surface: render.Rect, scale: f32) -> render.Rect {
	pad := ui.SPACE_2 * scale
	return {surface.x + pad, surface.y + pad, max(0, surface.width - 2 * pad), max(0, surface.height - 2 * pad)}
}

// The map's cell for each of `panes`, in order.
hidden_panes_map_cells :: proc(surface: render.Rect, panes: []Hidden_Pane, scale: f32, out: []render.Rect) {
	inner := hidden_panes_map_inner(surface, scale)
	for pane, i in panes {
		if i >= len(out) {break}
		out[i] = hidden_panes_place(inner, pane.rect, HIDDEN_PANES_CELL_GAP * scale)
	}
}

// Opens the map: its frame and every pane's card. False when the list has no room, and the caller draws
// nothing more. Each pane's preview goes into its card next (hidden_panes_card_preview), then
// hidden_panes_map_labels.
hidden_panes_map_open :: proc(
	list: ^render.Draw_List,
	theme: Theme,
	surface: render.Rect,
	cells: []render.Rect,
	width, height, scale: f32,
) -> bool {
	if !ui.popover_open(list, surface, theme, width, height, scale) {return false}
	for r in cells {
		ui.draw_rect(list, {rect = r, color = theme.border, radius = hidden_panes_card_radius(r, scale)})
	}
	return true
}

// The height of the label band across a card's top.
@(private = "file")
hidden_panes_band_height :: proc(text: ^ui.Text, scale: f32) -> f32 {
	return ui.text_styled(text, .Detail).line_height + 2 * ui.SPACE_1 * scale
}

// Where a card shows its pane's preview: below its label band, so the band never covers the content's top.
hidden_panes_card_preview :: proc(text: ^ui.Text, card: render.Rect, scale: f32) -> render.Rect {
	band := min(card.height, hidden_panes_band_height(text, scale))
	return {card.x, card.y + band, card.width, card.height - band}
}

// A card's corner radius.
hidden_panes_card_radius :: proc(card: render.Rect, scale: f32) -> f32 {
	return min(ui.RADIUS_CONTROL * scale, card.width / 2, card.height / 2)
}

// Finishes the map over the previews: each card's label, the pane's badge, title and status dot on a band
// across its top, then the shown pane's accent ring and the hovered pane's ring.
hidden_panes_map_labels :: proc(
	list: ^render.Draw_List,
	text: ^ui.Text,
	theme: Theme,
	surface: render.Rect,
	cells: []render.Rect,
	panes: []Hidden_Pane,
	hovered: int,
	scale: f32,
) -> render.Build_Status {
	small := ui.text_styled(text, .Detail)
	pad := ui.SPACE_1 * scale
	dot := HIDDEN_PANES_DOT * scale
	badge := ui.ICON_INDICATOR * scale
	for pane, i in panes {
		r := cells[i]
		radius := hidden_panes_card_radius(r, scale)
		if render.push_layer(list, r, radius) != .None {return .Ok}
		band := render.Rect{r.x, r.y, r.width, hidden_panes_band_height(text, scale)}
		veil := theme.surface
		veil.a *= 0.85
		ui.draw_rect(list, {rect = band, color = veil})
		ink := pane.shown || i == hovered ? theme.text : theme.muted
		mark := render.Rect{band.x + pad, band.y + (band.height - badge) / 2, badge, badge}
		if pane.icon != .None {
			ui.icon_draw(list, pane.icon, mark, ink, ui.ICON_INDICATOR, scale)
		} else if result := ui.badge_draw(list, text, theme, mark, pane.glyph, scale, pane.atlas);
		   result != .Ok {return result}
		status := render.Rect{band.x + band.width - pad - dot, band.y + (band.height - dot) / 2, dot, dot}
		if pane.status.glyph == .None || pane.status.glyph == .Idle {
			ui.draw_rect(list, {rect = status, color = theme.faint, radius = dot / 2, stroke = scale})
		} else {
			ui.draw_rect(list, {rect = status, color = status_color(theme, pane.status.glyph), radius = dot / 2})
		}
		title_x := mark.x + badge + pad
		baseline := band.y + pad + small.ascent
		if result := ui.draw_fading_text(&small, list, pane.title, title_x, baseline, ink,
			   max(0, status.x - pad - title_x)); result != .Ok {return result}
		if pane.shown {
			ui.draw_rect(list, {rect = r, color = theme.accent, radius = radius, stroke = 1.5 * scale})
		} else if i == hovered {
			ui.draw_rect(list, {rect = r, color = theme.muted, radius = radius, stroke = 1.5 * scale})
		}
		if render.push_layer(list, surface, ui.RADIUS_OVERLAY * scale) != .None {return .Ok}
	}
	return .Ok
}
