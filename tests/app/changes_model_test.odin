package app_test

import "aio:agent"
import "aio:turns"
import "aio:views"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import app "../../src"
import "cosmos:ui"

@(private = "file")
NOW_SECONDS :: 1_000_000
@(private = "file")
NOW_MS :: NOW_SECONDS * 1000

@(private = "file")
now_time :: proc() -> time.Time {
	return time.unix(NOW_SECONDS, 0)
}

// A pane in a state that never starts the turn worker: a turn scope with recording off.
@(private = "file")
pane_start :: proc(state: ^app.App, scope: views.Changes_Scope) -> ^app.Changes_Pane {
	return app.changes_pane_create(state, {}, "C:/work/odin", scope, false)
}

@(private = "file")
file_of :: proc(path: string) -> turns.Diff_File {
	return {old_path = path, new_path = path, added = 1}
}

@(test)
notice_follows_the_error_then_the_rows_then_the_files :: proc(t: ^testing.T) {
	notice, detail := app.changes_notice_of(.Git_Missing, true, true, 0, 0)
	testing.expect_value(t, notice, views.Changes_Notice.Git_Missing)
	testing.expect_value(t, detail, "")
	notice, _ = app.changes_notice_of(.Not_Repository, false, false, 0, 0)
	testing.expect_value(t, notice, views.Changes_Notice.Not_Repository)
	notice, detail = app.changes_notice_of(.Failed, true, true, 3, 2)
	testing.expect_value(t, notice, views.Changes_Notice.Failed)
	testing.expect(t, detail != "", "a failure says something")
	notice, detail = app.changes_notice_of(.Out_Of_Memory, false, false, 0, 0)
	testing.expect_value(t, notice, views.Changes_Notice.Failed)
	testing.expect(t, detail != "")

	notice, _ = app.changes_notice_of(.None, true, true, 0, 0)
	testing.expect_value(t, notice, views.Changes_Notice.No_Turns)
	notice, _ = app.changes_notice_of(.None, true, false, 0, 0)
	testing.expect_value(t, notice, views.Changes_Notice.Recording_Off)
	notice, _ = app.changes_notice_of(.None, true, false, 2, 0)
	testing.expect_value(t, notice, views.Changes_Notice.No_Changes)
	notice, _ = app.changes_notice_of(.None, false, false, 0, 0)
	testing.expect_value(t, notice, views.Changes_Notice.No_Changes)
	notice, detail = app.changes_notice_of(.None, true, true, 2, 1)
	testing.expect_value(t, notice, views.Changes_Notice.None)
	testing.expect_value(t, detail, "")
}

@(test)
ids_range_finds_the_rows_a_selection_covers :: proc(t: ^testing.T) {
	ids := []u64{9, 7, 5, 3}
	first, last := app.changes_ids_range(ids, {5, 9})
	testing.expect_value(t, first, 0)
	testing.expect_value(t, last, 2)
	first, last = app.changes_ids_range(ids, {3})
	testing.expect_value(t, first, 3)
	testing.expect_value(t, last, 3)
	first, last = app.changes_ids_range(ids, {4, 8})
	testing.expect_value(t, first, -1)
	testing.expect_value(t, last, -1)
	first, last = app.changes_ids_range(ids, nil)
	testing.expect_value(t, first, -1)
	testing.expect_value(t, last, -1)
}

@(test)
ages_are_short_and_to_the_minute :: proc(t: ^testing.T) {
	testing.expect_value(t, app.changes_age_text(NOW_MS - 20_000, now_time()), "just now")
	testing.expect_value(t, app.changes_age_text(NOW_MS - 5 * 60_000, now_time()), "5m ago")
	testing.expect_value(t, app.changes_age_text(NOW_MS - 3 * 3_600_000, now_time()), "3h ago")
	testing.expect_value(t, app.changes_age_text(NOW_MS - 2 * 86_400_000, now_time()), "2d ago")
}

@(test)
a_turn_scope_without_recording_or_rows_shows_the_recording_notice_and_asks_nothing :: proc(t: ^testing.T) {
	state: app.App
	defer app.changes_app_destroy(&state.changes_state)
	pane := pane_start(&state, .Agent)
	if !testing.expect(t, pane != nil) {return}
	testing.expect_value(t, pane.model.view.notice, views.Changes_Notice.Recording_Off)
	testing.expect_value(t, pane.model.view.scope, views.Changes_Scope.Agent)
	testing.expect_value(t, pane.model.loaded, false)
	testing.expect_value(t, pane.model.watching, false)
	testing.expect_value(t, pane.model.request, u64(1))
	app.changes_model_changed(&state, pane)
	testing.expect_value(t, pane.model.request, u64(2))
	testing.expect_value(t, pane.model.view.notice, views.Changes_Notice.Recording_Off)
}

