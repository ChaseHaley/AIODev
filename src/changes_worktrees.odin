package main

import "aio:turns"
import "aio:views"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:time"
import "cosmos:ui"
import "cosmos:host"

// A git scope's worktrees as the panel lists them (D-115). Each is named by its branch or commit and keeps
// what the worker said of it; the list puts first the worktrees with files for the scope, then those an agent
// changed or whose branch got a commit in the last seven days, and folds the rest under Other worktrees.
// Nothing depends on a particular tool's folders or names.

// How recent an agent's change or a branch's commit must be for a worktree to count as active.
CHANGES_WORKTREE_WEEK :: i64(7 * 24 * 60 * 60 * 1000)

// One worktree of the last git scope result. Its strings are owned.
Changes_Worktree :: struct {
	path, branch, head: string,
	// Its branch, else "detached at <head>"; its folder when that says more than the branch
	// (changes_worktree_folder); the lowercase text the search matches: branch, folder, path both ways, commit.
	name, folder, search: string,
	counts:             turns.Status_Counts,
	counted, merged:    bool,
	tip, agent:         i64,
	ago:                [16]u8,
	ago_len:            int,
}

// What the search field holds, which the keys go to: the one pressed last.
Changes_Search_Keys :: enum u8 {
	Sources,
	Worktrees,
}

// The folder a worktree row shows dimmed: its folder name, unless that says no more than the branch. A
// `<main folder>-` prefix is dropped (case aside) before comparing with the branch's last `/` segment. A
// detached worktree always shows it.
@(require_results)
changes_worktree_folder :: proc(path, branch, main: string) -> string {
	folder := changes_folder_name(path)
	if branch == "" {return folder}
	last := branch[strings.last_index_byte(branch, '/') + 1:]
	return strings.equal_fold(changes_worktree_name(path, main), last) ? "" : folder
}

// How many files a worktree has for the scope as its diff shows them; -1 until counted.
@(require_results)
changes_worktree_files :: proc(
	counts: turns.Status_Counts, counted: bool, scope: views.Changes_Scope,
) -> int {
	if !counted {return -1}
	#partial switch scope {
	case .Staged:
		return counts.staged
	case .Unstaged:
		return counts.unstaged
	}
	return counts.changed + counts.untracked
}

// The group a worktree is listed under: with files for the scope; else active this week, when an agent
// changed it in the last seven days or its branch's tip was committed then (a detached one counts only by
// its agent); else Other, as is a merged branch with no files.
@(require_results)
changes_worktree_group :: proc(
	files: int, merged, detached: bool, tip, agent, now: i64,
) -> views.Changes_Worktree_Group {
	if files > 0 {return .Changes}
	if merged {return .Other}
	since := now - CHANGES_WORKTREE_WEEK
	if agent > 0 && agent >= since {return .Week}
	if !detached && tip > 0 && tip >= since {return .Week}
	return .Other
}

// When a worktree was last active: its agent's last change or its branch tip's commit, the later.
@(private = "file", require_results)
changes_worktree_recent :: proc(worktree: ^Changes_Worktree) -> i64 {
	return max(worktree.agent, worktree.branch != "" ? worktree.tip : 0)
}

changes_worktrees_release :: proc(model: ^Changes_Model) {
	for &worktree in model.worktrees {
		delete(worktree.path)
		delete(worktree.branch)
		delete(worktree.head)
		delete(worktree.name)
		delete(worktree.folder)
		delete(worktree.search)
	}
	delete(model.worktrees)
	delete(model.worktree_rows)
	delete(model.worktree_list)
	model.worktrees, model.worktree_rows, model.worktree_list = {}, {}, {}
	model.worktree_other, model.worktree_follow = 0, -1
}

