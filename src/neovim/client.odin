// A Neovim UI client: spawns `nvim --embed`, speaks msgpack-RPC over its stdin and stdout, and keeps
// a double-buffered picture of every grid (`ext_multigrid`) built from `redraw` events. The caller
// serializes all calls.
package neovim

import "aio:spawn"
import "base:runtime"
import "core:log"
import "cosmos:host"

Error :: enum u8 {
	None,
	Not_Found,
	Start_Failed,
	Closed,
	Out_Of_Memory,
	Protocol,
}

Color :: u32

Attribute :: enum u8 {
	Bold,
	Italic,
	Reverse,
	Strikethrough,
	Underline,
	Undercurl,
	Underdouble,
	Underdotted,
	Underdashed,
}

Highlight :: struct {
	foreground, background, special: Maybe(Color),
	attributes: bit_set[Attribute; u16],
	blend: u8,
}

// glyph: a single Unicode codepoint when below GLYPH_CLUSTER; GLYPH_CLUSTER | i names cluster i
// (several codepoints, read with `cluster`); 0 is the right half of a double-width character
// (Neovim sends "" there).
GLYPH_CLUSTER :: u32(1) << 31

Cell :: struct {
	glyph: u32,
	highlight: u32,
}

Cursor_Shape :: enum u8 {
	Block,
	Horizontal,
	Vertical,
}

Mode :: struct {
	shape: Cursor_Shape,
	percentage: u8,
	blink_wait, blink_on, blink_off: u32,
	highlight: u32,
}

Grid_Kind :: enum u8 {
	Base,
	Window,
	Float,
	Message,
}

// One shown grid as of the last flush. Cells are borrowed until the next publish.
Grid_View :: struct {
	id: int,
	kind: Grid_Kind,
	// Neovim's window handle; 0 for Base and Message.
	window: i64,
	// The top-left corner on the screen, in grid 1 cells.
	row, column: int,
	// The drawn size; for Message only the rows from its row to the screen's bottom.
	columns, rows: int,
	// rows * columns, row-major.
	cells: []Cell,
	// Float and Message; 0 otherwise.
	zindex, compindex: int,
	// Float: win_float_pos mouse_enabled; true for every other kind.
	focusable: bool,
	// Rows or columns outside the viewport: top, bottom, left, right (win_viewport_margins).
	margins: [4]int,
	// The running total of win_viewport scroll_delta for this grid since it was created.
	scrolled: i64,
	// The buffer lines a window shows, from win_viewport: the first, zero-based, one past the last (past the
	// buffer's end when the window shows it), and the buffer's line count. Zero until Neovim reports them.
	topline, botline, line_count: int,
	// Changes whenever the grid is reset in a way a drawer must not animate across: grid_resize, a move
	// by win_pos, win_float_pos or msg_set_pos, a margins change, grid_clear, being shown again after
	// win_hide.
	layout: u64,
}

// A consistent picture of the screen as of the last `flush`.
Screen :: struct {
	// Grid 1, the UI's size.
	columns, rows: int,
	// The shown grids in draw order: Base, then Window grids by grid id, then Float and Message grids
	// by (zindex, compindex). Hidden grids, grids never positioned and external windows are left out.
	grids: []Grid_View,
	// The id of the grid grid_cursor_goto named, and the cursor in that grid's cells.
	cursor_grid: int,
	cursor_row, cursor_column: int,
	// The cursor on the screen (its grid's origin plus row and column); -1, -1 while its grid is not
	// shown.
	cursor_screen_row, cursor_screen_column: int,
	mode: Mode,
	mode_normal: bool,
	cursor_style_enabled: bool,
	busy: bool,
	default_foreground, default_background, default_special: Color,
	highlights: []Highlight,
	generation: u64,
}

Start :: struct {
	argv: []string,
	cwd: string,
	env: []string,
	columns, rows: int,
	// Whether rich Markdown rendering starts enabled for markdown buffers in this Neovim.
	rich_markdown: bool,
}