@(test)
an_empty_query_says_why_there_is_nothing :: proc(t: ^testing.T) {
	state: app.App
	defer app.changes_app_destroy(&state.changes_state)
	pane := pane_start(&state, .Repository)
	if !testing.expect(t, pane != nil) {return}
	empty := app.Result_Query {
		pane = pane.id,
		repository = "0123456789abcdef",
		worktree   = "C:/work/odin",
	}
	app.changes_fill_query(&state, pane, &empty, now_time(), true)
	testing.expect_value(t, pane.model.view.notice, views.Changes_Notice.No_Turns)
	testing.expect_value(t, pane.model.repository_key, "0123456789abcdef")
	testing.expect_value(t, pane.model.view.repository, "odin")
	testing.expect_value(t, pane.model.loaded, true)
	app.changes_fill_query(&state, pane, &empty, now_time(), false)
	testing.expect_value(t, pane.model.view.notice, views.Changes_Notice.Recording_Off)

	Case :: struct {
		err:    turns.Error,
		notice: views.Changes_Notice,
	}
	cases := []Case{{.Not_Repository, .Not_Repository}, {.Git_Missing, .Git_Missing}, {.Failed, .Failed}}
	for c in cases {
		failed := app.Result_Query {
			pane  = pane.id,
			error = c.err,
		}
		app.changes_fill_query(&state, pane, &failed, now_time(), true)
		testing.expect_value(t, pane.model.view.notice, c.notice)
		testing.expect_value(t, len(pane.model.view.turns), 0)
		testing.expect_value(t, pane.model.view.repository, "")
		has_detail := pane.model.view.detail != ""
		testing.expect_value(t, has_detail, c.err == .Failed)
	}
}

@(test)
rows_become_turns_with_titles_ages_and_the_selection :: proc(t: ^testing.T) {
	state: app.App
	defer app.changes_app_destroy(&state.changes_state)
	pane := pane_start(&state, .Repository)
	if !testing.expect(t, pane != nil) {return}
	rows := []app.Turn_Row {
		{
			id = 7,
			kind = .Turn,
			started = NOW_MS - 400_000,
			ended = NOW_MS - 5 * 60_000,
			title = "Fix the parser\nand then more",
			files = 2,
			added = 10,
			removed = 3,
		},
		{id = 5, kind = .Between, ended = NOW_MS - 3 * 3_600_000, files = 1, added = 4},
		{id = 3, kind = .Turn, started = NOW_MS - 20_000},
	}
	files := []turns.Diff_File{file_of("a.txt"), file_of("b.txt")}
	q := app.Result_Query {
		pane       = pane.id,
		repository = "k",
		rows       = rows,
		selected   = {7, 5},
		diff       = {files = files},
		marked     = {false, true},
	}
	app.changes_fill_query(&state, pane, &q, now_time(), true)
	view := &pane.model.view
	if !testing.expect_value(t, len(view.turns), 3) {return}
	testing.expect_value(t, view.turns[0].title, "Fix the parser")
	testing.expect_value(t, view.turns[0].detail, "5m ago")
	testing.expect_value(t, view.turns[0].files, 2)
	testing.expect_value(t, view.turns[0].added, 10)
	testing.expect_value(t, view.turns[0].removed, 3)
	testing.expect_value(t, view.turns[0].between, false)
	testing.expect_value(t, view.turns[1].between, true)
	testing.expect_value(t, view.turns[1].title, "")
	testing.expect_value(t, view.turns[1].detail, "3h ago")
	testing.expect_value(t, view.turns[2].detail, "just now")
	testing.expect_value(t, view.first, 0)
	testing.expect_value(t, view.last, 1)
	testing.expect_value(t, len(view.files), 2)
	testing.expect_value(t, len(view.marked), 2)
	testing.expect_value(t, view.marked[0], false)
	testing.expect_value(t, view.marked[1], true)
	testing.expect_value(t, view.notice, views.Changes_Notice.None)
	testing.expect_value(t, pane.model.row_ids[0], u64(7))
	testing.expect_value(t, pane.model.row_ids[2], u64(3))
}

@(test)
a_refresh_keeps_the_selection_by_id :: proc(t: ^testing.T) {
	state: app.App
	defer app.changes_app_destroy(&state.changes_state)
	pane := pane_start(&state, .Repository)
	if !testing.expect(t, pane != nil) {return}
	files := []turns.Diff_File{file_of("a.txt")}
	three := []app.Turn_Row{{id = 3, ended = NOW_MS}, {id = 2, ended = NOW_MS}, {id = 1, ended = NOW_MS}}
	first := app.Result_Query {
		pane     = pane.id,
		rows     = three,
		selected = {2},
		diff     = {files = files},
	}
	app.changes_fill_query(&state, pane, &first, now_time(), true)
	view := &pane.model.view
	testing.expect_value(t, view.first, 1)
	testing.expect_value(t, view.last, 1)
	pane.anchor, pane.cursor = 1, 1

	four := []app.Turn_Row {
		{id = 4, ended = NOW_MS},
		{id = 3, ended = NOW_MS},
		{id = 2, ended = NOW_MS},
		{id = 1, ended = NOW_MS},
	}
	second := app.Result_Query {
		pane     = pane.id,
		rows     = four,
		selected = {2},
		diff     = {files = files},
	}
	app.changes_fill_query(&state, pane, &second, now_time(), true)
	testing.expect_value(t, view.first, 2)
	testing.expect_value(t, view.last, 2)
	testing.expect_value(t, pane.anchor, 2)
	testing.expect_value(t, pane.cursor, 2)

	// The newest turn is now what the selection covers; the old ends no longer lie inside it.
	five := []app.Turn_Row {
		{id = 5, ended = NOW_MS},
		{id = 4, ended = NOW_MS},
		{id = 3, ended = NOW_MS},
		{id = 2, ended = NOW_MS},
		{id = 1, ended = NOW_MS},
	}
	third := app.Result_Query {
		pane     = pane.id,
		rows     = five,
		selected = {5},
		diff     = {files = files},
	}
	app.changes_fill_query(&state, pane, &third, now_time(), true)
	testing.expect_value(t, view.first, 0)
	testing.expect_value(t, view.last, 0)
	testing.expect_value(t, pane.anchor, -1)
	testing.expect_value(t, pane.cursor, -1)

	// A selection the result lacks selects nothing.
	gone := app.Result_Query {
		pane     = pane.id,
		rows     = five,
		selected = {99},
		diff     = {files = files},
	}
	app.changes_fill_query(&state, pane, &gone, now_time(), true)
	testing.expect_value(t, view.first, -1)
	testing.expect_value(t, view.last, -1)
}

