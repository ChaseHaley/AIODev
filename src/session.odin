package main

import "aio:commands"
import "aio:events"
import "aio:layout"
import "aio:localpath"
import "cosmos:platform"
import "aio:pty"
import "aio:resume"
import "aio:settings"
import "aio:term"
import "core:fmt"
import "core:log"
import "core:os"
import "core:strings"
import "core:time"
import "core:unicode/utf8"
import "cosmos:host"

// utf8 is used only when AIO_CONTROL is set.
_ :: utf8

// The terminal session registry: opening, finding, restarting and closing the sessions panes show,
// and the record of how closed sessions ended. app.next_session_id is this file's allocation state;
// everything else learns a session's id from the procedure that opened it.

Session_Entry :: struct {
	id:                  u32,
	session:             ^term.Session,
	status:              term.Status_Kind,
	// pane.created was reported, so pane.closed will be; and pane.exited was, for this process.
	event_created:       bool,
	event_exited:        bool,
	keep_open:           bool,
	process_padding:     Maybe(int),
	// The leaf process padding_update last matched, kept only while padding groups are set; the
	// control report shows it beside the padding it chose. The CLI reads its own snapshot.
	padding_leaf:        [780]u8,
	padding_leaf_length: int,
	header:              Pane_Header_Metadata,
	name:                string,
	profile_id:          string,
	// The pane's lasting identity through reopen and restart; see agent_resume.odin.
	key:                 string,
	// The program status records last copied from the session, and the last notice they raised.
	statuses:            []term.Program_Status,
	status_notified:     time.Tick,
	// When the user last read the pane, zero if never. The session holds the same; only
	// status_read_stamp writes it.
	status_read_at:      time.Time,
	// The program its icon names and a reopened pane remembers, as process polling sees it.
	program:             Program,
	documents:           Document_List,
	// What the pane's programs reported about resuming them, and a restored command its shell has not
	// started yet with the file that holds it; see program_resume.odin.
	resume_records:      [dynamic]Resume_Record,
	resume_file:         string,
	resume_pending:      resume.Command,
}

// Release only the entry's owned memory; callers own removal from app.sessions.
session_entry_destroy :: proc(entry: ^Session_Entry) {
	documents_destroy(&entry.documents)
	pane_header_destroy(&entry.header)
	delete(entry.name)
	delete(entry.profile_id)
	delete(entry.key)
	status_release(entry)
	program_forget(entry)
	program_resume_forget(entry)
	delete(entry.resume_records)
	term.destroy(entry.session)
}

Closed_Session :: struct {
	id:        u32,
	status:    term.Status_Kind,
	exit_code: u32,
}

// How the most recently closed sessions ended, oldest overwritten first. A pane closes as its
// program exits, so a CLI wait that polls afterwards still learns the exit code.
Closed_Sessions :: struct {
	entries: [32]Closed_Session,
	next:    int,
}

@(private)
closed_sessions_record :: proc(history: ^Closed_Sessions, closed: Closed_Session) {
	history.entries[history.next] = closed
	history.next = (history.next + 1) % len(history.entries)
}

// The newest record of how session `id` ended. Id 0 names no session; unused records hold it.
@(private, require_results)
closed_session_find :: proc(history: ^Closed_Sessions, id: u32) -> (Closed_Session, bool) {
	if id == 0 {return {}, false}
	for offset in 1 ..= len(history.entries) {
		index := (history.next - offset + len(history.entries)) % len(history.entries)
		if history.entries[index].id == id {return history.entries[index], true}
	}
	return {}, false
}

@(private)
PANE_VARIABLE :: "AIODEV_PANE"
@(private)
INSTANCE_VARIABLE :: "AIODEV_INSTANCE"
@(private)
CLI_VARIABLE :: "AIODEV_CLI"

// The variables every pane's child gets: the pane's id, so `aio` acts on "here", this AIODev's
// instance name, the aio beside it and the theme record. Temporary memory.
@(private)
pane_environment :: proc(app: ^App, pane: u32, environment: ^[dynamic]pty.Env_Var) {
	append(environment, pty.Env_Var{PANE_VARIABLE, fmt.tprintf("%d", pane)})
	if app.options.name != "" {append(environment, pty.Env_Var{INSTANCE_VARIABLE, app.options.name})}
	if app.cli_directory != "" {
		cli := fmt.tprintf(`%s\%s`, app.cli_directory, CLI_EXECUTABLE)
		append(environment, pty.Env_Var{CLI_VARIABLE, cli})
	}
	if record := theme_record_path(app); record != "" {
		append(environment, pty.Env_Var{settings.NEOVIM_RECORD_VARIABLE, record})
	}
}

