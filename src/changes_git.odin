package main

import "cosmos:input"
import "aio:layout"
import "cosmos:render"
import "aio:turns"
import "aio:views"
import "cosmos:ui"
import "core:fmt"
import "core:strings"

// Neogit Reborn Git mode inside the Agent changes pane (WORK-550): real Git status (Unstaged, Staged,
// Untracked, Stashes, Recent commits), swappable sidebar section sets for commit inspection ("Committed
// changes") and agent turn inspection ("Turn changes"), Magit-style bottom transient command popovers
// (Commit, Branch, Worktree, Push/Sync, Stash), and an always-on embedded Neovim diff viewport on the right.

Changes_Git :: struct {
	active:          bool,
	// True after clicking the Git sidebar or while a transient is open, so c/b/w/P/F/z work as Neogit keys
	// without stealing typing from Neovim when the user clicks inside the diff viewport.
	sidebar_focused: bool,
	request, answered: u64,
	loading, busy:   bool,
	// Owns the Result_Git_Status arena whose slices `status` borrows from.
	result:          Turn_Result,
	status:          turns.Git_Status,
	// Commit inspection: owns Result_Git_Commit_Diff arena; `commit_diff_files` and `commit_files` borrow it.
	commit_request, commit_answered: u64,
	commit_loading:  bool,
	commit_result:   Turn_Result,
	commit_diff_files: []turns.Diff_File,
	commit_worktree: string,
	commit_files:    [dynamic]turns.Git_File,
	commit_index:    int,
	commit_label:    string,
	// Agent turns mode: summary rows built from `pane.model.view.files`.
	turn_files:      [dynamic]turns.Git_File,
	// Review notes summary rows built from `pane.comments.items`.
	note_rows:       [dynamic]views.Git_Note_Row,
	sections:        [views.Git_Section]bool,
	transient:       views.Git_Transient,
	transient_field: ui.Text_Field,
	amend:           bool,
	no_verify:       bool,
	force_lease:     bool,
	selected_kind:   views.Git_Row_Kind,
	selected_path:   string,
	selected_commit: string,
}

changes_git_init :: proc(git: ^Changes_Git) {
	git.commit_index = -1
	git.sections = {
		.Unstaged     = true,
		.Staged       = true,
		.Untracked    = true,
		.Stashes      = false,
		.Commits      = true,
		.Committed    = true,
		.Turn_Changes = true,
		.Notes        = true,
	}
}

changes_git_clear_commit :: proc(git: ^Changes_Git) {
	turn_result_destroy(&git.commit_result)
	git.commit_diff_files = nil
	git.commit_worktree = ""
	clear(&git.commit_files)
	delete(git.selected_commit)
	delete(git.commit_label)
	git.selected_commit = ""
	git.commit_label = ""
	git.commit_index = -1
	git.commit_loading = false
}

changes_git_free :: proc(git: ^Changes_Git) {
	changes_git_clear_commit(git)
	turn_result_destroy(&git.result)
	delete(git.transient_field.bytes)
	delete(git.selected_path)
	delete(git.commit_files)
	delete(git.turn_files)
	delete(git.note_rows)
	git^ = {}
}

// Opens a new pane directly in Neogit Reborn Git mode beside the focused pane (or as a float).
changes_git_open :: proc(app: ^App, w: ^Window, placement := Pane_Placement.Split_Auto) {
	changes_open(app, w, placement)
	pane := changes_focused(app, w)
	if pane == nil {return}
	pane.scope = .Uncommitted
	pane.git.active = true
	pane.git.sidebar_focused = true
	if neovim_installed(app) {
		pane.focus.active = true
		_ = changes_focus_ensure(app, pane)
	}
	changes_git_refresh(app, pane)
	changes_model_changed(app, pane)
	w.dirty = true
}

// Toggles Neogit Reborn Git mode on an existing Agent changes pane.
changes_git_toggle :: proc(app: ^App, w: ^Window, pane: ^Changes_Pane) {
	pane.git.active = !pane.git.active
	if pane.git.active {
		pane.git.sidebar_focused = true
		if neovim_installed(app) {
			pane.focus.active = true
			_ = changes_focus_ensure(app, pane)
		}
		changes_git_refresh(app, pane)
	} else {
		changes_git_clear_commit(&pane.git)
		pane.git.transient = .None
		pane.git.sidebar_focused = false
	}
	w.dirty = true
}

// Returns the active worktree directory for Git operations in `pane`.
@(private)
changes_git_worktree :: proc(pane: ^Changes_Pane) -> string {
	if pane.worktree_pick != "" {return pane.worktree_pick}
	if wt := changes_worktree(pane); wt != "" {return wt}
	if pane.git.status.worktree != "" {return pane.git.status.worktree}
	return pane.directory
}

