package main

import "aio:layout"
import "core:log"

// Tabs of a place (D-112): a stack whose tabs, each a pane or a split of panes, the layout shows one at a
// time under a tab strip. layout/stacks.odin keeps the tree; these are the app's actions on it.

// Shows tab `tab` of a place in w and focuses the pane it focuses, as focusing that pane does. False when
// `tab` holds no pane of w's tree.
place_tab_show :: proc(app: ^App, w: ^Window, tab: layout.Node_Id) -> bool {
	tree := window_tree(w)
	if tree == nil {return false}
	node := layout.tab_pane(tree, tab)
	if node == layout.INVALID_NODE {return false}
	pane_focus(app, w, node)
	pane_tab_store(app, w)
	return true
}

// Closes every pane of tabs `tabs` of a place in w, asking once for them all exactly when closing those app
// tabs would: ongoing work or unsaved Neovim changes, or a tab of several panes while the split tab close
// asks.
place_tabs_close :: proc(app: ^App, w: ^Window, tabs: []layout.Node_Id) {
	tree := window_tree(w)
	if tree == nil {return}
	panes := make([dynamic]layout.Content, context.temp_allocator)
	split := false
	for tab in tabs {
		if int(tab) >= len(tree.nodes) {continue}
		before := len(panes)
		layout.contents(tree, tab, &panes)
		split ||= len(panes) - before > 1
	}
	if len(panes) == 0 {return}
	work, unsaved := place_tab_guarded(app, panes[:])
	confirm := .Close_Split_Tab in app.settings.interface.confirm
	if !work && !unsaved && (!split || !confirm) {
		place_tab_close_now(app, w, panes[:])
		return
	}
	pending_close_open_place_tab(app, w, panes[:], len(tabs))
}

// Puts the tabs of place `place_id` in w in the order of `keys`, each the key of one of its tabs
// (place_tab_key), keeping the tab it shows and every tab's arrangement and focus: a drag along the place's
// strip moves them live. False when nothing moved.
place_tabs_arrange :: proc(app: ^App, w: ^Window, place_id: u64, keys: []layout.Content) -> bool {
	tree := window_tree(w)
	if tree == nil || len(keys) == 0 {return false}
	root := layout.find_place(tree, place_id)
	if place_id == 0 {root = layout.stack_root(tree, layout.find_content(tree, keys[0]))}
	if root == layout.INVALID_NODE || !layout.is_place(tree, root) {return false}
	shown := layout.stack_shown_tab(tree, root)
	moved := false
	for key, to in keys {
		tab := place_tab_in(tree, place_id, key)
		if tab == layout.INVALID_NODE || layout.stack_index_in(tree, root, tab) == to {continue}
		// Tab roots keep their nodes as they move, so the shown tab is still `shown` after.
		if !layout.tab_move(tree, tab, root, to) {break}
		moved = true
	}
	if !moved {return false}
	if shown != layout.INVALID_NODE {_ = layout.stack_show(tree, shown)}
	window_relayout(app, w)
	pane_tab_store(app, w)
	return true
}

// Whether any of `panes` reports ongoing work, or is a Neovim with unsaved changes.
place_tab_guarded :: proc(app: ^App, panes: []layout.Content) -> (work, unsaved: bool) {
	for content in panes {
		unsaved ||= neovim_unsaved(app, content)
		work ||= status_has_work(content_status(app, content, workspace_session_for_content(app, content)))
	}
	return
}

// Those of `panes` some tab of `workspace` still shows, in temporary memory.
place_tab_present :: proc(workspace: ^Workspace, panes: []layout.Content) -> []layout.Content {
	present := make([dynamic]layout.Content, 0, len(panes), context.temp_allocator)
	for content in panes {
		for tab in workspace.tabs {
			if layout.find_content(&tab.tree, content) == layout.INVALID_NODE {continue}
			append(&present, content)
			break
		}
	}
	return present[:]
}

// Closes the panes showing `panes` in the tab w shows, each as Reopen Closed can undo. The close was
// confirmed or needed no question, so a Neovim pane closes without asking about its buffers, as in a
// closed app tab. The last pane of a shown tab to close hands its place to the next tab.
place_tab_close_now :: proc(app: ^App, w: ^Window, panes: []layout.Content) {
	for content in panes {
		workspace, tab_index, node := pane_tab_home(app, w, content)
		if node == layout.INVALID_NODE {continue}
		closed_record_pane(app, workspace, tab_index, node)
		pane_remove(app, workspace, tab_index, node)
	}
	layout_state_touch(app)
}

// Where the pane showing `content` in w lives: in a linked window, its slot in the tab's tree.
@(private = "file")
pane_tab_home :: proc(
	app: ^App,
	w: ^Window,
	content: layout.Content,
) -> (
	workspace: ^Workspace,
	tab_index: int,
	node: layout.Node_Id,
) {
	if window_linked(w) {
		home, found := pane_link_home(app, content)
		if !found {return nil, -1, layout.INVALID_NODE}
		return home.workspace, tab_index_by_id(home.workspace, home.tab.id), home.node
	}
	tab := selected_tab(w.workspace)
	if tab == nil {return nil, -1, layout.INVALID_NODE}
	return w.workspace, w.workspace.selected, layout.find_content(&tab.tree, content)
}

