package main

import "aio:cli_protocol"
import "aio:events"
import "aio:remote"
import "aio:term"
import "aio:views"
import "core:encoding/json"
import "core:fmt"
import "core:hash"
import "core:log"
import "core:path/filepath"
import "core:strings"
import "core:time"
import "cosmos:host"
import "cosmos:input"
import "cosmos:platform"
import "cosmos:render"

// Built-in loopback web companion integration (WORK-691, D-113).
// Runs zero sockets or timers while remote.enabled is false.

@(private)
REMOTE_SCREEN_INTERVAL :: 100 * time.Millisecond

@(private)
REMOTE_SCROLLBACK_LINES :: 300

// The gap between the arrow presses that move a list's selection to a tapped item, as a held key
// repeats: programs that read their input in chunks see one press per read.
@(private)
REMOTE_KEY_SPACING :: 30 * time.Millisecond

@(private)
Remote_Watch_Digest :: struct {
	pane:   u32,
	digest: u64,
}

@(private)
Remote_Key_Run :: struct {
	pane:      u32,
	key:       input.Key,
	remaining: int,
	next:      time.Tick,
}

Remote_App :: struct {
	remote_server:      ^remote.Server,
	remote_push:        ^remote.Push_Worker,
	remote_token:       string,
	remote_port:        int,
	remote_failed_port: int,
	remote_screen_next: time.Tick,
	remote_digests:     [remote.MAX_WS_CLIENTS]Remote_Watch_Digest,
	remote_keys:        Remote_Key_Run,
}

remote_destroy :: proc(app: ^App) {
	remote_stop(app)
	delete(app.remote_token)
	app.remote_token = ""
}

remote_stop :: proc(app: ^App) {
	if app.remote_server != nil {
		remote.server_destroy(app.remote_server)
		app.remote_server = nil
	}
	if app.remote_push != nil {
		remote.push_worker_destroy(app.remote_push)
		app.remote_push = nil
	}
	app.remote_port = 0
	app.remote_digests = {}
	app.remote_keys = {}
	events.set_interest(&app.events, .Remote, {})
}

@(private, require_results)
remote_ensure_token :: proc(app: ^App) -> bool {
	if app.remote_token != "" {return true}
	tok, ok := remote.token_load_or_create(app.paths.local)
	if !ok {return false}
	app.remote_token = tok
	return true
}

remote_sync :: proc(app: ^App) {
	if !app.settings.remote.enabled {
		app.remote_failed_port = 0
		remote_stop(app)
		return
	}
	port := app.settings.remote.port
	if app.remote_server != nil && app.remote_port == port {return}
	if app.remote_server == nil && app.remote_failed_port == port {return}
	remote_stop(app)
	if !remote_ensure_token(app) {
		log.error("remote: generating pairing token failed")
		app.remote_failed_port = port
		return
	}
	uploads := ""
	if app.paths.local != "" {
		uploads, _ = filepath.join({app.paths.local, remote.UPLOAD_DIR}, context.temp_allocator)
	}
	server, err := remote.server_create(port, app.remote_token, host.waker_platform(&app.platform), uploads)
	if err != .None {
		log.errorf("remote: starting server on 127.0.0.1:%d failed: %v", port, err)
		notify(
			app,
			.Error,
			fmt.tprintf(
				"Could not start Remote access on 127.0.0.1:%d. Choose another port in Settings.",
				port,
			),
		)
		app.remote_failed_port = port
		return
	}
	app.remote_server = server
	app.remote_port = port
	app.remote_failed_port = 0
	if pw, pw_ok := remote.push_worker_create(app.paths.local); pw_ok {
		app.remote_push = pw
	} else {
		log.error("remote: initializing Web Push worker failed")
	}
	events.set_interest(&app.events, .Remote, remote_event_kinds())
	log.infof("remote: listening on http://127.0.0.1:%d", port)
}

