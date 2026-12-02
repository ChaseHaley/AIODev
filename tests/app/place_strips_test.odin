package app_test

import "core:testing"
import app "../../src"
import "aio:layout"
import "aio:views"
import "cosmos:input"
import "cosmos:render"
import "cosmos:ui"
import "core:time"

// The strip of w's only place with tabs, as w lays it out now.
@(private = "file")
strip_of :: proc(t: ^testing.T, s: ^app.App, w: ^app.Window) -> (app.Place_Strip_Point, bool) {
	if !testing.expect_value(t, len(w.stacks), 1) {return {}, false}
	r := w.stacks[0].strip
	point, found := app.place_strip_at(s, w, r.x + 1, r.y + r.height - 1)
	return point, testing.expect(t, found)
}

// Where tab `index` of a strip rests, and a point on its body left of its close button.
@(private = "file")
strip_tab :: proc(point: app.Place_Strip_Point, index: int) -> (r: render.Rect, x, y: f32) {
	bar := point.bar
	r = {bar.x + f32(index) * bar.tab_width, bar.y, bar.tab_width, bar.height}
	return r, r.x + 12, r.y + r.height - 8
}

@(private = "file")
strip_button :: proc(
	s: ^app.App,
	w: ^app.Window,
	button: input.Mouse_Button,
	pressed: bool,
	x, y: f32,
	modifiers: input.Modifiers = {},
) {
	event := input.Mouse_Button_Event{window = w.id, button = button, pressed = pressed, x = i32(x), y = i32(y)}
	event.modifiers, event.time_ns = modifiers, 1_000_000_000
	app.handle_event(s, event)
}

@(private = "file")
strip_click :: proc(
	s: ^app.App,
	w: ^app.Window,
	button: input.Mouse_Button,
	x, y: f32,
	modifiers: input.Modifiers = {},
) {
	strip_button(s, w, button, true, x, y, modifiers)
	strip_button(s, w, button, false, x, y, modifiers)
	app.update_motion(s)
}

// Presses at x0, y0, passes the drag threshold along the strip and moves to x, y, the window's own pointer
// moves, without letting go.
@(private = "file")
strip_hold :: proc(s: ^app.App, w: ^app.Window, x0, y0, x, y: f32, modifiers: input.Modifiers = {}) {
	strip_button(s, w, .Left, true, x0, y0, modifiers)
	for to in ([?][2]f32{{x0 + 12, y0}, {x, y}}) {
		move := input.Mouse_Move_Event{window = w.id, x = i32(to.x), y = i32(to.y), buttons = {.Left}}
		app.handle_event(s, move)
		app.update_motion(s)
	}
}

// Drags from x0, y0 to x, y with the window's own press and release, passing the threshold on the way, and
// returns where the drop would have landed. `inside` holds Ctrl from the threshold through the release.
@(private = "file")
strip_drag :: proc(s: ^app.App, w: ^app.Window, x0, y0, x, y: f32, inside := false) -> app.Pane_Destination {
	gesture_button(s, w, .Left, true, x0, y0)
	_ = app.pane_drag_move(s, w, x0 + 12, y0 + 12, false, inside)
	_ = app.pane_drag_move(s, w, x, y, false, inside)
	destination := app.pane_drag_destination(w)
	strip_button(s, w, .Left, false, x, y, inside ? {.Control} : {})
	app.update_motion(s)
	return destination
}

// A window of a place of two tabs on the left, its first pane and a new shell, which shows, beside a pane on
// the right, and `more` shell tabs added at the place's end. Returns the left place's tab panes in order and
// the right pane.
@(private = "file")
strip_places :: proc(
	t: ^testing.T,
	f: ^Palette_Fixture,
	name: string,
	more := 0,
) -> (
	left: [dynamic]layout.Content,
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
	for _ in 0 ..< more {
		if !testing.expect(t, app.place_tab_add(s, w, layout.stack_root(tree, tree.focus))) {return}
	}
	app.update_motion(s)
	count := layout.stack_count(tree, tree.focus)
	left = make([dynamic]layout.Content, count, context.temp_allocator)
	for i in 0 ..< count {
		left[i], _ = layout.pane_content(tree, layout.tab_pane(tree, layout.stack_tab_at(tree, tree.focus, i)))
	}
	return left, b.content, testing.expect_value(t, count, 2 + more)
}

// The strip state of w's only place with tabs.
@(private = "file")
strip_state :: proc(w: ^app.Window) -> ^app.Place_Strip_State {
	for &state in w.place_strips.states {if len(state.keys) > 0 {return &state}}
	return nil
}

// Which of `tabs` are marked, as a string of 0s and 1s in their order.
@(private = "file")
strip_marks :: proc(w: ^app.Window) -> string {
	state := strip_state(w)
	if state == nil {return ""}
	marks := make([]u8, len(state.marked), context.temp_allocator)
	for marked, i in state.marked {marks[i] = marked ? '1' : '0'}
	return string(marks)
}

// Where each of `tabs` stands in its place now, joined as a string of indexes.
@(private = "file")
strip_order :: proc(w: ^app.Window, tabs: []layout.Content) -> string {
	tree := app.window_tree(w)
	order := make([]u8, len(tabs), context.temp_allocator)
	for content, i in tabs {order[i] = u8('0' + layout.stack_index(tree, layout.find_content(tree, content)))}
	return string(order)
}

// A click on a tab shows it and focuses its pane; + adds a shell tab at the place's end on its press; a
// middle press on a tab closes it. A pane in the place offers no Add tab in its header, a pane alone does.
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
	strip, found := strip_of(t, s, w)
	if !found {return}
	_, x, y := strip_tab(strip, 0)
	strip_click(s, w, .Left, x, y)
	focused, _ := layout.pane_content(tree, tree.focus)
	testing.expect_value(t, focused, left[0])
	testing.expect_value(t, layout.stack_index(tree, tree.focus), 0)

	strip, _ = strip_of(t, s, w)
	add := views.tab_new_rect(strip.bar)
	strip_button(s, w, .Left, true, add.x + add.width / 2, add.y + add.height / 2)
	testing.expect_value(t, layout.stack_count(tree, tree.focus), 3)
	testing.expect_value(t, layout.stack_index(tree, tree.focus), 2)
	strip_button(s, w, .Left, false, add.x + add.width / 2, add.y + add.height / 2)

	strip, _ = strip_of(t, s, w)
	_, x, y = strip_tab(strip, 0)
	strip_button(s, w, .Middle, true, x, y)
	testing.expect_value(t, layout.find_content(tree, left[0]), layout.INVALID_NODE)
	testing.expect_value(t, layout.stack_count(tree, layout.find_content(tree, left[1])), 2)
	strip_button(s, w, .Middle, false, x, y)
}

