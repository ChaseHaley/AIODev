package views

import "core:math"
import "cosmos:render"
import "cosmos:ui"

// A place with tabs (D-112) shows its tabs in a strip across its top, above the plate its shown tab's panes
// sit on. The tabs stand on the strip's bottom edge, so the selected tab opens into the plate below it.
// Tabs share the strip's room evenly between the widths below; the tabs that still do not fit go to an
// overflow list at the strip's end, and the shown tab always stays. The strip always keeps some empty room
// after +, which drags the whole place.
PLACE_STRIP_HEIGHT :: f32(32)
PLACE_TAB_HEIGHT :: ui.HEIGHT_TOOLBAR
PLACE_TAB_MAX_WIDTH :: f32(190)
PLACE_TAB_MIN_WIDTH :: f32(64)
// The most tabs a strip places; the rest are in the overflow list.
PLACE_STRIP_SLOTS :: 16
// The plate's corners; a tab's top corners are rounder than a control's so tab and plate read as one shape.
PLATE_RADIUS :: f32(8)
@(private = "file")
PLACE_TAB_RADIUS :: f32(6)
@(private = "file")
PLACE_TAB_GAP :: f32(2)
@(private = "file")
PLACE_TAB_PAD_LEFT :: f32(10)
@(private = "file")
PLACE_TAB_PAD_RIGHT :: f32(5)
@(private = "file")
PLACE_TAB_CLOSE :: f32(18)
// How far the rear badge of a tab of several panes sits right of the front one, and the front one below it.
@(private = "file")
PLACE_TAB_STACK_SHIFT :: [2]f32{7, 4}
// The least empty room a strip keeps after +.
@(private = "file")
PLACE_STRIP_GRAB :: ui.SPACE_4

// Where a strip's tabs go. Slot i holds tab `first + i` at rest; a gap opened for a dropped or moved tab
// shifts tabs by whole slots (Place_Tab_Face.offset).
Place_Strip :: struct {
	strip:         render.Rect,
	first, count:  int,
	total:         int,
	pitch, scale:  f32,
	slots:         [PLACE_STRIP_SLOTS]render.Rect,
	add, overflow: render.Rect,
}

// A tab of a strip, by its index in the place's tab order.
Place_Tab :: struct {
	index: int,
}

// A tab's close button.
Place_Tab_Close :: struct {
	index: int,
}

// +, after the last tab: a new shell tab at the place's end.
Place_Tab_Add :: struct {}

// The overflow list button at the strip's end, while some tabs do not fit.
Place_Tab_Overflow :: struct {}

// What a point on a strip does, or nil for its empty part.
Place_Strip_Target :: union {
	Place_Tab,
	Place_Tab_Close,
	Place_Tab_Add,
	Place_Tab_Overflow,
}

// Lays out `total` tabs of which tab `shown` shows across `strip`, from its left edge, which is the plate's.
place_strip_layout :: proc(strip: render.Rect, total, shown: int, scale: f32) -> Place_Strip {
	s := Place_Strip {
		strip = strip,
		total = total,
		scale = scale,
	}
	if total <= 0 {return s}
	height := min(PLACE_TAB_HEIGHT * scale, strip.height)
	y := strip.y + strip.height - height
	button := PLACE_TAB_HEIGHT * scale
	gap := PLACE_TAB_GAP * scale
	end := strip.x + strip.width
	room := max(0, strip.width - gap - button - PLACE_STRIP_GRAB * scale)
	width := min(PLACE_TAB_MAX_WIDTH * scale, (room - gap * f32(total - 1)) / f32(total))
	s.count = total
	minimum := PLACE_TAB_MIN_WIDTH * scale
	if width < minimum || total > PLACE_STRIP_SLOTS {
		room = max(0, room - button - gap)
		s.count = min(total, clamp(int((room + gap) / (minimum + gap)), 1, PLACE_STRIP_SLOTS))
		width = (room - gap * f32(s.count - 1)) / f32(s.count)
		s.overflow = {end - button, y, button, height}
		if shown >= s.count {s.first = min(shown - s.count + 1, total - s.count)}
	}
	width = max(0, math.floor(width))
	s.pitch = width + gap
	for i in 0 ..< s.count {s.slots[i] = {strip.x + f32(i) * s.pitch, y, width, height}}
	s.add = {strip.x + f32(s.count) * s.pitch, y, button, height}
	return s
}

// The close button of the tab in `slot`, at its right end.
place_tab_close_rect :: proc(slot: render.Rect, scale: f32) -> render.Rect {
	size := PLACE_TAB_CLOSE * scale
	return {
		slot.x + slot.width - PLACE_TAB_PAD_RIGHT * scale - size,
		slot.y + (slot.height - size) / 2,
		size,
		size,
	}
}

