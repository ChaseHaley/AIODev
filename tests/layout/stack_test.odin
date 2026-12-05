package layout_test

import "base:runtime"
import "core:testing"
import "aio:layout"

@(private = "file")
AREA :: layout.Rect{0, 0, 404, 204}

@(private = "file")
STRIP :: 24

@(private = "file")
FRAME :: layout.Stack_Frame{strip = STRIP}

@(private = "file")
placed :: proc(l: ^layout.Layout) -> [dynamic]layout.Pane_Rect {
	rects := make([dynamic]layout.Pane_Rect, context.temp_allocator)
	layout.compute(l, AREA, 4, &rects, FRAME)
	return rects
}

@(private = "file")
stacks_of :: proc(l: ^layout.Layout) -> [dynamic]layout.Stack_Rect {
	rects := make([dynamic]layout.Pane_Rect, context.temp_allocator)
	stacks := make([dynamic]layout.Stack_Rect, context.temp_allocator)
	layout.compute(l, AREA, 4, &rects, FRAME, &stacks)
	return stacks
}

// What each tab of the place holding `node` focuses, in tab order.
@(private = "file")
tabs :: proc(l: ^layout.Layout, node: layout.Node_Id) -> [dynamic]layout.Content {
	nodes: [16]layout.Node_Id
	count := layout.stack_tabs(l, node, nodes[:])
	out := make([dynamic]layout.Content, context.temp_allocator)
	for tab in nodes[:count] {
		content, _ := layout.pane_content(l, layout.tab_pane(l, tab))
		append(&out, content)
	}
	return out
}

// A tree of A | B with C added to B's place as a second tab.
@(private = "file")
tree_with_stack :: proc(t: ^testing.T, l: ^layout.Layout) -> (a, b, c: layout.Node_Id) {
	testing.expect_value(t, layout.init(l, terminal(1)), nil)
	a = l.root
	err: runtime.Allocator_Error
	b, err = layout.split(l, a, .Horizontal, 0.5, terminal(2))
	testing.expect_value(t, err, nil)
	c, err = layout.stack_insert(l, b, 1, terminal(3))
	testing.expect_value(t, err, nil)
	return
}

// tree_with_stack with D split below C, so C's tab holds C over D.
@(private = "file")
tree_with_split_tab :: proc(t: ^testing.T, l: ^layout.Layout) -> (a, b, c, d: layout.Node_Id) {
	a, b, c = tree_with_stack(t, l)
	err: runtime.Allocator_Error
	d, err = layout.split_direction(l, c, .Down, 0.5, terminal(4))
	testing.expect_value(t, err, nil)
	return
}

@(test)
a_stack_shows_its_newest_tab_below_its_strip :: proc(t: ^testing.T) {
	l: layout.Layout
	defer layout.destroy(&l)
	_, b, c := tree_with_stack(t, &l)
	rects := placed(&l)
	testing.expect_value(t, len(rects), 2)
	testing.expect_value(t, rects[1].content, terminal(3))
	testing.expect_value(t, rects[1].rect, layout.Rect{204, STRIP, 200, 204 - STRIP})
	stacks := stacks_of(&l)
	testing.expect_value(t, len(stacks), 1)
	testing.expect_value(t, stacks[0].root, layout.stack_root(&l, b))
	testing.expect_value(t, stacks[0].strip, layout.Rect{204, 0, 200, STRIP})
	testing.expect_value(t, stacks[0].plate, layout.Rect{204, STRIP, 200, 204 - STRIP})
	// A plate inset keeps the tab's panes inside the plate's edges.
	inset := make([dynamic]layout.Pane_Rect, context.temp_allocator)
	layout.compute(&l, AREA, 4, &inset, {strip = STRIP, inset = 4})
	testing.expect_value(t, inset[1].rect, layout.Rect{208, STRIP + 4, 192, 204 - STRIP - 8})
	testing.expect(t, layout.pane_hidden(&l, b))
	testing.expect(t, !layout.pane_hidden(&l, c))
	testing.expect_value(t, layout.stack_shown_tab(&l, b), c)
	order := tabs(&l, b)
	testing.expect_value(t, len(order), 2)
	testing.expect_value(t, order[0], terminal(2))
	testing.expect_value(t, order[1], terminal(3))
	dividers := make([dynamic]layout.Divider, context.temp_allocator)
	layout.dividers(&l, AREA, 4, &dividers, FRAME)
	testing.expect_value(t, len(dividers), 1)
	g := layout.Geometry{tiled = AREA, gap = 4, stack = FRAME}
	hidden_rect, found := layout.pane_rect(&l, g, b)
	testing.expect(t, found)
	testing.expect_value(t, hidden_rect, layout.Rect{204, STRIP, 200, 204 - STRIP})
}

