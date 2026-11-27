package main

import "cosmos:input"
import "aio:layout"
import "cosmos:host"

// Moving a pane is one operation in two steps: pane_drop_operation resolves where it goes to the trees
// that own the panes, which pane_trial_operation measures on copies and pane_operation_move then carries
// out, so the outline a drag shows is the move its drop makes. Membership changes only in tabs' own trees:
// a pane in a linked window resolves to its slot in its tab, and a linked destination to the slot it shows.
// Only moves within the tree a window shows, a linked window's copy included, stay in that tree as
// arrangement changes (pane_rearrange). pane_move_finish completes every move that crosses trees. See
// src/pane_links.odin.

// A pane operation resolved to the trees that own the panes: `source` holds the pane at `node` and
// `destination` receives it, the same tab for a move within one tree. A linked destination names the `slot`
// the pane joins, with `target` resolved into its tab's tree; otherwise `slot` is INVALID. A Join or
// Reorder puts the pane at `index` of its new place's tab order; `whole` moves every pane of its place.
Pane_Operation :: struct {
	place:               Pane_Place,
	source, destination: ^Tab,
	node, target, slot:  layout.Node_Id,
	direction:           layout.Direction,
	index:               int,
	whole:               bool,
}

// Carries out `op` on `source` and `destination`, the operation's own trees or copies of them, returning the
// node that then holds the pane. A new tab is not a tree operation and never resolves to one, and a linked
// slot takes no pane into a place's tabs.
@(require_results)
pane_operation_apply :: proc(
	op: Pane_Operation,
	source, destination: ^layout.Layout,
) -> (
	layout.Node_Id,
	bool,
) {
	if op.whole {return pane_place_apply(op, source, destination)}
	edge := op.place == .Edge
	within := op.source == op.destination
	linked := op.slot != layout.INVALID_NODE
	switch {
	case op.place == .New_Tab:
		return layout.INVALID_NODE, false
	case op.place == .Swap:
		return op.target, layout.swap(destination, op.node, op.target)
	case op.place == .Region:
		if !within || linked {return layout.INVALID_NODE, false}
		return layout.dock_pane(source, op.node, op.direction, op.target)
	case op.place == .Join || op.place == .Reorder:
		if linked {return layout.INVALID_NODE, false}
		if within {return layout.stack_join(source, op.node, op.target, op.index)}
		return layout.transfer_to_stack(source, destination, op.node, op.target, op.index)
	case linked && within:
		return layout.slot_take_pane(source, op.node, op.slot, op.target, op.direction, edge)
	case linked:
		return layout.transfer_pane_to_slot(source, destination, op.node, op.slot, op.target, op.direction, edge)
	case within && edge:
		return layout.dock_pane(source, op.node, op.direction)
	case within:
		return layout.move_pane(source, op.node, op.target, op.direction)
	}
	return layout.transfer_pane(source, destination, op.node, op.target, op.direction, edge)
}

// The most panes a place moves together; a larger place moves a pane at a time.
@(private = "file")
PANE_PLACE_MOVE_MAX :: 64

// Carries out a whole place's `op` on copies of the trees, which replace them once every pane has moved, so a
// move that fails part way changes nothing. A whole place never swaps, reorders or enters a linked slot.
@(private = "file", require_results)
pane_place_apply :: proc(op: Pane_Operation, source, destination: ^layout.Layout) -> (layout.Node_Id, bool) {
	if op.place == .Swap || op.place == .Region || op.place == .New_Tab || op.place == .Reorder ||
	   op.slot != layout.INVALID_NODE {return layout.INVALID_NODE, false}
	within := source == destination
	source_copy, err := layout.clone(source, source.nodes.allocator)
	if err != nil {return layout.INVALID_NODE, false}
	destination_copy: layout.Layout
	into := &source_copy
	if !within {
		destination_copy, err = layout.clone(destination, destination.nodes.allocator)
		if err != nil {
			layout.destroy(&source_copy)
			return layout.INVALID_NODE, false
		}
		into = &destination_copy
	}
	shown, moved := pane_place_move(op, &source_copy, into)
	if !moved {
		layout.destroy(&source_copy)
		if !within {layout.destroy(&destination_copy)}
		return layout.INVALID_NODE, false
	}
	layout.destroy(source)
	source^ = source_copy
	if !within {
		layout.destroy(destination)
		destination^ = destination_copy
	}
	return shown, true
}

