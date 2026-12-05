package main

import "aio:layout"
import "core:encoding/json"
import "core:log"

// Recently closed panes and tabs, so Reopen Closed brings the newest back as fresh shells in
// their last directories, with their names and a note of what they were running. Closes and
// shells that exit are kept; moves are not.
CLOSED_LIMIT :: 20

Closed_Item :: struct {
	// The workspace and tab it was closed from. Closed panes follow their tab when it moves to another
	// workspace or is itself reopened, so they return to it.
	workspace, tab: u32,
	// A pane rather than its whole tab.
	pane:           bool,
	// The encoded Closed_Record.
	text:           string,
}

Closed_Record :: struct {
	// The tab's position, and the whole tab or, for a pane, a tab holding just it to bring back when
	// its own tab is gone.
	index:       int,
	tab:         Saved_Tab,
	// For a pane: the panes it was split from, inside its tab when it shared a tab of a place with them,
	// and how it sat against them.
	beside:      []layout.Content,
	// The lasting keys of the terminals among `beside`, empty for other panes, so they are found
	// again after they too were closed and reopened as new sessions.
	keys:        []string `json:"keys,omitempty"`,
	axis:        layout.Axis,
	before:      bool,
	share:       f32,
	// It was in a linked window, so it returns there when its neighbours still are.
	linked:      bool,
	// It floated above its tab, so it returns floating at the same place.
	float:       []Saved_Float `json:"float,omitempty"`,
	// It was a whole tab of a place: the panes of the place's other tabs, their keys as for `beside`, and
	// its own place in the tab order, so it returns there while any of them still is.
	stack:       []layout.Content `json:"stack,omitempty"`,
	stack_keys:  []string `json:"stack_keys,omitempty"`,
	stack_index: int `json:"stack_index,omitempty"`,
}

closed_destroy :: proc(app: ^App) {
	for item in app.closed {delete(item.text)}
	delete(app.closed)
	app.closed = nil
}

// Terminals, Neovim and navigated web panes are remembered; a blank web pane holds nothing to bring back.
@(private)
closed_remembers :: proc(app: ^App, content: layout.Content) -> bool {
	if content.kind == .Web {
		pane := web_find(app, content.id)
		return pane != nil && pane.url != ""
	}
	return pane_has_shell(content.kind)
}

// Remembers the tab at `index` before it closes. Tabs without a pane closed_remembers keeps are not kept.
// The last tab of a group to close takes the group's links at its tab level, as Reopen brings no group back.
closed_record_tab :: proc(app: ^App, workspace: ^Workspace, index: int) {
	if index < 0 || index >= len(workspace.tabs) {return}
	tab := workspace.tabs[index]
	terminal := false
	for _, id in tab.tree.nodes {
		content, is_pane := layout.pane_content(&tab.tree, layout.Node_Id(id))
		if is_pane {terminal ||= closed_remembers(app, content)}
	}
	if !terminal {return}
	saved, encoded := layout_tab_encode(app, tab, pane_processes(app))
	if !encoded {return}
	if group := tab_group_find(workspace, tab.group); group != nil {
		if _, members := tab_group_span(workspace, group.id); members == 1 {
			buffer: [DOCUMENT_LEVEL_LIMIT]Document
			saved.documents, _ = documents_handed_down(saved.documents, group.documents[:], &buffer)
		}
	}
	closed_push(app, {workspace = workspace.id, tab = tab.id}, {index = index, tab = saved})
}