@(test)
closing_the_shown_tab_shows_its_right_neighbour :: proc(t: ^testing.T) {
	l: layout.Layout
	defer layout.destroy(&l)
	_, b, c := tree_with_stack(t, &l)
	d, err := layout.stack_insert(&l, b, 1, terminal(4))
	testing.expect_value(t, err, nil)
	// Tabs read 2, 4, 3 with 4 shown and focused.
	_ = layout.focus_set(&l, d)
	testing.expect(t, layout.remove(&l, d))
	testing.expect_value(t, layout.stack_shown_tab(&l, b), c)
	testing.expect_value(t, l.focus, c)
	// The last tab closing shows the one before it.
	testing.expect(t, layout.remove(&l, c))
	testing.expect_value(t, layout.stack_shown_tab(&l, b), b)
	testing.expect_value(t, l.focus, b)
	testing.expect_value(t, layout.stack_count(&l, b), 1)
	testing.expect_value(t, len(placed(&l)), 2)
	testing.expect_value(t, len(stacks_of(&l)), 0)
}

@(test)
closing_a_hidden_tab_leaves_the_shown_one :: proc(t: ^testing.T) {
	l: layout.Layout
	defer layout.destroy(&l)
	a, b, c := tree_with_stack(t, &l)
	l.focus = a
	testing.expect(t, layout.remove(&l, b))
	testing.expect_value(t, layout.stack_shown_tab(&l, c), c)
	testing.expect_value(t, l.focus, a)
	testing.expect(t, !layout.pane_hidden(&l, c))
}

@(test)
focusing_a_hidden_pane_brings_its_tab_to_the_front :: proc(t: ^testing.T) {
	l: layout.Layout
	defer layout.destroy(&l)
	_, b, c := tree_with_stack(t, &l)
	_ = layout.focus_set(&l, b)
	testing.expect_value(t, l.focus, b)
	testing.expect(t, layout.pane_hidden(&l, c))
	testing.expect_value(t, placed(&l)[1].content, terminal(2))
}

@(test)
a_split_inside_a_tab_stays_in_that_tab_and_hides_with_it :: proc(t: ^testing.T) {
	l: layout.Layout
	defer layout.destroy(&l)
	_, b, c, d := tree_with_split_tab(t, &l)
	testing.expect_value(t, layout.stack_count(&l, d), 2)
	testing.expect_value(t, layout.stack_tab(&l, d), layout.stack_tab(&l, c))
	rects := placed(&l)
	testing.expect_value(t, len(rects), 3)
	testing.expect_value(t, rects[1].rect, layout.Rect{204, STRIP, 200, 88})
	testing.expect_value(t, rects[2].rect, layout.Rect{204, STRIP + 92, 200, 88})
	// Switching tabs swaps the whole arrangement and remembers the pane focused in it.
	_ = layout.focus_set(&l, d)
	testing.expect(t, layout.stack_show(&l, b))
	testing.expect(t, layout.pane_hidden(&l, c))
	testing.expect(t, layout.pane_hidden(&l, d))
	testing.expect_value(t, l.focus, b)
	rects = placed(&l)
	testing.expect_value(t, len(rects), 2)
	testing.expect_value(t, rects[1].content, terminal(2))
	dividers := make([dynamic]layout.Divider, context.temp_allocator)
	layout.dividers(&l, AREA, 4, &dividers, FRAME)
	testing.expect_value(t, len(dividers), 1)
	testing.expect(t, layout.stack_show(&l, c))
	testing.expect_value(t, l.focus, d)
	g := layout.Geometry{tiled = AREA, gap = 4, stack = FRAME}
	_ = layout.stack_show(&l, b)
	hidden_rect, _ := layout.pane_rect(&l, g, d)
	testing.expect_value(t, hidden_rect, layout.Rect{204, STRIP + 92, 200, 88})
}

@(test)
closing_a_pane_of_a_hidden_tab_keeps_the_rest_hidden :: proc(t: ^testing.T) {
	l: layout.Layout
	defer layout.destroy(&l)
	_, b, c, d := tree_with_split_tab(t, &l)
	_ = layout.stack_show(&l, b)
	testing.expect(t, layout.remove(&l, d))
	testing.expect(t, layout.pane_hidden(&l, c))
	testing.expect_value(t, layout.stack_count(&l, b), 2)
	rects := placed(&l)
	testing.expect_value(t, len(rects), 2)
	testing.expect_value(t, rects[1].content, terminal(2))
}