// Keeps a copy of a git scope result's worktrees, named, and lists them.
changes_worktrees_set :: proc(app: ^App, pane: ^Changes_Pane, r: ^Result_Plain) {
	model := &pane.model
	changes_worktrees_release(model)
	temp := context.temp_allocator
	for info in r.worktrees {
		name := info.branch
		if name == "" {name = info.head != "" ? fmt.tprintf("detached at %s", info.head) : "detached"}
		folder := changes_worktree_folder(info.path, info.branch, r.main_worktree)
		backslashed, _ := strings.replace_all(info.path, "/", "\\", temp)
		parts := [?]string{info.branch, changes_folder_name(info.path), info.path, backslashed, info.head}
		worktree := Changes_Worktree {
			path    = strings.clone(info.path),
			branch  = strings.clone(info.branch),
			head    = strings.clone(info.head),
			name    = strings.clone(name),
			folder  = strings.clone(folder),
			search  = strings.to_lower(strings.join(parts[:], " ", temp)),
			counts  = info.counts,
			counted = info.counted,
			merged  = info.merged,
			tip     = info.tip,
			agent   = info.agent,
		}
		if strings.equal_fold(info.path, r.followed) {model.worktree_follow = len(model.worktrees)}
		append(&model.worktrees, worktree)
	}
	resize(&model.worktree_rows, len(model.worktrees))
	changes_worktrees_list(app, pane)
}

// Takes the counts the worker posted after the results that lacked them, for every pane listing those
// worktrees.
changes_worktree_counts :: proc(app: ^App, counts: []Worktree_Count) {
	changed := false
	for pane in app.changes_panes {
		touched := false
		for count in counts {
			for &worktree in pane.model.worktrees {
				if !strings.equal_fold(worktree.path, count.path) {continue}
				worktree.counts, worktree.counted = count.counts, true
				touched = true
			}
		}
		if touched {
			changes_worktrees_list(app, pane)
			changed = true
		}
	}
	if changed {mark_all_dirty(app)}
}

// The minute moved on: ages and the week's edge move with it. True when the list was made again.
@(require_results)
changes_worktrees_age :: proc(app: ^App, pane: ^Changes_Pane) -> bool {
	if len(pane.model.worktrees) == 0 {return false}
	if changes_minute(host.clock_wall(&app.clock)) == pane.model.worktree_aged {return false}
	changes_worktrees_list(app, pane)
	return true
}

// Works out each worktree's row for the pane's scope at the wall clock's time and lists them.
changes_worktrees_list :: proc(app: ^App, pane: ^Changes_Pane) {
	model := &pane.model
	wall := host.clock_wall(&app.clock)
	now := time.to_unix_nanoseconds(wall) / 1_000_000
	offset := local_offset_seconds(wall)
	model.worktree_aged = changes_minute(wall)
	for &worktree, i in model.worktrees {
		recent := changes_worktree_recent(&worktree)
		worktree.ago_len = 0
		if recent > 0 {worktree.ago_len = len(changes_ago(recent, now, offset, worktree.ago[:]))}
		files := changes_worktree_files(worktree.counts, worktree.counted, pane.scope)
		detached := worktree.branch == ""
		model.worktree_rows[i] = {
			name   = worktree.name,
			folder = worktree.folder,
			ago    = string(worktree.ago[:worktree.ago_len]),
			files  = files,
			merged = worktree.merged,
			group  = changes_worktree_group(files, worktree.merged, detached, worktree.tip, worktree.agent, now),
		}
	}
	changes_worktrees_relist(pane)
}

// Lists the worktrees again for the search and the fold, keeping the keys' highlight on a listed row.
changes_worktrees_relist :: proc(pane: ^Changes_Pane) {
	model := &pane.model
	temp := context.temp_allocator
	words := strings.fields(strings.to_lower(ui.field_string(&pane.worktree_search), temp), temp)
	model.worktree_other = changes_worktrees_order(
		model.worktrees[:], model.worktree_rows[:], words, pane.worktree_other_open, &model.worktree_list,
	)
	pane.worktree_highlight = min(pane.worktree_highlight, len(model.worktree_list) - 1)
}

