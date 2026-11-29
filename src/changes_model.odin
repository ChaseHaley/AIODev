package main

import "aio:syntax"
import "aio:turns"
import "aio:views"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:time"
import "cosmos:ui"
import "cosmos:host"

// What an Agent changes pane shows: the turn worker reads git and the recorded segments off the main
// thread, and this file turns its results into the pane's views.Changes_View. The model owns the current
// result; the view borrows the diff from it, and owns the arrays that sit beside it.

@(private = "file")
WORKTREE_FOLLOW_LABEL :: "Follow the agent"

@(private = "file")
LIVE_DETAIL :: "Working\u2026"

// An agent the panel lists, kept from the last result that read them. What the worker said of it is
// owned: its newest title that is not an error, cleaned (changes_title_clean); its newest title as
// recorded; the warning that one gives when it is an error; its work tree's name; its most changed files.
// What the panel shows of it is kept up by changes_sources_refresh: its name and the lowercase text the
// search matches (owned), and when it last worked, which views.Changes_Agent.ago borrows.
Changes_Agent :: struct {
	session:                     turns.Session,
	title, raw, error, worktree: string,
	files:                       [TURN_AGENT_FILES]string,
	turns:                       int,
	live:                        bool,
	latest:                      i64,
	name, search:                string,
	ago:                         [16]u8,
	ago_len:                     int,
}

// Whether the turn hooks are installed in the harness settings that exist.
Changes_Hooks :: enum u8 {
	Unknown,
	Present,
	Missing,
}

// The five events the turn hooks install, as they follow `turn-hook <harness>` in the command.
@(private = "file")
HOOK_EVENTS :: [?]string{"prompt", "stop", "edit", "tool-start", "tool-end"}

// Whether a harness settings directory that exists lacks any of the turn hooks. A directory that does
// not exist is a harness the user does not run, so it offers nothing.
@(require_results)
changes_hooks_missing :: proc(claude_directory, codex_directory, agy_directory: string) -> bool {
	claude := hooks_file_missing(claude_directory, "settings.json", "claude")
	codex := hooks_file_missing(codex_directory, "hooks.json", "codex")
	return claude || codex || hooks_file_missing(agy_directory, "hooks.json", "agy")
}

@(private = "file")
hooks_file_missing :: proc(directory, file, harness: string) -> bool {
	if directory == "" || !os.is_dir(directory) {return false}
	path, err := filepath.join({directory, file}, context.temp_allocator)
	if err != nil {return false}
	data, read_error := os.read_entire_file(path, context.temp_allocator)
	if read_error != nil {return true}
	for event in HOOK_EVENTS {
		if !strings.contains(string(data), fmt.tprintf("turn-hook %s %s", harness, event)) {return true}
	}
	return false
}

// Sets the panel's hooks button from the recording setting and the app's cached hook check, which reads the
// settings files only when it is unknown.
@(private = "file")
changes_hooks_sync :: proc(app: ^App, model: ^Changes_Model) {
	if !model.recording {
		model.view.hooks_offer = false
		return
	}
	if app.turn_hooks == .Unknown {
		missing := changes_hooks_missing(
			harness_directory("CLAUDE_CONFIG_DIR", ".claude"),
			harness_directory("CODEX_HOME", ".codex"),
			agy_config_directory(),
		)
		app.turn_hooks = missing ? .Missing : .Present
	}
	model.view.hooks_offer = app.turn_hooks == .Missing
}

// The turn hooks were installed or changed on disk: the next look re-reads them, and every pane takes it.
changes_hooks_refresh :: proc(app: ^App) {
	app.turn_hooks = .Unknown
	for pane in app.changes_panes {changes_hooks_sync(app, &pane.model)}
	mark_all_dirty(app)
}

// The notice and its detail for a finished read. Turn scopes with no rows say why: recording is off,
// or no turn has been recorded yet.
@(require_results)
changes_notice_of :: proc(
	err: turns.Error,
	turn_scope, recording: bool,
	rows, files: int,
) -> (
	views.Changes_Notice,
	string,
) {
	switch err {
	case .None:
	case .Git_Missing:
		return .Git_Missing, ""
	case .Not_Repository:
		return .Not_Repository, ""
	case .Out_Of_Memory:
		return .Failed, "Out of memory."
	case .Failed:
		return .Failed, "Git could not read the changes. The log has the details."
	}
	if turn_scope && rows == 0 {return recording ? .No_Turns : .Recording_Off, ""}
	if files == 0 {return .No_Changes, ""}
	return .None, ""
}

// Where the ids `wanted` sit in `ids`, as the first and last index; -1, -1 when none does.
@(require_results)
changes_ids_range :: proc(ids, wanted: []u64) -> (first, last: int) {
	first, last = -1, -1
	for id in wanted {
		i := changes_index_of(ids, id)
		if i < 0 {continue}
		first = first < 0 ? i : min(first, i)
		last = max(last, i)
	}
	return
}

@(private = "file", require_results)
changes_index_of :: proc(ids: []u64, id: u64) -> int {
	for candidate, i in ids {if candidate == id {return i}}
	return -1
}

@(private = "file", require_results)
changes_row_id :: proc(model: ^Changes_Model, index: int) -> (u64, bool) {
	if index < 0 || index >= len(model.row_ids) {return 0, false}
	return model.row_ids[index], true
}