// As on app tabs, Ctrl marks a tab too and Shift marks the tabs from the last one clicked, each showing the
// tab clicked; a plain click on a marked tab keeps the marks until it is released without a drag, when the
// tab it shows is the only one marked.
@(test)
place_strip_marks_follow_ctrl_and_shift :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	left, _, ok := strip_places(t, &f, "place-strip-marks", more = 2)
	if !ok {return}
	s, w := &f.state, f.state.windows[0]
	tree := app.window_tree(w)
	strip, found := strip_of(t, s, w)
	if !found {return}
	_, x, y := strip_tab(strip, 0)
	strip_click(s, w, .Left, x, y)
	testing.expect_value(t, strip_marks(w), "1000")
	_, x, y = strip_tab(strip, 2)
	strip_click(s, w, .Left, x, y, {.Control})
	testing.expect_value(t, strip_marks(w), "1010")
	shown := layout.stack_tab(tree, layout.find_content(tree, left[2]))
	testing.expect_value(t, layout.stack_shown_tab(tree, tree.focus), shown)
	_, x, y = strip_tab(strip, 3)
	strip_click(s, w, .Left, x, y, {.Shift})
	testing.expect_value(t, strip_marks(w), "0011")
	_, x, y = strip_tab(strip, 0)
	strip_click(s, w, .Left, x, y, {.Control, .Shift})
	testing.expect_value(t, strip_marks(w), "1111")

	// A marked tab pressed shows and keeps the marks while held; its release collapses them to it.
	_, x, y = strip_tab(strip, 1)
	strip_button(s, w, .Left, true, x, y)
	testing.expect_value(t, strip_marks(w), "1111")
	strip_button(s, w, .Left, false, x, y)
	testing.expect_value(t, strip_marks(w), "0100")
	focused, _ := layout.pane_content(tree, tree.focus)
	testing.expect_value(t, focused, left[1])
}

// x and the middle button close a marked tab with every other marked tab, asking once for them all when one
// of them is split and the split tab close asks, as for app tabs; an unmarked tab closes alone.
@(test)
place_strip_closes_marked_tabs_together :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	left, _, ok := strip_places(t, &f, "place-strip-close-marked", more = 2)
	if !ok {return}
	s, w := &f.state, f.state.windows[0]
	tree := app.window_tree(w)
	strip, found := strip_of(t, s, w)
	if !found {return}
	_, x, y := strip_tab(strip, 0)
	strip_click(s, w, .Left, x, y)
	app.pane_split(s, w, .Down)
	app.update_motion(s)
	_, x, y = strip_tab(strip, 1)
	strip_click(s, w, .Left, x, y, {.Control})
	testing.expect_value(t, strip_marks(w), "1100")

	s.settings.interface.confirm += {.Close_Split_Tab}
	r, _, _ := strip_tab(strip, 0)
	close := views.tab_close_rect(strip.bar, r.x, w.scale)
	if !testing.expect(t, close.width > 0) {return}
	strip_click(s, w, .Left, close.x + close.width / 2, close.y + close.height / 2)
	pending := ui.confirmation_asking(&w.confirmation, app.Pending_Close)
	if !testing.expect(t, pending != nil) {return}
	testing.expect_value(t, pending.tabs, 2)
	testing.expect_value(t, pending.panes, 3)
	testing.expect_value(t, layout.stack_count(tree, layout.find_content(tree, left[0])), 4)
	app.confirmation_finish(s, w, true)
	testing.expect_value(t, layout.find_content(tree, left[0]), layout.INVALID_NODE)
	testing.expect_value(t, layout.find_content(tree, left[1]), layout.INVALID_NODE)
	testing.expect_value(t, layout.stack_count(tree, layout.find_content(tree, left[2])), 2)

	// An unmarked tab closes alone on the middle button's press; one pane asks nothing.
	app.update_motion(s)
	strip, _ = strip_of(t, s, w)
	_, x, y = strip_tab(strip, 1)
	strip_button(s, w, .Middle, true, x, y)
	testing.expect(t, ui.confirmation_asking(&w.confirmation, app.Pending_Close) == nil)
	testing.expect_value(t, layout.find_content(tree, left[3]), layout.INVALID_NODE)
	testing.expect_value(t, layout.stack_count(tree, layout.find_content(tree, left[2])), 1)
	strip_button(s, w, .Middle, false, x, y)
}

// The right button opens the app tab menu's close rows for a place tab: Close to the right, Close others and
// Close, or, on a marked tab of several, Close others and Close N selected tabs. Its rows close those tabs.
@(test)
place_tab_menu_offers_the_close_rows :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	left, _, ok := strip_places(t, &f, "place-tab-menu", more = 2)
	if !ok {return}
	s, w := &f.state, f.state.windows[0]
	tree := app.window_tree(w)
	strip, found := strip_of(t, s, w)
	if !found {return}
	labels :: proc(w: ^app.Window) -> [dynamic]string {
		app.tab_menu_sync(w)
		rows := make([dynamic]string, context.temp_allocator)
		for item in w.tab_menu.items {append(&rows, item.label)}
		return rows
	}
	_, x, y := strip_tab(strip, 1)
	strip_click(s, w, .Right, x, y)
	if !testing.expect(t, app.tab_menu_shown(w)) {return}
	rows := labels(w)
	if testing.expect_value(t, len(rows), 5) {
		testing.expect_value(t, rows[0], "Zoom tab area")
		testing.expect_value(t, rows[1], "")
		testing.expect_value(t, rows[2], "Close to the right")
		testing.expect_value(t, rows[3], "Close others")
		testing.expect_value(t, rows[4], "Close")
	}
	// Close to the right closes the last two tabs.
	ui.menu_select(&w.tab_menu.menu, 2)
	app.tab_menu_choose(s, w)
	testing.expect_value(t, layout.stack_count(tree, layout.find_content(tree, left[0])), 2)
	testing.expect_value(t, layout.find_content(tree, left[3]), layout.INVALID_NODE)

	app.update_motion(s)
	strip, _ = strip_of(t, s, w)
	_, x, y = strip_tab(strip, 0)
	strip_click(s, w, .Left, x, y)
	_, x, y = strip_tab(strip, 1)
	strip_click(s, w, .Left, x, y, {.Control})
	strip_click(s, w, .Right, x, y)
	rows = labels(w)
	if testing.expect_value(t, len(rows), 4) {
		testing.expect_value(t, rows[0], "Zoom tab area")
		testing.expect_value(t, rows[1], "")
		testing.expect_value(t, rows[2], "Close others")
		testing.expect_value(t, rows[3], "Close 2 selected tabs")
	}
	testing.expect(t, !app.tab_menu_enabled(w, 2), "no other tab to close")
	app.overlay_close(s, w)
}

