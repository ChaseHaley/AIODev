package verify_protocol

import "aio:commands"
import "aio:control"
import "aio:draws"
import "cosmos:colour"
import "cosmos:input"
import "aio:layout"
import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"

Range :: struct {
	first:     int,
	last:      int,
	specified: bool,
}
MAX_GRID_DIMENSION :: 1000
// A simulated wallpaper image's widest side; beyond it the gradient is slow to build for a journey.
MAX_WALLPAPER_EDGE :: 4096
// Request defaults, stated once for the parser and help.
WAIT_TIMEOUT_MS :: 5000
RUN_TIMEOUT_MS :: 10000
IDLE_MS :: 300
MIN_DPI :: 48
MAX_DPI :: 768
// Every number on the wire, milliseconds and signed coordinates included, fits a signed 32-bit int.
MAX_NUMBER :: int(max(i32))
REPLY_MARGIN_MS :: 1000
// The default wait and run timeouts must answer within a client's own timeout.
#assert(WAIT_TIMEOUT_MS + REPLY_MARGIN_MS <= control.CLIENT_TIMEOUT_MS)
#assert(RUN_TIMEOUT_MS + REPLY_MARGIN_MS <= control.CLIENT_TIMEOUT_MS)
Position :: struct {
	x, y: int,
}
Ping :: struct {}
Screen :: struct {
	rows: Range,
}
Cells :: struct {
	row:     int,
	columns: Range,
}
State :: struct {}
Wait_Kind :: enum {
	Text,
	Gone,
	Idle,
	Frame,
}
Wait :: struct {
	kind:                Wait_Kind,
	text:                string,
	idle_ms, timeout_ms: int,
}
Expect_Kind :: enum {
	Text,
	No_Text,
	Cursor,
	Cell,
	State,
}
Expect :: struct {
	kind:       Expect_Kind,
	text:       string,
	position:   Position,
	attributes: []string,
	key, value: string,
}
Type :: struct {
	text: string,
}
Key :: struct {
	chords: [dynamic]input.Shortcut,
}
Run :: struct {
	line:                string,
	idle_ms, timeout_ms: int,
}
Mouse_Kind :: enum {
	Move,
	Down,
	Up,
	Click,
	Drag,
	Wheel,
}
Mouse :: struct {
	kind:           Mouse_Kind,
	position, end:  Position,
	lines:          int,
	button:         input.Mouse_Button,
	modifiers:      input.Modifiers,
	pixels, screen: bool,
}
Window_Select :: struct {
	id: u64,
}
Window_Move :: struct {
	position: Position,
}
// Which of the app's windows the operating system's hit test finds at a screen point.
Window_At :: struct {
	position: Position,
}
// What `window maximize|restore|close` asks of the selected window, through the caption's own
// platform actions rather than OS messages, so headless windows take them too.
Window_Show_Action :: enum {
	Maximize,
	Restore,
	Close,
}
Window_Show :: struct {
	action: Window_Show_Action,
}
Focus :: struct {
	focused: bool,
}
Resize :: struct {
	columns, rows: int,
}
Dpi :: struct {
	value: int,
}
Tray_Action :: enum {
	Open,
	Hide,
	Quit,
}
Tray :: struct {
	action: Tray_Action,
}
// What the next file dialog of a headless instance chooses; an empty path cancels it.
Pick :: struct {
	path: string,
}
// Files dropped from Explorer at a point of the selected window. Positions read as a mouse's do; the
// paths borrow the arguments.
Drop :: struct {
	position:       Position,
	pixels, screen: bool,
	paths:          []string,
}
// Where a drag of files from Explorer is over the selected window: it entered, moved to a point or left.
// Enter and Over carry a position, read as a mouse's.
Drag_Phase :: enum {
	Enter,
	Over,
	Leave,
}
Drag :: struct {
	phase:          Drag_Phase,
	position:       Position,
	pixels, screen: bool,
}
Command :: struct {
	name:      string,
	// None splits toward the pane's longer side.
	direction: Maybe(layout.Direction),
	ratio:     f32,
	focus:     bool,
}
Help :: struct {
	command: string,
}
// Region_Kind says what the rectangle's units are. Window and Pixels are client pixels; Cells are
// columns and rows of the focused pane.
Region_Kind :: enum {
	Window,
	Pixels,
	Cells,
}
Region :: struct {
	kind:                Region_Kind,
	x, y, width, height: int,
}
Capture :: struct {
	region: Region,
	output: string,
}
Pixels :: struct {
	region:                Region,
	rows, columns:         bool,
	sample:                Position,
	sampled:               bool,
}
Diff :: struct {
	baseline: string,
}
Draws :: struct {
	region: Region,
	kind:   draws.Kind,
}
Perf :: struct {
	reset: bool,
}
Vt :: struct {
	recording: bool,
}
// A simulated desktop wallpaper: a solid colour, or an image of a diagonal hue sweep and soft colour
// blobs that the headless platform places as Windows places a wallpaper.
Wallpaper_Kind :: enum {
	Solid,
	Gradient,
}
// How a simulated wallpaper image sits on its monitor, in Windows' placement modes.
Wallpaper_Position :: enum {
	Fill,
	Fit,
	Center,
	Stretch,
	Span,
	Tile,
}
Wallpaper :: struct {
	kind:          Wallpaper_Kind,
	width, height: int,
	position:      Wallpaper_Position,
	// The desktop colour behind the image, and the whole desktop for a solid one.
	background: [3]u8,
}
Request :: union {
	Ping,
	Screen,
	Cells,
	State,
	Wait,
	Expect,
	Type,
	Key,
	Run,
	Mouse,
	Focus,
	Resize,
	Dpi,
	Tray,
	Pick,
	Drop,
	Drag,
	Command,
	Window_Select,
	Window_Move,
	Window_At,
	Window_Show,
	Help,
	Capture,
	Pixels,
	Diff,
	Draws,
	Perf,
	Vt,
	Wallpaper,
}
Parse_Error :: struct {
	argument: string,
	advice:   string,
}