// How long ago a Unix-millisecond time was, as the Activity rows say it, to the minute.
@(require_results)
changes_age_text :: proc(at_ms: i64, now: time.Time) -> string {
	at := time.unix(at_ms / 1000, (at_ms % 1000) * 1_000_000)
	if time.diff(at, now) < time.Minute {return "just now"}
	return fmt.tprintf("%s ago", status_age(at, now))
}

@(private = "file", require_results)
changes_minute :: proc(now: time.Time) -> i64 {
	return time.to_unix_seconds(now) / 60
}

// The name the toolbar shows: the last folder of the pane's directory.
@(private = "file", require_results)
changes_folder_name :: proc(directory: string) -> string {
	trimmed := strings.trim_right(directory, "/\\")
	if trimmed == "" {return ""}
	return filepath.base(trimmed)
}

@(private = "file", require_results)
changes_clone_text :: proc(text: string) -> string {
	if text == "" {return ""}
	cloned, err := strings.clone(text)
	return err == nil ? cloned : ""
}

@(private = "file")
changes_text_set :: proc(slot: ^string, text: string) {
	delete(slot^)
	slot^ = changes_clone_text(text)
}

@(private = "file")
changes_notice_set :: proc(model: ^Changes_Model, notice: views.Changes_Notice, detail := "") {
	model.view.notice = notice
	changes_text_set(&model.view.detail, detail)
}

// Copies a session's strings; on failure nothing is kept.
@(require_results)
changes_session_clone :: proc(session: turns.Session) -> (cloned: turns.Session, ok: bool) {
	pane_key, pane_error := strings.clone(session.pane_key)
	harness, harness_error := strings.clone(session.harness)
	id, id_error := strings.clone(session.session)
	cloned = {pane_key = pane_key, harness = harness, session = id}
	if pane_error != nil || harness_error != nil || id_error != nil {
		changes_session_delete(&cloned)
		return {}, false
	}
	return cloned, true
}

changes_session_delete :: proc(session: ^turns.Session) {
	delete(session.pane_key)
	delete(session.harness)
	delete(session.session)
	session^ = {}
}

// Whether two sessions are one agent: by session id when both know it, else by the pane that ran it.
@(require_results)
changes_session_same :: proc(a, b: turns.Session) -> bool {
	if a.session != "" && b.session != "" {return a.session == b.session}
	return a.pane_key != "" && a.pane_key == b.pane_key
}

// The title of the pane an agent runs in, cleaned, while that pane is open; "" and false once it is gone.
@(private = "file", require_results)
changes_pane_title :: proc(app: ^App, session: turns.Session) -> (title: string, open: bool) {
	if session.pane_key == "" {return}
	entry := turn_entry_find(app, session.pane_key)
	if entry == nil {return}
	if _, _, found := session_pane_find(app, entry.id); !found {return}
	return changes_title_clean(session_display_title(entry)), true
}

@(private = "file")
changes_agent_release :: proc(agent: ^Changes_Agent) {
	changes_session_delete(&agent.session)
	delete(agent.title)
	delete(agent.raw)
	delete(agent.error)
	delete(agent.worktree)
	for file in agent.files {delete(file)}
	delete(agent.name)
	delete(agent.search)
}

@(private = "file")
changes_agents_release :: proc(model: ^Changes_Model) {
	for &agent in model.agents {changes_agent_release(&agent)}
	delete(model.agents)
	delete(model.agent_rows)
	model.agents, model.agent_rows = nil, nil
	clear(&model.agent_list)
}

// Keeps a copy of a result's agents, so the panel lists them while the next read runs. `main` is the
// repository's main work tree, whose folder name the agents' work tree names drop.
@(private = "file")
changes_agents_set :: proc(model: ^Changes_Model, agents: []Turn_Agent, main: string) {
	kept, err := make([]Changes_Agent, len(agents))
	if err != nil {return}
	rows, rows_error := make([]views.Changes_Agent, len(agents))
	if rows_error != nil {
		delete(kept)
		return
	}
	for agent, i in agents {
		session, _ := changes_session_clone(agent.session)
		worktree := agent.worktree != "" ? changes_worktree_name(agent.worktree, main) : ""
		kept[i] = {
			session  = session,
			title    = changes_clone_text(changes_title_clean(agent.title)),
			raw      = changes_clone_text(agent.newest),
			error    = changes_clone_text(changes_title_error(agent.newest)),
			worktree = changes_clone_text(worktree),
			turns    = agent.turns,
			live     = agent.live,
			latest   = agent.latest,
		}
		for file, k in agent.files {kept[i].files[k] = changes_clone_text(file)}
	}
	changes_agents_release(model)
	model.agents, model.agent_rows = kept, rows
}

@(private = "file")
changes_source_label_set :: proc(pane: ^Changes_Pane) {
	labels := views.CHANGES_SCOPE_LABELS
	pane.model.view.source_label = pane.scope == .Agent ? pane.model.agent_label : labels[pane.scope]
}