// Requests a fresh off-thread Git status snapshot for `pane`.
changes_git_refresh :: proc(app: ^App, pane: ^Changes_Pane) {
	if !pane.git.active {return}
	pane.git.request += 1
	pane.git.loading = true
	job := Job_Git_Status {
		pane      = pane.id,
		request   = pane.git.request,
		directory = pane.directory,
		worktree  = pane.worktree_pick != "" ? pane.worktree_pick : changes_worktree(pane),
	}
	_ = turn_post(app, job)
}

// Receives a completed Job_Git_Status from the turn worker.
changes_git_status_result :: proc(app: ^App, result: Turn_Result) {
	result := result
	gs, ok := result.(Result_Git_Status)
	pane := changes_find(app, gs.pane) if ok else nil
	if pane == nil || gs.request != pane.git.request {
		turn_result_destroy(&result)
		return
	}
	pane.git.loading = false
	pane.git.answered = gs.request
	if gs.error != .None {
		turn_result_destroy(&result)
		mark_all_dirty(app)
		return
	}
	turn_result_destroy(&pane.git.result)
	pane.git.result = result
	pane.git.status = gs.status
	// Auto-select the first available working-tree file in Neovim if nothing is open yet.
	if pane.git.active && pane.focus.active && pane.git.selected_path == "" &&
	   pane.git.selected_commit == "" && !views.changes_scope_turns(pane.scope) {
		changes_git_select_first(app, pane)
	}
	mark_all_dirty(app)
}

// Receives a completed Job_Git_Commit_Diff from the turn worker, updates the sidebar's Committed changes
// section, and opens the commit's first non-binary file in Neovim.
changes_git_commit_result :: proc(app: ^App, result: Turn_Result) {
	result := result
	res, ok := result.(Result_Git_Commit_Diff)
	pane := changes_find(app, res.pane) if ok else nil
	if pane == nil || res.request != pane.git.commit_request {
		turn_result_destroy(&result)
		return
	}
	pane.git.commit_loading = false
	pane.git.commit_answered = res.request
	if res.error != .None {
		turn_result_destroy(&result)
		notify(app, .Error, "Could not load commit changes.")
		mark_all_dirty(app)
		return
	}
	turn_result_destroy(&pane.git.commit_result)
	pane.git.commit_result = result
	pane.git.commit_diff_files = res.diff.files
	pane.git.commit_worktree = res.worktree
	clear(&pane.git.commit_files)
	first := -1
	for file, i in res.diff.files {
		append(&pane.git.commit_files, turns.Git_File {
			path     = views.changes_file_path(file),
			old_path = views.changes_file_old_path(file),
			status   = file.status,
			added    = file.added,
			removed  = file.removed,
		})
		if first < 0 && !file.binary {first = i}
	}
	if first >= 0 {
		changes_git_open_commit_file(app, pane, first, false)
	}
	mark_all_dirty(app)
}

// Receives a completed Job_Git_Op from the turn worker, notifies the user, and refreshes status + diff.
changes_git_op_result :: proc(app: ^App, result: Turn_Result) {
	result := result
	defer turn_result_destroy(&result)
	go, ok := result.(Result_Git_Op)
	if !ok {return}
	pane := changes_find(app, go.pane)
	if pane != nil {pane.git.busy = false}
	if go.reply.message != "" {
		notify(app, go.reply.ok ? .Info : .Error, go.reply.message)
	}
	if pane == nil {return}
	if go.reply.ok {
		if go.reply.new_worktree != "" {
			changes_worktree_pick(app, pane, go.reply.new_worktree)
		}
		#partial switch go.op {
		case .Commit, .Checkout_Branch, .Create_Branch, .Create_Worktree, .Push, .Stash_Push:
			pane.git.transient = .None
			_ = ui.field_set(&pane.git.transient_field, "")
			pane.git.amend, pane.git.no_verify, pane.git.force_lease = false, false, false
		}
		if go.op == .Commit {
			delete(pane.git.selected_path)
			pane.git.selected_path = ""
		}
		changes_model_changed(app, pane)
		changes_git_refresh(app, pane)
		if pane.focus.active && pane.git.selected_commit == "" &&
		   !views.changes_scope_turns(pane.scope) && pane.git.selected_path != "" {
			changes_git_open_sides(app, pane, pane.git.selected_kind, pane.git.selected_path)
		}
	}
	mark_all_dirty(app)
}

@(private = "file")
changes_git_post_op :: proc(app: ^App, pane: ^Changes_Pane, req: turns.Git_Op_Request) {
	req := req
	if req.worktree == "" {req.worktree = changes_git_worktree(pane)}
	if req.worktree == "" {
		notify(app, .Error, "No git worktree found.")
		return
	}
	pane.git.busy = true
	if !turn_post(app, Job_Git_Op{pane = pane.id, req = req}) {
		pane.git.busy = false
		notify(app, .Error, "Could not start git operation.")
	}
}