// Every request verb. parse and help each switch over all of them, so no verb has one without the
// other.
Verb :: enum {
	Ping,
	Screen,
	Cells,
	State,
	Wait,
	Expect,
	Type,
	Key,
	Run,
	Mouse,
	Focus,
	Resize,
	Dpi,
	Tray,
	Pick,
	Drop,
	Drag,
	Command,
	Window,
	Help,
	Capture,
	Pixels,
	Diff,
	Draws,
	Perf,
	Vt,
	Wallpaper,
}

@(rodata)
VERB_NAMES := [Verb]string {
	.Ping      = "ping",
	.Screen    = "screen",
	.Cells     = "cells",
	.State     = "state",
	.Wait      = "wait",
	.Expect    = "expect",
	.Type      = "type",
	.Key       = "key",
	.Run       = "run",
	.Mouse     = "mouse",
	.Focus     = "focus",
	.Resize    = "resize",
	.Dpi       = "dpi",
	.Tray      = "tray",
	.Pick      = "pick",
	.Drop      = "drop",
	.Drag      = "drag",
	.Command   = "command",
	.Window    = "window",
	.Help      = "help",
	.Capture   = "capture",
	.Pixels    = "pixels",
	.Diff      = "diff",
	.Draws     = "draws",
	.Perf      = "perf",
	.Vt        = "vt",
	.Wallpaper = "wallpaper",
}

@(require_results)
verb_parse :: proc(name: string) -> (Verb, bool) {
	for verb_name, verb in VERB_NAMES {
		if verb_name == name {return verb, true}
	}
	return {}, false
}

// Writes the reply to a request parse rejected: the quoted argument, then the advice.
@(require_results)
format_parse_error :: proc(out: ^strings.Builder, e: Parse_Error) -> Error {
	w := Writer {
		out = out,
	}
	quoted(&w, e.argument)
	put(&w, ": ")
	put(&w, e.advice)
	return w.error
}

// Reads a nonnegative decimal integer within low..high, as rows, cells and milliseconds are written.
@(require_results)
parse_number :: proc(s: string, low: int = 0, high: int = MAX_NUMBER) -> (int, bool) {
	if len(s) == 0 {return 0, false}
	for c in s {
		if c < '0' || c > '9' {return 0, false}
	}
	n, ok := strconv.parse_int(s)
	return n, ok && n >= low && n <= high
}