// What a point on the strip does: nil on its empty part and outside it.
place_strip_hit :: proc(s: Place_Strip, x, y: f32) -> Place_Strip_Target {
	if !render.rect_contains(s.strip, x, y) {return nil}
	if render.rect_contains(s.overflow, x, y) {return Place_Tab_Overflow{}}
	if render.rect_contains(s.add, x, y) {return Place_Tab_Add{}}
	for i in 0 ..< s.count {
		if !render.rect_contains(s.slots[i], x, y) {continue}
		if render.rect_contains(place_tab_close_rect(s.slots[i], s.scale), x, y) {
			return Place_Tab_Close{s.first + i}
		}
		return Place_Tab{s.first + i}
	}
	return nil
}

// Where a tab dropped at `x` goes in tab order: before the first tab whose middle lies past it. `skip`, a
// tab being moved within the strip, or -1, is left out, so the answer counts the other tabs only.
place_strip_index_at :: proc(s: Place_Strip, x: f32, skip := -1) -> int {
	index := s.first
	if skip >= 0 && skip < s.first {index -= 1}
	slot := 0
	for i in 0 ..< s.count {
		if s.first + i == skip {continue}
		middle := s.strip.x + f32(slot) * s.pitch + s.slots[0].width / 2
		if x < middle {return index}
		index += 1
		slot += 1
	}
	return index
}

// A program icon as a header badge shows it: a glyph, an icon from the atlas, or a drawn icon.
Place_Tab_Icon :: struct {
	badge: string,
	atlas: render.Rect,
	icon:  ui.Icon,
}

// How one tab draws: its title and icon, with `rear` behind `front` for a tab of several panes; `offset`
// is how many slots it sits from its own as a gap opens; `hover` and `close` are its own and its close
// button's hover.
Place_Tab_Face :: struct {
	title:               string,
	front, rear:         Place_Tab_Icon,
	stacked:             bool,
	status:              Status_Mark,
	status_phase:        f32,
	hover, close, offset: f32,
}

// A strip as drawn: its layout and the faces of its visible tabs, slot by slot. `shown` is the shown tab's
// index and `underline` the slot its underline is at, from the first visible one, sliding between them. A
// drop's ghost tab sits in slot position `ghost` at `ghost_opacity`, or nowhere at -1; a tab moved along
// the strip, `lifted`, follows the pointer at `lifted_x`.
Place_Strip_Draw :: struct {
	layout:        Place_Strip,
	faces:         [PLACE_STRIP_SLOTS]Place_Tab_Face,
	shown:         int,
	underline:     f32,
	ghost:         f32,
	ghost_face:    Place_Tab_Face,
	ghost_opacity: f32,
	lifted:        int,
	lifted_x:      f32,
	add, overflow: ui.Control_Motion,
	add_offset:    f32,
}

// The plate below a strip, which the shown tab's panes sit on. Under a selected first tab its top-left
// corner is square, so the tab and the plate join along a straight edge.
place_plate_draw :: proc(
	list: ^render.Draw_List,
	theme: Theme,
	plate: render.Rect,
	square_corner: bool,
	scale: f32,
) {
	radius := min(PLATE_RADIUS * scale, plate.width / 2, plate.height / 2)
	ui.draw_rect(list, {rect = plate, color = theme.plate, radius = radius})
	if square_corner {ui.draw_rect(list, {rect = {plate.x, plate.y, radius, radius}, color = theme.plate})}
}

