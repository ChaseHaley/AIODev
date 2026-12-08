package neovim

// An Agent changes pane's Focus mode drives its own Neovim through diff.lua (WORK-550): one file at a
// time, its before side in a read-only scratch window beside its after side, in Neovim's diff mode.

@(private)
DIFF_LUA :: #load("diff.lua", string)

// An annotation request sent from Neovim (`aiodev_diff_annotate`): the file path, side (before vs after),
// 1-based line range, signed diff quote, and raw lines for `Suggest change`. Strings are owned.
Diff_Annotate :: struct {
	path:  string,
	old:   bool,
	first: i32,
	last:  i32,
	quote: string,
	raw:   string,
}

// One saved review note sent to Neovim so diff.lua can draw gutter signs and virtual lines.
Diff_Note :: struct {
	id:    int,
	old:   bool,
	first: i32,
	last:  i32,
	kind:  string,
	label: string,
	text:  string,
}

// What the diff's Neovim last reported (`aiodev_diff`), for AIODev's harness and tests.
Diff_State :: struct {
	// Bumps with every report.
	reports:                        int,
	// The after window's buffer name, owned.
	after:                          string,
	// The after side is a read-only snapshot rather than the work tree's file.
	snapshot:                       bool,
	// Windows in diff mode, and the lines the diff marks in the before and after windows (-1 for a file
	// too long to count).
	windows:                        int,
	changed_before, changed_after:  int,
	// The after buffer's 'fileformat', owned.
	format:                         string,
	// Latest annotation request sent from Neovim (`aiodev_diff_annotate`).
	annotate:                       Diff_Annotate,
}

// One file for the diff to show. `path` is the path the diff names it by, which names the scratch
// buffers and picks their filetype.
Diff_Show :: struct {
	path:        string,
	// The before side's text; `keep_before` leaves the one shown, which must be this file's.
	before:      string,
	keep_before: bool,
	// The work tree's file the after side is, absolute; "" when the after side is the snapshot `after`.
	file:        string,
	after:       string,
	// The after side's first changed line, 1-based, where the cursor goes; 0 refreshes the file shown
	// without moving the windows or the cursor.
	line:        int,
}

// Loads diff.lua into Neovim, once, right after start: it sets the diff's options and defines the global
// aiodev_diff. A request, so a failure is logged.
@(require_results)
diff_attach :: proc(c: ^Client) -> Error {
	prepare(c)
	context.allocator = c.allocator
	if request_begin(c, "nvim_exec_lua", 2) != .None {return .Out_Of_Memory}
	msgpack_write_str(&c.sent, DIFF_LUA)
	msgpack_write_array(&c.sent, 0)
	return transmit(c)
}

@(require_results)
diff_show :: proc(c: ^Client, show: Diff_Show) -> Error {
	prepare(c)
	context.allocator = c.allocator
	if request_begin(c, "nvim_exec_lua", 2) != .None {return .Out_Of_Memory}
	msgpack_write_str(&c.sent, "aiodev_diff.show(...)")
	msgpack_write_array(&c.sent, 5)
	msgpack_write_str(&c.sent, show.path)
	if show.keep_before {msgpack_write_nil(&c.sent)} else {msgpack_write_str(&c.sent, show.before)}
	if show.file == "" {msgpack_write_nil(&c.sent)} else {msgpack_write_str(&c.sent, show.file)}
	msgpack_write_str(&c.sent, show.after)
	msgpack_write_int(&c.sent, i64(max(show.line, 0)))
	return transmit(c)
}

// Reloads the work tree's file the after side is when it changed on disk and has no unsaved changes.
@(require_results)
diff_checktime :: proc(c: ^Client) -> Error {
	prepare(c)
	context.allocator = c.allocator
	if request_begin(c, "nvim_exec_lua", 2) != .None {return .Out_Of_Memory}
	msgpack_write_str(&c.sent, "aiodev_diff.checktime()")
	msgpack_write_array(&c.sent, 0)
	return transmit(c)
}

// Asks Neovim to capture the current visual selection or cursor line and send `aiodev_diff_annotate`.
@(require_results)
diff_annotate_request :: proc(c: ^Client) -> Error {
	prepare(c)
	context.allocator = c.allocator
	if request_begin(c, "nvim_exec_lua", 2) != .None {return .Out_Of_Memory}
	msgpack_write_str(&c.sent, "aiodev_diff.annotate()")
	msgpack_write_array(&c.sent, 0)
	return transmit(c)
}