// A marked tab dragged along its strip moves there at once, as app tabs do, the others easing aside; a cancel
// puts the tabs back in their order, and a release keeps where they went.
@(test)
place_strip_reorders_live_and_a_cancel_restores :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	left, right, ok := strip_places(t, &f, "place-strip-live-reorder", more = 1)
	if !ok {return}
	s, w := &f.state, f.state.windows[0]
	strip, found := strip_of(t, s, w)
	if !found {return}
	_, x, y := strip_tab(strip, 0)
	last, _, _ := strip_tab(strip, 2)
	strip_hold(s, w, x, y, last.x + last.width - 4, y)
	destination, _ := app.pane_drag_destination(w).(app.Pane_Drop)
	testing.expect_value(t, destination.place, app.Pane_Place.Reorder)
	testing.expect_value(t, strip_order(w, left[:]), "201")
	state := strip_state(w)
	if testing.expect(t, state != nil) {
		// The held tab rides on the pointer, kept within the strip; the others rest in their slots.
		testing.expect_value(t, state.motion.tab_positions[2].value, f32(2))
		testing.expect_value(t, state.motion.tab_positions[0].value, f32(0))
	}
	app.arrange_cancel(s, w)
	testing.expect_value(t, strip_order(w, left[:]), "012")
	strip_button(s, w, .Left, false, x, y)

	app.update_motion(s)
	strip, _ = strip_of(t, s, w)
	_, x, y = strip_tab(strip, 0)
	// The held tab's start one tab in passes the next tab's middle, not the last's.
	middle, _, _ := strip_tab(strip, 1)
	strip_hold(s, w, x, y, middle.x + 12, y)
	strip_button(s, w, .Left, false, middle.x + 12, y)
	testing.expect_value(t, strip_order(w, left[:]), "102")
	testing.expect(t, app.pane_drag_destination(w) == nil)
	// Leaving the strip puts them back too: a tab held over the panes is a pane drag again.
	strip, _ = strip_of(t, s, w)
	_, x, y = strip_tab(strip, 0)
	strip_hold(s, w, x, y, last.x + last.width - 4, y)
	testing.expect_value(t, strip_order(w, left[:]), "021")
	pane: layout.Rect
	for placed in w.panes {if placed.content == right {pane = placed.rect}}
	app.handle_event(s, input.Mouse_Move_Event{window = w.id, x = i32(pane.x + pane.width / 2),
		y = i32(pane.y + pane.height / 2), buttons = {.Left}})
	testing.expect_value(t, strip_order(w, left[:]), "102")
	app.arrange_cancel(s, w)
	strip_button(s, w, .Left, false, x, y)
}

// Marked tabs move along the strip together in their order; dropped beside a pane they leave the place
// together, as a place of their own.
@(test)
place_strip_moves_marked_tabs_as_a_block :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	left, right, ok := strip_places(t, &f, "place-strip-block", more = 2)
	if !ok {return}
	s, w := &f.state, f.state.windows[0]
	tree := app.window_tree(w)
	strip, found := strip_of(t, s, w)
	if !found {return}
	_, x, y := strip_tab(strip, 0)
	strip_click(s, w, .Left, x, y)
	_, x, y = strip_tab(strip, 1)
	strip_click(s, w, .Left, x, y, {.Control})
	last, _, _ := strip_tab(strip, 3)
	strip_hold(s, w, x, y, last.x + last.width - 4, y)
	testing.expect_value(t, strip_order(w, left[:]), "2301")
	strip_button(s, w, .Left, false, last.x + last.width - 4, y)
	testing.expect_value(t, strip_order(w, left[:]), "2301")
	testing.expect_value(t, strip_marks(w), "0011")

	app.update_motion(s)
	strip, _ = strip_of(t, s, w)
	_, x, y = strip_tab(strip, 3)
	target: layout.Pane_Rect
	for pane in w.panes {if pane.content == right {target = pane}}
	area := target.rect
	destination := strip_drag(s, w, x, y, area.x + area.width - 40 * w.scale, area.y + area.height / 2)
	drop, _ := destination.(app.Pane_Drop)
	testing.expect_value(t, drop.place, app.Pane_Place.Beside)
	a, b := layout.find_content(tree, left[0]), layout.find_content(tree, left[1])
	testing.expect_value(t, layout.stack_count(tree, layout.find_content(tree, left[2])), 2)
	testing.expect_value(t, layout.stack_count(tree, a), 2)
	testing.expect_value(t, layout.stack_root(tree, a), layout.stack_root(tree, b))
	testing.expect_value(t, layout.stack_index(tree, a), 0)
	testing.expect_value(t, layout.stack_index(tree, b), 1)
	testing.expect_value(t, layout.stack_shown_tab(tree, a), layout.stack_tab(tree, b))
}

// The pointer over a strip is the title bar's: the arrow on the shown tab, the hand on every other tab, on
// close buttons, on + and on the Zoom button.
@(test)
place_strip_pointer_shows_the_hand_except_on_the_shown_tab :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	_, _, ok := strip_places(t, &f, "place-strip-pointer")
	if !ok {return}
	s, w := &f.state, f.state.windows[0]
	strip, found := strip_of(t, s, w)
	if !found {return}
	shown, x, y := strip_tab(strip, 1)
	pointer_expect_move(t, s, w, x, y, .Arrow)
	close := views.tab_close_rect(strip.bar, shown.x, w.scale)
	pointer_expect_move(t, s, w, close.x + close.width / 2, close.y + close.height / 2, .Hand)
	_, x, y = strip_tab(strip, 0)
	pointer_expect_move(t, s, w, x, y, .Hand)
	add := views.tab_new_rect(strip.bar)
	pointer_expect_move(t, s, w, add.x + add.width / 2, add.y + add.height / 2, .Hand)
	pointer_expect_move(t, s, w, strip.zoom.x + strip.zoom.width / 2, strip.zoom.y + strip.zoom.height / 2, .Hand)
	pointer_expect_move(t, s, w, strip.zoom.x - 4, strip.strip.y + strip.strip.height / 2, .Arrow)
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
		strip, found := strip_of(t, s, w)
		if !found {return}
		mover: layout.Pane_Rect
		for pane in w.panes {if pane.content == right {mover = pane}}
		from := app.pane_header_layout(w, mover)
		// Past the window edge band, which narrows to 8 DIPs over a strip.
		first, _, y := strip_tab(strip, 0)
		x := first.x + 14 * w.scale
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

	app.update_motion(s)
	strip, found := strip_of(t, s, w)
	if !found {return}
	_, x0, y0 := strip_tab(strip, 1)
	to, _, _ := strip_tab(strip, 0)
	// Past the window edge band, which narrows to 8 DIPs over a strip.
	destination := strip_drag(s, w, x0, y0, to.x + 12 * w.scale, y0)
	drop, _ := destination.(app.Pane_Drop)
	testing.expect_value(t, drop.place, app.Pane_Place.Reorder)
	testing.expect_value(t, drop.index, 0)
	testing.expect_value(t, layout.stack_index(tree, layout.find_content(tree, upper)), 0)
	testing.expect_value(t, layout.stack_index(tree, layout.find_content(tree, left[0])), 1)
	testing.expect_value(t, tab_of(tree, lower), tab_of(tree, upper))

	target: layout.Pane_Rect
	for pane in w.panes {if pane.content == right {target = pane}}
	area := target.rect
	strip, _ = strip_of(t, s, w)
	_, x0, y0 = strip_tab(strip, 0)
	destination = strip_drag(s, w, x0, y0, area.x + area.width - 40 * w.scale, area.y + area.height / 2)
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

