package main

import platform_api "cosmos:platform"
import "aio:events"
import "aio:layout"
import "cosmos:render"
import "aio:settings"
import "aio:term"
import "aio:turns"
import "aio:views"
import "core:fmt"
import "core:log"
import "core:time"
import "cosmos:ui"
import "cosmos:host"

// Program status (OSC 7501) as AIODev presents it. Each session's records are copied when they
// change, so drawing reads Session_Entry.statuses without taking the session lock. Only reports
// reach these surfaces; nothing is inferred from screen contents or titles. status_model.odin
// classifies each record.

// At most one notification per pane in this interval keeps a chatty program from flooding them.
@(private)
STATUS_NOTICE_INTERVAL :: 5 * time.Second

// Shown records counted by rank; `top` is the most urgent.
Status_Summary :: struct {
	top:     term.Program_Status,
	session: u32,
	found:   bool,
	counts:  [Status_Rank]int,
}

// What a window last told its taskbar button, and for which workspace, so only a change reaches
// the shell.
Status_Taskbar :: struct {
	workspace: ^Workspace,
	state:     platform_api.Progress_State,
	percent:   int,
}

// Keeps the previous snapshot when reading the session's records fails (retained: the next change
// reads them again).
status_refresh :: proc(app: ^App, entry: ^Session_Entry) {
	next, err := term.program_status(entry.session)
	if err != nil {return}
	previous := entry.statuses
	entry.statuses = next
	if events.wants(&app.events, .Pane_Status_Changed) {
		words := EVENT_STATUS_WORDS
		for record in next {
			changed := true
			for old in previous {
				if old.id != record.id {continue}
				changed = old.state != record.state || old.app != record.app
				break
			}
			if !changed {continue}
			status := Event_Pane_Status{entry.id, words[record.state], record.app}
			app_event_push(app, .Pane_Status_Changed, status)
		}
	}
	status_notify_changes(app, entry, previous)
	turn_recorder_status(app, entry, previous, next)
	term.destroy_program_status(previous)
}

// The fanout of a program status change in one pane, a session's or a Neovim pane's status store.
@(private)
status_fanout :: proc(app: ^App, entry: ^Session_Entry) {
	status_refresh(app, entry)
	status_settle(app, entry)
	mark_all_dirty(app)
}

// The overviews that show what the panes report: a program status change's, and a shell status's.
@(private)
status_workspaces_changed :: proc(app: ^App) {
	workspace_picker_status_changed(app)
	for w in app.windows {status_taskbar_update(app, w)}
}

status_release :: proc(entry: ^Session_Entry) {
	term.destroy_program_status(entry.statuses)
	entry.statuses = nil
}

// Turning the protocol on or off reaches every live session, and every Neovim pane's store, at once.
status_apply_settings :: proc(app: ^App) {
	for &entry in app.sessions {
		term.configure(entry.session, session_options(app))
		status_refresh(app, &entry)
	}
	for pane in app.neovim_panes {
		term.configure(pane.status.session, neovim_status_options(app))
		status_refresh(app, &pane.status)
	}
	for w in app.windows {status_taskbar_update(app, w, true)}
	mark_all_dirty(app)
}

// The pane reporting program status as `id`: a session, or a Neovim pane's status entry.
status_find :: proc(app: ^App, id: u32) -> ^Session_Entry {
	if entry := session_find(app, id); entry != nil {return entry}
	for pane in app.neovim_panes {if pane.status.id == id {return &pane.status}}
	return nil
}

// The record a pane's turn follows: the agent's own, else the most recently updated top-level one, so a
// subagent's status never ends the main agent's turn. -1 when none is.
@(require_results)
status_main_index :: proc(statuses: []term.Program_Status) -> int {
	best := -1
	latest: i64
	for status, i in statuses {
		if !turns.main_candidate(status.id) {continue}
		updated := time.to_unix_nanoseconds(status.updated_at) / 1_000_000
		if best >= 0 && !turns.main_beats(status.id, updated, statuses[best].id, latest) {continue}
		best, latest = i, updated
	}
	return best
}