// Populates `pane.model.view.git_mode` and `pane.model.view.git`, selecting the active sidebar section set:
// Commit (Committed changes + Recent commits), Agent_Turns (Turn changes), or Working_Tree.
changes_git_view :: proc(pane: ^Changes_Pane) {
	git := &pane.git
	view := &pane.model.view
	view.git_mode = git.active
	if !git.active {return}

	st := &git.status
	mode := views.Git_Sidebar_Mode.Working_Tree
	context_label := ""
	switch {
	case git.selected_commit != "":
		mode = .Commit
		context_label = git.commit_label
	case views.changes_scope_turns(pane.scope):
		mode = .Agent_Turns
		context_label = view.source_label != "" ? view.source_label : "Agent turns"
		clear(&git.turn_files)
		for file in view.files {
			append(&git.turn_files, turns.Git_File {
				path     = views.changes_file_path(file),
				old_path = views.changes_file_old_path(file),
				status   = file.status,
				added    = file.added,
				removed  = file.removed,
			})
		}
	}

	clear(&git.note_rows)
	for item in pane.comments.items {
		append(&git.note_rows, views.Git_Note_Row {
			path  = item.path,
			first = item.first,
			last  = item.last,
			old   = item.side == .Old,
			kind  = item.kind,
			label = item.label_name,
			text  = item.text,
		})
	}

	view.git = views.Git_View_Data {
		mode            = mode,
		branch          = st.branch,
		head_short      = st.head_short,
		upstream        = st.upstream,
		ahead           = st.ahead,
		behind          = st.behind,
		loading         = git.loading || git.commit_loading,
		busy            = git.busy,
		unstaged        = st.unstaged,
		staged          = st.staged,
		untracked       = st.untracked,
		commit_files    = git.commit_files[:],
		turn_files      = git.turn_files[:],
		notes           = git.note_rows[:],
		stashes         = st.stashes,
		commits         = st.commits,
		branches        = st.branches,
		selected_kind   = git.selected_kind,
		selected_path   = git.selected_path,
		selected_commit = git.selected_commit,
		context_label   = context_label,
		sections        = git.sections,
		transient       = git.transient,
		transient_field = &git.transient_field,
		amend           = git.amend,
		no_verify       = git.no_verify,
		force_lease     = git.force_lease,
	}
	view.sidebar = !pane.focus.sidebar_hidden
}

@(private)
changes_git_select_first :: proc(app: ^App, pane: ^Changes_Pane) {
	st := &pane.git.status
	if len(st.unstaged) > 0 {
		changes_git_open_sides(app, pane, .Unstaged_File, st.unstaged[0].path)
	} else if len(st.staged) > 0 {
		changes_git_open_sides(app, pane, .Staged_File, st.staged[0].path)
	} else if len(st.untracked) > 0 {
		changes_git_open_sides(app, pane, .Untracked_File, st.untracked[0].path)
	}
}

// Opens a commit from Recent commits: swaps the left sidebar to "Committed changes" + "Recent commits",
// stays in Neovim Focus mode, and loads the commit's changed files off-thread.
changes_git_open_commit :: proc(app: ^App, w: ^Window, pane: ^Changes_Pane, c: turns.Git_Commit) {
	git := &pane.git
	changes_git_clear_commit(git)
	delete(git.selected_path)
	git.selected_path = ""
	git.selected_commit = strings.clone(c.hash)
	git.commit_label = fmt.aprintf("%s · %s", c.short_hash, c.subject)
	git.selected_kind = .Commit
	pane.state.git_scroll = 0
	if neovim_installed(app) {
		pane.focus.active = true
		_ = changes_focus_ensure(app, pane)
	}
	wt := changes_git_worktree(pane)
	if wt == "" {return}
	git.commit_request += 1
	git.commit_loading = true
	_ = turn_post(app, Job_Git_Commit_Diff {
		pane     = pane.id,
		request  = git.commit_request,
		worktree = wt,
		hash     = c.hash,
	})
	w.dirty = true
}

// Opens file `index` of the inspected commit in the embedded Neovim diff view.
changes_git_open_commit_file :: proc(
	app: ^App,
	pane: ^Changes_Pane,
	index: int,
	keep_current := false,
) {
	git := &pane.git
	if index < 0 || index >= len(git.commit_diff_files) {return}
	file := git.commit_diff_files[index]
	if file.binary {return}
	path := views.changes_file_path(file)
	git.commit_index = index
	git.selected_kind = .Committed_File
	delete(git.selected_path)
	git.selected_path = strings.clone(path)

	wt := git.commit_worktree != "" ? git.commit_worktree : changes_git_worktree(pane)
	if wt == "" {return}
	if neovim_installed(app) {pane.focus.active = true}
	if !pane.focus.active || changes_focus_ensure(app, pane) == nil {return}

	focus := &pane.focus
	delete(focus.path)
	focus.path = strings.clone(path)
	delete(focus.file)
	focus.file = strings.concatenate({wt, "/", path})
	focus.line = changes_first_line(file)
	focus.jump = !keep_current
	if !keep_current {focus.current = false}
	focus.read_before = true
	focus.request += 1
	disk := focus.current ? Sides_Disk.Always : Sides_Disk.Compare

	changes_sides_key_delete(&focus.asked)
	focus.asked = {
		path     = strings.clone(path),
		worktree = strings.clone(wt),
		place    = strings.clone(path),
		before   = strings.clone(file.old_oid),
		after    = strings.clone(file.new_oid),
		disk     = disk,
	}

	_ = turn_post(app, Job_Sides {
		pane        = pane.id,
		request     = focus.request,
		directory   = pane.directory,
		worktree    = wt,
		path        = path,
		before      = file.old_oid,
		after       = file.new_oid,
		disk        = disk,
		read_before = true,
	})
}