// Presses a pane's header title and passes the drag threshold, without letting go.
@(private = "file")
header_hold :: proc(s: ^app.App, w: ^app.Window, content: layout.Content) {
	for pane in w.panes {
		if pane.content != content {continue}
		title := app.pane_header_layout(w, pane).title
		x, y := title.x + 4, title.y + title.height / 2
		gesture_button(s, w, .Left, true, x, y)
		_ = app.pane_drag_move(s, w, x + 12, y + 12, false, false)
		return
	}
}

// Where a pane drag would land now.
@(private = "file")
drop_now :: proc(w: ^app.Window) -> app.Pane_Drop {
	drop, _ := app.pane_drag_destination(w).(app.Pane_Drop)
	return drop
}

// A pane dropped over a place with tabs goes beside the whole place, on the side of its rect nearest the
// pointer, not beside the pane under the pointer inside its tab.
@(test)
a_pane_dropped_on_a_place_goes_beside_the_whole_place :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	left, right, ok := strip_places(t, &f, "place-drop-beside")
	if !ok {return}
	s, w := &f.state, f.state.windows[0]
	tree := app.window_tree(w)
	root := layout.stack_root(tree, layout.find_content(tree, left[0]))
	whole, found := app.place_rect_of(w, root)
	if !testing.expect(t, found) {return}
	strip := w.stacks[0].strip
	middle_x, middle_y := whole.x + whole.width / 2, strip.y + strip.height + (whole.height - strip.height) / 2
	Side :: struct {
		x, y:      f32,
		direction: layout.Direction,
	}
	sides := [?]Side {
		{whole.x + whole.width - 40, middle_y, .Right},
		{whole.x + 40, middle_y, .Left},
		{middle_x, strip.y + strip.height + 40, .Up},
		{middle_x, whole.y + whole.height - 40, .Down},
	}
	header_hold(s, w, right)
	for side in sides {
		_ = app.pane_drag_move(s, w, side.x, side.y, false, false)
		drop := drop_now(w)
		testing.expectf(t, drop.place == .Beside && drop.target == root && drop.direction == side.direction &&
			drop.fit == .Fits, "%v: %v", side.direction, drop)
	}
	_ = app.pane_drag_move(s, w, sides[0].x, sides[0].y, false, false)
	gesture_button(s, w, .Left, false, sides[0].x, sides[0].y)
	moved := layout.find_content(tree, right)
	testing.expect_value(t, layout.stack_count(tree, moved), 1)
	testing.expect_value(t, layout.stack_count(tree, layout.find_content(tree, left[0])), 2)
	for pane in w.panes {
		if pane.content == right {testing.expect(t, pane.rect.x >= whole.x + whole.width / 2)}
	}
}

// A pane of a tab holding a split, dropped on its own place, leaves its tab and goes beside the place; a tab
// dragged from the strip onto its own place's panes does too.
@(test)
a_pane_or_tab_dropped_on_its_own_place_goes_beside_it :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	left, _, ok := strip_places(t, &f, "place-drop-own")
	if !ok {return}
	s, w := &f.state, f.state.windows[0]
	tree := app.window_tree(w)
	app.pane_split(s, w, .Down)
	lower, _ := layout.pane_content(tree, tree.focus)
	root := layout.stack_root(tree, layout.find_content(tree, left[1]))
	whole, _ := app.place_rect_of(w, root)
	x, y := whole.x + whole.width - 40, whole.y + whole.height / 2
	header_hold(s, w, lower)
	_ = app.pane_drag_move(s, w, x, y, false, false)
	drop := drop_now(w)
	testing.expect_value(t, drop.place, app.Pane_Place.Beside)
	testing.expect_value(t, drop.target, root)
	gesture_button(s, w, .Left, false, x, y)
	testing.expect_value(t, layout.stack_count(tree, layout.find_content(tree, lower)), 1)
	testing.expect_value(t, layout.stack_count(tree, layout.find_content(tree, left[1])), 2)

	app.update_motion(s)
	point, found := strip_of(t, s, w)
	if !found {return}
	_, tx, ty := strip_tab(point, 0)
	root = layout.stack_root(tree, layout.find_content(tree, left[0]))
	whole, _ = app.place_rect_of(w, root)
	// Below the place: the pane beside it on the right leaves too little width for a third column.
	x, y = whole.x + whole.width / 2, whole.y + whole.height - 40
	destination := strip_drag(s, w, tx, ty, x, y)
	tab_drop, _ := destination.(app.Pane_Drop)
	testing.expect_value(t, tab_drop.place, app.Pane_Place.Beside)
	testing.expect_value(t, tab_drop.target, root)
	testing.expect_value(t, tab_drop.fit, app.Drop_Fit.Fits)
	testing.expect_value(t, layout.stack_count(tree, layout.find_content(tree, left[0])), 1)
	testing.expect_value(t, layout.stack_count(tree, layout.find_content(tree, left[1])), 1)
}

// The strip of the place at `root` in w, as w lays it out now.
@(private = "file")
strip_of_root :: proc(
	t: ^testing.T,
	s: ^app.App,
	w: ^app.Window,
	root: layout.Node_Id,
) -> app.Place_Strip_Point {
	for stack in w.stacks {
		if stack.root != root {continue}
		r := stack.strip
		point, found := app.place_strip_at(s, w, r.x + 1, r.y + r.height - 1)
		testing.expect(t, found)
		return point
	}
	testing.expectf(t, false, "no strip for place %v", root)
	return {}
}