// Remembers a pane before it closes; a tab's only pane is remembered as the tab. A pane that is a whole tab
// of a place is placed against the panes beside the whole place, and one sharing a tab of a place against
// its neighbours in that tab.
closed_record_pane :: proc(app: ^App, workspace: ^Workspace, tab_index: int, node: layout.Node_Id) {
	if tab_index < 0 || tab_index >= len(workspace.tabs) {return}
	tab := workspace.tabs[tab_index]
	content, is_pane := layout.pane_content(&tab.tree, node)
	if !is_pane || !closed_remembers(app, content) {return}
	count := layout.stack_count(&tab.tree, node)
	whole := layout.stack_tab(&tab.tree, node) == node
	anchor := whole ? layout.stack_root(&tab.tree, node) : node
	sibling, axis, before, share, split := layout.placement(&tab.tree, anchor)
	if layout.pane_count(&tab.tree) <= 1 {
		closed_record_tab(app, workspace, tab_index)
		return
	}
	if !split {share = 0.5}
	beside := make([dynamic]layout.Content, context.temp_allocator)
	if split {layout.contents(&tab.tree, sibling, &beside)}
	stack := make([dynamic]layout.Content, context.temp_allocator)
	if whole && count > 1 {
		tabs := make([]layout.Node_Id, count, context.temp_allocator)
		layout.stack_tabs(&tab.tree, node, tabs)
		for other in tabs {if other != node {layout.contents(&tab.tree, other, &stack)}}
	}
	nodes := []Saved_Node{layout_pane_encode(app, content, pane_processes(app))}
	floating, is_floating := layout.float_of(&tab.tree, node)
	record := Closed_Record {
		index       = tab_index,
		tab         = {name = tab.name, nodes = nodes},
		beside      = beside[:],
		keys        = closed_keys(app, beside[:]),
		axis        = axis,
		before      = before,
		share       = share,
		linked      = layout.link_root(&tab.tree, node) != layout.INVALID_NODE,
		float       = layout_float_encode(is_floating, floating),
		stack       = stack[:],
		stack_keys  = closed_keys(app, stack[:]),
		stack_index = layout.stack_index(&tab.tree, node),
	}
	closed_push(app, {workspace = workspace.id, tab = tab.id, pane = true}, record)
}

// The lasting keys of the terminals among `contents`, empty for other panes, in temporary memory.
@(private)
closed_keys :: proc(app: ^App, contents: []layout.Content) -> []string {
	keys := make([]string, len(contents), context.temp_allocator)
	for content, i in contents {
		if !pane_owns_session(content.kind) {continue}
		if entry := session_find(app, content.id); entry != nil {keys[i] = entry.key}
	}
	return keys
}

// Points recorded panes that were closed and reopened since at their new sessions, found by key.
@(private)
closed_find_again :: proc(app: ^App, contents: []layout.Content, keys: []string) {
	for key, i in keys {
		if key == "" || i >= len(contents) {continue}
		for &entry in app.sessions {
			if entry.key == key {contents[i].id = entry.id; break}
		}
	}
}

@(private)
closed_push :: proc(app: ^App, item: Closed_Item, record: Closed_Record) {
	data, err := json.marshal(record, {use_enum_names = true})
	if err != nil {log.errorf("remembering the closed pane failed: %v", err); return}
	if len(app.closed) >= CLOSED_LIMIT {
		delete(app.closed[0].text)
		ordered_remove(&app.closed, 0)
	}
	kept := item
	kept.text = string(data)
	if _, append_error := append(&app.closed, kept); append_error != nil {
		delete(data)
		log.error("remembering the closed pane failed")
	}
}

// Reopens the newest pane or tab closed from this window's workspace, or from one since deleted.
closed_reopen :: proc(app: ^App, w: ^Window) {
	index := -1
	for i := len(app.closed) - 1; i >= 0; i -= 1 {
		workspace := app.closed[i].workspace
		if workspace == w.workspace.id || workspace_find(app, workspace) == nil {index = i; break}
	}
	if index < 0 {
		notify(app, .Info, "No closed panes or tabs to reopen.")
		return
	}
	item := app.closed[index]
	ordered_remove(&app.closed, index)
	defer delete(item.text)
	record: Closed_Record
	decode_error := json.unmarshal(transmute([]u8)item.text, &record, allocator = context.temp_allocator)
	if decode_error != nil || len(record.tab.nodes) == 0 {
		log.errorf("reading the closed pane failed: %v", decode_error)
		notify(app, .Error, "Could not reopen the pane.")
		return
	}
	if item.pane && item.workspace == w.workspace.id {
		if tab := tab_index_by_id(w.workspace, item.tab); tab >= 0 {
			closed_reopen_pane(app, w, tab, &record)
			return
		}
	}
	// A pane whose tab is gone brings the tab back, holding just it, for the rest closed from it to join.
	closed_reopen_tab(app, w, item, &record)
}

// Points the closed panes of a tab at where it is now: its new place after a move between workspaces, or
// the tab that reopened in its place.
closed_retarget :: proc(app: ^App, workspace, tab, to_workspace, to_tab: u32) {
	for &item in app.closed {
		if item.workspace == workspace && item.tab == tab {item.workspace, item.tab = to_workspace, to_tab}
	}
}

