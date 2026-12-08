package main

import "cosmos:colour"
import "aio:layout"
import "aio:neovim"
import "cosmos:render"
import "aio:turns"
import "aio:views"
import "cosmos:ui"
import "core:hash"
import "core:log"
import "core:os"
import "core:strings"

// Focus mode of the Agent changes pane (WORK-550): one changed file at a time in the pane's own Neovim, its
// before side read-only beside its after side in Neovim's diff mode, under the pane's header row and beside
// the shown files' list. The after side is the work tree's file whenever it is that file, so it is edited,
// written and checked by the user's own Neovim setup; otherwise it is a read-only snapshot. The Neovim
// starts the first time Focus mode opens and runs until the pane closes, so moving between files keeps its
// language servers warm. The worker reads each file's sides (Job_Sides); this file sends them to Neovim,
// follows new results, and routes the keyboard and the pointer between the pane's controls and Neovim.

Changes_Focus :: struct {
	// Focus mode shows; the overview keeps its scroll and folds meanwhile.
	active:         bool,
	// The file Neovim shows, by the path the diff names it, owned; "" before the first.
	path:           string,
	// The selection the file was picked in: a new result of the same selection keeps the file even when it
	// leaves the diff, and a new selection moves on to its first file.
	picked:         Changes_Focus_From,
	// The pane's own Neovim (its Neovim_Pane.host is this pane), 0 until Focus mode first opens.
	neovim:         u32,
	// The read of the sides asked for last, and what it asked for; an older answer is stale.
	request:        u64,
	asked:          Changes_Sides_Key,
	// Whether that read asks for the before side's text, else Neovim keeps the one it shows.
	read_before:    bool,
	// The work tree's file, absolute; the after side's first changed line, where the cursor goes with
	// the next show when `jump`.
	file:           string,
	line:           int,
	jump:           bool,
	// An answer that came before Neovim started, shown once it has.
	waiting:        Maybe(Result_Sides),
	// What Neovim shows: the path and the before side's blob, owned, and whether the after side is a
	// read-only snapshot.
	shown_path:     string,
	shown_before:   turns.Oid,
	snapshot:       bool,
	// The user asked for the work tree's file in place of the snapshot, until another file is picked.
	current:        bool,
	// The work tree's file existed when the sides were shown, so it can take the snapshot's place.
	exists:         bool,
	// The file list at the left is hidden.
	sidebar_hidden: bool,
}

// What a file's sides depend on: a new result that leaves them the same asks Neovim only to reload the
// file. The strings are owned.
Changes_Sides_Key :: struct {
	path, worktree, place: string,
	before, after:         turns.Oid,
	disk:                  Sides_Disk,
	turn_scope:            bool,
}

// The source, selected turns and work tree a result shows.
Changes_Focus_From :: struct {
	scope:       views.Changes_Scope,
	first, last: u64,
	worktree:    u64,
}

@(private)
changes_sides_key_delete :: proc(key: ^Changes_Sides_Key) {
	delete(key.path)
	delete(key.worktree)
	delete(key.place)
	delete(key.before)
	delete(key.after)
	key^ = {}
}

@(private = "file")
changes_focus_waiting_drop :: proc(focus: ^Changes_Focus) {
	if waiting, ok := focus.waiting.?; ok {
		result: Turn_Result = waiting
		turn_result_destroy(&result)
	}
	focus.waiting = nil
}

// Frees what Focus mode owns. Its Neovim is the caller's: changes_pane_destroy ends it with the pane.
changes_focus_free :: proc(focus: ^Changes_Focus) {
	changes_focus_waiting_drop(focus)
	changes_sides_key_delete(&focus.asked)
	delete(focus.path)
	delete(focus.file)
	delete(focus.shown_path)
	delete(focus.shown_before)
	focus^ = {}
}

// The Neovim of pane `id`'s Focus mode, nil before it first opens.
@(require_results)
changes_focus_neovim :: proc(app: ^App, id: u32) -> ^Neovim_Pane {
	pane := changes_find(app, id)
	if pane == nil || pane.focus.neovim == 0 {return nil}
	return neovim_find(app, pane.focus.neovim)
}

