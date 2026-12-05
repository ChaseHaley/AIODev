package main

import "aio:layout"
import "cosmos:platform"
import "cosmos:render"
import "core:log"
import "cosmos:ui"

// A linked window shows part of a tab on its own, so panes that belong together can span monitors and still
// switch with their tab (D-077, D-079). Its panes stay in their tab's tree, under a node marked linked, which
// keeps every walk, close, move and saved layout correct without knowing about windows. The window displays
// a private workspace that no list reaches, holding a copy of that subtree. The tab's tree is the only place
// panes join or leave a slot (pane_link_split, pane_moves.odin, closed_reopen_linked); the copy only arranges
// them, and pane_link_reconcile, the one writer between the two, stores that arrangement or reloads the copy.
// pane_links_sync reconciles every tick and shows the window only while its tab is on screen.

// Where a linked pane lives: its own node, and the slot marked linked that holds it.
Pane_Link_Home :: struct {
	workspace: ^Workspace,
	tab:       ^Tab,
	node:      layout.Node_Id,
	slot:      layout.Node_Id,
}

// What a command does when a linked window runs it; each command's descriptor in ACTIONS names one.
Pane_Link_Route :: enum u8 {
	// Acts on the window's own panes, or on no pane at all.
	Local,
	// Tabs, workspaces and overlays belong to the window showing the tab.
	Host,
	// Would take the pane out of its tab while it is in this window.
	Refuse,
}

// The pane a command in this window acts on.
@(private)
pane_link_content :: proc(w: ^Window) -> layout.Content {
	content, _ := window_focused_content(w)
	return content
}

// Finds a linked pane by what it shows, which stays true as its tab moves between workspaces.
@(require_results)
pane_link_home :: proc(app: ^App, content: layout.Content) -> (Pane_Link_Home, bool) {
	for workspace in app.workspaces {
		for tab in workspace.tabs {
			node := layout.find_content(&tab.tree, content)
			if node == layout.INVALID_NODE {continue}
			slot := layout.link_root(&tab.tree, node)
			if slot == layout.INVALID_NODE {return {}, false}
			return {workspace, tab, node, slot}, true
		}
	}
	return {}, false
}

// The slot a window shows. Any of its panes names it, since one may have closed since the last sync.
@(private, require_results)
pane_link_locate :: proc(app: ^App, w: ^Window) -> (Pane_Link_Home, bool) {
	tree := window_tree(w)
	for _, id in tree.nodes {
		content, is_pane := layout.pane_content(tree, layout.Node_Id(id))
		if !is_pane {continue}
		if home, found := pane_link_home(app, content); found {return home, true}
	}
	return {}, false
}

pane_link_window_of :: proc(app: ^App, content: layout.Content) -> ^Window {
	for w in app.windows {
		if window_linked(w) && layout.find_content(window_tree(w), content) != layout.INVALID_NODE {return w}
	}
	return nil
}

// Resolves the pane to its owning tab and decides whether it may leave that tab. A linked
// window's tab is a private copy; its pane leaves the slot in the tab that owns it.
pane_source_leaves :: proc(
	app: ^App,
	source: ^Tab,
	node: layout.Node_Id,
) -> (
	home: Pane_Link_Home,
	linked, allowed: bool,
) {
	if source == nil {return {}, false, false}
	content, is_pane := layout.pane_content(&source.tree, node)
	if !is_pane {return {}, false, false}
	if found, is_linked := pane_link_home(app, content); is_linked {
		return found, true, true
	}
	workspace := pane_source_workspace(app, source)
	if workspace == nil {return {}, false, false}
	return {workspace = workspace, tab = source, node = node}, false, pane_link_tab_can_lose(source, node)
}

// A tab keeps one pane it can show. Pane `node` may leave a tab that has another shown pane, or whose only
// pane it is, or from a place that shows another of its tabs in its stead; it may not leave one that would
// otherwise hold only linked panes.
@(require_results)
pane_link_tab_can_lose :: proc(tab: ^Tab, node: layout.Node_Id) -> bool {
	if tab == nil {return false}
	tree := &tab.tree
	if layout.shown_pane_count(tree) > 1 || layout.pane_count(tree) <= 1 {return true}
	return layout.stack_count(tree, node) > 1
}

// Brings linked window w's copy and its slot into agreement, the one place either is written from the other.
// Panes join and leave in the tab's tree, so a different set of panes there reloads the copy; the same panes
// arranged differently came from this window and are stored in the slot. Storing rebuilds the slot, so
// callers find panes in the tab's tree again by content. False when the arrangement could not be stored.
pane_link_reconcile :: proc(app: ^App, w: ^Window) -> bool {
	home, found := pane_link_locate(app, w)
	if !found {return true}
	tree := &home.tab.tree
	shown := window_tree(w)
	if !layout.slot_valid(tree, home.slot) {return true}
	if layout.same_arrangement(tree, home.slot, shown, shown.root) {return true}
	if layout.same_panes(tree, home.slot, shown, shown.root) {
		_, stored := layout.link_view_store(tree, home.slot, shown)
		if !stored {log.error("saving a linked window's arrangement failed")}
		layout_state_touch(app)
		return stored
	}
	pane_link_reload(app, w, home)
	return true
}

