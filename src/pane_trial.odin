package main

import "aio:layout"
import "base:runtime"

Pane_Trial_Error :: enum {
	None,
	Allocation,
	Invalid,
	Minimum,
}

// The content geometry trials measure in place of a pane that does not exist yet. It is used only for
// measurement and names no session: session ids are allocated upward from 1 and never reach it, so
// it never matches a real pane's content or looks up a session's header.
PANE_MEASUREMENT_CONTENT :: layout.Content{.Terminal, max(u32)}

// Geometry is copied out; all detached storage belongs to the evaluation's scratch allocator.
Pane_Trial_Result :: struct {
	rect:  layout.Rect,
	error: Pane_Trial_Error,
}

@(private, require_results)
pane_trial_evaluate :: proc(
	app: ^App,
	w: ^Window,
	original, trial: ^layout.Layout,
	added: layout.Node_Id,
	notify_failure: bool,
) -> Pane_Trial_Result {
	allocator := trial.nodes.allocator
	rects, rect_error := make([dynamic]layout.Pane_Rect, 0, len(trial.nodes), allocator)
	if rect_error != nil {return {error = .Allocation}}
	defer delete(rects)
	before, before_error := make([dynamic]layout.Pane_Rect, 0, len(original.nodes), allocator)
	if before_error != nil {return {error = .Allocation}}
	defer delete(before)
	// Fit is judged by the split view panes return to once any view ends.
	g := window_geometry(app, w, .None)
	layout.place_shown(trial, g, .None, &rects)
	layout.place_shown(original, g, .None, &before)
	if !pane_minimum_allows(app, w, rects[:], before[:], notify_failure) {return {error = .Minimum}}
	outline, found := pane_trial_outline(trial, added, rects[:])
	if !found {return {error = .Invalid}}
	// The outline is where the window shows the pane in the view the change leaves: a Zoom of the place it
	// lands in stays, so the pane takes its share of that place, not of the split view.
	view := layout.pane_view_pending(trial)
	if shows := layout.pane_view_shows(view); shows != .None {
		if fill, _ := layout.pane_view_parts(view); fill != .None {g = window_geometry(app, w, fill)}
		layout.place_shown(trial, g, shows, &rects)
		if shown, in_view := pane_trial_outline(trial, added, rects[:]); in_view {outline = shown}
	}
	return {rect = outline}
}

// Where the panes under `added` show among `rects`: a carried tab or place shows where all its shown panes
// land together.
@(private = "file")
pane_trial_outline :: proc(
	trial: ^layout.Layout,
	added: layout.Node_Id,
	rects: []layout.Pane_Rect,
) -> (
	outline: layout.Rect,
	found: bool,
) {
	for pane in rects {
		if !layout.place_holds(trial, added, pane.node) {continue}
		outline = found ? pane_trial_union(outline, pane.rect) : pane.rect
		found = true
	}
	return
}

@(private = "file")
pane_trial_union :: proc(a, b: layout.Rect) -> layout.Rect {
	x, y := min(a.x, b.x), min(a.y, b.y)
	return {x, y, max(a.x + a.width, b.x + b.width) - x, max(a.y + a.height, b.y + b.height) - y}
}

// Splits a copy of `tree` at `node` in w's content area, or with `edge` along an edge of the whole tiling,
// as dock_pane would take a pane there. A nil tree means w's own tree at its focus; any other tree belongs
// to a tab of w's workspace.
@(require_results)
pane_trial_split :: proc(
	app: ^App,
	w: ^Window,
	direction: layout.Direction,
	ratio: f32,
	allocator := context.temp_allocator,
	tree: ^layout.Layout = nil,
	node := layout.INVALID_NODE,
	notify_failure := true,
	edge := false,
) -> Pane_Trial_Result {
	original, target := tree, node
	if original == nil {
		original = window_tree(w)
		target = original.focus
	}
	if _, ok := layout.pane_content(original, target); !ok && !edge {return {error = .Invalid}}
	trial, copy_error := layout.clone(original, allocator)
	if copy_error != nil {return {error = .Allocation}}
	defer layout.destroy(&trial)
	added: layout.Node_Id
	err: runtime.Allocator_Error
	if edge {
		added, err = layout.dock_content(&trial, direction, PANE_MEASUREMENT_CONTENT)
	} else {
		added, err = layout.split_direction(&trial, target, direction, ratio, PANE_MEASUREMENT_CONTENT)
	}
	if err != nil {return {error = .Allocation}}
	return pane_trial_evaluate(app, w, original, &trial, added, notify_failure)
}

// Measures `op` on copies of its trees as w would show the result: the destination tab's tree, or for a
// linked window the copy of the slot the pane joins.
@(require_results)
pane_trial_operation :: proc(
	app: ^App,
	w: ^Window,
	op: Pane_Operation,
	allocator := context.temp_allocator,
) -> Pane_Trial_Result {
	content, is_pane := layout.pane_content(&op.source.tree, op.node)
	if !is_pane {return {error = .Invalid}}
	trial, copy_error := layout.clone(&op.destination.tree, allocator)
	if copy_error != nil {return {error = .Allocation}}
	defer layout.destroy(&trial)
	added := layout.INVALID_NODE
	moved := false
	if op.source != op.destination {
		detached, source_error := layout.clone(&op.source.tree, allocator)
		if source_error != nil {return {error = .Allocation}}
		defer layout.destroy(&detached)
		added, moved = pane_operation_apply(op, &detached, &trial)
	} else {
		added, moved = pane_operation_apply(op, &trial, &trial)
	}
	if !moved {return {error = .Invalid}}
	if op.slot == layout.INVALID_NODE {
		// The receiving tab shows the moved pane focused (pane_move_finish), which picks the place a Zoom shows.
		if op.source != op.destination {
			if focused := layout.find_content(&trial, content); focused != layout.INVALID_NODE {
				trial.focus = focused
			}
		}
		return pane_trial_evaluate(app, w, &op.destination.tree, &trial, added, false)
	}
	before := layout.Layout{nodes = make([dynamic]layout.Node, allocator)}
	defer layout.destroy(&before)
	after := layout.Layout{nodes = make([dynamic]layout.Node, allocator)}
	defer layout.destroy(&after)
	if layout.link_view_load(&before, &op.destination.tree, op.slot) != nil {return {error = .Allocation}}
	if layout.link_view_load(&after, &trial, layout.link_root(&trial, added)) != nil {
		return {error = .Allocation}
	}
	return pane_trial_evaluate(app, w, &before, &after, layout.find_content(&after, content), false)
}