@(test)
folds_come_back_by_path :: proc(t: ^testing.T) {
	state: app.App
	defer app.changes_app_destroy(&state.changes_state)
	pane := pane_start(&state, .Repository)
	if pane == nil {return}
	view := &pane.model.view
	// Opened in a turn scope so no worker is involved; the scope changes under the reads below.
	pane.scope = .Uncommitted
	files := []turns.Diff_File{file_of("a.txt"), file_of("b.txt")}
	plain := app.Result_Plain {
		pane = pane.id,
		diff = {files = files},
	}
	app.changes_fill_plain(&state, pane, &plain)
	if !testing.expect_value(t, len(view.collapsed), 2) {return}
	testing.expect_value(t, view.notice, views.Changes_Notice.None)
	app.changes_model_fold(&pane.model, 1)
	testing.expect_value(t, view.collapsed[0], false)
	testing.expect_value(t, view.collapsed[1], true)

	reordered := []turns.Diff_File{file_of("b.txt"), file_of("c.txt"), file_of("a.txt")}
	again := app.Result_Plain {
		pane = pane.id,
		diff = {files = reordered},
	}
	app.changes_fill_plain(&state, pane, &again)
	if !testing.expect_value(t, len(view.collapsed), 3) {return}
	testing.expect_value(t, view.collapsed[0], true)
	testing.expect_value(t, view.collapsed[1], false)
	testing.expect_value(t, view.collapsed[2], false)

	// A turn query restores them too, and unfolding is remembered.
	q := app.Result_Query {
		pane = pane.id,
		diff = {files = files},
	}
	app.changes_fill_query(&state, pane, &q, now_time(), true)
	testing.expect_value(t, view.collapsed[0], false)
	testing.expect_value(t, view.collapsed[1], true)
	app.changes_model_fold(&pane.model, 1)
	app.changes_fill_query(&state, pane, &q, now_time(), true)
	testing.expect_value(t, view.collapsed[1], false)
	app.changes_model_fold(&pane.model, 7)
}

@(test)
a_git_scope_result_lists_no_turns_and_counts_what_was_left_out :: proc(t: ^testing.T) {
	state: app.App
	defer app.changes_app_destroy(&state.changes_state)
	pane := pane_start(&state, .Repository)
	if pane == nil {return}
	pane.scope = .Staged
	view := &pane.model.view
	files := []turns.Diff_File{file_of("a.txt")}
	plain := app.Result_Plain {
		pane    = pane.id,
		diff    = {files = files},
		omitted  = 51,
		worktree = "C:/work/odin",
	}
	app.changes_fill_plain(&state, pane, &plain)
	testing.expect_value(t, len(view.turns), 0)
	testing.expect_value(t, view.first, -1)
	testing.expect_value(t, view.omitted, 51)
	testing.expect_value(t, view.repository, "odin")
	testing.expect_value(t, view.notice, views.Changes_Notice.None)

	nothing := app.Result_Plain {
		pane = pane.id,
	}
	app.changes_fill_plain(&state, pane, &nothing)
	testing.expect_value(t, view.notice, views.Changes_Notice.No_Changes)
	testing.expect_value(t, view.omitted, 0)

	broken := app.Result_Plain {
		pane  = pane.id,
		error = .Not_Repository,
	}
	app.changes_fill_plain(&state, pane, &broken)
	testing.expect_value(t, view.notice, views.Changes_Notice.Not_Repository)
	testing.expect_value(t, view.repository, "")
}

