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
	if testing.expect_value(t, len(rows), 3) {
		testing.expect_value(t, rows[0], "Close to the right")
		testing.expect_value(t, rows[1], "Close others")
		testing.expect_value(t, rows[2], "Close")
	}
	// Close to the right closes the last two tabs.
	ui.menu_select(&w.tab_menu.menu, 0)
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
	if testing.expect_value(t, len(rows), 2) {
		testing.expect_value(t, rows[0], "Close others")
		testing.expect_value(t, rows[1], "Close 2 selected tabs")
	}
	testing.expect(t, !app.tab_menu_enabled(w, 0), "no other tab to close")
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
// close buttons and on +.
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
	empty := strip.strip
	pointer_expect_move(t, s, w, empty.x + empty.width - 4, empty.y + empty.height / 2, .Arrow)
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

// Resting on a hidden tab of a place's strip for the hover delay shows that tab. A plain drop over the
// place's panes still lands beside the whole place; a Ctrl drop lands beside the pane under the pointer,
// inside the tab now shown.
@(test)
a_ctrl_drop_lands_inside_a_place_and_a_plain_one_beside_it :: proc(t: ^testing.T) {
	for ctrl in ([?]bool{false, true}) {
		f: Palette_Fixture
		defer palette_fixture_destroy(t, &f)
		left, right, ok := strip_places(t, &f, ctrl ? "place-drop-ctrl" : "place-drop-plain")
		if !ok {return}
		s, w := &f.state, f.state.windows[0]
		tree := app.window_tree(w)
		point, found := strip_of(t, s, w)
		if !found {return}
		_, tx, ty := strip_tab(point, 0)
		testing.expect(t, layout.pane_hidden(tree, layout.find_content(tree, left[0])))
		header_hold(s, w, right)
		_ = app.pane_drag_move(s, w, tx, ty, false, ctrl)
		testing.expect_value(t, drop_now(w).place, app.Pane_Place.Join)
		time.sleep(400 * time.Millisecond)
		_ = app.pane_drag_move(s, w, tx + 1, ty, false, ctrl)
		shown := layout.find_content(tree, left[0])
		testing.expect(t, !layout.pane_hidden(tree, shown), "resting on a hidden tab shows it")
		root := layout.stack_root(tree, shown)
		whole, _ := app.place_rect_of(w, root)
		x, y := whole.x + whole.width - 40, whole.y + whole.height / 2
		_ = app.pane_drag_move(s, w, x, y, false, ctrl)
		drop := drop_now(w)
		testing.expect_value(t, drop.place, app.Pane_Place.Beside)
		testing.expect_value(t, drop.target, ctrl ? shown : root)
		strip_button(s, w, .Left, false, x, y, ctrl ? {.Control} : {})
		moved := layout.find_content(tree, right)
		if ctrl {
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

// A whole place, carried from its strip's empty part, and a block of marked tabs land beside a place with
// tabs even with Ctrl held; a single tab with Ctrl lands inside it.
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
	source := layout.stack_root(tree, layout.find_content(tree, left[0]))
	whole, found := app.place_rect_of(w, other)
	if !testing.expect(t, found) {return}
	x, y := whole.x + whole.width * 3 / 4, whole.y + whole.height / 2

	strip := strip_of_root(t, s, w, source)
	_, tx, ty := strip_tab(strip, 1)
	empty := strip.strip
	ex, ey := empty.x + empty.width - 4, empty.y + empty.height / 2
	gesture_button(s, w, .Left, true, ex, ey)
	_ = app.pane_drag_move(s, w, ex - 12, ey + 12, false, true)
	_ = app.pane_drag_move(s, w, x, y, false, true)
	testing.expect_value(t, drop_now(w).target, other)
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
	testing.expect_value(t, drop_now(w).target, other)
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