// Which kinds the phone hears about. A new kind must be decided here; the ones it omits are details
// only the window sees. A variable, because Odin cannot index a constant with a runtime kind.
@(private)
REMOTE_EVENT_PUSH := [events.Kind]bool {
	.Pane_Created         = true,
	.Pane_Closed          = true,
	.Pane_Exited          = true,
	.Pane_Focused         = false,
	.Pane_Title_Changed   = true,
	.Pane_Cwd_Changed     = true,
	.Pane_Bell            = false,
	.Pane_Status_Changed  = true,
	.Pane_Notification    = false,
	.Pane_Resized         = false,
	.Pane_Process_Changed = true,
	.Tab_Created          = true,
	.Tab_Closed           = true,
	.Tab_Selected         = true,
	.Tab_Renamed          = true,
	.Workspace_Created    = true,
	.Workspace_Deleted    = true,
	.Workspace_Selected   = true,
	.Workspace_Renamed    = true,
	.Window_Created       = false,
	.Window_Closed        = false,
	.Window_Focused       = false,
	.Layout_Changed       = true,
	.Settings_Reloaded    = true,
	.Settings_Changed     = true,
	.Prompt_Closed        = false,
	.App_Quitting         = false,
}

// The interests the event queue takes from the table above.
@(private, require_results)
remote_event_kinds :: proc() -> events.Kinds {
	kinds: events.Kinds
	for kind in events.Kind {
		if REMOTE_EVENT_PUSH[kind] {kinds |= {kind}}
	}
	return kinds
}

remote_copy_tailscale_command :: proc(app: ^App) {
	port := app.settings.remote.port
	cmd := fmt.tprintf("tailscale serve --bg http://127.0.0.1:%d", port)
	if clipboard_copy(app, cmd) {
		notify(app, .Info, fmt.tprintf("Copied: %s", cmd))
	}
}

remote_copy_pairing_token :: proc(app: ^App) {
	if !remote_ensure_token(app) {
		notify(app, .Error, "Could not read or create the Remote access pairing token.")
		return
	}
	if clipboard_copy(app, app.remote_token) {
		notify(app, .Info, "Copied Remote access pairing token to the clipboard.")
	}
}

remote_rotate_pairing_token :: proc(app: ^App) {
	tok, ok := remote.token_generate()
	if !ok {
		notify(app, .Error, "Could not generate a new Remote access pairing token.")
		return
	}
	if app.paths.local != "" && !remote.token_save(app.paths.local, tok) {
		delete(tok)
		notify(app, .Error, "Could not save the new Remote access pairing token.")
		return
	}
	delete(app.remote_token)
	app.remote_token = tok
	if app.remote_server != nil {
		remote.server_set_token(app.remote_server, app.remote_token)
	}
	if clipboard_copy(app, app.remote_token) {
		notify(app, .Info, "Rotated Remote access pairing token and copied it to the clipboard.")
	}
}

remote_deadline :: proc(app: ^App) -> (next: time.Tick, pending: bool) {
	if app.remote_server == nil {return {}, false}
	if app.remote_keys.remaining > 0 {next, pending = app.remote_keys.next, true}
	watched := make([dynamic]u32, 0, remote.MAX_WS_CLIENTS, context.temp_allocator)
	remote.server_watched_panes(app.remote_server, &watched)
	if len(watched) > 0 {next, pending = host.earliest(next, pending, app.remote_screen_next)}
	return
}

remote_tick :: proc(app: ^App) {
	server := app.remote_server
	if server == nil {return}
	for _ in 0 ..< remote.MAX_PENDING_REQUESTS {
		req := remote.server_poll_request(server)
		if req == nil {break}
		status, body := remote_handle_api(app, req)
		remote.server_respond(server, req, status, "application/json", transmute([]u8)body)
	}
	remote_keys_step(app)
	remote_push_watched_screens(app)
}

remote_events :: proc(app: ^App, pending: []events.Event) {
	server := app.remote_server
	if server == nil || len(pending) == 0 {return}
	if remote.server_ws_count(server) == 0 {return}
	relevant := false
	for ev in pending {
		if REMOTE_EVENT_PUSH[ev.kind] {
			relevant = true
			break
		}
	}
	if relevant {
		remote.server_ws_broadcast(server, `{"type":"state_changed"}`)
	}
}