// The program status the window's focused pane reports, if any.
focused_status :: proc(app: ^App, w: ^Window) -> ^Session_Entry {
	content, is_pane := window_focused_content(w)
	return is_pane ? content_status(app, content, workspace_session_for_content(app, content)) : nil
}

status_summary_add :: proc(app: ^App, summary: ^Status_Summary, entry: ^Session_Entry) {
	if entry == nil {return}
	for record in entry.statuses {
		if !status_shown(app, record) {continue}
		p := status_presentation(record)
		summary.counts[p.rank] += 1
		if !summary.found || status_before(record, summary.top) {
			summary.top, summary.session, summary.found = record, entry.id, true
		}
	}
}

status_tab_summary :: proc(app: ^App, workspace: ^Workspace, tab: int) -> Status_Summary {
	summary: Status_Summary
	if !app.settings.status.enabled || workspace == nil || tab < 0 || tab >= len(workspace.tabs) {
		return summary
	}
	tree := &workspace.tabs[tab].tree
	status_summary_tree(app, tree, tree.root, &summary)
	return summary
}

status_summary_tree :: proc(
	app: ^App,
	tree: ^layout.Layout,
	node: layout.Node_Id,
	summary: ^Status_Summary,
) {
	switch n in tree.nodes[node] {
	case layout.Vacant:
	case layout.Pane:
		status_summary_add(app, summary, content_status(app, n.content,
			workspace_session_for_content(app, n.content)))
	case layout.Place:
		status_summary_tree(app, tree, n.child, summary)
	case layout.Split:
		status_summary_tree(app, tree, n.first, summary)
		status_summary_tree(app, tree, n.second, summary)
	}
}

status_workspace_summary :: proc(app: ^App, workspace: ^Workspace) -> Status_Summary {
	summary: Status_Summary
	if !app.settings.status.enabled || workspace == nil {return summary}
	walk := workspace_status_panes(app, workspace)
	for pane, ok := workspace_pane_next(&walk); ok; pane, ok = workspace_pane_next(&walk) {
		status_summary_add(app, &summary, pane.status)
	}
	return summary
}

// The mark a tab or row shows for a summary. Finished work already seen is left to the lists.
status_indicator :: proc(summary: Status_Summary) -> (views.Status_Mark, bool) {
	if !summary.found {return {}, false}
	p := status_presentation(summary.top)
	if p.seen {return {}, false}
	return p.mark, true
}

// The spinner position for a mark this frame draws. Drawing a spinner keeps the window repainting
// while system animations are on; otherwise the spinner holds its still pose. Retained as a draw-time
// flag: only drawing knows which marks are visible this frame.
status_phase :: proc(app: ^App, w: ^Window, mark: views.Status_Mark) -> f32 {
	if mark.glyph != .Working || mark.progress >= 0 {return 0}
	if !app.animations {return ui.SPINNER_STILL}
	w.status_spinning = true
	period := i64(ui.SPINNER_PERIOD)
	return f32(f64(w.frame.display._nsec % period) / f64(period))
}

status_mark_draw :: proc(
	app: ^App,
	w: ^Window,
	area: render.Rect,
	mark: views.Status_Mark,
) -> render.Build_Status {
	phase := status_phase(app, w, mark)
	return views.status_glyph_draw(&w.list, &w.ui_text, app.theme, area, mark, phase, w.scale)
}

// The mark a tab shows, or none when tab indicators are off or the tab is the one in view.
status_tab_mark :: proc(app: ^App, w: ^Window, workspace: ^Workspace, tab: int) -> views.Status_Mark {
	s := &app.settings.status
	if !s.enabled || .Tabs not_in s.surfaces {return {}}
	if workspace == w.workspace && tab == workspace.selected && .Active_Tab not_in s.surfaces {return {}}
	mark, _ := status_indicator(status_tab_summary(app, workspace, tab))
	return mark
}