// Whether the pane's typing goes to its Neovim: Focus mode shows and no popover of the pane has the keys.
@(require_results)
changes_focus_typing :: proc(pane: ^Changes_Pane) -> bool {
	s := &pane.state
	if pane.comments.editing >= 0 {return false}
	if pane.git.active && (pane.git.transient != .None || pane.git.sidebar_focused) {return false}
	return pane.focus.active && !s.panel_open && !s.files_open && !s.tools_open && !s.filter_open
}

@(private = "file", require_results)
changes_focus_from :: proc(pane: ^Changes_Pane) -> Changes_Focus_From {
	model, view := &pane.model, &pane.model.view
	from := Changes_Focus_From{scope = model.shown}
	if view.first >= 0 && view.last >= view.first && view.last < len(model.row_ids) {
		from.first, from.last = model.row_ids[view.first], model.row_ids[view.last]
	}
	worktree := changes_worktree(pane)
	from.worktree = hash.fnv64a(transmute([]u8)worktree)
	return from
}

// The index of the result's file with the path the diff names it by, -1 when it has none.
@(private = "file", require_results)
changes_focus_find :: proc(pane: ^Changes_Pane, path: string) -> int {
	if path == "" {return -1}
	for file, i in pane.model.diff.files {
		if views.changes_file_path(file) == path {return i}
	}
	return -1
}

// The after side's first changed line: an added line's, else where the first hunk starts; 1 for a file
// without hunks.
@(require_results)
changes_first_line :: proc(file: turns.Diff_File) -> int {
	if len(file.hunks) == 0 {return 1}
	hunk := &file.hunks[0]
	for line in hunk.lines {
		if line.kind == .Added {return max(int(line.new_line), 1)}
	}
	return max(int(hunk.new_start), 1)
}

// Opens Focus mode on shown file `index`, or on the file it shows when Focus mode is already open; a
// file picked again goes back to its first change and to its snapshot.
changes_focus_open :: proc(app: ^App, w: ^Window, pane: ^Changes_Pane, index: int) {
	view := &pane.model.view
	if index < 0 || index >= len(view.files) || view.files[index].binary {return}
	focus := &pane.focus
	if !focus.active {
		changes_popovers_close(app, w, pane, .Panel)
		changes_panel_close(w, pane)
		changes_editor_close(app, pane, true)
		changes_labels_close(pane)
	}
	path := views.changes_file_path(view.files[index])
	if path != focus.path {
		cloned := strings.clone(path)
		delete(focus.path)
		focus.path = cloned
	}
	focus.active, focus.jump, focus.current = true, true, false
	focus.picked = changes_focus_from(pane)
	if changes_focus_ensure(app, pane) == nil {notify(app, .Error, "Could not open Neovim.")}
	changes_focus_sync(app, pane)
	changes_focus_reveal_row(app, w, pane)
	// Neovim has the keyboard now; it hears the pane's focus as a Neovim pane does.
	neovim_focus_changed(app, {.Changes, pane.id}, w.focused)
	w.dirty = true
}

// Leaves Focus mode for the overview, scrolled to the file Neovim showed. Neovim keeps running.
changes_focus_close :: proc(app: ^App, w: ^Window, pane: ^Changes_Pane) {
	if !pane.focus.active {return}
	pane.focus.active = false
	if np := changes_focus_neovim(app, pane.id); np != nil && np.started && !np.exited {
		if neovim.set_focus(&np.client, false) != .None {log.warn("telling Neovim it lost the focus failed")}
	}
	view := &pane.model.view
	for file, i in view.files {
		if views.changes_file_path(file) != pane.focus.path {continue}
		changes_scroll_to_file(app, w, pane, i)
		break
	}
	w.dirty = true
}

// Shows Focus mode again, for a question its Neovim asks.
changes_focus_reveal :: proc(app: ^App, id: u32) {
	pane := changes_find(app, id)
	if pane == nil {return}
	pane.focus.active = true
	mark_all_dirty(app)
}

// The pane's Neovim, made the first time Focus mode opens; a Neovim that quit is replaced. It starts once
// the pane draws it, at the size it is drawn.
@(private)
changes_focus_ensure :: proc(app: ^App, pane: ^Changes_Pane) -> ^Neovim_Pane {
	focus := &pane.focus
	if np := changes_focus_neovim(app, pane.id); np != nil {
		if !np.exited || np.message != "" {return np}
		neovim_pane_remove(app, np.id)
	}
	focus.neovim = 0
	directory := changes_worktree(pane)
	if directory == "" {directory = pane.directory}
	np := neovim_pane_create(app, "", directory, changes_host = pane.id)
	if np == nil {return nil}
	focus.neovim = np.id
	// A new Neovim shows nothing yet.
	delete(focus.shown_path)
	delete(focus.shown_before)
	focus.shown_path, focus.shown_before = "", ""
	changes_sides_key_delete(&focus.asked)
	return np
}