@(private)
remote_push_watched_screens :: proc(app: ^App) {
	server := app.remote_server
	if server == nil {return}
	watched := make([dynamic]u32, 0, remote.MAX_WS_CLIENTS, context.temp_allocator)
	remote.server_watched_panes(server, &watched)
	if len(watched) == 0 {
		app.remote_digests = {}
		app.remote_screen_next = {}
		return
	}
	now := host.clock_now(&app.clock)
	if app.remote_screen_next != {} && time.tick_diff(app.remote_screen_next, now) < 0 {
		return
	}
	app.remote_screen_next = time.tick_add(now, REMOTE_SCREEN_INTERVAL)
	next_digests: [remote.MAX_WS_CLIENTS]Remote_Watch_Digest
	count := 0
	for pane_id in watched {
		if count >= len(next_digests) {break}
		payload, ok := remote_pane_screen_json(app, pane_id, false, "pane_screen")
		if !ok {continue}
		d := hash.fnv64a(transmute([]u8)payload)
		prev: u64
		for old in app.remote_digests {
			if old.pane == pane_id {prev = old.digest; break}
		}
		next_digests[count] = {pane = pane_id, digest = d}
		count += 1
		if d != prev {
			remote.server_ws_broadcast(server, payload, pane_id)
		}
	}
	app.remote_digests = next_digests
}

@(private, require_results)
remote_handle_api :: proc(app: ^App, req: ^remote.Api_Request) -> (int, string) {
	if req.method == "GET" && req.path == "/api/state" {
		return 200, remote_state_json(app)
	}
	if req.method == "POST" && req.path == "/api/tab/new" {
		return remote_api_tab_new(app, req.body)
	}
	if req.method == "GET" && req.path == "/api/push/vapid-key" {
		pub := remote.push_worker_public_key(app.remote_push, context.temp_allocator)
		if pub == "" {return 503, `{"ok":false,"publicKey":""}`}
		return 200, strings.concatenate({`{"ok":true,"publicKey":"`, pub, `"}`}, context.temp_allocator)
	}
	if req.method == "POST" && req.path == "/api/push/subscribe" {
		return remote_api_push_subscribe(app, req.body)
	}
	if req.method == "POST" && req.path == "/api/push/unsubscribe" {
		return remote_api_push_unsubscribe(app, req.body)
	}
	if strings.has_prefix(req.path, "/api/pane/") {
		return remote_api_pane(app, req)
	}
	return 404, `{"ok":false,"error":"unknown endpoint"}`
}

@(private, require_results)
remote_api_pane :: proc(app: ^App, req: ^remote.Api_Request) -> (int, string) {
	tail := req.path[len("/api/pane/"):]
	slash := strings.index_byte(tail, '/')
	id_text := slash < 0 ? tail : tail[:slash]
	sub := slash < 0 ? "" : tail[slash + 1:]
	pane_id, valid := pane_id_parse(id_text)
	if !valid || pane_id == 0 {
		return 400, `{"ok":false,"error":"invalid pane id"}`
	}
	if req.method == "GET" && sub == "" {
		scrollback := remote.http_query_param(req.query, "scrollback") == "1"
		payload, ok := remote_pane_screen_json(app, pane_id, scrollback, "")
		if !ok {return 404, `{"ok":false,"error":"pane not found"}`}
		return 200, payload
	}
	if req.method == "POST" && sub == "send" {
		Send_Body :: struct {
			text:  string `json:"text"`,
			enter: bool   `json:"enter"`,
		}
		parsed: Send_Body
		if json.unmarshal_string(req.body, &parsed, allocator = context.temp_allocator) != nil {
			return 400, `{"ok":false,"error":"invalid json"}`
		}
		entry := session_find(app, pane_id)
		outcome := pane_send(entry, parsed.text, parsed.enter)
		if outcome.status != .Ok {
			return 400, remote_error_json(outcome.message)
		}
		return 200, `{"ok":true}`
	}
	if req.method == "POST" && sub == "keys" {
		Keys_Body :: struct {
			keys: string `json:"keys"`,
		}
		parsed: Keys_Body
		if json.unmarshal_string(req.body, &parsed, allocator = context.temp_allocator) != nil {
			return 400, `{"ok":false,"error":"invalid json"}`
		}
		entry := session_find(app, pane_id)
		outcome := control_pane_send_keys(entry, parsed.keys)
		if outcome.status != .Ok {
			return 400, remote_error_json(outcome.message)
		}
		return 200, `{"ok":true}`
	}
	if req.method == "POST" && sub == "click" {
		return remote_api_click(app, pane_id, req.body)
	}
	if req.method == "POST" && sub == "read" {
		status_mark(app, pane_id, true)
		return 200, `{"ok":true}`
	}
	if req.method == "POST" && sub == "close" {
		target, found := pane_target_session(app, pane_id)
		if !found {return 404, `{"ok":false,"error":"pane not found"}`}
		tab_index := target.pane.tab
		if tab_index < 0 || tab_index >= len(target.workspace.tabs) {
			return 404, `{"ok":false,"error":"tab not found"}`
		}
		pane_close_at(app, target.workspace, tab_index, target.pane.node)
		return 200, `{"ok":true}`
	}
	return 404, `{"ok":false,"error":"unknown pane action"}`
}