@(private, require_results)
pair :: proc(s: string, separator: u8, signed: bool = false) -> (Position, bool) {
	i := strings.index_byte(s, separator)
	if i < 0 {return {}, false}
	if signed {
		x, a := signed_number(s[:i])
		y, b := signed_number(s[i + 1:])
		return {x, y}, a && b
	}
	x, a := parse_number(s[:i])
	y, b := parse_number(s[i + 1:])
	return {x, y}, a && b
}

@(private, require_results)
signed_number :: proc(s: string) -> (int, bool) {
	digits := s
	if len(digits) > 0 && (digits[0] == '-' || digits[0] == '+') {digits = digits[1:]}
	_, valid := parse_number(digits, 0, MAX_NUMBER + 1)
	if !valid {return 0, false}
	n, ok := strconv.parse_int(s)
	return n, ok && n >= int(min(i32)) && n <= int(max(i32))
}

// Reads an inclusive first:last range, or a single n when single is set, as screen and cells
// accept them.
@(require_results)
parse_range :: proc(s: string, single: bool) -> (Range, bool) {
	i := strings.index_byte(s, ':')
	if i < 0 {
		n, ok := parse_number(s)
		return {n, n, true}, ok && single
	}
	p, ok := pair(s, ':')
	return {p.x, p.y, true}, ok && p.x <= p.y
}

@(private)
assignment :: proc(s: string) -> (string, string, bool) {
	i := strings.index_byte(s, '=')
	if i <= 0 {return "", "", false}
	return s[:i], s[i + 1:], true
}

// Reads a comma-separated list of nonnegative integers into out. The count must be between
// minimum and len(out); a trailing comma or an empty part is invalid.
@(private, require_results)
integer_list :: proc(s: string, out: []int, minimum: int) -> (count: int, ok: bool) {
	rest := s
	for {
		if count == len(out) {return 0, false}
		separator := strings.index_byte(rest, ',')
		part := rest
		if separator >= 0 {part = rest[:separator]}
		value, valid := parse_number(part)
		if !valid {return 0, false}
		out[count] = value
		count += 1
		if separator < 0 {break}
		rest = rest[separator + 1:]
	}
	return count, count >= minimum
}

@(private, require_results)
pixel_region :: proc(s: string) -> (Region, bool) {
	values: [4]int
	count, ok := integer_list(s, values[:], len(values))
	if !ok || count != len(values) || values[2] < 1 || values[3] < 1 {return {}, false}
	return {.Pixels, values[0], values[1], values[2], values[3]}, true
}

@(private, require_results)
cell_region :: proc(s: string) -> (Region, bool) {
	values: [4]int
	count, ok := integer_list(s, values[:], 2)
	if !ok || (count != 2 && count != 4) {return {}, false}
	width, height := 1, 1
	if count == 4 {
		width, height = values[2], values[3]
		if width < 1 || height < 1 {return {}, false}
	}
	return {.Cells, values[0], values[1], width, height}, true
}

// Reads a --cell (focused-pane cells) or --region (client pixels) option value. A request takes one
// region; `repeated` is its advice when one was already given.
@(private, require_results)
region_option :: proc(option, value: string, seen: ^bool, repeated: string) -> (Region, Parse_Error) {
	if seen^ {return {}, {option, repeated}}
	if option == "--cell" {
		r, ok := cell_region(value)
		if !ok {return {}, {value, "use c,r[,w,h] with nonnegative cells and positive size"}}
		seen^ = true
		return r, {}
	}
	r, ok := pixel_region(value)
	if !ok {return {}, {value, "use x,y,w,h with nonnegative origin and positive size"}}
	seen^ = true
	return r, {}
}

