package app_test

import "core:testing"
import "core:time"
import app "../../src"
import "cosmos:input"
import "aio:layout"
import "cosmos:render"
import "aio:views"
import "cosmos:ui"

@(private = "file")
move :: proc(s: ^app.App, w: ^app.Window, x, y: f32) {
	app.handle_event(s, input.Mouse_Move_Event{window = w.id, x = i32(x), y = i32(y)})
}

// The glyph of the pane the view shows alone; empty when its header carries none.
@(private = "file")
glyph :: proc(w: ^app.Window) -> render.Rect {
	for pane in app.window_tiled_rects(w) {
		if pane.node == layout.focus_tiled(app.window_tree(w)) {return app.pane_header_layout(w, pane).widget}
	}
	return {}
}

// Only a view that shows one of several tiled panes carries the glyph: never the split view, nor a zoomed
// pane alone in its tab. Hovering it opens the map in every view, Fullscreen included, where the title bar's
// controls are gone from above the header.
@(test)
hidden_panes_glyph_shows_while_a_view_hides_panes :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	if !palette_fixture_create(t, &f, "hidden-panes-glyph", second_window = false) {return}
	s, w := &f.state, f.state.windows[0]
	s.animations = false
	app.run_action(s, w, .Zoom_Pane)
	testing.expect_value(t, glyph(w), render.Rect{})
	app.run_action(s, w, .Zoom_Pane)
	app.pane_split(s, w, .Right)
	if !testing.expect_value(t, len(w.panes), 2) {return}
	for pane in w.panes {testing.expect_value(t, app.pane_header_layout(w, pane).widget, render.Rect{})}
	for action in ([?]app.Action{.Zoom_Pane, .Fill_Window_Pane, .Fullscreen_Pane}) {
		app.run_action(s, w, action)
		g := glyph(w)
		if !testing.expectf(t, g.width > 0 && g.height > 0, "%v shows the glyph", action) {continue}
		header := app.pane_header_layout(w, w.panes[0])
		testing.expectf(t, header.title.x + header.title.width <= g.x, "%v: the title ends before the glyph", action)
		links := header.buttons[.Links]
		testing.expectf(t, links.width > 0 && g.x + g.width <= links.x, "%v: the glyph sits before Links", action)
		move(s, w, g.x + g.width / 2, g.y + g.height / 2)
		testing.expectf(t, w.hidden_panes.reveal.open, "%v: hovering the glyph opens the map", action)
		move(s, w, f32(w.width) / 2, f32(w.height) - 40)
		app.run_action(s, w, action)
		testing.expectf(t, glyph(w) == {}, "leaving %v drops the glyph", action)
	}
}

// The glyph follows the program status: while the header hides its buttons (an unfocused, unhovered pane) it
// sits at the header's right end, and with the pointer over the pane it is back before the buttons.
@(test)
hidden_panes_glyph_sticks_to_the_right_end_while_buttons_hide :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	if !palette_fixture_create(t, &f, "hidden-panes-glyph-end", second_window = false) {return}
	s, w := &f.state, f.state.windows[0]
	s.animations = false
	app.pane_split(s, w, .Right)
	app.run_action(s, w, .Zoom_Pane)
	w.focused = true
	w.header_pane = nil
	focused := w.panes[0]
	beside := glyph(w)
	if !testing.expect(t, beside.width > 0) {return}
	// Focus keeps the buttons, so the glyph stays before them.
	_ = app.pane_header_controls_animate(s, w, render.frame_time_at(time.tick_now()))
	testing.expect_value(t, glyph(w), beside)
	// Without window focus and pointer the buttons hide and the glyph takes the corner.
	w.focused = false
	_ = app.pane_header_controls_animate(s, w, render.frame_time_at(time.tick_now()))
	end := glyph(w)
	testing.expect_value(t, end.x + end.width, focused.rect.x + focused.rect.width - ui.SPACE_1 * w.scale)
	testing.expect_value(t, end.y, beside.y)
	testing.expect(t, end.x > beside.x)
	// The pointer over the pane brings the buttons and the glyph back.
	w.header_pane = focused.content
	_ = app.pane_header_controls_animate(s, w, render.frame_time_at(time.tick_now()))
	testing.expect_value(t, glyph(w), beside)
}