// Draws a strip laid out by place_strip_layout: its tabs, the selected one in the plate's colour above the
// plate with the accent underline, then + and the overflow button.
place_strip_draw :: proc(
	list: ^render.Draw_List,
	text: ^ui.Text,
	theme: Theme,
	d: ^Place_Strip_Draw,
	scale: f32,
	pointer: [2]f32,
) -> render.Build_Status {
	s := d.layout
	if render.push_layer(list, s.strip) != .None {return .Ok}
	lifted: Maybe(int)
	for i in 0 ..< s.count {
		index := s.first + i
		if index == d.lifted {lifted = i; continue}
		slot := s.slots[i]
		slot.x += d.faces[i].offset * s.pitch
		shown := index == d.shown
		if result := place_tab_draw(list, text, theme, slot, s.strip, d.faces[i], shown, scale, pointer);
		   result != .Ok {return result}
	}
	if d.ghost >= 0 && s.count > 0 {
		slot := s.slots[0]
		slot.x = s.strip.x + d.ghost * s.pitch
		if result := place_tab_ghost_draw(list, text, theme, slot, d.ghost_face, d.ghost_opacity, scale);
		   result != .Ok {return result}
	}
	if d.lifted != d.shown && s.count > 0 {
		slot := s.slots[0]
		slot.x = s.strip.x + d.underline * s.pitch
		place_tab_underline_draw(list, theme, slot, scale)
	}
	add := s.add
	add.x += d.add_offset * s.pitch
	if overflow_end := s.overflow.width > 0 ? s.overflow.x : s.strip.x + s.strip.width;
	   add.x + add.width <= overflow_end {
		if ui.icon_button_draw(list, theme, add, .Add, d.add.hover.value, d.add.press.value, scale, pointer,
			ui.ICON_INDICATOR, ui.RADIUS_CONTROL) != .None {return .Ok}
	}
	if s.overflow.width > 0 {
		if ui.icon_button_draw(list, theme, s.overflow, .Chevron_Down, d.overflow.hover.value,
			d.overflow.press.value, scale, pointer, ui.ICON_INDICATOR, ui.RADIUS_CONTROL) != .None {return .Ok}
	}
	if i, moving := lifted.?; moving {
		slot := s.slots[i]
		slot.x = d.lifted_x
		if result := place_tab_draw(list, text, theme, slot, s.strip, d.faces[i], true, scale, pointer);
		   result != .Ok {return result}
		if d.lifted == d.shown {place_tab_underline_draw(list, theme, slot, scale)}
	}
	return .Ok
}

// The selected tab's accent bar along its bottom edge, inset from its sides.
@(private = "file")
place_tab_underline_draw :: proc(list: ^render.Draw_List, theme: Theme, slot: render.Rect, scale: f32) {
	inset := PLACE_TAB_PAD_LEFT * scale
	width := max(0, slot.width - 2 * inset)
	bar := render.Rect{slot.x + inset, slot.y + slot.height - 2 * scale, width, 2 * scale}
	ui.draw_rect(list, {rect = bar, color = theme.accent, radius = ui.pill_radius(bar)})
}

// A tab's shape: rounded top corners, square bottom ones, so the selected tab runs into the plate. It is one
// rounded rect reaching past the tab's bottom, clipped to the tab, as two overlapping rects would darken a
// translucent hover where they overlap. The strip's clip, `strip`, applies again after it.
@(private = "file")
place_tab_shape_draw :: proc(
	list: ^render.Draw_List,
	slot, strip: render.Rect,
	color: render.Color,
	scale: f32,
) {
	radius := min(PLACE_TAB_RADIUS * scale, slot.width / 2, slot.height / 2)
	if render.push_layer(list, strip_intersect(slot, strip)) != .None {return}
	shape := render.Rect{slot.x, slot.y, slot.width, slot.height + radius}
	ui.draw_rect(list, {rect = shape, color = color, radius = radius})
	_ = render.push_layer(list, strip)
}

// One tab in `slot`: the selected one in the plate's colour, another on its hover alone; then its icon,
// title fading at its end, program status and, on hover or when selected, close.
@(private = "file")
place_tab_draw :: proc(
	list: ^render.Draw_List,
	text: ^ui.Text,
	theme: Theme,
	slot, strip: render.Rect,
	face: Place_Tab_Face,
	selected: bool,
	scale: f32,
	pointer: [2]f32,
) -> render.Build_Status {
	if slot.width <= 0 {return .Ok}
	fill := theme.window
	if selected {
		fill = theme.plate
		place_tab_shape_draw(list, slot, strip, fill, scale)
	} else if face.hover > 0 {
		hover := theme.hover
		hover.a *= face.hover
		place_tab_shape_draw(list, slot, strip, hover, scale)
	}
	ink := selected ? theme.text : theme.muted
	x := slot.x + PLACE_TAB_PAD_LEFT * scale
	close := place_tab_close_rect(slot, scale)
	reveal := selected ? 1 : face.hover
	right := reveal > 0 ? close.x : slot.x + slot.width - PLACE_TAB_PAD_RIGHT * scale
	if result := place_tab_icons_draw(list, text, theme, slot, x, face, fill, ink, scale); result != .Ok {
		return result
	}
	x += (ui.ICON_BUTTON + (face.stacked ? PLACE_TAB_STACK_SHIFT.x : 0) + ui.SPACE_2) * scale
	if face.status.glyph != .None {
		size := ui.ICON_INDICATOR * scale
		mark := render.Rect{right - ui.SPACE_1 * scale - size, slot.y + (slot.height - size) / 2, size, size}
		if result := status_glyph_draw(list, text, theme, mark, face.status, face.status_phase, scale);
		   result != .Ok {return result}
		right = mark.x
	}
	body := ui.text_styled(text, .Body)
	baseline := slot.y + (slot.height - body.line_height) / 2 + body.ascent
	room := max(0, right - ui.SPACE_1 * scale - x)
	if result := ui.draw_fading_text(&body, list, face.title, x, baseline, ink, room);
	   result != .Ok {return result}
	if reveal <= 0 {return .Ok}
	press := theme.pressed
	press.a *= face.close
	ui.draw_rect(list, {rect = close, color = press, radius = ui.RADIUS_CONTROL * scale})
	close_ink := face.close > 0 ? theme.text : theme.muted
	close_ink.a *= reveal
	ui.icon_draw(list, .Close, close, close_ink, ui.ICON_INDICATOR, scale)
	return .Ok
}