@(test)
a_split_beside_a_tab_in_its_own_window_stays_in_that_window :: proc(t: ^testing.T) {
	l: layout.Layout
	defer layout.destroy(&l)
	_, b, c := tree_with_stack(t, &l)
	slot := layout.stack_root(&l, b)
	testing.expect(t, layout.set_linked(&l, slot, true))
	below, err := layout.split_direction(&l, c, .Down, 0.5, terminal(4))
	testing.expect_value(t, err, nil)
	testing.expect(t, layout.link_root(&l, below) != layout.INVALID_NODE)
	testing.expect_value(t, layout.link_root(&l, below), layout.link_root(&l, c))
}

@(test)
joining_moves_a_pane_into_a_place_as_a_tab :: proc(t: ^testing.T) {
	l: layout.Layout
	defer layout.destroy(&l)
	a, b, _ := tree_with_stack(t, &l)
	joined, ok := layout.stack_join(&l, a, b, 1)
	testing.expect(t, ok)
	order := tabs(&l, joined)
	testing.expect_value(t, len(order), 3)
	testing.expect_value(t, order[1], terminal(1))
	testing.expect_value(t, layout.stack_shown_tab(&l, joined), joined)
	rects := placed(&l)
	testing.expect_value(t, len(rects), 1)
	testing.expect_value(t, rects[0].rect, layout.Rect{0, STRIP, 404, 204 - STRIP})
	testing.expect_value(t, rects[0].content, terminal(1))
}

@(test)
the_last_shown_pane_cannot_join_a_float :: proc(t: ^testing.T) {
	l: layout.Layout
	testing.expect_value(t, layout.init(&l, terminal(1)), nil)
	defer layout.destroy(&l)
	tiled := l.root
	floating, err := layout.float_new(&l, terminal(2), {0.2, 0.2, 0.5, 0.5})
	testing.expect_value(t, err, nil)
	_, ok := layout.stack_join(&l, tiled, floating, 0)
	testing.expect(t, !ok)
	testing.expect_value(t, layout.stack_count(&l, floating), 1)
}

@(test)
moving_a_tab_along_its_place_keeps_it_shown :: proc(t: ^testing.T) {
	l: layout.Layout
	defer layout.destroy(&l)
	_, b, c := tree_with_stack(t, &l)
	testing.expect(t, layout.stack_move(&l, c, -1))
	order := tabs(&l, c)
	testing.expect_value(t, order[0], terminal(3))
	testing.expect_value(t, order[1], terminal(2))
	testing.expect_value(t, layout.stack_shown_tab(&l, c), c)
	testing.expect(t, !layout.stack_move(&l, c, -1))
	testing.expect_value(t, layout.stack_index(&l, b), 1)
}

@(test)
a_tab_of_several_panes_moves_whole :: proc(t: ^testing.T) {
	l: layout.Layout
	defer layout.destroy(&l)
	_, b, c, d := tree_with_split_tab(t, &l)
	tab := layout.stack_tab(&l, c)
	testing.expect(t, layout.tab_move(&l, tab, b, 0))
	testing.expect_value(t, layout.stack_tab(&l, d), tab)
	order := tabs(&l, b)
	testing.expect_value(t, order[0], terminal(3))
	testing.expect_value(t, order[1], terminal(2))
	testing.expect_value(t, len(placed(&l)), 3)
}

@(test)
a_whole_place_joins_another_with_all_its_tabs :: proc(t: ^testing.T) {
	l: layout.Layout
	defer layout.destroy(&l)
	a, _, c := tree_with_stack(t, &l)
	e, err := layout.stack_insert(&l, a, 1, terminal(5))
	testing.expect_value(t, err, nil)
	testing.expect_value(t, l.focus, e)
	testing.expect(t, layout.tab_move(&l, layout.stack_root(&l, a), c, 2))
	order := tabs(&l, c)
	testing.expect_value(t, len(order), 4)
	testing.expect_value(t, order[2], terminal(1))
	testing.expect_value(t, order[3], terminal(5))
	testing.expect_value(t, l.focus, e)
	rects := placed(&l)
	testing.expect_value(t, len(rects), 1)
	testing.expect_value(t, rects[0].content, terminal(5))
	testing.expect_value(t, len(stacks_of(&l)), 1)
}

@(test)
a_tab_moves_out_beside_a_pane_and_a_place_stays_out_of_tabs :: proc(t: ^testing.T) {
	l: layout.Layout
	defer layout.destroy(&l)
	a, b, c, _ := tree_with_split_tab(t, &l)
	testing.expect(t, layout.subtree_move(&l, layout.stack_tab(&l, c), a, .Left))
	testing.expect_value(t, layout.stack_count(&l, c), 1)
	testing.expect_value(t, layout.stack_count(&l, b), 1)
	testing.expect(t, !layout.pane_hidden(&l, b))
	testing.expect(t, !layout.pane_hidden(&l, c))
	testing.expect_value(t, len(placed(&l)), 4)
	// Under D-116, a place can move beside a pane inside another tab, nesting cleanly.
	e, err := layout.stack_insert(&l, a, 1, terminal(5))
	testing.expect_value(t, err, nil)
	_, err = layout.stack_insert(&l, b, 1, terminal(6))
	testing.expect_value(t, err, nil)
	nested := layout.stack_root(&l, b)
	testing.expect(t, layout.subtree_move(&l, nested, e, .Right))
	testing.expect_value(t, layout.parent_place(&l, nested), layout.stack_root(&l, e))
}