// `pane` is the session id the launch serves and `key` the pane's lasting key. The shell learns the id
// from AIODEV_PANE, so the aio command line acts on "here" by default. This AIODev's folder comes first
// on the shell's PATH, so `aio` there is the aio beside this AIODev, the only one that trusts it, even
// when another aio such as an installed release is on PATH too. AIODEV_CLI names the same aio for a
// program that resets PATH or runs in another shell.
@(private)
session_config :: proc(
	app: ^App,
	pane: u32,
	key: string,
	geometry: term.Geometry,
	profile: ^settings.Profile,
	command_override: string = "",
	resume_file: string = "",
) -> term.Config {
	base := settings.profile_base(&app.settings.profiles)
	directory_text, command, title := base.directory, base.command, ""
	if profile != nil {
		directory_text, command, title = profile.directory, profile.command, profile.name
	}
	if command_override != "" {command, title = command_override, ""}
	directory, err := localpath.expand_home(directory_text, context.temp_allocator)
	if err != nil {
		log.errorf("expanding the shell directory failed: %v", err)
		directory = directory_text
	}
	environment := make([dynamic]pty.Env_Var, 0, 9, context.temp_allocator)
	pane_environment(app, pane, &environment)
	if app.cli_directory != "" {
		modules := fmt.tprintf(`%s\modules`, app.cli_directory)
		if os.exists(modules) {
			if existing, ok := os.lookup_env("PSModulePath", context.temp_allocator); ok && existing != "" {
				append(&environment, pty.Env_Var{"PSModulePath", fmt.tprintf("%s;%s", modules, existing)})
			} else {
				append(&environment, pty.Env_Var{"PSModulePath", modules})
			}
		}
	}
	agent_environment(app, key, &environment)
	if resume_file != "" {append(&environment, pty.Env_Var{resume.RESUME_VARIABLE, resume_file})}
	return {
		command_line = settings.shell_command_line(command, app.settings.shell.integration),
		title = title,
		environment = environment[:],
		path_prepend = app.cli_directory,
		refresh_environment = app.settings.shell.refresh_environment,
		working_directory = directory,
		geometry = geometry,
		options = session_options(app),
		colors = terminal_colors(app.settings.colors),
		wall_clock = clock_wall_source(&app.clock),
	}
}

// Opens a session and returns the id it was registered under. The session may hold a shell that
// failed to start; only a session that could not be created or registered fails. `key` keeps a reopened
// or restored pane's key when it is still free. With start_later the shell starts on a thread, so
// several panes can start theirs at once, and the caller must call session_start_finish before
// anything else reads the session.
@(private, require_results)
session_open :: proc(
	app: ^App,
	command: string = "",
	directory: string = "",
	profile_id: string = "",
	last_command: string = "",
	key: string = "",
	start_later := false,
	resume_file: string = "",
) -> (
	id: u32,
	ok: bool,
) {
	profile, _ := settings.profile_resolve(&app.settings, profile_id)
	geometry := initial_geometry(app)
	owned_key, claimed := pane_key_claim(app, key)
	if !claimed {return 0, false}
	config := session_config(app, app.next_session_id + 1, owned_key, geometry, profile, command, resume_file)
	// A reopened pane notes what it was running above the fresh shell's first prompt.
	if shown := printable_command(last_command, context.temp_allocator); shown != "" {
		config.preface = fmt.tprintf("\x1b[2mLast running: %s\x1b[0m\r\n", shown)
	}
	// Defense in depth: every caller filters its directory, but an untrusted one must never reach
	// CreateProcess. Falling back here keeps the pane usable instead of failing the whole open.
	launch_directory, refused := local_launch_directory(directory)
	if refused {
		notify(
			app,
			.Warning,
			"The requested directory is remote or unavailable; using the profile's default.",
		)
	}
	if launch_directory != "" {config.working_directory = launch_directory}
	config.start_later = start_later
	session, err := term.create(config, host.waker_platform(&app.platform))
	if err != .None {
		log.errorf("creating the terminal session failed: %v", err)
		delete(owned_key)
		return 0, false
	}
	resolved_id := profile_id
	if resolved_id == "" && profile != nil {resolved_id = profile.id}
	owned_id, id_error := strings.clone(resolved_id)
	if id_error != nil {
		delete(owned_key)
		term.destroy(session)
		return 0, false
	}
	app.next_session_id += 1
	id = app.next_session_id
	if _, allocation_error := append(
		&app.sessions,
		Session_Entry {
			id = id,
			session = session,
			profile_id = owned_id,
			key = owned_key,
		},
	); allocation_error != nil {
		delete(owned_id)
		delete(owned_key)
		term.destroy(session)
		return 0, false
	}
	// pane.created waits until a tree holds the pane; see app_events_panes_attached.
	app.events_unattached = true
	// A notification the program sends before the next tick is kept only if someone listens.
	term.notifications_interest(session, events.wants(&app.events, .Pane_Notification))
	pane_header_launch(&app.sessions[len(app.sessions) - 1].header, config, session)
	session_status_sync(&app.sessions[len(app.sessions) - 1])
	return id, true
}

