package layout_test

import "aio:layout"
import "base:runtime"
import "core:testing"

// The last choice wins; turning off the current mode clears the whole view. Zoom shows the place or the
// pane alone and again leaves, the place zoom going straight to the pane when the pane is asked for; a
// quick second press shows the pane alone from any view. Zoom chosen over a fill shows the zoom under the
// fill, or the zoom asked for when it shows more.
@(private = "file")
expected_view :: proc(view: layout.Pane_View, event: layout.Pane_View_Event) -> layout.Pane_View {
	fill, zoom := layout.pane_view_parts(view)
	switch event {
	case .Show_Pane:
		return .Zoom_Pane
	case .Toggle_Zoom_Place, .Toggle_Zoom_Pane:
		first := event == .Toggle_Zoom_Pane ? layout.Pane_Zoom.Pane : .Place
		if fill != .None {return layout.pane_view_of(.None, max(zoom, first))}
		switch zoom {
		case .None:
			return layout.pane_view_of(.None, first)
		case .Place:
			return event == .Toggle_Zoom_Place ? .Split : .Zoom_Pane
		case .Pane:
			return .Split
		}
	case .Toggle_Fill:
		if fill == .Content {return .Split}
		return layout.pane_view_of(.Content, zoom)
	case .Toggle_Screen:
		if fill == .Screen {return .Split}
		return layout.pane_view_of(.Screen, zoom)
	case .Panes_Changed:
		return .Split
	case .Place_Panes_Changed:
		// Only a view of the place, unfilled, still shows what changed in it.
		return view == .Zoom ? .Zoom : .Split
	}
	return .Split
}

@(test)
pane_view_chained_modes_return_to_split_when_toggled_off :: proc(t: ^testing.T) {
	zooms := [?]layout.Pane_View_Event{.Toggle_Zoom_Place, .Toggle_Zoom_Pane, .Show_Pane}
	for first in ([?]layout.Pane_View_Event{zooms[0], zooms[1], zooms[2], .Toggle_Fill, .Toggle_Screen}) {
		for last in ([?]layout.Pane_View_Event{.Toggle_Fill, .Toggle_Screen}) {
			if first == last {continue}
			view := layout.PANE_VIEW_TRANSITIONS[.Split][first]
			view = layout.PANE_VIEW_TRANSITIONS[view][last]
			view = layout.PANE_VIEW_TRANSITIONS[view][last]
			testing.expect_value(t, view, layout.Pane_View.Split)
		}
	}
}

@(test)
pane_view_every_transition_follows_the_rules :: proc(t: ^testing.T) {
	for row, view in layout.PANE_VIEW_TRANSITIONS {
		for next, event in row {
			testing.expectf(t, next == expected_view(view, event), "%v on %v went to %v", view, event, next)
		}
	}
}

@(test)
pane_view_parts_round_trip_and_every_state_is_reachable :: proc(t: ^testing.T) {
	reached: bit_set[layout.Pane_View] = {.Split}
	for {
		before := reached
		for view in reached {
			for next in layout.PANE_VIEW_TRANSITIONS[view] {reached += {next}}
		}
		if reached == before {break}
	}
	testing.expect_value(t, reached, ~bit_set[layout.Pane_View]{})
	for view in layout.Pane_View {
		fill, zoom := layout.pane_view_parts(view)
		testing.expect_value(t, layout.pane_view_of(fill, zoom), view)
	}
}

@(test)
pane_view_changes_that_reveal_panes_are_recorded :: proc(t: ^testing.T) {
	l: layout.Layout
	testing.expect_value(t, layout.init(&l, terminal(1)), nil)
	defer layout.destroy(&l)
	testing.expect(t, !l.panes_changed)

	reveals :: proc(t: ^testing.T, l: ^layout.Layout, loc := #caller_location) {
		testing.expect(t, l.panes_changed, loc = loc)
		testing.expect(t, l.zoom == .None, loc = loc)
		l.panes_changed, l.zoom = false, .Pane
	}
	l.zoom = .Pane
	right, err := layout.split_direction(&l, l.focus, .Right, 0.5, terminal(2))
	testing.expect_value(t, err, nil)
	reveals(t, &l)
	below, beside_error := layout.insert_beside(&l, right, .Vertical, false, 0.5, terminal(3))
	testing.expect_value(t, beside_error, nil)
	reveals(t, &l)
	moved, move_ok := layout.move_pane(&l, below, 0, .Left)
	testing.expect(t, move_ok)
	reveals(t, &l)
	_, dock_ok := layout.dock_pane(&l, moved, .Down)
	testing.expect(t, dock_ok)
	reveals(t, &l)

	testing.expect(t, layout.remove(&l, l.focus))
	reveals(t, &l)
}