Poll :: struct {
	flushed: bool,
	title_changed: bool,
	directory_changed: bool,
	buffer_changed: bool,
	bell: bool,
	exited: bool,
	// Neovim stays after quit_confirm: the user cancelled its question, or the quit failed.
	quit_cancelled: bool,
	// Neovim sent program status reports, which Client.status holds.
	status: bool,
	// Attached Markdown buffers or per-window state changed (WORK-685).
	markdown_changed: bool,
	// A rich-Markdown window requested a visual-row gj/gk step.
	markdown_move: bool,
	// A rich-Markdown window ran zt, zz or zb (Markdown_State.aligns).
	markdown_align: bool,
	// Focus mode's Neovim asked AIODev to open the D-100 note editor (`aiodev_diff_annotate`).
	diff_annotate: bool,
}

Mouse_Button :: enum u8 {
	Left,
	Right,
	Middle,
	Wheel,
}

Mouse_Action :: enum u8 {
	Press,
	Drag,
	Release,
	Up,
	Down,
	Left,
	Right,
}

Modifier :: enum u8 {
	Shift,
	Ctrl,
	Alt,
	Super,
}

@(private)
REQUEST_SLOTS :: 8

// A message may not outgrow this while waiting for its last bytes.
@(private)
MAX_MESSAGE :: 1 << 26

// Neovim sends set_title only while 'title' is on, so the current buffer name is reported by an
// autocmd on this channel instead; special buffers (help, terminals, pickers) are not files, and keep
// the name before them. The count of changed buffers `:qa` would refuse to drop (Neovim's bt_dontwrite
// leaves nofile, terminal and prompt buffers out) is reported the same way, after the change settles.
// Each Progress message (Neovim 0.12's nvim_echo with kind 'progress', from vim.pack, :checkhealth or
// plugins) becomes an OSC 7501 program status report (WORK-548): running is working with its percent,
// success done, failed error, and cancel clears it. Neovim's own messages (source 'nvim': each file read
// and write) are left out, or every :w would leave a finished report. Older Neovim has no Progress event,
// so the autocmd is made under pcall. Neovim's working directory is reported as getcwd() whenever
// DirChanged fires, which :cd, :lcd, :tcd, 'autochdir' and a move to a window or tab page with another
// directory all do; the chdir UI event names a relative :cd as typed, so it is not used (WORK-651).
// nvim_get_api_info is not callable from Lua, so the channel is found by the client name
// nvim_set_client_info registered just before.
@(private)
ATTACH_LUA :: `local channel
for _, chan in ipairs(vim.api.nvim_list_chans()) do
	if chan.client and chan.client.name == 'aiodev' then channel = chan.id end
end
if not channel then return end
local function report()
	if vim.bo.buftype ~= '' then return end
	vim.rpcnotify(channel, 'aiodev_buffer', vim.api.nvim_buf_get_name(0))
end
local function unsaved()
	local count = 0
	for _, buffer in ipairs(vim.api.nvim_list_bufs()) do
		local kind = vim.bo[buffer].buftype
		if vim.bo[buffer].modified and (kind == '' or kind == 'acwrite') then count = count + 1 end
	end
	vim.rpcnotify(channel, 'aiodev_unsaved', count)
end
local group = vim.api.nvim_create_augroup('aiodev_buffer', {clear = true})
vim.api.nvim_create_autocmd({'BufEnter', 'BufFilePost', 'BufWritePost'}, {group = group, callback = report})
local function later() vim.schedule(unsaved) end
vim.api.nvim_create_autocmd({'BufModifiedSet', 'BufWritePost', 'BufReadPost', 'BufDelete', 'BufWipeout'}, {
	group = group,
	callback = later,
})
vim.api.nvim_create_autocmd('OptionSet', {group = group, pattern = 'modified', callback = later})
report()
local function directory() vim.rpcnotify(channel, 'aiodev_directory', vim.fn.getcwd()) end
vim.api.nvim_create_autocmd('DirChanged', {group = group, callback = directory})
directory()
local states = {running = 'working', success = 'done', failed = 'error', cancel = 'clear'}
-- A field of base64 text, or nil for none; the message's text comes as its chunks' strings.
local function text(field, value, limit)
	if type(value) == 'table' then
		local parts = {}
		for _, part in ipairs(value) do if type(part) == 'string' then parts[#parts + 1] = part end end
		value = table.concat(parts)
	end
	if type(value) ~= 'string' then return end
	value = value:gsub('%c', ' ')
	if #value > limit then value = value:sub(1, limit):gsub('[\192-\255][\128-\191]*$', '') end
	if value ~= '' then return field .. '=' .. vim.base64.encode(value) end
end
pcall(vim.api.nvim_create_autocmd, 'Progress', {group = group, callback = function(event)
	local data = event.data
	if type(data) ~= 'table' or data.id == nil or not states[data.status] or data.source == 'nvim' then return end
	local fields = {'state=' .. states[data.status], 'id=nvim-' .. tostring(data.id):gsub('[^%w_%.%+%-]', ''):sub(1, 27)}
	if data.status ~= 'cancel' then
		fields[#fields + 1] = 'app=nvim'
		if data.status == 'running' and type(data.percent) == 'number' then
			fields[#fields + 1] = 'progress=' .. math.max(0, math.min(100, math.floor(data.percent)))
		end
		fields[#fields + 1] = text('title', data.title, 192)
		fields[#fields + 1] = text('msg', data.text, 2048)
	end
	vim.rpcnotify(channel, 'aiodev_status', '\27]7501;' .. table.concat(fields, ':') .. '\27\\')
end})`

