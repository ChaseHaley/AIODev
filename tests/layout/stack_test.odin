package layout_test

import "base:runtime"
import "core:testing"
import "aio:layout"

@(private = "file")
AREA :: layout.Rect{0, 0, 404, 204}

@(private = "file")
placed :: proc(l: ^layout.Layout) -> [dynamic]layout.Pane_Rect {
	rects := make([dynamic]layout.Pane_Rect, context.temp_allocator)
	layout.compute(l, AREA, 4, &rects)
	return rects
}

@(private = "file")
content_of :: proc(l: ^layout.Layout, node: layout.Node_Id) -> layout.Content {
	return l.nodes[node].(layout.Pane).content
}

// The contents of the stack holding `node`, in tab order.
@(private = "file")
tabs :: proc(l: ^layout.Layout, node: layout.Node_Id) -> [dynamic]layout.Content {
	nodes: [16]layout.Node_Id
	count := layout.stack_panes(l, node, nodes[:])
	out := make([dynamic]layout.Content, context.temp_allocator)
	for n in nodes[:count] {append(&out, content_of(l, n))}
	return out
}

// A tree of A | B with C added to B's stack.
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

@(test)
a_stack_shows_its_newest_pane_in_one_place :: proc(t: ^testing.T) {
	l: layout.Layout
	defer layout.destroy(&l)
	_, b, c := tree_with_stack(t, &l)
	rects := placed(&l)
	testing.expect_value(t, len(rects), 2)
	testing.expect_value(t, rects[1].content, terminal(3))
	testing.expect_value(t, rects[1].rect, layout.Rect{204, 0, 200, 204})
	testing.expect(t, layout.pane_hidden(&l, b))
	testing.expect(t, !layout.pane_hidden(&l, c))
	testing.expect_value(t, layout.stack_shown(&l, b), c)
	order := tabs(&l, b)
	testing.expect_value(t, len(order), 2)
	testing.expect_value(t, order[0], terminal(2))
	testing.expect_value(t, order[1], terminal(3))
	dividers := make([dynamic]layout.Divider, context.temp_allocator)
	layout.dividers(&l, AREA, 4, &dividers)
	testing.expect_value(t, len(dividers), 1)
	g := layout.Geometry{tiled = AREA, gap = 4}
	hidden_rect, found := layout.pane_rect(&l, g, b)
	testing.expect(t, found)
	testing.expect_value(t, hidden_rect, layout.Rect{204, 0, 200, 204})
}

@(test)
closing_the_shown_pane_shows_its_right_neighbour :: proc(t: ^testing.T) {
	l: layout.Layout
	defer layout.destroy(&l)
	_, b, c := tree_with_stack(t, &l)
	d, err := layout.stack_insert(&l, b, 1, terminal(4))
	testing.expect_value(t, err, nil)
	// Tabs read 2, 4, 3 with 4 shown and focused.
	_ = layout.focus_set(&l, d)
	testing.expect(t, layout.remove(&l, d))
	testing.expect_value(t, layout.stack_shown(&l, b), c)
	testing.expect_value(t, l.focus, c)
	// The last tab closing shows the one before it.
	testing.expect(t, layout.remove(&l, c))
	testing.expect_value(t, layout.stack_shown(&l, b), b)
	testing.expect_value(t, l.focus, b)
	testing.expect_value(t, layout.stack_count(&l, b), 1)
	testing.expect_value(t, len(placed(&l)), 2)
}

@(test)
closing_a_hidden_pane_leaves_the_shown_one :: proc(t: ^testing.T) {
	l: layout.Layout
	defer layout.destroy(&l)
	a, b, c := tree_with_stack(t, &l)
	l.focus = a
	testing.expect(t, layout.remove(&l, b))
	testing.expect_value(t, layout.stack_shown(&l, c), c)
	testing.expect_value(t, l.focus, a)
	testing.expect(t, !layout.pane_hidden(&l, c))
}

@(test)
focusing_a_hidden_pane_brings_it_to_the_front :: proc(t: ^testing.T) {
	l: layout.Layout
	defer layout.destroy(&l)
	_, b, c := tree_with_stack(t, &l)
	_ = layout.focus_set(&l, b)
	testing.expect_value(t, l.focus, b)
	testing.expect(t, layout.pane_hidden(&l, c))
	testing.expect_value(t, placed(&l)[1].content, terminal(2))
}

@(test)
a_split_beside_a_stacked_pane_goes_beside_the_whole_stack :: proc(t: ^testing.T) {
	l: layout.Layout
	defer layout.destroy(&l)
	_, b, c := tree_with_stack(t, &l)
	below, err := layout.split_direction(&l, c, .Down, 0.5, terminal(4))
	testing.expect_value(t, err, nil)
	testing.expect_value(t, layout.stack_count(&l, c), 2)
	testing.expect_value(t, layout.stack_count(&l, below), 1)
	rects := placed(&l)
	testing.expect_value(t, len(rects), 3)
	testing.expect_value(t, rects[1].content, terminal(3))
	testing.expect_value(t, rects[1].rect, layout.Rect{204, 0, 200, 100})
	testing.expect_value(t, rects[2].rect, layout.Rect{204, 104, 200, 100})
	testing.expect(t, layout.pane_hidden(&l, b))
}

