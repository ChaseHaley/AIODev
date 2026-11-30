package app_test

import "aio:turns"
import "aio:views"
import "core:strings"
import "core:testing"
import "cosmos:ui"
import app "../../src"

@(test)
changes_worktree_folder_shows_only_what_the_branch_does_not_say :: proc(t: ^testing.T) {
	main := "C:/Users/me/Projects/AIODev"
	// A `<main>-` prefix is dropped, in any case, before comparing with the branch's last segment.
	testing.expect_value(t, app.changes_worktree_folder("C:/Users/me/Projects/AIODev-agent-sources", "feat/agent-sources", main), "")
	testing.expect_value(t, app.changes_worktree_folder("C:/Users/me/Projects/aiodev-wt", "wt", main), "")
	testing.expect_value(t, app.changes_worktree_folder("C:/t3/worktrees/AIODev/Pane-Tabs", "pane-tabs", main), "")
	// The folder says more: shown whole.
	testing.expect_value(
		t, app.changes_worktree_folder("C:/Users/me/Projects/AIODev-agent-sources-prototype", "prototype/agent-sources", main),
		"AIODev-agent-sources-prototype",
	)
	testing.expect_value(t, app.changes_worktree_folder("C:/t3/AIODev/t3-4541b7e5", "t3/dropdown-icons", main), "t3-4541b7e5")
	testing.expect_value(t, app.changes_worktree_folder("C:/Users/me/Projects/AIODev", "main", main), "AIODev")
	// A detached worktree always shows its folder.
	testing.expect_value(t, app.changes_worktree_folder("C:/build/compare/abc/src", "", main), "src")
	testing.expect_value(t, app.changes_worktree_folder("C:/Users/me/Projects/AIODev-wt", "", main), "AIODev-wt")
}

@(test)
changes_worktree_groups_by_changes_then_the_week_then_the_rest :: proc(t: ^testing.T) {
	now := i64(10_000_000_000)
	day := i64(86_400_000)
	// Files for the scope come first, merged or not.
	testing.expect_value(t, app.changes_worktree_group(2, true, false, 0, 0, now), views.Changes_Worktree_Group.Changes)
	testing.expect_value(t, app.changes_worktree_group(1, false, true, 0, 0, now), views.Changes_Worktree_Group.Changes)
	// An agent's change or a branch tip's commit in the last seven days.
	testing.expect_value(t, app.changes_worktree_group(0, false, false, 0, now - day, now), views.Changes_Worktree_Group.Week)
	testing.expect_value(t, app.changes_worktree_group(0, false, false, now - 6 * day, 0, now), views.Changes_Worktree_Group.Week)
	testing.expect_value(t, app.changes_worktree_group(-1, false, false, now - day, 0, now), views.Changes_Worktree_Group.Week)
	// A detached worktree counts only by its agent.
	testing.expect_value(t, app.changes_worktree_group(0, false, true, now - day, 0, now), views.Changes_Worktree_Group.Other)
	testing.expect_value(t, app.changes_worktree_group(0, false, true, 0, now - day, now), views.Changes_Worktree_Group.Week)
	// A merged branch without files, and anything inactive, folds away.
	testing.expect_value(t, app.changes_worktree_group(0, true, false, now - day, now - day, now), views.Changes_Worktree_Group.Other)
	testing.expect_value(t, app.changes_worktree_group(0, false, false, now - 8 * day, now - 8 * day, now), views.Changes_Worktree_Group.Other)
	testing.expect_value(t, app.changes_worktree_group(0, false, false, 0, 0, now), views.Changes_Worktree_Group.Other)
}

@(test)
changes_worktree_files_match_what_each_scope_diff_shows :: proc(t: ^testing.T) {
	counts := turns.Status_Counts{staged = 2, unstaged = 3, changed = 4, untracked = 5}
	testing.expect_value(t, app.changes_worktree_files(counts, true, .Staged), 2)
	testing.expect_value(t, app.changes_worktree_files(counts, true, .Unstaged), 3)
	testing.expect_value(t, app.changes_worktree_files(counts, true, .Uncommitted), 9)
	testing.expect_value(t, app.changes_worktree_files(counts, false, .Uncommitted), -1)
}

@(private = "file")
worktree_of :: proc(name, search: string, tip: i64) -> app.Changes_Worktree {
	return {name = name, branch = name, search = search, tip = tip}
}