@(private)
Request :: struct {
	id: u32,
	// Always a literal: the table never owns it.
	method: string,
}

Client :: struct {
	screen: Screen,
	title: string,
	directory: string,
	// The full name of the current buffer, "" when unnamed; owned.
	buffer: string,
	mouse: bool,
	// Neovim's 'nomousehide': the pointer stays visible while typing.
	pointer_kept: bool,
	exit_code: int,
	// Changed buffers Neovim would ask about before quitting, as its autocmd last reported.
	unsaved: int,
	// The id of the `:confirm qa` request still waiting on Neovim's answer, 0 for none.
	quit_request: u32,
	allocator: runtime.Allocator,
	// The first Neovim, kept until destroy: its job holds every server a `:restart` starts after it.
	process: ^spawn.Process,
	// After a `:restart`, the connection to the server that replaced the first Neovim (WORK-687).
	pipe: ^Pipe,
	wake: host.Waker,
	// What Neovim's restart event named: the new server's address, "" when none is pending, and the
	// channel settings to restore there as raw msgpack (Neovim 0.13 sends them; 0.12 does not); owned.
	restart_address: string,
	restart_config: []u8,
	// What a reattach tells the new server: whether rich Markdown is on, and the focus last sent.
	rich_markdown: bool,
	focused: Maybe(bool),
	// The size most recently requested from Neovim, so an unchanged resize sends nothing.
	columns, rows: int,
	// The encoded bytes of the most recent outgoing message; tests decode it.
	sent: Msgpack_Writer,
	pending: [dynamic]u8,
	next_id: u32,
	requests: [REQUEST_SLOTS]Request,
	clusters: [dynamic]string,
	cluster_index: map[string]u32,
	back: Back,
	// The cells of every published grid, back to back; the views in screen.grids slice it.
	pool: []Cell,
	views: []Grid_View,
	// OSC 7501 reports Neovim sent since the caller last cleared this, back to back (WORK-548).
	status: [dynamic]u8,
	// Rich Markdown buffer mirrors and per-window state (WORK-685).
	markdown: Markdown_State,
	// What the Neovim of an Agent changes pane's Focus mode last reported about its diff (WORK-550).
	diff: Diff_State,
	// Redraw handlers set these; receive resets them and returns them.
	events: Poll,
	fault: Error,
}

// Zero values are valid, so a Client may be fed by receive without start. The first call fixes
// the allocator and the default colours.
@(private)
prepare :: proc(c: ^Client) {
	if c.allocator.procedure != nil {return}
	c.allocator = context.allocator
	c.back.default_foreground, c.screen.default_foreground = 0xFFFFFF, 0xFFFFFF
	c.back.default_special, c.screen.default_special = 0xFF0000, 0xFF0000
}

@(require_results)
start :: proc(c: ^Client, options: Start, wake: host.Waker, allocator := context.allocator) -> Error {
	c^ = {}
	context.allocator = allocator
	prepare(c)
	c.columns, c.rows = max(options.columns, 1), max(options.rows, 1)
	c.wake, c.rich_markdown = wake, options.rich_markdown
	process, error := spawn.start(options.argv, {
		cwd = options.cwd,
		env = options.env,
		keep_stdin = true,
		keep_crlf = true,
		discard_stderr = true,
	}, wake, allocator)
	if error != .None {
		#partial switch error {
		case .Not_Found: return .Not_Found
		case .Out_Of_Memory: return .Out_Of_Memory
		case: return .Start_Failed
		}
	}
	c.process = process
	if failure := attach(c, nil); failure != .None {
		destroy(c)
		return failure
	}
	return .None
}