// Adds a shell as the last tab of the place at `root` in w, shown and focused: the strip's +.
place_tab_add :: proc(app: ^App, w: ^Window, root: layout.Node_Id) -> bool {
	tree := window_tree(w)
	if tree == nil {return false}
	node := layout.tab_pane(tree, root)
	if node == layout.INVALID_NODE {return false}
	return pane_tab_shell(app, w, node, layout.stack_count(tree, root), layout.place_id(tree, root), false)
}

// Shows the tab `delta` places along the focused pane's place, wrapping at either end. False for a place of
// one tab.
pane_tab_step :: proc(app: ^App, w: ^Window, delta: int) -> bool {
	tree := window_tree(w)
	count := layout.stack_count(tree, tree.focus)
	if count < 2 {return false}
	index := layout.stack_index(tree, tree.focus) + delta
	return place_tab_show(app, w, layout.stack_tab_at(tree, tree.focus, (index % count + count) % count))
}

// Shows tab `index`, from 0, of the focused pane's place; false when it has no such tab.
pane_tab_select :: proc(app: ^App, w: ^Window, index: int) -> bool {
	tree := window_tree(w)
	tab := layout.stack_tab_at(tree, tree.focus, index)
	if tab == layout.INVALID_NODE {return false}
	return place_tab_show(app, w, tab)
}

// Moves the focused pane's tab `delta` places along its place; false past either end.
pane_tab_move :: proc(app: ^App, w: ^Window, delta: int) -> bool {
	tree := window_tree(w)
	if !layout.stack_move(tree, tree.focus, delta) {return false}
	window_relayout(app, w)
	pane_tab_store(app, w)
	return true
}

// Moves the focused pane into the place Focus would reach toward `direction` in w, as that place's last tab;
// focus stays on it. False when w has no pane that way.
pane_tab_join_toward :: proc(app: ^App, w: ^Window, direction: layout.Direction) -> bool {
	tree := window_tree(w)
	if tree == nil {return false}
	node := tree.focus
	destination, target := pane_neighbour_toward(app, w, direction)
	if destination != w || target == node {return false}
	end := layout.stack_count(tree, target)
	if _, joined := layout.stack_join(tree, node, target, end); !joined {return false}
	pane_motion_arm(w, .Move)
	window_relayout(app, w)
	pane_tab_store(app, w)
	return true
}

// A linked window's tabs change in its copy of the slot; storing them in the tab's tree right away keeps
// what is saved and reported in step.
@(private = "file")
pane_tab_store :: proc(app: ^App, w: ^Window) {
	if window_linked(w) && !pane_link_reconcile(app, w) {log.error("storing a linked window's tabs failed")}
}

// The index right after the tab the place holding `node` shows, where a new tab goes.
pane_tab_after_shown :: proc(tree: ^layout.Layout, node: layout.Node_Id) -> int {
	return layout.stack_index(tree, layout.stack_shown_tab(tree, node)) + 1
}

// Shows `content`, which no pane shows yet, as a tab of the place holding `node` (or Place `place_id` when
// nonzero) in the workspace's tab at `tab_index`: at `index` of its tabs, or right after the tab it shows.
// With `nest` on a pane sharing a split tab, wraps `node` into a nested 2-tab place. w is the window showing
// the workspace, or nil; only a shown tab is relaid out, and focus selects the tab and the new pane. In a
// linked window, `node` is in its copy and the pane joins the slot in the tab's tree.
@(require_results)
pane_tab_attach :: proc(
	app: ^App,
	w: ^Window,
	workspace: ^Workspace,
	tab_index: int,
	node: layout.Node_Id,
	content: layout.Content,
	focus: bool,
	index: Maybe(int) = nil,
	place_id: u64 = 0,
	nest := false,
) -> bool {
	if w != nil && window_linked(w) {
		return pane_link_tab_add(app, w, node, content, focus, index, place_id, nest)
	}
	tree := &workspace.tabs[tab_index].tree
	beside, _ := layout.pane_content(tree, node)
	target := place_id != 0 ? layout.find_place(tree, place_id) : node
	if target == layout.INVALID_NODE {target = node}
	at := index.? or_else pane_tab_after_shown(tree, target)
	added, err := layout.stack_insert(tree, target, at, content, nest = nest && place_id == 0)
	if err != nil {return false}
	// A stack in a linked slot shows in its own window.
	if layout.link_root(tree, added) != layout.INVALID_NODE {
		if linked := pane_link_window_of(app, beside); linked != nil {
			pane_link_joined(app, linked, content, focus)
			if focus {pane_link_activate(linked)}
		}
		return true
	}
	if w == nil {return true}
	visible := workspace.selected == tab_index
	if focus {
		if !visible {tab_select(app, w, tab_index)}
		pane_focus(app, w, added)
	}
	if visible || focus {
		window_relayout(app, w)
		focus_enter(app, w)
	}
	return true
}