@(require_results)
parse_capture :: proc(args: []string) -> (Request, Parse_Error) {
	bad := Parse_Error{args[0], "use capture [--cell c,r[,w,h] | --region x,y,w,h] [--out <file>]"}
	c := Capture {
		region = {kind = .Window},
	}
	seen_region, seen_out := false, false
	for i := 1; i < len(args); i += 2 {
		if i + 1 >= len(args) {return {}, {args[i], "supply a value after this option"}}
		value := args[i + 1]
		switch args[i] {
		case "--cell", "--region":
			r, e := region_option(args[i], value, &seen_region, "use one region option")
			if e.advice != "" {return {}, e}
			c.region = r
		case "--out":
			if seen_out {return {}, {args[i], "use --out once"}}
			if value == "" || strings.contains(value, "\x00") {return {}, {value, "use a nonempty path"}}
			c.output, seen_out = value, true
		case:
			return {}, {args[i], bad.advice}
		}
	}
	return c, {}
}

@(require_results)
parse_pixels :: proc(args: []string) -> (Request, Parse_Error) {
	bad := Parse_Error{args[0], "use pixels [--cell | --region] [--rows | --columns] [--sample x,y]"}
	p := Pixels {
		region = {kind = .Window},
	}
	seen_region, seen_sample := false, false
	for i := 1; i < len(args); {
		switch args[i] {
		case "--rows":
			if p.rows || p.columns {return {}, {args[i], "use --rows or --columns once"}}
			p.rows = true
			i += 1
		case "--columns":
			if p.rows || p.columns {return {}, {args[i], "use --rows or --columns once"}}
			p.columns = true
			i += 1
		case "--cell", "--region", "--sample":
			if i + 1 >= len(args) {return {}, {args[i], "supply a value after this option"}}
			value := args[i + 1]
			switch args[i] {
			case "--cell", "--region":
				r, e := region_option(args[i], value, &seen_region, "use one region option")
				if e.advice != "" {return {}, e}
				p.region = r
			case "--sample":
				if seen_sample {return {}, {args[i], "use --sample once"}}
				position, ok := pair(value, ',')
				if !ok {return {}, {value, "use nonnegative x,y pixels"}}
				p.sample, p.sampled, seen_sample = position, true, true
			}
			i += 2
		case:
			return {}, {args[i], bad.advice}
		}
	}
	if p.sampled && (p.rows || p.columns) {
		return {}, {args[0], "use --sample without --rows or --columns"}
	}
	return p, {}
}

@(require_results)
parse_draws :: proc(args: []string) -> (Request, Parse_Error) {
	bad := Parse_Error{args[0], fmt.tprintf("use draws [--region x,y,w,h] [--kind %s]",
	                                       draws.kind_names("|", context.temp_allocator))}
	d := Draws {
		region = {kind = .Window},
	}
	seen_region, seen_kind := false, false
	for i := 1; i < len(args); i += 2 {
		if i + 1 >= len(args) {return {}, {args[i], "supply a value after this option"}}
		value := args[i + 1]
		switch args[i] {
		case "--region":
			r, e := region_option(args[i], value, &seen_region, "use --region once")
			if e.advice != "" {return {}, e}
			d.region = r
		case "--kind":
			if seen_kind {return {}, {args[i], "use --kind once"}}
			kind, kind_found := draws.kind_named(value)
			if !kind_found {
				return {}, {value, fmt.tprintf("choose %s", draws.kind_names(" or ", context.temp_allocator))}
			}
			d.kind = kind
			seen_kind = true
		case:
			return {}, {args[i], bad.advice}
		}
	}
	return d, {}
}

@(require_results)
parse_perf :: proc(args: []string) -> (Request, Parse_Error) {
	if len(args) == 1 {return Perf{}, {}}
	if len(args) == 2 && args[1] == "--reset" {return Perf{true}, {}}
	return {}, {args[0], "use perf [--reset]"}
}

@(require_results)
parse_vt :: proc(args: []string) -> (Request, Parse_Error) {
	if len(args) != 3 || args[1] != "record" {return {}, {args[0], "use vt record on|off"}}
	switch args[2] {
	case "on":
		return Vt{true}, {}
	case "off":
		return Vt{false}, {}
	}
	return {}, {args[2], "choose on or off"}
}

@(private, require_results)
wallpaper_position :: proc(s: string) -> (Wallpaper_Position, bool) {
	switch s {
	case "fill":
		return .Fill, true
	case "fit":
		return .Fit, true
	case "center":
		return .Center, true
	case "stretch":
		return .Stretch, true
	case "span":
		return .Span, true
	case "tile":
		return .Tile, true
	}
	return {}, false
}

