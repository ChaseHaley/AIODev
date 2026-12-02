package main

import "aio:commands"
import "cosmos:colour"
import "cosmos:input"
import "aio:layout"
import "aio:localpath"
import "aio:neovim"
import "aio:pty"
import platform_api "cosmos:platform"
import "cosmos:render"
import "aio:settings"
import "aio:term"
import "aio:term_view"
import "aio:views"
import "base:runtime"
import "core:fmt"
import "core:log"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:time"
import "cosmos:ui"
import "cosmos:host"

// Neovim panes (WORK-542, D-107). Each pane starts its own `nvim --embed` the first time it is laid out,
// at the size it is shown, and AIODev is that Neovim's UI: it draws the grid itself and sends keys and
// the mouse through Neovim's API, with no terminal or shell between them.

NEOVIM_PROGRAM :: "nvim"

// The variable a Neovim that serves an Agent changes pane's diff is started with.
NEOVIM_DIFF_ROLE :: "AIODEV_ROLE=diff"

// How often panes no layout shows any more are let go, ending their Neovim.
@(private)
NEOVIM_SWEEP :: 500 * time.Millisecond

// App-wide registry of Neovim panes. Embedded in App.
Neovim_App :: struct {
	neovim_panes:    [dynamic]^Neovim_Pane,
	next_neovim_id:  u32,
	// Set by the process threads when any Neovim has news; neovim_tick polls every pane once it is.
	neovim_signal:   host.Signal,
	neovim_deadline: time.Tick,
	// The mouse button pressed on a Neovim pane, which its drags and release follow.
	neovim_drag:     Neovim_Drag,
	// Mouse drag selecting text inside a rich-Markdown Neovim window (WORK-685).
	neovim_md_drag:  Neovim_Md_Drag,
	// Whether an nvim is on PATH, looked up the first time anything asks (neovim_installed).
	neovim_found:    Maybe(bool),
}

// The grid Neovim's screen has, for a preview of the pane.
@(require_results)
neovim_screen_size :: proc(pane: ^Neovim_Pane) -> (columns, rows: int) {
	return int(pane.client.screen.columns), int(pane.client.screen.rows)
}

// Whether an `nvim` is on PATH. Without one, nothing offers Neovim: its commands leave the palette and their
// keys go to the pane, menus have no Neovim row, Agent changes has no Edit in Neovim button and `aio
// pane.open_neovim` fails (WORK-650). Looked up once, as a Neovim pane and a dropped file's Neovim start
// with AIODev's own PATH, which does not change while it runs.
@(require_results)
neovim_installed :: proc(app: ^App) -> bool {
	if known, ok := app.neovim_found.?; ok {return known}
	program, err := pty.resolve_program(NEOVIM_PROGRAM, context.temp_allocator)
	found := err.kind == .None
	if found {pty.program_destroy(&program, context.temp_allocator)}
	app.neovim_found = found
	return found
}

NEOVIM_MISSING :: "Neovim is not installed: no nvim is on PATH."

// What a term_view Neovim window hook needs to draw and hit its pane's grid.
@(private)
Neovim_Draw_Ctx :: struct {
	app:  ^App,
	w:    ^Window,
	pane: ^Neovim_Pane,
}

@(private)
Neovim_Drag :: struct {
	window: input.Window_Id,
	pane:   u32,
	button: neovim.Mouse_Button,
	cell:   [2]int,
	// Where the pane's grid is drawn, which the drag's cells are counted from.
	origin: [2]f32,
	active: bool,
}

Neovim_Pane :: struct {
	id:        u32,
	client:    neovim.Client,
	view:      term_view.Neovim_View,
	// What the pane started with, so a restored layout or a reopened pane starts it the same way.
	file:      string,
	directory: string,
	line:      int,
	started:   bool,
	exited:    bool,
	// Why Neovim is not running, shown in the pane: it could not start, or it exited.
	message:   string,
	// The terminal session of the shell the pane opened over, running out of sight until Neovim quits and
	// the pane shows it again; 0 for none. The pane owns it: closing the pane ends it.
	shell:     u32,
	// A close waits on Neovim's question about unsaved buffers; when Neovim then quits, the pane closes
	// instead of showing a shell.
	closing:   bool,
	// Opened over a shell and started at the size of the shell's pane, but not shown yet: Neovim takes
	// the pane at its first screen, so the pane never shows an empty grid in between (NEOVIM_TAKE_WAIT).
	pending:   bool,
	opened:    time.Tick,
	// The program status Neovim reports (WORK-548), in an entry no terminal pane shows: its session is a
	// headless terminal that parses only the OSC 7501 reports Neovim's Progress events become, and its
	// id is a session id of its own, by which status lists, notifications and jumps name the pane.
	status:    Session_Entry,
	// Per-window rich Markdown rendering state (WORK-685, D-111).
	markdown:  Neovim_Markdown,
	// Wheel lines not yet sent, as Neovim scrolls by whole wheel events; the rich-Markdown page's too.
	wheel_remainder: [2]f32,
	// Opened specifically to view/edit a Markdown file (AIODEV_ROLE=markdown; :q closes the pane).
	markdown_pane: bool,
	// The Agent changes pane whose Focus mode shows this Neovim (WORK-550), 0 for a pane of the layout. It
	// runs as long as that pane, has no program status or title of its own, and diffs one file at a time.
	host:      u32,
}

@(require_results)
neovim_find :: proc(app: ^App, id: u32) -> ^Neovim_Pane {
	for pane in app.neovim_panes {if pane.id == id {return pane}}
	return nil
}

@(private = "file")
neovim_pane_destroy :: proc(pane: ^Neovim_Pane) {
	if pane.started && !pane.exited {
		_ = neovim.markdown_flush_autosave(&pane.client)
	}
	neovim_markdown_destroy(&pane.markdown)
	neovim.destroy(&pane.client)
	term_view.neovim_view_destroy(&pane.view)
	if pane.status.session != nil {session_entry_destroy(&pane.status)}
	delete(pane.file)
	delete(pane.directory)
	free(pane)
}

// Ends the pane's Neovim and the shell it opened over.
@(private = "file")
neovim_pane_release :: proc(app: ^App, pane: ^Neovim_Pane) {
	if pane.shell != 0 {session_close(app, pane.shell)}
	neovim_pane_destroy(pane)
}

// Sessions are already gone when the app ends, so the panes' shells are not closed again.
neovim_app_destroy :: proc(state: ^Neovim_App) {
	for pane in state.neovim_panes {neovim_pane_destroy(pane)}
	delete(state.neovim_panes)
	state^ = {}
}