@(test)
a_git_scope_result_names_its_worktrees_and_groups_them :: proc(t: ^testing.T) {
	state: app.App
	defer app.changes_app_destroy(&state.changes_state)
	pane := pane_start(&state, .Repository)
	if pane == nil {return}
	pane.scope = .Unstaged
	view := &pane.model.view
	now := time.to_unix_nanoseconds(time.now()) / 1_000_000
	hour, day := i64(3_600_000), i64(86_400_000)
	infos := []app.Worktree_Info {
		{path = "C:/work/odin", branch = "main", counted = true, counts = {unstaged = 1, changed = 2}, tip = now - hour},
		{path = "C:/work/odin-wt-a", branch = "feat/wt-a", head = "abc1234", counted = true, agent = now - 2 * day},
		{path = "C:/other/odin", head = "def5678", counted = true, counts = {untracked = 3}},
		{path = "C:/work/odin-old", branch = "old", counted = true, merged = true, tip = now - hour},
		{path = "C:/work/odin-t3-x", branch = "t3/ui-icons", head = "0123456", tip = now - 30 * day},
	}
	plain := app.Result_Plain {
		pane          = pane.id,
		diff          = {files = []turns.Diff_File{file_of("a.txt")}},
		worktree      = "C:/work/odin-wt-a",
		followed      = "C:/work/odin-wt-a",
		worktrees     = infos,
		main_worktree = "C:/work/odin",
		following     = true,
	}
	app.changes_fill_plain(&state, pane, &plain)
	testing.expect_value(t, view.worktree, "odin-wt-a")
	testing.expect_value(t, view.following, true)
	worktrees := pane.model.worktrees[:]
	if !testing.expect_value(t, len(worktrees), 5) {return}
	// A branch names its row; a detached worktree its commit. The folder shows when it says more.
	testing.expect_value(t, worktrees[0].name, "main")
	testing.expect_value(t, worktrees[0].folder, "odin")
	testing.expect_value(t, worktrees[1].folder, "")
	testing.expect_value(t, worktrees[2].name, "detached at def5678")
	testing.expect_value(t, worktrees[2].folder, "odin")
	testing.expect_value(t, worktrees[4].folder, "odin-t3-x")
	testing.expect_value(t, pane.model.worktree_follow, 1)
	// Unstaged: the main worktree has a file, the agent's is active this week, the rest fold away, the
	// detached one's untracked files not being Unstaged changes.
	rows := pane.model.worktree_rows[:]
	testing.expect_value(t, rows[0].group, views.Changes_Worktree_Group.Changes)
	testing.expect_value(t, rows[0].files, 1)
	testing.expect_value(t, rows[1].group, views.Changes_Worktree_Group.Week)
	testing.expect_value(t, rows[2].group, views.Changes_Worktree_Group.Other)
	testing.expect_value(t, rows[3].group, views.Changes_Worktree_Group.Other)
	testing.expect_value(t, rows[4].group, views.Changes_Worktree_Group.Other)
	testing.expect_value(t, rows[4].files, -1)
	testing.expect_value(t, pane.model.worktree_other, 3)
	if !testing.expect_value(t, len(pane.model.worktree_list), 2) {return}
	testing.expect_value(t, pane.model.worktree_list[0], 0)
	testing.expect_value(t, pane.model.worktree_list[1], 1)
	// Uncommitted counts every changed and untracked file.
	pane.scope = .Uncommitted
	app.changes_fill_plain(&state, pane, &plain)
	testing.expect_value(t, pane.model.worktree_rows[0].files, 2)
	testing.expect_value(t, pane.model.worktree_rows[2].files, 3)
	testing.expect_value(t, pane.model.worktree_rows[2].group, views.Changes_Worktree_Group.Changes)
	// A count the worker took later lands on the worktree with that path.
	counts := []app.Worktree_Count{{path = "C:/work/odin-t3-x", counts = {changed = 9}}}
	app.changes_worktree_counts(&state, counts)
	testing.expect_value(t, pane.model.worktree_rows[4].files, 9)
	testing.expect_value(t, pane.model.worktree_list[0], 4)

	plain.following = false
	app.changes_fill_plain(&state, pane, &plain)
	testing.expect_value(t, view.following, false)
}

@(test)
a_turn_query_result_marks_ambiguous_files :: proc(t: ^testing.T) {
	state: app.App
	defer app.changes_app_destroy(&state.changes_state)
	pane := pane_start(&state, .Repository)
	if pane == nil {return}
	files := []turns.Diff_File{file_of("a.txt"), file_of("b.txt")}
	q := app.Result_Query {
		pane      = pane.id,
		diff      = {files = files},
		marked    = []bool{true, false},
		ambiguous = []bool{true, true},
	}
	app.changes_fill_query(&state, pane, &q, now_time(), true)
	view := &pane.model.view
	if !testing.expect_value(t, len(view.ambiguous), 2) {return}
	testing.expect_value(t, view.ambiguous[0], true)
	testing.expect_value(t, view.ambiguous[1], true)
	testing.expect_value(t, view.marked[0], true)
	testing.expect_value(t, view.marked[1], false)
	testing.expect_value(t, view.following, false)
	testing.expect_value(t, view.worktree, "")
}

@(private = "file")
filter_to :: proc(state: ^app.App, pane: ^app.Changes_Pane, text: string) {
	_ = ui.field_set(&pane.filter_editor, text)
	app.changes_filter_edited(state, nil, pane)
}

