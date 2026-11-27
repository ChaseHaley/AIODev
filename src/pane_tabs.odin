package main

import "aio:layout"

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
	return true
}

// Shows tab `index`, from 0, of the focused pane's stack; false when it has no such tab.
pane_tab_select :: proc(app: ^App, w: ^Window, index: int) -> bool {
	tree := window_tree(w)
	node := layout.stack_pane_at(tree, tree.focus, index)
	if node == layout.INVALID_NODE {return false}
	pane_focus(app, w, node)
	return true
}

// Moves the focused tab `delta` places along its stack; false past either end.
pane_tab_move :: proc(app: ^App, w: ^Window, delta: int) -> bool {
	tree := window_tree(w)
	if _, moved := layout.stack_move(tree, tree.focus, delta); !moved {return false}
	window_relayout(app, w)
	return true
}

// Shows `content`, which no pane shows yet, as a tab of the stack holding `node` in the workspace's tab at
// `tab_index`, right after the tab it shows. w is the window showing the workspace, or nil; only a shown tab
// is relaid out, and focus selects the tab and the new pane.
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
	tree := &workspace.tabs[tab_index].tree
	after := layout.stack_index(tree, layout.stack_shown(tree, node)) + 1
	added, err := layout.stack_insert(tree, node, after, content)
	if err != nil {return false}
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