// Lists the worktrees into `list` and returns how many fold into Other worktrees. Without `words`: those
// with files for the scope, most files first; those active this week, newest first; and, when `open`, the
// rest, newest first. With `words`, every worktree whose search text holds each word, those with files first,
// then the newest. Ties go to the name.
@(require_results)
changes_worktrees_order :: proc(
	worktrees: []Changes_Worktree,
	rows: []views.Changes_Worktree_Row,
	words: []string,
	open: bool,
	list: ^[dynamic]int,
) -> (
	other: int,
) {
	clear(list)
	for &worktree, i in worktrees {
		if len(words) > 0 {
			matched := true
			for word in words {
				if !strings.contains(worktree.search, word) {
					matched = false
					break
				}
			}
			if matched {append(list, i)}
			continue
		}
		if rows[i].group == .Other {
			other += 1
			if !open {continue}
		}
		append(list, i)
	}
	Order :: struct {
		worktrees: []Changes_Worktree,
		rows:      []views.Changes_Worktree_Row,
		flat:      bool,
	}
	order := Order{worktrees, rows, len(words) > 0}
	slice.sort_by_with_data(list[:], proc(a, b: int, data: rawptr) -> bool {
		order := (^Order)(data)
		ra, rb := order.rows[a], order.rows[b]
		if order.flat {
			if (ra.files > 0) != (rb.files > 0) {return ra.files > 0}
		} else {
			if ra.group != rb.group {return ra.group < rb.group}
			if ra.group == .Changes && ra.files != rb.files {return ra.files > rb.files}
		}
		recent_a := changes_worktree_recent(&order.worktrees[a])
		recent_b := changes_worktree_recent(&order.worktrees[b])
		if recent_a != recent_b {return recent_a > recent_b}
		return order.worktrees[a].name < order.worktrees[b].name
	}, &order)
	return
}

// Points the view at the worktrees the model keeps, the list, and the pane's search, highlight and pick.
changes_worktrees_view :: proc(pane: ^Changes_Pane) {
	model, view := &pane.model, &pane.model.view
	view.worktree_rows, view.worktree_list = model.worktree_rows[:], model.worktree_list[:]
	view.worktree_follow, view.worktree_other = model.worktree_follow, model.worktree_other
	view.worktree_search_focused = pane.search_keys == .Worktrees && !views.changes_scope_turns(pane.scope)
	view.worktree_other_open = pane.worktree_other_open
	view.worktree_search, view.worktree_highlight = &pane.worktree_search, pane.worktree_highlight
	view.worktree_current = -1
	if pane.worktree_pick == "" {return}
	for worktree, i in model.worktrees {
		if strings.equal_fold(worktree.path, pane.worktree_pick) {view.worktree_current = i}
	}
}

// Shows the worktree at `path`, or follows the agent for "". Asks again when it changed.
changes_worktree_pick :: proc(app: ^App, pane: ^Changes_Pane, path: string) {
	if path == pane.worktree_pick {return}
	cloned := strings.clone(path)
	delete(pane.worktree_pick)
	pane.worktree_pick = cloned
	changes_model_changed(app, pane)
}

// The worktree listed at `listed`, nil when there is none.
@(require_results)
changes_worktree_listed :: proc(pane: ^Changes_Pane, listed: int) -> ^Changes_Worktree {
	model := &pane.model
	if listed < 0 || listed >= len(model.worktree_list) {return nil}
	return &model.worktrees[model.worktree_list[listed]]
}

// A worktree's tooltip: its absolute path with backslashes and, when merged, what into. In temporary memory.
@(require_results)
changes_worktree_tooltip :: proc(pane: ^Changes_Pane, worktree: ^Changes_Worktree) -> string {
	if worktree == nil {return ""}
	path, _ := strings.replace_all(worktree.path, "/", "\\", context.temp_allocator)
	if !worktree.merged {return path}
	into := ""
	if plain, ok := pane.model.content.(Result_Plain); ok {into = plain.main_branch}
	return fmt.tprintf("%s\nMerged into %s", path, into)
}

// Shows or hides the worktrees folded under Other worktrees.
changes_worktree_other_toggle :: proc(pane: ^Changes_Pane) {
	pane.worktree_other_open = !pane.worktree_other_open
	changes_worktrees_relist(pane)
}

// The groups as the state report names them.
CHANGES_WORKTREE_GROUPS :: [views.Changes_Worktree_Group]string {
	.Changes = "changes",
	.Week    = "week",
	.Other   = "other",
}