@(test)
the_diff_filter_hides_files_the_file_list_fades_and_a_pick_reveals :: proc(t: ^testing.T) {
	state: app.App
	defer app.changes_app_destroy(&state.changes_state)
	pane := pane_start(&state, .Repository)
	if !testing.expect(t, pane != nil) {return}
	view := &pane.model.view
	filter_to(&state, pane, "!.json")
	testing.expect(t, view.filter_active)
	files := []turns.Diff_File{file_of("a.odin"), file_of("b.json"), file_of("c.odin")}
	files[1].added, files[1].removed = 200, 5
	q := app.Result_Query {
		pane   = pane.id,
		diff   = {files = files},
		marked = {false, true, true},
	}
	app.changes_fill_query(&state, pane, &q, now_time(), true)
	if !testing.expect_value(t, len(view.files), 2) {return}
	testing.expect_value(t, view.files[0].new_path, "a.odin")
	testing.expect_value(t, view.files[1].new_path, "c.odin")
	testing.expect_value(t, view.marked[1], true)
	testing.expect_value(t, view.hidden_count, 1)
	testing.expect_value(t, view.total_files, 3)
	testing.expect_value(t, len(pane.model.file_labels), 3)
	testing.expect_value(t, pane.model.faded[0], false)
	testing.expect_value(t, pane.model.faded[1], true)
	testing.expect_value(t, pane.model.file_index[1], 2)
	testing.expect_value(t, view.shown_added, 2)
	testing.expect_value(t, view.shown_removed, 0)
	testing.expect_value(t, view.total_added, 202)
	testing.expect_value(t, view.total_removed, 5)

	// A file picked from the list shows despite the filter and is no longer faded.
	app.changes_filter_reveal(pane, "b.json")
	testing.expect_value(t, len(view.files), 3)
	testing.expect_value(t, view.hidden_count, 0)
	testing.expect_value(t, pane.model.faded[1], false)
	testing.expect_value(t, view.shown_added, 202)
	testing.expect_value(t, view.shown_removed, 5)
	// A refresh keeps it shown.
	app.changes_fill_query(&state, pane, &q, now_time(), true)
	testing.expect_value(t, len(view.files), 3)

	// Editing the filter hides it again with the rest.
	filter_to(&state, pane, "!.odin")
	if !testing.expect_value(t, len(view.files), 1) {return}
	testing.expect_value(t, view.files[0].new_path, "b.json")
	testing.expect_value(t, view.marked[0], true)
	testing.expect_value(t, view.hidden_count, 2)
	testing.expect_value(t, len(pane.revealed), 0)
}

@(test)
an_invalid_diff_filter_shows_every_file_and_says_why :: proc(t: ^testing.T) {
	state: app.App
	defer app.changes_app_destroy(&state.changes_state)
	pane := pane_start(&state, .Repository)
	if !testing.expect(t, pane != nil) {return}
	view := &pane.model.view
	files := []turns.Diff_File{file_of("a.odin"), file_of("b.json")}
	q := app.Result_Query {
		pane = pane.id,
		diff = {files = files},
	}
	app.changes_fill_query(&state, pane, &q, now_time(), true)
	filter_to(&state, pane, "odin [")
	testing.expect(t, view.filter_invalid)
	testing.expect(t, !view.filter_active)
	testing.expect_value(t, view.filter_error, "Invalid regular expression: [")
	testing.expect_value(t, len(view.files), 2)
	testing.expect_value(t, view.hidden_count, 0)
	filter_to(&state, pane, "odin")
	testing.expect(t, !view.filter_invalid)
	testing.expect_value(t, view.filter_error, "")
	testing.expect_value(t, len(view.files), 1)
	filter_to(&state, pane, "")
	testing.expect(t, !view.filter_active)
	testing.expect_value(t, len(view.files), 2)
}

@(test)
fold_all_folds_every_file_the_hidden_ones_too :: proc(t: ^testing.T) {
	state: app.App
	defer app.changes_app_destroy(&state.changes_state)
	pane := pane_start(&state, .Repository)
	if !testing.expect(t, pane != nil) {return}
	view := &pane.model.view
	files := []turns.Diff_File{file_of("a.odin"), file_of("b.json"), file_of("c.odin")}
	q := app.Result_Query {
		pane = pane.id,
		diff = {files = files},
	}
	app.changes_fill_query(&state, pane, &q, now_time(), true)
	testing.expect(t, view.any_expanded)
	filter_to(&state, pane, "!json")
	app.changes_model_fold(&pane.model, 0)
	testing.expect(t, view.any_expanded, "c.odin is still expanded")
	app.changes_model_fold_all(&pane.model, true)
	testing.expect(t, view.collapsed[0] && view.collapsed[1])
	testing.expect(t, !view.any_expanded)
	// The hidden file was folded too, so revealing it shows it folded.
	app.changes_filter_reveal(pane, "b.json")
	if !testing.expect_value(t, len(view.files), 3) {return}
	testing.expect(t, view.collapsed[1])
	app.changes_model_fold_all(&pane.model, false)
	testing.expect(t, !view.collapsed[0] && !view.collapsed[1] && !view.collapsed[2])
	testing.expect(t, view.any_expanded)
	// A refresh keeps the folds by path.
	app.changes_model_fold_all(&pane.model, true)
	app.changes_fill_query(&state, pane, &q, now_time(), true)
	testing.expect(t, !view.any_expanded)
}

@(test)
the_diff_filter_hides_a_rename_by_its_old_name :: proc(t: ^testing.T) {
	state: app.App
	defer app.changes_app_destroy(&state.changes_state)
	pane := pane_start(&state, .Repository)
	if !testing.expect(t, pane != nil) {return}
	view := &pane.model.view
	files := []turns.Diff_File {
		file_of("a.odin"),
		{old_path = "old_name.odin", new_path = "new_name.odin", status = .Renamed},
	}
	q := app.Result_Query {
		pane = pane.id,
		diff = {files = files},
	}
	app.changes_fill_query(&state, pane, &q, now_time(), true)
	testing.expect_value(t, pane.model.file_paths[1], "old_name.odin \u2192 new_name.odin")
	filter_to(&state, pane, "!old_name")
	if !testing.expect_value(t, len(view.files), 1) {return}
	testing.expect_value(t, view.files[0].new_path, "a.odin")
	filter_to(&state, pane, "old_name")
	if !testing.expect_value(t, len(view.files), 1) {return}
	testing.expect_value(t, view.files[0].new_path, "new_name.odin")
}