changes_git_reopen_commit_file :: proc(app: ^App, pane: ^Changes_Pane) {
	if pane.git.commit_index >= 0 {
		changes_git_open_commit_file(app, pane, pane.git.commit_index, true)
	}
}

// Returns from Commit or Agent_Turns sidebar mode back to Working_Tree mode.
changes_git_close_commit :: proc(app: ^App, w: ^Window, pane: ^Changes_Pane) {
	git := &pane.git
	if git.selected_commit != "" {
		changes_git_clear_commit(git)
		delete(git.selected_path)
		git.selected_path = ""
		pane.state.git_scroll = 0
		if views.changes_scope_turns(pane.scope) {
			changes_focus_sync(app, pane)
		} else {
			changes_git_select_first(app, pane)
		}
		w.dirty = true
		return
	}
	if views.changes_scope_turns(pane.scope) {
		pane.scope = .Uncommitted
		delete(git.selected_path)
		git.selected_path = ""
		pane.state.git_scroll = 0
		changes_model_changed(app, pane)
		changes_git_select_first(app, pane)
		w.dirty = true
	}
}

// Opens a working-tree file from the Neogit status sidebar in Neovim with the exact before/after sides for
// its section (Unstaged: index vs disk; Staged: HEAD vs index; Untracked: empty vs disk).
changes_git_open_sides :: proc(
	app: ^App,
	pane: ^Changes_Pane,
	kind: views.Git_Row_Kind,
	path: string,
	keep_current := false,
) {
	git := &pane.git
	if git.selected_commit != "" {changes_git_clear_commit(git)}
	delete(git.selected_path)
	git.selected_path = strings.clone(path)
	git.selected_kind = kind

	wt := changes_git_worktree(pane)
	if wt == "" {return}
	if neovim_installed(app) {pane.focus.active = true}
	if !pane.focus.active || changes_focus_ensure(app, pane) == nil {return}

	focus := &pane.focus
	if !keep_current {focus.current = false}
	spec_before, spec_after: string
	disk := Sides_Disk.Always
	#partial switch kind {
	case .Unstaged_File:
		spec_before = strings.concatenate({":0:", path}, context.temp_allocator)
		disk = .Always
	case .Staged_File:
		spec_before = strings.concatenate({"HEAD:", path}, context.temp_allocator)
		spec_after = strings.concatenate({":0:", path}, context.temp_allocator)
		disk = focus.current ? .Always : .Compare
	case .Untracked_File:
		spec_before = ""
		disk = .Always
	}

	delete(focus.path)
	focus.path = strings.clone(path)
	delete(focus.file)
	focus.file = strings.concatenate({wt, "/", path})
	focus.line = 1
	focus.jump = !keep_current
	focus.read_before = true
	focus.request += 1

	changes_sides_key_delete(&focus.asked)
	focus.asked = {
		path     = strings.clone(path),
		worktree = strings.clone(wt),
		place    = strings.clone(path),
		disk     = disk,
	}

	_ = turn_post(app, Job_Sides {
		pane        = pane.id,
		request     = focus.request,
		directory   = pane.directory,
		worktree    = wt,
		path        = path,
		spec_before = spec_before,
		spec_after  = spec_after,
		disk        = disk,
		read_before = true,
	})
}

@(private = "file")
changes_git_open_transient :: proc(pane: ^Changes_Pane, tr: views.Git_Transient) {
	git := &pane.git
	if git.transient == tr {
		git.transient = .None
		return
	}
	git.transient = tr
	git.sidebar_focused = true
	_ = ui.field_set(&git.transient_field, "")
}