// A pane that opens `file` (none for an empty buffer) at 1-based `line` (0 for Neovim's choice), in
// `directory`. Neovim starts once the pane is laid out. `changes_host` is the Agent changes pane whose Focus
// mode it serves, 0 for a pane of the layout.
@(require_results)
neovim_pane_create :: proc(
	app: ^App,
	file, directory: string,
	line := 0,
	markdown_pane := false,
	changes_host: u32 = 0,
) -> ^Neovim_Pane {
	pane, err := new(Neovim_Pane)
	if err != nil {return nil}
	pane.line, pane.host = line, changes_host
	pane.markdown_pane = markdown_pane
	file_error, directory_error: runtime.Allocator_Error
	pane.file, file_error = strings.clone(file)
	pane.directory, directory_error = strings.clone(directory)
	if file_error != nil || directory_error != nil {
		neovim_pane_destroy(pane)
		return nil
	}
	store, store_error := term.create_headless({columns = 1, rows = 1}, 0)
	if store_error != .None {
		neovim_pane_destroy(pane)
		return nil
	}
	store.wall_clock = clock_wall_source(&app.clock)
	term.configure(store, neovim_status_options(app))
	pane.status.session = store
	pane.status.header.executable = header_clone(NEOVIM_PROGRAM)
	if _, append_error := append(&app.neovim_panes, pane); append_error != nil {
		neovim_pane_destroy(pane)
		return nil
	}
	app.next_neovim_id += 1
	pane.id = app.next_neovim_id
	app.next_session_id += 1
	pane.status.id = app.next_session_id
	neovim_status_name(app, pane)
	if app.neovim_deadline == {} {app.neovim_deadline = time.tick_add(host.clock_now(&app.clock), NEOVIM_SWEEP)}
	return pane
}

@(private)
neovim_pane_remove :: proc(app: ^App, id: u32) {
	for pane, i in app.neovim_panes {
		if pane.id != id {continue}
		neovim_pane_release(app, pane)
		ordered_remove(&app.neovim_panes, i)
		return
	}
}

// What Neovim inherits beyond AIODev's own environment, as a shell in a pane does: the `aio` beside this
// AIODev first on PATH and named by AIODEV_CLI, the pane's id, the instance name, and the theme record
// D-105 reads. A Neovim that serves an Agent changes pane's diff also gets AIODEV_ROLE=diff, so an init.lua
// can skip what belongs to a Neovim of its own, such as a dashboard or a restored session.
@(private = "file")
neovim_environment :: proc(app: ^App, pane: ^Neovim_Pane) -> []string {
	variables := make([dynamic]pty.Env_Var, 0, 6, context.temp_allocator)
	pane_environment(app, pane.status.id, &variables)
	count := len(variables) + (app.cli_directory != "" ? 1 : 0) + (pane.markdown_pane ? 1 : 0)
	environment := make([dynamic]string, 0, count, context.temp_allocator)
	for variable in variables {
		append(&environment, fmt.tprintf("%s=%s", variable.name, variable.value))
	}
	if app.cli_directory != "" {
		path, _ := os.lookup_env("PATH", context.temp_allocator)
		append(&environment, fmt.tprintf("PATH=%s;%s", app.cli_directory, path))
	}
	if pane.markdown_pane {
		append(&environment, "AIODEV_ROLE=markdown")
	}
	if pane.host != 0 {append(&environment, NEOVIM_DIFF_ROLE)}
	return environment[:]
}

@(private)
neovim_pane_start :: proc(app: ^App, pane: ^Neovim_Pane, columns, rows: int) {
	pane.started = true
	argv := make([dynamic]string, 0, 5, context.temp_allocator)
	append(&argv, NEOVIM_PROGRAM, "--embed")
	if pane.line > 0 {append(&argv, fmt.tprintf("+%d", pane.line))}
	if pane.file != "" {append(&argv, "--", pane.file)}
	directory := pane.directory
	if directory == "" || !os.is_dir(directory) {directory = localpath.home_directory(context.temp_allocator)}
	options := neovim.Start {
		argv          = argv[:],
		cwd           = directory,
		env           = neovim_environment(app, pane),
		columns       = columns,
		rows          = rows,
		// A diff's Markdown stays Neovim's own text, so both sides line up.
		rich_markdown = app.settings.neovim.rich_markdown && pane.host == 0,
	}
	app.neovim_signal.waker = host.waker_platform(&app.platform)
	switch neovim.start(&pane.client, options, host.signal_waker(&app.neovim_signal)) {
	case .None:
		if pane.host != 0 && neovim.diff_attach(&pane.client) != .None {neovim_lost(app)}
		return
	case .Not_Found:
		pane.message = "nvim is not on PATH, so Neovim cannot start here."
	case .Start_Failed, .Closed, .Protocol:
		pane.message = "Neovim could not start."
	case .Out_Of_Memory:
		pane.message = "Neovim could not start: out of memory."
	}
	pane.exited = true
	log.errorf("starting Neovim for a pane failed: %s", pane.message)
}

// The padding a pane gives Neovim's grid: the one a padding group gives nvim, as in a terminal pane.
@(private)
neovim_insets :: proc(app: ^App, w: ^Window) -> Pane_Insets {
	padding, _ := settings.process_padding(&app.settings, NEOVIM_PROGRAM)
	return {padding = math.round(f32(padding) * w.scale), header = pane_header_height(w.scale)}
}

@(private)
neovim_box :: proc(app: ^App, w: ^Window, shown: layout.Pane_Rect) -> Pane_Box {
	return pane_box(w.metrics, shown.rect, neovim_insets(app, w))
}

// Sizes the pane's Neovim to its rectangle, starting it at that size the first time.
@(private)
neovim_pane_fit :: proc(app: ^App, w: ^Window, rect: layout.Pane_Rect) {
	pane := neovim_find(app, rect.content.id)
	if pane == nil || pane.exited {return}
	box := neovim_box(app, w, rect)
	columns, rows := int(box.columns), int(box.rows)
	if !pane.started {
		neovim_pane_start(app, pane, columns, rows)
		return
	}
	if neovim.resize(&pane.client, columns, rows) != .None {neovim_lost(app)}
}

// A write to Neovim failed: it is gone, which the next poll reports as its exit.
@(private)
neovim_lost :: proc(app: ^App) {
	host.signal_raise(&app.neovim_signal)
}

neovim_deadline :: proc(app: ^App) -> (next: time.Tick, pending: bool) {
	if app.neovim_deadline == {} {return}
	return app.neovim_deadline, true
}

