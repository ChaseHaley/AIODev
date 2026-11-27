package views

import "core:math"
import "cosmos:render"
import "cosmos:ui"

// A header's tab row (D-110): one tab per pane of its place, in tab order, in place of the badge, title and
// directory, with Add tab after the last tab. Tabs share the row's room evenly between the widths below; the
// tabs that still do not fit collapse into a chevron at the row's end, and the shown tab always stays. The
// row always keeps some empty room after Add tab, which drags the whole place.

HEADER_TAB_MAX_WIDTH :: f32(168)
HEADER_TAB_MIN_WIDTH :: f32(56)
// The most tabs a row places; the rest are in the chevron's list.
HEADER_TAB_SLOTS :: 32
// A tab narrower than this keeps its title and close button and drops its badge.
@(private = "file")
HEADER_TAB_BADGE_WIDTH :: f32(72)
// The least empty room a row keeps after Add tab.
@(private = "file")
HEADER_TABS_GRAB :: ui.SPACE_4
// The title room a header's buttons leave a row of `count` tabs: up to three tabs at their narrowest, Add
// tab, the chevron for any more and the empty room after them. The title starts past the badge, 28 DIPs
// after the row, and ends SPACE_2 before the buttons, so the row's room is the title's and 20 DIPs more; a
// further SPACE_1 keeps whole tabs from falling to rounding. Tabs are how the place is used, so buttons the
// palette also runs give way to them first.
header_tabs_title_minimum :: proc(count: int) -> f32 {
	row := f32(min(count, 3)) * HEADER_TAB_MIN_WIDTH + ui.HEIGHT_COMPACT + HEADER_TABS_GRAB
	if count > 3 {row += ui.HEIGHT_COMPACT}
	return row - ui.ICON_BUTTON
}

// Where a header's tabs go. Slot i holds tab `first + i` at rest; a gap opened for a dropped or moved tab
// shifts tabs by whole slots (Header_Tab_Face.offset).
Header_Tabs :: struct {
	// The room the row lays out in: from just inside the card to where the title's room ends.
	room:          render.Rect,
	first, count:  int,
	total:         int,
	pitch, scale:  f32,
	slots:         [HEADER_TAB_SLOTS]render.Rect,
	add, overflow: render.Rect,
}

// A tab of a header: the pane it stands for, in tab order.
Header_Tab :: struct {
	index: int,
}

// A tab's close button.
Header_Tab_Close :: struct {
	index: int,
}

// Add tab, after the last tab.
Header_Tab_Add :: struct {}

// The chevron listing every tab, while some do not fit.
Header_Tab_Overflow :: struct {}

// Lays out `total` tabs of which tab `shown` shows across a header's `panel`, from just inside the card to
// `room_end`, where the title's room left by the program status ends.
header_tabs_layout :: proc(panel: render.Rect, room_end: f32, total, shown: int, scale: f32) -> Header_Tabs {
	t := Header_Tabs {
		total = total,
		scale = scale,
	}
	start := panel.x + ui.SPACE_1 * scale
	end := max(start, room_end)
	t.room = {start, panel.y, end - start, panel.height}
	button := ui.HEIGHT_COMPACT * scale
	height := min(button, panel.height)
	y := panel.y + (panel.height - height) / 2
	if total <= 0 {return t}
	room := max(0, end - start - button - HEADER_TABS_GRAB * scale)
	t.pitch = min(HEADER_TAB_MAX_WIDTH * scale, room / f32(total))
	t.count = total
	minimum := HEADER_TAB_MIN_WIDTH * scale
	if t.pitch < minimum || total > HEADER_TAB_SLOTS {
		room = max(0, room - button)
		t.count = min(total, clamp(int(room / minimum), 1, HEADER_TAB_SLOTS))
		t.pitch = room / f32(t.count)
		t.overflow = {end - button, y, button, height}
		if shown >= t.count {t.first = min(shown - t.count + 1, total - t.count)}
	}
	t.pitch = math.floor(t.pitch)
	for i in 0 ..< t.count {t.slots[i] = {start + f32(i) * t.pitch, y, t.pitch, height}}
	t.add = {start + f32(t.count) * t.pitch, y, button, height}
	limit := (t.overflow.width > 0 ? t.overflow.x : end) - button - HEADER_TABS_GRAB * scale
	t.add.x = min(t.add.x, limit)
	return t
}

// The tab drawn in `slot`, a pixel in from each side so neighbours stand apart.
header_tab_tile :: proc(slot: render.Rect, scale: f32) -> render.Rect {
	return {slot.x + scale, slot.y, max(0, slot.width - 2 * scale), slot.height}
}

// The close button of the tab in `slot`, at its right end.
header_tab_close_rect :: proc(slot: render.Rect, scale: f32) -> render.Rect {
	size := ui.SPACE_4 * scale
	tile := header_tab_tile(slot, scale)
	return {tile.x + tile.width - ui.SPACE_1 * scale - size, tile.y + (tile.height - size) / 2, size, size}
}

