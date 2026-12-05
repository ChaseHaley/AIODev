package main

import "aio:layout"

Workspace_Pane :: struct {
	tab:     int,
	node:    layout.Node_Id,
	content: layout.Content,
	session: ^Session_Entry,
	// The program status the pane reports (content_status): its session for a Terminal pane, a Neovim
	// pane's own; nil for other content.
	status:  ^Session_Entry,
}

Workspace_Pane_Counts :: struct {
	tabs, panes, sessions: int,
}

// Which panes a walk yields. The Terminal/other content rule lives here, so callers ask for
// the panes they act on instead of deciding what a pane is.
Workspace_Pane_Scope :: enum {
	All,
	Sessions,
	Other,
	// The panes that report program status: content_reports_status.
	Status,
}

Workspace_Pane_Walk :: struct {
	app:       ^App,
	workspace: ^Workspace,
	tree:      ^layout.Layout,
	tab:       int,
	node:      int,
	scope:     Workspace_Pane_Scope,
}

@(private)
pane_scope_includes :: proc(scope: Workspace_Pane_Scope, kind: layout.Content_Kind) -> bool {
	switch scope {
	case .All:
		return true
	case .Sessions:
		return pane_owns_session(kind)
	case .Other:
		return !pane_owns_session(kind)
	case .Status:
		return content_reports_status(kind)
	}
	return false
}

workspace_session_for_content :: proc(app: ^App, content: layout.Content) -> ^Session_Entry {
	if app == nil || !pane_owns_session(content.kind) {return nil}
	return session_find(app, content.id)
}

workspace_panes :: proc(app: ^App, workspace: ^Workspace) -> Workspace_Pane_Walk {
	return {app = app, workspace = workspace, scope = .All}
}

workspace_session_panes :: proc(app: ^App, workspace: ^Workspace) -> Workspace_Pane_Walk {
	return {app = app, workspace = workspace, scope = .Sessions}
}

workspace_status_panes :: proc(app: ^App, workspace: ^Workspace) -> Workspace_Pane_Walk {
	return {app = app, workspace = workspace, scope = .Status}
}

workspace_other_panes :: proc(app: ^App, workspace: ^Workspace) -> Workspace_Pane_Walk {
	return {app = app, workspace = workspace, scope = .Other}
}

tab_status_panes :: proc(app: ^App, tree: ^layout.Layout, tab: int) -> Workspace_Pane_Walk {
	return {app = app, tree = tree, tab = tab, scope = .Status}
}

tab_session_panes :: proc(
	app: ^App,
	tree: ^layout.Layout,
	tab: int,
) -> Workspace_Pane_Walk {
	return {app = app, tree = tree, tab = tab, scope = .Sessions}
}

workspace_tab_panes :: proc(
	app: ^App,
	tree: ^layout.Layout,
	tab: int,
) -> Workspace_Pane_Walk {
	return {app = app, tree = tree, tab = tab, scope = .All}
}

tab_other_panes :: proc(
	app: ^App,
	tree: ^layout.Layout,
	tab: int,
) -> Workspace_Pane_Walk {
	return {app = app, tree = tree, tab = tab, scope = .Other}
}

@(require_results)
workspace_pane_next :: proc(walk: ^Workspace_Pane_Walk) -> (pane: Workspace_Pane, ok: bool) {
	for {
		if walk.tree == nil {
			if walk.workspace == nil || walk.tab >= len(walk.workspace.tabs) {return {}, false}
			walk.tree = &walk.workspace.tabs[walk.tab].tree
			walk.node = 0
		}
		for walk.node < len(walk.tree.nodes) {
			node_id := layout.Node_Id(walk.node)
			walk.node += 1
			content, is_pane := layout.pane_content(walk.tree, node_id)
			if !is_pane || !pane_scope_includes(walk.scope, content.kind) {continue}
			session := workspace_session_for_content(walk.app, content)
			return Workspace_Pane{
				tab = walk.tab,
				node = node_id,
				content = content,
				session = session,
				status = content_status(walk.app, content, session),
			}, true
		}
		if walk.workspace == nil {return {}, false}
		walk.tab += 1
		walk.tree = nil
	}
}

@(require_results)
workspace_pane_counts :: proc(workspace: ^Workspace) -> Workspace_Pane_Counts {
	counts := Workspace_Pane_Counts{tabs = len(workspace.tabs)}
	walk := workspace_panes(nil, workspace)
	for pane, ok := workspace_pane_next(&walk); ok; pane, ok = workspace_pane_next(&walk) {
		counts.panes += 1
		if pane_owns_session(pane.content.kind) {counts.sessions += 1}
	}
	return counts
}

@(require_results)
tab_pane_count :: proc(tab: ^Tab) -> int {
	return layout.pane_count(&tab.tree)
}

@(require_results)
workspace_first_session :: proc(
	app: ^App,
	workspace: ^Workspace,
	session: u32,
) -> (Workspace_Pane, bool) {
	walk := workspace_session_panes(app, workspace)
	for pane, ok := workspace_pane_next(&walk); ok; pane, ok = workspace_pane_next(&walk) {
		if pane.content.id == session {return pane, true}
	}
	return {}, false
}

@(require_results)
workspace_pane_at :: proc(
	app: ^App,
	workspace: ^Workspace,
	tab: int,
	node: layout.Node_Id,
) -> (Workspace_Pane, bool) {
	if workspace == nil || tab < 0 || tab >= len(workspace.tabs) {return {}, false}
	content, ok := layout.pane_content(&workspace.tabs[tab].tree, node)
	if !ok {return {}, false}
	session := workspace_session_for_content(app, content)
	return Workspace_Pane{
		tab = tab,
		node = node,
		content = content,
		session = session,
		status = content_status(app, content, session),
	}, true
}

@(require_results)
workspace_session_pane_at :: proc(
	app: ^App,
	workspace: ^Workspace,
	tab: int,
	node: layout.Node_Id,
) -> (Workspace_Pane, bool) {
	pane, ok := workspace_pane_at(app, workspace, tab, node)
	if !ok || !pane_owns_session(pane.content.kind) {return {}, false}
	return pane, true
}

@(require_results)
workspace_has_content :: proc(workspace: ^Workspace, content: layout.Content) -> bool {
	return workspace_content_search(workspace, content, nil)
}

// Whether `content` is shown outside `excluded`, which is how a pane move detects a duplicate
// of content that may appear only once in a workspace.
@(require_results)
workspace_content_outside_tab :: proc(
	workspace: ^Workspace,
	content: layout.Content,
	excluded: ^Tab,
) -> bool {
	return workspace_content_search(workspace, content, excluded)
}

@(private = "file", require_results)
workspace_content_search :: proc(workspace: ^Workspace, content: layout.Content, excluded: ^Tab) -> bool {
	if workspace == nil {return false}
	for tab in workspace.tabs {
		if tab == excluded {continue}
		if layout.find_content(&tab.tree, content) != layout.INVALID_NODE {return true}
	}
	return false
}

@(require_results)
workspace_focused_session_pane :: proc(
	app: ^App,
	workspace: ^Workspace,
	tab: int,
) -> (Workspace_Pane, bool) {
	if workspace == nil || tab < 0 || tab >= len(workspace.tabs) {return {}, false}
	focus := workspace.tabs[tab].tree.focus
	return workspace_session_pane_at(app, workspace, tab, focus)
}