// Registers as the aiodev client and attaches the UI at the current size, restoring the channel
// settings `config` holds first, if any.
@(private, require_results)
attach :: proc(c: ^Client, config: []u8) -> Error {
	failure := Error.None
	if len(config) > 0 {
		failure = request_begin(c, "nvim_chan_set", 2)
		if failure == .None {
			msgpack_write_int(&c.sent, 0)
			msgpack_write_raw(&c.sent, config)
			failure = transmit(c)
		}
	}
	if failure == .None {
		failure = request_begin(c, "nvim_set_client_info", 5)
	}
	if failure == .None {
		msgpack_write_str(&c.sent, "aiodev")
		msgpack_write_map(&c.sent, 0)
		msgpack_write_str(&c.sent, "ui")
		msgpack_write_map(&c.sent, 0)
		msgpack_write_map(&c.sent, 0)
		failure = transmit(c)
	}
	if failure == .None {
		failure = request_begin(c, "nvim_ui_attach", 3)
	}
	if failure == .None {
		msgpack_write_int(&c.sent, i64(c.columns))
		msgpack_write_int(&c.sent, i64(c.rows))
		msgpack_write_map(&c.sent, 3)
		msgpack_write_str(&c.sent, "rgb")
		msgpack_write_bool(&c.sent, true)
		msgpack_write_str(&c.sent, "ext_linegrid")
		msgpack_write_bool(&c.sent, true)
		msgpack_write_str(&c.sent, "ext_multigrid")
		msgpack_write_bool(&c.sent, true)
		failure = transmit(c)
	}
	if failure == .None {
		notification_begin(c, "nvim_exec_lua", 2)
		msgpack_write_str(&c.sent, ATTACH_LUA)
		msgpack_write_array(&c.sent, 0)
		failure = transmit(c)
	}
	if failure == .None {
		notification_begin(c, "nvim_exec_lua", 2)
		msgpack_write_str(&c.sent, MARKDOWN_LUA)
		msgpack_write_array(&c.sent, 1)
		msgpack_write_bool(&c.sent, c.rich_markdown)
		failure = transmit(c)
	}
	if focused, known := c.focused.?; known && failure == .None {
		failure = set_focus(c, focused)
	}
	return failure
}

// Neovim's `:restart` and `:restart!` (WORK-687): the old server sent the restart event and has now
// closed its channel, so the UI attaches to the server it started. Grids, highlights, modes and
// Markdown mirrors belong to the old server and are dropped; the last picture stays on screen until
// the new server's first flush replaces it. False when the new server cannot be reached.
@(private, require_results)
reattach :: proc(c: ^Client) -> bool {
	address, config := c.restart_address, c.restart_config
	c.restart_address, c.restart_config = "", nil
	defer delete(address, c.allocator)
	defer delete(config, c.allocator)
	pipe, error := pipe_connect(address, c.wake, c.allocator)
	if error != .None {
		log.errorf("neovim: attaching to %s after :restart failed: %v", address, error)
		return false
	}
	pipe_destroy(c.pipe)
	c.pipe = pipe
	clear(&c.pending)
	c.requests, c.quit_request, c.unsaved = {}, 0, 0
	back_reset(c)
	markdown_state_destroy(c)
	if failure := attach(c, config); failure != .None {
		log.errorf("neovim: attaching to %s after :restart failed: %v", address, failure)
		return false
	}
	return true
}