@(require_results)
parse_wallpaper :: proc(args: []string) -> (Request, Parse_Error) {
	bad := Parse_Error {
		args[0],
		"use wallpaper solid <#rrggbb> or wallpaper gradient <width> <height> [<position>]",
	}
	if len(args) < 2 {return {}, bad}
	switch args[1] {
	case "solid":
		if len(args) != 3 {return {}, bad}
		value, ok, _ := colour.parse(args[2], .Strict)
		if !ok {return {}, {args[2], "use an opaque #rrggbb colour"}}
		return Wallpaper{kind = .Solid, background = value}, {}
	case "gradient":
		if len(args) != 4 && len(args) != 5 {return {}, bad}
		width, width_ok := parse_number(args[2], 1, MAX_WALLPAPER_EDGE)
		if !width_ok {return {}, {args[2], "use a width from 1 to 4096"}}
		height, height_ok := parse_number(args[3], 1, MAX_WALLPAPER_EDGE)
		if !height_ok {return {}, {args[3], "use a height from 1 to 4096"}}
		position := Wallpaper_Position.Fill
		if len(args) == 5 {
			named, ok := wallpaper_position(args[4])
			if !ok {
				return {}, {args[4], "choose fill, fit, center, stretch, span, or tile"}
			}
			position = named
		}
		return Wallpaper{kind = .Gradient, width = width, height = height, position = position}, {}
	}
	return {}, bad
}

request_destroy :: proc(r: ^Request) {
	switch k in r^ {
	case Key:
		delete(k.chords)
	case nil:
	case Ping,
	     Screen,
	     Cells,
	     State,
	     Wait,
	     Expect,
	     Type,
	     Run,
	     Mouse,
	     Focus,
	     Resize,
	     Dpi,
	     Tray,
	     Pick,
	     Drop,
	     Drag,
	     Command,
	     Window_Select,
	     Window_Move,
	     Window_At,
	     Window_Show,
	     Help,
	     Capture,
	     Pixels,
	     Diff,
	     Draws,
	     Perf,
	     Vt,
	     Wallpaper:
	}
	r^ = {}
}

// How long a client waits for a request's reply: a wait or run's own timeout plus REPLY_MARGIN_MS,
// otherwise control.CLIENT_TIMEOUT_MS.
@(require_results)
client_timeout_ms :: proc(request: Request) -> int {
	#partial switch r in request {
	case Wait:
		return min(r.timeout_ms, MAX_NUMBER - REPLY_MARGIN_MS) + REPLY_MARGIN_MS
	case Run:
		return min(r.timeout_ms, MAX_NUMBER - REPLY_MARGIN_MS) + REPLY_MARGIN_MS
	}
	return control.CLIENT_TIMEOUT_MS
}