// Finishes a session that session_open started later: waits for its shell to have started or
// failed, then reads what opening it would have read. Returns at once for any other session.
session_start_finish :: proc(entry: ^Session_Entry) {
	term.start_wait(entry.session)
	if entry.header.executable_path == "" {entry.header.executable_path = term.process_image(entry.session)}
	session_status_sync(entry)
}

// The settings a running session follows; create, restart and configure all take the whole set.
@(private)
session_options :: proc(app: ^App) -> term.Options {
	cursor: term.Cursor_Style
	switch app.settings.cursor.style {
	case .Block:
		cursor = .Block
	case .Bar:
		cursor = .Bar
	case .Underline:
		cursor = .Underline
	}
	return {
		scrollback_lines = app.settings.scrollback.lines,
		cursor = cursor,
		cursor_blink = app.settings.cursor.blink,
		program_status_enabled = app.settings.status.enabled,
	}
}

session_find :: proc(app: ^App, id: u32) -> ^Session_Entry {
	for &entry in app.sessions {
		if entry.id == id {
			return &entry
		}
	}
	return nil
}

// What a session's pane is called: the name the user gave it, else the title its program reports.
session_display_title :: proc(entry: ^Session_Entry) -> string {
	return entry.name != "" ? entry.name : pane_header_title(&entry.header)
}

// Session_Entry.status is the frame's copy of the session's process phase, so drawing never takes
// the session mutex. This is its only writer; it reports whether the copy changed.
@(private)
session_status_sync :: proc(entry: ^Session_Entry) -> (status: term.Status, changed: bool) {
	status = term.status(entry.session)
	changed = status.kind != entry.status
	entry.status = status.kind
	return
}

session_restart :: proc(app: ^App, entry: ^Session_Entry) {
	geometry := term.geometry(entry.session)
	profile, requested := settings.profile_resolve(&app.settings, entry.profile_id)
	config := session_config(app, entry.id, entry.key, geometry, profile)
	// A removed or unusable profile restarts from the exact line it last launched, without
	// applying the directory-reporting wrapper a second time.
	if !requested && entry.profile_id != "" && entry.header.command != "" {
		config.command_line = entry.header.command
		if entry.header.launch_directory != "" {
			config.working_directory = entry.header.launch_directory
		}
	}
	session_relaunch(app, entry, config)
}

// Runs `config` in the session's place, as a restart and a shell switch do; the header shows the new
// launch and the status what the new process reports.
session_relaunch :: proc(app: ^App, entry: ^Session_Entry, config: term.Config) {
	term.restart(entry.session, config)
	program_resume_forget(entry)
	entry.event_exited = false
	pane_header_launch(&entry.header, config, entry.session)
	pane_header_refresh(app, entry)
	session_status_sync(entry)
	mark_all_dirty(app)
}