// Accepts a zero or partially started Client; the process is killed, with every server it started.
destroy :: proc(c: ^Client) {
	spawn.destroy(c.process)
	pipe_destroy(c.pipe)
	delete(c.restart_address, c.allocator)
	delete(c.restart_config, c.allocator)
	delete(c.sent.bytes)
	delete(c.pending)
	delete(c.title, c.allocator)
	delete(c.directory, c.allocator)
	delete(c.buffer, c.allocator)
	delete(c.status)
	markdown_state_destroy(c)
	delete(c.diff.after, c.allocator)
	delete(c.diff.format, c.allocator)
	delete(c.diff.annotate.path, c.allocator)
	delete(c.diff.annotate.quote, c.allocator)
	delete(c.diff.annotate.raw, c.allocator)
	delete(c.pool, c.allocator)
	delete(c.views, c.allocator)
	delete(c.screen.highlights, c.allocator)
	for text in c.clusters {delete(text, c.allocator)}
	delete(c.clusters)
	delete(c.cluster_index)
	back_destroy(c)
	c^ = {}
}

// exited comes once Neovim's channel has closed with no `:restart` to follow, or the server a
// `:restart` started cannot be reached.
@(require_results)
poll :: proc(c: ^Client) -> Poll {
	if c.process == nil {return {}}
	context.allocator = c.allocator
	events: Poll
	closed: bool
	code: int
	if c.pipe == nil {
		output := spawn.poll(c.process)
		if len(output.stdout) > 0 {events, _ = receive(c, output.stdout)}
		// The server a :restart starts may inherit the first Neovim's stdout and hold it open.
		closed = output.exited || (c.restart_address != "" && !spawn.running(c.process))
		code = output.code
	} else {
		output := pipe_poll(c.pipe)
		if len(output.bytes) > 0 {events, _ = receive(c, output.bytes)}
		closed, code = output.closed, output.code
	}
	if !closed {return events}
	if c.restart_address != "" && reattach(c) {
		events.markdown_changed = true
		return events
	}
	events.exited = true
	c.exit_code = code
	return events
}

// Appends bytes and handles every message they complete. A message cut off at the end of bytes
// waits for the next call. An error from the stream itself (Protocol) discards what was pending;
// a failure to answer Neovim because there is no process is not an error here.
@(require_results)
receive :: proc(c: ^Client, bytes: []u8) -> (events: Poll, error: Error) {
	prepare(c)
	context.allocator = c.allocator
	c.events, c.fault = {}, .None
	if _, append_error := append(&c.pending, ..bytes); append_error != nil {
		log.errorf("neovim: buffering %d bytes failed: %v", len(bytes), append_error)
		return {}, .Out_Of_Memory
	}
	reader := Msgpack_Reader{data = c.pending[:]}
	for c.fault == .None {
		begin := reader.offset
		skipped := msgpack_skip(&reader)
		if skipped == .Short {break}
		if skipped == .Malformed {
			log.errorf("neovim: malformed msgpack at stream offset %d, dropping %d bytes", begin, len(c.pending))
			clear(&c.pending)
			return c.events, .Protocol
		}
		message_handle(c, c.pending[begin:reader.offset])
	}
	consumed := reader.offset
	remaining := len(c.pending) - consumed
	if c.fault == .None && remaining > MAX_MESSAGE {
		log.errorf("neovim: a message over %d bytes is still incomplete", MAX_MESSAGE)
		clear(&c.pending)
		return c.events, .Protocol
	}
	remove_range(&c.pending, 0, consumed)
	return c.events, c.fault
}

cluster :: proc(c: ^Client, glyph: u32) -> string {
	if glyph & GLYPH_CLUSTER == 0 {return ""}
	index := int(glyph & ~GLYPH_CLUSTER)
	if index >= len(c.clusters) {return ""}
	return c.clusters[index]
}

// The topmost shown cell at a screen position in draw order: what the screen shows, ignoring any
// animation a drawer adds. ok is false outside the screen.
screen_cell :: proc(s: ^Screen, row, column: int) -> (cell: Cell, ok: bool) {
	if row < 0 || row >= s.rows || column < 0 || column >= s.columns {return {}, false}
	#reverse for &grid in s.grids {
		grid_row, grid_column := row - grid.row, column - grid.column
		if grid_row < 0 || grid_row >= grid.rows || grid_column < 0 || grid_column >= grid.columns {continue}
		return grid.cells[grid_row * grid.columns + grid_column], true
	}
	return BLANK, true
}