neovim_tick :: proc(app: ^App) {
	status_changed := false
	if host.signal_take(&app.neovim_signal) {
		for i := 0; i < len(app.neovim_panes); i += 1 {
			if neovim_pane_poll(app, app.neovim_panes[i]) {status_changed = true}
		}
	}
	// One sweep for every pane that changed, as update_sessions makes one for every shell.
	if status_changed {status_workspaces_changed(app)}
	if app.neovim_deadline == {} {return}
	now := host.clock_now(&app.clock)
	if time.tick_diff(now, app.neovim_deadline) > 0 {return}
	for i := len(app.neovim_panes) - 1; i >= 0; i -= 1 {
		pane := app.neovim_panes[i]
		if pane.pending && time.tick_diff(pane.opened, now) >= NEOVIM_TAKE_WAIT {neovim_take_pane(app, pane)}
		if pane.pending || neovim_shown_anywhere(app, pane.id) {continue}
		// A Focus mode's Neovim goes with its Agent changes pane.
		if pane.host != 0 && changes_find(app, pane.host) != nil {continue}
		neovim_pane_release(app, app.neovim_panes[i])
		ordered_remove(&app.neovim_panes, i)
	}
	app.neovim_deadline = len(app.neovim_panes) > 0 ? time.tick_add(now, NEOVIM_SWEEP) : {}
}

@(private = "file")
neovim_shown_anywhere :: proc(app: ^App, id: u32) -> bool {
	target := layout.Content{.Neovim, id}
	for workspace in app.workspaces {
		for &tab in workspace.tabs {
			if layout.find_content(&tab.tree, target) != layout.INVALID_NODE {return true}
		}
	}
	return false
}

@(private = "file", require_results)
neovim_pane_poll :: proc(app: ^App, pane: ^Neovim_Pane) -> (status_changed: bool) {
	if !pane.started || pane.exited {return}
	polled := neovim.poll(&pane.client)
	if pane.pending {
		neovim_pending_poll(app, pane, polled)
		return
	}
	if pane.host != 0 {
		changes_focus_polled(app, pane, polled)
		return
	}
	content := layout.Content{.Neovim, pane.id}
	if polled.markdown_changed {
		neovim_md_prune(pane)
	}
	if polled.markdown_move {
		neovim_md_process_visual_moves(app, pane)
	}
	if polled.markdown_align {
		neovim_md_process_aligns(app, pane)
	}
	if polled.flushed || polled.markdown_changed || polled.markdown_align {
		for w in app.windows {
			for shown in w.panes {if shown.content == content {w.dirty = true}}
			if hidden_panes_previewing(app, w, content) {w.dirty = true}
		}
	}
	if polled.title_changed || polled.directory_changed || polled.buffer_changed {
		layout_state_touch(app)
		neovim_status_name(app, pane)
		pane_titles_changed(app, content)
	}
	if polled.status {
		term.replay_write(pane.status.session, pane.client.status[:])
		clear(&pane.client.status)
		if neovim_status_changed(app, pane) {status_changed = true}
	}
	// Events name a Neovim pane by its status id, as its status events do and session_pane_find resolves.
	if polled.bell {
		pane_bell(app, pane.status.id)
	}
	if polled.quit_cancelled {pane.closing = false}
	if polled.exited {
		pane.exited = true
		pane.message = "Neovim exited."
		// Neovim's work ends with it, as a program's does when its shell's prompt returns.
		term.program_status_program_ended(pane.status.session)
		if neovim_status_changed(app, pane) {status_changed = true}
		mark_all_dirty(app)
		neovim_exited(app, pane)
	}
	return
}

// The term.Options of a Neovim pane's status store: it only listens for reports, while Activity is on.
neovim_status_options :: proc(app: ^App) -> term.Options {
	return {program_status_enabled = app.settings.status.enabled}
}

// Names the pane's status entry as the pane is named, for the lists and notices that show its reports.
@(private = "file")
neovim_status_name :: proc(app: ^App, pane: ^Neovim_Pane) {
	header := &pane.status.header
	title, directory := neovim_title(pane), neovim_directory(pane)
	pane_header_report(app, header, pane.status.id, header_clone(title), header_clone(directory))
	if header.title != title {
		delete(header.title)
		header.title = header_clone(title)
	}
	if header.directory != directory {
		delete(header.directory)
		header.directory = header_clone(directory)
	}
}

// Shows what changed in the pane's status store wherever program status shows, as a terminal pane's;
// neovim_tick sweeps the overviews once for every pane that changed.
@(private = "file", require_results)
neovim_status_changed :: proc(app: ^App, pane: ^Neovim_Pane) -> bool {
	if !term.take_program_status_change(pane.status.session) {return false}
	status_fanout(app, &pane.status)
	return true
}

// The name of the file Neovim is editing, or the one the pane opens before Neovim starts; else Neovim's
// own title when 'title' is on, else "Neovim".
@(require_results)
neovim_title :: proc(pane: ^Neovim_Pane) -> string {
	if file := neovim_file(pane); file != "" {return filepath.base(file)}
	if pane.client.title != "" {return pane.client.title}
	return CONTENT_POLICY[.Neovim].display_name
}

// The file Neovim is editing once it runs ("" for an unnamed buffer), else the one the pane will open:
// what a restored layout or a reopened pane opens.
@(require_results)
neovim_file :: proc(pane: ^Neovim_Pane) -> string {
	return pane.started ? pane.client.buffer : pane.file
}

// Neovim's working directory once it reports one, else the folder the pane started in.
@(require_results)
neovim_directory :: proc(pane: ^Neovim_Pane) -> string {
	return pane.client.directory != "" ? pane.client.directory : pane.directory
}

// The Neovim logo where a pane's badge shows, when program icons are on and it is ready.
@(require_results)
neovim_badge_atlas :: proc(app: ^App, size: f32) -> (atlas: render.Rect, result: render.Build_Status) {
	if !app.settings.tabs.program_icons {return}
	pixels := int(math.round(size))
	art, has_art := program_art_find(app, NEOVIM_PROGRAM)
	want, found := program_named_source(app, NEOVIM_PROGRAM, art, has_art, pixels)
	if !found {return}
	state: Program_Icon_State
	atlas, state, result = program_icon_atlas(app, want, pixels)
	if state != .Ready {atlas = {}}
	return
}