// Moves the place holding `op.node`: the pane it shows goes as `op` takes a pane, or each pane joins the
// target's place in turn, and the others follow it into its new place in their order; it shows there.
@(private = "file", require_results)
pane_place_move :: proc(op: Pane_Operation, source, destination: ^layout.Layout) -> (layout.Node_Id, bool) {
	nodes: [PANE_PLACE_MOVE_MAX]layout.Node_Id
	contents: [PANE_PLACE_MOVE_MAX]layout.Content
	count := layout.stack_panes(source, op.node, nodes[:])
	if count == 0 || count > len(nodes) {return layout.INVALID_NODE, false}
	for i in 0 ..< count {contents[i], _ = layout.pane_content(source, nodes[i])}
	shown, _ := layout.pane_content(source, op.node)
	anchor := shown
	if op.place == .Join {
		anchor, _ = layout.pane_content(destination, op.target)
	} else {
		single := op
		single.whole = false
		if _, moved := pane_operation_apply(single, source, destination); !moved {return layout.INVALID_NODE, false}
	}
	within := source == destination
	for content, i in contents[:count] {
		if op.place != .Join && content == shown {continue}
		node := layout.find_content(source, content)
		target := layout.find_content(destination, anchor)
		index := op.place == .Join ? op.index + i : i
		joined: bool
		if within {
			_, joined = layout.stack_join(source, node, target, index)
		} else {
			_, joined = layout.transfer_to_stack(source, destination, node, target, index)
		}
		if !joined {return layout.INVALID_NODE, false}
	}
	placed := layout.find_content(destination, shown)
	_ = layout.stack_show(destination, placed)
	return placed, true
}

// Whether a drop from `source_window` into `w` reaches across a linked window, so the panes involved are
// found in their tabs' trees rather than in the trees the windows show.
@(private)
pane_drop_crosses_link :: proc(source_window, w: ^Window) -> bool {
	return w != source_window && (window_linked(source_window) || window_linked(w))
}

// Why the move a drop plans is refused, in the terms its release reports: a move across a linked window keeps
// the pane in its tab, a move to another tab keeps both tabs, and a move within one tree changes nothing.
@(require_results)
pane_drop_refusal :: proc(source_window: ^Window, source: ^Tab, w: ^Window, drop: Pane_Drop) -> Drop_Fit {
	if pane_drop_crosses_link(source_window, w) {return .Refused_Source_Kept}
	if drop.tab != source {return .Refused_Tabs_Kept}
	return .Refused
}

// Resolves dropping the pane at `node` of `source`, the tab `source_window` shows, on `drop` in `w`. Fails
// for a drop the move would refuse, so the trial and the release refuse the same drops.
@(require_results)
pane_drop_operation :: proc(
	app: ^App,
	source_window: ^Window,
	source: ^Tab,
	node: layout.Node_Id,
	w: ^Window,
	drop: Pane_Drop,
	whole := false,
) -> (
	Pane_Operation,
	bool,
) {
	if drop.place == .New_Tab || source == nil {return {}, false}
	content, is_pane := layout.pane_content(&source.tree, node)
	if !is_pane {return {}, false}
	op := Pane_Operation {
		place     = drop.place,
		node      = node,
		target    = drop.target,
		slot      = layout.INVALID_NODE,
		direction = drop.direction,
		index     = drop.index,
		whole     = whole,
	}
	if !pane_drop_crosses_link(source_window, w) {
		if drop.tab == source || drop.place == .Swap {
			if drop.tab != source || int(drop.target) >= len(source.tree.nodes) {return {}, false}
			op.source, op.destination = source, source
			return op, true
		}
		return pane_transfer_operation(app, w, source, drop.tab, op)
	}
	// A place's tabs and a whole place stay out of linked windows: their slots hold single panes.
	if drop.place == .Swap || drop.place == .Region || drop.place == .Join || drop.place == .Reorder || whole {
		return {}, false
	}
	home, source_linked, allowed := pane_source_leaves(app, source, node)
	if !allowed {return {}, false}
	destination_linked := window_linked(w)
	destination := drop.tab
	if destination_linked {
		destination_home, located := pane_link_locate(app, w)
		if !located {return {}, false}
		destination, op.slot = destination_home.tab, destination_home.slot
		if !layout.slot_valid(&destination.tree, op.slot) {return {}, false}
		if op.target != layout.INVALID_NODE {
			target_content, target_is_pane := layout.pane_content(&drop.tab.tree, op.target)
			if !target_is_pane {return {}, false}
			op.target = layout.find_content(&destination.tree, target_content)
			if op.target == layout.INVALID_NODE && drop.place != .Edge {return {}, false}
		}
	}
	if destination == nil {return {}, false}
	destination_workspace := pane_source_workspace(app, destination)
	if destination_workspace == nil {return {}, false}
	// An unlinked destination window shows the tab it receives, so the tab must be one of its own.
	if !destination_linked && destination_workspace != w.workspace {return {}, false}
	if !pane_content_can_join(content, destination_workspace, home.tab) {return {}, false}
	if destination == home.tab {
		if destination_linked {
			// Two windows of one slot show the same panes; moving between them is no move at all.
			if source_linked && home.slot == op.slot {return {}, false}
		} else if !source_linked {
			return {}, false
		}
	}
	op.source, op.destination, op.node = home.tab, destination, home.node
	return op, true
}