@(test)
a_pane_leaving_its_place_goes_beside_the_whole_place :: proc(t: ^testing.T) {
	l: layout.Layout
	defer layout.destroy(&l)
	_, b, c := tree_with_stack(t, &l)
	l.focus = c
	left, ok := layout.stack_leave(&l, c, .Up)
	testing.expect(t, ok)
	testing.expect_value(t, l.focus, left)
	testing.expect_value(t, layout.stack_count(&l, b), 1)
	testing.expect(t, !layout.pane_hidden(&l, b))
	rects := placed(&l)
	testing.expect_value(t, len(rects), 3)
	testing.expect_value(t, rects[1].content, terminal(3))
	testing.expect_value(t, rects[1].rect, layout.Rect{204, 0, 200, 100})
}

@(test)
keyboard_moves_take_a_whole_tab_out_and_move_within_a_shared_tab :: proc(t: ^testing.T) {
	l: layout.Layout
	defer layout.destroy(&l)
	_, _, c := tree_with_stack(t, &l)
	step, is_region := layout.step_plan(&l, c, .Right).(layout.Step_Region)
	testing.expect(t, is_region)
	testing.expect_value(t, step.region, layout.stack_root(&l, c))
	testing.expect(t, !layout.spans_edge(&l, c, .Right))
	d, err := layout.split_direction(&l, c, .Down, 0.5, terminal(4))
	testing.expect_value(t, err, nil)
	neighbour, is_neighbour := layout.step_plan(&l, d, .Up).(layout.Step_Neighbour)
	testing.expect(t, is_neighbour)
	testing.expect(t, neighbour.passes)
}

@(test)
panes_in_a_place_of_tabs_float_and_link_only_after_leaving :: proc(t: ^testing.T) {
	l: layout.Layout
	defer layout.destroy(&l)
	_, _, c, d := tree_with_split_tab(t, &l)
	testing.expect(t, !layout.set_floating(&l, c, true, {0.1, 0.1, 0.5, 0.5}))
	testing.expect(t, !layout.set_linked(&l, c, true))
	testing.expect(t, !layout.set_linked(&l, d, true))
}

@(test)
swapping_a_whole_tab_pane_trades_the_whole_place :: proc(t: ^testing.T) {
	l: layout.Layout
	defer layout.destroy(&l)
	a, b, c := tree_with_stack(t, &l)
	testing.expect(t, layout.swap(&l, a, c))
	rects := placed(&l)
	testing.expect_value(t, rects[0].content, terminal(3))
	testing.expect_value(t, rects[0].rect, layout.Rect{0, STRIP, 200, 204 - STRIP})
	testing.expect_value(t, rects[1].content, terminal(1))
	testing.expect_value(t, layout.stack_count(&l, b), 2)
	testing.expect(t, !layout.swap(&l, b, c))
}

@(test)
a_stack_in_a_float_shows_one_tab_below_its_strip :: proc(t: ^testing.T) {
	l: layout.Layout
	testing.expect_value(t, layout.init(&l, terminal(1)), nil)
	defer layout.destroy(&l)
	floating, err := layout.float_new(&l, terminal(2), {0, 0, 0.5, 1})
	testing.expect_value(t, err, nil)
	added, insert_error := layout.stack_insert(&l, floating, 0, terminal(3))
	testing.expect_value(t, insert_error, nil)
	testing.expect(t, layout.is_floating(&l, added))
	testing.expect(t, layout.is_floating(&l, floating))
	rects := make([dynamic]layout.Pane_Rect, context.temp_allocator)
	stacks := make([dynamic]layout.Stack_Rect, context.temp_allocator)
	layout.floats_place(&l, AREA, 4, 0, &rects, FRAME, &stacks)
	testing.expect_value(t, len(rects), 1)
	testing.expect_value(t, rects[0].content, terminal(3))
	testing.expect_value(t, len(stacks), 1)
	testing.expect(t, stacks[0].floating)
	testing.expect_value(t, rects[0].rect.y, stacks[0].strip.y + STRIP)
	dividers := make([dynamic]layout.Divider, context.temp_allocator)
	layout.floats_dividers(&l, AREA, 4, 0, &dividers, FRAME)
	testing.expect_value(t, len(dividers), 0)
}