// Queue the next frame immediately. The loop draws the window as the swap chain takes each frame and
// samples the phase at the frame's display time, so the spinner turns exactly one refresh per frame.
status_spin_active :: proc(w: ^Window) -> bool {
	return w.status_spinning && window_drawable(w)
}

status_spin_tick :: proc(w: ^Window) {
	if status_spin_active(w) {w.dirty = true}
}

status_record_name :: proc(entry: ^Session_Entry, record: term.Program_Status) -> string {
	if record.title != "" {return record.title}
	if record.app != "" {return record.app}
	return session_display_title(entry)
}

status_watched :: proc(app: ^App, entry: ^Session_Entry) -> bool {
	for w in app.windows {
		if w.focused && focused_status(app, w) == entry {return true}
	}
	return false
}

// Records `entry` read at `at`, here and in its session, which decides which records that covers.
// `mark` is the user's choice to read it, which ends a mark to keep it unread.
@(private = "file")
status_read_stamp :: proc(app: ^App, entry: ^Session_Entry, mark := false) {
	at := host.clock_wall(&app.clock)
	term.program_status_read(entry.session, at, mark)
	entry.status_read_at = at
	mark_all_dirty(app)
}

// Looking at a pane reads it, as choosing to read it does.
status_focus_enter :: proc(app: ^App, w: ^Window) {
	if !w.focused {return}
	if entry := focused_status(app, w); entry != nil {status_read_stamp(app, entry, mark = true)}
}

// Leaving a pane the user was looking at reads it up to then; read finished work then leaves as
// status.keep_finished says.
status_focus_leave :: proc(app: ^App, w: ^Window, entry: ^Session_Entry) {
	if w.focused {status_read_stamp(app, entry)}
	status_sweep(app, entry)
}

// The window stops being looked at, so its pane has been read up to now.
status_focus_lost :: proc(app: ^App, entry: ^Session_Entry) {
	status_read_stamp(app, entry)
}

// A pane's records changed: a pane in view reads them as they come; under .Program, read finished
// work leaves another pane once its program ends.
status_settle :: proc(app: ^App, entry: ^Session_Entry) {
	if status_watched(app, entry) {
		status_read_stamp(app, entry)
	} else if app.settings.status.keep_finished == .Program {
		status_sweep(app, entry)
	}
}

// Removes the finished work status.keep_finished no longer keeps from a pane out of view.
@(private = "file")
status_sweep :: proc(app: ^App, entry: ^Session_Entry) {
	if status_watched(app, entry) {return}
	switch app.settings.status.keep_finished {
	case .Program:
		term.program_status_dismiss_read(entry.session, ended_only = true)
	case .Focus:
		term.program_status_dismiss_read(entry.session, ended_only = false)
	case .Dismiss:
	}
}

status_mark :: proc(app: ^App, session: u32, read: bool) {
	entry := status_find(app, session)
	if entry == nil {return}
	if !read {
		term.program_status_mark_unread(entry.session)
		mark_all_dirty(app)
		return
	}
	status_read_stamp(app, entry, mark = true)
	status_sweep(app, entry)
}

// A pure routing policy shared by transition eligibility and delivery.
status_notification_channels :: proc(
	s: ^settings.Status_Settings,
	state: term.Program_Status_State,
) -> settings.Status_Channels {
	if !s.enabled {return {}}
	return status_state_settings(s, state).channels
}

@(private)
status_notify_wanted :: proc(app: ^App, record: term.Program_Status) -> bool {
	return status_notification_channels(&app.settings.status, record.state) != {}
}