@(test)
pane_view_changes_inside_a_single_pane_view_are_not_recorded :: proc(t: ^testing.T) {
	l: layout.Layout
	testing.expect_value(t, layout.init(&l, terminal(1)), nil)
	defer layout.destroy(&l)
	right, err := layout.split_direction(&l, l.focus, .Right, 0.5, terminal(2))
	testing.expect_value(t, err, nil)
	third, third_error := layout.split_direction(&l, right, .Down, 0.5, terminal(3))
	testing.expect_value(t, third_error, nil)
	l.panes_changed, l.zoom = false, .Pane
	testing.expect(t, layout.swap(&l, l.focus, right))
	layout.balance(&l)
	testing.expect(t, layout.remove(&l, third))
	testing.expect(t, !l.panes_changed)
	testing.expect(t, l.zoom == .Pane)
}

@(test)
pane_view_transfer_records_the_destination_and_a_focused_source :: proc(t: ^testing.T) {
	source, destination: layout.Layout
	testing.expect_value(t, layout.init(&source, terminal(1)), nil)
	defer layout.destroy(&source)
	testing.expect_value(t, layout.init(&destination, terminal(2)), nil)
	defer layout.destroy(&destination)
	right, err := layout.split_direction(&source, source.focus, .Right, 0.5, terminal(3))
	testing.expect_value(t, err, nil)
	source.panes_changed = false
	_, moved := layout.transfer_pane(&source, &destination, right, destination.root, .Right, false)
	testing.expect(t, moved)
	testing.expect(t, destination.panes_changed)
	testing.expect(t, !source.panes_changed)
}

@(test)
pane_view_compute_focused_places_only_the_focused_pane :: proc(t: ^testing.T) {
	l: layout.Layout
	testing.expect_value(t, layout.init(&l, terminal(1)), nil)
	defer layout.destroy(&l)
	right, err := layout.split_direction(&l, l.focus, .Right, 0.5, terminal(2))
	testing.expect_value(t, err, nil)
	l.focus = right
	rects := make([dynamic]layout.Pane_Rect)
	defer delete(rects)
	layout.compute_focused(&l, {0, 30, 400, 200}, &rects)
	testing.expect_value(t, len(rects), 1)
	testing.expect_value(t, rects[0].node, right)
	testing.expect_value(t, rects[0].rect, layout.Rect{0, 30, 400, 200})
}

// A | B, with C added to B's place as a second tab, shown and focused.
@(private = "file")
view_with_place :: proc(t: ^testing.T, l: ^layout.Layout) -> (a, b, c: layout.Node_Id) {
	testing.expect_value(t, layout.init(l, terminal(1)), nil)
	a = l.root
	err: runtime.Allocator_Error
	b, err = layout.split(l, a, .Horizontal, 0.5, terminal(2))
	testing.expect_value(t, err, nil)
	c, err = layout.stack_insert(l, b, 1, terminal(3))
	testing.expect_value(t, err, nil)
	_ = layout.focus_set(l, c)
	return
}

// Sends `event` to `node`'s container and gives it the view the event leads to.
@(private = "file")
view_zoom :: proc(l: ^layout.Layout, node: layout.Node_Id, event: layout.Pane_View_Event) -> layout.Pane_View {
	to, _ := layout.pane_view_next(l, node, event)
	layout.pane_view_set(l, node, to)
	return to
}