// Resolves moving the pane at op.node of `source` into `destination`, another tab of w's workspace.
@(private, require_results)
pane_transfer_operation :: proc(
	app: ^App,
	w: ^Window,
	source, destination: ^Tab,
	op: Pane_Operation,
) -> (
	Pane_Operation,
	bool,
) {
	if source == nil || destination == nil || source == destination {return {}, false}
	if pane_source_workspace(app, source) == nil || tab_index_by_id(w.workspace, destination.id) < 0 {
		return {}, false
	}
	if int(op.target) >= len(destination.tree.nodes) {return {}, false}
	content, valid := layout.pane_content(&source.tree, op.node)
	if !valid || !pane_content_can_join(content, w.workspace, source) {return {}, false}
	resolved := op
	resolved.source, resolved.destination = source, destination
	return resolved, true
}

// Carries out a pane drop from `source_window` on `drop` in `w`, as pane_drop_operation resolves it once
// linked windows have settled: settling can rebuild a tree, so the pane and its target are found again by
// what they show. `whole` moves every pane of the grabbed pane's place, which stays out of linked windows.
@(require_results)
pane_drop_commit :: proc(
	app: ^App,
	source_window: ^Window,
	grab: Pane_Grab,
	w: ^Window,
	drop: Pane_Drop,
	whole := false,
) -> bool {
	content, is_pane := layout.pane_content(&grab.source.tree, grab.node)
	if !is_pane {return false}
	if drop.place == .New_Tab {
		if !window_linked(source_window) {return pane_to_tab(app, w, grab.source, grab.node, whole)}
		if whole {return false}
		if window_linked(w) || !pane_link_reconcile(app, source_window) {return false}
		home, linked := pane_link_home(app, content)
		return linked && pane_to_tab(app, w, home.tab, home.node)
	}
	if !pane_drop_crosses_link(source_window, w) {
		op, resolved := pane_drop_operation(app, source_window, grab.source, grab.node, w, drop, whole)
		if !resolved {return false}
		if op.source == op.destination {return pane_rearrange(app, w, op)}
		return pane_operation_move(app, w, op)
	}
	target, targeted := layout.pane_content(&drop.tab.tree, drop.target)
	if window_linked(source_window) && !pane_link_reconcile(app, source_window) {return false}
	if window_linked(w) && !pane_link_reconcile(app, w) {return false}
	settled := drop
	if targeted {settled.target = layout.find_content(&drop.tab.tree, target)}
	node := layout.find_content(&grab.source.tree, content)
	op, resolved := pane_drop_operation(app, source_window, grab.source, node, w, settled, whole)
	return resolved && pane_operation_move(app, w, op)
}

// Rearranges panes within the tree w shows, a linked window's copy included, which pane_links_sync stores in
// its slot. The selection, a divider drag and the wheel referred to the panes as they were, so they end.
pane_rearrange :: proc(app: ^App, w: ^Window, op: Pane_Operation) -> bool {
	tree := window_tree(w)
	if _, changed := pane_operation_apply(op, tree, tree); !changed {return false}
	selection_cancel(w)
	divider_cancel(w)
	w.wheel_remainder = 0
	// Rearranged and swapped panes travel from where they were to their new places.
	pane_motion_arm(w, .Move)
	window_relayout(app, w)
	window_update_title(app, w)
	host.blink_reset(&w.cursor_blink, host.clock_now(&app.clock))
	return true
}

