package app_test

import "core:testing"
import app "../../src"
import "aio:layout"
import "aio:views"
import "cosmos:input"

// The strip of w's only place with tabs, as w lays it out now.
@(private = "file")
strip_of :: proc(t: ^testing.T, w: ^app.Window) -> (views.Place_Strip, bool) {
	if !testing.expect_value(t, len(w.stacks), 1) {return {}, false}
	r := w.stacks[0].strip
	point, found := app.place_strip_at(w, r.x + 1, r.y + r.height - 1)
	return point.strip, testing.expect(t, found)
}

@(private = "file")
strip_click :: proc(s: ^app.App, w: ^app.Window, button: input.Mouse_Button, x, y: f32) {
	gesture_button(s, w, button, true, x, y)
	gesture_button(s, w, button, false, x, y)
}

// Drags from x0, y0 to x, y with the window's own press and release, passing the threshold on the way, and
// returns where the drop would have landed.
@(private = "file")
strip_drag :: proc(s: ^app.App, w: ^app.Window, x0, y0, x, y: f32) -> app.Pane_Destination {
	gesture_button(s, w, .Left, true, x0, y0)
	_ = app.pane_drag_move(s, w, x0 + 12, y0 + 12, false)
	_ = app.pane_drag_move(s, w, x, y, false)
	destination := app.pane_drag_destination(w)
	gesture_button(s, w, .Left, false, x, y)
	return destination
}

// A window of a place of two tabs on the left, its first pane and a new shell, which shows, beside a pane on
// the right. Returns the left place's tab panes in order and the right pane.
@(private = "file")
strip_places :: proc(
	t: ^testing.T,
	f: ^Palette_Fixture,
	name: string,
) -> (
	left: [2]layout.Content,
	right: layout.Content,
	ok: bool,
) {
	if !palette_fixture_create(t, f, name, second_window = false) {return}
	s, w := &f.state, f.state.windows[0]
	s.animations = false
	app.pane_split(s, w, .Right)
	if !testing.expect_value(t, len(w.panes), 2) {return}
	a, b := w.panes[0], w.panes[1]
	if a.rect.x > b.rect.x {a, b = b, a}
	if !testing.expect(t, app.pane_tab_add_shell(s, w, a.node)) {return}
	tree := app.window_tree(w)
	for i in 0 ..< 2 {
		left[i], _ = layout.pane_content(tree, layout.tab_pane(tree, layout.stack_tab_at(tree, tree.focus, i)))
	}
	return left, b.content, testing.expect_value(t, layout.stack_count(tree, tree.focus), 2)
}

// A click on a tab shows it and focuses its pane; + adds a shell tab at the place's end; a middle click on a
// tab closes it. A pane in the place offers no Add tab in its header, a pane alone does.
@(test)
place_strip_click_shows_adds_and_middle_click_closes :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	left, right, ok := strip_places(t, &f, "place-strip-clicks")
	if !ok {return}
	s, w := &f.state, f.state.windows[0]
	tree := app.window_tree(w)
	for pane in w.panes {
		add := app.pane_header_layout(w, pane).buttons[.Add_Tab]
		testing.expectf(t, (add.width > 0) == (pane.content == right), "Add tab on %v: %v", pane.content, add)
	}
	strip, found := strip_of(t, w)
	if !found {return}
	strip_click(s, w, .Left, strip.slots[0].x + 6, strip.slots[0].y + 6)
	focused, _ := layout.pane_content(tree, tree.focus)
	testing.expect_value(t, focused, left[0])
	testing.expect_value(t, layout.stack_index(tree, tree.focus), 0)

	strip, _ = strip_of(t, w)
	strip_click(s, w, .Left, strip.add.x + strip.add.width / 2, strip.add.y + strip.add.height / 2)
	testing.expect_value(t, layout.stack_count(tree, tree.focus), 3)
	testing.expect_value(t, layout.stack_index(tree, tree.focus), 2)

	strip, _ = strip_of(t, w)
	strip_click(s, w, .Middle, strip.slots[0].x + 6, strip.slots[0].y + 6)
	testing.expect_value(t, layout.find_content(tree, left[0]), layout.INVALID_NODE)
	testing.expect_value(t, layout.stack_count(tree, layout.find_content(tree, left[1])), 2)
}

