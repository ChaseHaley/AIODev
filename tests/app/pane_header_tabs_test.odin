package app_test

import "core:testing"
import app "../../src"
import "aio:layout"
import "aio:views"
import "cosmos:render"

// The placed pane of w showing node's place.
@(private = "file")
placed :: proc(w: ^app.Window, node: layout.Node_Id) -> (layout.Pane_Rect, bool) {
	tree := app.window_tree(w)
	shown := layout.stack_shown(tree, node)
	for pane in w.panes {if pane.node == shown {return pane, true}}
	return {}, false
}

@(private = "file")
tabs_of :: proc(w: ^app.Window, pane: layout.Pane_Rect) -> (views.Header_Tabs, bool) {
	return app.pane_header_tabs(w, pane, app.pane_header_layout(w, pane))
}

@(private = "file")
click :: proc(s: ^app.App, w: ^app.Window, x, y: f32) {
	gesture_button(s, w, .Left, true, x, y)
	gesture_button(s, w, .Left, false, x, y)
}

// Drags from x0, y0 to x, y with the header's own press and release, passing the threshold on the way.
@(private = "file")
drag :: proc(s: ^app.App, w: ^app.Window, x0, y0, x, y: f32) -> app.Pane_Destination {
	gesture_button(s, w, .Left, true, x0, y0)
	_ = app.pane_drag_move(s, w, x0 + 12, y0 + 12, false)
	_ = app.pane_drag_move(s, w, x, y, false)
	destination := app.pane_drag_destination(w)
	gesture_button(s, w, .Left, false, x, y)
	return destination
}

// A window of two places side by side, the left one holding two tabs: its first pane and a new shell,
// which shows. Returns the left place's panes in tab order and the right pane.
@(private = "file")
two_places :: proc(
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
	for i in 0 ..< 2 {left[i], _ = layout.pane_content(tree, layout.stack_pane_at(tree, tree.focus, i))}
	return left, b.content, testing.expect_value(t, layout.stack_count(tree, tree.focus), 2)
}

// A single pane's header carries Add tab beside the splits; a place of two shows its tabs instead of a title,
// one per pane in tab order, and Add tab moves after the last tab. Each part hit tests as itself.
@(test)
pane_header_tab_row_replaces_the_title :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	_, right, ok := two_places(t, &f, "header-tabs-row")
	if !ok {return}
	w := f.state.windows[0]
	tree := app.window_tree(w)
	single, _ := placed(w, layout.find_content(tree, right))
	testing.expect(t, app.pane_header_layout(w, single).buttons[.Add_Tab].width > 0)
	_, single_tabs := tabs_of(w, single)
	testing.expect(t, !single_tabs, "a pane alone shows no tab row")

	stack, found := placed(w, tree.focus)
	if !testing.expect(t, found) {return}
	testing.expect_value(t, app.pane_header_layout(w, stack).buttons[.Add_Tab], render.Rect{})
	tabs, shown := tabs_of(w, stack)
	if !testing.expect(t, shown) {return}
	testing.expect_value(t, tabs.count, 2)
	testing.expect_value(t, layout.stack_index(tree, stack.node), 1)
	for i in 0 ..< 2 {
		slot := tabs.slots[i]
		_, target, hit := app.pane_header_hit(w, slot.x + 8, slot.y + slot.height / 2)
		testing.expect(t, hit)
		testing.expect_value(t, target, app.Pane_Header_Target(views.Header_Tab{i}))
		close := views.header_tab_close_rect(slot, w.scale)
		_, target, _ = app.pane_header_hit(w, close.x + close.width / 2, close.y + close.height / 2)
		testing.expect_value(t, target, app.Pane_Header_Target(views.Header_Tab_Close{i}))
	}
	_, target, _ := app.pane_header_hit(w, tabs.add.x + tabs.add.width / 2, tabs.add.y + tabs.add.height / 2)
	testing.expect_value(t, target, app.Pane_Header_Target(views.Header_Tab_Add{}))
	room_end := tabs.room.x + tabs.room.width
	testing.expectf(t, room_end > tabs.add.x + tabs.add.width + 8, "room %v, add %v", tabs.room, tabs.add)
	_, target, _ = app.pane_header_hit(w, room_end - 4, tabs.add.y + 4)
	testing.expect_value(t, target, nil)
}