// Moves a pane across trees, or from or into a linked slot of its tab's tree, and completes the move in w,
// the window that receives it.
@(require_results)
pane_operation_move :: proc(app: ^App, w: ^Window, op: Pane_Operation) -> bool {
	move := pane_move_begin(app, w, op.source, op.node)
	if _, moved := pane_operation_apply(op, &op.source.tree, &op.destination.tree); !moved {
		pane_move_enter(app, move)
		return false
	}
	pane_move_finish(app, move, op.destination)
	return true
}

// A pane leaving `source` for a tab window `destination` receives: what the move takes focus from and what
// its completion settles. Only the receiving window and the one showing the source tab can be showing either
// tab; a linked window showing the pane shows a copy, which the completion reloads.
@(private)
Pane_Move :: struct {
	source:      ^Tab,
	workspace:   ^Workspace,
	content:     layout.Content,
	destination: input.Window_Id,
	// The window showing the source tab when that is another window, or 0.
	owner:       input.Window_Id,
	// The linked window the pane leaves, or 0.
	linked:      input.Window_Id,
}

// Takes focus from the windows the move changes, before either tree does. A window still being prepared has
// no focus to take.
@(private)
pane_move_begin :: proc(app: ^App, w: ^Window, source: ^Tab, node: layout.Node_Id) -> Pane_Move {
	content, _ := layout.pane_content(&source.tree, node)
	move := Pane_Move {
		source      = source,
		workspace   = pane_source_workspace(app, source),
		content     = content,
		destination = w.id,
	}
	if layout.link_root(&source.tree, node) != layout.INVALID_NODE {
		if linked := pane_link_window_of(app, content); linked != nil {move.linked = linked.id}
	}
	if w.phase != .Preparing {focus_leave(app, w)}
	owner := window_for_workspace(app, move.workspace)
	if owner != nil && owner != w && owner.phase != .Preparing && selected_tab(owner.workspace) == source {
		move.owner = owner.id
		focus_leave(app, owner)
	}
	return move
}

// Gives focus back to every window the move left that is still open, after a failure or once the
// destination is settled. A window that has entered its new pane already hears nothing again.
@(private)
pane_move_enter :: proc(app: ^App, move: Pane_Move) {
	for id in ([2]input.Window_Id{move.destination, move.owner}) {
		if window := window_find(app, id); window != nil && window.phase != .Preparing {focus_enter(app, window)}
	}
}

// Completes a move into `destination`: the receiving window shows the pane focused, in the tab it now has
// or in its linked slot; the source tab's title and Settings page follow what it still holds, a tab the pane
// left empty closes and a linked window it left shows its slot again; the layout is saved, and the
// workspace it left retires once nothing is left in it.
@(private)
pane_move_finish :: proc(app: ^App, move: Pane_Move, destination: ^Tab, activate := false) {
	w := window_find(app, move.destination)
	emptied := move.source.tree.root == layout.INVALID_NODE
	if !emptied {tab_update_title(app, move.source)}
	// The moved content may have been Settings, so each side's page follows what it now shows.
	workspace_mutation_finish(app, move.workspace, {.Structure})
	destination_workspace := pane_source_workspace(app, destination)
	if window_linked(w) {
		pane_link_joined(app, w, move.content, focus = true)
	} else {
		if index := tab_index_by_id(destination_workspace, destination.id); index >= 0 {
			workspace_tab_choose(destination_workspace, index)
		}
		if node := layout.find_content(&destination.tree, move.content); node != layout.INVALID_NODE {
			destination.tree.focus = node
		}
		if w.workspace == destination_workspace {
			window_relayout(app, w)
			focus_enter(app, w)
		} else if !workspace_select(app, w, destination_workspace) {
			notify(app, .Error, "Content moved, but the destination could not be displayed.")
			window_relayout(app, w)
			focus_enter(app, w)
		}
	}
	if linked := window_find(app, move.linked); linked != nil {
		pane_link_refresh_source(app, linked, move.content)
	}
	// A tab the pane left empty closes, which settles its window; otherwise the window showing it re-enters.
	if emptied {
		for tab, index in move.workspace.tabs {
			if tab == move.source {workspace_close_tab(app, move.workspace, index); break}
		}
	} else if owner := window_for_workspace(app, move.workspace); owner != nil && owner != w {
		window_relayout(app, owner)
		if owner.id == move.owner {focus_enter(app, owner)}
	}
	workspace_mutation_finish(app, destination_workspace, {.Structure})
	if activate && !window_activate(app, w) {
		notify(app, .Error, "Content moved, but the destination could not be displayed.")
	}
	// A move has already focused its destination; its exhausted source window can retire.
	workspace_close_empty(
		app, move.workspace,
		replace_window = !window_linked(w) && w.workspace != destination_workspace,
	)
}