// Draws the pane's screen, or why there is none, laid out at the pane's layout rectangle.
@(private)
neovim_pane_draw :: proc(
	app: ^App,
	w: ^Window,
	rect: layout.Pane_Rect,
	shown: layout.Rect,
) -> (
	frame: term_view.Neovim_Frame,
	result: render.Build_Status,
) {
	frame.background = app.theme.pane
	pane := neovim_find(app, rect.content.id)
	if pane == nil {return}
	if pane.exited || pane.client.screen.columns == 0 {
		if pane.message == "" {return}
		radius := window_pane_radius(app, w)
		area := render.Rect{shown.x, shown.y, shown.width, shown.height}
		result = views.pane_message_draw(&w.list, &w.ui_text, app.theme, area, pane.message, w.scale, radius)
		return
	}
	focused := pane_has_keyboard(app, w, rect)
	box := pane_box(w.metrics, rect.rect, neovim_insets(app, w))
	clip := render.Rect{rect.rect.x, rect.rect.y, rect.rect.width, rect.rect.height}
	held := pane_cursor_held_elsewhere(app, w, rect)
	return neovim_screen_draw(app, w, pane, box.origin, clip, focused, held, terminal_caret_owner(rect.content))
}

// Draws a running Neovim's screen with its grid at `origin`, clipped to `clip` with the pane's corners.
// `focused` gives the cursor the keyboard's look, which the caret `owner` then holds; `held` hides it while
// the palette or the find bar has the keyboard.
@(private)
neovim_screen_draw :: proc(
	app: ^App,
	w: ^Window,
	pane: ^Neovim_Pane,
	origin: [2]f32,
	clip: render.Rect,
	focused, held: bool,
	owner: ui.Caret_Owner,
) -> (
	frame: term_view.Neovim_Frame,
	result: render.Build_Status,
) {
	frame.background = app.theme.pane
	minimum_contrast := f32(1)
	if app.settings.active_theme.terminal_light {
		minimum_contrast = f32(app.settings.terminal.minimum_contrast)
	}
	style := term_view.Neovim_Style {
		family           = app.family,
		focused          = focused,
		cursor_visible   = host.blink_visible(w.cursor_blink),
		cursor_hidden    = focused ? ui.caret_holds(&w.carets, owner) : held,
		cursor_color     = colour.rgba(app.settings.colors.cursor),
		cursor_text      = colour.rgba(app.settings.colors.cursor_text),
		minimum_contrast = minimum_contrast,
		cursor_effects   = cursor_effects(app),
		cursor_trail     = app.theme.caret_trail,
		cursor_dust      = &w.carets.dust,
		smooth_scroll    = app.animations && app.settings.neovim.smooth_scroll,
		animate_moves    = app.animations && app.settings.neovim.animate_moves,
		overlay_opacity  = f32(app.settings.neovim.overlay_opacity) / 100,
		float_blur       = f32(app.settings.neovim.float_blur) * w.scale,
		glass            = app.theme.glass.on,
		frost            = app.theme.glass.on ? app.theme.glass.frost : 1,
	}
	if app.settings.neovim.float_shadow {
		// The shadow AIODev's own popovers cast.
		popover := ui.popover_panel({}, w.scale)
		style.float_shadow = {
			color    = app.theme.shadow,
			offset   = {popover.shadow_x * w.scale, popover.shadow_y * w.scale},
			softness = popover.softness * w.scale,
		}
	}
	if render.push_layer(&w.list, clip, window_pane_radius(app, w)) != .None {return}
	md_ctx := Neovim_Draw_Ctx{app = app, w = w, pane = pane}
	hook := neovim_markdown_hook(&md_ctx)
	// The bars take presses where the layout puts a pane's windows; a Focus mode's Neovim takes its own.
	if pane.host == 0 {hook.window_drawn = neovim_scrollbar_hook_draw}
	frame, result = term_view.neovim_build(&pane.view, &pane.client, app.fonts, &app.cache, &w.list,
		origin, neovim_metrics(w, pane), style, w.frame, hook)
	moving := term_view.neovim_cursor_animating(&pane.view) || neovim_pane_scrolling(pane) ||
		term_view.neovim_moves_animating(&pane.view)
	if moving && !w.frame.resuming {w.frame_moved = true}
	return
}

// The folder of the focused pane, for a Neovim opened beside it.
@(private)
neovim_focused_directory :: proc(app: ^App, w: ^Window) -> string {
	if directory, refused := focused_launch_directory(app, w); !refused && directory != "" {return directory}
	if content, ok := window_focused_content(w); ok {
		if directory := content_directory(app, content); directory != "" && os.is_dir(directory) {
			return directory
		}
	}
	return localpath.home_directory(context.temp_allocator)
}

// Creates a Neovim pane and places it at `placement` beside `node` of the workspace's tab at
// `tab_index`; a pane that cannot be placed is removed. Returns the pane, nil when it could not open.
@(private, require_results)
neovim_pane_place :: proc(
	app: ^App,
	w: ^Window,
	workspace: ^Workspace,
	tab_index: int,
	node: layout.Node_Id,
	path, directory: string,
	line: int,
	markdown_pane: bool,
	placement: Pane_Placement,
	focus: bool,
	ratio: f32,
	direction: Maybe(layout.Direction),
) -> ^Neovim_Pane {
	pane := neovim_pane_create(app, path, directory, line, markdown_pane)
	if pane == nil {return nil}
	content := layout.Content{.Neovim, pane.id}
	if !pane_place(app, w, workspace, tab_index, node, content, placement, focus, ratio, direction) {
		neovim_pane_remove(app, pane.id)
		return nil
	}
	if w != nil {w.dirty = true}
	return pane
}

// Opens Neovim on `file` beside the pane at `node` of w. Returns false only when it could not be placed.
@(require_results)
neovim_open_placed :: proc(
	app: ^App,
	w: ^Window,
	node: layout.Node_Id,
	file, directory: string,
	line: int,
	placement: Pane_Placement,
) -> bool {
	acting, beside, found := pane_placement_window(app, w, node, placement)
	if !found {return false}
	return neovim_pane_place(
		app, acting, acting.workspace, acting.workspace.selected, beside, file, directory, line, false,
		placement, true, commands.SPLIT_DEFAULT.ratio, nil,
	) != nil
}

// The palette's and keys' Open Neovim: an empty buffer beside the focused pane, in its folder.
neovim_open_focused :: proc(app: ^App, w: ^Window) {
	tree := window_tree(w)
	if tree == nil {return}
	if !neovim_open_placed(app, w, tree.focus, "", neovim_focused_directory(app, w), 0, .Split_Auto) {
		notify(app, .Error, "Could not open Neovim.")
	}
}