// Names the agents and says when each last worked and which group it is listed under, and names the
// pane's own agent, which may not be listed yet. Names follow changes_agent_base_name, and agents that
// share one are told apart by a file (changes_agent_names_settle). Lists them again when anything
// changed, such as the title of the pane an agent runs in or the minute; true then.
changes_sources_refresh :: proc(app: ^App, pane: ^Changes_Pane) -> bool {
	model := &pane.model
	temp := context.temp_allocator
	wall := host.clock_wall(&app.clock)
	now := time.to_unix_nanoseconds(wall) / 1_000_000
	offset := local_offset_seconds(wall)
	count := len(model.agents)
	names := make([]string, count, temp)
	files := make([][TURN_AGENT_FILES]string, count, temp)
	opens := make([]bool, count, temp)
	for &agent, i in model.agents {
		title: string
		title, opens[i] = changes_pane_title(app, agent.session)
		program := agent.session.harness
		names[i] = changes_agent_base_name(agent.title, title, program, agent.worktree, agent.files[:])
		files[i] = agent.files
	}
	changes_agent_names_settle(names, files)
	changed := false
	for &agent, i in model.agents {
		if agent.name != names[i] || agent.search == "" {
			changes_text_set(&agent.name, names[i])
			parts := [?]string{names[i], agent.session.harness, agent.worktree, agent.raw}
			named := []string{strings.join(parts[:], " ", temp), strings.join(agent.files[:], " ", temp)}
			changes_text_set(&agent.search, strings.to_lower(strings.join(named, " ", temp), temp))
			changed = true
		}
		buf: [16]u8
		ago := changes_ago(agent.latest, now, offset, buf[:])
		if ago != string(agent.ago[:agent.ago_len]) {
			agent.ago_len = copy(agent.ago[:], ago)
			changed = true
		}
		rank, caption := changes_agent_group(agent.live, opens[i], agent.latest, now, offset)
		row := views.Changes_Agent {
			name     = agent.name,
			program  = agent.session.harness,
			worktree = agent.worktree != agent.name ? agent.worktree : "",
			error    = agent.error,
			ago      = string(agent.ago[:agent.ago_len]),
			turns    = agent.turns,
			live     = agent.live,
			open     = opens[i],
			group    = rank,
			caption  = caption,
		}
		if model.agent_rows[i] != row {
			model.agent_rows[i] = row
			changed = true
		}
	}
	own := changes_own_agent(pane)
	label := own >= 0 ? names[own] : ""
	if own < 0 {
		title, _ := changes_pane_title(app, pane.agent)
		label = changes_agent_base_name("", title, pane.agent.harness, "", nil)
	}
	if label != model.agent_label {
		changes_text_set(&model.agent_label, label)
		changed = true
	}
	if changed || len(model.agent_list) == 0 {changes_sources_list(pane)}
	changes_source_label_set(pane)
	return changed
}

// Lists the agents the panel shows: those whose search text holds every word of the search, in any case, or
// with no search every agent, grouped by rank and newest first within a group. The keys' highlight stays on a
// listed row.
changes_sources_list :: proc(pane: ^Changes_Pane) {
	model := &pane.model
	temp := context.temp_allocator
	clear(&model.agent_list)
	words := strings.fields(strings.to_lower(ui.field_string(&pane.source_search), temp), temp)
	if len(words) == 0 {
		for rank in CHANGES_GROUP_WORKING ..= CHANGES_GROUP_OLDER {
			for row, i in model.agent_rows {
				if row.group == rank {append(&model.agent_list, i)}
			}
		}
	} else {
		for agent, i in model.agents {
			matches := true
			for word in words {
				if !strings.contains(agent.search, word) {
					matches = false
					break
				}
			}
			if matches {append(&model.agent_list, i)}
		}
	}
	pane.source_highlight = min(pane.source_highlight, len(model.agent_list) - 1)
}

// Points the view at the agents the model keeps and the list, the search and its highlight the pane keeps.
changes_sources_view :: proc(pane: ^Changes_Pane) {
	view := &pane.model.view
	view.agents, view.agent_rows = pane.model.agent_rows, pane.model.agent_list[:]
	view.source_search, view.source_highlight = &pane.source_search, pane.source_highlight
	view.source_agent = changes_own_agent(pane)
}

@(private = "file")
changes_selection_reset :: proc(pane: ^Changes_Pane) {
	pane.anchor, pane.cursor = -1, -1
	pane.model.view.first, pane.model.view.last = -1, -1
}

changes_scope_set :: proc(app: ^App, pane: ^Changes_Pane, scope: views.Changes_Scope) {
	if scope == pane.scope {return}
	pane.scope = scope
	changes_selection_reset(pane)
	changes_model_changed(app, pane)
}

// Follows another agent and shows its turns.
changes_agent_set :: proc(app: ^App, pane: ^Changes_Pane, agent: turns.Session) {
	current := pane.agent
	unchanged := agent.pane_key == current.pane_key && agent.harness == current.harness &&
		agent.session == current.session
	if pane.scope == .Agent && unchanged {return}
	cloned, ok := changes_session_clone(agent)
	if !ok {return}
	changes_session_delete(&pane.agent)
	pane.agent = cloned
	pane.scope = .Agent
	// The rows shown are another agent's.
	if pane.model.loaded {changes_model_clear(pane)}
	changes_selection_reset(pane)
	_ = changes_sources_refresh(app, pane)
	changes_model_changed(app, pane)
}

// Picks source row `row` of the panel (views.changes_source_row_target): an agent shows its turns, the others
// name a scope.
changes_source_pick :: proc(app: ^App, pane: ^Changes_Pane, row: int) {
	changes_sources_view(pane)
	scope, agent, ok := views.changes_source_row_target(&pane.model.view, row)
	if !ok {return}
	if scope != .Agent {
		changes_scope_set(app, pane, scope)
	} else if agent >= 0 && agent < len(pane.model.agents) {
		changes_agent_set(app, pane, pane.model.agents[agent].session)
	}
}