// Reloads linked window w's copy from the slot `home` names, keeping its focused pane where it can.
@(private)
pane_link_reload :: proc(app: ^App, w: ^Window, home: Pane_Link_Home) {
	if home.tab == nil || !layout.slot_valid(&home.tab.tree, home.slot) {return}
	if !gesture_cancel(app, w) {return}
	focus_leave(app, w)
	if layout.link_view_load(window_tree(w), &home.tab.tree, home.slot) != nil {
		log.error("updating a linked window's panes failed")
	}
	pane_link_track(w, home)
	window_relayout(app, w)
	focus_enter(app, w)
	layout_state_touch(app)
}

// Refreshes a linked window after `content` left it. Its remaining panes name the slot, which a move may
// have changed; a window with no panes left closes.
pane_link_refresh_source :: proc(app: ^App, w: ^Window, content: layout.Content) {
	if w == nil || !window_linked(w) {return}
	tree := window_tree(w)
	for _, id in tree.nodes {
		candidate, is_pane := layout.pane_content(tree, layout.Node_Id(id))
		if !is_pane || candidate == content {continue}
		if home, found := pane_link_home(app, candidate); found {
			pane_link_reload(app, w, home)
			return
		}
	}
	pane_link_end(app, w)
}

// Shows linked window w's slot again after `content` joined it in the tab's tree, focusing the pane there
// when asked.
pane_link_joined :: proc(app: ^App, w: ^Window, content: layout.Content, focus: bool) {
	home, found := pane_link_home(app, content)
	if !found {
		log.error("the pane did not join the linked window")
		return
	}
	pane_link_reload(app, w, home)
	if !focus {return}
	if node := layout.find_content(window_tree(w), content); node != layout.INVALID_NODE {
		pane_focus(app, w, node)
	}
}

// Splits the pane at `node` of linked window w's copy with `content`. The new pane joins the slot in the
// tab's tree, where panes join and leave, and the window then shows it with the rest of the slot.
@(require_results)
pane_link_split :: proc(
	app: ^App,
	w: ^Window,
	node: layout.Node_Id,
	direction: layout.Direction,
	ratio: f32,
	focus: bool,
	content: layout.Content,
) -> bool {
	beside, is_pane := layout.pane_content(window_tree(w), node)
	if !is_pane || !pane_link_reconcile(app, w) {return false}
	home, found := pane_link_home(app, beside)
	if !found {return false}
	tree := &home.tab.tree
	if _, err := layout.split_direction(tree, home.node, direction, ratio, content, join_slot = true);
	   err != nil {return false}
	pane_link_joined(app, w, content, focus)
	return true
}

// Adds `content` as a tab of the place holding the pane at `node` of linked window w's copy: at `index` of
// its tabs, or after the tab it shows. Like pane_link_split, the new pane joins the slot in the tab's tree.
@(require_results)
pane_link_tab_add :: proc(
	app: ^App,
	w: ^Window,
	node: layout.Node_Id,
	content: layout.Content,
	focus: bool,
	index: Maybe(int) = nil,
	place_id: u64 = 0,
	nest := false,
) -> bool {
	beside, is_pane := layout.pane_content(window_tree(w), node)
	if !is_pane || !pane_link_reconcile(app, w) {return false}
	home, found := pane_link_home(app, beside)
	if !found {return false}
	tree := &home.tab.tree
	target := place_id != 0 ? layout.find_place(tree, place_id) : home.node
	if target == layout.INVALID_NODE {target = home.node}
	at := index.? or_else pane_tab_after_shown(tree, target)
	if _, err := layout.stack_insert(tree, target, at, content, nest = nest && place_id == 0); err != nil {
		return false
	}
	pane_link_joined(app, w, content, focus)
	return true
}

// The window showing the pane's tab, or the app's window when nothing shows it.
@(private)
pane_link_host :: proc(app: ^App, w: ^Window) -> ^Window {
	if workspace := workspace_find(app, window_link_workspace(w)); workspace != nil {
		if host := window_for_workspace(app, workspace); host != nil {return host}
	}
	return window_primary(app)
}

// The window a tab, workspace or settings choice made here should act in, brought forward.
pane_link_acting_window :: proc(app: ^App, w: ^Window) -> ^Window {
	if !window_linked(w) {return w}
	host := pane_link_host(app, w)
	if host == nil {return w}
	_ = window_activate(app, host)
	return host
}