// Edits `path` at `line` in Neovim beside the pane at `node`: in the tab's Neovim pane when it has one,
// else in a new one split beside it.
neovim_edit_beside :: proc(app: ^App, w: ^Window, node: layout.Node_Id, path: string, line: int) {
	tree := window_tree(w)
	if tree == nil {return}
	for i in 0 ..< len(tree.nodes) {
		content, is_pane := layout.pane_content(tree, layout.Node_Id(i))
		if !is_pane || content.kind != .Neovim {continue}
		pane := neovim_find(app, content.id)
		if pane == nil || pane.exited {continue}
		if !pane.started {
			delete(pane.file)
			pane.file, _ = strings.clone(path)
			pane.line = line
		} else if neovim.edit(&pane.client, path, line) != .None {
			continue
		}
		pane_focus(app, w, layout.Node_Id(i))
		return
	}
	if !neovim_open_placed(app, w, node, path, filepath.dir(path), line, .Split_Auto) {
		notify(app, .Error, "Could not open the file in Neovim.")
	}
}

// `aio pane.open_neovim [path]`: run in a shell pane, Neovim in that pane over its shell; otherwise, or
// with --direction, --ratio or --float, a split beside the target pane or a float. `caller` is the pane
// aio ran in, 0 outside AIODev. Neovim works in a folder it is given, as `nvim .` does in that folder,
// else in the file's folder, else in the pane's.
@(require_results)
control_neovim_open :: proc(
	app: ^App,
	w: ^Window,
	target: Pane_Target,
	invocation: commands.Invocation,
	caller: u32,
) -> Outcome {
	file := .File in invocation.given ? invocation.file : ""
	directory := os.is_dir(file) ? file : filepath.dir(file)
	if file == "" {
		directory = localpath.home_directory(context.temp_allocator)
		if folder, refused := content_launch_directory(app, target.pane.content); !refused && folder != "" {
			directory = folder
		} else if shown := content_directory(app, target.pane.content); shown != "" {
			directory = shown
		}
	}
	// As `nvim` run in that shell would, unless a split or float is asked for.
	entry := target.pane.session
	if entry != nil && entry.id == caller && invocation.given & {.Direction, .Ratio, .Float} == {} {
		node := target.pane.node
		if !neovim_open_over(app, target.workspace, target.pane.tab, node, entry.id, file, directory) {
			return outcome_failure(.Failed, "could not open Neovim")
		}
		if invocation.focus && w != nil {pane_focus(app, w, target.pane.node)}
		return {}
	}
	placement: Pane_Placement = .Float in invocation.given ? .Float : .Split_Auto
	if neovim_pane_place(
		app, w, target.workspace, target.pane.tab, target.pane.node, file, directory, 0, false,
		placement, invocation.focus, invocation.ratio, commands.given_direction(invocation),
	) == nil {
		return outcome_failure(.Failed, "could not open Neovim")
	}
	return {}
}

// --- Focus ---

// A Neovim pane hears the pane's focus, and so does the Neovim of an Agent changes pane in Focus mode.
neovim_focus_changed :: proc(app: ^App, content: layout.Content, focused: bool) {
	pane: ^Neovim_Pane
	#partial switch content.kind {
	case .Neovim:
		pane = neovim_find(app, content.id)
	case .Changes:
		if changes := changes_find(app, content.id); changes != nil && changes.focus.active {
			pane = changes_focus_neovim(app, content.id)
		}
	}
	if pane == nil || !pane.started || pane.exited {return}
	if neovim.set_focus(&pane.client, focused) != .None {neovim_lost(app)}
}

neovim_active :: proc(w: ^Window) -> bool {
	content, ok := window_focused_content(w)
	return ok && content.kind == .Neovim
}

// The running Neovim the window's typing goes to: the focused Neovim pane's, or the Neovim of the focused
// Agent changes pane while its Focus mode has the keyboard.
@(require_results)
neovim_focused :: proc(app: ^App, w: ^Window) -> ^Neovim_Pane {
	content, ok := window_focused_content(w)
	if !ok {return nil}
	pane: ^Neovim_Pane
	#partial switch content.kind {
	case .Neovim:
		pane = neovim_find(app, content.id)
	case .Changes:
		if changes := changes_find(app, content.id); changes != nil && changes_focus_typing(changes) {
			pane = changes_focus_neovim(app, content.id)
		}
	}
	if pane == nil || !pane.started || pane.exited {return nil}
	return pane
}

// --- Keyboard ---

// Keys for the focused Neovim pane, or for the Neovim of an Agent changes pane's Focus mode. As in a
// terminal, the app's shortcuts come first and the leader pressed twice passes a key past them.
neovim_key :: proc(app: ^App, w: ^Window, e: input.Key_Event) {
	key, consumed := content_key_prelude(app, w, e, true)
	if consumed {return}
	if content_key_command(app, w, e, key) {return}
	status_inbox_typed(w, e)
	if ui.find_has_keyboard(&w.find) {
		find_bar_key(app, w, e, key.logical)
		return
	}
	pane := neovim_focused(app, w)
	if pane == nil {return}
	buffer: [NEOVIM_KEY_MAX]u8
	notation := neovim_key_notation(e, buffer[:])
	if notation == "" {return}
	if notation != "g" && notation != "j" && notation != "k" {neovim_md_reset_goal(pane)}
	if neovim.input(&pane.client, notation) != .None {neovim_lost(app)}
	host.blink_reset(&w.cursor_blink, host.clock_now(&app.clock))
	neovim_pointer_hide(app, w, pane)
}

// Text typed without a key of its own, such as an input method's.
neovim_text :: proc(app: ^App, w: ^Window, text: string) {
	pane := neovim_focused(app, w)
	if pane == nil {return}
	escaped, _ := strings.replace_all(text, "<", "<lt>", context.temp_allocator)
	if neovim.input(&pane.client, escaped) != .None {neovim_lost(app)}
	host.blink_reset(&w.cursor_blink, host.clock_now(&app.clock))
	neovim_pointer_hide(app, w, pane)
}

// Pastes the clipboard into the focused Neovim as Neovim's own paste does, so it lands as one undo step
// and is not run through mappings.
neovim_paste :: proc(app: ^App, w: ^Window) {
	pane := neovim_focused(app, w)
	if pane == nil {return}
	text, ok := platform_api.clipboard_get_text(&app.platform, context.temp_allocator)
	if !ok || len(text) == 0 {return}
	if neovim.paste(&pane.client, text) != .None {neovim_lost(app)}
}

