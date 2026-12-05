package main

import "cosmos:host"

// Removes `workspace` from the app for good: windows play its deletion where it was, its sessions close,
// and the pickers and the saved layout follow. A provisional preview retires quietly. `actor` is the
// window the deletion was asked from; see workspace_overview_deleted.
@(private)
workspace_retire :: proc(app: ^App, workspace: ^Workspace, actor: ^Window = nil) {
	listed := workspace_listed(workspace)
	if listed {workspace_overview_deleted(app, workspace, actor)}
	walk := workspace_session_panes(app, workspace)
	for pane, ok := workspace_pane_next(&walk); ok; pane, ok = workspace_pane_next(&walk) {
		session_close(app, pane.content.id)
	}
	for current, i in app.workspaces {
		if current == workspace {ordered_remove(&app.workspaces, i); break}
	}
	if listed {
		for tab in workspace.tabs {
			app_event_push(app, .Tab_Closed, Event_Tab{tab.id, workspace.id})
		}
		app_event_push(app, .Workspace_Deleted, Event_Workspace{workspace.id})
	}
	workspace_destroy(workspace)
	if listed {
		workspace_mutation_finish(app, nil, {.Names})
	} else {
		workspace_pickers_refresh(app)
	}
}

// Group closes and pane transfers finish using the source before retiring its last tab's workspace.
workspace_close_empty :: proc(app: ^App, workspace: ^Workspace, replace_window := true) {
	if !workspace_listed(workspace) || len(workspace.tabs) != 0 {return}
	owner := window_for_workspace(app, workspace)
	if owner != nil {
		destination := replace_window ? workspace_replacement(app, workspace) : nil
		if !replace_window {
			window_close(app, owner)
		} else if destination != nil {
			if !workspace_select(app, owner, destination) {
				notify(app, .Error, "Could not display the remaining workspace. Reopen it from the tray.")
				window_close(app, owner)
			}
		} else {
			walk := workspace_walk(app)
			for candidate, ok := workspace_walk_next(&walk); ok; candidate, ok = workspace_walk_next(&walk) {
				if candidate == workspace {continue}
				if other := window_for_workspace(app, candidate); other != nil {
					if !window_activate(app, other) {
						notify(app, .Error, "Could not focus the remaining workspace window.")
					}
					break
				}
			}
			window_close(app, owner)
		}
		if window_for_workspace(app, workspace) != nil {return}
	}
	workspace_retire(app, workspace)
	walk := workspace_walk(app)
	if _, any := workspace_walk_next(&walk); any {return}
	host.quit(&app.run)
}