@(private, require_results)
pane_link_window_create :: proc(
	app: ^App,
	tree: ^layout.Layout,
	slot: layout.Node_Id,
	workspace: ^Workspace,
) -> ^Window {
	view, allocation_error := new(Workspace)
	if allocation_error != nil {return nil}
	tab, reserved := tab_record_reserve(view)
	if !reserved {workspace_destroy(view); return nil}
	if layout.link_view_load(&tab.tree, tree, slot) != nil {
		tab_record_free(tab)
		workspace_destroy(view)
		return nil
	}
	tab_record_commit(app, view, tab)
	w := window_prepare(app, view)
	if w == nil {workspace_destroy(view); return nil}
	// Preparing → Hidden: the window stays off screen until pane_links_sync finds its tab shown.
	w.phase, w.link = .Hidden, Window_Link{workspace = workspace.id}
	window_apply_settings(app, w)
	window_update_title(app, w)
	return w
}

pane_link_toggle :: proc(app: ^App, w: ^Window) {
	if window_linked(w) {pane_link_return_focused(app, w); return}
	if tree := window_tree(w); tree != nil {_ = pane_link_open(app, w, tree.focus)}
}

// Moves the pane at `node` of w's selected tab into a new linked window. A refusal or failure says why in
// a notice and leaves the pane where it was.
@(require_results)
pane_link_open :: proc(app: ^App, w: ^Window, node: layout.Node_Id) -> bool {
	tab := selected_tab(w.workspace)
	if tab == nil {return false}
	tree := window_tree(w)
	content, is_pane := layout.pane_content(&tab.tree, node)
	if !is_pane {return false}
	if !CONTENT_POLICY[content.kind].linkable {
		notify(app, .Info, pane_header_refusal_text(content.kind, .Not_Linkable))
		return false
	}
	focus_leave(app, w)
	defer focus_enter(app, w)
	// A tab of a stack leaves it first, so it alone goes to the new window.
	leaving := pane_tab_take_out(app, w, tree, node, .Longer)
	if !layout.set_linked(tree, leaving, true) {
		if leaving != node {window_relayout(app, w)}
		notify(app, .Info, pane_header_refusal_text(content.kind, .Keeps_One))
		return false
	}
	linked := pane_link_window_create(app, tree, leaving, w.workspace)
	if linked == nil {
		if !layout.set_linked(tree, leaving, false) {log.error("returning the unlinked pane failed")}
		notify(app, .Error, "Could not open a linked window. The pane was preserved.")
		return false
	}
	window_relayout(app, w)
	pane_link_activate(linked)
	layout_state_touch(app)
	return true
}

// The OS asked the window to close. Its host may be closing in the same burst, as the taskbar's Close All
// Windows does in its own order, so the answer waits for pane_links_sync.
pane_link_close_request :: proc(w: ^Window) {
	if link, linked := &w.link.?; linked {link.close = true}
}

// Closing a linked window keeps its panes: they go back to their slot in the tab, arranged as they were.
pane_link_return :: proc(app: ^App, w: ^Window) {
	pane_link_reconcile(app, w)
	home, found := pane_link_locate(app, w)
	if !found {pane_link_end(app, w); return}
	focused := w.focused
	content := pane_link_content(w)
	host := window_for_workspace(app, home.workspace)
	if !layout.set_linked(&home.tab.tree, home.slot, false) {return}
	window_close(app, w)
	layout_state_touch(app)
	if host == nil || selected_tab(home.workspace) != home.tab {return}
	window_relayout(app, host)
	if focused {
		pane_focus(app, host, layout.find_content(&home.tab.tree, content))
		_ = window_activate(app, host)
	}
}

// Returns the focused pane; its neighbours stay in this window. Focus goes with it, as for a whole window.
@(private)
pane_link_return_focused :: proc(app: ^App, w: ^Window) {
	pane_link_reconcile(app, w)
	if layout.pane_count(window_tree(w)) <= 1 {pane_link_return(app, w); return}
	home, found := pane_link_home(app, pane_link_content(w))
	if !found {return}
	focused := w.focused
	tree := &home.tab.tree
	node, returned := layout.link_return_pane(tree, home.node)
	if !returned {
		notify(app, .Error, "Could not return the pane. The layout was preserved.")
		return
	}
	pane_link_reconcile(app, w)
	tab_update_title(app, home.tab)
	host := window_for_workspace(app, home.workspace)
	if host == nil || selected_tab(home.workspace) != home.tab {return}
	window_relayout(app, host)
	if focused {
		pane_focus(app, host, node)
		_ = window_activate(app, host)
	}
}

// The pane is gone. Focus moves first, so Windows does not hand it to another application.
@(private)
pane_link_end :: proc(app: ^App, w: ^Window) {
	if w.focused {
		if host := pane_link_host(app, w); host != nil {_ = window_activate(app, host)}
	}
	window_close(app, w)
}