// A pane opened before its agent's first turn knows only the pane; the recorder learns the session when
// a turn begins, and the pane takes it then.
@(private = "file")
changes_agent_learn :: proc(app: ^App, pane: ^Changes_Pane) {
	if pane.agent.session != "" || pane.agent.pane_key == "" {return}
	known := turn_recorder_session(app, pane.agent.pane_key)
	if known.session == "" {return}
	cloned, ok := changes_session_clone(known)
	if !ok {return}
	changes_session_delete(&pane.agent)
	pane.agent = cloned
	_ = changes_sources_refresh(app, pane)
}

// The files a result lists and what runs parallel to them, borrowed from the result.
Changes_Diff :: struct {
	files:             []turns.Diff_File,
	// Parallel to files, or empty.
	highlights:        []syntax.File_Lines,
	marked, ambiguous: []bool,
}

// Frees the shown files' arrays; the result's files stay.
@(private = "file")
changes_shown_release :: proc(model: ^Changes_Model) {
	view := &model.view
	delete(view.marked)
	delete(view.ambiguous)
	delete(view.collapsed)
	delete(model.faded)
	delete(model.file_index)
	delete(model.shown_files)
	delete(model.shown_highlights)
	view.marked, view.ambiguous, view.collapsed = nil, nil, nil
	model.faded, model.file_index, model.shown_files, model.shown_highlights = nil, nil, nil, nil
	view.files, view.highlights = nil, nil
	view.total_files, view.hidden_count, view.any_expanded = 0, 0, false
	view.shown_added, view.shown_removed, view.total_added, view.total_removed = 0, 0, 0, 0
}

// Frees what the view owns beside the result: the row arrays, the file list's labels and the shown files.
@(private = "file")
changes_view_release :: proc(model: ^Changes_Model) {
	view := &model.view
	delete(view.turns)
	delete(model.row_ids)
	for detail in model.details {delete(detail)}
	delete(model.details)
	for title in model.titles {delete(title)}
	delete(model.titles)
	for age in model.ages {delete(age)}
	delete(model.ages)
	for label in model.file_labels {delete(label)}
	delete(model.file_labels)
	for path in model.file_paths {delete(path)}
	delete(model.file_paths)
	delete(model.file_rows)
	view.turns, model.row_ids, model.details, model.titles, model.ages = nil, nil, nil, nil, nil
	model.file_labels, model.file_paths, model.file_rows = nil, nil, nil
	changes_shown_release(model)
	model.diff = {}
}

@(private = "file", require_results)
changes_view_alloc :: proc(model: ^Changes_Model, rows, files: int) -> bool {
	view := &model.view
	turn_rows, turn_error := make([]views.Changes_Turn, rows)
	ids, ids_error := make([]u64, rows)
	details, details_error := make([]string, rows)
	titles, titles_error := make([]string, rows)
	ages, ages_error := make([]string, rows)
	labels, labels_error := make([]string, files)
	paths, paths_error := make([]string, files)
	rows_list, rows_error := make([]ui.Dropdown_Row, files)
	if turn_error != nil || ids_error != nil || details_error != nil || titles_error != nil ||
	   ages_error != nil || labels_error != nil || paths_error != nil || rows_error != nil {
		delete(turn_rows)
		delete(ids)
		delete(details)
		delete(titles)
		delete(ages)
		delete(labels)
		delete(paths)
		delete(rows_list)
		return false
	}
	view.turns, model.row_ids, model.details, model.titles, model.ages = turn_rows, ids, details, titles, ages
	model.file_labels, model.file_paths, model.file_rows = labels, paths, rows_list
	return true
}

// Says when each listed turn ended, as the detail under the strip ("5m ago") and the turn rows ("5m", "Fri")
// say it; an open turn is working.
@(private = "file")
changes_turn_ages_set :: proc(model: ^Changes_Model, rows: []Turn_Row, now: time.Time) {
	view := &model.view
	now_ms := time.to_unix_nanoseconds(now) / 1_000_000
	offset := local_offset_seconds(now)
	for row, i in rows {
		at := row.ended > 0 ? row.ended : row.started
		delete(model.details[i])
		delete(model.ages[i])
		buf: [16]u8
		model.details[i] = changes_clone_text(row.live ? LIVE_DETAIL : changes_age_text(at, now))
		model.ages[i] = changes_clone_text(row.live ? "" : changes_ago(at, now_ms, offset, buf[:]))
		view.turns[i].detail, view.turns[i].ago = model.details[i], model.ages[i]
	}
}

// The path a file goes by: its new path, or the old one for a deleted file.
@(require_results)
changes_file_path :: proc(file: turns.Diff_File) -> string {
	return file.status == .Deleted || file.new_path == "" ? file.old_path : file.new_path
}

// The path a renamed or copied file had, which its header shows before the new one; "" for other files.
@(require_results)
changes_file_old_path :: proc(file: turns.Diff_File) -> string {
	moved := file.status == .Renamed || file.status == .Copied
	return moved && file.old_path != "" && file.old_path != file.new_path ? file.old_path : ""
}