@(require_results)
parse :: proc(args: []string, allocator := context.allocator) -> (Request, Parse_Error) {
	if len(args) == 0 {return {}, {"<command>", "choose a command; use help"}}
	for arg in args {
		if !utf8.valid_string(arg) {return {}, {arg, "use valid UTF-8 text"}}
	}
	bad := Parse_Error{args[0], "use help for this command's grammar"}
	verb, known := verb_parse(args[0])
	if !known {return {}, {args[0], "unknown command; use help"}}
	switch verb {
	case .Ping, .State:
		if len(args) != 1 {return {}, {args[1], "remove the extra argument"}}
		if verb == .Ping {return Ping{}, {}}
		return State{}, {}
	case .Help:
		if len(args) > 2 {return {}, {args[2], "use help [command]"}}
		return Help{len(args) == 2 ? args[1] : ""}, {}
	case .Window:
		if len(args) == 2 {
			switch args[1] {
			case "maximize":
				return Window_Show{.Maximize}, {}
			case "restore":
				return Window_Show{.Restore}, {}
			case "close":
				return Window_Show{.Close}, {}
			}
			return {}, bad
		}
		if len(args) != 3 {return {}, bad}
		switch args[1] {
		case "select":
			for c in args[2] {if c < '0' || c > '9' {return {}, bad}}
			id, ok := strconv.parse_uint(args[2])
			if !ok || id == 0 {return {}, {args[2], "use a nonzero window id from state"}}
			return Window_Select{u64(id)}, {}
		case "move", "at":
			position, ok := pair(args[2], ',', true)
			if !ok {return {}, {args[2], "use signed 32-bit screen x,y"}}
			if args[1] == "at" {return Window_At{position}, {}}
			return Window_Move{position}, {}
		}
		return {}, bad
	case .Screen:
		if len(args) == 1 {return Screen{}, {}}
		if len(args) != 2 {return {}, bad}
		r, ok := parse_range(args[1], true)
		if !ok {return {}, {args[1], "use a nonnegative row or first:last"}}
		return Screen{r}, {}
	case .Cells:
		if len(args) < 2 || len(args) > 3 {return {}, bad}
		n, ok := parse_number(args[1])
		if !ok {return {}, {args[1], "use a nonnegative row"}}
		r: Range
		if len(args) == 3 {
			r, ok = parse_range(args[2], false)
			if !ok {return {}, {args[2], "use first:last columns"}}
		}
		return Cells{n, r}, {}
	case .Command:
		if len(args) < 2 || args[1] == "" {return {}, bad}
		r := Command {
			name  = args[1],
			ratio = commands.SPLIT_DEFAULT.ratio,
			focus = commands.SPLIT_DEFAULT.focus,
		}
		if len(args) > 2 && r.name != "pane.split" {return {}, bad}
		seen: [3]bool
		for i := 2; i < len(args); i += 2 {
			if i + 1 >= len(args) {return {}, bad}
			index: int
			switch args[i] {
			case "--direction":
				index = 0
				direction, valid := commands.parse_direction(args[i + 1])
				if !valid {return {}, bad}
				r.direction = direction
			case "--ratio":
				index = 1
				ratio, valid := commands.parse_ratio(args[i + 1])
				if !valid {return {}, bad}
				r.ratio = ratio
			case "--focus":
				index = 2
				if args[i + 1] != "true" && args[i + 1] != "false" {return {}, bad}
				r.focus = args[i + 1] == "true"
			case:
				return {}, bad
			}
			if seen[index] {return {}, bad}
			seen[index] = true
		}
		return r, {}
	case .Pick:
		if len(args) != 2 || args[1] == "" {return {}, {args[0], "use pick <path> or pick --cancel"}}
		if args[1] == "--cancel" {return Pick{}, {}}
		return Pick{args[1]}, {}
	case .Drop:
		return parse_drop(args)
	case .Drag:
		return parse_drag(args)
	case .Type, .Focus, .Tray, .Resize, .Dpi:
		if len(args) != 2 {return {}, bad}
		s := args[1]
		#partial switch verb {
		case .Type:
			return Type{s}, {}
		case .Focus:
			if s == "in" || s == "out" {return Focus{s == "in"}, {}}
		case .Tray:
			switch s {
			case "open":
				return Tray{.Open}, {}
			case "hide":
				return Tray{.Hide}, {}
			case "quit":
				return Tray{.Quit}, {}
			}
		case .Resize:
			p, ok := pair(s, 'x')
			if ok &&
			   p.x >= 1 &&
			   p.y >= 1 &&
			   p.x <= MAX_GRID_DIMENSION &&
			   p.y <= MAX_GRID_DIMENSION {
				return Resize{p.x, p.y}, {}
			}
		case .Dpi:
			n, ok := parse_number(s, MIN_DPI, MAX_DPI)
			if ok {return Dpi{n}, {}}
		}
		return {}, {s, "use help for valid values and ranges"}
	case .Key:
		if len(args) < 2 {return {}, bad}
		k := Key {
			chords = make([dynamic]input.Shortcut, allocator),
		}
		for s in args[1:] {
			chord, ok := commands.parse_shortcut(s)
			if !ok || .Physical in chord.modifiers || .Leader in chord.modifiers {
				delete(k.chords)
				return {}, {s, "use a chord such as Ctrl+Shift+P"}
			}
			if _, err := append(&k.chords, chord); err != nil {
				delete(k.chords)
				return {}, {s, "not enough memory for chords"}
			}
		}
		return k, {}
	case .Run, .Wait:
		if len(args) < 2 {return {}, bad}
		w := Wait {
			idle_ms    = IDLE_MS,
			timeout_ms = WAIT_TIMEOUT_MS,
		}
		start := 2
		if verb == .Run {
			w.text, w.timeout_ms = args[1], RUN_TIMEOUT_MS
		} else {
			switch args[1] {
			case "text", "gone":
				if len(args) < 3 {return {}, bad}
				w.kind = args[1] == "text" ? .Text : .Gone
				w.text, start = args[2], 3
			case "frame":
				w.kind = .Frame
			case "idle":
				w.kind = .Idle
				if len(args) > 2 && !strings.has_prefix(args[2], "--") {
					n, ok := parse_number(args[2])
					if !ok {return {}, {args[2], "use nonnegative milliseconds"}}
					w.idle_ms, start = n, 3
				}
			case:
				return {}, {args[1], "choose text, gone, idle, or frame"}
			}
		}
		seen_timeout, seen_idle := false, false
		for i := start; i < len(args); i += 2 {
			if i + 1 == len(args) {return {}, {args[i], "supply milliseconds after this option"}}
			n, ok := parse_number(args[i + 1])
			if !ok {return {}, {args[i + 1], "use nonnegative milliseconds"}}
			switch args[i] {
			case "--timeout":
				if seen_timeout {return {}, {args[i], "use this option once"}}
				w.timeout_ms, seen_timeout = n, true
			case "--idle":
				if verb != .Run || seen_idle {return {}, {args[i], "use --idle once on run"}}
				w.idle_ms, seen_idle = n, true
			case:
				return {}, {args[i], "use --timeout, or --idle on run"}
			}
		}
		if verb == .Run {return Run{w.text, w.idle_ms, w.timeout_ms}, {}}
		return w, {}
	case .Expect:
		if len(args) < 3 {return {}, bad}
		e: Expect
		switch args[1] {
		case "text", "no-text":
			if len(args) != 3 {return {}, bad}
			e.kind, e.text = args[1] == "text" ? .Text : .No_Text, args[2]
		case "cursor", "cell":
			p, ok := pair(args[2], ',')
			if !ok {return {}, {args[2], "use nonnegative col,row"}}
			e.kind, e.position = args[1] == "cell" ? .Cell : .Cursor, p
			if e.kind == .Cursor && len(args) != 3 || e.kind == .Cell && len(args) < 4 {
				return {}, bad
			}
			e.attributes = args[3:]
			for a in e.attributes {
				if !valid_attribute(
					a,
				) {return {}, {a, "use a cell attribute=value; see help expect"}}
			}
		case "state":
			if len(args) != 3 {return {}, bad}
			k, v, ok := assignment(args[2])
			if !ok {return {}, {args[2], "use key=value"}}
			e.kind, e.key, e.value = .State, k, v
		case:
			return {}, {args[1], "choose text, no-text, cursor, cell, or state"}
		}
		return e, {}
	case .Mouse:
		return parse_mouse(args)
	case .Capture:
		return parse_capture(args)
	case .Pixels:
		return parse_pixels(args)
	case .Diff:
		if len(args) != 2 {return {}, bad}
		if args[1] == "" {return {}, {args[1], "use a baseline capture path"}}
		return Diff{args[1]}, {}
	case .Draws:
		return parse_draws(args)
	case .Perf:
		return parse_perf(args)
	case .Vt:
		return parse_vt(args)
	case .Wallpaper:
		return parse_wallpaper(args)
	}
	return {}, bad
}