@(private)
message_handle :: proc(c: ^Client, data: []u8) {
	r := Msgpack_Reader{data = data}
	header, header_error := msgpack_read(&r)
	if header_error != .None || header.kind != .Array || header.count < 3 {
		log.warn("neovim: ignoring a message that is not an RPC array")
		return
	}
	kind, kind_error := msgpack_read(&r)
	if kind_error != .None || kind.kind != .Integer {
		log.warn("neovim: ignoring an RPC message without a type")
		return
	}
	switch kind.integer {
	case 0: request_handle(c, &r, header.count)
	case 1: response_handle(c, &r, header.count)
	case 2: notification_handle(c, &r)
	case: log.warnf("neovim: ignoring an RPC message of type %d", kind.integer)
	}
}

// Neovim blocks until a request is answered, and AIODev serves none.
@(private)
request_handle :: proc(c: ^Client, r: ^Msgpack_Reader, count: int) {
	if count != 4 {return}
	id, id_error := msgpack_read(r)
	method, method_error := msgpack_read(r)
	if id_error != .None || id.kind != .Integer || method_error != .None {return}
	suffix :: " is not supported by AIODev"
	name := method.kind == .String ? method.bytes : transmute([]u8)string("request")
	w := &c.sent
	clear(&w.bytes)
	w.failed = false
	msgpack_write_array(w, 4)
	msgpack_write_uint(w, 1)
	msgpack_write_int(w, id.integer)
	msgpack_write_str_header(w, len(name) + len(suffix))
	msgpack_write_raw(w, name)
	msgpack_write_raw(w, transmute([]u8)string(suffix))
	msgpack_write_nil(w)
	if transmit(c) == .Out_Of_Memory {c.fault = .Out_Of_Memory}
}

@(private)
response_handle :: proc(c: ^Client, r: ^Msgpack_Reader, count: int) {
	if count != 4 {return}
	id, id_error := msgpack_read(r)
	failure, failure_error := msgpack_read(r)
	if id_error != .None || id.kind != .Integer || failure_error != .None {return}
	method := "request"
	slot := &c.requests[u32(id.integer) % REQUEST_SLOTS]
	if slot.id == u32(id.integer) && slot.method != "" {
		method = slot.method
		slot^ = {}
	}
	// Neovim answers `:confirm qa` only when it stays: the user cancelled, or a quit failed.
	if c.quit_request != 0 && u32(id.integer) == c.quit_request {
		c.quit_request = 0
		c.events.quit_cancelled = true
	}
	if failure.kind == .Nil {return}
	text := "unknown error"
	if failure.kind == .Array && failure.count == 2 && msgpack_skip(r) == .None {
		if message, ok := msgpack_read(r); ok == .None && message.kind == .String {
			text = string(message.bytes)
		}
	}
	log.errorf("neovim: %s failed: %s", method, text)
}

@(private)
notification_handle :: proc(c: ^Client, r: ^Msgpack_Reader) {
	method, method_error := msgpack_read(r)
	if method_error != .None || method.kind != .String {return}
	switch string(method.bytes) {
	case "redraw":
		redraw_handle(c, r)
	case "aiodev_buffer":
		params, params_error := msgpack_read(r)
		if params_error != .None || params.kind != .Array || params.count != 1 {return}
		name, name_error := msgpack_read(r)
		if name_error != .None || name.kind != .String || string(name.bytes) == c.buffer {return}
		string_replace(c, &c.buffer, name.bytes)
		c.events.buffer_changed = c.fault == .None
	case "aiodev_unsaved":
		params, params_error := msgpack_read(r)
		if params_error != .None || params.kind != .Array || params.count != 1 {return}
		count, count_error := msgpack_read(r)
		if count_error != .None || count.kind != .Integer {return}
		c.unsaved = int(clamp(count.integer, 0, i64(max(i32))))
	case "aiodev_directory":
		params, params_error := msgpack_read(r)
		if params_error != .None || params.kind != .Array || params.count != 1 {return}
		path, path_error := msgpack_read(r)
		if path_error != .None || path.kind != .String || string(path.bytes) == c.directory {return}
		string_replace(c, &c.directory, path.bytes)
		c.events.directory_changed = c.fault == .None
	case "aiodev_status":
		params, params_error := msgpack_read(r)
		if params_error != .None || params.kind != .Array || params.count != 1 {return}
		report, report_error := msgpack_read(r)
		if report_error != .None || report.kind != .String {return}
		// Only program status reports reach the pane's status store.
		PREFIX :: "\x1b]7501;"
		if len(report.bytes) < len(PREFIX) || string(report.bytes[:len(PREFIX)]) != PREFIX {return}
		if _, err := append(&c.status, ..report.bytes); err != nil {
			c.fault = .Out_Of_Memory
			return
		}
		c.events.status = true
	case "aiodev_md_lines":
		markdown_lines_handle(c, r)
	case "aiodev_md_buf_detach":
		markdown_detach_handle(c, r)
	case "aiodev_md_state":
		markdown_state_handle(c, r)
	case "aiodev_md_visual_move":
		markdown_visual_move_handle(c, r)
	case "aiodev_md_align":
		markdown_align_handle(c, r)
	case "aiodev_md_floats":
		markdown_floats_handle(c, r)
	case "aiodev_diff":
		diff_report(c, r)
	case "aiodev_diff_annotate":
		diff_annotate_handle(c, r)
	case "nvim_error_event":
		params, params_error := msgpack_read(r)
		if params_error != .None || params.kind != .Array || params.count != 2 {return}
		if msgpack_skip(r) != .None {return}
		if message, ok := msgpack_read(r); ok == .None && message.kind == .String {
			log.errorf("neovim: error event: %s", string(message.bytes))
		}
	}
}