// The file list's row for a file: its status badge, its name and folder, its marks and its counts. `listed`
// is the file's entry in file_paths, which ends with the path, so the name and the folder borrow from it.
@(private = "file", require_results)
changes_file_row :: proc(file: turns.Diff_File, listed: string, marked, ambiguous: bool) -> ui.Dropdown_Row {
	path := changes_file_path(file)
	path = listed[len(listed) - len(path):]
	folder, name := "", path
	if at := strings.last_index_byte(path, '/'); at >= 0 {
		folder, name = path[:at], path[at + 1:]
	}
	row := ui.Dropdown_Row {
		badge      = changes_status_mark(file.status),
		badge_tint = views.changes_status_tint(file.status),
		primary    = name,
		secondary  = folder,
	}
	if !file.binary {row.added, row.removed = file.added, file.removed}
	count := 0
	if marked {
		row.marks[count] = {.Warning, .Warning}
		count += 1
	}
	if ambiguous {row.marks[count] = {.Info, .Info}}
	return row
}

// Takes a result's files: the file list's labels name every one, its search matches the paths as the
// headers show them, and the view shows the files the filter lets through. False when memory ran out.
@(private = "file", require_results)
changes_files_fill :: proc(pane: ^Changes_Pane, diff: Changes_Diff) -> bool {
	model := &pane.model
	model.diff = diff
	for file, i in diff.files {
		path := changes_file_path(file)
		mark := changes_status_mark(file.status)
		label := fmt.tprintf("%s %s  +%d \u2212%d", mark, path, file.added, file.removed)
		model.file_labels[i] = changes_clone_text(label)
		old := changes_file_old_path(file)
		model.file_paths[i] = changes_clone_text(old != "" ? fmt.tprintf("%s \u2192 %s", old, path) : path)
		model.file_rows[i] = changes_file_row(file, model.file_paths[i], i < len(diff.marked) && diff.marked[i],
			i < len(diff.ambiguous) && diff.ambiguous[i])
	}
	model.file_serial += 1
	return changes_view_filter(pane)
}

// Puts in view.files the result's files the pane's filter shows or that were picked from the file list,
// with their marks, folds and highlights, and counts the rest. The result is in memory, so the worker is
// not asked. False when memory ran out, which leaves no file shown.
@(require_results)
changes_view_filter :: proc(pane: ^Changes_Pane) -> bool {
	model, view := &pane.model, &pane.model.view
	changes_shown_release(model)
	view.revision += 1
	files := model.diff.files
	faded, faded_error := make([]bool, len(files))
	if faded_error != nil {return false}
	model.faded = faded
	hidden := 0
	for file, i in files {
		path := changes_file_path(file)
		shows := changes_filter_shows(&pane.filter, path, changes_file_old_path(file))
		faded[i] = path not_in pane.revealed && !shows
		if faded[i] {hidden += 1}
	}
	shown := len(files) - hidden
	highlighted := len(model.diff.highlights) == len(files)
	index, index_error := make([]int, shown)
	entries, entries_error := make([]turns.Diff_File, shown)
	marked, marked_error := make([]bool, shown)
	ambiguous, ambiguous_error := make([]bool, shown)
	collapsed, collapsed_error := make([]bool, shown)
	highlights: []syntax.File_Lines
	highlights_error: mem.Allocator_Error
	if highlighted {highlights, highlights_error = make([]syntax.File_Lines, shown)}
	if index_error != nil || entries_error != nil || marked_error != nil || ambiguous_error != nil ||
	   collapsed_error != nil || highlights_error != nil {
		delete(index)
		delete(entries)
		delete(marked)
		delete(ambiguous)
		delete(collapsed)
		delete(highlights)
		return false
	}
	at := 0
	for file, i in files {
		view.total_added += file.added
		view.total_removed += file.removed
		if faded[i] {continue}
		index[at], entries[at] = i, file
		marked[at] = i < len(model.diff.marked) && model.diff.marked[i]
		ambiguous[at] = i < len(model.diff.ambiguous) && model.diff.ambiguous[i]
		_, folded := model.folded[file.new_path]
		collapsed[at] = folded
		if highlighted {highlights[at] = model.diff.highlights[i]}
		view.shown_added += file.added
		view.shown_removed += file.removed
		at += 1
	}
	model.file_index, model.shown_files, model.shown_highlights = index, entries, highlights
	view.marked, view.ambiguous, view.collapsed = marked, ambiguous, collapsed
	view.files, view.highlights = entries, highlights
	view.total_files, view.hidden_count = len(files), hidden
	changes_expanded_sync(view)
	return true
}

// The filter or the files picked past it changed: the view shows what they let through now, and the
// comments find their lines again.
changes_model_refilter :: proc(pane: ^Changes_Pane) {
	if !changes_view_filter(pane) {changes_notice_set(&pane.model, .Failed, "Out of memory.")}
	changes_comments_reanchor(pane)
}

// The letter a file header shows for a file's status.
@(private = "file", require_results)
changes_status_mark :: proc(status: turns.File_Status) -> string {
	switch status {
	case .Modified:
		return "M"
	case .Added:
		return "A"
	case .Deleted:
		return "D"
	case .Renamed:
		return "R"
	case .Copied:
		return "C"
	}
	return "M"
}

// Whether some shown file is expanded, which the fold button reads to collapse rather than expand.
@(private = "file")
changes_expanded_sync :: proc(view: ^views.Changes_View) {
	view.any_expanded = false
	for _, i in view.files {
		if i >= len(view.collapsed) || !view.collapsed[i] {
			view.any_expanded = true
			return
		}
	}
}