// Where the file at `index` of the result is: its work tree and its path there. A turn diff names the
// work tree of each file; a git diff is of one work tree.
@(private = "file")
changes_file_place :: proc(pane: ^Changes_Pane, index: int) -> (worktree, path: string) {
	model := &pane.model
	if index < 0 || index >= len(model.diff.files) {return}
	path = views.changes_file_path(model.diff.files[index])
	#partial switch result in model.content {
	case Result_Query:
		if index < len(result.places) && result.places[index].worktree != "" {
			return result.places[index].worktree, result.places[index].path
		}
		return result.worktree, path
	case Result_Plain:
		return result.worktree, path
	}
	return
}

// The absolute path of shown file `index` in its work tree; "" until a read has answered.
@(require_results)
changes_file_absolute :: proc(pane: ^Changes_Pane, index: int) -> string {
	view := &pane.model.view
	if index < 0 || index >= len(view.files) || index >= len(pane.model.file_index) {return ""}
	worktree, path := changes_file_place(pane, pane.model.file_index[index])
	if worktree == "" {return ""}
	return strings.concatenate({worktree, "/", path}, context.temp_allocator)
}

// Asks for what Neovim should show now: the sides of the focused file, read again when the result changed
// them. A result that leaves them as they are only has Neovim reload the file, which it does while the
// buffer has no unsaved changes. When the file left the diff, a new selection moves on to its first file
// and the same selection keeps it.
changes_focus_sync :: proc(app: ^App, pane: ^Changes_Pane) {
	focus := &pane.focus
	if !focus.active {return}
	if pane.git.active {
		if pane.git.selected_commit != "" {return}
		if !views.changes_scope_turns(pane.scope) && pane.git.selected_path != "" {
			changes_focus_checktime(app, pane)
			return
		}
	}
	model := &pane.model
	index := changes_focus_find(pane, focus.path)
	if index < 0 {
		from := changes_focus_from(pane)
		first := -1
		for file, i in model.diff.files {
			if !file.binary {
				first = i
				break
			}
		}
		if from == focus.picked || first < 0 {
			changes_focus_checktime(app, pane)
			return
		}
		focus.picked = from
		cloned := strings.clone(views.changes_file_path(model.diff.files[first]))
		delete(focus.path)
		focus.path, focus.jump, focus.current = cloned, true, false
		index = first
	}
	if pane.git.active && views.changes_scope_turns(pane.scope) {
		pane.git.selected_kind = .Turn_File
		if pane.git.selected_path != focus.path {
			delete(pane.git.selected_path)
			pane.git.selected_path = strings.clone(focus.path)
		}
	}
	file := model.diff.files[index]
	worktree, place := changes_file_place(pane, index)
	disk := Sides_Disk.Compare
	working_diff := pane.git.selected_commit == "" && (model.shown == .Uncommitted || model.shown == .Unstaged)
	if focus.current || working_diff {disk = .Always}
	key := Changes_Sides_Key {
		path       = focus.path,
		worktree   = worktree,
		place      = place,
		before     = file.old_oid,
		after      = file.new_oid,
		disk       = disk,
		turn_scope = views.changes_scope_turns(model.shown),
	}
	asked := &focus.asked
	same := key.path == asked.path && key.worktree == asked.worktree && key.place == asked.place &&
		key.before == asked.before && key.after == asked.after && key.disk == asked.disk &&
		key.turn_scope == asked.turn_scope
	if same && !focus.jump {
		changes_focus_checktime(app, pane)
		return
	}
	changes_sides_key_delete(asked)
	asked^ = {
		path       = strings.clone(key.path),
		worktree   = strings.clone(key.worktree),
		place      = strings.clone(key.place),
		before     = strings.clone(key.before),
		after      = strings.clone(key.after),
		disk       = key.disk,
		turn_scope = key.turn_scope,
	}
	focus.read_before = focus.shown_path != key.path || focus.shown_before != key.before
	full := strings.concatenate({worktree, "/", place})
	delete(focus.file)
	focus.file = full
	focus.line = changes_first_line(file)
	focus.request += 1
	job := Job_Sides {
		pane        = pane.id,
		request     = focus.request,
		directory   = pane.directory,
		turn_scope  = key.turn_scope,
		worktree    = worktree,
		path        = place,
		before      = key.before,
		after       = key.after,
		disk        = disk,
		read_before = focus.read_before,
	}
	if !turn_post(app, job) {notify(app, .Error, "Could not read the file for Neovim.")}
}