// Reads the --px or --screen flag that says what a position's units are.
@(private, require_results)
parse_units :: proc(flag: string) -> (pixels, screen: bool, ok: bool) {
	switch flag {
	case "--px":
		return true, false, true
	case "--screen":
		return false, true, true
	}
	return false, false, false
}

@(private, require_results)
parse_drag :: proc(args: []string) -> (Request, Parse_Error) {
	bad := Parse_Error{args[0], "use drag enter|over <pos> [--px|--screen] or drag leave; see help drag"}
	if len(args) < 2 {return {}, bad}
	if args[1] == "leave" {
		if len(args) != 2 {return {}, bad}
		return Drag{phase = .Leave}, {}
	}
	if args[1] != "enter" && args[1] != "over" || len(args) < 3 || len(args) > 4 {return {}, bad}
	position, ok := pair(args[2], ',', true)
	if !ok {return {}, {args[2], "use col,row, pixel x,y with --px, or signed x,y with --screen"}}
	d := Drag {
		phase    = args[1] == "enter" ? .Enter : .Over,
		position = position,
	}
	if len(args) == 4 {
		pixels, screen, valid := parse_units(args[3])
		if !valid {return {}, {args[3], "use --px or --screen"}}
		d.pixels, d.screen = pixels, screen
	}
	return d, {}
}