@(test)
the_file_list_names_each_file_with_its_mark_and_counts :: proc(t: ^testing.T) {
	state: app.App
	defer app.changes_app_destroy(&state.changes_state)
	pane := pane_start(&state, .Repository)
	if !testing.expect(t, pane != nil) {return}
	files := []turns.Diff_File {
		{old_path = "src/a.odin", new_path = "src/a.odin", status = .Modified, added = 3, removed = 1},
		{old_path = "gone.txt", new_path = "gone.txt", status = .Deleted, removed = 4},
		{old_path = "old.md", new_path = "new.md", status = .Renamed},
		{new_path = "fresh.py", status = .Added, added = 9},
	}
	q := app.Result_Query {
		pane = pane.id,
		diff = {files = files},
	}
	app.changes_fill_query(&state, pane, &q, now_time(), true)
	labels := pane.model.file_labels
	if !testing.expect_value(t, len(labels), 4) {return}
	testing.expect_value(t, labels[0], "M src/a.odin  +3 \u22121")
	testing.expect_value(t, labels[1], "D gone.txt  +0 \u22124")
	testing.expect_value(t, labels[2], "R new.md  +0 \u22120")
	testing.expect_value(t, labels[3], "A fresh.py  +9 \u22120")
	empty := app.Result_Query {
		pane = pane.id,
	}
	app.changes_fill_query(&state, pane, &empty, now_time(), true)
	testing.expect_value(t, len(pane.model.file_labels), 0)
}

@(test)
live_rows_say_working_and_name_their_agent_in_all_agents :: proc(t: ^testing.T) {
	state: app.App
	defer app.changes_app_destroy(&state.changes_state)
	pane := pane_start(&state, .Repository)
	if !testing.expect(t, pane != nil) {return}
	agents := []app.Turn_Agent {
		{session = {pane_key = "p1", harness = "claude", session = "s1"}, turns = 1, title = "One"},
		{session = {pane_key = "p2", harness = "codex", session = "s2"}, turns = 2, live = true, title = "Two"},
	}
	rows := []app.Turn_Row {
		{id = 9, kind = .Turn, live = true, agent = 1, started = NOW_MS - 10_000, files = 1, added = 2},
		{id = 7, kind = .Turn, agent = 0, started = NOW_MS - 400_000, ended = NOW_MS - 5 * 60_000},
		{id = 5, kind = .Between, agent = -1, ended = NOW_MS - 3 * 3_600_000},
	}
	q := app.Result_Query {
		pane     = pane.id,
		rows     = rows,
		selected = {9},
		agents   = agents,
	}
	app.changes_fill_query(&state, pane, &q, now_time(), true)
	view := &pane.model.view
	if !testing.expect_value(t, len(view.turns), 3) {return}
	testing.expect_value(t, view.turns[0].live, true)
	testing.expect_value(t, view.turns[0].detail, "Working\u2026")
	testing.expect_value(t, view.turns[0].agent, 1)
	testing.expect_value(t, view.turns[1].live, false)
	testing.expect_value(t, view.turns[1].detail, "5m ago")
	testing.expect_value(t, view.turns[1].agent, 0)
	testing.expect_value(t, view.turns[2].agent, -1)
	testing.expect_value(t, view.first, 0)
	testing.expect_value(t, view.last, 0)

	// One agent's turns are not coloured by agent.
	pane.scope = .Agent
	app.changes_fill_query(&state, pane, &q, now_time(), true)
	testing.expect_value(t, view.turns[0].agent, -1)
	testing.expect_value(t, view.turns[1].agent, -1)
	testing.expect_value(t, view.turns[0].live, true)
}