@(private)
notification_begin :: proc(c: ^Client, method: string, params: int) {
	w := &c.sent
	clear(&w.bytes)
	w.failed = false
	msgpack_write_array(w, 3)
	msgpack_write_uint(w, 2)
	msgpack_write_str(w, method)
	msgpack_write_array(w, params)
}

// Starts a request; the caller appends its params and calls transmit.
@(private)
request_begin :: proc(c: ^Client, method: string, params: int) -> Error {
	w := &c.sent
	clear(&w.bytes)
	w.failed = false
	c.next_id += 1
	if c.next_id == 0 {c.next_id = 1}
	c.requests[c.next_id % REQUEST_SLOTS] = {c.next_id, method}
	msgpack_write_array(w, 4)
	msgpack_write_uint(w, 0)
	msgpack_write_uint(w, u64(c.next_id))
	msgpack_write_str(w, method)
	msgpack_write_array(w, params)
	return w.failed ? .Out_Of_Memory : .None
}

@(private, require_results)
transmit :: proc(c: ^Client) -> Error {
	if c.sent.failed {return .Out_Of_Memory}
	if c.pipe != nil {return pipe_write(c.pipe, c.sent.bytes[:])}
	if c.process == nil {return .Closed}
	if spawn.write(c.process, c.sent.bytes[:]) != .None {return .Closed}
	return .None
}

@(require_results)
input :: proc(c: ^Client, keys: string) -> Error {
	prepare(c)
	context.allocator = c.allocator
	notification_begin(c, "nvim_input", 1)
	msgpack_write_str(&c.sent, keys)
	return transmit(c)
}

@(require_results)
input_mouse :: proc(
	c: ^Client,
	button: Mouse_Button,
	action: Mouse_Action,
	modifiers: bit_set[Modifier; u8],
	row, column: int,
) -> Error {
	prepare(c)
	context.allocator = c.allocator
	buttons := [Mouse_Button]string{
		.Left = "left", .Right = "right", .Middle = "middle", .Wheel = "wheel",
	}
	actions := [Mouse_Action]string{
		.Press = "press", .Drag = "drag", .Release = "release",
		.Up = "up", .Down = "down", .Left = "left", .Right = "right",
	}
	letters: [4]u8
	count := 0
	if .Shift in modifiers {letters[count] = 'S'; count += 1}
	if .Ctrl in modifiers {letters[count] = 'C'; count += 1}
	if .Alt in modifiers {letters[count] = 'A'; count += 1}
	if .Super in modifiers {letters[count] = 'D'; count += 1}
	notification_begin(c, "nvim_input_mouse", 6)
	msgpack_write_str(&c.sent, buttons[button])
	msgpack_write_str(&c.sent, actions[action])
	msgpack_write_str(&c.sent, string(letters[:count]))
	msgpack_write_int(&c.sent, 0)
	msgpack_write_int(&c.sent, i64(row))
	msgpack_write_int(&c.sent, i64(column))
	return transmit(c)
}