@(private)
closed_reopen_tab :: proc(app: ^App, w: ^Window, item: Closed_Item, record: ^Closed_Record) {
	if !pane_minimum_single(app, w) {return}
	if !layout_tab_restore(app, w.workspace, &record.tab) {
		notify(app, .Error, "Could not reopen the tab.")
		return
	}
	last := len(w.workspace.tabs) - 1
	closed_retarget(app, item.workspace, item.tab, w.workspace.id, w.workspace.tabs[last].id)
	to := clamp(record.index, 0, last)
	tab_move(app, w, last, to)
	// Back between two tabs of a group, the tab joins it.
	tab_groups_tidy(w.workspace)
	tab_show(app, w, to)
}

// Returns a pane that was a whole tab to its place while any of the place's panes is left; otherwise beside
// the panes it was split from when they are still together, beside one of them, or beside the focused pane.
// Beside panes in a tab of a place, it returns into that tab.
@(private)
closed_reopen_pane :: proc(app: ^App, w: ^Window, tab_index: int, record: ^Closed_Record) {
	tab := w.workspace.tabs[tab_index]
	if closed_reopen_stack(app, w, tab_index, record) {return}
	if len(record.float) == 1 {
		closed_reopen_floating(app, w, tab_index, record)
		return
	}
	// Neighbours that were closed and reopened since are new sessions under the same keys.
	closed_find_again(app, record.beside, record.keys)
	target := layout.find_group(&tab.tree, record.beside)
	for content in record.beside {
		if target != layout.INVALID_NODE {break}
		target = layout.find_content(&tab.tree, content)
	}
	if target == layout.INVALID_NODE {target = tab.tree.focus}
	if record.linked && layout.link_root(&tab.tree, target) != layout.INVALID_NODE {
		closed_reopen_linked(app, w, tab_index, target, record)
		return
	}
	if !closed_fits(app, w, &tab.tree, target, record) {return}
	added, placed := closed_pane_restore(app, &tab.tree, target, record)
	if !placed {return}
	if w.workspace.selected != tab_index {tab_select(app, w, tab_index)}
	pane_focus(app, w, added)
	tab_update_title(app, tab)
	window_relayout(app, w)
}

// Puts the pane back as a tab of its place, at its place in the tab order, and shows it; in a linked slot,
// its window shows it. False when none of the place's panes is left.
@(private)
closed_reopen_stack :: proc(app: ^App, w: ^Window, tab_index: int, record: ^Closed_Record) -> bool {
	closed_find_again(app, record.stack, record.stack_keys)
	tree := &w.workspace.tabs[tab_index].tree
	mate: layout.Content
	found := false
	for content in record.stack {
		if layout.find_content(tree, content) != layout.INVALID_NODE {mate, found = content, true; break}
	}
	if !found {return false}
	linked := pane_link_window_of(app, mate)
	// The window's own arrangement is stored first, which may rebuild the slot.
	if linked != nil && !pane_link_reconcile(app, linked) {return true}
	added, placed := closed_pane_restore(app, tree, Closed_Tab{layout.find_content(tree, mate)}, record)
	if !placed {return true}
	if w.workspace.selected != tab_index {tab_select(app, w, tab_index)}
	if linked != nil {
		content, _ := layout.pane_content(tree, added)
		pane_link_joined(app, linked, content, focus = true)
		pane_link_activate(linked)
		return true
	}
	pane_focus(app, w, added)
	tab_update_title(app, w.workspace.tabs[tab_index])
	window_relayout(app, w)
	return true
}

@(private)
closed_reopen_floating :: proc(app: ^App, w: ^Window, tab_index: int, record: ^Closed_Record) {
	tab := w.workspace.tabs[tab_index]
	bounds := layout_float_decode(record.float[0]).bounds
	node, placed := closed_pane_restore(app, &tab.tree, bounds, record)
	if !placed {return}
	if w.workspace.selected != tab_index {tab_select(app, w, tab_index)}
	pane_focus(app, w, node)
	tab_update_title(app, tab)
	window_floats_layout(app, w)
}