@(test)
the_panel_names_lists_and_searches_the_agents_and_picks_by_row :: proc(t: ^testing.T) {
	state: app.App
	defer app.changes_app_destroy(&state.changes_state)
	pane := pane_start(&state, .Repository)
	if !testing.expect(t, pane != nil) {return}
	model, view := &pane.model, &pane.model.view
	testing.expect_value(t, len(model.agents), 0)
	testing.expect_value(t, view.source_label, "All agents")
	testing.expect_value(t, model.agent_label, "Agent")

	limited := `429 {"type":"error","error":{"type":"rate_limit_error"}}`
	agents := []app.Turn_Agent {
		{
			session = {pane_key = "p1", harness = "claude", session = "s1"},
			title = "**Fix** the `parser`\nmore",
			newest = limited,
			files = {"parser.odin", "lexer.odin", ""},
		},
		{
			session = {pane_key = "p2", harness = "omp", session = "s2"},
			worktree = "C:/work/odin-pane-tabs",
			files = {"tabs.odin", "", ""},
		},
		{session = {session = "s3"}, files = {"a.odin", "b.odin", ""}, live = true},
		{session = {pane_key = "p4", harness = "codex"}},
		{
			session = {pane_key = "p5", harness = "omp", session = "s5"},
			worktree = "C:/work/odin-pane-tabs",
			files = {"tabs.odin", "x.odin", ""},
		},
	}
	q := app.Result_Query {
		pane          = pane.id,
		repository    = "k",
		agents        = agents,
		main_worktree = "C:/work/odin",
	}
	app.changes_fill_query(&state, pane, &q, now_time(), false)
	if !testing.expect_value(t, len(model.agents), 5) {return}
	// Titles lose their Markdown, an error title is a warning and not the name, a worktree loses the
	// repository's prefix, and two agents of one worktree each add a file only they changed, when they have one.
	testing.expect_value(t, model.agents[0].name, "Fix the parser")
	testing.expect_value(t, model.agent_rows[0].error, "Rate limited (429)")
	testing.expect_value(t, model.agents[1].name, "pane-tabs")
	testing.expect_value(t, model.agents[2].name, "a.odin, b.odin")
	testing.expect_value(t, model.agents[3].name, "codex")
	testing.expect_value(t, model.agents[4].name, "pane-tabs \u00b7 x.odin")
	testing.expect_value(t, model.agent_rows[1].worktree, "")
	testing.expect_value(t, model.agent_rows[4].worktree, "pane-tabs")
	testing.expect_value(t, model.agent_rows[4].program, "omp")
	testing.expect_value(t, view.source_label, "All agents")
	// The working agent leads the list; the rest keep the worker's newest-first order.
	app.changes_sources_view(pane)
	if testing.expect_value(t, len(view.agent_rows), 5) {
		testing.expect_value(t, view.agent_rows[0], 2)
		testing.expect_value(t, view.agent_rows[1], 0)
		testing.expect_value(t, view.agent_rows[4], 4)
	}
	testing.expect_value(t, model.agent_rows[2].caption, "Working")

	// A search keeps the agents whose name, program, worktree, files or raw title hold every word.
	search :: proc(pane: ^app.Changes_Pane, text: string) -> []int {
		_ = ui.field_set(&pane.source_search, text)
		app.changes_sources_list(pane)
		return pane.model.agent_list[:]
	}
	testing.expect_value(t, len(search(pane, "PANE x.odin")), 1)
	testing.expect_value(t, pane.model.agent_list[0], 4)
	testing.expect_value(t, len(search(pane, "omp tabs")), 2)
	testing.expect_value(t, len(search(pane, "rate_limit")), 1)
	testing.expect_value(t, len(search(pane, "lexer")), 1)
	testing.expect_value(t, len(search(pane, "nothing here")), 0)
	testing.expect_value(t, len(search(pane, "")), 5)

	// Rows count from All agents (0) through the listed agents to the git scopes.
	request := model.request
	app.changes_source_pick(&state, pane, 2)
	testing.expect_value(t, pane.scope, views.Changes_Scope.Agent)
	testing.expect_value(t, pane.agent.pane_key, "p1")
	testing.expect_value(t, pane.agent.session, "s1")
	testing.expect_value(t, model.agent_label, "Fix the parser")
	testing.expect_value(t, view.source_label, model.agent_label)
	testing.expect(t, model.request > request, "picking an agent reads its turns")
	// The agents stay listed while the next read runs.
	testing.expect_value(t, len(model.agents), 5)

	request = model.request
	app.changes_source_pick(&state, pane, 2)
	testing.expect_value(t, model.request, request)
	app.changes_source_pick(&state, pane, 0)
	testing.expect_value(t, pane.scope, views.Changes_Scope.Repository)
	testing.expect_value(t, view.source_label, "All agents")
	testing.expect_value(t, pane.agent.session, "s1")
	app.changes_source_pick(&state, pane, 9)
	testing.expect_value(t, pane.scope, views.Changes_Scope.Repository)
}

@(test)
live_news_reads_again_only_the_panes_on_that_repository :: proc(t: ^testing.T) {
	state: app.App
	defer app.changes_app_destroy(&state.changes_state)
	first := pane_start(&state, .Repository)
	second := pane_start(&state, .Agent)
	if !testing.expect(t, first != nil && second != nil) {return}
	a := app.Result_Query {
		pane       = first.id,
		repository = "a",
	}
	b := app.Result_Query {
		pane       = second.id,
		repository = "b",
	}
	app.changes_fill_query(&state, first, &a, now_time(), false)
	app.changes_fill_query(&state, second, &b, now_time(), false)
	first_request, second_request := first.model.request, second.model.request
	app.changes_turns_live(&state, {"a"})
	testing.expect_value(t, first.model.request, first_request + 1)
	testing.expect_value(t, second.model.request, second_request)
	app.changes_turns_live(&state, {"c"})
	testing.expect_value(t, first.model.request, first_request + 1)
	testing.expect_value(t, second.model.request, second_request)
}

// The settings directories changes_hooks_missing checks, per harness.
@(private = "file")
hook_directories :: proc(claude, codex, agy: string) -> [agent.Harness]string {
	directories: [agent.Harness]string
	directories[.Claude] = claude
	directories[.Codex] = codex
	directories[.Agy] = agy
	return directories
}

