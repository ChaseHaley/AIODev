package views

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
// starts at the strip's left edge, which is the plate's; `room` is the colour around the place.
place_strip_bar :: proc(
	strip: render.Rect,
	count, incoming: int,
	room, plate: render.Color,
	scale: f32,
) -> Tab_Bar {
	// A tile is inset from its slot, so the slots start that far left of the strip.
	inset := 2 * scale
	width := max(0, strip.width + inset - PLACE_STRIP_GRAB * scale)
	bar := tab_bar_layout(strip.x - inset, width, scale, count, incoming)
	bar.y, bar.height = strip.y, strip.height
	bar.style = {standing = true, room = room, plate = plate}
	return bar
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
