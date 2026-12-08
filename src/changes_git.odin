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
// Untracked, Stashes, Recent commits), per-file and per-agent-session staging/unstaging/discarding,
// Magit-style bottom transient command popovers (Commit, Branch, Worktree, Push/Sync, Stash), and live
// editable Neovim diffs beside the status tree with one-click switching to D-100 agent annotations.

Changes_Git :: struct {
	active:             bool,
	// True after clicking the Git sidebar or while a transient is open, so c/b/w/P/F/z work as Neogit keys
	// without stealing typing from Neovim when the user clicks inside the diff viewport.
	sidebar_focused:    bool,
	request, answered:  u64,
	loading, busy:      bool,
	// Owns the Result_Git_Status arena whose slices `status` borrows from.
	result:             Turn_Result,
	status:             turns.Git_Status,
	sections:           [views.Git_Section]bool,
	transient:          views.Git_Transient,
	transient_field:    ui.Text_Field,
	amend:              bool,
	no_verify:          bool,
	force_lease:        bool,
	selected_kind:           views.Git_Row_Kind,
	selected_path:           string,
	selected_commit:         string,
	commit_banner:           string,
	was_focus_before_commit: bool,
	// Filtered copies used when scoped to an agent session's turns.
	filtered_unstaged:  [dynamic]turns.Git_File,
	filtered_staged:    [dynamic]turns.Git_File,
	filtered_untracked: [dynamic]turns.Git_File,
}

changes_git_init :: proc(git: ^Changes_Git) {
	git.sections = {
		.Unstaged  = true,
		.Staged    = true,
		.Untracked = true,
		.Stashes   = false,
		.Commits   = true,
	}
}

changes_git_free :: proc(git: ^Changes_Git) {
	turn_result_destroy(&git.result)
	delete(git.transient_field.bytes)
	delete(git.selected_path)
	delete(git.selected_commit)
	delete(git.commit_banner)
	delete(git.filtered_unstaged)
	delete(git.filtered_staged)
	delete(git.filtered_untracked)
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
		changes_git_refresh(app, pane)
	} else {
		pane.git.transient = .None
		pane.git.sidebar_focused = false
	}
	w.dirty = true
}