// Opens a shell as a new tab after the shown tab of the place holding `node` in the tab w shows, starting
// where a split of the focused pane would. A pane sharing a split inside a tab becomes a nested place of
// two tabs; a pane outside every place becomes a place of two tabs; the panes split beside it stay put.
pane_tab_add_shell :: proc(app: ^App, w: ^Window, node: layout.Node_Id) -> bool {
	return pane_tab_shell(app, w, node, nil, 0, true)
}

@(private = "file")
pane_tab_shell :: proc(
	app: ^App,
	w: ^Window,
	node: layout.Node_Id,
	index: Maybe(int),
	place_id: u64 = 0,
	nest := false,
) -> bool {
	launch: Pane_Launch
	refused: bool
	launch.directory, refused = focused_launch_directory(app, w)
	if refused {notify_directory_refused(app)}
	id, opened := session_open(app, launch.command, launch.directory, launch.profile)
	if !opened {
		notify(app, .Error, "Could not create a pane.")
		return false
	}
	if !pane_tab_attach(app, w, w.workspace, w.workspace.selected, node, {.Terminal, id}, true, index,
		place_id, nest) {
		session_close(app, id)
		notify(app, .Error, "Could not add a tab.")
		return false
	}
	layout_state_touch(app)
	return true
}

// Takes a pane out of every enclosing place, beside each place toward its longer side, as Float and Linked
// window do first: only a whole place floats or has a window of its own. Returns where the pane is now.
pane_tab_take_out :: proc(
	app: ^App,
	w: ^Window,
	tree: ^layout.Layout,
	node: layout.Node_Id,
) -> layout.Node_Id {
	cur := node
	for layout.parent_place(tree, cur) != layout.INVALID_NODE {
		moved, left := layout.stack_leave(tree, cur, pane_auto_direction(app, w, tree, cur))
		if !left {break}
		cur = moved
	}
	return cur
}

// Wraps pane `node` in a 1-tab Place (D-116) that stays until the user ungroups it (WORK-712). False when
// `node` is already a solo tab of a Place or linked.
pane_group_pane :: proc(app: ^App, w: ^Window, node: layout.Node_Id) -> bool {
	tree := window_tree(w)
	if tree == nil || int(node) >= len(tree.nodes) {return false}
	if layout.link_root(tree, node) != layout.INVALID_NODE {return false}
	if layout.has_place(tree, node) && layout.stack_tab(tree, node) == node {return false}
	if _, err := layout.place_wrap(tree, node, kept = true); err != nil {return false}
	pane_motion_arm(w, .Move)
	window_relayout(app, w)
	pane_tab_store(app, w)
	layout_state_touch(app)
	return true
}

// The parent non-stacked split holding `node` (not crossing out of an enclosing Place), or INVALID_NODE.
pane_parent_split :: proc(tree: ^layout.Layout, node: layout.Node_Id) -> layout.Node_Id {
	if tree == nil || int(node) >= len(tree.nodes) {return layout.INVALID_NODE}
	parent := layout.parent_of(tree, node)
	if parent == layout.INVALID_NODE {return layout.INVALID_NODE}
	s, is_split := tree.nodes[parent].(layout.Split)
	if !is_split || s.stacked {return layout.INVALID_NODE}
	return parent
}

// Wraps non-stacked split `split_node` in a 1-tab Place (D-116).
pane_group_split :: proc(app: ^App, w: ^Window, split_node: layout.Node_Id) -> bool {
	tree := window_tree(w)
	if tree == nil || int(split_node) >= len(tree.nodes) {return false}
	s, is_split := tree.nodes[split_node].(layout.Split)
	if !is_split || s.stacked || layout.link_root(tree, split_node) != layout.INVALID_NODE {return false}
	// If this split is already the sole tab of a 1-tab place, wrapping it again would be redundant.
	if parent := layout.parent_of(tree, split_node);
	   parent != layout.INVALID_NODE && layout.is_place(tree, parent) {
		return false
	}
	if _, err := layout.place_wrap(tree, split_node); err != nil {return false}
	pane_motion_arm(w, .Move)
	window_relayout(app, w)
	pane_tab_store(app, w)
	layout_state_touch(app)
	return true
}

// Dissolves the 1-tab Place at `place_node`, keeping its child in place (D-116).
pane_place_ungroup :: proc(app: ^App, w: ^Window, place_node: layout.Node_Id) -> bool {
	tree := window_tree(w)
	if tree == nil || !layout.place_ungroup(tree, place_node) {return false}
	pane_motion_arm(w, .Move)
	window_relayout(app, w)
	pane_tab_store(app, w)
	layout_state_touch(app)
	return true
}

// Promotes the tabs of nested Place `place_node` up one level into its enclosing Place (D-116).
pane_place_promote :: proc(app: ^App, w: ^Window, place_node: layout.Node_Id) -> bool {
	tree := window_tree(w)
	if tree == nil || !layout.place_promote(tree, place_node) {return false}
	pane_motion_arm(w, .Move)
	window_relayout(app, w)
	pane_tab_store(app, w)
	layout_state_touch(app)
	return true
}