// Has Neovim reload the work tree's file the after side is, when it changed on disk and has no unsaved
// changes.
@(private = "file")
changes_focus_checktime :: proc(app: ^App, pane: ^Changes_Pane) {
	np := changes_focus_neovim(app, pane.id)
	if np == nil || !np.started || np.exited || pane.focus.snapshot {return}
	if neovim.diff_checktime(&np.client) != .None {log.warn("asking Neovim to reload the file failed")}
}

// The worker read a file's sides. An answer for a pane that left Focus mode, or that has asked again
// since, is dropped.
changes_focus_sides :: proc(app: ^App, result: Turn_Result) {
	result := result
	sides, ok := result.(Result_Sides)
	pane := changes_find(app, sides.pane) if ok else nil
	if pane == nil || !pane.focus.active || sides.request != pane.focus.request {
		turn_result_destroy(&result)
		return
	}
	if sides.error != .None {
		log.errorf("reading a file's sides for Neovim failed: %v", sides.error)
		notify(app, .Error, "Could not read the file for Neovim.")
		turn_result_destroy(&result)
		return
	}
	changes_focus_waiting_drop(&pane.focus)
	pane.focus.waiting = sides
	changes_focus_apply(app, pane)
}

// Sends the waiting answer to Neovim once it runs.
@(private = "file")
changes_focus_apply :: proc(app: ^App, pane: ^Changes_Pane) {
	focus := &pane.focus
	sides, waiting := focus.waiting.?
	if !waiting {return}
	np := changes_focus_neovim(app, pane.id)
	if np == nil || !np.started || np.exited {return}
	show := neovim.Diff_Show {
		path        = focus.asked.path,
		before      = sides.before,
		keep_before = !focus.read_before,
		after       = sides.after,
		line        = focus.jump ? focus.line : 0,
	}
	if sides.on_disk {show.file = focus.file}
	if neovim.diff_show(&np.client, show) != .None {
		log.warn("sending the file to Neovim failed")
		return
	}
	if focus.shown_path != focus.asked.path {
		cloned := strings.clone(focus.asked.path)
		delete(focus.shown_path)
		focus.shown_path = cloned
	}
	if focus.shown_before != focus.asked.before {
		cloned := strings.clone(focus.asked.before)
		delete(focus.shown_before)
		focus.shown_before = cloned
	}
	focus.snapshot, focus.jump = !sides.on_disk, false
	focus.exists = os.is_file(focus.file)
	changes_focus_waiting_drop(focus)
	changes_focus_sync_notes(app, pane)
	mark_all_dirty(app)
}

// Sends all saved review notes for the currently displayed file to Focus mode's Neovim so diff.lua
// draws gutter signs and compact virtual lines right under the annotated lines.
changes_focus_sync_notes :: proc(app: ^App, pane: ^Changes_Pane) {
	if !pane.focus.active || pane.focus.shown_path == "" {return}
	np := changes_focus_neovim(app, pane.id)
	if np == nil || !np.started || np.exited {return}
	notes := make([dynamic]neovim.Diff_Note, 0, len(pane.comments.items), context.temp_allocator)
	for item, i in pane.comments.items {
		if item.path != pane.focus.shown_path {continue}
		kind := "comment"
		switch item.kind {
		case .Comment: kind = "comment"
		case .Delete:  kind = "delete"
		case .Label:   kind = "label"
		}
		append(&notes, neovim.Diff_Note {
			id    = i + 1,
			old   = item.side == .Old,
			first = item.first,
			last  = item.last,
			kind  = kind,
			label = item.label_name,
			text  = item.text,
		})
	}
	if neovim.diff_notes_set(&np.client, notes[:]) != .None {
		log.warn("syncing review notes to Neovim failed")
	}
}