@(test)
changes_worktrees_order_lists_groups_folds_other_and_searches_flat :: proc(t: ^testing.T) {
	worktrees := []app.Changes_Worktree {
		worktree_of("busy", "busy c:/w/busy", 100),
		worktree_of("busier", "busier c:/w/busier", 50),
		worktree_of("recent", "recent c:/w/recent", 300),
		worktree_of("old", "old c:/w/old", 10),
		worktree_of("older", "older c:/w/older", 5),
		worktree_of("fresh", "fresh c:/w/fresh", 400),
	}
	rows := []views.Changes_Worktree_Row {
		{name = "busy", files = 2, group = .Changes},
		{name = "busier", files = 7, group = .Changes},
		{name = "recent", files = 0, group = .Week},
		{name = "old", files = 0, group = .Other},
		{name = "older", files = 1, group = .Other},
		{name = "fresh", files = 0, group = .Week},
	}
	list: [dynamic]int
	defer delete(list)
	// Most files first, then the week newest first; Other folded.
	other := app.changes_worktrees_order(worktrees, rows, nil, false, &list)
	testing.expect_value(t, other, 2)
	testing.expect(t, slice_equal(list[:], {1, 0, 5, 2}), "folded order")
	// Unfolded, Other follows, newest first.
	other = app.changes_worktrees_order(worktrees, rows, nil, true, &list)
	testing.expect_value(t, other, 2)
	testing.expect(t, slice_equal(list[:], {1, 0, 5, 2, 3, 4}), "unfolded order")
	// A search lists every match flat: those with files first, then the newest; each word must match.
	words := []string{"c:/w/"}
	_ = app.changes_worktrees_order(worktrees, rows, words, false, &list)
	testing.expect(t, slice_equal(list[:], {0, 1, 4, 5, 2, 3}), "search order")
	both := []string{"old", "c:/w/older"}
	_ = app.changes_worktrees_order(worktrees, rows, both, false, &list)
	testing.expect(t, slice_equal(list[:], {4}), "every word")
	none := []string{"zz"}
	_ = app.changes_worktrees_order(worktrees, rows, none, false, &list)
	testing.expect_value(t, len(list), 0)
}

@(test)
changes_worktree_search_matches_branch_folder_path_and_commit :: proc(t: ^testing.T) {
	state: app.App
	defer app.changes_app_destroy(&state.changes_state)
	pane := app.changes_pane_create(&state, {}, "C:/work/odin", .Repository, false)
	if pane == nil {return}
	pane.scope = .Uncommitted
	infos := []app.Worktree_Info {
		{path = "C:/work/odin", branch = "main", head = "1111111"},
		{path = "C:/work/odin-pane-tabs", branch = "feat/Pane-Tabs", head = "abcdef0"},
		{path = "D:/caches/build/src", head = "9999175"},
	}
	plain := app.Result_Plain{pane = pane.id, worktrees = infos, main_worktree = "C:/work/odin"}
	app.changes_fill_plain(&state, pane, &plain)
	search :: proc(pane: ^app.Changes_Pane, text: string) -> []int {
		_ = ui.field_set(&pane.worktree_search, text)
		app.changes_worktrees_relist(pane)
		return pane.model.worktree_list[:]
	}
	testing.expect(t, slice_equal(search(pane, "PANE"), {1}), "branch, any case")
	testing.expect(t, slice_equal(search(pane, "caches\\build"), {2}), "the path with backslashes")
	testing.expect(t, slice_equal(search(pane, "d:/caches src"), {2}), "the path and the folder")
	testing.expect(t, slice_equal(search(pane, "9999"), {2}), "the commit")
	testing.expect(t, slice_equal(search(pane, "odin main"), {0}), "every word")
	testing.expect_value(t, app.changes_worktree_tooltip(pane, &pane.model.worktrees[2]), "D:\\caches\\build\\src")
	pane.model.worktrees[1].merged = true
	tip := app.changes_worktree_tooltip(pane, &pane.model.worktrees[1])
	testing.expect(t, strings.has_prefix(tip, "C:\\work\\odin-pane-tabs\nMerged into "), tip)
}

@(private = "file")
slice_equal :: proc(a, b: []int) -> bool {
	if len(a) != len(b) {return false}
	for value, i in a {
		if value != b[i] {return false}
	}
	return true
}