@(test)
a_pane_from_another_tree_joins_a_place :: proc(t: ^testing.T) {
	source, destination: layout.Layout
	defer layout.destroy(&source)
	defer layout.destroy(&destination)
	testing.expect_value(t, layout.init(&source, terminal(1)), nil)
	moving, err := layout.split(&source, source.root, .Horizontal, 0.5, terminal(2))
	testing.expect_value(t, err, nil)
	testing.expect_value(t, layout.init(&destination, terminal(3)), nil)
	joined, ok := layout.transfer_to_stack(&source, &destination, moving, destination.root, 0)
	testing.expect(t, ok)
	testing.expect_value(t, destination.focus, joined)
	order := tabs(&destination, joined)
	testing.expect_value(t, order[0], terminal(2))
	testing.expect_value(t, order[1], terminal(3))
	testing.expect_value(t, layout.pane_count(&source), 1)
}

@(test)
a_tab_from_another_tree_keeps_its_panes_together :: proc(t: ^testing.T) {
	source, destination: layout.Layout
	defer layout.destroy(&source)
	defer layout.destroy(&destination)
	_, b, c, _ := tree_with_split_tab(t, &source)
	testing.expect_value(t, layout.init(&destination, terminal(9)), nil)
	tab := layout.stack_tab(&source, c)
	copied, ok := layout.transfer_subtree(&source, &destination, tab, destination.root, .Right, 1, true)
	testing.expect(t, ok)
	testing.expect_value(t, layout.pane_count(&source), 2)
	testing.expect_value(t, layout.stack_count(&source, b), 1)
	testing.expect(t, !layout.pane_hidden(&source, b))
	transferred_content, transferred_ok := layout.focused_content(&destination)
	testing.expect(t, transferred_ok)
	testing.expect_value(t, transferred_content, terminal(3))
	testing.expect_value(t, layout.stack_tab(&destination, destination.focus), copied)
	testing.expect_value(t, layout.stack_count(&destination, copied), 2)
	rects := placed(&destination)
	testing.expect_value(t, len(rects), 2)
	testing.expect_value(t, rects[0].rect, layout.Rect{0, STRIP, 404, 88})
	testing.expect_value(t, rects[1].content, terminal(4))
}

@(test)
a_tab_taken_into_a_tree_of_its_own_keeps_its_split :: proc(t: ^testing.T) {
	source: layout.Layout
	defer layout.destroy(&source)
	_, b, c, d := tree_with_split_tab(t, &source)
	_ = layout.focus_set(&source, d)
	separated, ok := layout.separate_subtree(&source, layout.stack_tab(&source, c))
	defer layout.destroy(&separated)
	testing.expect(t, ok)
	testing.expect_value(t, layout.pane_count(&source), 2)
	testing.expect_value(t, layout.stack_count(&source, b), 1)
	source_focus, source_ok := layout.focused_content(&source)
	testing.expect(t, source_ok)
	testing.expect_value(t, source_focus, terminal(1))
	separated_focus, separated_ok := layout.focused_content(&separated)
	testing.expect(t, separated_ok)
	testing.expect_value(t, separated_focus, terminal(4))
	rects := placed(&separated)
	testing.expect_value(t, len(rects), 2)
	testing.expect_value(t, rects[0].rect, layout.Rect{0, 0, 404, 100})
	// The whole tree leaves too, emptying it as removing its last pane does.
	whole, alone := layout.separate_subtree(&separated, separated.root)
	defer layout.destroy(&whole)
	testing.expect(t, alone)
	testing.expect_value(t, separated.root, layout.INVALID_NODE)
	testing.expect_value(t, layout.pane_count(&whole), 2)
}

// A place that is the whole tree, A and a shown tab of B over C: that tab leaves for a tree of its own or
// another tree's pane, and the place shows A in its stead. Only the tab's own panes were shown, which once
// refused both moves.
@(test)
the_shown_tab_of_a_place_filling_its_tree_can_leave :: proc(t: ^testing.T) {
	for separate in ([?]bool{true, false}) {
		source, destination: layout.Layout
		testing.expect_value(t, layout.init(&source, terminal(1)), nil)
		b, err := layout.stack_insert(&source, source.root, 1, terminal(2))
		testing.expect_value(t, err, nil)
		_, err = layout.split_direction(&source, b, .Down, 0.5, terminal(3))
		testing.expect_value(t, err, nil)
		tab := layout.stack_tab(&source, b)
		testing.expect_value(t, layout.shown_pane_count(&source), 2)
		ok: bool
		if separate {
			destination, ok = layout.separate_subtree(&source, tab)
		} else {
			testing.expect_value(t, layout.init(&destination, terminal(9)), nil)
			_, ok = layout.transfer_subtree(&source, &destination, tab, destination.root, .Right, 0, false)
		}
		testing.expect(t, ok)
		testing.expect_value(t, layout.pane_count(&source), 1)
		testing.expect_value(t, layout.shown_pane_count(&source), 1)
		source_focus, source_ok := layout.focused_content(&source)
		testing.expect(t, source_ok)
		testing.expect_value(t, source_focus, terminal(1))
		testing.expect_value(t, layout.pane_count(&destination), separate ? 2 : 3)
		layout.destroy(&source)
		layout.destroy(&destination)
	}
}