// The topmost grid of `pane` that takes the mouse at (x, y), and where it is drawn: a float that takes no
// input, or that rich Markdown hides, lets the point through, and the base grid is never the one. Respects
// ext_multigrid z-order, so focusable floats (Snacks, Telescope, completion) win over the windows below.
@(private)
neovim_grid_at :: proc(
	app: ^App,
	w: ^Window,
	pane: ^Neovim_Pane,
	origin: [2]f32,
	x, y: f32,
) -> (
	grid: ^neovim.Grid_View,
	rect: render.Rect,
) {
	s := &pane.client.screen
	cw, ch := w.metrics.cell_width, w.metrics.cell_height
	rich := neovim_pane_rich(app, pane)
	#reverse for &candidate in s.grids {
		if candidate.kind == .Base {continue}
		off: [2]f32
		if candidate.kind == .Float {
			if !candidate.focusable {continue}
			if rich && neovim.markdown_float_hidden(&pane.client.markdown, candidate.window) {continue}
			off = neovim_md_float_offset(app, w, pane, &candidate, s, origin, w.metrics)
		}
		r := render.Rect {
			origin.x + f32(candidate.column) * cw + off.x,
			origin.y + f32(candidate.row) * ch + off.y,
			f32(candidate.columns) * cw,
			f32(candidate.rows) * ch,
		}
		if render.rect_contains(r, x, y) {return &candidate, r}
	}
	return
}

// The viewport of a Window grid drawn at `rect`: its rows between the top and bottom margins.
@(private)
neovim_window_viewport :: proc(w: ^Window, grid: ^neovim.Grid_View, rect: render.Rect) -> render.Rect {
	top, rows := term_view.neovim_viewport(grid)
	ch := w.metrics.cell_height
	return {rect.x, rect.y + f32(top) * ch, rect.width, f32(rows) * ch}
}

// The Neovim under (x, y) and the grid cell there, clamped to the grid: a Neovim pane's body, or the
// Neovim an Agent changes pane's Focus mode shows there. ok is false anywhere else.
@(private = "file")
neovim_cell_at :: proc(app: ^App, w: ^Window, x, y: f32) -> (pane: ^Neovim_Pane, cell: [2]int, ok: bool) {
	hit, found := layout.hit_test(w.panes[:], x, y)
	if !found {return}
	origin: [2]f32
	#partial switch hit.content.kind {
	case .Neovim:
		if y < pane_body_rect(w, hit).y {return}
		pane = neovim_find(app, hit.content.id)
		origin = pane_box(w.metrics, hit.rect, neovim_insets(app, w)).origin
	case .Changes:
		pane, origin = changes_focus_viewport_at(app, w, hit, x, y)
	}
	if pane == nil {return}
	return pane, neovim_cell(app, w, pane, origin, x, y), true
}

// The cell at (x, y) of a Neovim whose grid is drawn at `origin`, clamped to its grid; a point over a float
// rich Markdown moved is taken back to where Neovim has that float.
@(private)
neovim_cell :: proc(app: ^App, w: ^Window, pane: ^Neovim_Pane, origin: [2]f32, x, y: f32) -> [2]int {
	s := &pane.client.screen
	m := neovim_metrics(w, pane)
	px, py := neovim_md_unmap_float_point(app, w, pane, origin, x, y)
	column := int(math.floor((px - origin.x) / m.cell_width))
	row := int(math.floor((py - origin.y) / m.cell_height))
	return {clamp(column, 0, max(s.columns - 1, 0)), clamp(row, 0, max(s.rows - 1, 0))}
}

// The cells a Neovim draws: a pane's at the terminal font size, Focus mode's at the diff's text size.
@(private, require_results)
neovim_metrics :: proc(w: ^Window, pane: ^Neovim_Pane) -> term_view.Metrics {
	return pane.host != 0 ? w.diff_metrics : w.metrics
}

@(private = "file")
neovim_modifiers :: proc(modifiers: input.Modifiers) -> (result: bit_set[neovim.Modifier; u8]) {
	if .Shift in modifiers {result += {.Shift}}
	if .Control in modifiers {result += {.Ctrl}}
	if .Alt in modifiers {result += {.Alt}}
	if .Super in modifiers {result += {.Super}}
	return
}

@(private = "file")
neovim_mouse :: proc(
	app: ^App,
	pane: ^Neovim_Pane,
	button: neovim.Mouse_Button,
	action: neovim.Mouse_Action,
	modifiers: input.Modifiers,
	cell: [2]int,
) {
	if !pane.started || pane.exited || !pane.client.mouse {return}
	if neovim.input_mouse(&pane.client, button, action, neovim_modifiers(modifiers), cell.y, cell.x) != .None {
		neovim_lost(app)
	}
}

neovim_claims :: proc(app: ^App, w: ^Window, x, y: f32) -> bool {
	shown, found := layout.hit_test(w.panes[:], x, y)
	return found && shown.content.kind == .Neovim
}

neovim_leave :: proc(_: ^App, w: ^Window) {
	neovim_md_leave(w)
	pane_scrollbar_hover_leave(w, .Neovim)
}

neovim_hover :: proc(app: ^App, w: ^Window, owner: Pointer_Target, e: input.Mouse_Move_Event) {
	if neovim_md_drag_hover(app, w, e) {return}
	drag := &app.neovim_drag
	if drag.active && drag.window == w.id {
		pane := neovim_find(app, drag.pane)
		if pane == nil {
			drag^ = {}
			return
		}
		cell := neovim_cell(app, w, pane, drag.origin, f32(e.x), f32(e.y))
		if cell != drag.cell {
			drag.cell = cell
			neovim_mouse(app, pane, drag.button, .Drag, e.modifiers, cell)
		}
		return
	}
	if owner != .Neovim_Page {
		neovim_leave(app, w)
		return
	}
	x, y := f32(e.x), f32(e.y)
	if shown, found := layout.hit_test(w.panes[:], x, y);
	   found && shown.content.kind == .Neovim && y >= pane_body_rect(w, shown).y {
		if window, on_bar := neovim_scrollbar_at(app, w, shown, x, y); on_bar {
			neovim_md_leave(w)
			pane_scrollbar_hover_set(w, Pane_Bar{shown.content, window})
			pointer_set(app, w, .Arrow)
			return
		}
		pane_scrollbar_hover_leave(w, .Neovim)
		if pane := neovim_find(app, shown.content.id); pane != nil && neovim_md_hover(app, w, pane, shown, e) {
			return
		}
	}
	neovim_leave(app, w)
	pointer_set(app, w, .Text)
}