// A tap on a terminal row from the phone. A program that reports the mouse gets a left click at the
// cell. Otherwise a list drawn with a pointer moves its selection to the tapped item, or chooses it
// when it is already selected (remote.tap_plan); other taps do nothing.
@(private, require_results)
remote_api_click :: proc(app: ^App, pane_id: u32, body: string) -> (int, string) {
	Click_Body :: struct {
		row: int `json:"row"`,
		col: int `json:"col"`,
	}
	parsed: Click_Body
	if json.unmarshal_string(body, &parsed, allocator = context.temp_allocator) != nil {
		return 400, `{"ok":false,"error":"invalid json"}`
	}
	entry := session_find(app, pane_id)
	if entry == nil {return 404, `{"ok":false,"error":"pane not found"}`}
	if entry.status != .Running {return 400, `{"ok":false,"error":"the pane's program is not running"}`}
	if term.mouse_tracking(entry.session) {
		point, inside := term.cell_center(term.geometry(entry.session), parsed.col, parsed.row)
		if !inside {return 400, `{"ok":false,"error":"outside the screen"}`}
		x, y := f32(point.x), f32(point.y)
		term.send_mouse(entry.session, .Press, input.Mouse_Button.Left, {.Left}, {}, x, y)
		term.send_mouse(entry.session, .Release, input.Mouse_Button.Left, {}, {}, x, y)
		return 200, `{"ok":true,"action":"mouse"}`
	}
	shot, shot_err := term.screen_snapshot(entry.session, context.temp_allocator)
	if shot_err != .None {return 500, `{"ok":false,"error":"could not read the screen"}`}
	defer term.snapshot_destroy(&shot)
	plan := remote.tap_plan(remote_tap_rows(&shot), parsed.row)
	switch plan.action {
	case .None:
		return 200, `{"ok":true,"action":"none"}`
	case .Select:
		if !remote_press(entry, .Enter) {return 400, `{"ok":false,"error":"the pane is not accepting input"}`}
		return 200, `{"ok":true,"action":"select"}`
	case .Move:
		key: input.Key = plan.steps < 0 ? .Arrow_Up : .Arrow_Down
		if !remote_press(entry, key) {return 400, `{"ok":false,"error":"the pane is not accepting input"}`}
		app.remote_keys = {
			pane      = pane_id,
			key       = key,
			remaining = abs(plan.steps) - 1,
			next      = time.tick_add(host.clock_now(&app.clock), REMOTE_KEY_SPACING),
		}
		return 200, `{"ok":true,"action":"move"}`
	}
	return 200, `{"ok":true,"action":"none"}`
}

// The snapshot's rows as remote.tap_plan reads them: each cell's text, the visible cursor's row, and
// the rows whose text is mostly inverse or on a background colour.
@(private, require_results)
remote_tap_rows :: proc(s: ^term.Snapshot) -> []remote.Tap_Row {
	cols := int(s.columns)
	cursor_row := -1
	if position, shown := s.cursor.position.?; shown && s.cursor.visible {cursor_row = position[1]}
	rows := make([]remote.Tap_Row, int(s.rows), context.temp_allocator)
	for &row, y in rows {
		cells := make([]string, cols, context.temp_allocator)
		filled, marked := 0, 0
		for c, x in s.cells[y * cols:(y + 1) * cols] {
			cells[x] = c.text
			if c.text == "" || c.text == " " {continue}
			filled += 1
			if c.style.inverse || c.background != nil {marked += 1}
		}
		row = {cells = cells, cursor = y == cursor_row, highlight = filled >= 2 && marked * 5 >= filled * 3}
	}
	return rows
}

// Presses and releases `key` in the pane, as pane_send presses Enter.
@(private, require_results)
remote_press :: proc(entry: ^Session_Entry, key: input.Key) -> bool {
	buffer: [32]u8
	press, press_error := platform.synthesize_key(0, key, {}, true, buffer[:])
	if press_error != .None || !term.send_key(entry.session, press) {return false}
	// Only win32-input-mode programs see the release; VT encodings send nothing for it.
	release, release_error := platform.synthesize_key(0, key, {}, false, buffer[:])
	if release_error == .None {_ = term.send_key(entry.session, release)}
	return true
}

