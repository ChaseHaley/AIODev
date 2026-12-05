package main

import "aio:commands"
import "aio:control"
import "cosmos:colour"
import "cosmos:input"
import "aio:layout"
import "cosmos:perf"
import "cosmos:platform"
import "cosmos:render"
import "aio:term"
import "aio:verify_protocol"
import "core:fmt"
import "core:log"
import "core:math"
import "core:strings"
import "core:time"
@(require) import "cosmos:ui"
@(require) import "cosmos:host"

// These imports are used only when AIO_CONTROL is set.
_ :: fmt
_ :: log
_ :: math
_ :: strings
_ :: time
_ :: commands
_ :: control
_ :: colour
_ :: layout
_ :: input
_ :: perf
_ :: platform
_ :: render
_ :: term
_ :: verify_protocol

AIO_CONTROL :: #config(AIO_CONTROL, false)

when AIO_CONTROL {
	// The state keys a drive's reply names when they change, in reply order. A key with words reports
	// a change to true or false in them; any other key reports key=value.
	Changed_Key :: struct {
		key:                       string,
		became_true, became_false: string,
	}

	CHANGED_KEYS :: [?]Changed_Key {
		{key = WINDOW_VISIBLE_KEY, became_true = "window shown", became_false = "window hidden"},
		{key = WINDOWS_COUNT_KEY},
		{key = WINDOW_ID_KEY},
		{key = WINDOW_ORIGIN_KEY},
		{key = WINDOW_SIZE_KEY},
		{key = WINDOW_DPI_KEY},
		{key = WINDOW_FOCUSED_KEY},
		{key = GRID_SIZE_KEY},
		{key = PALETTE_OPEN_KEY, became_true = "palette opened", became_false = "palette closed"},
		{key = PALETTE_QUERY_KEY},
		{key = PALETTE_ITEM_KEY},
		{key = PALETTE_SELECTED_KEY},
		{key = FIND_OPEN_KEY, became_true = "find opened", became_false = "find closed"},
		{key = FIND_QUERY_KEY},
		{key = FIND_MATCHES_KEY},
		{key = SESSION_VIEWPORT_KEY},
		{key = SESSION_SELECTION_KEY},
		{key = GLASS_ON_KEY},
		{key = GLASS_BACKDROP_KEY},
	}

	// Server-side timings. A read or drive waits this long for the window to present before it starts.
	GATE_TIMEOUT_MS :: 5000
	// A drive answers once the focused content has been quiet DRIVE_IDLE_MS, or at DRIVE_TIMEOUT_MS.
	DRIVE_IDLE_MS :: 50
	DRIVE_TIMEOUT_MS :: 1000
	// A resize may report only once the grid follows, which takes longer than the frame; its drive waits this
	// long instead of DRIVE_TIMEOUT_MS.
	RESIZE_TIMEOUT_MS :: 5000
	// The slowest fixed-budget drive, a gated resize, answers before a client stops waiting.
	#assert(GATE_TIMEOUT_MS + RESIZE_TIMEOUT_MS < control.CLIENT_TIMEOUT_MS)
	// A quit's answer has this long to reach the client, checked every QUIT_POLL, before the app exits.
	QUIT_DRAIN :: time.Second
	QUIT_POLL :: 10 * time.Millisecond
	// A mouse drag moves in this many even steps, one nanosecond apart, and releases a nanosecond later.
	MOUSE_DRAG_STEPS :: 4

	Verify :: struct {
		server: ^control.Server,
		request: Verify_Request,
		// When the focused pane's content last changed, or the last drive began.
		changed: time.Tick,
		// state's frames.presented: swap-chain presents of the verified window, from DXGI statistics.
		// perf's frames.presented is perf.Stats.presented, successful frame_render calls of every
		// window; both keys keep their published meaning, and this is the one place stating it.
		generation, frames: u64,
		pointer_updates: u64,
		session_id: u32,
		presented: bool,
		presents: [dynamic]Verify_Present,
		mouse_window: input.Window_Id,
		target_window: input.Window_Id,
		buttons: input.Mouse_Buttons,
	}

	Verify_Present :: struct {
		id: input.Window_Id,
		surface: ^render.Surface,
		count: u32,
	}

	// The control request in flight; nil is idle. Only the procs from verify_accept to verify_end
	// write it. A read or the start of a drive finishes in the tick it begins, so neither is a state.
	Verify_Request :: union {
		Verify_Gate,
		Verify_Wait,
		Verify_Drive,
		Verify_Quitting,
	}

	// A polled control message and the request parsed from its arguments, which the request
	// borrows. The state holding it destroys both.
	Verify_Message :: struct {
		transport: ^control.Message,
		request: verify_protocol.Request,
	}

	// A read or drive held until the window has presented what it last drew, so it never sees a
	// stale frame.
	Verify_Gate :: struct {
		message: Verify_Message,
		then: Verify_Gated,
		started: time.Tick,
		request_frame: u64,
		// The window had a frame to draw when the request arrived.
		needs_frame: bool,
	}

	Verify_Gated :: enum {
		Read,
		Drive,
	}

	Verify_Wait :: struct {
		message: Verify_Message,
		started: time.Tick,
		request_frame: u64,
	}

	// A drive has happened; its reply waits for the window to settle, then reports what changed.
	Verify_Drive :: struct {
		message: Verify_Message,
		started: time.Tick,
		request_frame: u64,
		before: term.Snapshot,
		before_state: []verify_protocol.State_Entry,
	}

	// The reply to the request that quit has been sent; the app's quit is held until it is delivered.
	Verify_Quitting :: struct {
		id: u64,
		started: time.Tick,
	}

	Verify_Action :: enum {
		Read,
		Wait,
		Drive,
		Quit,
	}

	// Every request type names its action, so a new one cannot silently become a drive.
	verify_action :: proc(request: verify_protocol.Request) -> (action: Verify_Action) {
		switch r in request {
		case nil:
			action = .Read
		case verify_protocol.Ping,
		     verify_protocol.Screen,
		     verify_protocol.Cells,
		     verify_protocol.State,
		     verify_protocol.Expect,
		     verify_protocol.Help,
		     verify_protocol.Capture,
		     verify_protocol.Pixels,
		     verify_protocol.Diff,
		     verify_protocol.Draws,
		     verify_protocol.Perf,
		     verify_protocol.Vt,
		     verify_protocol.Window_At:
			action = .Read
		case verify_protocol.Wait:
			action = .Wait
		case verify_protocol.Tray:
			action = r.action == .Quit ? .Quit : .Drive
		case verify_protocol.Type,
		     verify_protocol.Key,
		     verify_protocol.Run,
		     verify_protocol.Mouse,
		     verify_protocol.Drop,
		     verify_protocol.Drag,
		     verify_protocol.Focus,
		     verify_protocol.Resize,
		     verify_protocol.Dpi,
		     verify_protocol.Command,
		     verify_protocol.Pick,
		     verify_protocol.Window_Select,
		     verify_protocol.Window_Move,
		     verify_protocol.Window_Show,
		     verify_protocol.Wallpaper:
			action = .Drive
		}
		return
	}

	verify_start :: proc(app: ^App) {
		name, err := control.pipe_name(app.app_id, context.temp_allocator)
		if err == .None {
			app.verify.server, err = control.create(name, host.waker_platform(&app.platform))
		}
		if err != .None {
			log.errorf("starting the control channel failed: %v", err)
			notify(
				app,
				.Error,
				"Could not start the control channel; check the log and restart this instance.",
			)
		}
		app.verify.changed = host.clock_now(&app.clock)
	}

	verify_destroy :: proc(app: ^App) {
		v := &app.verify
		control.destroy(v.server)
		verify_end(v)
		delete(v.presents)
		v^ = {}
	}

	verify_window :: proc(app: ^App) -> ^Window {
		if app.verify.target_window != 0 {
			if w := window_find(app, app.verify.target_window); w != nil {
				// A hidden linked window presents no frames, so it cannot answer; the selection waits.
				if w.phase != .Hidden {return w}
			} else {
				app.verify.target_window = 0
				app.verify.mouse_window, app.verify.buttons = 0, {}
			}
		}
		return window_focused_or_primary(app)
	}

	// Counts the swap-chain presents of a window just rendered. A window whose count has not advanced
	// is drawn again, so a gated reply can prove a presented frame once DXGI statistics catch up; this
	// redraw is harness-build cadence only.
	verify_presented :: proc(app: ^App, w: ^Window) {
		surface := host.surface_get(w.surface)
		if surface == nil {return}
		count, err := render.surface_present_count(surface)
		if err != .None {
			log.errorf("reading the present count failed: %v", err)
			return
		}
		v := &app.verify
		for i := len(v.presents) - 1; i >= 0; i -= 1 {
			if window_find(app, v.presents[i].id) == nil {ordered_remove(&v.presents, i)}
		}
		for &p in v.presents {
			if p.id != w.id {continue}
			previous := p.surface == surface ? p.count : 0
			if count == previous {w.dirty = true}
			if verify_window(app) == w {
				v.presented ||= count != previous
				v.frames += u64(count >= previous ? count - previous : count)
			}
			p.surface, p.count = surface, count
			return
		}
		if _, err := append(&v.presents, Verify_Present{w.id, surface, count}); err != nil {
			log.error("recording the presented frame failed: out of memory")
			return
		}
		if verify_window(app) == w {
			v.frames += u64(count)
			v.presented ||= count > 0
		}
		if count == 0 {w.dirty = true}
	}

	verify_deadline :: proc(app: ^App) -> (time.Tick, bool) {
		v := &app.verify
		now := host.clock_now(&app.clock)
		started: time.Tick
		timeout_ms, idle_ms := 0, -1
		switch s in v.request {
		case nil:
			return {}, false
		case Verify_Quitting:
			return time.tick_add(now, QUIT_POLL), true
		case Verify_Gate:
			started, timeout_ms = s.started, verify_timeout(s.message.request)
		case Verify_Wait:
			r := s.message.request.(verify_protocol.Wait)
			started, timeout_ms = s.started, r.timeout_ms
			if r.kind == .Idle {idle_ms = r.idle_ms}
		case Verify_Drive:
			started = s.started
			idle_ms, timeout_ms = verify_drive_limits(s.message.request)
		}
		for w in app.windows {
			if w.dirty && window_drawable(w) {return now, true}
		}
		deadline := time.tick_add(started, time.Duration(timeout_ms) * time.Millisecond)
		if idle_ms >= 0 {
			idle := time.tick_add(v.changed, time.Duration(idle_ms) * time.Millisecond)
			if time.tick_diff(now, idle) > 0 &&
			   time.tick_diff(idle, deadline) > 0 {deadline = idle}
		}
		return deadline, true
	}

	@(require_results)
	verify_snapshot :: proc(
		app: ^App,
		persistent: bool = false,
	) -> (
		term.Snapshot,
		verify_protocol.Error,
	) {
		w := verify_window(app)
		if w == nil {return {}, .Invalid_Argument}
		entry := focused_session(app, w)
		if entry == nil {return {}, .Invalid_Argument}
		if pane := pane_view(w, {.Terminal, entry.id}); pane != nil {
			allocator := persistent ? context.allocator : context.temp_allocator
			snapshot, err := term.snapshot(pane.view.state, allocator)
			if err != .None {
				return {}, err == .Out_Of_Memory ? .Out_Of_Memory : .System
			}
			return snapshot, .None
		}
		return {}, .Invalid_Argument
	}

	verify_value :: proc(entries: []verify_protocol.State_Entry, key: string) -> string {
		for entry in entries {
			if entry.key == key {return entry.value}
		}
		return ""
	}

	// How long a read or drive waits for the window to present a frame before it starts.
	verify_timeout :: proc(request: verify_protocol.Request) -> int {
		if r, run := request.(verify_protocol.Run); run {return r.timeout_ms}
		return GATE_TIMEOUT_MS
	}

	// How long after a drive the content must be quiet, and the longest a drive waits for it and, for a
	// resize, for the grid to follow.
	verify_drive_limits :: proc(request: verify_protocol.Request) -> (idle_ms, timeout_ms: int) {
		if r, run := request.(verify_protocol.Run); run {return r.idle_ms, r.timeout_ms}
		if _, resize := request.(verify_protocol.Resize); resize {return DRIVE_IDLE_MS, RESIZE_TIMEOUT_MS}
		return DRIVE_IDLE_MS, DRIVE_TIMEOUT_MS
	}

	verify_needs_window :: proc(request: verify_protocol.Request) -> bool {
		needs := true
		switch r in request {
		case nil:
		case verify_protocol.Ping,
		     verify_protocol.Help,
		     verify_protocol.State,
		     verify_protocol.Perf,
		     verify_protocol.Window_At,
		     verify_protocol.Pick:
			needs = false
		case verify_protocol.Tray:
			needs = r.action == .Hide
		case verify_protocol.Expect:
			needs = r.kind != .State
		case verify_protocol.Screen,
		     verify_protocol.Cells,
		     verify_protocol.Wait,
		     verify_protocol.Type,
		     verify_protocol.Key,
		     verify_protocol.Run,
		     verify_protocol.Mouse,
		     verify_protocol.Focus,
		     verify_protocol.Resize,
		     verify_protocol.Dpi,
		     verify_protocol.Drop,
		     verify_protocol.Drag,
		     verify_protocol.Command,
		     verify_protocol.Window_Select,
		     verify_protocol.Window_Move,
		     verify_protocol.Window_Show,
		     verify_protocol.Capture,
		     verify_protocol.Pixels,
		     verify_protocol.Diff,
		     verify_protocol.Draws,
		     verify_protocol.Vt,
		     verify_protocol.Wallpaper:
		}
		return needs
	}

	verify_notice_key :: proc(key: u32) -> string {
		if key <= u32(max(Notice_Key)) {
			return strings.to_lower(fmt.tprintf("%v", Notice_Key(key)), context.temp_allocator)
		}
		return fmt.tprintf("%d", key)
	}

	// The state key of `live[index]` and the start of its value that identifies it, kind and text. The
	// report appends the time left and a closing parenthesis; a value that keeps this start is the same
	// notice counting down. A source whose notices stack names its first `notice.<source>` and later
	// ones `notice.<source>.2` and so on, in arrival order.
	verify_notice_entry :: proc(live: []ui.Notice, index: int) -> (key, identity: string) {
		n := live[index]
		ordinal := 1
		for earlier in live[:index] {if earlier.key == n.key {ordinal += 1}}
		kind := strings.to_lower(fmt.tprintf("%v", n.kind), context.temp_allocator)
		identity = fmt.tprintf("%s: %s (", kind, n.text)
		if ordinal == 1 {return state_key("notice.%s", verify_notice_key(n.key)), identity}
		return state_key("notice.%s.%d", verify_notice_key(n.key), ordinal), identity
	}

	// Where every report writes the verification state: key=value entries in the order written. Each
	// feature's report sits beside its state; the first failure is kept and later writes are dropped.
	State_Report :: struct {
		entries: [dynamic]verify_protocol.State_Entry,
		error:   verify_protocol.Error,
	}

	state_text :: proc(r: ^State_Report, key, value: string) {
		if r.error != .None {return}
		if _, err := append(&r.entries, verify_protocol.State_Entry{key, value}); err != nil {
			r.error = .Out_Of_Memory
		}
	}

	// A boolean, integer or enum name as fmt's %v writes it.
	state_value :: proc(r: ^State_Report, key: string, value: any) {
		state_text(r, key, fmt.tprintf("%v", value))
	}

	state_valuef :: proc(r: ^State_Report, key, format: string, args: ..any) {
		state_text(r, key, fmt.tprintf(format, ..args))
	}

	// An enum or other name, in lower case.
	state_word :: proc(r: ^State_Report, key: string, value: any) {
		state_text(r, key, strings.to_lower(fmt.tprintf("%v", value), context.temp_allocator))
	}

	state_rect :: proc(r: ^State_Report, key: string, rect: render.Rect) {
		state_valuef(r, key, "%g,%g,%g,%g", rect.x, rect.y, rect.width, rect.height)
	}

	// A key carrying an index or name, such as rail.row.2.title.
	state_key :: proc(format: string, args: ..any) -> string {
		return fmt.tprintf(format, ..args)
	}

	state_fail :: proc(r: ^State_Report, err: verify_protocol.Error) {
		if r.error == .None {r.error = err}
	}

	// The state every reply reads, one group per owner. Reading it changes nothing.
	@(require_results)
	verify_state :: proc(app: ^App) -> ([]verify_protocol.State_Entry, verify_protocol.Error) {
		r := State_Report {
			entries = make([dynamic]verify_protocol.State_Entry, context.temp_allocator),
		}
		w := verify_window(app)
		verify_app_report(&r, app)
		verify_windows_report(&r, app)
		when platform.HEADLESS {verify_os_report(&r, app)}
		turns_state_report(&r, app)
		palette_state_report(&r, app, w)
		entry: ^Session_Entry
		if w != nil {
			entry = focused_session(app, w)
			verify_window_report(&r, app, w, entry)
			caret_state_report(&r, app, w)
			markdown_state_report(&r, app, w)
			web_state_report(&r, app, w)
			neovim_state_report(&r, app, w)
			changes_state_report(&r, app, w)
			settings_page_state_report(&r, app, w)
			rename_state_report(&r, w)
			tab_menu_state_report(&r, w)
			confirmation_state_report(&r, app, w)
			tab_strip_state_report(&r, app, w)
			rail_state_report(&r, w)
			status_panel_state_report(&r, app, w)
			status_inbox_state_report(&r, app, w)
			divider_state_report(&r, w)
			title_state_report(&r, app, w)
			workspace_picker_state_report(&r, app, w)
			link_state_report(&r, w)
			profile_menu_state_report(&r, w)
			document_menu_state_report(&r, w)
			command_menu_state_report(&r, w)
			find_bar_state_report(&r, app, w)
		} else {
			state_text(&r, WINDOW_ID_KEY, "0")
			state_text(&r, WINDOW_ORIGIN_KEY, "0,0")
			state_text(&r, WINDOW_WORKSPACE_INDEX_KEY, "0")
			state_text(&r, WINDOW_SIZE_KEY, "0x0")
			state_text(&r, WINDOW_DPI_KEY, "0")
			state_text(&r, WINDOW_SCALE_KEY, "0")
			state_text(&r, WINDOW_FOCUSED_KEY, "false")
			if len(app.workspaces) > 0 {
				if tab := selected_tab(app.workspaces[0]); tab != nil {
					content, _ := layout.focused_content(&tab.tree)
					entry = workspace_session_for_content(app, content)
				}
			}
		}
		verify_tabs_report(&r, app, w)
		if w != nil {
			verify_panes_report(&r, app, w)
			floating_state_report(&r, w)
			hidden_panes_state_report(&r, app, w)
			drag_state_report(&r, w)
			place_strips_state_report(&r, app, w)
			file_drag_state_report(&r, w)
		}
		if entry != nil {verify_session_report(&r, app, w, entry)}
		verify_notices_report(&r, app)
		return r.entries[:], r.error
	}

	when platform.HEADLESS {
		// What a headless instance asked of the operating system's services, which it only records:
		// journeys read these keys where they would read the desktop.
		verify_os_report :: proc(r: ^State_Report, app: ^App) {
			p := &app.platform
			state_text(r, "os.clipboard", p.clipboard)
			urls, paths := platform.opened_urls(), platform.opened_paths()
			state_value(r, "os.opened_urls", len(urls))
			for url, i in urls {state_text(r, state_key("os.opened_url.%d", i + 1), url)}
			state_value(r, "os.opened_paths", len(paths))
			for path, i in paths {state_text(r, state_key("os.opened_path.%d", i + 1), path)}
			programs, directories := platform.opened_programs()
			state_value(r, "os.opened_programs", len(programs))
			for program, i in programs {
				state_text(r, state_key("os.opened_program.%d", i + 1), program)
				state_text(r, state_key("os.opened_program.%d.directory", i + 1), directories[i])
			}
			state_value(r, "os.notifications", len(p.record.notifications))
			for n, i in p.record.notifications {
				state_text(r, state_key("os.notification.%d.kind", i + 1), n.balloon ? "balloon" : "toast")
				state_text(r, state_key("os.notification.%d.title", i + 1), n.title)
				state_text(r, state_key("os.notification.%d.text", i + 1), n.text)
				state_value(r, state_key("os.notification.%d.token", i + 1), u32(n.token))
			}
			state_value(r, "os.sounds", platform.notification_sounds())
			state_value(r, "os.flashes", p.record.flashes)
			state_value(r, "os.thumbnail_places", p.record.thumbnail_places)
			state_value(r, "os.tray.shown", p.record.tray_shown)
			state_text(r, "os.tray.tooltip", p.record.tray_tooltip)
			// File dialogs: answers still queued by `pick`, then each dialog opened and how it was answered.
			state_value(r, "os.file_pick.queued", len(p.file_picks))
			state_value(r, "os.file_picks", len(p.record.file_picks))
			for pick, i in p.record.file_picks {
				filter := len(pick.options.filters) > 0 ? pick.options.filters[0] : {}
				state_value(r, state_key("os.file_pick.%d.window", i + 1), pick.window)
				state_text(r, state_key("os.file_pick.%d.filter", i + 1), filter.name)
				state_text(r, state_key("os.file_pick.%d.pattern", i + 1), filter.pattern)
				state_text(r, state_key("os.file_pick.%d.directory", i + 1), pick.options.directory)
				state_value(r, state_key("os.file_pick.%d.folders", i + 1), pick.options.mode == .Folder)
				state_text(r, state_key("os.file_pick.%d.path", i + 1), len(pick.paths) > 0 ? pick.paths[0] : "")
			}
		}
	}

	verify_error :: proc(app: ^App, err: verify_protocol.Error) {
		log.errorf("control request failed: %v", err)
		verify_reply(
			app,
			false,
			fmt.tprintf("error: %v; check arguments with help and retry", err),
		)
	}

	// Records what a drive's reply compares against. On failure the caller frees what was recorded.
	@(require_results)
	verify_before :: proc(
		app: ^App,
		d: ^Verify_Drive,
		entries: []verify_protocol.State_Entry,
	) -> verify_protocol.Error {
		if w := verify_window(app); w != nil && focused_session(app, w) != nil {
			err: verify_protocol.Error
			d.before, err = verify_snapshot(app, true)
			if err != .None {return err}
		}
		owned, allocation_error := make([]verify_protocol.State_Entry, len(entries))
		if allocation_error != nil {return .Out_Of_Memory}
		d.before_state = owned
		for entry, i in entries {
			key, key_error := strings.clone(entry.key)
			if key_error != nil {return .Out_Of_Memory}
			owned[i].key = key
			value, value_error := strings.clone(entry.value)
			if value_error != nil {return .Out_Of_Memory}
			owned[i].value = value
		}
		return .None
	}

	verify_before_destroy :: proc(d: ^Verify_Drive) {
		term.snapshot_destroy(&d.before)
		for entry in d.before_state {
			delete(entry.key)
			delete(entry.value)
		}
		delete(d.before_state)
	}

	@(require_results)
	verify_key_event :: proc(
		app: ^App,
		id: input.Window_Id,
		key: input.Key,
		mods: input.Modifiers,
		pressed: bool,
	) -> verify_protocol.Error {
		if window_find(app, id) == nil {return .Invalid_Argument}
		buffer: [32]u8
		event, err := platform.synthesize_key(id, key, mods, pressed, buffer[:])
		if err != .None {return .System}
		handle_event(app, event)
		return .None
	}

	@(require_results)
	verify_chord :: proc(
		app: ^App,
		id: input.Window_Id,
		chord: input.Shortcut,
	) -> verify_protocol.Error {
		keys := [?]input.Key{.Control_Left, .Shift_Left, .Alt_Left, .Meta_Left}
		flags := [?]input.Modifier{.Control, .Shift, .Alt, .Super}
		mods: input.Modifiers
		err: verify_protocol.Error
		for key, i in keys {
			if flags[i] not_in chord.modifiers {continue}
			mods += {flags[i]}
			if err = verify_key_event(app, id, key, mods, true); err != .None {break}
		}
		if err == .None {err = verify_key_event(app, id, chord.key, mods, true)}
		if window_find(app, id) == nil {return err}
		up_error := verify_key_event(app, id, chord.key, mods, false)
		if err == .None {err = up_error}
		for i := len(keys) - 1; i >= 0; i -= 1 {
			if flags[i] not_in mods {continue}
			mods -= {flags[i]}
			if release_error := verify_key_event(app, id, keys[i], mods, false); err == .None {
				err = release_error
			}
		}
		return err
	}

	@(require_results)
	verify_position :: proc(
		app: ^App,
		w: ^Window,
		p: verify_protocol.Position,
		pixels: bool,
		screen: bool = false,
	) -> (
		[2]i32,
		bool,
	) {
		if screen {
			if p.x < int(min(i32)) ||
			   p.y < int(min(i32)) ||
			   p.x > int(max(i32)) ||
			   p.y > int(max(i32)) {return {}, false}
			x, y, err := platform.window_from_screen(&app.platform, w.id, i32(p.x), i32(p.y))
			return {x, y}, err == .None
		}
		if p.x < 0 || p.y < 0 {return {}, false}
		if pixels {
			if p.x > int(max(i32)) || p.y > int(max(i32)) {return {}, false}
			return {i32(p.x), i32(p.y)}, true
		}
		box, complaint := verify_grid(app, w)
		if complaint != "" || p.x >= int(box.columns) || p.y >= int(box.rows) {return {}, false}
		first, last := verify_cell_corner(w, box, p.x, p.y), verify_cell_corner(w, box, p.x + 1, p.y + 1)
		return {i32(first.x + (last.x - first.x) / 2), i32(first.y + (last.y - first.y) / 2)}, true
	}

	// The focused pane's grid as `w` draws it: the one cell-to-pixel mapping that mouse cells and
	// cell evidence share. The complaint says why there is none.
	@(require_results)
	verify_grid :: proc(app: ^App, w: ^Window) -> (box: Pane_Box, complaint: string) {
		entry := focused_session(app, w)
		if entry == nil {return {}, "the selected window has no focused pane; address the region in pixels"}
		for pane in w.panes {
			if pane.content != {.Terminal, entry.id} {continue}
			return pane_box(w.metrics, pane.rect, pane_insets(app, w, entry)), ""
		}
		return {}, "the focused pane is not visible; select its tab or use --region"
	}

	// The client pixel at the top-left corner of cell (column, row). Edges round rather than the
	// cell size, so adjacent cells meet exactly.
	@(require_results)
	verify_cell_corner :: proc(w: ^Window, box: Pane_Box, column, row: int) -> [2]int {
		return {
			int(math.round(box.origin.x + f32(column) * w.metrics.cell_width)),
			int(math.round(box.origin.y + f32(row) * w.metrics.cell_height)),
		}
	}

	// The wheel delta that scrolls `lines` lines, for synthetic input that names lines, not notches.
	wheel_delta_for_lines :: proc(lines: int) -> f32 {
		return f32(lines) / WHEEL_LINES
	}

	@(require_results)
	verify_mouse :: proc(app: ^App, w: ^Window, m: verify_protocol.Mouse) -> verify_protocol.Error {
		v := &app.verify
		if v.mouse_window != w.id {
			v.mouse_window, v.buttons = w.id, {}
		}
		pos, ok := verify_position(app, w, m.position, m.pixels, m.screen)
		if !ok {return .Invalid_Argument}
		end := pos
		if m.kind == .Drag {
			end, ok = verify_position(app, w, m.end, m.pixels, m.screen)
			if !ok {return .Invalid_Argument}
		}
		now := i64(time.tick_diff({}, host.clock_now(&app.clock)))
		if m.kind == .Wheel {
			handle_event(
				app,
				input.Mouse_Wheel_Event {
					window = w.id,
					x = pos.x,
					y = pos.y,
					delta_y = wheel_delta_for_lines(m.lines),
					modifiers = m.modifiers,
					time_ns = now,
				},
			)
			return .None
		}
		if m.kind == .Move {
			handle_event(
				app,
				input.Mouse_Move_Event{w.id, pos.x, pos.y, v.buttons, m.modifiers, now},
			)
			return .None
		}
		if m.kind != .Up {
			v.buttons += {m.button}
			handle_event(
				app,
				input.Mouse_Button_Event{w.id, m.button, true, pos.x, pos.y, m.modifiers, now},
			)
		}
		if m.kind == .Drag {
			for step in 1 ..= MOUSE_DRAG_STEPS {
				x := pos.x + i32((i64(end.x) - i64(pos.x)) * i64(step) / MOUSE_DRAG_STEPS)
				y := pos.y + i32((i64(end.y) - i64(pos.y)) * i64(step) / MOUSE_DRAG_STEPS)
				handle_event(
					app,
					input.Mouse_Move_Event{w.id, x, y, v.buttons, m.modifiers, now + i64(step)},
				)
			}
		}
		if m.kind != .Down {
			v.buttons -= {m.button}
			handle_event(
				app,
				input.Mouse_Button_Event {
					w.id,
					m.button,
					false,
					end.x,
					end.y,
					m.modifiers,
					now + MOUSE_DRAG_STEPS + 1,
				},
			)
		}
		return .None
	}

	// Only the headless platform has a wallpaper to simulate.
	when platform.HEADLESS {
		// A soft colour blob of the simulated gradient wallpaper: its centre and radius as fractions of
		// the image, its hue in degrees and how strongly it tints what is under it.
		Wallpaper_Blob :: struct {
			x, y, radius, hue, weight: f32,
		}

		// The simulated image `wallpaper gradient` sets: a diagonal hue sweep with three soft colour
		// blobs, so a blurred backdrop shows both hue and placement. Every pixel is opaque, so the
		// straight bytes are also the premultiplied RGBA the renderer uploads.
		verify_wallpaper_pixels :: proc(width, height: int) -> ([]u8, bool) {
			pixels, allocation_error := make([]u8, width * height * 4, context.temp_allocator)
			if allocation_error != nil {return nil, false}
			blobs := [?]Wallpaper_Blob {
				{0.20, 0.24, 0.34, 205, 0.55},
				{0.80, 0.32, 0.38, 330, 0.50},
				{0.58, 0.82, 0.32, 40, 0.45},
			}
			w, h := f32(width), f32(height)
			longest := max(w, h)
			for y in 0 ..< height {
				for x in 0 ..< width {
					px, py := f32(x), f32(y)
					base := colour.hsv_to_rgb((px / w + py / h) * 180, 0.55, 0.85)
					r, g, b := f32(base[0]), f32(base[1]), f32(base[2])
					for blob in blobs {
						dx, dy := px - blob.x * w, py - blob.y * h
						radius := blob.radius * longest
						distance := math.sqrt(dx * dx + dy * dy)
						if distance >= radius * 2 {continue}
						// Soft falloff, cheaper per pixel than a Gaussian.
						falloff := 1 - distance / (radius * 2)
						tint := colour.hsv_to_rgb(blob.hue, 0.70, 0.95)
						alpha := blob.weight * falloff * falloff
						r += (f32(tint[0]) - r) * alpha
						g += (f32(tint[1]) - g) * alpha
						b += (f32(tint[2]) - b) * alpha
					}
					at := (y * width + x) * 4
					pixels[at] = u8(math.round(clamp(r, 0, 255)))
					pixels[at + 1] = u8(math.round(clamp(g, 0, 255)))
					pixels[at + 2] = u8(math.round(clamp(b, 0, 255)))
					pixels[at + 3] = 255
				}
			}
			return pixels, true
		}

		// The headless platform's placement mode for each simulated wallpaper position.
		@(rodata)
		WALLPAPER_POSITIONS := [verify_protocol.Wallpaper_Position]platform.Wallpaper_Position {
			.Fill    = .Fill,
			.Fit     = .Fit,
			.Center  = .Center,
			.Stretch = .Stretch,
			.Span    = .Span,
			.Tile    = .Tile,
		}
	}

	@(require_results)
	verify_drive :: proc(app: ^App, request: verify_protocol.Request) -> verify_protocol.Error {
		if selection, ok := request.(verify_protocol.Window_Select); ok {
			id := input.Window_Id(selection.id)
			if window_find(app, id) == nil {return .Invalid_Argument}
			app.verify.target_window = id
			return .None
		}
		w := verify_window(app)
		if tray, ok := request.(verify_protocol.Tray); ok {
			switch tray.action {
			case .Open:
				handle_event(app, platform.Tray_Event{})
			case .Hide:
				if w != nil {handle_event(app, platform.Close_Request_Event{w.id})}
			case .Quit:
				// verify_accept answers a tray quit, so a drive never carries one.
				unreachable()
			}
			return .None
		}
		// Only the headless backend's dialog answers from a script; a desktop one waits for a person.
		if pick, ok := request.(verify_protocol.Pick); ok {
			when platform.HEADLESS {
				return platform.file_pick_script(&app.platform, pick.path) == .None ? .None : .Out_Of_Memory
			} else {
				_ = pick
				return .Invalid_Argument
			}
		}
		// A desktop instance shows the real desktop wallpaper; only the headless one is simulated.
		if wallpaper, ok := request.(verify_protocol.Wallpaper); ok {
			when platform.HEADLESS {
				if w == nil {return .Invalid_Argument}
				bounds, bounds_error := platform.window_monitor_rect(&app.platform, w.id)
				if bounds_error != .None {return .System}
				simulated := platform.Wallpaper {
					bounds     = bounds,
					position   = WALLPAPER_POSITIONS[wallpaper.position],
					background = wallpaper.background,
				}
				switch wallpaper.kind {
				case .Solid:
				case .Gradient:
					pixels, built := verify_wallpaper_pixels(wallpaper.width, wallpaper.height)
					if !built {return .Out_Of_Memory}
					simulated.pixels = pixels
					simulated.width, simulated.height = i32(wallpaper.width), i32(wallpaper.height)
				}
				platform.set_wallpaper(&app.platform, simulated)
				// A glass frame redraws for the change on its own; an Opaque one rightly ignores it, so
				// request the frame this drive's reply must read.
				mark_all_dirty(app)
			} else {
				_ = wallpaper
				return .Invalid_Argument
			}
			return .None
		}
		if w == nil {return .Invalid_Argument}
		id := w.id
		switch r in request {
		case verify_protocol.Type:
			handle_event(app, input.Text_Event{w.id, r.text})
		case verify_protocol.Key:
			for chord in r.chords {
				if err := verify_chord(app, id, chord); err != .None {return err}
			}
		case verify_protocol.Run:
			handle_event(app, input.Text_Event{w.id, r.line})
			return verify_chord(app, w.id, {.Enter, {}})
		case verify_protocol.Mouse:
			return verify_mouse(app, w, r)
		case verify_protocol.Drop:
			position, ok := verify_position(app, w, r.position, r.pixels, r.screen)
			if !ok {return .Invalid_Argument}
			paths := strings.join(r.paths, "\n", context.temp_allocator)
			handle_event(app, platform.Files_Drop_Event{w.id, position.x, position.y, paths})
		case verify_protocol.Drag:
			phases := [verify_protocol.Drag_Phase]platform.Files_Drag_Phase {
				.Enter = .Enter,
				.Over  = .Over,
				.Leave = .Leave,
			}
			position: [2]i32
			if r.phase != .Leave {
				ok: bool
				if position, ok = verify_position(app, w, r.position, r.pixels, r.screen); !ok {
					return .Invalid_Argument
				}
			}
			handle_event(app, platform.Files_Drag_Event{w.id, phases[r.phase], position.x, position.y})
		case verify_protocol.Window_Move:
			if platform.window_set_position(
				   &app.platform,
				   w.id,
				   i32(r.position.x),
				   i32(r.position.y),
			   ) !=
			   .None {return .System}
		case verify_protocol.Window_Show:
			switch r.action {
			case .Maximize:
				platform.window_maximize(&app.platform, w.id)
			case .Restore:
				if platform.window_maximized(&app.platform, w.id) {
					platform.window_caption_action(&app.platform, w.id, .Maximize)
				}
			case .Close:
				platform.window_caption_action(&app.platform, w.id, .Close)
			}
		case verify_protocol.Focus:
			handle_event(app, platform.Focus_Event{w.id, r.focused})
		case verify_protocol.Dpi:
			handle_event(app, platform.Dpi_Event{w.id, u32(r.value)})
		case verify_protocol.Resize:
			insets := pane_insets(app, w, focused_session(app, w))
			_, width, height, solved := pane_box_for_grid(app, w^, u16(r.columns), u16(r.rows), insets)
			if !solved {return .Invalid_Argument}
			if platform.window_set_client_size(&app.platform, w.id, width, height) != .None {return .System}
			return .None
		case verify_protocol.Command:
			command := commands.find(&app.registry, r.name)
			if command == nil {return .Invalid_Argument}
			if !command_available(app, w, command.id) {return .Invalid_Argument}
			palette_close(app, w)
			// Verification stands in for a person at the keyboard, acting on this window's focus, which
			// reports failures as notices rather than an outcome.
			invocation := commands.invocation(command.id, focus = r.focus)
			invocation.ratio = r.ratio
			if direction, named := r.direction.?; named {
				invocation.direction = direction
				invocation.given += {.Direction}
			}
			_ = command_execute(app, Window_Context{window = w, origin = .Key}, invocation)
		case nil,
		     verify_protocol.Ping,
		     verify_protocol.Screen,
		     verify_protocol.Cells,
		     verify_protocol.State,
		     verify_protocol.Wait,
		     verify_protocol.Expect,
		     verify_protocol.Help,
		     verify_protocol.Capture,
		     verify_protocol.Pixels,
		     verify_protocol.Diff,
		     verify_protocol.Draws,
		     verify_protocol.Perf,
		     verify_protocol.Vt,
		     verify_protocol.Window_At:
			return .Invalid_Argument
		case verify_protocol.Window_Select, verify_protocol.Tray, verify_protocol.Pick,
		     verify_protocol.Wallpaper:
			// Each one returns above, before it needs the window.
			unreachable()
		}
		return .None
	}

	@(require_results)
	verify_rows :: proc(s: ^term.Snapshot, count: int = 3) -> (string, verify_protocol.Error) {
		rows: [3]string
		n := 0
		for row := int(s.rows) - 1; row >= 0 && n < min(count, len(rows)); row -= 1 {
			text, err := term.row_text(s, row, context.temp_allocator)
			if err != .None {return "", .Out_Of_Memory}
			if text == "" {continue}
			rows[n] = fmt.tprintf("%d|%s", row, text)
			n += 1
		}
		for i in 0 ..< n / 2 {rows[i], rows[n - i - 1] = rows[n - i - 1], rows[i]}
		return strings.join(rows[:n], " ", context.temp_allocator), .None
	}

	@(require_results)
	verify_changes :: proc(
		app: ^App,
		d: ^Verify_Drive,
		s: ^term.Snapshot,
		entries: []verify_protocol.State_Entry,
	) -> (
		string,
		verify_protocol.Error,
	) {
		parts := make([dynamic]string, context.temp_allocator)
		ranges := make([dynamic]string, context.temp_allocator)
		changed_rows := 0
		first := -1
		rows := d.before.rows > 0 && s.rows > 0 ? max(int(d.before.rows), int(s.rows)) : 0
		for row in 0 ..= rows {
			changed := false
			if row < rows {
				a, ae := term.row_text(&d.before, row, context.temp_allocator)
				b, be := term.row_text(s, row, context.temp_allocator)
				if ae != .None || be != .None {return "", .Out_Of_Memory}
				changed = a != b
			}
			if changed && first < 0 {first = row}
			if changed {changed_rows += 1}
			if !changed && first >= 0 {
				label :=
					first == row - 1 ? fmt.tprintf("%d", first) : fmt.tprintf("%d-%d", first, row - 1)
				if _, err := append(&ranges, label); err != nil {return "", .Out_Of_Memory}
				first = -1
			}
		}
		if len(ranges) > 0 {
			label := fmt.tprintf(
				"%s %s changed",
				changed_rows == 1 ? "row" : "rows",
				strings.join(ranges[:], ", ", context.temp_allocator),
			)
			if _, err := append(&parts, label); err != nil {return "", .Out_Of_Memory}
		}
		for changed in CHANGED_KEYS {
			a, b := verify_value(d.before_state, changed.key), verify_value(entries, changed.key)
			if a == b {continue}
			change: string
			if changed.became_true != "" {
				change = b == "true" ? changed.became_true : changed.became_false
			} else {
				value := strings.builder_make(context.temp_allocator)
				if err := verify_protocol.format_value(&value, b); err != .None {return "", err}
				change = fmt.tprintf("%s=%s", changed.key, strings.to_string(value))
			}
			if _, err := append(&parts, change); err != nil {return "", .Out_Of_Memory}
		}
		live := ui.notices_live(&app.notices)
		for n, i in live {
			key, identity := verify_notice_entry(live, i)
			// Expiry countdown changes are not a new notice.
			if strings.has_prefix(verify_value(d.before_state, key), identity) {continue}
			value := strings.builder_make(context.temp_allocator)
			if err := verify_protocol.format_value(&value, n.text); err != .None {return "", err}
			label := fmt.tprintf(
				"notice %s %s",
				verify_notice_key(n.key),
				strings.to_string(value),
			)
			if _, err := append(&parts, label); err != nil {return "", .Out_Of_Memory}
		}
		for old in d.before_state {
			if strings.has_prefix(old.key, "notice.") && verify_value(entries, old.key) == "" {
				if _, err := append(&parts, fmt.tprintf("%s removed", old.key)); err != nil {
					return "", .Out_Of_Memory
				}
			}
		}
		if len(parts) == 0 {return "ok; no visible change", .None}
		return fmt.tprintf("ok; %s", strings.join(parts[:], "; ", context.temp_allocator)), .None
	}

	// The state key a ping field reads: the one the app report writes for it.
	verify_ping_key :: proc(field: verify_protocol.Ping_Field) -> string {
		switch field {
		case .Pid:
			return APP_PID_KEY
		case .App:
			return APP_APP_KEY
		case .Build:
			return APP_BUILD_KEY
		case .Data:
			return APP_DATA_KEY
		case .Settings:
			return APP_SETTINGS_KEY
		case .Log:
			return APP_LOG_KEY
		}
		return ""
	}

	verify_read :: proc(app: ^App, request: verify_protocol.Request) {
		entries, state_error := verify_state(app)
		if state_error != .None {verify_error(app, state_error); return}
		out := strings.builder_make(context.temp_allocator)
		err: verify_protocol.Error
		passed := true
		switch r in request {
		case verify_protocol.Ping:
			values: [verify_protocol.Ping_Field]string
			for field in verify_protocol.Ping_Field {
				values[field] = verify_value(entries, verify_ping_key(field))
			}
			err = verify_protocol.format_ping(&out, values)
		case verify_protocol.Help:
			err = verify_protocol.help(&out, r.command)
		case verify_protocol.State:
			err = verify_protocol.format_state(&out, entries)
		case verify_protocol.Screen, verify_protocol.Cells, verify_protocol.Expect:
			s: term.Snapshot
			expect, is_expect := request.(verify_protocol.Expect)
			if !is_expect || expect.kind != .State {
				s, err = verify_snapshot(app)
				if err != .None {verify_error(app, err); return}
			}
			#partial switch r in request {
			case verify_protocol.Screen:
				err = verify_protocol.format_screen(&out, &s, r.rows)
			case verify_protocol.Cells:
				err = verify_protocol.format_cells(&out, &s, r)
			case verify_protocol.Expect:
				passed, err = verify_protocol.evaluate(&out, r, &s, entries)
			}
		case verify_protocol.Capture:
			err = capture_read(app, &out, r)
		case verify_protocol.Pixels:
			err = pixels_read(app, &out, r)
		case verify_protocol.Diff:
			err = pixels_diff(app, &out, r)
		case verify_protocol.Draws:
			err = draws_read(app, &out, r)
		case verify_protocol.Perf:
			err = perf_read(app, &out, r)
		case verify_protocol.Vt:
			err = vt_record(app, &out, r)
		case verify_protocol.Window_At:
			x, y := i32(r.position.x), i32(r.position.y)
			id, _, _, hit_error := platform.window_at_point(&app.platform, x, y)
			if hit_error != .None {err = .System; break}
			fmt.sbprintf(&out, "window=%d", u64(id))
		case nil:
			err = .Invalid_Argument
		case verify_protocol.Wait,
		     verify_protocol.Type,
		     verify_protocol.Key,
		     verify_protocol.Run,
		     verify_protocol.Mouse,
		     verify_protocol.Focus,
		     verify_protocol.Resize,
		     verify_protocol.Dpi,
		     verify_protocol.Tray,
		     verify_protocol.Pick,
		     verify_protocol.Drop,
		     verify_protocol.Drag,
		     verify_protocol.Command,
		     verify_protocol.Window_Select,
		     verify_protocol.Window_Move,
		     verify_protocol.Window_Show,
		     verify_protocol.Wallpaper:
			err = .Invalid_Argument
		}
		if err != .None {
			// Evidence commands explain bad input, files, or devices in their own words.
			text := strings.to_string(out)
			if verify_protocol.reply_explained(text) {
				verify_reply(app, false, text)
				return
			}
			verify_error(app, err)
			return
		}
		verify_reply(app, passed, strings.to_string(out))
	}

	verify_wait :: proc(app: ^App, wait: Verify_Wait, w: ^Window, now: time.Tick, presented: bool) {
		v := &app.verify
		r := wait.message.request.(verify_protocol.Wait)
		elapsed := int(time.tick_diff(wait.started, now) / time.Millisecond)
		timed_out := elapsed >= r.timeout_ms
		idle := time.tick_diff(v.changed, now) >= time.Duration(r.idle_ms) * time.Millisecond
		if !timed_out {
			if r.kind == .Idle && !idle {return}
			if !presented {
				if r.kind == .Idle || v.frames == wait.request_frame {w.dirty = true}
				return
			}
		}
		s, err := verify_snapshot(app)
		if err != .None {verify_error(app, err); return}
		out := strings.builder_make(context.temp_allocator)
		passed := false
		label := "frame"
		switch r.kind {
		case .Idle:
			label, passed = fmt.tprintf("idle %dms", r.idle_ms), idle
		case .Frame:
			passed = v.frames > wait.request_frame
		case .Text, .Gone:
			e := verify_protocol.Expect {
				kind = r.kind == .Text ? .Text : .No_Text,
				text = r.text,
			}
			passed, err = verify_protocol.evaluate(&out, e, &s)
			label = fmt.tprintf("%s %q", r.kind == .Text ? "text" : "gone", r.text)
			if passed && r.kind == .Text {
				text := strings.trim_space(strings.to_string(out))
				label = strings.trim_prefix(text, verify_protocol.PASS_PREFIX)
			}
		}
		if err != .None {verify_error(app, err); return}
		if passed && presented && v.frames > wait.request_frame && !w.dirty {
			text := fmt.tprintf("%swait %s after %dms", verify_protocol.PASS_PREFIX, label, elapsed)
			verify_reply(app, true, text)
			return
		}
		if timed_out {
			rows, rows_error := verify_rows(&s)
			if rows_error != .None {verify_error(app, rows_error); return}
			verify_reply(
				app,
				false,
				fmt.tprintf(
					"%swait %s: timeout after %dms; last rows: %s",
					verify_protocol.FAIL_PREFIX,
					label,
					elapsed,
					rows,
				),
			)
			return
		}
		if passed || v.frames == wait.request_frame {w.dirty = true}
	}

	verify_finish_drive :: proc(app: ^App, d: ^Verify_Drive, w: ^Window, now: time.Tick) {
		v := &app.verify
		elapsed := int(time.tick_diff(d.started, now) / time.Millisecond)
		idle_ms, timeout_ms := verify_drive_limits(d.message.request)
		_, is_run := d.message.request.(verify_protocol.Run)
		// Nothing changed for the idle time and nothing moves, so the reply reads a settled window and
		// building it cannot cost a moving window its frames.
		quiet := time.tick_diff(v.changed, now) >= time.Duration(idle_ms) * time.Millisecond && !motion_active(app)
		// Drawing follows the display, so output that never pauses is always newer than the last frame
		// at some point of a tick; then any frame since the request shows the drive. A quiet window must
		// have drawn its latest state.
		frame := w == nil || v.frames > d.request_frame && (!w.dirty || !quiet)
		if elapsed < timeout_ms && (!quiet || !frame) {
			if w != nil && quiet {w.dirty = true}
			return
		}
		s: term.Snapshot
		err: verify_protocol.Error
		if w != nil && focused_session(app, w) != nil {
			s, err = verify_snapshot(app)
			if err != .None {verify_error(app, err); return}
		}
		if is_run && !quiet {
			rows, rows_error := verify_rows(&s)
			if rows_error != .None {verify_error(app, rows_error); return}
			verify_reply(
				app,
				false,
				fmt.tprintf("error: run timed out after %dms; use screen\n%s", elapsed, rows),
			)
			return
		}
		if !frame {
			verify_reply(
				app,
				false,
				"error: no frame presented before timeout; restore the window and retry",
			)
			return
		}
		entries, state_error := verify_state(app)
		if state_error != .None {verify_error(app, state_error); return}
		if r, resize := d.message.request.(verify_protocol.Resize); resize {
			if verify_value(entries, GRID_SIZE_KEY) != fmt.tprintf("%dx%d", r.columns, r.rows) {
				if elapsed < timeout_ms {return}
				verify_reply(app, false, "error: resize timed out; use state to inspect grid.size")
				return
			}
		}
		text, change_error := verify_changes(app, d, &s, entries)
		if change_error != .None {verify_error(app, change_error); return}
		if is_run {
			rows, rows_error := verify_rows(&s)
			if rows_error != .None {verify_error(app, rows_error); return}
			text = fmt.tprintf("%s\n%s", text, rows)
		}
		verify_reply(app, true, text)
	}

	verify_update_generation :: proc(v: ^Verify, app: ^App, w: ^Window, now: time.Tick) {
		generation: u64
		session_id: u32
		if w != nil {
			if entry := focused_session(app, w); entry != nil {
				generation, session_id = term.generation(entry.session), entry.id
			}
		}
		if generation != v.generation || session_id != v.session_id {
			v.generation, v.changed, v.session_id = generation, now, session_id
		}
	}

	verify_tick :: proc(app: ^App) {
		v := &app.verify
		if v.server == nil {return}
		presented := v.presented
		v.presented = false
		now := host.clock_now(&app.clock)
		if quitting, ok := v.request.(Verify_Quitting); ok {
			if control.delivery_finished(v.server, quitting.id) ||
			   time.tick_diff(quitting.started, now) >= QUIT_DRAIN {
				host.quit_release(&app.run)
			}
			return
		}
		w := verify_window(app)
		verify_update_generation(v, app, w, now)
		if v.request == nil {
			transport := control.poll(v.server)
			if transport == nil {return}
			request, parse_error := verify_protocol.parse(transport.args)
			if parse_error.advice != "" {
				verify_reject(v, transport, parse_error)
				return
			}
			verify_accept(app, {transport, request}, w, now)
		}
		message, active := verify_message(v)
		if !active {return}
		_, driving := v.request.(Verify_Drive)
		if !driving && w == nil && verify_needs_window(message.request) {
			verify_reply(app, false, "error: window hidden; run tray open")
			return
		}
		switch &s in v.request {
		case nil, Verify_Quitting:
		case Verify_Gate:
			if w != nil && (w.dirty || s.needs_frame && v.frames == s.request_frame) {
				timeout := time.Duration(verify_timeout(message.request)) * time.Millisecond
				if time.tick_diff(s.started, now) < timeout {w.dirty = true; return}
				verify_reply(
					app,
					false,
					"error: no frame presented before timeout; restore the window and retry",
				)
				return
			}
			switch s.then {
			case .Read:
				verify_read(app, message.request)
			case .Drive:
				verify_start_drive(app, s, now)
			}
		case Verify_Wait:
			verify_wait(app, s, w, now, presented)
		case Verify_Drive:
			verify_finish_drive(app, &s, w, now)
		}
	}

	// Answers a request whose arguments do not parse, without entering a state.
	verify_reject :: proc(v: ^Verify, transport: ^control.Message, e: verify_protocol.Parse_Error) {
		defer control.message_destroy(transport)
		out := strings.builder_make(context.temp_allocator)
		text: string
		if err := verify_protocol.format_parse_error(&out, e); err == .None {
			text = strings.to_string(out)
		} else {
			text = fmt.tprintf("error: %v; check arguments with help and retry", err)
		}
		if err := control.respond(v.server, transport.id, {ok = false, text = text}); err != .None {
			log.errorf("answering control request failed: %v", err)
		}
	}

	// The procs from here to verify_end are the only writers of Verify.request.

	// The message's request decides its first state; a quit is answered at once.
	verify_accept :: proc(app: ^App, message: Verify_Message, w: ^Window, now: time.Tick) {
		v := &app.verify
		switch verify_action(message.request) {
		case .Read:
			verify_gate(app, message, .Read, w, now)
		case .Drive:
			verify_gate(app, message, .Drive, w, now)
		case .Wait:
			v.request = Verify_Wait{message, now, v.frames}
		case .Quit:
			id := message.transport.id
			verify_message_destroy(message)
			host.quit(&app.run)
			verify_quit(app, id, now)
		}
	}

	verify_gate :: proc(app: ^App, message: Verify_Message, then: Verify_Gated, w: ^Window, now: time.Tick) {
		v := &app.verify
		gate := Verify_Gate{message = message, then = then, started = now, request_frame = v.frames}
		if w != nil {gate.needs_frame = w.dirty || window_generation(app, w) != w.generation}
		v.request = gate
	}

	// Records the state the reply compares against, drives, and waits for the result. A drive that
	// quit the app is answered now, while the quit is held open.
	verify_start_drive :: proc(app: ^App, gate: Verify_Gate, now: time.Tick) {
		v := &app.verify
		entries, state_error := verify_state(app)
		if state_error != .None {verify_error(app, state_error); return}
		drive := Verify_Drive{message = gate.message}
		started := false
		defer if !started {verify_before_destroy(&drive)}
		if err := verify_before(app, &drive, entries); err != .None {verify_error(app, err); return}
		perf.mark_input(&app.perf)
		if err := verify_drive(app, gate.message.request);
		   err != .None {verify_error(app, err); return}
		if app.run != .Running {
			id := gate.message.transport.id
			verify_end(v)
			verify_quit(app, id, now)
			return
		}
		drive.started, drive.request_frame = now, v.frames
		v.changed = now
		v.request = drive
		started = true
	}

	// Answers the request that quit or restarted and holds the app's exit until the answer is delivered. A
	// failed graphics device ends the app regardless, so its answer says so and nothing is held.
	verify_quit :: proc(app: ^App, id: u64, now: time.Tick) {
		v := &app.verify
		restarting := app.run == .Restart
		held := host.quit_hold(&app.run)
		response := control.Response{ok = held, text = restarting ? "ok; restarting" : "ok; quitting"}
		if !held {response.text = "error: the graphics device was lost; AIODev is exiting"}
		if err := control.respond(v.server, id, response); err != .None {
			log.errorf("answering control request failed: %v", err)
		}
		if held {v.request = Verify_Quitting{id, now}}
	}

	verify_reply :: proc(app: ^App, ok: bool, text: string) {
		v := &app.verify
		if m, active := verify_message(v); active {
			if err := control.respond(v.server, m.transport.id, {ok = ok, text = text}); err != .None {
				log.errorf("answering control request failed: %v", err)
			}
		}
		verify_end(v)
	}

	// Ends whatever request is in flight, freeing what its state owns.
	verify_end :: proc(v: ^Verify) {
		switch &s in v.request {
		case nil, Verify_Quitting:
		case Verify_Gate:
			verify_message_destroy(s.message)
		case Verify_Wait:
			verify_message_destroy(s.message)
		case Verify_Drive:
			verify_message_destroy(s.message)
			verify_before_destroy(&s)
		}
		v.request = nil
	}

	verify_message :: proc(v: ^Verify) -> (Verify_Message, bool) {
		switch s in v.request {
		case Verify_Gate:
			return s.message, true
		case Verify_Wait:
			return s.message, true
		case Verify_Drive:
			return s.message, true
		case Verify_Quitting:
		}
		return {}, false
	}

	verify_message_destroy :: proc(message: Verify_Message) {
		request := message.request
		verify_protocol.request_destroy(&request)
		control.message_destroy(message.transport)
	}
} else {
	Verify :: struct {}
}