// The pane's neighbours are in a linked window, so it goes back among them there: its size is checked in
// that window, and it joins their slot in the tab's tree.
@(private)
closed_reopen_linked :: proc(
	app: ^App,
	w: ^Window,
	tab_index: int,
	home_target: layout.Node_Id,
	record: ^Closed_Record,
) {
	tree := &w.workspace.tabs[tab_index].tree
	group := make([dynamic]layout.Content, context.temp_allocator)
	layout.contents(tree, home_target, &group)
	linked := pane_link_window_of(app, group[0])
	if linked == nil {return}
	if !pane_link_reconcile(app, linked) {return}
	shown := window_tree(linked)
	target := layout.find_group(shown, group[:])
	if target == layout.INVALID_NODE {target = layout.find_content(shown, group[0])}
	if !closed_fits(app, linked, shown, target, record) {return}
	// The reconcile may have rebuilt the slot, so the neighbours are found there again.
	home := layout.find_group(tree, group[:])
	if home == layout.INVALID_NODE {home = layout.find_content(tree, group[0])}
	added, placed := closed_pane_restore(app, tree, home, record, join_slot = true)
	if !placed {return}
	content, _ := layout.pane_content(tree, added)
	if w.workspace.selected != tab_index {tab_select(app, w, tab_index)}
	pane_link_joined(app, linked, content, focus = true)
	pane_link_activate(linked)
}

// Whether the reopened pane and its neighbours keep the minimum pane size.
@(private)
closed_fits :: proc(
	app: ^App,
	w: ^Window,
	tree: ^layout.Layout,
	target: layout.Node_Id,
	record: ^Closed_Record,
) -> bool {
	trial, copy_error := layout.clone(tree, context.temp_allocator)
	if copy_error != nil {notify(app, .Error, "Could not check the reopened pane's size."); return false}
	defer layout.destroy(&trial)
	added, placed := closed_place(&trial, target, record, PANE_MEASUREMENT_CONTENT, false)
	if !placed {notify(app, .Error, "Could not check the reopened pane's size."); return false}
	// A pane returning into a hidden tab shows that tab, as focusing it will.
	_ = layout.stack_show(&trial, added)
	return pane_trial_evaluate(app, w, tree, &trial, added, true).error == .None
}

// Where a reopened pane goes in its tree: beside a tiled pane, floating within its saved bounds, or as a
// tab of a pane's stack.
@(private)
Closed_Place :: union {
	layout.Node_Id,
	layout.Rect,
	Closed_Tab,
}

@(private)
Closed_Tab :: struct {
	target: layout.Node_Id,
}

// Opens the closed pane's session and places it, closing the session again when it cannot be placed.
// Tiled, floating and linked reopening differ only in where it goes and what they refresh afterwards;
// `join_slot` puts it in the linked slot its neighbours are in.
@(private, require_results)
closed_pane_restore :: proc(
	app: ^App,
	tree: ^layout.Layout,
	place: Closed_Place,
	record: ^Closed_Record,
	join_slot := false,
) -> (
	layout.Node_Id,
	bool,
) {
	saved := record.tab.nodes[0]
	switch saved.content {
	case .Web:
		zoom := saved.web_zoom > 0 ? clamp(saved.web_zoom, 0.25, 5) : 1
		if created := web_pane_create(app, saved.url, zoom); created != nil {
			documents_restore(&created.documents, saved.documents)
			node, placed := closed_place(tree, place, record, {.Web, created.id}, join_slot)
			// A pane that stayed out of the tree is swept by web_tick.
			if placed {return node, true}
		}
	case .Neovim:
		if created := neovim_pane_create(app, saved.path, saved.directory); created != nil {
			node, placed := closed_place(tree, place, record, {.Neovim, created.id}, join_slot)
			// A pane that stayed out of the tree is swept by neovim_tick.
			if placed {return node, true}
		}
	case .Terminal:
		if id, ok := layout_session_restore(app, &saved); ok {
			node, placed := closed_place(tree, place, record, {.Terminal, id}, join_slot)
			if placed {return node, true}
			session_close(app, id)
		}
	case .Settings, .Markdown, .Changes:
		// closed_remembers keeps only shells, Neovim and navigated web pages.
	}
	notify(app, .Error, "Could not reopen the pane.")
	return layout.INVALID_NODE, false
}

@(private, require_results)
closed_place :: proc(
	tree: ^layout.Layout,
	place: Closed_Place,
	record: ^Closed_Record,
	content: layout.Content,
	join_slot: bool,
) -> (
	layout.Node_Id,
	bool,
) {
	switch at in place {
	case layout.Node_Id:
		node, err := layout.insert_beside(
			tree, at, record.axis, record.before, record.share, content, join_slot,
		)
		return node, err == nil
	case layout.Rect:
		node, err := layout.float_new(tree, content, at)
		return node, err == nil
	case Closed_Tab:
		node, err := layout.stack_insert(tree, at.target, record.stack_index, content)
		return node, err == nil
	}
	return layout.INVALID_NODE, false
}