// A tab's program icon at `x`; for a tab of several panes, a rear badge shifted right at 60% behind the
// front one, which sits lower inside a ring of the tab's `fill`, as an app tab of a split shows them.
@(private = "file")
place_tab_icons_draw :: proc(
	list: ^render.Draw_List,
	text: ^ui.Text,
	theme: Theme,
	slot: render.Rect,
	x: f32,
	face: Place_Tab_Face,
	fill, ink: render.Color,
	scale: f32,
) -> render.Build_Status {
	size := ui.ICON_BUTTON * scale
	y := slot.y + (slot.height - size) / 2
	if !face.stacked {return place_tab_icon_draw(list, text, theme, {x, y, size, size}, face.front, ink, scale)}
	shift := PLACE_TAB_STACK_SHIFT * scale
	rear := render.Rect{x + shift.x, y - shift.y / 2, size, size}
	if result := place_tab_icon_draw(list, text, theme, rear, face.rear, ink, scale); result != .Ok {
		return result
	}
	veil := fill
	veil.a = 0.4
	ui.draw_rect(list, {rect = rear, color = veil})
	front := render.Rect{x, y + shift.y / 2, size, size}
	ring := 1.5 * scale
	ui.draw_rect(list, {
		rect = {front.x - ring, front.y - ring, front.width + 2 * ring, front.height + 2 * ring},
		color = fill,
		radius = ui.RADIUS_CONTROL * scale + ring,
	})
	return place_tab_icon_draw(list, text, theme, front, face.front, ink, scale)
}

@(private = "file")
place_tab_icon_draw :: proc(
	list: ^render.Draw_List,
	text: ^ui.Text,
	theme: Theme,
	area: render.Rect,
	icon: Place_Tab_Icon,
	ink: render.Color,
	scale: f32,
) -> render.Build_Status {
	if icon.icon != .None {
		ui.icon_draw(list, icon.icon, area, ink, ui.ICON_BUTTON, scale)
		return .Ok
	}
	return ui.badge_draw(list, text, theme, area, icon.badge, scale, icon.atlas)
}

// The tab a drop would add, where it would land: the accent's soft fill and an accent hairline around the
// carried tab's icon and title.
@(private = "file")
place_tab_ghost_draw :: proc(
	list: ^render.Draw_List,
	text: ^ui.Text,
	theme: Theme,
	slot: render.Rect,
	face: Place_Tab_Face,
	opacity, scale: f32,
) -> render.Build_Status {
	if slot.width <= 0 || opacity <= 0 {return .Ok}
	radius := PLACE_TAB_RADIUS * scale
	soft := theme.accent
	soft.a = 0.14 * opacity
	ui.draw_rect(list, {rect = slot, color = soft, radius = radius})
	edge := theme.accent
	edge.a *= 0.5 * opacity
	ui.draw_rect(list, {rect = slot, color = edge, radius = radius, stroke = scale})
	ink := theme.text
	ink.a *= opacity
	x := slot.x + PLACE_TAB_PAD_LEFT * scale
	size := ui.ICON_BUTTON * scale
	icon := render.Rect{x, slot.y + (slot.height - size) / 2, size, size}
	if result := place_tab_icon_draw(list, text, theme, icon, face.front, ink, scale); result != .Ok {
		return result
	}
	x += size + ui.SPACE_2 * scale
	body := ui.text_styled(text, .Body)
	baseline := slot.y + (slot.height - body.line_height) / 2 + body.ascent
	return ui.draw_fading_text(&body, list, face.title, x, baseline, ink,
		max(0, slot.x + slot.width - PLACE_TAB_PAD_RIGHT * scale - x))
}