@(test)
saved_stacks_keep_their_order_and_shown_tab :: proc(t: ^testing.T) {
	l: layout.Layout
	defer layout.destroy(&l)
	a, b, _, _ := tree_with_split_tab(t, &l)
	_ = layout.focus_set(&l, a)
	_ = layout.stack_show(&l, b)
	flat := make([dynamic]layout.Flat_Node, context.temp_allocator)
	focus, ok := layout.flatten(&l, &flat)
	testing.expect(t, ok)
	restored: layout.Layout
	defer layout.destroy(&restored)
	testing.expect(t, layout.unflatten(&restored, flat[:], focus, {.Terminal}))
	rects := placed(&restored)
	testing.expect_value(t, len(rects), 2)
	testing.expect_value(t, rects[1].content, terminal(2))
	c := layout.find_content(&restored, terminal(3))
	d := layout.find_content(&restored, terminal(4))
	testing.expect(t, layout.pane_hidden(&restored, c))
	testing.expect(t, layout.pane_hidden(&restored, d))
	order := tabs(&restored, c)
	testing.expect_value(t, order[0], terminal(2))
	testing.expect_value(t, order[1], terminal(3))
	testing.expect(t, layout.stack_show(&restored, d))
	testing.expect_value(t, len(placed(&restored)), 3)
}

@(test)
restoring_repairs_stacks_and_refuses_stacks_inside_tabs :: proc(t: ^testing.T) {
	// A stack of two panes both marked shown: the first keeps showing.
	two_shown := []layout.Flat_Node {
		{split = true, stacked = true, first = 1, second = 2, ratio = 0.5},
		{content = terminal(1)},
		{content = terminal(2)},
	}
	l: layout.Layout
	testing.expect(t, layout.unflatten(&l, two_shown, 1, {.Terminal}))
	testing.expect(t, !layout.pane_hidden(&l, 1))
	testing.expect(t, layout.pane_hidden(&l, 2))
	layout.destroy(&l)
	// Focus saved on a hidden pane brings its tab to the front.
	focused_hidden := []layout.Flat_Node {
		{split = true, stacked = true, first = 1, second = 2, ratio = 0.5},
		{content = terminal(1)},
		{split = true, axis = .Vertical, first = 3, second = 4, ratio = 0.5, hidden = true},
		{content = terminal(2)},
		{content = terminal(3)},
	}
	testing.expect(t, layout.unflatten(&l, focused_hidden, 4, {.Terminal}))
	testing.expect_value(t, l.focus, layout.Node_Id(4))
	testing.expect(t, layout.pane_hidden(&l, 1))
	testing.expect(t, !layout.pane_hidden(&l, 3))
	layout.destroy(&l)
	stack_inside_tab := []layout.Flat_Node {
		{split = true, stacked = true, first = 1, second = 2, ratio = 0.5},
		{content = terminal(1)},
		{split = true, first = 3, second = 4, ratio = 0.5},
		{content = terminal(2)},
		{split = true, stacked = true, first = 5, second = 6, ratio = 0.5},
		{content = terminal(3)},
		{content = terminal(4)},
	}
	testing.expect(t, layout.unflatten(&l, stack_inside_tab, 5, {.Terminal}))
	defer layout.destroy(&l)
	testing.expect_value(t, len(stacks_of(&l)), 2)
	testing.expect_value(t, stacks_of(&l)[0].depth, 1)
	testing.expect_value(t, stacks_of(&l)[1].depth, 2)
	testing.expect(t, layout.pane_hidden(&l, 1))
	testing.expect(t, !layout.pane_hidden(&l, 5))
	testing.expect(t, layout.pane_hidden(&l, 6))
}