@(require_results)
resize :: proc(c: ^Client, columns, rows: int) -> Error {
	prepare(c)
	context.allocator = c.allocator
	wanted_columns, wanted_rows := max(columns, 1), max(rows, 1)
	if wanted_columns == c.columns && wanted_rows == c.rows {return .None}
	notification_begin(c, "nvim_ui_try_resize", 2)
	msgpack_write_int(&c.sent, i64(wanted_columns))
	msgpack_write_int(&c.sent, i64(wanted_rows))
	result := transmit(c)
	if result == .None {c.columns, c.rows = wanted_columns, wanted_rows}
	return result
}

@(require_results)
set_focus :: proc(c: ^Client, focused: bool) -> Error {
	prepare(c)
	context.allocator = c.allocator
	c.focused = focused
	notification_begin(c, "nvim_ui_set_focus", 1)
	msgpack_write_bool(&c.sent, focused)
	return transmit(c)
}

// Pasted text goes through Neovim's own paste handling; crlf turns Windows line ends into newlines.
@(require_results)
paste :: proc(c: ^Client, text: string) -> Error {
	prepare(c)
	context.allocator = c.allocator
	notification_begin(c, "nvim_paste", 3)
	msgpack_write_str(&c.sent, text)
	msgpack_write_bool(&c.sent, true)
	msgpack_write_int(&c.sent, -1)
	return transmit(c)
}

// Scrolls `window` so buffer line `topline`, zero-based, is its first, as a scrollbar drag does. winrestview
// alone would not hold: Neovim scrolls back to a cursor left outside the window, so a cursor outside goes
// to the nearest line 'scrolloff' allows, as Ctrl+E and Ctrl+Y move it. A notification, as a drag sends one
// per pointer move.
@(require_results)
scroll_window :: proc(c: ^Client, window: i64, topline: int) -> Error {
	prepare(c)
	context.allocator = c.allocator
	code :: `local win, top = ...
if not vim.api.nvim_win_is_valid(win) then return end
vim.api.nvim_win_call(win, function()
	local count = vim.api.nvim_buf_line_count(0)
	top = math.max(1, math.min(top, count))
	local so = vim.wo.scrolloff
	if so < 0 then so = vim.o.scrolloff end
	so = math.min(so, math.floor((vim.api.nvim_win_get_height(0) - 1) / 2))
	local lnum = vim.fn.line('.')
	if top > 1 then lnum = math.max(lnum, math.min(count, top + so)) end
	vim.fn.winrestview({topline = top, lnum = lnum})
	local bottom = vim.fn.line('w$')
	local last = bottom >= count and count or math.max(top, bottom - so)
	if lnum > last then vim.fn.winrestview({topline = top, lnum = last}) end
end)`
	notification_begin(c, "nvim_exec_lua", 2)
	msgpack_write_str(&c.sent, code)
	msgpack_write_array(&c.sent, 2)
	msgpack_write_int(&c.sent, window)
	msgpack_write_int(&c.sent, i64(topline + 1))
	return transmit(c)
}

// A request, so Neovim's refusal (an unreadable path, say) is logged with this method's name.
@(require_results)
edit :: proc(c: ^Client, path: string, line: int) -> Error {
	prepare(c)
	context.allocator = c.allocator
	code :: `local path, line = ...
vim.cmd('drop ' .. vim.fn.fnameescape(path))
if line > 0 then
	vim.api.nvim_win_set_cursor(0, {math.min(line, vim.api.nvim_buf_line_count(0)), 0})
end`
	if request_begin(c, "nvim_exec_lua", 2) != .None {return .Out_Of_Memory}
	msgpack_write_str(&c.sent, code)
	msgpack_write_array(&c.sent, 2)
	msgpack_write_str(&c.sent, path)
	msgpack_write_int(&c.sent, i64(line))
	return transmit(c)
}

// Asks Neovim to quit as `:confirm qa` does: at once when nothing is unsaved, else after Neovim asks
// about each changed buffer. Poll reports quit_cancelled when Neovim stays.
@(require_results)
quit_confirm :: proc(c: ^Client) -> Error {
	prepare(c)
	context.allocator = c.allocator
	if request_begin(c, "nvim_command", 1) != .None {return .Out_Of_Memory}
	msgpack_write_str(&c.sent, "confirm qa")
	result := transmit(c)
	if result == .None {c.quit_request = c.next_id}
	return result
}