// The per-tick poll of every session: status, title, program status and bell, then the windows whose
// shown screens changed.
update_sessions :: proc(app: ^App) {
	workspace_status_changed := false
	// Exit cleanup removes only the current entry; earlier entries remain valid.
	for i := len(app.sessions) - 1; i >= 0; i -= 1 {
		entry := &app.sessions[i]
		s := entry.session
		// Notifications are copied out of the terminal only while a consumer wants them.
		term.notifications_interest(s, events.wants(&app.events, .Pane_Notification))
		notices := term.take_notifications(s)
		for notice in notices {
			notification := Event_Pane_Notification{entry.id, notice.title, notice.body}
			app_event_push(app, .Pane_Notification, notification)
		}
		term.destroy_notifications(notices)
		if term.take_status_change(s) {
			workspace_status_changed = true
			layout_state_touch(app)
			status, changed := session_status_sync(entry)
			if changed {mark_all_dirty(app)}
			// Exited is reported once per process, before an auto-close can remove the pane.
			if !entry.event_exited && status.kind == .Exited {
				entry.event_exited = true
				app_event_push(app, .Pane_Exited, Event_Pane_Exit{entry.id, status.exit_code})
			}
			if status.kind == .Exited && close_exited_session(app, entry.id) {continue}
		}
		if term.take_title_change(s) {
			layout_state_touch(app)
			pane_header_refresh(app, entry)
			pane_titles_changed(app, {.Terminal, entry.id})
		}
		if term.take_program_status_change(s) {
			workspace_status_changed = true
			status_fanout(app, entry)
		}
		program_resume_reports(app, entry)
		if term.take_shell_mode_change(s) {
			if app.settings.pane.shell_mode_badge == .Footer {
				for window in app.windows {
					for pane in window.panes {
						if pane.content.kind == .Terminal && pane.content.id == entry.id {
							pane_fit(app, window, pane)
						}
					}
				}
			}
			mark_all_dirty(app)
		}
		if term.take_bell(s) {
			pane_bell(app, entry.id)
		}
	}
	if workspace_status_changed {
		status_workspaces_changed(app)
	}
	for window in app.windows {
		generation := window_generation(app, window)
		if generation != window.generation {
			window.generation = generation
			link_hover_refresh(app, window)
			window.dirty = true
		}
	}
}

// A sum of the generations of the sessions w shows, and of those its hidden panes map previews, which
// changes whenever one of their screens does.
window_generation :: proc(app: ^App, w: ^Window) -> u64 {
	generation := hidden_panes_generation(app, w)
	for pane in w.panes {
		if entry := workspace_session_for_content(app, pane.content); entry != nil {
			generation += term.generation(entry.session)
		}
	}
	return generation
}

session_close :: proc(app: ^App, id: u32) {
	for &entry, i in app.sessions {
		if entry.id == id {
			status := term.status(entry.session)
			closed_sessions_record(&app.closed_sessions, {id, status.kind, status.exit_code})
			app_events_pane_closed(app, &entry, status.exit_code)
			turn_recorder_closed(app, &entry)
			session_entry_destroy(&entry)
			ordered_remove(&app.sessions, i)
			return
		}
	}
}

@(require_results)
close_exited_session :: #force_no_inline proc(app: ^App, id: u32) -> bool {
	if entry := session_find(app, id); entry != nil && entry.keep_open {return false}
	workspace, pane, found := session_pane_find(app, id)
	if !found {return false}
	if len(workspace.tabs) == 1 && layout.pane_count(&workspace.tabs[pane.tab].tree) <= 1 {return false}
	pane_close_at(app, workspace, pane.tab, pane.node)
	return true
}

// The panes showing `content` take its new title: their tabs and windows, and a minimized float's capsule.
pane_titles_changed :: #force_no_inline proc(app: ^App, content: layout.Content) {
	for workspace in app.workspaces {
		pane_workspace_titles_changed(app, workspace, content)
	}
	for window in app.windows {
		// Linked views own private workspaces, outside app.workspaces.
		if window_linked(window) {pane_workspace_titles_changed(app, window.workspace, content)}
		window.dirty = true
		if tree := window_tree(window); tree != nil {
			node := layout.find_content(tree, content)
			if floating, ok := layout.float_of(tree, node); ok && floating.minimized {
				floating_capsules_refresh(app, window)
			}
		}
		if focused, ok := window_focused_content(window); ok && focused == content {
			window_update_title(app, window)
		}
	}
}

@(private = "file")
pane_workspace_titles_changed :: proc(app: ^App, workspace: ^Workspace, content: layout.Content) {
	for tab in workspace.tabs {
		focused, is_pane := layout.focused_content(&tab.tree)
		if is_pane && focused == content {tab_update_title(app, tab)}
	}
}

// Takes what a pane reports as owned, announcing a title or working directory that changed since the
// header last reported it, as a terminal's and a Neovim pane's both do.
@(private)
pane_header_report :: proc(app: ^App, header: ^Pane_Header_Metadata, id: u32, title, directory: string) {
	if title != header.reported_title {
		app_event_push(app, .Pane_Title_Changed, Event_Pane_Title{id, title})
	}
	if directory != header.reported_directory {
		app_event_push(app, .Pane_Cwd_Changed, Event_Pane_Cwd{id, directory})
	}
	delete(header.reported_title)
	delete(header.reported_directory)
	header.reported_title, header.reported_directory = title, directory
}

// A pane's bell: scripts hear it, and an unfocused window flashes.
@(private)
pane_bell :: proc(app: ^App, pane: u32) {
	app_event_push(app, .Pane_Bell, Event_Pane{pane})
	for window in app.windows {
		if !window.focused && window.phase == .Shown &&
		   platform.window_flash(&app.platform, window.id) != .None {
			log.error("flashing the window failed")
		}
	}
}