@(private)
remote_keys_step :: proc(app: ^App) {
	run := &app.remote_keys
	if run.remaining <= 0 {return}
	now := host.clock_now(&app.clock)
	if time.tick_diff(run.next, now) < 0 {return}
	entry := session_find(app, run.pane)
	if entry == nil || entry.status != .Running || !remote_press(entry, run.key) {
		run^ = {}
		return
	}
	run.remaining -= 1
	run.next = time.tick_add(now, REMOTE_KEY_SPACING)
}

@(private, require_results)
remote_api_tab_new :: proc(app: ^App, body: string) -> (int, string) {
	Tab_New_Body :: struct {
		workspace: u32 `json:"workspace"`,
	}
	parsed: Tab_New_Body
	if body != "" {
		_ = json.unmarshal_string(body, &parsed, allocator = context.temp_allocator)
	}
	ws := parsed.workspace != 0 ? workspace_find(app, parsed.workspace) : nil
	if ws == nil {
		if w := window_focused_or_primary(app); w != nil {ws = w.workspace}
	}
	if ws == nil && len(app.workspaces) > 0 {ws = app.workspaces[0]}
	if ws == nil {return 400, `{"ok":false,"error":"no workspace available"}`}
	id, created := tab_create(app, ws)
	if !created {return 500, `{"ok":false,"error":"could not create tab"}`}
	if w := window_for_workspace(app, ws); w != nil {window_relayout(app, w)}
	Tab_New_Reply :: struct {
		ok:   bool `json:"ok"`,
		pane: u32  `json:"pane"`,
	}
	reply, m_err := json.marshal(Tab_New_Reply{ok = true, pane = id}, {}, context.temp_allocator)
	if m_err != nil {return 500, `{"ok":false,"error":"marshal failed"}`}
	return 200, string(reply)
}

@(private)
Remote_Theme_Json :: struct {
	window:        string `json:"window"`,
	chrome:        string `json:"chrome"`,
	pane:          string `json:"pane"`,
	surface:       string `json:"surface"`,
	hover:         string `json:"hover"`,
	pressed:       string `json:"pressed"`,
	border:        string `json:"border"`,
	paneBorder:    string `json:"paneBorder"`,
	paneFocus:     string `json:"paneFocus"`,
	fg:            string `json:"fg"`,
	muted:         string `json:"muted"`,
	faint:         string `json:"faint"`,
	accent:        string `json:"accent"`,
	accentText:    string `json:"accentText"`,
	accentSoft:    string `json:"accentSoft"`,
	tabActive:     string `json:"tabActive"`,
	tabActiveText: string `json:"tabActiveText"`,
	tabIndicator:  string `json:"tabIndicator"`,
	success:       string `json:"success"`,
	warning:       string `json:"warning"`,
	error:         string `json:"error"`,
	info:          string `json:"info"`,
	termBg:        string `json:"termBg"`,
	termFg:        string `json:"termFg"`,
	light:         bool   `json:"light"`,
}

@(private)
Remote_Activity_Item :: struct {
	pane:     u32    `json:"pane"`,
	section:  string `json:"section"`,
	state:    string `json:"state"`,
	name:     string `json:"name"`,
	message:  string `json:"message,omitempty"`,
	location: string `json:"location,omitempty"`,
	age:      string `json:"age,omitempty"`,
	read:     bool   `json:"read"`,
	quiet:    bool   `json:"quiet"`,
}

@(private)
Remote_State_Json :: struct {
	ok:         bool                              `json:"ok"`,
	revision:   u64                               `json:"revision"`,
	workspaces: []cli_protocol.View_Workspace_Report `json:"workspaces"`,
	panes:      []cli_protocol.Pane_Report        `json:"panes"`,
	activity:   []Remote_Activity_Item            `json:"activity"`,
	theme:      Remote_Theme_Json                 `json:"theme"`,
}

@(private, require_results)
remote_state_json :: proc(app: ^App) -> string {
	view_out := control_view(app)
	view := view_out.payload.(Outcome_View)
	state := Remote_State_Json {
		ok         = true,
		revision   = view.revision,
		workspaces = view.workspaces,
		panes      = view.panes,
		activity   = remote_activity_items(app),
		theme      = remote_theme_json(app),
	}
	data, err := json.marshal(state, {}, context.temp_allocator)
	if err != nil {return `{"ok":false,"error":"marshal failed"}`}
	return string(data)
}