// Records the workspace that holds a linked window's panes, which a move may have changed.
@(private)
pane_link_track :: proc(w: ^Window, home: Pane_Link_Home) {
	if link, linked := &w.link.?; linked {link.workspace = home.workspace.id}
}

// Activates a linked window once it is on screen: now, or when pane_links_sync next shows it.
pane_link_activate :: proc(w: ^Window) {
	if link, linked := &w.link.?; linked {link.activate = true}
}

// Hidden → Shown.
@(private)
pane_link_show :: proc(app: ^App, w: ^Window, host: ^Window) {
	if platform.window_show_raised(&app.platform, w.id) != .None {
		log.error("showing a linked window failed")
		return
	}
	w.phase, w.dirty = .Shown, true
	link := &w.link.?
	if link.maximize && !activation_suppressed(app) {
		platform.window_maximize(&app.platform, w.id)
		if !link.activate && host != nil {_ = window_activate(app, host)}
	}
	link.maximize = false
}

// Shown → Hidden.
@(private)
pane_link_hide :: proc(app: ^App, w: ^Window, host: ^Window) {
	// Activating restores a minimized window, which would undo the minimize that caused this hide.
	if w.focused && host != nil && !window_minimized(host) {_ = window_activate(app, host)}
	window_overlays_cancel(app, w)
	tooltip_cancel(w)
	if platform.window_hide(&app.platform, w.id) != .None {
		log.error("hiding a linked window failed")
		return
	}
	w.phase = .Hidden
	// A hidden window draws no frames, so nothing would ever stop the cursor blink from waking the loop.
	w.cursor_blink = nil
}

// Once per tick, after every event, so any path that changes what is on screen is covered: a linked window
// is shown exactly while its tab is selected in a workspace a window displays and has room to show.
pane_links_sync :: proc(app: ^App) {
	for i := len(app.windows) - 1; i >= 0; i -= 1 {
		if i >= len(app.windows) {continue}
		w := app.windows[i]
		if !window_linked(w) {continue}
		home, found := pane_link_locate(app, w)
		if !found {pane_link_end(app, w); continue}
		// Closed alone, it returns its panes; closed with its host, as when every window closes, it only
		// hides, so the link lasts into the layout a later quit saves.
		if link := &w.link.?; link.close {
			link.close = false
			if window_for_workspace(app, home.workspace) != nil {pane_link_return(app, w); continue}
		}
		pane_link_reconcile(app, w)
		pane_link_track(w, home)
		host := window_for_workspace(app, home.workspace)
		on_screen := host != nil && window_drawable(host) && selected_tab(home.workspace) == home.tab
		if on_screen && w.phase == .Hidden {
			pane_link_show(app, w, host)
		} else if !on_screen && w.phase == .Shown {
			pane_link_hide(app, w, pane_link_host(app, w))
		}
		if link := &w.link.?; link.activate && w.phase == .Shown {
			link.activate = false
			_ = window_activate(app, w)
		}
	}
}

pane_link_title_draw :: proc(app: ^App, w: ^Window) -> render.Build_Status {
	tab := selected_tab(w.workspace)
	if tab == nil {return .Ok}
	inset := ui.SPACE_3 * w.scale
	bar := ui.TITLE_BAR_HEIGHT * w.scale
	return ui.draw_text(
		&w.ui_text,
		&w.list,
		tab.title,
		inset,
		(bar - w.ui_text.line_height) / 2 + w.ui_text.ascent,
		app.theme.text,
		max(1, f32(w.width) - ui.CAPTION_WIDTH * w.scale - 2 * inset),
	)
}

// Brings back a linked slot from saved layout, hidden until pane_links_sync decides otherwise. A window
// that cannot open leaves its panes in the tab, which loses nothing.
pane_link_restore :: proc(
	app: ^App,
	workspace: ^Workspace,
	tab: ^Tab,
	node: layout.Node_Id,
	saved_window: []Saved_Window,
) {
	w := pane_link_window_create(app, &tab.tree, node, workspace)
	if w == nil {
		if !layout.set_linked(&tab.tree, node, false) {log.error("returning a saved linked pane failed")}
		return
	}
	if len(saved_window) == 0 {return}
	saved := saved_window[0]
	placement := platform.Window_Placement{saved.left, saved.top, saved.right, saved.bottom, saved.maximized}
	if placement.right <= placement.left || placement.bottom <= placement.top {return}
	if platform.window_set_placement(&app.platform, w.id, placement) != .None {
		log.error("restoring a linked window's placement failed")
		return
	}
	if link, linked := &w.link.?; linked {link.maximize = placement.maximized}
	// A size that cannot be read leaves the window at the size it last knew.
	_ = window_sync_placement(app, w)
}