// Clicking a tab shows its pane; + adds a shell tab after the shown one; x closes its own pane, after which
// the place shows the pane to its right.
@(test)
pane_header_tab_clicks_show_add_and_close :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	left, _, ok := two_places(t, &f, "header-tabs-click")
	if !ok {return}
	s, w := &f.state, f.state.windows[0]
	tree := app.window_tree(w)
	stack, _ := placed(w, tree.focus)
	tabs, _ := tabs_of(w, stack)
	click(s, w, tabs.slots[0].x + 8, tabs.slots[0].y + 8)
	focused, _ := layout.pane_content(tree, tree.focus)
	testing.expect_value(t, focused, left[0])
	testing.expect_value(t, layout.stack_count(tree, tree.focus), 2)

	stack, _ = placed(w, tree.focus)
	tabs, _ = tabs_of(w, stack)
	click(s, w, tabs.add.x + tabs.add.width / 2, tabs.add.y + tabs.add.height / 2)
	testing.expect_value(t, layout.stack_count(tree, tree.focus), 3)
	testing.expect_value(t, layout.stack_index(tree, tree.focus), 1)

	stack, _ = placed(w, tree.focus)
	tabs, _ = tabs_of(w, stack)
	sessions := len(s.sessions)
	close := views.header_tab_close_rect(tabs.slots[0], w.scale)
	click(s, w, close.x + close.width / 2, close.y + close.height / 2)
	testing.expect_value(t, layout.find_content(tree, left[0]), layout.INVALID_NODE)
	testing.expect_value(t, len(s.sessions), sessions - 1)
	testing.expect_value(t, layout.stack_count(tree, tree.focus), 2)
}

// A pane dragged by its header onto another place's header joins that place where the pointer is, and shows
// there; with two panes the place's header becomes a tab row.
@(test)
pane_header_drag_joins_a_place_at_the_pointer :: proc(t: ^testing.T) {
	for before in ([?]bool{true, false}) {
		f: Palette_Fixture
		defer palette_fixture_destroy(t, &f)
		if !palette_fixture_create(t, &f, "header-tabs-join", second_window = false) {return}
		s, w := &f.state, f.state.windows[0]
		s.animations = false
		app.pane_split(s, w, .Right)
		if !testing.expect_value(t, len(w.panes), 2) {return}
		a, b := w.panes[0], w.panes[1]
		if a.rect.x > b.rect.x {a, b = b, a}
		la, lb := app.pane_header_layout(w, a), app.pane_header_layout(w, b)
		x := before ? la.title.x + 2 : la.title.x + la.title.width - 2
		destination := drag(s, w, lb.title.x + 4, lb.title.y + lb.title.height / 2, x, la.title.y + 14 * w.scale)
		drop, dropped := destination.(app.Pane_Drop)
		if !testing.expect(t, dropped) {continue}
		testing.expect_value(t, drop.place, app.Pane_Place.Join)
		testing.expect_value(t, drop.index, before ? 0 : 1)
		testing.expect_value(t, drop.fit, app.Drop_Fit.Fits)
		testing.expect_value(t, app.pane_drag_label(drop), "Add as tab")
		tree := app.window_tree(w)
		testing.expect_value(t, len(w.panes), 1)
		node := layout.find_content(tree, b.content)
		testing.expect_value(t, layout.stack_count(tree, node), 2)
		testing.expect_value(t, layout.stack_index(tree, node), before ? 0 : 1)
		testing.expect_value(t, tree.focus, node)
		_, shown := tabs_of(w, w.panes[0])
		testing.expect(t, shown, "the joined place shows its tabs")
	}
}

// Over a header the window's edge band narrows to 8 DIPs, so a header along the edge takes the drop past it.
@(test)
pane_header_edge_band_narrows_over_headers :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	if !palette_fixture_create(t, &f, "header-tabs-band", second_window = false) {return}
	s, w := &f.state, f.state.windows[0]
	s.animations = false
	app.pane_split(s, w, .Right)
	a, b := w.panes[0], w.panes[1]
	if a.rect.x > b.rect.x {a, b = b, a}
	lb := app.pane_header_layout(w, b)
	app.pane_drag_press(s, w, b.node, lb.title.x + 4, lb.title.y + 8)
	y := a.rect.y + 14 * w.scale
	_ = app.pane_drag_move(s, w, a.rect.x + 16 * w.scale, y, false)
	drop, _ := app.pane_drag_destination(w).(app.Pane_Drop)
	testing.expect_value(t, drop.place, app.Pane_Place.Join)
	_ = app.pane_drag_move(s, w, a.rect.x + 2 * w.scale, y, false)
	drop, _ = app.pane_drag_destination(w).(app.Pane_Drop)
	testing.expect_value(t, drop.place, app.Pane_Place.Edge)
	// Off the header the band is as wide as ever.
	_ = app.pane_drag_move(s, w, a.rect.x + 16 * w.scale, a.rect.y + a.rect.height / 2, false)
	drop, _ = app.pane_drag_destination(w).(app.Pane_Drop)
	testing.expect_value(t, drop.place, app.Pane_Place.Edge)
	app.pane_drag_cancel(s, w)
}