// A pane dragged by its header onto a strip joins that place at the pointer's index and shows there; a
// pane dropped on the header of a pane in a place joins after the shown tab.
@(test)
place_strip_drop_joins_at_the_pointer :: proc(t: ^testing.T) {
	for on_strip in ([?]bool{true, false}) {
		f: Palette_Fixture
		defer palette_fixture_destroy(t, &f)
		left, right, ok := strip_places(t, &f, on_strip ? "place-strip-drop" : "place-strip-header-drop")
		if !ok {return}
		s, w := &f.state, f.state.windows[0]
		tree := app.window_tree(w)
		strip, found := strip_of(t, w)
		if !found {return}
		mover: layout.Pane_Rect
		for pane in w.panes {if pane.content == right {mover = pane}}
		from := app.pane_header_layout(w, mover)
		// Past the window edge band, which narrows to 8 DIPs over a strip.
		x, y := strip.slots[0].x + 12 * w.scale, strip.slots[0].y + 6
		if !on_strip {
			for pane in w.panes {
				if pane.content == right {continue}
				l := app.pane_header_layout(w, pane)
				x, y = l.title.x + 20, l.title.y + l.title.height / 2
			}
		}
		destination := strip_drag(s, w, from.title.x + 4, from.title.y + from.title.height / 2, x, y)
		drop, dropped := destination.(app.Pane_Drop)
		if !testing.expect(t, dropped) {continue}
		testing.expect_value(t, drop.place, app.Pane_Place.Join)
		testing.expect_value(t, drop.fit, app.Drop_Fit.Fits)
		testing.expect_value(t, drop.index, on_strip ? 0 : 2)
		node := layout.find_content(tree, right)
		testing.expect_value(t, layout.stack_count(tree, node), 3)
		testing.expect_value(t, layout.stack_index(tree, node), on_strip ? 0 : 2)
		testing.expect_value(t, layout.stack_shown_tab(tree, node), node)
		testing.expect_value(t, layout.stack_index(tree, layout.find_content(tree, left[1])), on_strip ? 2 : 1)
	}
}

// A tab holding a split of two panes, dragged by the strip, carries its whole arrangement: along the
// strip it moves as one tab, and beside the pane on the right both its panes go there, still split.
@(test)
place_tab_drag_moves_its_whole_arrangement :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	left, right, ok := strip_places(t, &f, "place-tab-drag")
	if !ok {return}
	s, w := &f.state, f.state.windows[0]
	tree := app.window_tree(w)
	app.pane_split(s, w, .Down)
	lower, _ := layout.pane_content(tree, tree.focus)
	upper := left[1]
	tab_of :: proc(tree: ^layout.Layout, content: layout.Content) -> layout.Node_Id {
		return layout.stack_tab(tree, layout.find_content(tree, content))
	}
	if !testing.expect_value(t, tab_of(tree, lower), tab_of(tree, upper)) {return}

	strip, found := strip_of(t, w)
	if !found {return}
	from, to := strip.slots[1], strip.slots[0]
	destination := strip_drag(s, w, from.x + 6, from.y + 6, to.x + 12 * w.scale, to.y + 6)
	drop, _ := destination.(app.Pane_Drop)
	testing.expect_value(t, drop.place, app.Pane_Place.Reorder)
	testing.expect_value(t, drop.index, 0)
	testing.expect_value(t, layout.stack_index(tree, layout.find_content(tree, upper)), 0)
	testing.expect_value(t, layout.stack_index(tree, layout.find_content(tree, left[0])), 1)
	testing.expect_value(t, tab_of(tree, lower), tab_of(tree, upper))

	target: layout.Pane_Rect
	for pane in w.panes {if pane.content == right {target = pane}}
	area := target.rect
	strip, _ = strip_of(t, w)
	from = strip.slots[0]
	destination = strip_drag(s, w, from.x + 6, from.y + 6, area.x + area.width - 40 * w.scale,
		area.y + area.height / 2)
	drop, _ = destination.(app.Pane_Drop)
	testing.expect_value(t, drop.place, app.Pane_Place.Beside)
	testing.expect_value(t, drop.fit, app.Drop_Fit.Fits)
	testing.expect_value(t, layout.stack_count(tree, layout.find_content(tree, left[0])), 1)
	testing.expect_value(t, layout.stack_count(tree, layout.find_content(tree, upper)), 1)
	testing.expect_value(t, len(w.panes), 4)
	for pane in w.panes {
		if pane.content != upper && pane.content != lower {continue}
		testing.expectf(t, pane.rect.x >= area.x, "%v stays on the right: %v, %v", pane.content, pane.rect, area)
	}
}