// Hovering the glyph opens the thumbnails, which stay open across the gap, while the pointer heads
// diagonally for a far tile over the header, and over the tiles. A press on the shown pane's tile only
// closes them; a press on another pane's tile shows that pane in the same view. Turning away from the
// thumbnails closes them.
@(test)
hidden_panes_map_switches_the_shown_pane_and_keeps_the_view :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	if !palette_fixture_create(t, &f, "hidden-panes-map", second_window = false) {return}
	s, w := &f.state, f.state.windows[0]
	s.animations = false
	app.pane_split(s, w, .Right)
	if !testing.expect_value(t, len(w.panes), 2) {return}
	left, right := w.panes[0], w.panes[1]
	app.pane_focus(s, w, left.node)
	app.run_action(s, w, .Zoom_Pane)
	g := glyph(w)
	if !testing.expect(t, g.width > 0) {return}

	move(s, w, g.x + g.width / 2, g.y + g.height / 2)
	testing.expect(t, w.hidden_panes.reveal.open, "hovering the glyph opens the thumbnails")
	shown := app.pane_body_rect(w, app.window_tiled_rects(w)[0])
	body := app.pane_body_rect(w, right)
	panes := []views.Hidden_Pane {
		{shown = true, size = {shown.width, shown.height}},
		{size = {body.width, body.height}},
	}
	tiles: [2]views.Hidden_Panes_Tile
	surface := views.hidden_panes_flyout_layout(g, panes, f32(w.width), f32(w.height), w.scale, tiles[:])
	move(s, w, g.x + g.width / 2, (g.y + g.height + surface.y) / 2)
	testing.expect(t, w.hidden_panes.reveal.open, "the gap under the glyph keeps the thumbnails")
	move(s, w, g.x + g.width / 2, g.y + g.height / 2)
	// Just past the glyph's left edge on the way to the flyout's left middle: over the header, above it.
	apex := [2]f32{g.x + g.width / 2, g.y + g.height / 2}
	target := [2]f32{surface.x, surface.y + surface.height / 2}
	aim := apex + (target - apex) * ((apex.x - g.x + 2 * w.scale) / (apex.x - target.x))
	testing.expect(t, aim.x < g.x && aim.y < surface.y, "the aim leaves the glyph short of the thumbnails")
	move(s, w, aim.x, aim.y)
	testing.expect(t, w.hidden_panes.reveal.open && w.hidden_panes.reveal.aiming, "heading for them keeps them")

	// The shown pane's tile comes first, in layout order; choosing it keeps the view as it is.
	center :: proc(r: render.Rect) -> [2]f32 {return {r.x + r.width / 2, r.y + r.height / 2}}
	at := center(tiles[0].rect)
	move(s, w, at.x, at.y)
	testing.expect_value(t, w.hidden_panes.hovered.? or_else -1, 0)
	gesture_button(s, w, .Left, true, at.x, at.y)
	gesture_button(s, w, .Left, false, at.x, at.y)
	testing.expect(t, !w.hidden_panes.reveal.open, "choosing the shown pane closes the thumbnails")
	testing.expect_value(t, app.window_tree(w).focus, left.node)
	testing.expect_value(t, app.pane_view_current(w), layout.Pane_View.Zoom)

	move(s, w, g.x + g.width / 2, g.y + g.height / 2)
	testing.expect(t, w.hidden_panes.reveal.open)
	at = center(tiles[1].rect)
	x, y := at.x, at.y
	move(s, w, x, y)
	testing.expect_value(t, w.hidden_panes.hovered.? or_else -1, 1)
	gesture_button(s, w, .Left, true, x, y)
	gesture_button(s, w, .Left, false, x, y)
	testing.expect_value(t, app.window_tree(w).focus, right.node)
	testing.expect_value(t, app.pane_view_current(w), layout.Pane_View.Zoom)
	if !testing.expect_value(t, len(app.window_tiled_rects(w)), 1) {return}
	testing.expect_value(t, app.window_tiled_rects(w)[0].content, right.content)
	testing.expect(t, !w.hidden_panes.reveal.open, "choosing a pane closes the thumbnails")

	g = glyph(w)
	move(s, w, g.x + g.width / 2, g.y + g.height / 2)
	testing.expect(t, w.hidden_panes.reveal.open)
	move(s, w, g.x - 60, g.y - 30)
	testing.expect(t, !w.hidden_panes.reveal.open, "turning up and away from the thumbnails closes them")
}