// Asks Focus mode's Neovim to capture the active visual selection or cursor line and open the D-100 editor.
changes_focus_request_annotate :: proc(app: ^App, pane: ^Changes_Pane) {
	if !pane.focus.active {return}
	np := changes_focus_neovim(app, pane.id)
	if np == nil || !np.started || np.exited {return}
	if neovim.diff_annotate_request(&np.client) != .None {
		log.warn("requesting Neovim annotation failed")
	}
}

// Jumps Focus mode's Neovim cursor to `line` on the before (`old`) or after side.
changes_focus_goto :: proc(app: ^App, pane: ^Changes_Pane, old: bool, line: i32) {
	if !pane.focus.active {return}
	np := changes_focus_neovim(app, pane.id)
	if np == nil || !np.started || np.exited {return}
	if neovim.diff_goto(&np.client, old, line) != .None {
		log.warn("moving Neovim cursor to note line failed")
	}
}

// The pane's Neovim had news: it drew, or quit. Its program status and title are not the pane's.
changes_focus_polled :: proc(app: ^App, np: ^Neovim_Pane, polled: neovim.Poll) {
	if polled.status {clear(&np.client.status)}
	content := layout.Content{.Changes, np.host}
	if polled.flushed || polled.buffer_changed {
		for w in app.windows {
			for shown in w.panes {if shown.content == content {w.dirty = true}}
		}
	}
	if polled.diff_annotate {
		if pane := changes_find(app, np.host); pane != nil {
			a := &np.client.diff.annotate
			changes_comments_neovim_open(app, pane, a.path, a.old, a.first, a.last, a.quote, a.raw)
			mark_all_dirty(app)
		}
	}
	if polled.quit_cancelled {np.closing = false}
	if !polled.exited {return}
	np.exited = true
	mark_all_dirty(app)
	pane := changes_find(app, np.host)
	if pane == nil {return}
	// Neovim quit (`:q`): the pane shows the overview, and Focus mode starts a new Neovim next time. A
	// close that waited on Neovim's question closes the pane now.
	pane.focus.active = false
	if !np.closing {return}
	for workspace in app.workspaces {
		if workspace.provisional {continue}
		for tab, index in workspace.tabs {
			node := layout.find_content(&tab.tree, content)
			if node == layout.INVALID_NODE {continue}
			pane_close_at(app, workspace, index, node)
			return
		}
	}
}

// Toggles the file list at the left.
changes_focus_sidebar_toggle :: proc(app: ^App, w: ^Window, pane: ^Changes_Pane) {
	pane.focus.sidebar_hidden = !pane.focus.sidebar_hidden
	if !pane.focus.sidebar_hidden {changes_focus_reveal_row(app, w, pane)}
	w.dirty = true
}

// The bar's button: the work tree's file takes the snapshot's place, or the snapshot comes back.
changes_focus_current_toggle :: proc(app: ^App, pane: ^Changes_Pane) {
	focus := &pane.focus
	focus.current = !focus.current
	if pane.git.active {
		if pane.git.selected_commit != "" {
			changes_git_reopen_commit_file(app, pane)
			return
		}
		if !views.changes_scope_turns(pane.scope) && pane.git.selected_path != "" {
			changes_git_open_sides(app, pane, pane.git.selected_kind, pane.git.selected_path, true)
			return
		}
	}
	changes_focus_sync(app, pane)
}

// The header row's Neovim toggle: back to the overview, or Focus mode on the file at the top of the diff.
changes_focus_toggle :: proc(app: ^App, w: ^Window, pane: ^Changes_Pane) {
	if pane.focus.active {
		changes_focus_close(app, w, pane)
		return
	}
	if pane.git.active && pane.git.selected_commit == "" && neovim_installed(app) {
		pane.focus.active = true
		if changes_focus_ensure(app, pane) != nil {
			if pane.git.selected_path != "" {
				changes_git_open_sides(app, pane, pane.git.selected_kind, pane.git.selected_path)
			} else {
				changes_git_select_first(app, pane)
			}
		}
		w.dirty = true
		return
	}
	view := &pane.model.view
	index := -1
	if shown, found := changes_pane_rect(w, pane.id); found {
		_ = changes_geometry_of(app, w, pane, shown)
		index = views.changes_top_file(&pane.state, view)
	}
	if index < 0 || index >= len(view.files) || view.files[index].binary {
		index = views.changes_focusable_file(view)
	}
	changes_focus_open(app, w, pane, index)
}