@(private, require_results)
remote_activity_items :: proc(app: ^App) -> []Remote_Activity_Item {
	items := make([dynamic]Remote_Activity_Item, context.temp_allocator)
	if !app.settings.status.enabled {return items[:]}
	section_words := [Status_Section]string {
		.Needs_You = "needs_you",
		.Working   = "working",
		.Finished  = "finished",
		.Idle      = "idle",
	}
	state_words := EVENT_STATUS_WORDS
	now := host.clock_wall(&app.clock)
	for ws, ws_order in app.workspaces {
		if !workspace_eligible(app, ws) {continue}
		walk := workspace_status_panes(app, ws)
		for pane, ok := workspace_pane_next(&walk); ok; pane, ok = workspace_pane_next(&walk) {
			entry := pane.status
			if entry == nil || len(entry.statuses) == 0 {continue}
			place := status_pane_of(app, ws, ws_order, pane.tab, entry)
			for record in entry.statuses {
				if !status_shown(app, record) {continue}
				rec := record
				if !place.watched && rec.state == .Working {rec.read = false}
				pres := status_presentation(rec)
				item := Status_Item{session = entry.id, record = rec, pane = place}
				append(&items, Remote_Activity_Item {
					pane     = entry.id,
					section  = section_words[pres.section],
					state    = state_words[rec.state],
					name     = status_record_name(entry, rec),
					message  = rec.message,
					location = place.crumb,
					age      = status_age(rec.since, now),
					read     = rec.read,
					quiet    = status_item_quiet(item),
				})
			}
		}
	}
	return items[:]
}

@(private)
Remote_Span_Json :: struct {
	t:  string `json:"t"`,
	fg: string `json:"fg,omitempty"`,
	bg: string `json:"bg,omitempty"`,
	b:  bool   `json:"b,omitempty"`,
	i:  bool   `json:"i,omitempty"`,
	u:  bool   `json:"u,omitempty"`,
	f:  bool   `json:"f,omitempty"`,
}

@(private)
Remote_Line_Json :: struct {
	spans: []Remote_Span_Json `json:"spans"`,
}

@(private)
Remote_Screen_Json :: struct {
	ok:      bool               `json:"ok"`,
	type:    string             `json:"type,omitempty"`,
	pane:    u32                `json:"pane"`,
	cols:    u16                `json:"cols"`,
	rows:    u16                `json:"rows"`,
	history: string             `json:"history,omitempty"`,
	lines:   []Remote_Line_Json `json:"lines"`,
}

@(private, require_results)
remote_pane_screen_json :: proc(
	app: ^App,
	pane_id: u32,
	include_scrollback: bool,
	event_type: string,
) -> (
	string,
	bool,
) {
	entry := session_find(app, pane_id)
	if entry == nil {return "", false}
	shot, err := term.screen_snapshot(entry.session, context.temp_allocator)
	if err != .None {return "", false}
	defer term.snapshot_destroy(&shot)

	lines := make([dynamic]Remote_Line_Json, 0, int(shot.rows), context.temp_allocator)
	used_rows := 0
	for row in 0 ..< int(shot.rows) {
		spans := remote_snapshot_row_spans(&shot, row)
		append(&lines, Remote_Line_Json{spans = spans})
		if len(spans) > 0 {used_rows = len(lines)}
	}
	trimmed := lines[:used_rows]

	history := ""
	if include_scrollback {
		full, text_err := term.screen_text(
			entry.session,
			{scrollback = true, unwrap = true, max_rows = REMOTE_SCROLLBACK_LINES},
			context.temp_allocator,
		)
		if text_err == .None && full != "" {
			// Keep scrollback history lines above the live viewport.
			visible, vis_err := term.screen_text(entry.session, {unwrap = true}, context.temp_allocator)
			if vis_err == .None && visible != "" && strings.has_suffix(full, visible) {
				prefix := strings.trim_right_space(full[:len(full) - len(visible)])
				history = prefix
			}
		}
	}

	payload := Remote_Screen_Json {
		ok      = true,
		type    = event_type,
		pane    = pane_id,
		cols    = shot.columns,
		rows    = shot.rows,
		history = history,
		lines   = trimmed,
	}
	data, m_err := json.marshal(payload, {}, context.temp_allocator)
	if m_err != nil {return "", false}
	return string(data), true
}