// Presses or releases a key during a drag, with no pointer move.
@(private = "file")
drag_key :: proc(s: ^app.App, w: ^app.Window, key: input.Key, pressed: bool, held: input.Modifiers = {}) {
	app.handle_event(s, input.Key_Event{window = w.id, key = key, pressed = pressed, modifiers = held})
}

// Resting on a hidden tab of a place's strip for the hover delay shows that tab and strip-locks drops into
// that place (D-116). Moving directly onto a place's panes without crossing its strip lands beside the whole
// place; holding Ctrl drops beside the pane under the pointer inside the shown tab.
@(test)
a_ctrl_drop_lands_inside_a_place_and_a_plain_one_beside_it :: proc(t: ^testing.T) {
	for mode in 0 ..< 3 {
		// 0 = plain direct drop (beside place), 1 = Ctrl direct drop (inside), 2 = strip-locked drop (inside)
		f: Palette_Fixture
		defer palette_fixture_destroy(t, &f)
		left, right, ok := strip_places(t, &f, mode == 0 ? "place-drop-plain" : (mode == 1 ? "place-drop-ctrl" : "place-drop-lock"))
		if !ok {return}
		s, w := &f.state, f.state.windows[0]
		tree := app.window_tree(w)
		point, found := strip_of(t, s, w)
		if !found {return}
		header_hold(s, w, right)
		shown := layout.find_content(tree, left[1])
		if mode == 2 {
			_, tx, ty := strip_tab(point, 0)
			testing.expect(t, layout.pane_hidden(tree, layout.find_content(tree, left[0])))
			_ = app.pane_drag_move(s, w, tx, ty, false, false)
			testing.expect_value(t, drop_now(w).place, app.Pane_Place.Join)
			time.sleep(400 * time.Millisecond)
			_ = app.pane_drag_move(s, w, tx + 1, ty, false, false)
			shown = layout.find_content(tree, left[0])
			testing.expect(t, !layout.pane_hidden(tree, shown), "resting on a hidden tab shows it")
		}
		root := layout.stack_root(tree, shown)
		whole, _ := app.place_rect_of(w, root)
		x, y := whole.x + whole.width - 40, whole.y + whole.height / 2
		ctrl := mode == 1
		_ = app.pane_drag_move(s, w, x, y, false, ctrl)
		drop := drop_now(w)
		testing.expect_value(t, drop.place, app.Pane_Place.Beside)
		testing.expect_value(t, drop.target, mode == 0 ? root : shown)
		strip_button(s, w, .Left, false, x, y, ctrl ? {.Control} : {})
		moved := layout.find_content(tree, right)
		if mode != 0 {
			testing.expect_value(t, layout.stack_root(tree, moved), root)
			testing.expect_value(t, layout.stack_tab(tree, moved), layout.stack_tab(tree, shown))
		} else {
			testing.expect_value(t, layout.stack_count(tree, moved), 1)
			testing.expect_value(t, layout.stack_count(tree, shown), 2)
		}
	}
}

// Over a pane outside every place with tabs, Ctrl changes nothing.
@(test)
ctrl_over_a_pane_outside_a_place_drops_as_plain :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	left, right, ok := strip_places(t, &f, "place-drop-ctrl-outside")
	if !ok {return}
	s, w := &f.state, f.state.windows[0]
	tree := app.window_tree(w)
	target: layout.Pane_Rect
	for pane in w.panes {if pane.content == right {target = pane}}
	area := target.rect
	x, y := area.x + area.width - 40 * w.scale, area.y + area.height / 2
	header_hold(s, w, left[1])
	_ = app.pane_drag_move(s, w, x, y, false, false)
	plain := drop_now(w)
	testing.expect_value(t, plain.place, app.Pane_Place.Beside)
	testing.expect_value(t, plain.target, layout.find_content(tree, right))
	_ = app.pane_drag_move(s, w, x, y, false, true)
	testing.expect_value(t, drop_now(w), plain)
	_ = app.gesture_cancel(s, w)
}

// Under D-116 recursive places, Ctrl lets a whole place, a block of marked tabs, or a single tab nest inside
// another place's shown tab, and scrolling the wheel while holding Ctrl steps the drop target outward.
@(test)
ctrl_nests_a_tab_but_not_a_whole_place_or_a_block :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	left, right, ok := strip_places(t, &f, "place-drop-ctrl-span")
	if !ok {return}
	s, w := &f.state, f.state.windows[0]
	tree := app.window_tree(w)
	if !testing.expect(t, app.pane_tab_add_shell(s, w, layout.find_content(tree, right))) {return}
	app.update_motion(s)
	other := layout.stack_root(tree, layout.find_content(tree, right))
	other_shown := layout.tab_pane(tree, layout.stack_shown_tab(tree, other))
	source := layout.stack_root(tree, layout.find_content(tree, left[0]))
	whole, found := app.place_rect_of(w, other)
	if !testing.expect(t, found) {return}
	x, y := whole.x + whole.width * 3 / 4, whole.y + whole.height / 2

	strip := strip_of_root(t, s, w, source)
	_, tx, ty := strip_tab(strip, 1)
	empty := strip.strip
	ex, ey := strip.zoom.x - 4, empty.y + empty.height / 2
	gesture_button(s, w, .Left, true, ex, ey)
	_ = app.pane_drag_move(s, w, ex - 12, ey + 12, false, true)
	_ = app.pane_drag_move(s, w, x, y, false, true)
	testing.expect_value(t, drop_now(w).target, other_shown)
	// Ctrl+wheel up steps outward from the inner pane to the enclosing place.
	testing.expect(t, app.pane_drag_wheel(s, w, 1, true))
	testing.expect_value(t, drop_now(w).target, other)
	// Ctrl+wheel down steps back inward to the inner pane.
	testing.expect(t, app.pane_drag_wheel(s, w, -1, true))
	testing.expect_value(t, drop_now(w).target, other_shown)
	_ = app.gesture_cancel(s, w)
	gesture_button(s, w, .Left, false, x, y)

	_, x0, y0 := strip_tab(strip, 0)
	strip_click(s, w, .Left, x0, y0)
	strip_click(s, w, .Left, tx, ty, {.Control})
	marks := app.place_strip_state(w, source)
	testing.expect(t, marks != nil && marks.marked[0] && marks.marked[1], "both tabs are marked")
	gesture_button(s, w, .Left, true, tx, ty)
	_ = app.pane_drag_move(s, w, tx + 12, ty + 12, false, true)
	_ = app.pane_drag_move(s, w, x, y, false, true)
	testing.expect_value(t, drop_now(w).target, other_shown)
	_ = app.gesture_cancel(s, w)
	gesture_button(s, w, .Left, false, x, y)
	strip_click(s, w, .Left, tx, ty)

	destination := strip_drag(s, w, tx, ty, x, y, inside = true)
	drop, _ := destination.(app.Pane_Drop)
	testing.expect_value(t, drop.place, app.Pane_Place.Beside)
	testing.expect(t, drop.target != other && layout.stack_root(tree, drop.target) == other,
		"a single tab with Ctrl lands beside a pane inside the place")
	testing.expect_value(t, layout.stack_root(tree, layout.find_content(tree, left[1])), other)
}