// What a point on the tab row does, or nil on its empty part and outside it.
@(private)
header_tabs_hit :: proc(t: Header_Tabs, x, y: f32) -> Header_Tabs_Target {
	if !render.rect_contains(t.room, x, y) {return nil}
	if render.rect_contains(t.overflow, x, y) {return Header_Tab_Overflow{}}
	if render.rect_contains(t.add, x, y) {return Header_Tab_Add{}}
	for i in 0 ..< t.count {
		if !render.rect_contains(t.slots[i], x, y) {continue}
		if render.rect_contains(header_tab_close_rect(t.slots[i], t.scale), x, y) {
			return Header_Tab_Close{t.first + i}
		}
		return Header_Tab{t.first + i}
	}
	return nil
}

@(private)
Header_Tabs_Target :: union {
	Header_Tab,
	Header_Tab_Close,
	Header_Tab_Add,
	Header_Tab_Overflow,
}

// Where a tab dropped at `x` goes in tab order: before the first tab whose middle lies past it. `skip`, a
// tab being moved within the row, or -1, is left out, so the answer counts the other tabs only.
header_tabs_index_at :: proc(t: Header_Tabs, x: f32, skip := -1) -> int {
	index := t.first
	if skip >= 0 && skip < t.first {index -= 1}
	slot := 0
	for i in 0 ..< t.count {
		if t.first + i == skip {continue}
		middle := t.slots[0].x + (f32(slot) + 0.5) * t.pitch
		if x < middle {return index}
		index += 1
		slot += 1
	}
	return index
}

// How one tab draws. `offset` is how many slots it sits from its own, as a gap opens; `hover` and `press`
// are its control motion and `close` its close button's hover.
Header_Tab_Face :: struct {
	title:                   string,
	badge:                   string,
	atlas:                   render.Rect,
	icon:                    ui.Icon,
	status:                  Status_Mark,
	status_phase:            f32,
	hover, press, close:     f32,
	offset:                  f32,
}

// A tab row as drawn: its layout and the faces of its visible tabs, slot by slot. `shown` is the shown
// tab's index. A drop's ghost tab sits in slot position `ghost` at `ghost_opacity`, or nowhere at -1; a tab
// moved within the row, `lifted`, follows the pointer at `lifted_x`.
Header_Tabs_Draw :: struct {
	layout:              Header_Tabs,
	faces:               [HEADER_TAB_SLOTS]Header_Tab_Face,
	shown:               int,
	ghost:               f32,
	ghost_face:          Header_Tab_Face,
	ghost_opacity:       f32,
	lifted:              int,
	lifted_x:            f32,
	add, overflow:       ui.Control_Motion,
	add_offset:          f32,
}

// Draws the tab row over a header panel drawn by header_draw. The shown tab carries the accent underline
// while its pane is `focused`, a faint one otherwise.
header_tabs_draw :: proc(
	list: ^render.Draw_List,
	text: ^ui.Text,
	theme: Theme,
	d: ^Header_Tabs_Draw,
	focused: bool,
	scale: f32,
	pointer: [2]f32,
) -> render.Build_Status {
	t := d.layout
	if render.push_layer(list, t.room) != .None {return .Ok}
	lifted: Maybe(int)
	for i in 0 ..< t.count {
		index := t.first + i
		if index == d.lifted {lifted = i; continue}
		slot := t.slots[i]
		slot.x += d.faces[i].offset * t.pitch
		if result := header_tab_draw(list, text, theme, slot, d.faces[i], index == d.shown, focused, scale,
			pointer); result != .Ok {return result}
	}
	if d.ghost >= 0 && t.pitch > 0 {
		slot := render.Rect{t.room.x + d.ghost * t.pitch, t.slots[0].y, t.pitch, t.slots[0].height}
		if result := header_tab_ghost_draw(list, text, theme, slot, d.ghost_face, d.ghost_opacity, scale);
		   result != .Ok {return result}
	}
	add := t.add
	add.x += d.add_offset * t.pitch
	if overflow_end := t.overflow.width > 0 ? t.overflow.x : t.room.x + t.room.width;
	   add.x + add.width <= overflow_end {
		if ui.icon_button_draw(list, theme, add, .Add, d.add.hover.value, d.add.press.value, scale, pointer,
			ui.ICON_INDICATOR, ui.RADIUS_CONTROL) != .None {return .Ok}
	}
	if t.overflow.width > 0 {
		if ui.icon_button_draw(list, theme, t.overflow, .Chevron_Down, d.overflow.hover.value,
			d.overflow.press.value, scale, pointer, ui.ICON_INDICATOR, ui.RADIUS_CONTROL) != .None {return .Ok}
	}
	if i, moving := lifted.?; moving {
		slot := t.slots[i]
		slot.x = d.lifted_x
		if render.push_layer(list, t.room) != .None {return .Ok}
		return header_tab_draw(list, text, theme, slot, d.faces[i], true, focused, scale, pointer)
	}
	return .Ok
}