@(private, require_results)
remote_snapshot_row_spans :: proc(s: ^term.Snapshot, row: int) -> []Remote_Span_Json {
	cols := int(s.columns)
	cells := s.cells[row * cols:(row + 1) * cols]
	// Trim trailing unstyled blank cells so rows wrap cleanly on narrow phone screens.
	end := cols
	for end > 0 {
		c := cells[end - 1]
		if c.background != nil || c.style.inverse || (c.text != "" && c.text != " ") {break}
		end -= 1
	}
	if end == 0 {return nil}

	spans := make([dynamic]Remote_Span_Json, 0, 8, context.temp_allocator)
	cur_text := strings.builder_make(context.temp_allocator)
	cur_fg, cur_bg := "", ""
	cur_b, cur_i, cur_u, cur_f := false, false, false, false
	has_cur := false

	flush :: proc(
		spans: ^[dynamic]Remote_Span_Json,
		b: ^strings.Builder,
		fg, bg: string,
		bold, italic, under, faint: bool,
	) {
		if strings.builder_len(b^) == 0 {return}
		append(spans, Remote_Span_Json {
			t  = strings.clone(strings.to_string(b^), context.temp_allocator),
			fg = fg,
			bg = bg,
			b  = bold,
			i  = italic,
			u  = under,
			f  = faint,
		})
		strings.builder_reset(b)
	}

	for x in 0 ..< end {
		c := cells[x]
		if c.width == .Spacer_Tail || c.width == .Spacer_Head {continue}
		fg_col := c.foreground
		bg_col := c.background
		if c.style.inverse {
			orig_fg := fg_col.? or_else s.foreground
			orig_bg := bg_col.? or_else s.background
			fg_col = orig_bg
			bg_col = orig_fg
		}
		fg := ""
		if v, ok := fg_col.?; ok {fg = remote_rgb_hex(v)}
		bg := ""
		if v, ok := bg_col.?; ok {bg = remote_rgb_hex(v)}
		bold := c.style.bold
		italic := c.style.italic
		under := c.style.underline != .None
		faint := c.style.faint
		if has_cur && (fg != cur_fg || bg != cur_bg || bold != cur_b ||
		   italic != cur_i || under != cur_u || faint != cur_f) {
			flush(&spans, &cur_text, cur_fg, cur_bg, cur_b, cur_i, cur_u, cur_f)
		}
		cur_fg, cur_bg, cur_b, cur_i, cur_u, cur_f = fg, bg, bold, italic, under, faint
		has_cur = true
		if c.text == "" {
			strings.write_byte(&cur_text, ' ')
		} else {
			strings.write_string(&cur_text, c.text)
		}
	}
	if has_cur {
		flush(&spans, &cur_text, cur_fg, cur_bg, cur_b, cur_i, cur_u, cur_f)
	}
	return spans[:]
}

@(private, require_results)
remote_theme_json :: proc(app: ^App) -> Remote_Theme_Json {
	// A phone page has no wallpaper behind its chrome, so a glass theme's frost would wash out over
	// nothing. The page takes the theme a plain window would draw instead.
	theme := app.theme
	if theme.glass.on {
		theme = views.theme_without_glass(app.settings.active_theme, app.settings.interface)
	}
	return {
		window        = remote_color_css(theme.window),
		chrome        = remote_color_css(theme.tab_bar),
		pane          = remote_color_css(theme.pane),
		surface       = remote_color_css(theme.surface),
		hover         = remote_color_css(theme.hover),
		pressed       = remote_color_css(theme.pressed),
		border        = remote_color_css(theme.border),
		paneBorder    = remote_color_css(theme.pane_border),
		paneFocus     = remote_color_css(theme.pane_focus),
		fg            = remote_color_css(theme.text),
		muted         = remote_color_css(theme.muted),
		faint         = remote_color_css(theme.faint),
		accent        = remote_color_css(theme.accent),
		accentText    = remote_color_css(theme.accent_text),
		accentSoft    = remote_color_css(theme.selection),
		tabActive     = remote_color_css(theme.tab_active),
		tabActiveText = remote_color_css(theme.tab_active_text),
		tabIndicator  = remote_color_css(theme.tab_indicator),
		success       = remote_color_css(theme.success),
		warning       = remote_color_css(theme.warning),
		error         = remote_color_css(theme.error),
		info          = remote_color_css(theme.info),
		termBg        = remote_rgb_hex(app.settings.colors.background),
		termFg        = remote_rgb_hex(app.settings.colors.foreground),
		light         = app.settings.colors.light,
	}
}