// Shift swaps with the pane under the pointer even with Ctrl held, and pressing or releasing either key with
// the pointer still re-targets the drop at once.
@(test)
drag_modifiers_retarget_the_drop_without_a_move :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	left, right, ok := strip_places(t, &f, "place-drop-ctrl-keys")
	if !ok {return}
	s, w := &f.state, f.state.windows[0]
	tree := app.window_tree(w)
	shown := layout.find_content(tree, left[1])
	root := layout.stack_root(tree, shown)
	whole, _ := app.place_rect_of(w, root)
	x, y := whole.x + whole.width - 40, whole.y + whole.height / 2
	header_hold(s, w, right)
	_ = app.pane_drag_move(s, w, x, y, true, true)
	testing.expect_value(t, drop_now(w).place, app.Pane_Place.Swap)
	_ = app.pane_drag_move(s, w, x, y, false, false)
	testing.expect_value(t, drop_now(w).target, root)
	drag_key(s, w, .Control_Left, true)
	testing.expect_value(t, drop_now(w).target, shown)
	drag_key(s, w, .Shift_Left, true, {.Control})
	testing.expect_value(t, drop_now(w).place, app.Pane_Place.Swap)
	drag_key(s, w, .Shift_Left, false, {.Control, .Shift})
	drop := drop_now(w)
	testing.expect_value(t, drop.place, app.Pane_Place.Beside)
	testing.expect_value(t, drop.target, shown)
	drag_key(s, w, .Control_Left, false, {.Control})
	testing.expect_value(t, drop_now(w).target, root)
	_ = app.gesture_cancel(s, w)
}

// 1-tab groups (D-116 Option A): created from right-click on a split divider ("Group these panes") or on a
// pane header title ("Group pane" / "Group parent split"), shown with a strip even with 1 tab, and
// ungrouped from the strip context menu or command.
@(test)
one_tab_group_menus_and_ungroup :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	if !palette_fixture_create(t, &f, "one-tab-group-menus") {return}
	s, w := &f.state, f.state.windows[0]
	app.window_resize(s, w, 1600, 900)
	app.pane_split(s, w, .Right, 0.5)
	app.update_motion(s)
	tree := app.window_tree(w)
	testing.expect_value(t, len(w.stacks), 0)
	if !testing.expect(t, len(w.dividers) >= 1) {return}

	// Right-clicking the split divider opens "Group these panes" and wraps both panes into a 1-tab place.
	bar := w.dividers[0].rect
	dx, dy := bar.x + bar.width / 2, bar.y + bar.height / 2
	strip_click(s, w, .Right, dx, dy)
	testing.expect(t, app.dock_divider_menu_shown(w))
	if testing.expect_value(t, len(w.divider_menu.items), 1) {
		testing.expect_value(t, w.divider_menu.items[0].label, "Group these panes")
	}
	app.dock_divider_menu_choose(s, w)
	app.update_motion(s)
	testing.expect_value(t, len(w.stacks), 1)
	testing.expect_value(t, layout.stack_count(tree, w.stacks[0].root), 1)

	// Right-clicking the 1-tab place's empty strip offers "Ungroup" and dissolves it.
	sr := w.stacks[0].strip
	strip_click(s, w, .Right, sr.x + sr.width - 4, sr.y + sr.height / 2)
	testing.expect(t, app.tab_menu_shown(w))
	if testing.expect_value(t, len(w.tab_menu.items), 1) {
		testing.expect_value(t, w.tab_menu.items[0].label, "Ungroup")
	}
	app.tab_menu_choose(s, w)
	app.update_motion(s)
	testing.expect_value(t, len(w.stacks), 0)

	// Right-clicking a pane header title offers "Group pane" and "Group parent split".
	pane := w.panes[0]
	hx, hy := pane.rect.x + 80, pane.rect.y + 10
	strip_click(s, w, .Right, hx, hy)
	testing.expect(t, app.dock_divider_menu_shown(w))
	if testing.expect_value(t, len(w.divider_menu.items), 2) {
		testing.expect_value(t, w.divider_menu.items[0].label, "Group pane")
		testing.expect_value(t, w.divider_menu.items[1].label, "Group parent split")
	}
	app.dock_divider_menu_choose(s, w)
	app.update_motion(s)
	testing.expect_value(t, len(w.stacks), 1)
	testing.expect_value(t, layout.stack_count(tree, w.stacks[0].root), 1)
}

// Nested places (D-116): panes sharing a split inside a tab keep Add tab and start a nested place at
// depth 2; closing the sibling keeps it nested; Promote tabs up (and dragging its empty strip onto the
// parent strip) merges its tabs into the parent place.
@(test)
nested_places_stay_nested_promote_and_strip_drag_merge :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	left, _, ok := strip_places(t, &f, "nested-places-promote")
	if !ok {return}
	s, w := &f.state, f.state.windows[0]
	tree := app.window_tree(w)
	outer := layout.stack_root(tree, layout.find_content(tree, left[1]))
	app.pane_focus(s, w, layout.find_content(tree, left[1]))
	app.pane_split(s, w, .Down, 0.5)
	app.update_motion(s)
	// Panes sharing a split tab keep Add tab in their header.
	split_pane: layout.Pane_Rect
	for p in w.panes {if p.node == tree.focus {split_pane = p}}
	testing.expect(t, app.pane_header_layout(w, split_pane).buttons[.Add_Tab].width > 0)

	// Add tab on the split pane starts a nested 2-tab place at depth 2.
	testing.expect(t, app.pane_tab_add_shell(s, w, tree.focus))
	app.update_motion(s)
	inner := layout.stack_root(tree, tree.focus)
	testing.expect(t, inner != outer && layout.parent_place(tree, inner) == outer)
	testing.expect_value(t, len(w.stacks), 2)
	testing.expect_value(t, w.stacks[0].depth, 1)
	testing.expect_value(t, w.stacks[1].depth, 2)

	// Closing the sibling beside the nested place keeps it nested.
	sibling := layout.find_content(tree, left[1])
	app.pane_close_at(s, w.workspace, w.workspace.selected, sibling)
	app.update_motion(s)
	testing.expect_value(t, len(w.stacks), 2)
	testing.expect_value(t, layout.parent_place(tree, inner), outer)

	// Dragging the nested place's empty strip onto the outer place's strip merges its tabs up.
	outer_strip := strip_of_root(t, s, w, outer)
	inner_strip := strip_of_root(t, s, w, inner)
	// The empty room before the strip's Zoom button drags the place.
	ex := inner_strip.strip.x + inner_strip.strip.width - inner_strip.zoom.width - 4
	ey := inner_strip.strip.y + inner_strip.strip.height / 2
	ox, oy := outer_strip.strip.x + outer_strip.strip.width - 4, outer_strip.strip.y + outer_strip.strip.height / 2
	_ = strip_drag(s, w, ex, ey, ox, oy)
	app.update_motion(s)
	testing.expect_value(t, len(w.stacks), 1)
	testing.expect_value(t, layout.stack_count(tree, outer), 3)
}