// Folds or unfolds a file and remembers it by path, so the next result keeps it.
changes_model_fold :: proc(model: ^Changes_Model, index: int) {
	view := &model.view
	if index < 0 || index >= len(view.collapsed) || index >= len(view.files) {return}
	view.collapsed[index] = !view.collapsed[index]
	view.revision += 1
	changes_expanded_sync(view)
	path := view.files[index].new_path
	if view.collapsed[index] {
		if path in model.folded {return}
		if key, err := strings.clone(path); err == nil {model.folded[key] = {}}
	} else if key, _ := delete_key(&model.folded, path); key != "" {
		delete(key)
	}
}

// Folds every file of the result, the ones the filter hides too, or unfolds them all; remembered by path
// as one fold is.
changes_model_fold_all :: proc(model: ^Changes_Model, collapse: bool) {
	view := &model.view
	for file in model.diff.files {
		path := file.new_path
		if !collapse {
			if key, _ := delete_key(&model.folded, path); key != "" {delete(key)}
		} else if path not_in model.folded {
			if key, err := strings.clone(path); err == nil {model.folded[key] = {}}
		}
	}
	for file, i in view.files {
		if i < len(view.collapsed) {view.collapsed[i] = file.new_path in model.folded}
	}
	view.revision += 1
	changes_expanded_sync(view)
}

// Replaces the view's turns and diff with a turn query's, and the agents the panel lists. Nothing here
// takes the result: the view borrows its diff until the next fill, and whoever owns the result keeps it
// alive.
changes_fill_query :: proc(
	app: ^App,
	pane: ^Changes_Pane,
	q: ^Result_Query,
	now: time.Time,
	recording: bool,
) {
	model, view := &pane.model, &pane.model.view
	anchor_id, anchored := changes_row_id(model, pane.anchor)
	cursor_id, cursored := changes_row_id(model, pane.cursor)
	changes_view_release(model)
	if q.error == .None {changes_agents_set(model, q.agents, q.main_worktree)}
	_ = changes_sources_refresh(app, pane)
	changes_text_set(&model.repository_key, q.repository)
	label := q.error == .None ? changes_folder_name(q.worktree) : ""
	changes_text_set(&view.repository, label)
	changes_text_set(&view.worktree, "")
	view.following = false
	view.first, view.last, view.omitted = -1, -1, 0
	pane.anchor, pane.cursor = -1, -1
	model.loaded, model.shown = true, pane.scope
	view.revision += 1
	if !changes_view_alloc(model, len(q.rows), len(q.diff.files)) {
		changes_notice_set(model, .Failed, "Out of memory.")
		return
	}
	model.aged = changes_minute(now)
	all_agents := pane.scope == .Repository
	for row, i in q.rows {
		model.row_ids[i] = row.id
		if changes_title_error(row.title) == "" {
			model.titles[i] = changes_clone_text(changes_title_clean(row.title))
		}
		view.turns[i] = {
			title   = model.titles[i],
			files   = row.files,
			added   = row.added,
			removed = row.removed,
			between = row.kind == .Between,
			live    = row.live,
			failed  = row.end_state == .Error,
			agent   = all_agents ? row.agent : -1,
		}
	}
	changes_turn_ages_set(model, q.rows, now)
	diff := Changes_Diff{q.diff.files, q.highlights, q.marked, q.ambiguous}
	if !changes_files_fill(pane, diff) {
		changes_notice_set(model, .Failed, "Out of memory.")
		return
	}
	view.first, view.last = changes_ids_range(model.row_ids, q.selected)
	// An end of the selection the result no longer holds is forgotten, so the keys start over.
	if anchored {pane.anchor = changes_index_of(model.row_ids, anchor_id)}
	if cursored {pane.cursor = changes_index_of(model.row_ids, cursor_id)}
	if pane.anchor < view.first || pane.anchor > view.last {pane.anchor = -1}
	if pane.cursor < view.first || pane.cursor > view.last {pane.cursor = -1}
	notice, detail := changes_notice_of(q.error, true, recording, len(q.rows), len(q.diff.files))
	changes_notice_set(model, notice, detail)
}

// Replaces the view's diff with a git scope's, and the agents the panel lists; git scopes list no turns.
changes_fill_plain :: proc(app: ^App, pane: ^Changes_Pane, r: ^Result_Plain) {
	model, view := &pane.model, &pane.model.view
	changes_view_release(model)
	if r.error == .None {changes_agents_set(model, r.agents, r.main_worktree)}
	_ = changes_sources_refresh(app, pane)
	label := r.error == .None ? changes_folder_name(r.worktree) : ""
	changes_text_set(&view.repository, label)
	changes_text_set(&view.worktree, label)
	view.following = r.error == .None && r.following
	changes_worktrees_set(model, r.worktrees)
	view.first, view.last, view.omitted = -1, -1, r.omitted
	pane.anchor, pane.cursor = -1, -1
	model.loaded, model.shown = true, pane.scope
	view.revision += 1
	if !changes_view_alloc(model, 0, len(r.diff.files)) {
		view.omitted = 0
		changes_notice_set(model, .Failed, "Out of memory.")
		return
	}
	if !changes_files_fill(pane, {files = r.diff.files, highlights = r.highlights}) {
		view.omitted = 0
		changes_notice_set(model, .Failed, "Out of memory.")
		return
	}
	notice, detail := changes_notice_of(r.error, false, false, 0, len(r.diff.files))
	changes_notice_set(model, notice, detail)
}