@(private, require_results)
parse_drop :: proc(args: []string) -> (Request, Parse_Error) {
	bad := Parse_Error{args[0], "use drop <pos> [--px|--screen] <path>...; see help drop"}
	if len(args) < 3 {return {}, bad}
	position, ok := pair(args[1], ',', true)
	if !ok {return {}, {args[1], "use col,row, pixel x,y with --px, or signed x,y with --screen"}}
	d := Drop {
		position = position,
	}
	first := 2
	if pixels, screen, valid := parse_units(args[first]); valid {
		d.pixels, d.screen = pixels, screen
		first += 1
	}
	if first >= len(args) {return {}, bad}
	for path in args[first:] {
		if path == "" || strings.contains_rune(path, '\n') {
			return {}, {path, "use nonempty paths without line breaks"}
		}
	}
	d.paths = args[first:]
	return d, {}
}

@(private, require_results)
parse_mouse :: proc(args: []string) -> (Request, Parse_Error) {
	bad := Parse_Error{args[0], "use mouse move|down|up|click|drag|wheel col,row; see help mouse"}
	if len(args) < 3 {return {}, bad}
	m := Mouse {
		button = .Left,
	}
	switch args[1] {
	case "move":
		m.kind = .Move
	case "down":
		m.kind = .Down
	case "up":
		m.kind = .Up
	case "click":
		m.kind = .Click
	case "drag":
		m.kind = .Drag
	case "wheel":
		m.kind = .Wheel
	case:
		return {}, {args[1], bad.advice}
	}
	p, ok := pair(args[2], ',', true)
	if !ok {return {}, {args[2], "use col,row, pixel x,y with --px, or signed x,y with --screen"}}
	m.position = p
	i := 3
	if m.kind == .Drag || m.kind == .Wheel {
		if len(args) < 4 {return {}, bad}
		if m.kind == .Drag {
			m.end, ok = pair(args[3], ',', true)
		} else {
			m.lines, ok = strconv.parse_int(args[3])
			ok &&= m.lines >= int(min(i32)) && m.lines <= int(max(i32))
		}
		if !ok {return {}, {args[3], "use a position for drag, signed lines for wheel"}}
		i = 4
	}
	seen_button, seen_mods := false, false
	for i < len(args) {
		option := args[i]
		if !m.pixels && !m.screen {
			if pixels, screen, valid := parse_units(option); valid {
				m.pixels, m.screen = pixels, screen
				i += 1
				continue
			}
		}
		if i + 1 >= len(args) {return {}, {option, "supply an option value; see help mouse"}}
		s := args[i + 1]
		switch option {
		case "--button":
			if seen_button {return {}, {option, "use --button once"}}
			seen_button = true
			switch s {
			case "left":
				m.button = .Left
			case "right":
				m.button = .Right
			case "middle":
				m.button = .Middle
			case:
				return {}, {s, "choose left, right, or middle"}
			}
		case "--mods":
			if seen_mods {return {}, {option, "use --mods once"}}
			seen_mods = true
			// The command grammar owns modifier spelling and duplicate detection.
			modifiers, valid := commands.parse_modifiers(s)
			if !valid {return {}, {s, "use modifiers such as Ctrl+Shift"}}
			m.modifiers = modifiers
		case:
			return {}, {option, "choose --button, --mods, --px, or --screen"}
		}
		i += 2
	}
	if !m.screen && (m.position.x < 0 || m.position.y < 0 || m.end.x < 0 || m.end.y < 0) {
		return {}, {args[2], "negative positions require --screen"}
	}
	return m, {}
}