@(private = "file")
changes_git_submit_transient :: proc(app: ^App, pane: ^Changes_Pane) {
	git := &pane.git
	text := strings.trim_space(string(git.transient_field.bytes[:]))
	switch git.transient {
	case .None:
	case .Commit:
		changes_git_post_op(app, pane, {
			op    = .Commit,
			arg1  = text,
			flag1 = git.amend,
			flag2 = git.no_verify,
		})
	case .Branch:
		if text == "" {
			notify(app, .Error, "Enter a new branch name.")
			return
		}
		changes_git_post_op(app, pane, {op = .Create_Branch, arg1 = text})
	case .Worktree:
		if text == "" {
			notify(app, .Error, "Enter a branch name for the new worktree.")
			return
		}
		wt := changes_git_worktree(pane)
		slash := strings.last_index_byte(wt, '/')
		parent := slash > 0 ? wt[:slash] : wt
		base := slash >= 0 ? wt[slash + 1:] : wt
		slug := text
		if idx := strings.last_index_byte(slug, '/'); idx >= 0 {slug = slug[idx + 1:]}
		folder := strings.concatenate({parent, "/", base, "-", slug}, context.temp_allocator)
		changes_git_post_op(app, pane, {op = .Create_Worktree, arg1 = text, arg2 = folder})
	case .Push:
		changes_git_post_op(app, pane, {op = .Push, flag1 = git.force_lease})
	case .Stash:
		changes_git_post_op(app, pane, {op = .Stash_Push, arg1 = text})
	}
}