pane_focus :: proc(app: ^App, w: ^Window, node: layout.Node_Id) {
	tree := window_tree(w)
	if tree.focus == node || int(node) >= len(tree.nodes) {return}
	// Status, jumps and scripts name a pane wherever it is; a linked one takes focus in its own window.
	content, is_pane := layout.pane_content(tree, node)
	if is_pane && layout.link_root(tree, node) != layout.INVALID_NODE {
		if linked := pane_link_window_of(app, content); linked != nil {
			pane_focus(app, linked, layout.find_content(window_tree(linked), content))
			pane_link_activate(linked)
		}
		return
	}
	focus_leave(app, w)
	// A floating pane rises above the others, and comes out of its capsule, as it takes focus; out of
	// its capsule, it grows from it, and the cursor appears in it without travelling there, as it
	// leaves a minimized float without travelling back.
	if floating, ok := layout.float_of(tree, node); ok && floating.minimized {
		pane_motion_arm(w, .Float)
		cursor_crossing_forget(w)
	}
	filled := layout.fill_floating(tree)
	// A hidden tab comes to the front of its stack, and shows in place of the tab that showed.
	revealed := layout.pane_hidden(tree, node)
	floats_changed := layout.focus_set(tree, node)
	// A single-pane view shows the pane focus moves to, as a zoomed float shows its focused pane.
	solo := pane_view_solo(w) && !layout.is_floating(tree, node)
	if revealed || solo || filled != layout.fill_floating(tree) {
		window_relayout(app, w)
	} else if floats_changed || layout.float_zoomed(tree, node) {
		window_floats_layout(app, w)
	}
	focus_enter(app, w)
}

// One-per-workspace content must never show in two panes at once. Other content is keyed by its own
// id and cannot collide.
@(require_results)
pane_content_can_join :: proc(content: layout.Content, destination: ^Workspace, source: ^Tab) -> bool {
	if !CONTENT_POLICY[content.kind].one_per_workspace {return true}
	return !workspace_content_outside_tab(destination, content, source)
}

// Dropping a tab's root on New Tab in its own workspace moves that tab to the end; so does dropping a whole
// place that is all its tab holds.
pane_to_tab_reorders :: proc(
	app: ^App,
	w: ^Window,
	source: ^Tab,
	node: layout.Node_Id,
	whole := false,
) -> bool {
	moved := whole ? layout.stack_root(&source.tree, node) : node
	return moved == source.tree.root && pane_source_workspace(app, source) == w.workspace
}

// Moves the pane at `node` of `source`, or with `whole` every pane of its place, to a new tab of w.
@(require_results)
pane_to_tab :: proc(app: ^App, w: ^Window, source: ^Tab, node: layout.Node_Id, whole := false) -> bool {
	source_workspace := pane_source_workspace(app, source)
	if source_workspace == nil || int(node) >= len(source.tree.nodes) {return false}
	if pane_to_tab_reorders(app, w, source, node, whole) {
		for tab, index in w.workspace.tabs {
			if tab != source {continue}
			tab_move(app, w, index, len(w.workspace.tabs) - 1)
			tab_select(app, w, len(w.workspace.tabs) - 1)
			return true
		}
		return false
	}
	content, valid := layout.pane_content(&source.tree, node)
	if !valid {return false}
	destination_workspace := w.workspace
	if !pane_content_can_join(content, destination_workspace, source) {return false}
	panes := [?]layout.Pane_Rect{{content = content, rect = window_content_area(app, w)}}
	if !pane_minimum_allows(app, w, panes[:], nil, notify_failure = true) {return false}
	tab, reserved := tab_record_reserve(w.workspace)
	if !reserved {
		notify(app, .Error, "Could not create a tab. The pane was preserved.")
		return false
	}
	move := pane_move_begin(app, w, source, node)
	tree, separated := pane_separate(&source.tree, node, whole)
	if !separated {
		pane_move_enter(app, move)
		tab_record_free(tab)
		notify(app, .Error, "Could not move the pane. The layout was preserved.")
		return false
	}
	tab.tree = tree
	tab_record_commit(app, w.workspace, tab)
	pane_move_finish(app, move, tab)
	return true
}