// A tab dragged along its own row moves there; on its own single header it goes nowhere.
@(test)
pane_header_tab_drag_reorders_its_row :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	left, _, ok := two_places(t, &f, "header-tabs-reorder")
	if !ok {return}
	s, w := &f.state, f.state.windows[0]
	tree := app.window_tree(w)
	stack, _ := placed(w, tree.focus)
	tabs, _ := tabs_of(w, stack)
	from, to := tabs.slots[1], tabs.slots[0]
	destination := drag(s, w, from.x + 8, from.y + 8, to.x + 4, to.y + 8)
	drop, dropped := destination.(app.Pane_Drop)
	if !testing.expect(t, dropped) {return}
	testing.expect_value(t, drop.place, app.Pane_Place.Reorder)
	testing.expect_value(t, drop.index, 0)
	testing.expect_value(t, app.pane_drag_label(drop), "Move tab")
	testing.expect_value(t, layout.stack_index(tree, layout.find_content(tree, left[1])), 0)
	testing.expect_value(t, layout.stack_index(tree, layout.find_content(tree, left[0])), 1)
	testing.expect_value(t, len(w.panes), 2)

	// Back to two single places; a pane over its own single header lands nowhere.
	single := w.panes[0]
	if layout.stack_count(tree, single.node) > 1 {single = w.panes[1]}
	l := app.pane_header_layout(w, single)
	app.pane_drag_press(s, w, single.node, l.title.x + 4, l.title.y + 8)
	_ = app.pane_drag_move(s, w, l.title.x + 60, l.title.y + 8, false)
	testing.expect_value(t, app.pane_drag_destination(w), nil)
	app.pane_drag_cancel(s, w)
}

// A tab dragged onto a side of its own place leaves the place there; the place keeps its other pane.
@(test)
pane_header_tab_drag_takes_a_pane_out :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	left, right, ok := two_places(t, &f, "header-tabs-out")
	if !ok {return}
	s, w := &f.state, f.state.windows[0]
	tree := app.window_tree(w)
	stack, _ := placed(w, tree.focus)
	tabs, _ := tabs_of(w, stack)
	slot := tabs.slots[1]
	r := stack.rect
	destination := drag(s, w, slot.x + 8, slot.y + 8, r.x + r.width / 2, r.y + r.height - 40 * w.scale)
	drop, dropped := destination.(app.Pane_Drop)
	if !testing.expect(t, dropped) {return}
	testing.expect_value(t, drop.place, app.Pane_Place.Beside)
	testing.expect_value(t, drop.direction, layout.Direction.Down)
	testing.expect_value(t, len(w.panes), 3)
	for content in ([?]layout.Content{left[0], left[1], right}) {
		testing.expect_value(t, layout.stack_count(tree, layout.find_content(tree, content)), 1)
	}
}

// Dragged by the empty part of its tab row, a place moves whole: its panes keep their order and the one it
// shows, beside another pane or joined into its place. It never swaps.
@(test)
pane_header_whole_place_moves_together :: proc(t: ^testing.T) {
	for join in ([?]bool{false, true}) {
		f: Palette_Fixture
		defer palette_fixture_destroy(t, &f)
		left, right, ok := two_places(t, &f, join ? "header-tabs-whole-join" : "header-tabs-whole")
		if !ok {return}
		s, w := &f.state, f.state.windows[0]
		tree := app.window_tree(w)
		stack, _ := placed(w, tree.focus)
		tabs, _ := tabs_of(w, stack)
		grab := [2]f32{tabs.room.x + tabs.room.width - 4, tabs.add.y + 8}
		other, _ := placed(w, layout.find_content(tree, right))
		gesture_button(s, w, .Left, true, grab.x, grab.y)
		_ = app.pane_drag_move(s, w, grab.x + 12, grab.y + 12, false)
		a := app.drag_active(w)
		if !testing.expect(t, a != nil) {return}
		testing.expect(t, a.carry.(app.Pane_Carry).whole)
		middle := [2]f32{other.rect.x + other.rect.width / 2, other.rect.y + other.rect.height / 2}
		_ = app.pane_drag_move(s, w, middle.x, middle.y, true)
		swap, _ := app.pane_drag_destination(w).(app.Pane_Drop)
		testing.expect(t, swap.place != .Swap || swap.fit != .Fits, "a whole place never swaps")
		x, y := other.rect.x + other.rect.width - 60 * w.scale, middle.y
		if join {
			l := app.pane_header_layout(w, other)
			x, y = l.title.x + l.title.width - 2, l.title.y + 8
		}
		_ = app.pane_drag_move(s, w, x, y, false)
		drop, _ := app.pane_drag_destination(w).(app.Pane_Drop)
		testing.expect_value(t, drop.place, join ? app.Pane_Place.Join : app.Pane_Place.Beside)
		testing.expect_value(t, drop.fit, app.Drop_Fit.Fits)
		gesture_button(s, w, .Left, false, x, y)
		node := layout.find_content(tree, left[1])
		testing.expect_value(t, layout.stack_shown(tree, node), node)
		testing.expect_value(t, layout.stack_index(tree, layout.find_content(tree, left[0])), join ? 1 : 0)
		testing.expect_value(t, layout.stack_index(tree, node), join ? 2 : 1)
		target := layout.find_content(tree, right)
		testing.expect_value(t, layout.stack_root(tree, target) == layout.stack_root(tree, node), join)
		testing.expect_value(t, len(w.panes), join ? 1 : 2)
	}
}