// Handles clicks on the Neogit Reborn sidebar & transient popover. Returns true when handled.
changes_git_press :: proc(
	app: ^App,
	w: ^Window,
	pane: ^Changes_Pane,
	shown: layout.Pane_Rect,
	g: views.Changes_Geometry,
	hit: views.Changes_Hit,
	x, y: f32,
	extend: bool,
	time_ns: i64,
) -> bool {
	if !pane.git.active {return false}
	git := &pane.git
	view := &pane.model.view

	// Clicking inside the right Neovim viewport closes any floating note editor or transient and
	// transfers keyboard focus back to Neovim.
	if hit.part == .Viewport {
		if pane.comments.editing >= 0 {
			changes_editor_close(app, pane, true)
			w.dirty = true
		}
		git.sidebar_focused = false
		if git.transient != .None {
			git.transient = .None
			w.dirty = true
		}
		return false
	}

	#partial switch hit.part {
	case .Git_Header_Button:
		git.sidebar_focused = true
		switch hit.index {
		case 0: changes_git_post_op(app, pane, {op = .Fetch})
		case 1: changes_git_post_op(app, pane, {op = .Pull})
		case 2: changes_git_post_op(app, pane, {op = .Push})
		}
		return true

	case .Git_Stage_Session:
		git.sidebar_focused = true
		paths := make([dynamic]string, 0, len(view.git.turn_files), context.temp_allocator)
		for f in view.git.turn_files {append(&paths, f.path)}
		if len(paths) > 0 {
			changes_git_post_op(app, pane, {op = .Stage_Paths, paths = paths[:]})
		}
		return true

	case .Git_Scroll:
		git.sidebar_focused = true
		if bar, visible := views.changes_git_scrollbar(&pane.state, g); visible {
			side := ui.scrollbar_side(bar, y)
			pane.state.git_scroll = ui.scrollbar_press(&pane.state.git_bar, bar, y)
			if !pane.state.git_bar.active {
				scroll_hold_begin(app, w, .Changes_Git, shown.content, x, y, side)
			}
		}
		return true

	case .Git_Row:
		git.sidebar_focused = true
		if hit.index < 0 || hit.index >= len(g.git.rows) {return true}
		row := g.git.rows[hit.index]
		switch row.kind {
		case .Section_Header:
			sec := views.Git_Section(row.index)
			git.sections[sec] = !git.sections[sec]
		case .Unstaged_File:
			if row.index < len(view.git.unstaged) {
				changes_git_open_sides(app, pane, .Unstaged_File, view.git.unstaged[row.index].path)
			}
		case .Staged_File:
			if row.index < len(view.git.staged) {
				changes_git_open_sides(app, pane, .Staged_File, view.git.staged[row.index].path)
			}
		case .Untracked_File:
			if row.index < len(view.git.untracked) {
				changes_git_open_sides(app, pane, .Untracked_File, view.git.untracked[row.index].path)
			}
		case .Committed_File:
			changes_git_open_commit_file(app, pane, row.index)
		case .Turn_File:
			if row.index < len(view.git.turn_files) {
				git.selected_kind = .Turn_File
				delete(git.selected_path)
				git.selected_path = strings.clone(view.git.turn_files[row.index].path)
				changes_focus_open(app, w, pane, row.index)
			}
		case .Note:
			if row.index >= 0 && row.index < len(pane.comments.items) {
				changes_git_jump_note(app, w, pane, pane.comments.items[row.index])
			}
		case .Commit:
			if row.index < len(view.git.commits) {
				changes_git_open_commit(app, w, pane, view.git.commits[row.index])
			}
		case .Stash, .Empty:
		}
		return true

	case .Git_Row_Action:
		git.sidebar_focused = true
		if hit.index < 0 || hit.index >= len(g.git.rows) {return true}
		row := g.git.rows[hit.index]
		switch row.kind {
		case .Section_Header:
			sec := views.Git_Section(row.index)
			#partial switch sec {
			case .Unstaged:
				changes_git_post_op(app, pane, {op = .Stage_All})
			case .Staged:
				changes_git_post_op(app, pane, {op = .Unstage_All})
			case .Turn_Changes:
				paths := make([dynamic]string, 0, len(view.git.turn_files), context.temp_allocator)
				for f in view.git.turn_files {append(&paths, f.path)}
				if len(paths) > 0 {
					changes_git_post_op(app, pane, {op = .Stage_Paths, paths = paths[:]})
				}
			case .Stashes:
				changes_git_open_transient(pane, .Stash)
			case .Notes:
				changes_focus_request_annotate(app, pane)
			}
		case .Unstaged_File:
			if row.index < len(view.git.unstaged) {
				path := view.git.unstaged[row.index].path
				if hit.line == 1 {
					changes_git_post_op(app, pane, {op = .Discard_File, arg1 = path, flag1 = false})
				} else {
					changes_git_post_op(app, pane, {op = .Stage_File, arg1 = path})
				}
			}
		case .Staged_File:
			if row.index < len(view.git.staged) {
				changes_git_post_op(app, pane, {op = .Unstage_File, arg1 = view.git.staged[row.index].path})
			}
		case .Untracked_File:
			if row.index < len(view.git.untracked) {
				path := view.git.untracked[row.index].path
				if hit.line == 1 {
					changes_git_post_op(app, pane, {op = .Discard_File, arg1 = path, flag1 = true})
				} else {
					changes_git_post_op(app, pane, {op = .Stage_File, arg1 = path})
				}
			}
		case .Turn_File:
			if row.index < len(view.git.turn_files) {
				changes_git_post_op(app, pane, {op = .Stage_File, arg1 = view.git.turn_files[row.index].path})
			}
		case .Note:
			if row.index >= 0 && row.index < len(pane.comments.items) {
				if hit.line == 1 {
					changes_comments_edit_index(app, w, pane, row.index)
				} else {
					changes_comments_remove_index(app, w, pane, row.index)
				}
			}
		case .Stash:
			if row.index < len(view.git.stashes) {
				changes_git_post_op(app, pane, {op = .Stash_Pop, arg1 = view.git.stashes[row.index].ref})
			}
		case .Committed_File, .Commit, .Empty:
		}
		return true

	case .Git_Key_Button:
		act := views.Git_Key_Action(hit.index)
		switch act {
		case .Commit:   changes_git_open_transient(pane, .Commit)
		case .Branch:   changes_git_open_transient(pane, .Branch)
		case .Worktree: changes_git_open_transient(pane, .Worktree)
		case .Push:     changes_git_open_transient(pane, .Push)
		case .Pull:     changes_git_post_op(app, pane, {op = .Pull})
		case .Stash:    changes_git_open_transient(pane, .Stash)
		case .Note:     changes_focus_request_annotate(app, pane)
		}
		return true

	case .Git_Transient_Close:
		if hit.index >= 0 {git.transient = .None}
		return true

	case .Git_Commit_Back:
		changes_git_close_commit(app, w, pane)
		return true

	case .Git_Transient_Field:
		if box, visible := views.changes_git_transient_field_box(g, view, &w.ui_text); visible {
			at := ui.field_box_offset(box, x)
			if ui.field_press(&git.transient_field, at, x, extend, time_ns) != .None {w.dirty = true}
		}
		return true

	case .Git_Transient_Flag:
		if git.transient == .Push {
			git.force_lease = !git.force_lease
		} else if hit.index == 0 {
			git.amend = !git.amend
		} else {
			git.no_verify = !git.no_verify
		}
		return true

	case .Git_Transient_Action:
		if git.transient == .Push {
			switch hit.index {
			case 0: changes_git_post_op(app, pane, {op = .Push, flag1 = git.force_lease})
			case 1: changes_git_post_op(app, pane, {op = .Pull})
			case 2: changes_git_post_op(app, pane, {op = .Fetch})
			}
		} else {
			changes_git_submit_transient(app, pane)
		}
		return true

	case .Git_Transient_Item:
		if git.transient == .Branch && hit.index >= 0 && hit.index < len(view.git.branches) {
			b := view.git.branches[hit.index]
			if b.worktree != "" && b.worktree != changes_git_worktree(pane) {
				changes_worktree_pick(app, pane, b.worktree)
				git.transient = .None
				changes_git_refresh(app, pane)
			} else if !b.current {
				changes_git_post_op(app, pane, {op = .Checkout_Branch, arg1 = b.name})
			}
		} else if git.transient == .Worktree && hit.index >= 0 && hit.index < len(pane.model.worktrees) {
			wt := pane.model.worktrees[hit.index]
			changes_worktree_pick(app, pane, wt.path)
			git.transient = .None
			changes_git_refresh(app, pane)
		}
		return true
	}
	return false
}

