package main

// A picker row, selection or deletion may act on a workspace only after its record is live, it
// has stopped borrowing a preview runtime and its owning window has finished preparing.
@(require_results)
workspace_eligible :: proc(app: ^App, workspace: ^Workspace) -> bool {
	if !workspace_registered(app, workspace) || workspace.provisional {return false}
	owner := window_for_workspace(app, workspace)
	return owner == nil || owner.phase != .Preparing
}

// Editing stored workspace data is not a display action, so it needs only the live record.
@(require_results)
workspace_registered :: proc(app: ^App, workspace: ^Workspace) -> bool {
	return workspace != nil && workspace_find(app, workspace.id) == workspace
}

// Walks the eligible workspaces in list order, from `start` and wrapping after the last, so a walk meets
// each workspace once and a caller starting past its subject sees the list as a ring.
Workspace_Walk :: struct {
	app:   ^App,
	index: int,
	left:  int,
}

@(require_results)
workspace_walk :: proc(app: ^App, start := 0) -> Workspace_Walk {
	index := 0
	if len(app.workspaces) > 0 {index = start % len(app.workspaces)}
	return {app = app, index = index, left = len(app.workspaces)}
}

// Advances to the next eligible workspace. Returns false when the walk has met every workspace.
@(require_results)
workspace_walk_next :: proc(walk: ^Workspace_Walk) -> (workspace: ^Workspace, ok: bool) {
	for walk.left > 0 {
		candidate := walk.app.workspaces[walk.index]
		walk.index = (walk.index + 1) % len(walk.app.workspaces)
		walk.left -= 1
		if workspace_eligible(walk.app, candidate) {return candidate, true}
	}
	return nil, false
}