// Zoom can show a pane's closest place apart from the pane, unless the pane is outside every place or the
// place is all the tiling shows.
@(test)
pane_view_zoom_place_is_the_closest_place_zoom_can_show :: proc(t: ^testing.T) {
	l: layout.Layout
	defer layout.destroy(&l)
	a, _, c := view_with_place(t, &l)
	place := layout.stack_root(&l, c)
	testing.expect_value(t, layout.zoom_place(&l, c), place)
	testing.expect_value(t, layout.zoom_place(&l, place), place)
	testing.expect_value(t, layout.zoom_place(&l, a), layout.INVALID_NODE)

	whole: layout.Layout
	defer layout.destroy(&whole)
	testing.expect_value(t, layout.init(&whole, terminal(1)), nil)
	tab, err := layout.stack_insert(&whole, whole.root, 1, terminal(2))
	testing.expect_value(t, err, nil)
	testing.expect_value(t, layout.zoom_place(&whole, tab), layout.INVALID_NODE)
}

// The place zoom and the pane zoom each leave on a second press, and the pane zoom goes straight there
// from the place zoom; the quick second press shows the pane alone and stays.
@(test)
pane_view_zoom_toggles_the_place_or_the_pane :: proc(t: ^testing.T) {
	l: layout.Layout
	defer layout.destroy(&l)
	a, _, c := view_with_place(t, &l)
	place := layout.stack_root(&l, c)
	testing.expect_value(t, view_zoom(&l, c, .Toggle_Zoom_Place), layout.Pane_View.Zoom)
	testing.expect_value(t, layout.zoomed_root(&l, .Place), place)
	testing.expect(t, layout.pane_view_place_zoomed(&l, place))
	testing.expect_value(t, view_zoom(&l, c, .Toggle_Zoom_Place), layout.Pane_View.Split)
	testing.expect(t, !layout.pane_view_place_zoomed(&l, place))

	testing.expect_value(t, view_zoom(&l, c, .Toggle_Zoom_Pane), layout.Pane_View.Zoom_Pane)
	testing.expect_value(t, view_zoom(&l, c, .Toggle_Zoom_Pane), layout.Pane_View.Split)
	testing.expect_value(t, view_zoom(&l, c, .Toggle_Zoom_Place), layout.Pane_View.Zoom)
	testing.expect_value(t, view_zoom(&l, c, .Toggle_Zoom_Pane), layout.Pane_View.Zoom_Pane)
	testing.expect_value(t, layout.zoomed_root(&l, .Pane), c)
	testing.expect(t, !layout.pane_view_place_zoomed(&l, place))

	testing.expect_value(t, view_zoom(&l, c, .Toggle_Zoom_Place), layout.Pane_View.Split)
	testing.expect_value(t, view_zoom(&l, c, .Show_Pane), layout.Pane_View.Zoom_Pane)
	testing.expect_value(t, view_zoom(&l, c, .Show_Pane), layout.Pane_View.Zoom_Pane)
	testing.expect_value(t, view_zoom(&l, c, .Toggle_Zoom_Pane), layout.Pane_View.Split)

	_ = layout.focus_set(&l, a)
	testing.expect_value(t, view_zoom(&l, a, .Toggle_Zoom_Place), layout.Pane_View.Zoom)
	testing.expect(t, layout.zoomed_root(&l, .Place) == a, "a lone pane's place is the pane")
	testing.expect_value(t, view_zoom(&l, a, .Toggle_Zoom_Place), layout.Pane_View.Split)
}

// The least content of a place names it whichever tab shows and however its tabs are ordered.
@(test)
pane_view_place_name_stays_while_its_tabs_change :: proc(t: ^testing.T) {
	l: layout.Layout
	defer layout.destroy(&l)
	_, b, c := view_with_place(t, &l)
	name, found := layout.place_name(&l, layout.stack_root(&l, c))
	testing.expect(t, found)
	testing.expect_value(t, name, terminal(2))
	testing.expect(t, layout.stack_show(&l, b))
	testing.expect(t, layout.stack_move(&l, b, 1))
	name, found = layout.place_name(&l, layout.stack_root(&l, c))
	testing.expect_value(t, name, terminal(2))
}