// A pane notifies at most once an interval, for the newest change that wants a notification. Once
// it has, the throttle drops every other change in the interval, those in the same refresh included:
// they are not queued, and the overviews still show each record. Reading a pane changes no report, so
// it never notifies.
@(private)
status_notify_changes :: proc(app: ^App, entry: ^Session_Entry, previous: []term.Program_Status) {
	if !app.settings.status.enabled {return}
	desktop_muted := !app.settings.status.notify_focused && status_watched(app, entry)
	if desktop_muted && (app.remote_push == nil || !app.settings.remote.push_when_focused) {return}
	now := host.clock_now(&app.clock)
	if entry.status_notified != {} && time.tick_diff(entry.status_notified, now) < STATUS_NOTICE_INTERVAL {
		return
	}
	for record in entry.statuses {
		if !status_notify_wanted(app, record) || !status_shown(app, record) {continue}
		changed := true
		for old in previous {
			if old.id == record.id {
				changed = old.state != record.state || old.kind != record.kind
				break
			}
		}
		if !changed {continue}
		entry.status_notified = now
		if !desktop_muted {status_notice(app, entry, record)}
		remote_push_status(app, entry, record)
		return
	}
}

// How Windows names AIODev on its notifications. The legacy shortcut is the one releases before the
// program-status identity created.
NOTIFICATION_IDENTITY :: platform_api.Notification_Identity {
	app_user_model_id    = "AIODev.ProgramStatus",
	display_name         = "AIODev",
	icon_folder          = "AIODev",
	shortcut_name        = "AIODev",
	legacy_shortcut_name = "AIODev Notifications",
}

@(private)
status_notice :: proc(app: ^App, entry: ^Session_Entry, record: term.Program_Status) {
	p := status_presentation(record)
	buffer: [8]u8
	headline := status_headline(p.mark, buffer[:])
	title := fmt.tprintf("%s: %s", status_record_name(entry, record), headline)
	text := session_location(app, entry)
	if record.message != "" {text = fmt.tprintf("%s · %s", record.message, text)}
	c := status_notification_channels(&app.settings.status, record.state)
	// The sound rides on the first notification Windows shows, and plays on its own when none does.
	sound := .Sound in c
	token := platform_api.Notification_Token(entry.id)
	if .Banner in c {
		// Unavailable: notifications could not start, which the first banner already reported.
		result := platform_api.notification_show(
			&app.platform,
			NOTIFICATION_IDENTITY,
			title,
			text,
			token,
			sound,
		)
		if result == .None {
			sound = false
		} else if result != .Unavailable {
			notify(app, .Error, "Windows could not show a status notification. Check notification settings.")
		}
	}
	if .Tray in c {
		#partial switch platform_api.tray_notify(&app.platform, title, text, token, sound) {
		case .None:
			sound = false
		case .Not_Initialized:
			notify(app, .Error, "AIODev has no tray icon, so it could not show a tray notification.")
		case:
			notify(app, .Error, "Windows could not show a tray notification.")
		}
	}
	if sound && platform_api.notification_sound() != .None {
		log.error("playing program status sound failed")
	}
	if .Notice in c {notify(app, p.notice, fmt.tprintf("%s: %s", title, text))}
	target := session_window(app, entry.id, window_primary(app))
	if .Flash in c && target != nil && !target.focused &&
	   platform_api.window_flash(&app.platform, target.id) != .None {
		log.error("flashing the window for program status failed")
	}
}

// A click on a status notification jumps to the pane that sent it, reopening a window if all
// were hidden to the tray.
status_notification_clicked :: proc(app: ^App, session: u32) {
	if app_tray_only(app) {show_window(app)}
	if app_tray_only(app) {return}
	target := session_window(app, session, window_primary(app))
	if !window_activate(app, target) {return}
	_ = session_show(app, target, session)
}

status_in_scope :: proc(app: ^App, w: ^Window, workspace: ^Workspace) -> bool {
	return app.settings.status.scope == .All || workspace == w.workspace
}