@(private = "file")
changes_worktrees_release :: proc(model: ^Changes_Model) {
	for label in model.worktree_labels {delete(label)}
	delete(model.worktree_labels)
	for path in model.worktree_paths {delete(path)}
	delete(model.worktree_paths)
	model.worktree_labels, model.worktree_paths = nil, nil
}

// The chips the worktree section lists: "Follow the agent", then each worktree by its folder name,
// with the parent folder added where two share a name. Kept in the model because the view borrows them.
@(private = "file")
changes_worktrees_set :: proc(model: ^Changes_Model, paths: []string) {
	changes_worktrees_release(model)
	if len(paths) == 0 {return}
	labels, labels_error := make([]string, len(paths) + 1)
	kept, kept_error := make([]string, len(paths))
	if labels_error != nil || kept_error != nil {
		delete(labels)
		delete(kept)
		return
	}
	labels[0] = changes_clone_text(WORKTREE_FOLLOW_LABEL)
	for path, i in paths {
		kept[i] = changes_clone_text(path)
		name := changes_folder_name(path)
		shared := false
		for other, j in paths {
			if j != i && changes_folder_name(other) == name {shared = true}
		}
		if shared {
			trimmed := strings.trim_right(path, "/\\")
			parent := changes_folder_name(trimmed[:len(trimmed) - len(name)])
			labels[i + 1] = changes_clone_text(fmt.tprintf("%s \u00b7 %s", name, parent))
		} else {
			labels[i + 1] = changes_clone_text(name)
		}
	}
	model.worktree_labels, model.worktree_paths = labels, kept
}

// The chip of the picked worktree: 0 follows the agent, which is also where a pick the result no longer
// lists falls back to.
@(require_results)
changes_worktree_current :: proc(pane: ^Changes_Pane) -> int {
	model := &pane.model
	if pane.worktree_pick == "" {return 0}
	for path, i in model.worktree_paths {
		if path == pane.worktree_pick {return i + 1}
	}
	return 0
}

// The index of the pane's own agent among the repository's agents, or -1 while the result lists none of
// the pane's.
@(require_results)
changes_own_agent :: proc(pane: ^Changes_Pane) -> int {
	for agent, i in pane.model.agents {
		if changes_session_same(agent.session, pane.agent) {return i}
	}
	return -1
}

// Picks a worktree chip: 0 follows the agent, the others a worktree. Asks again when it changed.
changes_worktree_pick :: proc(app: ^App, pane: ^Changes_Pane, choice: int) {
	model := &pane.model
	pick := ""
	if choice > 0 && choice <= len(model.worktree_paths) {pick = model.worktree_paths[choice - 1]}
	if pick == pane.worktree_pick {return}
	cloned := changes_clone_text(pick)
	delete(pane.worktree_pick)
	pane.worktree_pick = cloned
	changes_model_changed(app, pane)
}

// Drops the content the pane shows, so the next result starts from an empty view.
@(private = "file")
changes_model_clear :: proc(pane: ^Changes_Pane) {
	model, view := &pane.model, &pane.model.view
	kept, highlighted := changes_list_highlight(pane)
	changes_view_release(model)
	if model.content != nil {turn_result_destroy(&model.content)}
	model.content = nil
	view.first, view.last, view.omitted = -1, -1, 0
	pane.anchor, pane.cursor = -1, -1
	model.loaded = false
	model.aged = 0
	changes_list_refilter(pane, kept, highlighted)
}

// Frees everything the model owns; the pane's own fields are the caller's.
changes_model_destroy :: proc(pane: ^Changes_Pane) {
	model := &pane.model
	changes_model_clear(pane)
	changes_worktrees_release(model)
	changes_agents_release(model)
	delete(model.agent_list)
	delete(model.agent_label)
	delete(model.watched)
	delete(model.repository_key)
	delete(model.view.worktree)
	delete(model.view.detail)
	delete(model.view.repository)
	for key in model.folded {delete(key)}
	delete(model.folded)
	model^ = {}
}

// Stops the pane's git watch on the worker, if it has one.
changes_model_unwatch :: proc(app: ^App, pane: ^Changes_Pane) {
	if !pane.model.watching {return}
	turn_worker_view_unwatch(app, pane.id)
	pane.model.watching = false
	changes_text_set(&pane.model.watched, "")
}

@(private = "file", require_results)
changes_plain_mode :: proc(scope: views.Changes_Scope) -> turns.Plain_Mode {
	#partial switch scope {
	case .Staged:
		return .Staged
	case .Unstaged:
		return .Unstaged
	}
	return .Uncommitted
}