// One tab in `slot`: the shown tab on a hairline-edged tile with its underline, any other on the hover
// alone; then badge, title fading over its last fifth, program status and, on hover or when shown, close.
@(private = "file")
header_tab_draw :: proc(
	list: ^render.Draw_List,
	text: ^ui.Text,
	theme: Theme,
	slot: render.Rect,
	face: Header_Tab_Face,
	shown, focused: bool,
	scale: f32,
	pointer: [2]f32,
) -> render.Build_Status {
	tile := header_tab_tile(slot, scale)
	if tile.width <= 0 {return .Ok}
	radius := ui.RADIUS_CONTROL * scale
	if shown {
		fill := theme.hover
		fill.a = max(fill.a, 0.05)
		ui.draw_rect(list, {rect = tile, color = fill, radius = radius})
		ui.draw_rect(list, {rect = tile, color = theme.border, radius = radius, stroke = scale})
		underline := render.Rect {
			tile.x + 10 * scale,
			tile.y + tile.height,
			max(0, tile.width - 20 * scale),
			2 * scale,
		}
		mark := focused ? theme.accent : theme.faint
		ui.draw_rect(list, {rect = underline, color = mark, radius = ui.pill_radius(underline)})
	}
	b := ui.Button {
		rect    = tile,
		hover   = face.hover,
		press   = face.press,
		radius  = ui.RADIUS_CONTROL,
		on_tint = shown,
	}
	lifted_tile, ink, err := ui.button_draw(list, theme, b, scale, pointer)
	if err != .None {return .Ok}
	if shown {ink = theme.text}
	x := lifted_tile.x + ui.SPACE_1 * scale
	right := lifted_tile.x + lifted_tile.width - ui.SPACE_1 * scale
	close := header_tab_close_rect(slot, scale)
	close.y = lifted_tile.y + (lifted_tile.height - close.height) / 2
	right = close.x - ui.SPACE_1 * scale
	if tile.width >= HEADER_TAB_BADGE_WIDTH * scale {
		size := ui.ICON_BUTTON * scale
		badge := render.Rect{x, lifted_tile.y + (lifted_tile.height - size) / 2, size, size}
		if face.icon != .None {
			ui.icon_draw(list, face.icon, badge, ink, ui.ICON_BUTTON, scale)
		} else if result := ui.badge_draw(list, text, theme, badge, face.badge, scale, face.atlas);
		   result != .Ok {return result}
		x += size + ui.SPACE_2 * scale
	}
	if face.status.glyph != .None {
		size := ui.ICON_INDICATOR * scale
		mark := render.Rect{right - size, lifted_tile.y + (lifted_tile.height - size) / 2, size, size}
		if result := status_glyph_draw(list, text, theme, mark, face.status, face.status_phase, scale);
		   result != .Ok {return result}
		right = mark.x - ui.SPACE_1 * scale
	}
	body := ui.text_styled(text, .Body)
	baseline := lifted_tile.y + (lifted_tile.height - body.line_height) / 2 + body.ascent
	if result := ui.draw_fading_text(&body, list, face.title, x, baseline, ink, max(0, right - x));
	   result != .Ok {return result}
	reveal := shown ? 1 : face.hover
	if reveal <= 0 {return .Ok}
	press := theme.pressed
	press.a *= face.close
	ui.draw_rect(list, {rect = close, color = press, radius = ui.RADIUS_CONTROL * scale})
	close_ink := face.close > 0 ? theme.text : theme.muted
	close_ink.a *= reveal
	ui.icon_draw(list, .Close, close, close_ink, ui.ICON_INDICATOR, scale)
	return .Ok
}

// The tab a drop would add, where it would land: the accent's soft fill and an accent hairline around the
// carried pane's badge and title.
@(private = "file")
header_tab_ghost_draw :: proc(
	list: ^render.Draw_List,
	text: ^ui.Text,
	theme: Theme,
	slot: render.Rect,
	face: Header_Tab_Face,
	opacity, scale: f32,
) -> render.Build_Status {
	tile := header_tab_tile(slot, scale)
	if tile.width <= 0 || opacity <= 0 {return .Ok}
	radius := ui.RADIUS_CONTROL * scale
	soft := theme.accent
	soft.a = 0.14 * opacity
	ui.draw_rect(list, {rect = tile, color = soft, radius = radius})
	edge := theme.accent
	edge.a *= 0.5 * opacity
	ui.draw_rect(list, {rect = tile, color = edge, radius = radius, stroke = scale})
	x := tile.x + ui.SPACE_1 * scale
	ink := theme.text
	ink.a *= opacity
	if tile.width >= HEADER_TAB_BADGE_WIDTH * scale {
		size := ui.ICON_BUTTON * scale
		badge := render.Rect{x, tile.y + (tile.height - size) / 2, size, size}
		if face.icon != .None {
			ui.icon_draw(list, face.icon, badge, ink, ui.ICON_BUTTON, scale)
		} else if result := ui.badge_draw(list, text, theme, badge, face.badge, scale, face.atlas);
		   result != .Ok {return result}
		x += size + ui.SPACE_2 * scale
	}
	body := ui.text_styled(text, .Body)
	baseline := tile.y + (tile.height - body.line_height) / 2 + body.ascent
	return ui.draw_fading_text(&body, list, face.title, x, baseline, ink,
		max(0, tile.x + tile.width - ui.SPACE_1 * scale - x))
}