// Handles keyboard input for the Neogit transient field and Neogit single-key commands (c, b, w, P, F, z)
// while the sidebar has focus.
changes_git_key :: proc(
	app: ^App,
	w: ^Window,
	pane: ^Changes_Pane,
	logical, e: input.Key_Event,
) -> bool {
	if !pane.git.active {return false}
	git := &pane.git
	modifiers := e.modifiers & {.Control, .Shift, .Alt, .Super}

	if git.transient != .None {
		#partial switch logical.key {
		case .Escape:
			git.transient = .None
			w.dirty = true
			return true
		case .Enter, .Numpad_Enter:
			if modifiers == {} || modifiers == {.Control} {
				changes_git_submit_transient(app, pane)
				w.dirty = true
				return true
			}
		}
		if git.transient != .Push {
			if e.text != "" && modifiers - {.Shift} == {} {
				if ui.field_text(&git.transient_field, e.text) == .Edited {w.dirty = true}
				return true
			}
			edit := field_edit_key(app, &git.transient_field, logical)
			if edit.change != .None {
				w.dirty = true
				return true
			}
		}
		return false
	}

	if !git.sidebar_focused {return false}
	if modifiers != {} && modifiers != {.Shift} {return false}
	#partial switch logical.key {
	case .Tab:
		changes_git_step_file(app, w, pane, modifiers == {.Shift} ? -1 : 1)
		return true
	case .C:
		if modifiers == {} {changes_git_open_transient(pane, .Commit); w.dirty = true; return true}
	case .B:
		if modifiers == {} {changes_git_open_transient(pane, .Branch); w.dirty = true; return true}
	case .W:
		if modifiers == {} {changes_git_open_transient(pane, .Worktree); w.dirty = true; return true}
	case .P:
		if modifiers == {.Shift} {changes_git_open_transient(pane, .Push); w.dirty = true; return true}
	case .F:
		if modifiers == {.Shift} {changes_git_post_op(app, pane, {op = .Pull}); w.dirty = true; return true}
	case .Z:
		if modifiers == {} {changes_git_open_transient(pane, .Stash); w.dirty = true; return true}
	case .N:
		if modifiers == {} {changes_focus_request_annotate(app, pane); w.dirty = true; return true}
	}
	return false
}

changes_git_text :: proc(w: ^Window, pane: ^Changes_Pane, text: string) -> bool {
	if !pane.git.active || pane.git.transient == .None || pane.git.transient == .Push {return false}
	if ui.field_text(&pane.git.transient_field, text) == .Edited {w.dirty = true}
	return true
}

changes_git_wheel :: proc(
	w: ^Window,
	pane: ^Changes_Pane,
	g: views.Changes_Geometry,
	x, y: f32,
	delta: int,
) -> bool {
	if !pane.git.active || !render.rect_contains(g.git.list, x, y) {return false}
	if views.changes_scroll_git(&pane.state, g, delta) {w.dirty = true}
	return true
}

// Steps to the next (+1) or previous (-1) file in the active Git sidebar mode (Working_Tree, Commit, or
// Agent_Turns), wrapping around, expanding collapsed sections as needed, and revealing the row.
changes_git_step_file :: proc(app: ^App, w: ^Window, pane: ^Changes_Pane, step: int) {
	if !pane.git.active || step == 0 {return}
	git := &pane.git
	Item :: struct {
		kind:  views.Git_Row_Kind,
		index: int,
		path:  string,
	}
	items := make([dynamic]Item, 0, 16, context.temp_allocator)
	switch {
	case git.selected_commit != "":
		for file, i in git.commit_diff_files {
			if !file.binary {append(&items, Item{.Committed_File, i, views.changes_file_path(file)})}
		}
	case views.changes_scope_turns(pane.scope):
		for file, i in pane.model.view.files {
			if !file.binary {append(&items, Item{.Turn_File, i, views.changes_file_path(file)})}
		}
	case:
		for f, i in git.status.unstaged {append(&items, Item{.Unstaged_File, i, f.path})}
		for f, i in git.status.staged {append(&items, Item{.Staged_File, i, f.path})}
		for f, i in git.status.untracked {append(&items, Item{.Untracked_File, i, f.path})}
	}
	if len(items) == 0 {return}

	cur := -1
	for item, i in items {
		if item.kind == git.selected_kind && item.path == git.selected_path {
			cur = i
			break
		}
	}
	next := step > 0 ? 0 : len(items) - 1
	if cur >= 0 {
		next = (cur + step + len(items)) % len(items)
	}
	target := items[next]
	#partial switch target.kind {
	case .Unstaged_File:
		git.sections[.Unstaged] = true
		changes_git_open_sides(app, pane, .Unstaged_File, target.path)
	case .Staged_File:
		git.sections[.Staged] = true
		changes_git_open_sides(app, pane, .Staged_File, target.path)
	case .Untracked_File:
		git.sections[.Untracked] = true
		changes_git_open_sides(app, pane, .Untracked_File, target.path)
	case .Committed_File:
		git.sections[.Committed] = true
		changes_git_open_commit_file(app, pane, target.index)
	case .Turn_File:
		git.sections[.Turn_Changes] = true
		git.selected_kind = .Turn_File
		delete(git.selected_path)
		git.selected_path = strings.clone(target.path)
		changes_focus_open(app, w, pane, target.index)
	}
	if shown, found := changes_pane_rect(w, pane.id); found {
		g := changes_geometry_of(app, w, pane, shown)
		_ = views.changes_git_reveal_selected(&pane.state, g, &pane.model.view)
	}
	w.dirty = true
}