// A split inside the zoomed place keeps a Zoom of that place, which shows the new pane; a split of a pane
// zoomed alone, of a lone pane's zoom, or outside the place ends the view.
@(test)
pane_view_split_inside_a_zoomed_place_keeps_the_zoom :: proc(t: ^testing.T) {
	l: layout.Layout
	defer layout.destroy(&l)
	a, _, c := view_with_place(t, &l)
	place := layout.stack_root(&l, c)
	testing.expect_value(t, view_zoom(&l, c, .Toggle_Zoom_Place), layout.Pane_View.Zoom)
	l.panes_changed = false
	d, err := layout.split_direction(&l, c, .Down, 0.5, terminal(4))
	testing.expect_value(t, err, nil)
	testing.expect(t, l.panes_changed)
	testing.expect_value(t, l.panes_event, layout.Pane_View_Event.Place_Panes_Changed)
	testing.expect_value(t, layout.pane_view_at(&l, c), layout.Pane_View.Zoom)
	testing.expect_value(t, layout.stack_root(&l, d), place)

	// From the pane zoom the same split ends the view.
	_ = layout.focus_set(&l, d)
	testing.expect_value(t, view_zoom(&l, d, .Toggle_Zoom_Pane), layout.Pane_View.Zoom_Pane)
	_, err = layout.split_direction(&l, d, .Right, 0.5, terminal(5))
	testing.expect_value(t, err, nil)
	testing.expect_value(t, layout.pane_view_at(&l, d), layout.Pane_View.Split)

	// A split beside the place while it is zoomed ends the view.
	testing.expect_value(t, view_zoom(&l, d, .Toggle_Zoom_Place), layout.Pane_View.Zoom)
	_, err = layout.split_direction(&l, a, .Down, 0.5, terminal(6))
	testing.expect_value(t, err, nil)
	testing.expect_value(t, l.panes_event, layout.Pane_View_Event.Panes_Changed)
	testing.expect_value(t, layout.pane_view_at(&l, d), layout.Pane_View.Split)

	// A lone pane's zoom shows that pane alone, so a split of it ends the view.
	_ = layout.focus_set(&l, a)
	testing.expect_value(t, view_zoom(&l, a, .Toggle_Zoom_Place), layout.Pane_View.Zoom)
	_, err = layout.split_direction(&l, a, .Right, 0.5, terminal(7))
	testing.expect_value(t, err, nil)
	testing.expect_value(t, layout.pane_view_at(&l, a), layout.Pane_View.Split)
}

// A close inside the zoomed place keeps a Zoom of that place, as a split there does: a pane of a tab with
// others, or a whole tab of a place keeping its tabs or left with one pane. A close of a pane zoomed alone
// ends the view, as does a close that leaves the place one tab of several panes, which the Zoom could not
// show whole.
@(test)
pane_view_close_inside_a_zoomed_place_keeps_the_zoom :: proc(t: ^testing.T) {
	l: layout.Layout
	defer layout.destroy(&l)
	_, b, c := view_with_place(t, &l)
	place := layout.stack_root(&l, c)
	d, err := layout.split_direction(&l, c, .Down, 0.5, terminal(4))
	testing.expect_value(t, err, nil)
	_ = layout.focus_set(&l, d)
	testing.expect_value(t, view_zoom(&l, d, .Toggle_Zoom_Place), layout.Pane_View.Zoom)
	l.panes_changed = false
	testing.expect(t, layout.remove(&l, d))
	testing.expect_value(t, l.panes_event, layout.Pane_View_Event.Place_Panes_Changed)
	testing.expect_value(t, layout.pane_view_at(&l, c), layout.Pane_View.Zoom)
	testing.expect_value(t, l.focus, c)
	testing.expect_value(t, layout.zoomed_root(&l, .Place), place)

	// From the pane zoom the same close ends the view.
	e: layout.Node_Id
	e, err = layout.split_direction(&l, c, .Down, 0.5, terminal(5))
	testing.expect_value(t, err, nil)
	_ = layout.focus_set(&l, e)
	testing.expect_value(t, view_zoom(&l, e, .Toggle_Zoom_Pane), layout.Pane_View.Zoom_Pane)
	testing.expect(t, layout.remove(&l, e))
	testing.expect_value(t, layout.pane_view_at(&l, c), layout.Pane_View.Split)

	// A whole tab closes into the next one, keeping the zoom while the place keeps its tabs.
	testing.expect_value(t, view_zoom(&l, c, .Toggle_Zoom_Place), layout.Pane_View.Zoom)
	f: layout.Node_Id
	f, err = layout.stack_insert(&l, c, 2, terminal(6))
	testing.expect_value(t, err, nil)
	_ = layout.focus_set(&l, f)
	l.panes_changed = false
	testing.expect(t, layout.remove(&l, f))
	testing.expect(t, !l.panes_changed)
	testing.expect_value(t, layout.pane_view_at(&l, l.focus), layout.Pane_View.Zoom)
	testing.expect_value(t, layout.zoomed_root(&l, .Place), layout.stack_root(&l, c))
	testing.expect_value(t, layout.stack_count(&l, c), 2)

	// Under D-116, left with one tab of several panes, the 1-tab place stays and keeps the Zoom.
	_ = layout.focus_set(&l, c)
	g: layout.Node_Id
	g, err = layout.split_direction(&l, c, .Down, 0.5, terminal(7))
	testing.expect_value(t, err, nil)
	testing.expect_value(t, layout.pane_view_at(&l, g), layout.Pane_View.Zoom)
	testing.expect(t, layout.remove(&l, b))
	testing.expect(t, layout.has_place(&l, g))
	testing.expect_value(t, layout.stack_count(&l, g), 1)
	testing.expect_value(t, layout.pane_view_at(&l, g), layout.Pane_View.Zoom)

	// Left with one tab of one pane, the Zoom shows that pane, as a lone pane's zoom does.
	other: layout.Layout
	defer layout.destroy(&other)
	_, lone, shown := view_with_place(t, &other)
	testing.expect_value(t, view_zoom(&other, shown, .Toggle_Zoom_Place), layout.Pane_View.Zoom)
	testing.expect(t, layout.remove(&other, shown))
	testing.expect_value(t, other.focus, lone)
	testing.expect_value(t, layout.pane_view_at(&other, lone), layout.Pane_View.Zoom)
	testing.expect_value(t, layout.zoomed_root(&other, .Place), lone)
}