// The panes reporting program status in every workspace of a window's status scope, in workspace and
// tab order. Each caller states whether workspaces workspace_eligible refuses are skipped.
Status_Scope_Walk :: struct {
	app:           ^App,
	w:             ^Window,
	eligible_only: bool,
	next:          int,
	panes:         Workspace_Pane_Walk,
}

status_scope_walk :: proc(app: ^App, w: ^Window, eligible_only: bool) -> Status_Scope_Walk {
	return {app = app, w = w, eligible_only = eligible_only}
}

@(require_results)
status_scope_next :: proc(
	walk: ^Status_Scope_Walk,
) -> (
	pane: Workspace_Pane,
	workspace: ^Workspace,
	ok: bool,
) {
	for {
		if walk.panes.workspace != nil {
			for p, more := workspace_pane_next(&walk.panes); more; p, more = workspace_pane_next(&walk.panes) {
				if p.status != nil {return p, walk.panes.workspace, true}
			}
		}
		if walk.next >= len(walk.app.workspaces) {return}
		candidate := walk.app.workspaces[walk.next]
		walk.next += 1
		walk.panes = {}
		if walk.eligible_only && !workspace_eligible(walk.app, candidate) {continue}
		if !status_in_scope(walk.app, walk.w, candidate) {continue}
		walk.panes = workspace_status_panes(walk.app, candidate)
	}
}

// Where a report's pane is and what it is called, which overview rows are named, described and ordered
// by, and when the user last read it. The strings borrow from the session and the app, so they live
// for one frame or event at most.
Status_Pane :: struct {
	workspace:       string,
	// The workspace's position in the app's workspace order.
	workspace_order: int,
	// Workspace, tab and, in a split tab, pane: session_location_at.
	crumb:           string,
	tab:             string,
	// session_display_title.
	title:           string,
	// The last part of the directory the pane's header shows.
	folder:          string,
	// The program polling adopted, else the pane's executable; a report's own app comes first.
	program:         string,
	// When the user last read the pane, zero if never, and whether it is in view now, which reads it
	// as it goes.
	read_at:         time.Time,
	watched:         bool,
}

status_pane_of :: proc(
	app: ^App,
	workspace: ^Workspace,
	order, tab: int,
	entry: ^Session_Entry,
) -> Status_Pane {
	program := entry.header.executable
	if adopted := program_adopted(entry); adopted != nil && adopted.name != "" {program = adopted.name}
	return {
		workspace = workspace.name,
		workspace_order = order,
		crumb = session_location_at(workspace, tab, entry),
		tab = tab_display_title(workspace.tabs[tab], tab + 1),
		title = session_display_title(entry),
		folder = folder_name(entry.header.directory),
		program = program,
		read_at = entry.status_read_at,
		watched = status_watched(app, entry),
	}
}

// One pane's records that settings show, with what an overview names and places them by. The
// records are a temp copy in the session's order, so an overview may sort them; their strings borrow
// from the session's snapshot, so the projection lives for one frame or event at most.
Status_Scope_Records :: struct {
	session: u32,
	records: []term.Program_Status,
	pane:    Status_Pane,
}

Status_Scope_Records_Walk :: struct {
	scope:   Status_Scope_Walk,
	enabled: bool,
}

// The panes in a window's status scope that show any record, for the inbox and the Activity panel.
status_scope_records :: proc(app: ^App, w: ^Window) -> Status_Scope_Records_Walk {
	return {scope = status_scope_walk(app, w, eligible_only = true), enabled = app.settings.status.enabled}
}

