package main

import "aio:layout"
import "core:log"

// Tabs in a pane's place (D-110): a stack of panes the layout shows one at a time, which the pane header
// lists as tabs once two or more share it. layout/stacks.odin keeps the tree; these are the app's actions.

// Shows the tab `delta` places along the focused pane's stack, wrapping at either end. False for a pane
// alone.
pane_tab_step :: proc(app: ^App, w: ^Window, delta: int) -> bool {
	tree := window_tree(w)
	count := layout.stack_count(tree, tree.focus)
	if count < 2 {return false}
	index := layout.stack_index(tree, tree.focus)
	pane_focus(app, w, layout.stack_pane_at(tree, tree.focus, ((index + delta) % count + count) % count))
	pane_tab_store(app, w)
	return true
}

// Shows tab `index`, from 0, of the focused pane's stack; false when it has no such tab.
pane_tab_select :: proc(app: ^App, w: ^Window, index: int) -> bool {
	tree := window_tree(w)
	node := layout.stack_pane_at(tree, tree.focus, index)
	if node == layout.INVALID_NODE {return false}
	pane_focus(app, w, node)
	pane_tab_store(app, w)
	return true
}

// Moves the focused tab `delta` places along its stack; false past either end.
pane_tab_move :: proc(app: ^App, w: ^Window, delta: int) -> bool {
	tree := window_tree(w)
	if _, moved := layout.stack_move(tree, tree.focus, delta); !moved {return false}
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

// Shows `content`, which no pane shows yet, as a tab of the stack holding `node` in the workspace's tab at
// `tab_index`, right after the tab it shows. w is the window showing the workspace, or nil; only a shown tab
// is relaid out, and focus selects the tab and the new pane. In a linked window, `node` is in its copy and
// the pane joins the slot in the tab's tree.
@(require_results)
pane_tab_attach :: proc(
	app: ^App,
	w: ^Window,
	workspace: ^Workspace,
	tab_index: int,
	node: layout.Node_Id,
	content: layout.Content,
	focus: bool,
) -> bool {
	if w != nil && window_linked(w) {return pane_link_tab_add(app, w, node, content, focus)}
	tree := &workspace.tabs[tab_index].tree
	beside, _ := layout.pane_content(tree, node)
	after := layout.stack_index(tree, layout.stack_shown(tree, node)) + 1
	added, err := layout.stack_insert(tree, node, after, content)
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

// Opens a shell as a new tab of the stack holding `node` in the tab w shows, starting where a split of the
// focused pane would.
pane_tab_add_shell :: proc(app: ^App, w: ^Window, node: layout.Node_Id) -> bool {
	launch: Pane_Launch
	refused: bool
	launch.directory, refused = focused_launch_directory(app, w)
	if refused {notify_directory_refused(app)}
	id, opened := session_open(app, launch.command, launch.directory, launch.profile)
	if !opened {
		notify(app, .Error, "Could not create a pane.")
		return false
	}
	if !pane_tab_attach(app, w, w.workspace, w.workspace.selected, node, {.Terminal, id}, true) {
		session_close(app, id)
		notify(app, .Error, "Could not add a tab.")
		return false
	}
	layout_state_touch(app)
	return true
}

// Takes a pane that shares its place with other tabs out of the stack, beside it toward its longer side, as
// Float and Linked window do first: only a whole stack floats or has a window of its own. Returns where the
// pane is now; a pane alone stays.
pane_tab_take_out :: proc(
	app: ^App,
	w: ^Window,
	tree: ^layout.Layout,
	node: layout.Node_Id,
) -> layout.Node_Id {
	if layout.stack_count(tree, node) < 2 {return node}
	moved, left := layout.stack_leave(tree, node, pane_auto_direction(app, w, tree, node))
	return left ? moved : node
}