// The middle of `r`.
@(private = "file")
rect_middle :: proc(r: render.Rect) -> (x, y: f32) {
	return r.x + r.width / 2, r.y + r.height / 2
}

// A | Outer[ Tab1(outer_direct / Inner[ .., inner_pane ]), Tab2 ], focused on inner_pane.
@(private = "file")
nested_zoom_places :: proc(
	t: ^testing.T,
	f: ^Palette_Fixture,
	name: string,
) -> (
	outer, inner, outer_direct, inner_pane: layout.Node_Id,
	ok: bool,
) {
	left, _, made := strip_places(t, f, name)
	if !made {return}
	s, w := &f.state, f.state.windows[0]
	tree := app.window_tree(w)
	outer_direct = layout.find_content(tree, left[1])
	outer = layout.stack_root(tree, outer_direct)
	app.pane_focus(s, w, outer_direct)
	app.pane_split(s, w, .Down, 0.5)
	if !testing.expect(t, app.pane_tab_add_shell(s, w, tree.focus)) {return}
	app.update_motion(s)
	inner_pane = tree.focus
	inner = layout.stack_root(tree, inner_pane)
	return outer, inner, outer_direct, inner_pane, testing.expect(t, inner != outer)
}

// Zoom buttons (pane.zoom_style buttons, WORK-710): each place's strip, nested or not, has a Zoom button
// that zooms that place and unzooms it on its next press; the pane header's Zoom shows the pane alone from
// any view and unzooms on its next press; Zoom tab area does for the focused pane's closest place what its
// strip's button does. The strip menu's Zoom tab area anchors the zoom on its place while focus moves
// inside it.
@(test)
zoom_buttons_zoom_a_tab_area_or_the_pane_and_unzoom_in_one_press :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	outer, inner, outer_direct, inner_pane, ok := nested_zoom_places(t, &f, "zoom-buttons")
	if !ok {return}
	s, w := &f.state, f.state.windows[0]

	for place in ([?]layout.Node_Id{outer, inner}) {
		strip := strip_of_root(t, s, w, place)
		if !testing.expect(t, strip.zoom.width > 0) {return}
		x, y := rect_middle(strip.zoom)
		tip, _ := app.place_strip_tooltip(s, w, x, y)
		testing.expect_value(t, tip, "Zoom tab area")
		strip_click(s, w, .Left, x, y)
		testing.expect_value(t, app.pane_view_unit(w), place)
		testing.expect_value(t, app.pane_view_current(w), layout.Pane_View.Zoom)
		strip = strip_of_root(t, s, w, place)
		x, y = rect_middle(strip.zoom)
		tip, _ = app.place_strip_tooltip(s, w, x, y)
		testing.expect_value(t, tip, "Unzoom")
		strip_click(s, w, .Left, x, y)
		testing.expect_value(t, app.pane_view_current(w), layout.Pane_View.Split)
	}

	app.pane_focus(s, w, inner_pane)
	app.run_action(s, w, .Zoom_Pane)
	testing.expect_value(t, app.pane_view_unit(w), inner_pane)
	testing.expect_value(t, app.pane_view_current(w), layout.Pane_View.Zoom_Pane)
	app.run_action(s, w, .Zoom_Pane)
	testing.expect_value(t, app.pane_view_current(w), layout.Pane_View.Split)

	app.run_action(s, w, .Zoom_Area)
	testing.expect_value(t, app.pane_view_unit(w), inner)
	app.run_action(s, w, .Zoom_Pane)
	testing.expect_value(t, app.pane_view_unit(w), inner_pane)
	app.run_action(s, w, .Zoom_Pane)
	testing.expect_value(t, app.pane_view_current(w), layout.Pane_View.Split)

	// Zooming outer from its strip menu anchors the zoom on outer, which stays as focus moves inside it.
	outer_strip := strip_of_root(t, s, w, outer)
	strip_click(s, w, .Right, outer_strip.zoom.x - 4, outer_strip.strip.y + outer_strip.strip.height / 2)
	if !testing.expect(t, app.tab_menu_shown(w)) {return}
	testing.expect_value(t, w.tab_menu.items[0].label, "Zoom tab area")
	app.tab_menu_choose(s, w)
	app.update_motion(s)
	testing.expect_value(t, app.pane_view_unit(w), outer)
	app.pane_focus(s, w, outer_direct)
	testing.expect_value(t, app.pane_view_unit(w), outer)
	app.pane_focus(s, w, inner_pane)
	testing.expect_value(t, app.pane_view_unit(w), outer)

	// Zoom tab area there shows the focused pane's closest place, and again the split view.
	app.run_action(s, w, .Zoom_Area)
	testing.expect_value(t, app.pane_view_unit(w), inner)
	app.run_action(s, w, .Zoom_Area)
	testing.expect_value(t, app.pane_view_current(w), layout.Pane_View.Split)
}

// Ages w's last Zoom press past a double click's time.
@(private = "file")
zoom_press_age :: proc(w: ^app.Window) {
	w.zoom_press.at._nsec -= 2 * i64(time.Second)
}

// The Zoom button's tooltip on the focused pane.
@(private = "file")
zoom_tooltip :: proc(s: ^app.App, w: ^app.Window) -> string {
	tree := app.window_tree(w)
	for pane in w.panes {
		if pane.node != tree.focus {continue}
		return app.pane_header_tooltip(s, w, pane, app.Pane_Header_Target(app.Pane_Header_Button.Zoom))
	}
	return ""
}