neovim_press :: proc(app: ^App, w: ^Window, e: input.Mouse_Button_Event) {
	x, y := f32(e.x), f32(e.y)
	shown, found := layout.hit_test(w.panes[:], x, y)
	if !found || shown.content.kind != .Neovim {return}
	pane_focus(app, w, shown.node)
	if e.button == .Left && y >= pane_body_rect(w, shown).y {
		if window, on_bar := neovim_scrollbar_at(app, w, shown, x, y);
		   on_bar && pane_scrollbar_press(app, w, shown, x, y, window) {return}
	}
	pane := neovim_find(app, shown.content.id)
	if pane == nil || y < pane_body_rect(w, shown).y {return}
	if neovim_md_press(app, w, pane, shown, e) {return}
	neovim_press_at(app, w, pane, pane_box(w.metrics, shown.rect, neovim_insets(app, w)).origin, e)
}

// A press on a Neovim whose grid is drawn at `origin`; its drags and its release follow it there.
@(private)
neovim_press_at :: proc(
	app: ^App, w: ^Window, pane: ^Neovim_Pane, origin: [2]f32, e: input.Mouse_Button_Event,
) {
	button: neovim.Mouse_Button
	#partial switch e.button {
	case .Left:
		button = .Left
	case .Right:
		button = .Right
	case .Middle:
		button = .Middle
	case:
		return
	}
	cell := neovim_cell(app, w, pane, origin, f32(e.x), f32(e.y))
	app.neovim_drag = {
		window = w.id,
		pane   = pane.id,
		button = button,
		cell   = cell,
		origin = origin,
		active = true,
	}
	neovim_mouse(app, pane, button, .Press, e.modifiers, cell)
}

neovim_release :: proc(app: ^App, w: ^Window, e: input.Mouse_Button_Event) -> bool {
	if e.button == .Left && pane_scrollbar_end(w, .Neovim) {
		w.dirty = true
		return true
	}
	if neovim_md_release(app, w) {return true}
	drag := app.neovim_drag
	if !drag.active || drag.window != w.id {return false}
	app.neovim_drag = {}
	if pane := neovim_find(app, drag.pane); pane != nil {
		neovim_mouse(app, pane, drag.button, .Release, e.modifiers, drag.cell)
	}
	return true
}

// Capture loss ends a drag where it last was, so Neovim does not keep extending a selection.
neovim_cancel :: proc(app: ^App, w: ^Window) {
	if pane_scrollbar_end(w, .Neovim) {w.dirty = true}
	neovim_md_cancel(app, w)
	drag := app.neovim_drag
	if !drag.active || drag.window != w.id {return}
	app.neovim_drag = {}
	if pane := neovim_find(app, drag.pane); pane != nil {
		neovim_mouse(app, pane, drag.button, .Release, {}, drag.cell)
	}
}

// The wheel over a Neovim pane's body sends a wheel event per line a terminal pane would scroll, so
// Neovim scrolls as much as it does in a terminal.
@(require_results)
neovim_wheel :: proc(app: ^App, w: ^Window, shown: layout.Pane_Rect, e: input.Mouse_Wheel_Event) -> bool {
	x, y := f32(e.x), f32(e.y)
	if y < pane_body_rect(w, shown).y {return false}
	pane := neovim_find(app, shown.content.id)
	if pane == nil {return false}
	if neovim_md_wheel(app, w, pane, shown, e) {return true}
	cell := neovim_cell_of(app, w, pane, shown, x, y)
	vertical := wheel_lines(&pane.wheel_remainder.y, e.delta_y)
	horizontal := wheel_lines(&pane.wheel_remainder.x, e.delta_x)
	for _ in 0 ..< abs(vertical) {
		neovim_mouse(app, pane, .Wheel, vertical > 0 ? .Up : .Down, e.modifiers, cell)
	}
	for _ in 0 ..< abs(horizontal) {
		neovim_mouse(app, pane, .Wheel, horizontal > 0 ? .Right : .Left, e.modifiers, cell)
	}
	return true
}

// The Neovim a shown pane draws: a Neovim pane's, or the Neovim of an Agent changes pane in Focus mode;
// nil for any other pane.
@(private)
neovim_shown :: proc(app: ^App, shown: layout.Pane_Rect) -> ^Neovim_Pane {
	#partial switch shown.content.kind {
	case .Neovim:
		return neovim_find(app, shown.content.id)
	case .Changes:
		if changes := changes_find(app, shown.content.id); changes != nil && changes.focus.active {
			return changes_focus_neovim(app, shown.content.id)
		}
	}
	return nil
}

// Whether the Neovim `shown` draws takes the window's typing, so its cursor moves as a focused one's.
@(private)
neovim_shown_keyboard :: proc(app: ^App, w: ^Window, shown: layout.Pane_Rect) -> bool {
	if !pane_has_keyboard(app, w, shown) {return false}
	if shown.content.kind != .Changes {return true}
	changes := changes_find(app, shown.content.id)
	return changes != nil && changes_focus_typing(changes)
}

// Advances the smooth scroll of every Neovim w shows, windows and rich-Markdown pages; true while
// text still travels.
neovim_scroll_motion :: proc(app: ^App, w: ^Window, frame: render.Frame_Time) -> bool {
	duration := time.Duration(app.settings.neovim.scroll_duration) * time.Millisecond
	enabled := app.animations && app.settings.neovim.smooth_scroll && window_drawable(w)
	moved := false
	for shown in w.panes {
		if np := neovim_shown(app, shown); np != nil {
			if term_view.neovim_scroll_animate(&np.view, frame, duration, enabled) {moved = true}
			if neovim_md_glide_animate(np, frame, duration, enabled) {moved = true}
		}
	}
	return moved
}

// A window's text or a rich-Markdown page of `pane` is still gliding to its scroll.
@(private)
neovim_pane_scrolling :: proc(pane: ^Neovim_Pane) -> bool {
	return term_view.neovim_scroll_animating(&pane.view) || neovim_md_gliding(pane)
}

neovim_scrolls_animating :: proc(app: ^App, w: ^Window) -> bool {
	if !window_drawable(w) {return false}
	for shown in w.panes {
		if np := neovim_shown(app, shown); np != nil && neovim_pane_scrolling(np) {return true}
	}
	return false
}