// Sends the current file's review notes to diff.lua so Neovim draws gutter signs and virtual lines.
@(require_results)
diff_notes_set :: proc(c: ^Client, notes: []Diff_Note) -> Error {
	prepare(c)
	context.allocator = c.allocator
	if request_begin(c, "nvim_exec_lua", 2) != .None {return .Out_Of_Memory}
	msgpack_write_str(&c.sent, "aiodev_diff.set_notes(...)")
	msgpack_write_array(&c.sent, 1)
	msgpack_write_array(&c.sent, len(notes))
	for note in notes {
		msgpack_write_array(&c.sent, 7)
		msgpack_write_int(&c.sent, i64(note.id))
		msgpack_write_bool(&c.sent, note.old)
		msgpack_write_int(&c.sent, i64(note.first))
		msgpack_write_int(&c.sent, i64(note.last))
		msgpack_write_str(&c.sent, note.kind)
		msgpack_write_str(&c.sent, note.label)
		msgpack_write_str(&c.sent, note.text)
	}
	return transmit(c)
}

// Moves Neovim's cursor to `line` on the before (`old`) or after window and centers it.
@(require_results)
diff_goto :: proc(c: ^Client, old: bool, line: i32) -> Error {
	prepare(c)
	context.allocator = c.allocator
	if request_begin(c, "nvim_exec_lua", 2) != .None {return .Out_Of_Memory}
	msgpack_write_str(&c.sent, "aiodev_diff.goto_line(...)")
	msgpack_write_array(&c.sent, 2)
	msgpack_write_bool(&c.sent, old)
	msgpack_write_int(&c.sent, i64(max(line, 1)))
	return transmit(c)
}

// `aiodev_diff_annotate` params: path, old, first, last, quote, raw.
@(private)
diff_annotate_handle :: proc(c: ^Client, r: ^Msgpack_Reader) {
	params, params_error := msgpack_read(r)
	if params_error != .None || params.kind != .Array || params.count != 6 {return}
	path, path_err := msgpack_read(r)
	old, old_err := msgpack_read(r)
	first, first_err := msgpack_read(r)
	last, last_err := msgpack_read(r)
	quote, quote_err := msgpack_read(r)
	raw, raw_err := msgpack_read(r)
	if path_err != .None || path.kind != .String || old_err != .None || old.kind != .Boolean ||
	   first_err != .None || first.kind != .Integer || last_err != .None || last.kind != .Integer ||
	   quote_err != .None || quote.kind != .String || raw_err != .None || raw.kind != .String {
		return
	}
	a := &c.diff.annotate
	string_replace(c, &a.path, path.bytes)
	string_replace(c, &a.quote, quote.bytes)
	string_replace(c, &a.raw, raw.bytes)
	a.old = old.boolean
	a.first = i32(clamp(first.integer, 1, i64(max(i32))))
	a.last = i32(clamp(last.integer, i64(a.first), i64(max(i32))))
	c.events.diff_annotate = c.fault == .None
}

// `aiodev_diff` params: the after buffer's name, snapshot, diff windows, changed lines before and after,
// and the after buffer's 'fileformat'.
@(private)
diff_report :: proc(c: ^Client, r: ^Msgpack_Reader) {
	params, params_error := msgpack_read(r)
	if params_error != .None || params.kind != .Array || params.count != 6 {return}
	after, after_error := msgpack_read(r)
	snapshot, snapshot_error := msgpack_read(r)
	windows, windows_error := msgpack_read(r)
	before_lines, before_error := msgpack_read(r)
	after_lines, after_lines_error := msgpack_read(r)
	format, format_error := msgpack_read(r)
	if after_error != .None || after.kind != .String || snapshot_error != .None || snapshot.kind != .Boolean ||
	   windows_error != .None || windows.kind != .Integer || before_error != .None ||
	   before_lines.kind != .Integer || after_lines_error != .None || after_lines.kind != .Integer ||
	   format_error != .None || format.kind != .String {
		return
	}
	d := &c.diff
	string_replace(c, &d.after, after.bytes)
	string_replace(c, &d.format, format.bytes)
	d.snapshot = snapshot.boolean
	d.windows = int(clamp(windows.integer, 0, 1 << 16))
	d.changed_before = int(clamp(before_lines.integer, -1, i64(max(i32))))
	d.changed_after = int(clamp(after_lines.integer, -1, i64(max(i32))))
	d.reports += 1
}