// Jumps Neovim to a saved note's file and line (opening the file first if it is not currently shown).
@(private = "file")
changes_git_jump_note :: proc(app: ^App, w: ^Window, pane: ^Changes_Pane, item: Changes_Comment) {
	if pane.focus.shown_path == item.path {
		changes_focus_goto(app, pane, item.side == .Old, item.first)
		return
	}
	git := &pane.git
	for f in git.status.unstaged {
		if f.path == item.path {
			changes_git_open_sides(app, pane, .Unstaged_File, f.path)
			pane.focus.line = int(item.first)
			return
		}
	}
	for f in git.status.staged {
		if f.path == item.path {
			changes_git_open_sides(app, pane, .Staged_File, f.path)
			pane.focus.line = int(item.first)
			return
		}
	}
	for f in git.status.untracked {
		if f.path == item.path {
			changes_git_open_sides(app, pane, .Untracked_File, f.path)
			pane.focus.line = int(item.first)
			return
		}
	}
	for f, i in git.commit_diff_files {
		if views.changes_file_path(f) == item.path {
			changes_git_open_commit_file(app, pane, i)
			pane.focus.line = int(item.first)
			return
		}
	}
	for f, i in pane.model.view.files {
		if views.changes_file_path(f) == item.path {
			changes_focus_open(app, w, pane, i)
			pane.focus.line = int(item.first)
			return
		}
	}
}

when AIO_CONTROL {
	@(private = "file")
	git_row_screen_rect :: proc(p: ^Changes_Pane, g: views.Changes_Geometry, row: views.Git_Row) -> render.Rect {
		pad := ui.SPACE_1 * g.scale
		return {
			g.git.list.x + pad,
			g.git.list.y + row.top - f32(p.state.git_scroll),
			max(0, g.git.list.width - 2 * pad),
			row.height,
		}
	}

	changes_git_state :: proc(r: ^State_Report, p: ^Changes_Pane, g: views.Changes_Geometry) {
		git := &p.git
		vg := &p.model.view.git
		mode_name := "working_tree"
		switch vg.mode {
		case .Working_Tree: mode_name = "working_tree"
		case .Commit:       mode_name = "commit"
		case .Agent_Turns:  mode_name = "agent_turns"
		}
		state_value(r, "changes.git_mode", git.active)
		state_text(r, "changes.git_sidebar_mode", mode_name)
		state_text(r, "changes.git_branch", git.status.branch)
		state_value(r, "changes.git_unstaged", len(vg.unstaged))
		state_value(r, "changes.git_staged", len(vg.staged))
		state_value(r, "changes.git_untracked", len(vg.untracked))
		state_value(r, "changes.git_commit_files", len(vg.commit_files))
		state_value(r, "changes.git_turn_files", len(vg.turn_files))
		state_value(r, "changes.git_stashes", len(vg.stashes))
		state_value(r, "changes.git_commits", len(vg.commits))
		state_value(r, "changes.git_branches", len(vg.branches))
		state_value(r, "changes.git_settled", !git.loading && !git.busy && git.answered == git.request)
		commit_settled := !git.commit_loading && git.commit_answered == git.commit_request
		state_value(r, "changes.git_commit_settled", commit_settled)
		state_value(r, "changes.git_transient", int(git.transient))
		state_text(r, "changes.git_commit", git.selected_commit)
		state_rect(r, "changes.git_sidebar_rect", g.git.sidebar)
		state_rect(r, "changes.git_commit_back_rect", g.git.context_back_btn)
		state_rect(r, "changes.git_note_btn_rect", g.git.key_btns[.Note])
		for row in g.git.rows {
			if row.kind == .Commit && row.index == 0 {
				state_rect(r, "changes.git_commit0_rect", git_row_screen_rect(p, g, row))
			} else if row.kind == .Committed_File && row.index == 0 {
				state_rect(r, "changes.git_commit_file0_rect", git_row_screen_rect(p, g, row))
			} else if row.kind == .Committed_File && row.index == 1 {
				state_rect(r, "changes.git_commit_file1_rect", git_row_screen_rect(p, g, row))
			} else if row.kind == .Turn_File && row.index == 0 {
				state_rect(r, "changes.git_turn_file0_rect", git_row_screen_rect(p, g, row))
			} else if row.kind == .Note && row.index == 0 {
				state_rect(r, "changes.git_note0_rect", git_row_screen_rect(p, g, row))
			}
		}
	}
}