@(test)
turn_hooks_are_offered_only_where_a_harness_is_missing_them :: proc(t: ^testing.T) {
	directory, err := os.make_directory_temp("", "aio-hooks-*", context.allocator)
	if !testing.expect_value(t, err, nil) {return}
	defer delete(directory)
	defer testing.expect_value(t, os.remove_all(directory), nil)
	claude := strings.concatenate({directory, "/claude"}, context.temp_allocator)
	codex := strings.concatenate({directory, "/codex"}, context.temp_allocator)
	missing := strings.concatenate({directory, "/absent"}, context.temp_allocator)

	testing.expect(t, !app.changes_hooks_missing(hook_directories("", "", "")), "no harness, no offer")
	testing.expect(t, !app.changes_hooks_missing(hook_directories(missing, missing, missing)), "folders that do not exist offer nothing")
	if !testing.expect_value(t, os.make_directory(claude), nil) {return}
	testing.expect(t, app.changes_hooks_missing(hook_directories(claude, missing, missing)), "a folder without the file lacks the hooks")
	settings := strings.concatenate({claude, "/settings.json"}, context.temp_allocator)
	body := `{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"\"C:/aio.exe\" agent-session claude"}]}]}}`
	testing.expect_value(t, os.write_entire_file(settings, body), nil)
	testing.expect(t, app.changes_hooks_missing(hook_directories(claude, missing, missing)), "session hooks are not turn hooks")
	body = `{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"\"C:/aio.exe\" turn-hook claude stop"}]}]}}`
	testing.expect_value(t, os.write_entire_file(settings, body), nil)
	testing.expect(t, app.changes_hooks_missing(hook_directories(claude, missing, missing)), "one of three events is not installed")
	body =
		`{"hooks":{"UserPromptSubmit":[{"hooks":[{"command":"\"C:/aio.exe\" turn-hook claude prompt"}]}],` +
		`"Stop":[{"hooks":[{"command":"\"C:/aio.exe\" turn-hook claude stop"}]}],` +
		`"PreToolUse":[{"hooks":[{"command":"\"C:/aio.exe\" turn-hook claude edit"}]}]}}`
	testing.expect_value(t, os.write_entire_file(settings, body), nil)
	testing.expect(t, app.changes_hooks_missing(hook_directories(claude, missing, missing)), "missing shell tool hooks still offers install")
	body =
		`{"hooks":{"UserPromptSubmit":[{"hooks":[{"command":"\"C:/aio.exe\" turn-hook claude prompt"}]}],` +
		`"Stop":[{"hooks":[{"command":"\"C:/aio.exe\" turn-hook claude stop"}]}],` +
		`"PreToolUse":[{"hooks":[{"command":"\"C:/aio.exe\" turn-hook claude edit"}]},` +
		`{"hooks":[{"command":"\"C:/aio.exe\" turn-hook claude tool-start"}]}],` +
		`"PostToolUse":[{"hooks":[{"command":"\"C:/aio.exe\" turn-hook claude tool-end"}]}]}}`
	testing.expect_value(t, os.write_entire_file(settings, body), nil)
	testing.expect(t, !app.changes_hooks_missing(hook_directories(claude, missing, missing)))

	if !testing.expect_value(t, os.make_directory(codex), nil) {return}
	testing.expect(t, app.changes_hooks_missing(hook_directories(claude, codex, missing)), "the other harness still lacks them")
	hooks := strings.concatenate({codex, "/hooks.json"}, context.temp_allocator)
	testing.expect_value(t, os.write_entire_file(hooks, body), nil)
	testing.expect(t, app.changes_hooks_missing(hook_directories(claude, codex, missing)), "each harness needs its own commands")
	codex_body := `{"hooks":{"a":[{"hooks":[{"command":"& \"C:/aio.exe\" turn-hook codex prompt"}]}],` +
		`"b":[{"hooks":[{"command":"& \"C:/aio.exe\" turn-hook codex stop"}]}],` +
		`"c":[{"hooks":[{"command":"& \"C:/aio.exe\" turn-hook codex edit"}]},` +
		`{"hooks":[{"command":"& \"C:/aio.exe\" turn-hook codex tool-start"}]}],` +
		`"d":[{"hooks":[{"command":"& \"C:/aio.exe\" turn-hook codex tool-end"}]}]}}`
	testing.expect_value(t, os.write_entire_file(hooks, codex_body), nil)
	testing.expect(t, !app.changes_hooks_missing(hook_directories(claude, codex, missing)))

	agy := strings.concatenate({directory, "/agy"}, context.temp_allocator)
	if !testing.expect_value(t, os.make_directory(agy), nil) {return}
	testing.expect(t, app.changes_hooks_missing(hook_directories(claude, codex, agy)), "Antigravity's folder lacks them")
	agy_hooks := strings.concatenate({agy, "/hooks.json"}, context.temp_allocator)
	agy_body := `{"aiodev":{"PreInvocation":[{"command":"\"C:/aio.exe\" turn-hook agy prompt"}],` +
		`"Stop":[{"command":"\"C:/aio.exe\" turn-hook agy stop"}],` +
		`"PreToolUse":[{"matcher":"edit_file","hooks":[{"command":"\"C:/aio.exe\" turn-hook agy edit"}]},` +
		`{"matcher":"run_command","hooks":[{"command":"\"C:/aio.exe\" turn-hook agy tool-start"}]}],` +
		`"PostToolUse":[{"matcher":"run_command","hooks":[{"command":"\"C:/aio.exe\" turn-hook agy tool-end"}]}]}}`
	testing.expect_value(t, os.write_entire_file(agy_hooks, agy_body), nil)
	testing.expect(t, !app.changes_hooks_missing(hook_directories(claude, codex, agy)))
}