// A pane goes beside a whole place: out of a tab holding a split, from beside the place, and as a whole tab
// of the place, which leaves the place with its other tab; the place keeps its other tabs.
@(test)
a_pane_moves_beside_a_whole_place :: proc(t: ^testing.T) {
	{
		l: layout.Layout
		defer layout.destroy(&l)
		_, b, c, d := tree_with_split_tab(t, &l)
		l.focus = d
		moved, ok := layout.move_pane_beside(&l, d, layout.stack_root(&l, b), .Right)
		if !testing.expect(t, ok) {return}
		testing.expect_value(t, l.focus, moved)
		testing.expect_value(t, layout.stack_count(&l, moved), 1)
		testing.expect_value(t, layout.stack_count(&l, b), 2)
		testing.expect_value(t, layout.stack_root(&l, c), layout.stack_root(&l, b))
		rects := placed(&l)
		testing.expect_value(t, len(rects), 3)
		testing.expect_value(t, rects[len(rects) - 1].content, terminal(4))
	}
	{
		l: layout.Layout
		defer layout.destroy(&l)
		a, b, _ := tree_with_stack(t, &l)
		moved, ok := layout.move_pane_beside(&l, a, layout.stack_root(&l, b), .Down)
		if !testing.expect(t, ok) {return}
		testing.expect_value(t, layout.stack_count(&l, moved), 1)
		testing.expect_value(t, layout.stack_count(&l, b), 2)
	}
	{
		l: layout.Layout
		defer layout.destroy(&l)
		_, b, c := tree_with_stack(t, &l)
		moved, ok := layout.move_pane_beside(&l, c, layout.stack_root(&l, c), .Right)
		if !testing.expect(t, ok) {return}
		testing.expect_value(t, layout.stack_count(&l, moved), 1)
		testing.expect_value(t, layout.stack_count(&l, b), 1)
		testing.expect(t, !layout.pane_hidden(&l, b))
		testing.expect_value(t, len(placed(&l)), 3)
	}
}

@(test)
one_tab_places_wrap_splits_keep_on_multi_pane_close_and_ungroup :: proc(t: ^testing.T) {
	l: layout.Layout
	defer layout.destroy(&l)
	testing.expect_value(t, layout.init(&l, terminal(1)), nil)
	a := l.root
	b, err := layout.split(&l, a, .Horizontal, 0.5, terminal(2))
	testing.expect_value(t, err, nil)
	c, err2 := layout.split(&l, b, .Vertical, 0.5, terminal(3))
	testing.expect_value(t, err2, nil)
	// Wrap the split holding b/c into a 1-tab place.
	split_node := layout.find_group(&l, {terminal(2), terminal(3)})
	group, wrap_err := layout.place_wrap(&l, split_node)
	testing.expect_value(t, wrap_err, nil)
	testing.expect(t, layout.has_place(&l, b))
	testing.expect(t, layout.has_place(&l, c))
	testing.expect_value(t, layout.stack_count(&l, group), 1)
	testing.expect_value(t, len(stacks_of(&l)), 1)
	testing.expect_value(t, stacks_of(&l)[0].root, group)
	testing.expect_value(t, stacks_of(&l)[0].depth, 1)
	// Round-trips cleanly through flatten/unflatten.
	flat := make([dynamic]layout.Flat_Node, context.temp_allocator)
	focus, flat_ok := layout.flatten(&l, &flat)
	testing.expect(t, flat_ok)
	restored: layout.Layout
	defer layout.destroy(&restored)
	testing.expect(t, layout.unflatten(&restored, flat[:], focus, {.Terminal}))
	testing.expect_value(t, len(stacks_of(&restored)), 1)
	testing.expect_value(t, layout.stack_count(&restored, layout.find_content(&restored, terminal(2))), 1)
	// Ungrouping removes the strip and keeps all panes.
	testing.expect(t, layout.place_ungroup(&l, group))
	testing.expect(t, !layout.has_place(&l, b))
	testing.expect_value(t, len(stacks_of(&l)), 0)
	testing.expect_value(t, len(placed(&l)), 3)
}

@(test)
nested_places_stay_nested_on_sibling_close_and_promote_up :: proc(t: ^testing.T) {
	l: layout.Layout
	defer layout.destroy(&l)
	// A | Outer[ Tab1(B / Inner[ P | Q ]), Tab2(X) ]
	_, x, b, p := tree_with_split_tab(t, &l)
	outer := layout.stack_root(&l, b)
	q, err := layout.stack_insert(&l, p, 1, terminal(5), nest = true)
	testing.expect_value(t, err, nil)
	inner := layout.stack_root(&l, p)
	testing.expect(t, inner != outer)
	testing.expect_value(t, layout.parent_place(&l, inner), outer)
	testing.expect_value(t, layout.outermost_place(&l, q), outer)
	stacks := stacks_of(&l)
	testing.expect_value(t, len(stacks), 2)
	testing.expect_value(t, stacks[0].root, outer)
	testing.expect_value(t, stacks[0].depth, 1)
	testing.expect_value(t, stacks[1].root, inner)
	testing.expect_value(t, stacks[1].depth, 2)
	// Switching Outer to Tab2 hides both inner tabs; focusing deeply hidden P reveals both Outer and Inner.
	testing.expect(t, layout.stack_show(&l, x))
	testing.expect(t, layout.pane_hidden(&l, p))
	testing.expect(t, layout.pane_hidden(&l, q))
	_ = layout.focus_set(&l, p)
	testing.expect(t, !layout.pane_hidden(&l, p))
	testing.expect(t, layout.pane_hidden(&l, q))
	testing.expect(t, layout.pane_hidden(&l, x))
	// Closing B leaves Inner directly inside OuterTab 1 (stay nested!).
	testing.expect(t, layout.remove(&l, b))
	testing.expect_value(t, layout.parent_place(&l, inner), outer)
	testing.expect_value(t, len(stacks_of(&l)), 2)
	// Promoting Inner moves its tabs up into Outer cleanly.
	testing.expect(t, layout.place_promote(&l, inner))
	testing.expect_value(t, len(stacks_of(&l)), 1)
	testing.expect_value(t, layout.stack_count(&l, outer), 3)
	testing.expect(t, !layout.pane_hidden(&l, p))
	testing.expect(t, layout.pane_hidden(&l, q))
	testing.expect(t, layout.pane_hidden(&l, x))
}

