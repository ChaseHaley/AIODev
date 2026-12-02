package views

import "core:math"
import "cosmos:render"
import "cosmos:ui"

// A place with tabs (D-112) shows its tabs in a strip across its top, above the plate its shown tab's panes
// sit on. The strip is the title bar's tab strip (tabs.odin) standing on the plate: its tiles stand on the
// strip's bottom edge, so the selected tab opens into the plate below it, and they share the strip's room
// as the title bar's do. The strip keeps some empty room after +, which drags the whole place.
PLACE_STRIP_HEIGHT :: f32(32)
// The plate's corners.
PLATE_RADIUS :: f32(8)
// The least empty room a strip keeps after +.
PLACE_STRIP_GRAB :: ui.SPACE_4

// The strip of a place across `strip`, with `count` tabs and `incoming` more a drop offers. Its first tile
// starts at the strip's left edge, which is the plate's; `room` is the colour around the place. `trailing`
// pixels at the strip's right end are kept for its Zoom button (place_strip_zoom_rect).
place_strip_bar :: proc(
	strip: render.Rect,
	count, incoming: int,
	room, plate: render.Color,
	scale: f32,
	trailing: f32 = 0,
) -> Tab_Bar {
	// A tile is inset from its slot, so the slots start that far left of the strip.
	inset := 2 * scale
	width := max(0, strip.width + inset - PLACE_STRIP_GRAB * scale - trailing)
	bar := tab_bar_layout(strip.x - inset, width, scale, count, incoming)
	bar.y, bar.height = strip.y, strip.height
	bar.style = {standing = true, room = room, plate = plate}
	return bar
}

// The Zoom button at the right end of a place's strip (pane.zoom_style Buttons, WORK-710), as wide as +.
place_strip_zoom_rect :: proc(strip: render.Rect, scale: f32) -> render.Rect {
	width := min(strip.width, ui.TITLE_BUTTON_WIDTH * scale)
	return {strip.x + strip.width - width, strip.y, width, strip.height}
}

// The plate colour for nesting `depth` (1 = outermost, stepped tint capped at depth 3, D-116).
place_plate_color :: proc(theme: Theme, depth: int) -> render.Color {
	idx := clamp(depth - 1, 0, len(theme.plate_steps) - 1)
	return theme.plate_steps[idx].a > 0 ? theme.plate_steps[idx] : theme.plate
}

// The plate below a strip, which the shown tab's panes sit on. Under a selected first tab its top-left
// corner is square, so the tab and the plate join along a straight edge. Nested plates (depth >= 2) carry a
// 1-pixel hairline border so each nesting level reads cleanly (D-116).
place_plate_draw :: proc(
	list: ^render.Draw_List,
	theme: Theme,
	plate: render.Rect,
	square_corner: bool,
	scale: f32,
	depth := 1,
) {
	color := place_plate_color(theme, depth)
	radius := min(PLATE_RADIUS * scale, plate.width / 2, plate.height / 2)
	if depth >= 2 && plate.width > 2 && plate.height > 2 {
		border := theme.border
		border.a = min(1, border.a * 1.8)
		bw := max(f32(1), math.round(scale))
		ui.draw_rect(list, {rect = plate, color = border, radius = radius})
		if square_corner {ui.draw_rect(list, {rect = {plate.x, plate.y, radius, radius}, color = border})}
		inner := render.Rect {
			plate.x + bw,
			plate.y + bw,
			max(0, plate.width - 2 * bw),
			max(0, plate.height - 2 * bw),
		}
		ir := max(0, radius - bw)
		ui.draw_rect(list, {rect = inner, color = color, radius = ir})
		if square_corner {ui.draw_rect(list, {rect = {inner.x, plate.y, ir, ir + bw}, color = color})}
		return
	}
	ui.draw_rect(list, {rect = plate, color = color, radius = radius})
	if square_corner {ui.draw_rect(list, {rect = {plate.x, plate.y, radius, radius}, color = color})}
}