// Returns the active worktree directory for Git operations in `pane`.
@(private = "file")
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
	// Auto-select the first available file in Neovim if nothing is open yet.
	if pane.git.active && pane.focus.active && pane.git.selected_path == "" && pane.git.selected_commit == "" {
		changes_git_select_first(app, pane)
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
		changes_model_changed(app, pane)
		changes_git_refresh(app, pane)
		// Refresh Neovim diff if a file is currently shown.
		if pane.focus.active && pane.git.selected_path != "" {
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

// Populates `pane.model.view.git_mode` and `pane.model.view.git`, applying Agent session scoping when the
// pane is viewing an Agent or All-agents turn scope.
changes_git_view :: proc(pane: ^Changes_Pane) {
	git := &pane.git
	view := &pane.model.view
	view.git_mode = git.active
	if !git.active {return}

	st := &git.status
	agent_scoped := views.changes_scope_turns(pane.scope)
	unstaged := st.unstaged
	staged := st.staged
	untracked := st.untracked
	match_count := 0

	if agent_scoped {
		clear(&git.filtered_unstaged)
		clear(&git.filtered_staged)
		clear(&git.filtered_untracked)
		// Match files that appear in the active agent / turn-range diff.
		for f in st.unstaged {
			if changes_git_in_agent_diff(pane, f.path) {
				append(&git.filtered_unstaged, f)
				match_count += 1
			}
		}
		for f in st.staged {
			if changes_git_in_agent_diff(pane, f.path) {
				append(&git.filtered_staged, f)
				match_count += 1
			}
		}
		for f in st.untracked {
			if changes_git_in_agent_diff(pane, f.path) {
				append(&git.filtered_untracked, f)
				match_count += 1
			}
		}
		unstaged = git.filtered_unstaged[:]
		staged = git.filtered_staged[:]
		untracked = git.filtered_untracked[:]
	}

	view.git = views.Git_View_Data {
		branch            = st.branch,
		head_short        = st.head_short,
		upstream          = st.upstream,
		ahead             = st.ahead,
		behind            = st.behind,
		loading           = git.loading,
		busy              = git.busy,
		unstaged          = unstaged,
		staged            = staged,
		untracked         = untracked,
		stashes           = st.stashes,
		commits           = st.commits,
		branches          = st.branches,
		selected_kind     = git.selected_kind,
		selected_path     = git.selected_path,
		selected_commit   = git.selected_commit,
		commit_banner     = git.commit_banner,
		agent_scoped      = agent_scoped,
		agent_label       = view.source_label != "" ? view.source_label : "Agent",
		agent_match_count = match_count,
		sections          = git.sections,
		transient         = git.transient,
		transient_field   = &git.transient_field,
		amend             = git.amend,
		no_verify         = git.no_verify,
		force_lease       = git.force_lease,
	}
	view.sidebar = !pane.focus.sidebar_hidden
}

@(private = "file")
changes_git_in_agent_diff :: proc(pane: ^Changes_Pane, rel_path: string) -> bool {
	for file in pane.model.diff.files {
		p := views.changes_file_path(file)
		if p == rel_path || strings.has_suffix(p, strings.concatenate({"/", rel_path}, context.temp_allocator)) {
			return true
		}
	}
	return false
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

// Opens a commit from Recent commits and loads all of its changed files into the diff stream on the right.
// Any file header's Diff in Neovim button can then inspect that commit file in Neovim side by side.
changes_git_open_commit :: proc(app: ^App, w: ^Window, pane: ^Changes_Pane, c: turns.Git_Commit) {
	git := &pane.git
	if git.selected_commit == "" {
		git.was_focus_before_commit = pane.focus.active
	}
	delete(git.selected_path)
	delete(git.selected_commit)
	delete(git.commit_banner)
	git.selected_path = ""
	git.selected_commit = strings.clone(c.hash)
	git.commit_banner = fmt.aprintf("Commit %s · %s · %s · %s", c.short_hash, c.subject, c.author, c.ago)
	git.selected_kind = .Commit
	if pane.focus.active {changes_focus_close(app, w, pane)}
	pane.state.diff_scroll = 0
	pane.model.request += 1
	wt := changes_git_worktree(pane)
	if wt == "" {return}
	_ = turn_post(app, Job_Git_Commit_Diff {
		pane     = pane.id,
		request  = pane.model.request,
		worktree = wt,
		hash     = c.hash,
	})
	w.dirty = true
}

// Leaves commit inspection and returns to the working tree diff (restoring Neovim Focus mode if it was open).
changes_git_close_commit :: proc(app: ^App, w: ^Window, pane: ^Changes_Pane, restore_focus := true) {
	git := &pane.git
	if git.selected_commit == "" {return}
	delete(git.selected_commit)
	delete(git.commit_banner)
	git.selected_commit = ""
	git.commit_banner = ""
	restore := restore_focus && git.was_focus_before_commit && neovim_installed(app)
	git.was_focus_before_commit = false
	changes_model_changed(app, pane)
	if restore {
		pane.focus.active = true
		if changes_focus_ensure(app, pane) != nil {
			changes_git_select_first(app, pane)
		}
	}
	w.dirty = true
}

// Opens a file from the Neogit status sidebar in Focus mode's embedded Neovim with the exact before/after
// sides for its section (Unstaged: index vs disk; Staged: HEAD vs index; Untracked: empty vs disk).
changes_git_open_sides :: proc(app: ^App, pane: ^Changes_Pane, kind: views.Git_Row_Kind, path: string) {
	git := &pane.git
	if git.selected_commit != "" {
		delete(git.selected_commit)
		delete(git.commit_banner)
		git.selected_commit = ""
		git.commit_banner = ""
		if git.was_focus_before_commit && neovim_installed(app) {pane.focus.active = true}
		git.was_focus_before_commit = false
		changes_model_changed(app, pane)
	}
	delete(git.selected_path)
	git.selected_path = strings.clone(path)
	git.selected_kind = kind

	wt := changes_git_worktree(pane)
	if wt == "" || !pane.focus.active {return}
	if changes_focus_ensure(app, pane) == nil {return}

	spec_before, spec_after: string
	disk := Sides_Disk.Always
	#partial switch kind {
	case .Unstaged_File:
		spec_before = strings.concatenate({":0:", path}, context.temp_allocator)
		disk = .Always
	case .Staged_File:
		spec_before = strings.concatenate({"HEAD:", path}, context.temp_allocator)
		spec_after = strings.concatenate({":0:", path}, context.temp_allocator)
		disk = .Compare
	case .Untracked_File:
		spec_before = ""
		disk = .Always
	}

	focus := &pane.focus
	delete(focus.path)
	focus.path = strings.clone(path)
	delete(focus.file)
	focus.file = strings.concatenate({wt, "/", path})
	focus.line = 1
	focus.jump = true
	focus.current = false
	focus.read_before = true
	focus.request += 1

	changes_sides_key_delete(&focus.asked)
	focus.asked = {
		path     = strings.clone(path),
		worktree = strings.clone(wt),
		place    = strings.clone(path),
		disk     = disk,
	}

	job := Job_Sides {
		pane        = pane.id,
		request     = focus.request,
		directory   = pane.directory,
		worktree    = wt,
		path        = path,
		spec_before = spec_before,
		spec_after  = spec_after,
		disk        = disk,
		read_before = true,
	}
	_ = turn_post(app, job)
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

	// Clicking inside the right Neovim viewport transfers keyboard focus to Neovim.
	if hit.part == .Viewport {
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
		paths := make([dynamic]string, 0, len(view.git.unstaged) + len(view.git.untracked), context.temp_allocator)
		for f in view.git.unstaged {append(&paths, f.path)}
		for f in view.git.untracked {append(&paths, f.path)}
		changes_git_post_op(app, pane, {op = .Stage_Paths, paths = paths[:]})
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
				path := view.git.unstaged[row.index].path
				if pane.focus.active || git.was_focus_before_commit {
					changes_git_open_sides(app, pane, .Unstaged_File, path)
				} else {
					changes_git_close_commit(app, w, pane, false)
					changes_git_scroll_overview(app, w, pane, path)
				}
			}
		case .Staged_File:
			if row.index < len(view.git.staged) {
				path := view.git.staged[row.index].path
				if pane.focus.active || git.was_focus_before_commit {
					changes_git_open_sides(app, pane, .Staged_File, path)
				} else {
					changes_git_close_commit(app, w, pane, false)
					changes_git_scroll_overview(app, w, pane, path)
				}
			}
		case .Untracked_File:
			if row.index < len(view.git.untracked) {
				path := view.git.untracked[row.index].path
				if pane.focus.active || git.was_focus_before_commit {
					changes_git_open_sides(app, pane, .Untracked_File, path)
				} else {
					changes_git_close_commit(app, w, pane, false)
					changes_git_scroll_overview(app, w, pane, path)
				}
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
				if view.git.agent_scoped {
					paths := make([dynamic]string, 0, len(view.git.unstaged), context.temp_allocator)
					for f in view.git.unstaged {append(&paths, f.path)}
					changes_git_post_op(app, pane, {op = .Stage_Paths, paths = paths[:]})
				} else {
					changes_git_post_op(app, pane, {op = .Stage_All})
				}
			case .Staged:
				if view.git.agent_scoped {
					paths := make([dynamic]string, 0, len(view.git.staged), context.temp_allocator)
					for f in view.git.staged {append(&paths, f.path)}
					changes_git_post_op(app, pane, {op = .Unstage_Paths, paths = paths[:]})
				} else {
					changes_git_post_op(app, pane, {op = .Unstage_All})
				}
			case .Stashes:
				changes_git_open_transient(pane, .Stash)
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
		case .Stash:
			if row.index < len(view.git.stashes) {
				changes_git_post_op(app, pane, {op = .Stash_Pop, arg1 = view.git.stashes[row.index].ref})
			}
		case .Commit, .Empty:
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
		}
		return true

	case .Git_Transient_Close:
		if hit.index >= 0 {git.transient = .None}
		return true

	case .Git_Commit_Back:
		changes_git_close_commit(app, w, pane, true)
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

@(private = "file")
changes_git_scroll_overview :: proc(app: ^App, w: ^Window, pane: ^Changes_Pane, path: string) {
	delete(pane.git.selected_path)
	pane.git.selected_path = strings.clone(path)
	view := &pane.model.view
	for file, i in view.files {
		p := views.changes_file_path(file)
		if p == path || strings.has_suffix(p, strings.concatenate({"/", path}, context.temp_allocator)) {
			changes_scroll_to_file(app, w, pane, i)
			return
		}
	}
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

when AIO_CONTROL {
	changes_git_state :: proc(r: ^State_Report, p: ^Changes_Pane, g: views.Changes_Geometry) {
		git := &p.git
		state_value(r, "changes.git_mode", git.active)
		state_text(r, "changes.git_branch", git.status.branch)
		state_value(r, "changes.git_unstaged", len(p.model.view.git.unstaged))
		state_value(r, "changes.git_staged", len(p.model.view.git.staged))
		state_value(r, "changes.git_untracked", len(p.model.view.git.untracked))
		state_value(r, "changes.git_stashes", len(p.model.view.git.stashes))
		state_value(r, "changes.git_commits", len(p.model.view.git.commits))
		state_value(r, "changes.git_branches", len(p.model.view.git.branches))
		state_value(r, "changes.git_settled", !git.loading && !git.busy && git.answered == git.request)
		state_value(r, "changes.git_transient", int(git.transient))
		state_text(r, "changes.git_commit", git.selected_commit)
		state_rect(r, "changes.git_sidebar_rect", g.git.sidebar)
		state_rect(r, "changes.git_commit_back_rect", g.git.commit_back)
		for row in g.git.rows {
			if row.kind == .Commit && row.index == 0 {
				pad := ui.SPACE_1 * g.scale
				rr := render.Rect {
					g.git.list.x + pad,
					g.git.list.y + row.top - f32(p.state.git_scroll),
					max(0, g.git.list.width - 2 * pad),
					row.height,
				}
				state_rect(r, "changes.git_commit0_rect", rr)
				break
			}
		}
		state_rect(r, "changes.git_transient_rect", g.git.transient)
		state_rect(r, "changes.git_tr_primary_rect", g.git.tr_primary)
		for rect, act in g.git.key_btns {
			state_rect(r, state_key("changes.git_key.%d.rect", int(act)), rect)
		}
	}
}