@(private, require_results)
remote_color_css :: proc(c: render.Color) -> string {
	r := u8(clamp(c.r * 255 + 0.5, 0, 255))
	g := u8(clamp(c.g * 255 + 0.5, 0, 255))
	b := u8(clamp(c.b * 255 + 0.5, 0, 255))
	if c.a >= 0.996 {
		return fmt.tprintf("#%02x%02x%02x", r, g, b)
	}
	a := clamp(c.a, 0, 1)
	return fmt.tprintf("rgba(%d, %d, %d, %.3f)", r, g, b, a)
}

@(private, require_results)
remote_rgb_hex :: proc(c: [3]u8) -> string {
	return fmt.tprintf("#%02x%02x%02x", c[0], c[1], c[2])
}

@(private, require_results)
remote_error_json :: proc(msg: string) -> string {
	Err_Body :: struct {
		ok:    bool   `json:"ok"`,
		error: string `json:"error"`,
	}
	data, err := json.marshal(Err_Body{ok = false, error = msg}, {}, context.temp_allocator)
	if err != nil {return `{"ok":false,"error":"request failed"}`}
	return string(data)
}

@(private, require_results)
remote_api_push_subscribe :: proc(app: ^App, body: string) -> (int, string) {
	if app.remote_push == nil {return 503, `{"ok":false,"error":"push unavailable"}`}
	Keys :: struct {
		p256dh: string `json:"p256dh"`,
		auth:   string `json:"auth"`,
	}
	Sub_Body :: struct {
		endpoint: string `json:"endpoint"`,
		keys:     Keys   `json:"keys"`,
	}
	parsed: Sub_Body
	if json.unmarshal_string(body, &parsed, allocator = context.temp_allocator) != nil {
		return 400, `{"ok":false,"error":"invalid subscription json"}`
	}
	sub := remote.Push_Subscription {
		endpoint = parsed.endpoint,
		p256dh   = parsed.keys.p256dh,
		auth     = parsed.keys.auth,
	}
	if !remote.push_worker_subscribe(app.remote_push, sub) {
		return 400, `{"ok":false,"error":"invalid push subscription"}`
	}
	return 200, `{"ok":true}`
}

@(private, require_results)
remote_api_push_unsubscribe :: proc(app: ^App, body: string) -> (int, string) {
	if app.remote_push == nil {return 200, `{"ok":true}`}
	Unsub_Body :: struct {
		endpoint: string `json:"endpoint"`,
	}
	parsed: Unsub_Body
	if json.unmarshal_string(body, &parsed, allocator = context.temp_allocator) == nil {
		remote.push_worker_unsubscribe(app.remote_push, parsed.endpoint)
	}
	return 200, `{"ok":true}`
}

// Sends a Web Push notification to paired phones when an agent blocks, finishes or errors.
remote_push_status :: proc(app: ^App, entry: ^Session_Entry, record: term.Program_Status) {
	if app.remote_push == nil {return}
	if record.state != .Blocked && record.state != .Done && record.state != .Error {return}
	if !app.settings.remote.push_when_focused {
		for w in app.windows {
			if w.focused {return}
		}
	}
	p := status_presentation(record)
	buffer: [8]u8
	headline := status_headline(p.mark, buffer[:])
	title := fmt.tprintf("%s: %s", status_record_name(entry, record), headline)
	body := session_location(app, entry)
	if record.message != "" {body = fmt.tprintf("%s · %s", record.message, body)}
	Push_Payload :: struct {
		title: string `json:"title"`,
		body:  string `json:"body"`,
		pane:  u32    `json:"pane"`,
		tag:   string `json:"tag"`,
	}
	payload := Push_Payload {
		title = title,
		body  = body,
		pane  = entry.id,
		tag   = fmt.tprintf("pane-%d", entry.id),
	}
	data, err := json.marshal(payload, {}, context.temp_allocator)
	if err != nil {return}
	remote.push_worker_send(app.remote_push, string(data), record.state != .Done)
}