// Double press (pane.zoom_style double_press, WORK-710): strips have no Zoom button; Zoom shows the pane's
// closest place and its next press unzooms, while a quick second press on the same pane shows the pane
// alone, from the split view or from the zoomed place; a press from an outer place zoomed from its strip
// menu unzooms.
@(test)
zoom_double_press_shows_the_tab_area_or_the_pane_alone :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	outer, inner, outer_direct, inner_pane, ok := nested_zoom_places(t, &f, "zoom-double-press")
	if !ok {return}
	s, w := &f.state, f.state.windows[0]
	s.settings.pane.zoom_style = .Double_Press
	app.window_relayout(s, w)
	testing.expect_value(t, strip_of_root(t, s, w, outer).zoom, render.Rect{})
	testing.expect_value(t, zoom_tooltip(s, w), "Zoom tab area (double-click: pane alone)")

	// A slow second press unzooms.
	app.run_action(s, w, .Zoom_Pane)
	testing.expect_value(t, app.pane_view_unit(w), inner)
	testing.expect_value(t, zoom_tooltip(s, w), "Zoom pane")
	zoom_press_age(w)
	testing.expect_value(t, zoom_tooltip(s, w), "Unzoom")
	app.run_action(s, w, .Zoom_Pane)
	testing.expect_value(t, app.pane_view_current(w), layout.Pane_View.Split)

	// A quick second press shows the pane alone, and the next press unzooms.
	zoom_press_age(w)
	app.run_action(s, w, .Zoom_Pane)
	app.run_action(s, w, .Zoom_Pane)
	testing.expect_value(t, app.pane_view_unit(w), inner_pane)
	testing.expect_value(t, app.pane_view_current(w), layout.Pane_View.Zoom_Pane)
	app.run_action(s, w, .Zoom_Pane)
	testing.expect_value(t, app.pane_view_current(w), layout.Pane_View.Split)

	// Quick presses after a double press take it back to the place: leaving the pane alone arms no double.
	app.run_action(s, w, .Zoom_Pane)
	app.run_action(s, w, .Zoom_Pane)
	testing.expect_value(t, app.pane_view_unit(w), inner_pane)
	app.run_action(s, w, .Zoom_Pane)
	testing.expect_value(t, app.pane_view_current(w), layout.Pane_View.Split)
	app.run_action(s, w, .Zoom_Pane)
	testing.expect_value(t, app.pane_view_unit(w), inner)
	testing.expect_value(t, app.pane_view_current(w), layout.Pane_View.Zoom)
	zoom_press_age(w)
	app.run_action(s, w, .Zoom_Pane)
	testing.expect_value(t, app.pane_view_current(w), layout.Pane_View.Split)

	// From the zoomed place, a quick double press shows the pane alone.
	zoom_press_age(w)
	app.run_action(s, w, .Zoom_Pane)
	zoom_press_age(w)
	app.run_action(s, w, .Zoom_Pane)
	app.run_action(s, w, .Zoom_Pane)
	testing.expect_value(t, app.pane_view_current(w), layout.Pane_View.Zoom_Pane)
	zoom_press_age(w)
	app.run_action(s, w, .Zoom_Pane)

	// A second press on another pane is a first press there.
	zoom_press_age(w)
	app.pane_focus(s, w, outer_direct)
	app.run_action(s, w, .Zoom_Pane)
	testing.expect_value(t, app.pane_view_unit(w), outer)
	app.pane_focus(s, w, inner_pane)
	app.run_action(s, w, .Zoom_Pane)
	testing.expect_value(t, app.pane_view_current(w), layout.Pane_View.Split)
}

// Strip-lock + Ctrl+wheel across 2 levels of nesting (D-116 D3): plain drag targets outer, strip-lock on
// outer targets inner, strip-lock on inner targets leaf pane, and Ctrl+wheel steps pane -> inner -> outer.
@(test)
strip_lock_and_ctrl_wheel_step_across_nesting_levels :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	left, right, ok := strip_places(t, &f, "strip-lock-ctrl-wheel")
	if !ok {return}
	s, w := &f.state, f.state.windows[0]
	tree := app.window_tree(w)
	outer := layout.stack_root(tree, layout.find_content(tree, left[1]))
	app.pane_focus(s, w, layout.find_content(tree, left[1]))
	app.pane_split(s, w, .Down, 0.5)
	testing.expect(t, app.pane_tab_add_shell(s, w, tree.focus))
	app.update_motion(s)
	leaf := tree.focus
	inner := layout.stack_root(tree, leaf)
	leaf_rect: layout.Rect
	for p in w.panes {if p.node == leaf {leaf_rect = p.rect}}
	lx, ly := leaf_rect.x + leaf_rect.width - 40, leaf_rect.y + leaf_rect.height / 2

	header_hold(s, w, right)
	// Plain direct drag over leaf targets outermost place.
	_ = app.pane_drag_move(s, w, lx, ly, false, false)
	testing.expect_value(t, drop_now(w).target, outer)

	// Crossing outer's strip locks drops into outer (beside inner).
	os := strip_of_root(t, s, w, outer)
	_ = app.pane_drag_move(s, w, os.strip.x + os.strip.width - 8, os.strip.y + os.strip.height / 2, false, false)
	_ = app.pane_drag_move(s, w, lx, ly, false, false)
	testing.expect_value(t, drop_now(w).target, inner)

	// Crossing inner's strip locks drops into inner (beside leaf).
	is := strip_of_root(t, s, w, inner)
	_ = app.pane_drag_move(s, w, is.strip.x + is.strip.width - 8, is.strip.y + is.strip.height / 2, false, false)
	_ = app.pane_drag_move(s, w, lx, ly, false, false)
	testing.expect_value(t, drop_now(w).target, leaf)

	// Holding Ctrl starts at leaf; wheel up steps leaf -> inner -> outer; wheel down steps back to inner.
	_ = app.pane_drag_move(s, w, lx, ly, false, true)
	testing.expect_value(t, drop_now(w).target, leaf)
	testing.expect(t, app.pane_drag_wheel(s, w, 1, true))
	testing.expect_value(t, drop_now(w).target, inner)
	testing.expect(t, app.pane_drag_wheel(s, w, 1, true))
	testing.expect_value(t, drop_now(w).target, outer)
	testing.expect(t, app.pane_drag_wheel(s, w, -1, true))
	testing.expect_value(t, drop_now(w).target, inner)
	_ = app.gesture_cancel(s, w)
}