@(require_results)
status_scope_records_next :: proc(
	walk: ^Status_Scope_Records_Walk,
) -> (
	shown: Status_Scope_Records,
	ok: bool,
) {
	if !walk.enabled {return}
	app := walk.scope.app
	for pane, workspace, more := status_scope_next(&walk.scope);
	    more;
	    pane, workspace, more = status_scope_next(&walk.scope) {
		entry := pane.status
		if len(entry.statuses) == 0 {continue}
		records := make([dynamic]term.Program_Status, 0, len(entry.statuses), context.temp_allocator)
		for record in entry.statuses {
			if status_shown(app, record) {append(&records, record)}
		}
		if len(records) == 0 {continue}
		place := status_pane_of(app, workspace, walk.scope.next - 1, pane.tab, entry)
		// A program still working has printed more than the user saw unless its pane is in view.
		if !place.watched {
			for &record in records {
				if record.state == .Working {record.read = false}
			}
		}
		return {entry.id, records[:], place}, true
	}
	return
}

// Moves to the most urgent record that needs the user, skipping the pane already in view so
// repeating the command walks the queue.
status_next_attention :: proc(app: ^App, w: ^Window) {
	current := focused_status(app, w)
	best: term.Program_Status
	session: u32
	found := false
	walk := status_scope_walk(app, w, eligible_only = true)
	for pane, _, ok := status_scope_next(&walk); ok; pane, _, ok = status_scope_next(&walk) {
		entry := pane.status
		if entry == current {continue}
		for record in entry.statuses {
			if !status_shown(app, record) || !status_presentation(record).attention {continue}
			if !found || status_before(record, best) {
				best, session, found = record, entry.id, true
			}
		}
	}
	if !found {
		notify(app, .Info, "No program needs you.")
		return
	}
	_ = session_show(app, w, session)
}

// Dismisses finished work everywhere in the window's overview scope. Unlike the inbox that offers
// it, it also reaches workspaces workspace_eligible refuses (retained pending the owner's call).
status_dismiss_finished :: proc(app: ^App, w: ^Window) {
	walk := status_scope_walk(app, w, eligible_only = false)
	for pane, _, ok := status_scope_next(&walk); ok; pane, _, ok = status_scope_next(&walk) {
		term.program_status_dismiss_finished(pane.status.session)
	}
}

status_taskbar_follow :: proc(app: ^App, w: ^Window) {
	if w.taskbar.workspace == w.workspace {return}
	w.taskbar.workspace = w.workspace
	status_taskbar_update(app, w)
}

// Mirrors the window's workspace on its taskbar button: failures, then blocked work, then the
// least advanced job. Progress is 0..100 or negative for none, so 101 means no determinate job.
// Only a change reaches the shell.
status_taskbar_update :: proc(app: ^App, w: ^Window, force := false) {
	state := platform_api.Progress_State.None
	percent := 0
	s := &app.settings.status
	if s.enabled && s.taskbar != {} && w.workspace != nil {
		failed, blocked, working, indeterminate := false, false, false, false
		least := 101
		walk := workspace_status_panes(app, w.workspace)
		for pane, ok := workspace_pane_next(&walk); ok; pane, ok = workspace_pane_next(&walk) {
			if pane.status == nil {continue}
			for record in pane.status.statuses {
				if !status_shown(app, record) {continue}
				if !status_state_settings(s, record.state).taskbar {continue}
				switch status_presentation(record).taskbar {
				case .None:
				case .Failed:
					failed = true
				case .Blocked:
					blocked = true
				case .Working:
					working = true
					if record.progress >= 0 {
						least = min(least, int(record.progress))
					} else {
						indeterminate = true
					}
				}
			}
		}
		switch {
		case failed:
			state, percent = .Error, 100
		case blocked:
			state, percent = .Paused, least <= 100 ? least : 100
		case working && least <= 100:
			state, percent = .Normal, least
		case working && indeterminate:
			state = .Indeterminate
		}
	}
	if !force && state == w.taskbar.state && percent == w.taskbar.percent {return}
	w.taskbar.state, w.taskbar.percent = state, percent
	// Unavailable: the taskbar list could not start, which its first use already logged.
	if err := platform_api.window_set_progress(&app.platform, w.id, state, percent);
	   err != .None && err != .Unavailable {
		log.error("updating taskbar progress failed")
	}
}