// The scope or the selection changed, or the content the pane shows may have: asks the worker for
// what the pane should show now. The answer arrives in changes_model_result.
changes_model_changed :: proc(app: ^App, pane: ^Changes_Pane) {
	model, view := &pane.model, &pane.model.view
	view.scope = pane.scope
	changes_agent_learn(app, pane)
	changes_source_label_set(pane)
	if model.recording != app.settings.turns.record {app.turn_hooks = .Unknown}
	model.recording = app.settings.turns.record
	changes_hooks_sync(app, model)
	if model.loaded && model.shown != pane.scope {changes_model_clear(pane)}
	model.request += 1
	if views.changes_scope_turns(pane.scope) {
		changes_model_unwatch(app, pane)
		if !model.recording && len(model.row_ids) == 0 {
			changes_model_clear(pane)
			changes_notice_set(model, .Recording_Off)
			model.answered = model.request
			view.revision += 1
			mark_all_dirty(app)
			return
		}
		session: turns.Session
		if pane.scope == .Agent {session = pane.agent}
		// The newest turn alone is asked for by asking for none, so a turn that ends meanwhile is followed.
		selected: []u64
		first, last := view.first, view.last
		if first >= 0 && last >= first && last < len(model.row_ids) && !(first == 0 && last == 0) {
			selected = model.row_ids[first:last + 1]
		}
		if !model.loaded {changes_notice_set(model, .Loading)}
		turn_worker_query(app, pane.id, model.request, pane.directory, pane.scope, session, selected)
	} else {
		if !model.loaded {changes_notice_set(model, .Loading)}
		if !model.watching {
			turn_worker_view_watch(app, pane.id, pane.directory)
			changes_text_set(&model.watched, pane.directory)
			model.watching = true
		}
		turn_worker_plain(
			app, pane.id, model.request, pane.directory, changes_plain_mode(pane.scope),
			pane.agent, pane.worktree_pick,
		)
	}
	view.revision += 1
	mark_all_dirty(app)
}

// Takes a finished read from the worker. A result for a pane that is gone, or for a request the pane has
// asked again since, is dropped. The pane keeps the result it shows until the next replaces it.
changes_model_result :: proc(app: ^App, result: Turn_Result) {
	result := result
	pane_id: u32
	request: u64
	switch r in result {
	case Result_Dirty:
		if pane := changes_find(app, r.pane); pane != nil && !views.changes_scope_turns(pane.scope) {
			changes_model_changed(app, pane)
		}
		return
	case Result_Query:
		pane_id, request = r.pane, r.request
	case Result_Plain:
		pane_id, request = r.pane, r.request
	case nil, Result_Saved, Result_Live, Result_Deleted, Result_Failure:
		return
	}
	pane := changes_find(app, pane_id)
	if pane == nil || request != pane.model.request {
		turn_result_destroy(&result)
		return
	}
	model := &pane.model
	model.answered = request
	// The open list's highlight is found again by what it names, before the files it names are freed.
	kept, highlighted := changes_list_highlight(pane)
	if model.content != nil {turn_result_destroy(&model.content)}
	model.content = result
	switch &r in model.content {
	case Result_Query:
		changes_fill_query(app, pane, &r, host.clock_wall(&app.clock), model.recording)
	case Result_Plain:
		changes_fill_plain(app, pane, &r)
		// The view watch follows the worktree the result shows.
		if model.watching && r.error == .None && r.worktree != "" && r.worktree != model.watched {
			turn_worker_view_watch(app, pane.id, r.worktree)
			changes_text_set(&model.watched, r.worktree)
		}
	case nil, Result_Dirty, Result_Saved, Result_Live, Result_Deleted, Result_Failure:
	}
	changes_comments_reanchor(pane)
	changes_list_refilter(pane, kept, highlighted)
	changes_reveal(app, pane)
	mark_all_dirty(app)
}

// Every turn-scope pane whose repository is in `repositories`, or whose repository is not known yet,
// reads again; a selection on the newest turn follows the new one.
changes_turns_saved :: proc(app: ^App, repositories: []string) {
	for pane in app.changes_panes {
		if !views.changes_scope_turns(pane.scope) {
			// A pane following the agent may have a new worktree to show; its result carries no repository.
			if pane.worktree_pick == "" {changes_model_changed(app, pane)}
			continue
		}
		key := pane.model.repository_key
		if key != "" && !slice.contains(repositories, key) {continue}
		changes_model_changed(app, pane)
	}
}

// An open turn's changes may have changed: every turn-scope pane on one of `repositories` reads again,
// keeping its selection.
changes_turns_live :: proc(app: ^App, repositories: []string) {
	for pane in app.changes_panes {
		if !views.changes_scope_turns(pane.scope) || !slice.contains(repositories, pane.model.repository_key) {
			continue
		}
		changes_model_changed(app, pane)
	}
}

// Recording was turned on or off, or recorded turns were deleted.
changes_recording_changed :: proc(app: ^App) {
	app.turn_hooks = .Unknown
	for pane in app.changes_panes {
		changes_model_changed(app, pane)
	}
}

// What a pane keeps up on each poll: the setting it last saw, the ages in its rows and the names and
// groups its panel lists. True when the view changed and the windows need a frame.
@(require_results)
changes_model_poll :: proc(app: ^App, pane: ^Changes_Pane) -> bool {
	model := &pane.model
	if model.recording != app.settings.turns.record {
		changes_model_changed(app, pane)
		return false
	}
	changed := changes_sources_refresh(app, pane)
	wall := host.clock_wall(&app.clock)
	minute := changes_minute(wall)
	if minute != model.aged && len(model.details) > 0 {
		#partial switch &content in model.content {
		case Result_Query:
			if len(content.rows) == len(model.details) {
				changes_turn_ages_set(model, content.rows, wall)
				changed = true
			}
		}
		model.aged = minute
	}
	return changed
}