@(test)
a_split_beside_a_stack_in_its_own_window_stays_in_that_window :: proc(t: ^testing.T) {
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
joining_moves_a_pane_into_a_stack_at_its_place :: proc(t: ^testing.T) {
	l: layout.Layout
	defer layout.destroy(&l)
	a, b, _ := tree_with_stack(t, &l)
	joined, ok := layout.stack_join(&l, a, b, 1)
	testing.expect(t, ok)
	order := tabs(&l, joined)
	testing.expect_value(t, len(order), 3)
	testing.expect_value(t, order[1], terminal(1))
	testing.expect_value(t, layout.stack_shown(&l, joined), joined)
	rects := placed(&l)
	testing.expect_value(t, len(rects), 1)
	testing.expect_value(t, rects[0].rect, AREA)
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
moving_a_pane_along_its_stack_keeps_it_shown :: proc(t: ^testing.T) {
	l: layout.Layout
	defer layout.destroy(&l)
	_, b, c := tree_with_stack(t, &l)
	moved, ok := layout.stack_move(&l, c, -1)
	testing.expect(t, ok)
	order := tabs(&l, moved)
	testing.expect_value(t, order[0], terminal(3))
	testing.expect_value(t, order[1], terminal(2))
	testing.expect_value(t, layout.stack_shown(&l, moved), moved)
	_, past := layout.stack_move(&l, moved, -1)
	testing.expect(t, !past)
	testing.expect_value(t, layout.stack_index(&l, b), 1)
}

@(test)
a_pane_leaving_its_stack_goes_beside_it :: proc(t: ^testing.T) {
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
keyboard_moves_take_a_pane_out_of_its_stack_first :: proc(t: ^testing.T) {
	l: layout.Layout
	defer layout.destroy(&l)
	_, b, c := tree_with_stack(t, &l)
	step, is_beside := layout.step_plan(&l, c, .Right).(layout.Step_Beside)
	testing.expect(t, is_beside)
	testing.expect_value(t, step.target, b)
	testing.expect(t, !layout.spans_edge(&l, c, .Right))
}

@(test)
stacked_panes_float_and_link_only_after_leaving :: proc(t: ^testing.T) {
	l: layout.Layout
	defer layout.destroy(&l)
	_, _, c := tree_with_stack(t, &l)
	testing.expect(t, !layout.set_floating(&l, c, true, {0.1, 0.1, 0.5, 0.5}))
	testing.expect(t, !layout.set_linked(&l, c, true))
}

@(test)
swapping_a_stacked_pane_trades_the_whole_stack :: proc(t: ^testing.T) {
	l: layout.Layout
	defer layout.destroy(&l)
	a, b, c := tree_with_stack(t, &l)
	testing.expect(t, layout.swap(&l, a, c))
	rects := placed(&l)
	testing.expect_value(t, rects[0].content, terminal(3))
	testing.expect_value(t, rects[1].content, terminal(1))
	testing.expect_value(t, layout.stack_count(&l, b), 2)
	testing.expect(t, !layout.swap(&l, b, c))
}

@(test)
a_stack_in_a_float_shows_one_pane_without_dividers :: proc(t: ^testing.T) {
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
	layout.floats_place(&l, AREA, 4, 0, &rects)
	testing.expect_value(t, len(rects), 1)
	testing.expect_value(t, rects[0].content, terminal(3))
	dividers := make([dynamic]layout.Divider, context.temp_allocator)
	layout.floats_dividers(&l, AREA, 4, 0, &dividers)
	testing.expect_value(t, len(dividers), 0)
}

@(test)
a_pane_from_another_tree_joins_a_stack :: proc(t: ^testing.T) {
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
saved_stacks_keep_their_order_and_shown_pane :: proc(t: ^testing.T) {
	l: layout.Layout
	defer layout.destroy(&l)
	a, b, _ := tree_with_stack(t, &l)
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
	other := layout.find_content(&restored, terminal(3))
	testing.expect(t, layout.pane_hidden(&restored, other))
	order := tabs(&restored, other)
	testing.expect_value(t, order[0], terminal(2))
	testing.expect_value(t, order[1], terminal(3))
}

@(test)
restoring_repairs_stacks_and_refuses_splits_inside_them :: proc(t: ^testing.T) {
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
	// Focus saved on a hidden pane brings it to the front.
	focused_hidden := []layout.Flat_Node {
		{split = true, stacked = true, first = 1, second = 2, ratio = 0.5},
		{content = terminal(1)},
		{content = terminal(2), hidden = true},
	}
	testing.expect(t, layout.unflatten(&l, focused_hidden, 2, {.Terminal}))
	testing.expect_value(t, l.focus, layout.Node_Id(2))
	testing.expect(t, layout.pane_hidden(&l, 1))
	layout.destroy(&l)
	split_inside := []layout.Flat_Node {
		{split = true, stacked = true, first = 1, second = 2, ratio = 0.5},
		{content = terminal(1)},
		{split = true, first = 3, second = 4, ratio = 0.5},
		{content = terminal(2)},
		{content = terminal(3)},
	}
	testing.expect(t, !layout.unflatten(&l, split_inside, 1, {.Terminal}))
}