// A stopped pane's message names the first key bound to "Restart stopped pane", or the command itself
// when no key is. A failed start points at the settings of the pane's own profile.
session_message :: proc(app: ^App, profile_id: string, status: term.Status) -> string {
	if status.kind == .Running {return ""}
	buffer: [commands.SHORTCUT_TEXT_CAP]u8
	chord := action_shortcut_text(app, .Restart_Pane, buffer[:])
	@(static, rodata) actions := ACTIONS
	target := chord != "" ? chord : fmt.tprintf("\"%s\"", actions[.Restart_Pane].title)
	#partial switch status.kind {
	case .Exited:
		return fmt.tprintf(
			"The shell exited with code %d. %s %s to restart it.",
			status.exit_code,
			chord != "" ? "Press" : "Run",
			target,
		)
	case .Failed:
		reason := status.message != "" ? status.message : "Could not start the shell."
		profile_key := profile_id != "" ? profile_id : settings.PROFILE_DEFAULT_ID
		profile := settings.profile_find(&app.settings.profiles, profile_key)
		return fmt.tprintf(
			"%s Check \"Command line\" and \"Starting directory\" for the %s profile in Settings, " +
			"then %s %s to try again.",
			reason,
			profile != nil && profile.name != "" ? profile.name : profile_key,
			chord != "" ? "press" : "run",
			target,
		)
	}
	return ""
}

when AIO_CONTROL {
	GRID_SIZE_KEY :: "grid.size"
	SESSION_VIEWPORT_KEY :: "session.viewport"
	SESSION_SELECTION_KEY :: "session.selection"

	// The focused session, or the first workspace's while every window is hidden.
	verify_session_report :: proc(r: ^State_Report, app: ^App, w: ^Window, entry: ^Session_Entry) {
		s := entry.session
		g := term.geometry(s)
		status := term.status(s)
		bar, bar_ok := term.scrollbar(s)
		if !bar_ok {state_fail(r, .System); return}
		up := bar.total - min(bar.total, bar.offset + bar.len)
		selection := "none"
		if term.has_selection(s) {
			text, ok := term.selection_text(s, context.temp_allocator)
			if !ok {state_fail(r, .System); return}
			end, count := 0, 0
			for _, offset in text {
				if count == 80 {break}
				_, width := utf8.decode_rune_in_string(text[offset:])
				end, count = offset + width, count + 1
			}
			selection = text[:end]
		}
		program: Program_Adopted
		if adopted := program_adopted(entry); adopted != nil {program = adopted^}
		state_value(r, "session.id", entry.id)
		state_text(r, "session.message", session_message(app, entry.profile_id, status))
		state_valuef(r, GRID_SIZE_KEY, "%dx%d", g.columns, g.rows)
		state_word(r, "session.status", status.kind)
		state_valuef(r, "session.exit", "%d", status.exit_code)
		state_text(r, "session.title", term.title(s, context.temp_allocator))
		state_text(r, "session.header.title", pane_header_title(&entry.header))
		state_text(r, "session.profile", entry.profile_id)
		state_text(r, "session.name", entry.name)
		state_text(r, "session.command", program.command)
		state_text(r, "session.program", program.path)
		state_text(r, "session.program.name", program.name)
		program_icon_state_report(r, app, entry)
		state_text(r, "session.header.directory", entry.header.directory)
		// The shell source pane_icon draws: the profile's Icon as written, the launched executable once
		// its icon is ready at any size, otherwise the badge text.
		icon := entry.header.icon
		image, executable := pane_badge_source(app, entry)
		executable_icon := Program_Icon_Want{source = .Executable, path = executable}
		if image != nil {
			icon = image.path
		} else if program_icon_ready(app, executable_icon) {
			icon = executable
		}
		state_text(r, "session.header.icon", icon)
		state_valuef(r, "grid.origin", "%d,%d", g.padding_left, g.padding_top)
		state_text(r, SESSION_VIEWPORT_KEY, up == 0 ? "bottom" : fmt.tprintf("up:%d", up))
		state_text(r, SESSION_SELECTION_KEY, selection)
		state_value(r, "session.mouse", term.mouse_tracking(s))
		state_value(r, "session.generation", term.generation(s))
		if w == nil {
			state_valuef(r, "grid.cell", "%dx%d", g.cell_width, g.cell_height)
			state_valuef(r, "grid.padding", "%d", g.padding_left)
		}
	}
}