// Advances the slide of every window and float of every Neovim w shows; true while one still moves.
neovim_move_motion :: proc(app: ^App, w: ^Window, frame: render.Frame_Time) -> bool {
	duration := time.Duration(app.settings.neovim.move_duration) * time.Millisecond
	enabled := app.animations && app.settings.neovim.animate_moves && window_drawable(w)
	moved := false
	for shown in w.panes {
		if np := neovim_shown(app, shown); np != nil {
			moved ||= term_view.neovim_moves_animate(&np.view, frame, duration, enabled)
		}
	}
	return moved
}

neovim_moves_animating :: proc(app: ^App, w: ^Window) -> bool {
	if !window_drawable(w) {return false}
	for shown in w.panes {
		if np := neovim_shown(app, shown); np != nil && term_view.neovim_moves_animating(&np.view) {return true}
	}
	return false
}

when AIO_CONTROL {
	// The verification keys of the Neovim panes: the focused one under neovim.*, with the text of each grid
	// row, and every pane under neovim.pane.<id>.*.
	neovim_state_report :: proc(r: ^State_Report, app: ^App, w: ^Window) {
		state_value(r, "neovim.count", len(app.neovim_panes))
		state_value(r, "neovim.active", neovim_active(w))
		focused: ^Neovim_Pane
		if content, ok := window_focused_content(w); ok && content.kind == .Neovim {
			focused = neovim_find(app, content.id)
		}
		neovim_pane_state(r, "neovim", focused)
		if focused != nil {
			s := &focused.client.screen
			for y in 0 ..< s.rows {
				state_text(r, state_key("neovim.row.%d", y), neovim_row_text(&focused.client, y))
			}
			neovim_scrollbars_state(r, app, w, focused)
		}
		for pane in app.neovim_panes {neovim_pane_state(r, state_key("neovim.pane.%d", pane.id), pane)}
	}

	// The bars the focused pane shows, in window grid order: each one's Neovim window, extent and place.
	@(private = "file")
	neovim_scrollbars_state :: proc(r: ^State_Report, app: ^App, w: ^Window, pane: ^Neovim_Pane) {
		count := 0
		for shown in w.panes {
			if shown.content != {.Neovim, pane.id} {continue}
			for grid in pane.client.screen.grids {
				if grid.kind != .Window {continue}
				bar, visible := neovim_scrollbar_geometry(app, w, shown, grid.window)
				if !visible {continue}
				state_value(r, state_key("neovim.scrollbar.%d.window", count), grid.window)
				state_value(r, state_key("neovim.scrollbar.%d.total", count), bar.extent.total)
				state_value(r, state_key("neovim.scrollbar.%d.visible", count), bar.extent.visible)
				state_value(r, state_key("neovim.scrollbar.%d.offset", count), bar.extent.offset)
				state_rect(r, state_key("neovim.scrollbar.%d.track", count), bar.track)
				state_rect(r, state_key("neovim.scrollbar.%d.thumb", count), bar.thumb)
				count += 1
			}
		}
		state_value(r, "neovim.scrollbars", count)
	}

	// One pane's keys under `prefix`; a nil pane reports a blank one. A Focus mode's Neovim names its
	// Agent changes pane (`host`) and what its diff last reported (`diff.*`).
	@(private)
	neovim_pane_state :: proc(r: ^State_Report, prefix: string, pane: ^Neovim_Pane) {
		blank: Neovim_Pane
		p := pane != nil ? pane : &blank
		s := &p.client.screen
		floats := 0
		for grid in s.grids {if grid.kind == .Float {floats += 1}}
		state_value(r, state_key("%s.id", prefix), p.id)
		state_value(r, state_key("%s.started", prefix), p.started)
		state_value(r, state_key("%s.exited", prefix), p.exited)
		state_text(r, state_key("%s.message", prefix), p.message)
		state_text(r, state_key("%s.file", prefix), p.file)
		state_text(r, state_key("%s.buffer", prefix), p.client.buffer)
		state_text(r, state_key("%s.title", prefix), p.client.title)
		state_text(r, state_key("%s.directory", prefix), p.client.directory)
		state_value(r, state_key("%s.mouse", prefix), p.client.mouse)
		state_value(r, state_key("%s.columns", prefix), s.columns)
		state_value(r, state_key("%s.rows", prefix), s.rows)
		state_value(r, state_key("%s.grids", prefix), len(s.grids))
		state_value(r, state_key("%s.floats", prefix), floats)
		state_value(r, state_key("%s.shell", prefix), p.shell)
		state_value(r, state_key("%s.unsaved", prefix), p.client.unsaved)
		state_value(r, state_key("%s.closing", prefix), p.closing)
		state_value(r, state_key("%s.cursor_row", prefix), s.cursor_screen_row)
		state_value(r, state_key("%s.cursor_column", prefix), s.cursor_screen_column)
		state_word(r, state_key("%s.cursor_shape", prefix), s.mode.shape)
		state_value(r, state_key("%s.scrolling", prefix), neovim_pane_scrolling(p))
		state_value(r, state_key("%s.sliding", prefix), term_view.neovim_moves_animating(&p.view))
		state_value(r, state_key("%s.generation", prefix), s.generation)
		rich_windows := 0
		for mw in p.client.markdown.windows {if mw.enabled {rich_windows += 1}}
		state_value(r, state_key("%s.markdown_windows", prefix), rich_windows)
		state_word(r, state_key("%s.markdown_mode", prefix), p.client.markdown.mode)
		state_value(r, state_key("%s.host", prefix), p.host)
		d := &p.client.diff
		state_value(r, state_key("%s.diff.reports", prefix), d.reports)
		state_text(r, state_key("%s.diff.after", prefix), d.after)
		state_value(r, state_key("%s.diff.snapshot", prefix), d.snapshot)
		state_value(r, state_key("%s.diff.windows", prefix), d.windows)
		state_value(r, state_key("%s.diff.changed_before", prefix), d.changed_before)
		state_value(r, state_key("%s.diff.changed_after", prefix), d.changed_after)
		state_text(r, state_key("%s.diff.format", prefix), d.format)
	}

	// Screen row y as the grids compose it, trailing spaces trimmed.
	@(private)
	neovim_row_text :: proc(client: ^neovim.Client, y: int) -> string {
		s := &client.screen
		out := strings.builder_make(context.temp_allocator)
		for x in 0 ..< s.columns {
			cell, _ := neovim.screen_cell(s, y, x)
			switch {
			case cell.glyph == 0:
			case cell.glyph & neovim.GLYPH_CLUSTER != 0:
				strings.write_string(&out, neovim.cluster(client, cell.glyph))
			case:
				strings.write_rune(&out, rune(cell.glyph))
			}
		}
		return strings.trim_right(strings.to_string(out), " ")
	}
}