@(test)
pane_view_zoom_place_shows_the_place_with_its_strip_and_follows_its_tabs :: proc(t: ^testing.T) {
	AREA :: layout.Rect{0, 0, 404, 204}
	g := layout.Geometry{tiled = AREA, floating = AREA, gap = 4, stack = {strip = 24}}
	l: layout.Layout
	defer layout.destroy(&l)
	_, b, c := view_with_place(t, &l)
	d, err := layout.split_direction(&l, c, .Down, 0.5, terminal(4))
	testing.expect_value(t, err, nil)
	_ = layout.focus_set(&l, d)
	l.panes_changed = false
	place := layout.stack_root(&l, c)
	testing.expect_value(t, view_zoom(&l, d, .Toggle_Zoom_Place), layout.Pane_View.Zoom)

	rects := make([dynamic]layout.Pane_Rect, context.temp_allocator)
	stacks := make([dynamic]layout.Stack_Rect, context.temp_allocator)
	bars := make([dynamic]layout.Divider, context.temp_allocator)
	layout.place_shown(&l, g, .Place, &rects, &stacks)
	layout.dividers_shown(&l, g, .Place, &bars)
	if testing.expect_value(t, len(stacks), 1) {
		testing.expect_value(t, stacks[0].root, place)
		testing.expect_value(t, stacks[0].strip, layout.Rect{0, 0, 404, 24})
	}
	if testing.expect_value(t, len(rects), 2) {
		testing.expect_value(t, rects[0].node, c)
		testing.expect_value(t, rects[1].node, d)
		testing.expect_value(t, rects[0].rect.width, AREA.width)
	}
	testing.expect_value(t, len(bars), 1)

	// Showing the other tab keeps the view, which now shows that tab.
	testing.expect(t, layout.stack_show(&l, b))
	testing.expect_value(t, l.zoom, layout.Pane_Zoom.Place)
	testing.expect(t, !l.panes_changed)
	layout.place_shown(&l, g, .Place, &rects, &stacks)
	layout.dividers_shown(&l, g, .Place, &bars)
	if testing.expect_value(t, len(rects), 1) {testing.expect_value(t, rects[0].node, b)}
	testing.expect_value(t, len(stacks), 1)
	testing.expect_value(t, len(bars), 0)
}