// Takes the pane at `node` out of `source` into a tree of its own, or with `whole` its place's panes in
// their order, showing the same pane. A place that cannot all move leaves `source` as it was.
@(private = "file", require_results)
pane_separate :: proc(source: ^layout.Layout, node: layout.Node_Id, whole: bool) -> (layout.Layout, bool) {
	if !whole {return layout.separate_pane(source, node)}
	nodes: [PANE_PLACE_MOVE_MAX]layout.Node_Id
	contents: [PANE_PLACE_MOVE_MAX]layout.Content
	count := layout.stack_panes(source, node, nodes[:])
	if count == 0 || count > len(nodes) {return {}, false}
	for i in 0 ..< count {contents[i], _ = layout.pane_content(source, nodes[i])}
	shown, _ := layout.pane_content(source, node)
	remaining, err := layout.clone(source, source.nodes.allocator)
	if err != nil {return {}, false}
	tree, separated := layout.separate_pane(&remaining, node)
	if !separated {
		layout.destroy(&remaining)
		return {}, false
	}
	for content, i in contents[:count] {
		if content == shown {continue}
		member, target := layout.find_content(&remaining, content), layout.find_content(&tree, shown)
		if _, joined := layout.transfer_to_stack(&remaining, &tree, member, target, i); !joined {
			layout.destroy(&remaining)
			layout.destroy(&tree)
			return {}, false
		}
	}
	_ = layout.stack_show(&tree, layout.find_content(&tree, shown))
	layout.destroy(source)
	source^ = remaining
	return tree, true
}

pane_keep_open :: proc(app: ^App, w: ^Window) {
	entry := focused_session(app, w)
	if entry == nil {return}
	entry.keep_open = !entry.keep_open
	notify(
		app,
		.Info,
		entry.keep_open ? "Pane will stay open after exit." : "Pane will close after exit.",
	)
	if !entry.keep_open && entry.status == .Exited {_ = close_exited_session(app, entry.id)}
}

pane_close :: proc(app: ^App, w: ^Window) {
	if window_linked(w) {
		home, found := pane_link_home(app, pane_link_content(w))
		if found {
			pane_close_at(app, home.workspace, tab_index_by_id(home.workspace, home.tab.id), home.node)
		}
		return
	}
	pane_close_at(app, w.workspace, w.workspace.selected, window_tree(w).focus)
}

// A close Reopen Closed can undo, by request or because the shell exited. A Neovim pane with unsaved
// buffers first lets Neovim ask about them.
pane_close_at :: proc(app: ^App, workspace: ^Workspace, tab_index: int, node: layout.Node_Id) {
	if neovim_close_deferred(app, workspace, tab_index, node) {return}
	closed_record_pane(app, workspace, tab_index, node)
	pane_remove(app, workspace, tab_index, node)
}

@(private)
pane_remove :: proc(
	app: ^App,
	workspace: ^Workspace,
	original_tab_index: int,
	node: layout.Node_Id,
) {
	tab_index := original_tab_index
	tab := workspace.tabs[tab_index]
	for w in app.windows {if w.workspace == workspace {_ = gesture_cancel(app, w)}}
	for current, i in workspace.tabs {if current == tab {tab_index = i; break}}
	content, is_pane := layout.pane_content(&tab.tree, node)
	if !is_pane {return}
	if tab.tree.root == node {
		workspace_close_tab(app, workspace, tab_index)
		workspace_close_empty(app, workspace)
		return
	}
	visible := tab_index == workspace.selected
	was_focused := visible && tab.tree.focus == node
	if was_focused {
		for w in app.windows {if w.workspace == workspace {focus_leave(app, w)}}
	}
	// The closed pane's neighbours in its container ease into the space it leaves. A floating pane's close
	// leaves the tiled panes exactly as they were. The motion is armed while the pane is still in the
	// layout, so a view that shows it alone knows where it stood.
	if visible {
		for w in app.windows {if w.workspace == workspace {pane_motion_close_arm(app, w, &tab.tree, node)}}
	}
	floating := layout.float_is_root(&tab.tree, node)
	if !layout.remove(&tab.tree, node) {return}
	if pane_owns_session(content.kind) {session_close(app, content.id)}
	workspace_mutation_finish(app, workspace, {.Structure})
	tab_update_title(app, tab)
	if visible {
		for w in app.windows {
			if w.workspace != workspace {continue}
			if floating {window_floats_layout(app, w)} else {window_relayout(app, w)}
			if was_focused {focus_enter(app, w)}
		}
	}
}