// Keeps the focused file's row in the list's view, in the first window that shows the pane.
@(private = "file")
changes_focus_reveal_row :: proc(app: ^App, w: ^Window, pane: ^Changes_Pane) {
	shown, found := changes_pane_rect(w, pane.id)
	if !found {return}
	g := changes_geometry_of(app, w, pane, shown)
	_ = views.changes_sidebar_reveal(&pane.state, g, &pane.model.view, pane.model.view.focus_file)
}

// The bar's buttons: the work tree's file takes the read-only side's place, or gives it back.
@(private = "file")
CHANGES_FOCUS_EDIT_LABEL :: "Edit current file"
@(private = "file")
CHANGES_FOCUS_BACK_LABEL :: "Show read-only version"

// What the view shows of Focus mode: the mode, the list, the file and the bar's note and button.
changes_focus_view :: proc(pane: ^Changes_Pane) {
	focus, model, view := &pane.focus, &pane.model, &pane.model.view
	view.focus = focus.active
	view.sidebar = !focus.sidebar_hidden
	view.file_rows, view.file_index, view.rows_serial = model.file_rows, model.file_index, model.file_serial
	view.focus_file = -1
	for file, i in view.files {
		if views.changes_file_path(file) == focus.path {
			view.focus_file = i
			break
		}
	}
	view.focus_note, view.focus_action = "", ""
	if !focus.active || focus.shown_path == "" {return}
	missing :: "Read-only: the file no longer exists"
	switch {
	case focus.current:
		view.focus_note = focus.exists ? "The current file, in place of the read-only version" : missing
		view.focus_action = CHANGES_FOCUS_BACK_LABEL
	case !focus.snapshot:
	case !focus.exists:
		view.focus_note = missing
	case model.shown == .Staged || (pane.git.active && pane.git.selected_kind == .Staged_File):
		view.focus_note = "Read-only: the staged version, which differs from the file"
		view.focus_action = CHANGES_FOCUS_EDIT_LABEL
	case pane.git.active && pane.git.selected_commit != "":
		view.focus_note = "Read-only: commit snapshot"
		view.focus_action = CHANGES_FOCUS_EDIT_LABEL
	case:
		view.focus_note = "Read-only: the file has changed since these turns"
		view.focus_action = CHANGES_FOCUS_EDIT_LABEL
	}
}

// The box Neovim's grid fits in the viewport, inside the padding a Neovim pane gives it, in cells of the
// diff's text size.
@(private = "file")
changes_focus_box :: proc(app: ^App, w: ^Window, viewport: render.Rect) -> Pane_Box {
	rect := layout.Rect{viewport.x, viewport.y, viewport.width, viewport.height}
	return pane_box(w.diff_metrics, rect, {padding = neovim_insets(app, w).padding})
}

// The pane's Neovim under (x, y) and where its grid is drawn, while Focus mode shows it there and no
// popover of the pane covers it; nil anywhere else.
changes_focus_viewport_at :: proc(
	app: ^App,
	w: ^Window,
	shown: layout.Pane_Rect,
	x, y: f32,
) -> (
	np: ^Neovim_Pane,
	origin: [2]f32,
) {
	pane := changes_find(app, shown.content.id)
	if pane == nil || !changes_focus_typing(pane) {return}
	g := changes_geometry_of(app, w, pane, shown)
	if !render.rect_contains(g.viewport, x, y) {return}
	found := changes_focus_neovim(app, pane.id)
	if found == nil || !found.started || found.exited {return}
	return found, changes_focus_box(app, w, g.viewport).origin
}