@(test)
pane_view_zoom_place_in_a_float_shows_that_place_in_the_float :: proc(t: ^testing.T) {
	AREA :: layout.Rect{0, 0, 400, 200}
	g := layout.Geometry{tiled = AREA, floating = AREA, stack = {strip = 20}}
	l: layout.Layout
	defer layout.destroy(&l)
	testing.expect_value(t, layout.init(&l, terminal(1)), nil)
	f, float_error := layout.float_new(&l, terminal(2), {0, 0, 1, 1})
	testing.expect_value(t, float_error, nil)
	beside, split_error := layout.split_direction(&l, f, .Right, 0.5, terminal(3))
	testing.expect_value(t, split_error, nil)
	tab, tab_error := layout.stack_insert(&l, beside, 1, terminal(4))
	testing.expect_value(t, tab_error, nil)
	_ = layout.focus_set(&l, tab)
	testing.expect_value(t, layout.zoom_place(&l, tab), layout.stack_root(&l, tab))
	testing.expect_value(t, view_zoom(&l, tab, .Toggle_Zoom_Place), layout.Pane_View.Zoom)
	testing.expect(t, l.zoom == .None, "the tiling keeps its own view")

	rects := make([dynamic]layout.Pane_Rect, context.temp_allocator)
	stacks := make([dynamic]layout.Stack_Rect, context.temp_allocator)
	layout.place_shown(&l, g, .None, &rects, &stacks)
	floating := 0
	for pane in rects {
		if !pane.floating {continue}
		floating += 1
		testing.expect_value(t, pane.node, tab)
	}
	testing.expect_value(t, floating, 1)
	if testing.expect_value(t, len(stacks), 1) {
		testing.expect(t, stacks[0].floating)
		testing.expect_value(t, stacks[0].strip.width, AREA.width)
	}
	testing.expect_value(t, view_zoom(&l, tab, .Toggle_Zoom_Pane), layout.Pane_View.Zoom_Pane)
	testing.expect_value(t, view_zoom(&l, tab, .Toggle_Zoom_Pane), layout.Pane_View.Split)
}

// Nested places: Zoom shows the closest place, and a place zoomed from its strip stays anchored while focus
// moves inside it, until the place zoom leaves or the pane zoom shows the pane alone.
@(test)
pane_view_closest_and_anchored_outer_zoom :: proc(t: ^testing.T) {
	l: layout.Layout
	defer layout.destroy(&l)
	// A | Outer[ Tab1(B / Inner[ P, Q ]), Tab2(X) ]
	a, _, b := view_with_place(t, &l)
	outer := layout.stack_root(&l, b)
	p, err := layout.split_direction(&l, b, .Down, 0.5, terminal(4))
	testing.expect_value(t, err, nil)
	q, err2 := layout.stack_insert(&l, p, 1, terminal(5), nest = true)
	testing.expect_value(t, err2, nil)
	inner := layout.stack_root(&l, q)
	testing.expect(t, inner != outer)
	testing.expect_value(t, layout.zoom_place(&l, q), inner)
	testing.expect_value(t, layout.zoom_place(&l, b), outer)

	_ = layout.focus_set(&l, q)
	testing.expect_value(t, view_zoom(&l, q, .Toggle_Zoom_Place), layout.Pane_View.Zoom)
	testing.expect_value(t, layout.zoomed_root(&l, .Place), inner)
	testing.expect_value(t, view_zoom(&l, q, .Toggle_Zoom_Place), layout.Pane_View.Split)

	// Outer zoomed from its strip stays zoomed while focus moves into Q, inside Inner.
	testing.expect(t, layout.pane_view_zoom_place(&l, outer))
	testing.expect_value(t, layout.zoomed_root(&l, .Place), outer)
	testing.expect(t, layout.pane_view_place_zoomed(&l, outer))
	testing.expect(t, !layout.pane_view_place_zoomed(&l, inner))
	testing.expect_value(t, view_zoom(&l, q, .Toggle_Zoom_Place), layout.Pane_View.Split)
	testing.expect(t, layout.pane_view_zoom_place(&l, outer))
	testing.expect_value(t, view_zoom(&l, q, .Toggle_Zoom_Pane), layout.Pane_View.Zoom_Pane)
	testing.expect_value(t, layout.zoomed_root(&l, .Pane), q)
	testing.expect_value(t, view_zoom(&l, q, .Toggle_Zoom_Pane), layout.Pane_View.Split)

	// Moving focus outside Outer re-anchors.
	testing.expect(t, layout.pane_view_zoom_place(&l, outer))
	_ = layout.focus_set(&l, a)
	testing.expect_value(t, layout.zoomed_root(&l, .Place), a)
}