// Closing a pane ungroups every 1-tab place it leaves holding one lone pane, innermost first (WORK-712).
@(test)
closing_to_one_pane_ungroups_its_places :: proc(t: ^testing.T) {
	l: layout.Layout
	defer layout.destroy(&l)
	testing.expect_value(t, layout.init(&l, terminal(1)), nil)
	b, err := layout.split(&l, l.root, .Horizontal, 0.5, terminal(2))
	testing.expect_value(t, err, nil)
	c, c_err := layout.split_direction(&l, b, .Down, 0.5, terminal(3))
	testing.expect_value(t, c_err, nil)
	outer, outer_err := layout.place_wrap(&l, layout.find_group(&l, {terminal(2), terminal(3)}))
	testing.expect_value(t, outer_err, nil)
	d, d_err := layout.split(&l, c, .Horizontal, 0.5, terminal(4))
	testing.expect_value(t, d_err, nil)
	inner, inner_err := layout.place_wrap(&l, layout.find_group(&l, {terminal(3), terminal(4)}))
	testing.expect_value(t, inner_err, nil)
	// A | Outer[ B / Inner[ C | D ] ]: closing B leaves Inner, still two panes, nested in Outer.
	testing.expect(t, layout.close(&l, b))
	testing.expect_value(t, layout.parent_place(&l, inner), outer)
	testing.expect_value(t, len(stacks_of(&l)), 2)
	// Closing D leaves C alone in both, so both ungroup.
	testing.expect(t, layout.close(&l, d))
	testing.expect_value(t, len(stacks_of(&l)), 0)
	testing.expect(t, !layout.has_place(&l, layout.find_content(&l, terminal(3))))
	testing.expect_value(t, len(placed(&l)), 2)
}

// A group the user made from a lone pane stays when closes leave that pane alone again, in a split or as the
// last of its tabs, and keeps that through a save and restore (WORK-712).
@(test)
a_lone_pane_group_never_ungroups_by_itself :: proc(t: ^testing.T) {
	l: layout.Layout
	defer layout.destroy(&l)
	testing.expect_value(t, layout.init(&l, terminal(1)), nil)
	b, err := layout.split(&l, l.root, .Horizontal, 0.5, terminal(2))
	testing.expect_value(t, err, nil)
	group, group_err := layout.place_wrap(&l, b, kept = true)
	testing.expect_value(t, group_err, nil)
	c, c_err := layout.split_direction(&l, b, .Down, 0.5, terminal(3))
	testing.expect_value(t, c_err, nil)
	testing.expect_value(t, layout.stack_root(&l, c), group)
	testing.expect(t, layout.close(&l, c))
	testing.expect_value(t, layout.stack_root(&l, b), group)
	d, d_err := layout.stack_insert(&l, b, 1, terminal(4))
	testing.expect_value(t, d_err, nil)
	testing.expect_value(t, layout.stack_count(&l, group), 2)
	testing.expect(t, layout.close(&l, d))
	testing.expect_value(t, layout.stack_root(&l, b), group)
	testing.expect_value(t, len(stacks_of(&l)), 1)

	flat := make([dynamic]layout.Flat_Node, context.temp_allocator)
	focus, flat_ok := layout.flatten(&l, &flat)
	testing.expect(t, flat_ok)
	restored: layout.Layout
	defer layout.destroy(&restored)
	testing.expect(t, layout.unflatten(&restored, flat[:], focus, {.Terminal}))
	lone := layout.find_content(&restored, terminal(2))
	e, e_err := layout.split_direction(&restored, lone, .Down, 0.5, terminal(5))
	testing.expect_value(t, e_err, nil)
	testing.expect(t, layout.close(&restored, e))
	testing.expect(t, layout.has_place(&restored, lone))
}