// Draws Neovim in the viewport, fitting it there first and starting it the first time; the rest of the
// pane draws over it. A Neovim that could not start says why.
changes_focus_draw :: proc(
	app: ^App,
	w: ^Window,
	pane: ^Changes_Pane,
	shown: layout.Pane_Rect,
	g: views.Changes_Geometry,
	blinking: ^bool,
) -> render.Build_Status {
	np := changes_focus_neovim(app, pane.id)
	viewport := g.viewport
	if np == nil || viewport.width < 1 || viewport.height < 1 {return .Ok}
	if np.exited {
		if np.message == "" {return .Ok}
		return views.pane_message_draw(&w.list, &w.ui_text, app.theme, viewport, np.message, w.scale, 0)
	}
	box := changes_focus_box(app, w, viewport)
	if !np.started {
		neovim_pane_start(app, np, int(box.columns), int(box.rows))
		changes_focus_apply(app, pane)
	} else if neovim.resize(&np.client, int(box.columns), int(box.rows)) != .None {
		log.warn("resizing the Focus mode's Neovim failed")
	}
	if np.exited || np.client.screen.columns == 0 {return .Ok}
	// The padding around the grid is Neovim's background, as in a Neovim pane.
	background := np.client.screen.default_background
	fill := colour.rgba({u8(background >> 16), u8(background >> 8), u8(background)})
	ui.draw_rect(&w.list, {rect = viewport, color = fill})
	layers := len(w.list.layers)
	if layers == 0 {return .Ok}
	under := w.list.layers[layers - 1]
	keyboard := pane_has_keyboard(app, w, shown) && changes_focus_typing(pane)
	owner := terminal_caret_owner(shown.content)
	held := pane_cursor_held_elsewhere(app, w, shown)
	clip := render.Rect{shown.rect.x, shown.rect.y, shown.rect.width, shown.rect.height}
	frame, result := neovim_screen_draw(app, w, np, box.origin, clip, keyboard, held, owner)
	if result != .Ok {return result}
	blinking^ ||= frame.cursor_blinking && keyboard
	if paint, has_cursor := frame.cursor.?; has_cursor && keyboard {
		translated := cursor_paint_translate(paint, pane_frame(w, shown).offset)
		_ = ui.caret_claim(&w.carets, owner, translated, frame.cursor_blinking)
	}
	// The pane's own controls draw over Neovim, in the layer Neovim drew over.
	_ = render.push_layer(&w.list, under.clip, under.radius)
	return .Ok
}

when AIO_CONTROL {
	// Focus mode's verification keys for the focused Agent changes pane: `changes.mode` (overview or focus),
	// the file and what Neovim shows of it, the list's rows, the bar and the viewport, and the pane's Neovim
	// under `changes.neovim.*` with the text of each screen row as `changes.neovim.row.<n>`.
	changes_focus_state_report :: proc(r: ^State_Report, app: ^App, w: ^Window, pane: ^Changes_Pane) {
		blank: Changes_Pane
		p := pane != nil ? pane : &blank
		focus := &p.focus
		state_text(r, "changes.mode", focus.active ? "focus" : "overview")
		state_text(r, "changes.focus_path", focus.path)
		state_text(r, "changes.focus_shown", focus.shown_path)
		state_value(r, "changes.focus_snapshot", focus.snapshot)
		state_value(r, "changes.focus_current", focus.current)
		state_value(r, "changes.focus_waiting", focus.waiting != nil)
		state_value(r, "changes.focus_request", focus.request)
		state_value(r, "changes.focus_typing", pane != nil && changes_focus_typing(pane))
		state_value(r, "changes.sidebar", !focus.sidebar_hidden)
		g: views.Changes_Geometry
		if pane != nil {
			if shown, found := changes_pane_rect(w, pane.id); found {g = changes_geometry_of(app, w, pane, shown)}
		}
		view := &p.model.view
		state_value(r, "changes.focus_file", focus.active ? view.focus_file : -1)
		state_text(r, "changes.focus_note", view.focus_note)
		state_text(r, "changes.focus_action", view.focus_action)
		state_rect(r, "changes.neovim_button_rect", g.neovim_button)
		state_rect(r, "changes.sidebar_button_rect", g.sidebar_button)
		state_rect(r, "changes.sidebar_rect", g.sidebar)
		state_rect(r, "changes.focus_bar_rect", g.focus_bar)
		state_rect(r, "changes.focus_edit_rect", g.focus_edit)
		state_rect(r, "changes.viewport_rect", g.viewport)
		changes_git_state(r, p, g)
		if focus.active {
			for file, i in view.files {
				if i >= 20 {break}
				row := views.changes_sidebar_row_rect(&p.state, g, view, i)
				state_rect(r, state_key("changes.sidebar.%d.rect", i), row)
				state_text(r, state_key("changes.sidebar.%d.path", i), views.changes_file_path(file))
			}
		}
		np := pane != nil ? changes_focus_neovim(app, pane.id) : nil
		neovim_pane_state(r, "changes.neovim", np)
		if np == nil {return}
		for y in 0 ..< np.client.screen.rows {
			state_text(r, state_key("changes.neovim.row.%d", y), neovim_row_text(&np.client, y))
		}
	}
}
