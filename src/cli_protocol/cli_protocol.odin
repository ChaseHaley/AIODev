package cli_protocol

import "aio:control"
import "core:encoding/json"
import "core:fmt"
import "core:strings"

// The aio command line's wire contract with AIODev, shared by the aio client and the app's CLI pipe
// server (D-046). A request is a JSON string array: the caller pane id or "", the reply format word,
// aio's working directory or "", then the command name and its arguments. The reply's status is the
// CLI exit status.

// Shared invocation outcomes; the values are the CLI exit codes (D-046).
Status :: enum u8 {
	Ok          = 0,
	Failed      = 1,
	Usage       = 2,
	Target      = 3,
	Unreachable = 4,
	// The pipe answered, but its server process could not be verified as the expected AIODev.
	Impostor    = 5,
	Interrupted = 130,
}

Format :: enum u8 {
	Text,
	Json,
}

@(rodata)
FORMAT_WORDS := [Format]string {
	.Text = "text",
	.Json = "json",
}

// The caller, format and directory words that precede the command.
HEADER_LENGTH :: 3

// The command whose reply is AIODev's command catalogue; aio's `commands` and `help` ask it.
CATALOGUE_COMMAND :: "app.commands"
// The commands `aio wait` polls: a pane's status when waiting for its exit, its screen otherwise.
PANE_STATUS_COMMAND :: "pane.status"
PANE_READ_COMMAND :: "pane.read"
// The command whose reply is AIODev's build line; aio's `version` asks it, and aio asks it before
// each command to warn when the two builds differ.
VERSION_COMMAND :: "app.version"
// The command `aio events` sends: AIODev acknowledges it, then streams one JSON line per event on the
// same connection until either side closes it.
EVENTS_COMMAND :: "app.events"
APP_NAME :: "AIODev"
FIELDS_OPTION :: "--fields"
ORIGIN_OPTION :: "--origin"
// The option that names a command's target pane, and pane.read's option that rejoins soft-wrapped rows;
// `aio wait` polls those two commands with them.
PANE_OPTION_WORD :: "--pane"
UNWRAP_OPTION :: "--unwrap"

// The build every executable embeds. build.ps1 passes the same values to the app and to aio in one
// build run, so the two report the same build exactly when they came from it. A direct odin build,
// such as a test run, is an unknown development build.
BUILD_ID :: #config(AIO_BUILD_ID, "unknown")
BUILD_KIND :: #config(AIO_BUILD_KIND, "development")
// The release version, such as 0.10.0, of a build made from a clean checkout of its release tag; ""
// for any other build.
BUILD_VERSION :: #config(AIO_BUILD_VERSION, "")

// A build as `aio version` names it: `0.10.0 (4dc71c8, release)`, or `dev (510462e+dirty, verify)`
// for a build without a release version.
@(require_results)
build_text :: proc(version, id, kind: string, allocator := context.allocator) -> string {
	return fmt.aprintf("%s (%s, %s)", version != "" ? version : "dev", id, kind, allocator = allocator)
}

Request :: struct {
	// The pane aio runs in, or "" outside AIODev.
	caller:    string,
	format:    Format,
	// aio's working directory, against which AIODev resolves relative path arguments; "" leaves
	// them as given.
	directory: string,
	// The command name and its arguments.
	command:   []string,
}

// The pipe arguments for a request. The slice is allocated; its strings borrow from the request.
@(require_results)
request_encode :: proc(request: Request, allocator := context.allocator) -> []string {
	args := make([dynamic]string, 0, HEADER_LENGTH + len(request.command), allocator)
	append(&args, request.caller, FORMAT_WORDS[request.format], request.directory)
	append(&args, ..request.command)
	return args[:]
}

// Reads the header of the pipe arguments. False when the header is missing or names an unknown
// format, or no command follows it. Strings borrow from args.
@(require_results)
request_decode :: proc(args: []string) -> (Request, bool) {
	if len(args) <= HEADER_LENGTH {return {}, false}
	for word, format in FORMAT_WORDS {
		if args[1] != word {continue}
		request := Request {
			caller    = args[0],
			format    = format,
			directory = args[2],
			command   = args[HEADER_LENGTH:],
		}
		return request, true
	}
	return {}, false
}

// The reply to a request: ok exactly when the status is Ok.
@(require_results)
response :: proc(status: Status, text: string) -> control.Response {
	return {ok = status == .Ok, text = text, status = u8(status)}
}

// The exit status a reply carries. A reply without one maps ok to Ok and anything else to Failed.
@(require_results)
response_status :: proc(r: control.Response) -> Status {
	if r.status != 0 {return Status(r.status)}
	return r.ok ? .Ok : .Failed
}

// How a pane's program stands, as the CLI reports it. Closed is a pane closed while its program
// still ran; aio wait --exit prints it in place of an exit code.
Pane_Status :: enum {
	Running,
	Exited,
	Failed,
	Closed,
}

@(rodata)
PANE_STATUS_WORDS := [Pane_Status]string {
	.Running = "running",
	.Exited  = "exited",
	.Failed  = "failed",
	.Closed  = "closed",
}

@(require_results)
pane_status_parse :: proc(word: string) -> (Pane_Status, bool) {
	for status_word, status in PANE_STATUS_WORDS {
		if status_word == word {return status, true}
	}
	return {}, false
}

// One terminal pane as the CLI reports it. Strings are temporary. A JSON reply leaves out empty
// strings and absent values.
Pane_Report :: struct {
	id:             u32,
	name:           string `json:"name,omitempty"`,
	title:          string `json:"title,omitempty"`,
	// The running program the pane's icon names, else the shell itself at its prompt.
	process:        string `json:"process,omitempty"`,
	workspace:      u32,
	workspace_name: string `json:"workspace_name,omitempty"`,
	// The tab's position in its workspace, from 1.
	tab:            int,
	// Whether a window shows this pane focused and that window has keyboard focus.
	focused:        bool,
	// Whether another pane sharing its place as a tab is shown instead.
	hidden:         bool,
	// A PANE_STATUS_WORDS word.
	status:         string,
	exit_code:      u32,
	directory:      string `json:"directory,omitempty"`,
	// The process `process` names.
	pid:            Maybe(u32) `json:"pid,omitempty"`,
	// What the tab strip calls the pane's tab.
	tab_name:       string `json:"tab_name,omitempty"`,
	// Where the tab's split arrangement puts the pane; absent while no window shows its workspace, the
	// pane is in a linked window or it is hidden behind another tab.
	rect:           Maybe(Rect) `json:"rect,omitempty"`,
	// The terminal's size in cells; absent once the pane has closed.
	grid:           Maybe(Grid) `json:"grid,omitempty"`,
}

// The foreground program selected by pane.list, and its parent chain within the pane's process tree.
Process_Report :: struct {
	name:      string,
	pid:       u32,
	path:      string `json:"path,omitempty"`,
	directory: string `json:"directory,omitempty"`,
	ancestors: []Process_Ancestor,
}

Process_Ancestor :: struct {
	name: string,
	pid:  u32,
}

// A pane's place in DIPs from the top left of its window's pane area, as the split view lays out its
// tab; zoom and fill do not change it, and a floating pane keeps its own place.
Rect :: struct {
	x, y, width, height: int,
}

Grid :: struct {
	columns, rows: u16,
}

// One tab as the CLI reports it. Strings are temporary.
Tab_Report :: struct {
	workspace:      u32,
	workspace_name: string `json:"workspace_name,omitempty"`,
	// The tab's position in its workspace, from 1, as Pane_Report.tab counts.
	tab:            int,
	// What the tab strip calls it.
	name:           string `json:"name,omitempty"`,
	// Every pane in the tab, Markdown and settings panes included.
	panes:          int,
	// Whether it is the tab its workspace shows.
	selected:       bool,
	// Whether it is selected in a window that has keyboard focus.
	focused:        bool,
}

// One workspace as the CLI reports it. Strings are temporary.
Workspace_Report :: struct {
	id:      u32,
	name:    string `json:"name,omitempty"`,
	// Whether a window shows the workspace, and whether that window is on screen and not minimized.
	window:  bool,
	visible: bool,
	tabs:    int,
	// Whether its window has keyboard focus.
	focused: bool,
}

// A temporary snapshot of the application's windows, tab trees, terminal pane reports and the reports of
// every other pane.
View_Report :: struct {
	revision:   u64,
	windows:    []View_Window_Report,
	workspaces: []View_Workspace_Report,
	panes:      []Pane_Report,
	contents:   []View_Content_Report,
}

View_Window_Report :: struct {
	id:        u64,
	focused:   bool,
	workspace: u32,
	linked:    bool,
}

View_Workspace_Report :: struct {
	id:       u32,
	name:     string,
	// Whether the focused-or-primary window shows this workspace.
	selected: bool,
	tabs:     []View_Tab_Report,
}

// JSON cannot hold pointers, so the tab's tiled tree and its float trees share `nodes`, and every
// reference to a node is its 1-based position there (Lua's indexing); 0 means none.
View_Tab_Report :: struct {
	id:              u32,
	index:           int,
	name:            string,
	title:           string,
	group:           u32,
	selected:        bool,
	// The terminal pane the tab focuses; 0 when it focuses a pane of another kind.
	focused_pane:    u32,
	// The pane the tab focuses, of any kind.
	focused_content: Maybe(View_Content_Ref) `json:"focused_content,omitempty"`,
	// split, zoom (the focused pane's place, the pane itself outside a place with tabs), zoom_pane,
	// fill or fullscreen.
	view:            string,
	nodes:           []View_Node_Report,
	// The tiled tree; 0 when every pane floats.
	root:            int,
	floats:          []View_Float_Report,
}

// A leaf sets content, a split sets split. Panes sharing one place as tabs make one leaf: tab_contents lists
// them in tab order and content is the one shown. pane and tabs name only terminal panes: pane is the
// leaf's or the shown tab's terminal, 0 for another kind, and tabs the place's terminals in tab order.
View_Node_Report :: struct {
	pane:         u32 `json:"pane,omitempty"`,
	tabs:         []u32 `json:"tabs,omitempty"`,
	content:      Maybe(View_Content_Ref) `json:"content,omitempty"`,
	tab_contents: []View_Content_Ref `json:"tab_contents,omitempty"`,
	// right or down; ratio is the first child's share.
	split:        string `json:"split,omitempty"`,
	ratio:        f32 `json:"ratio,omitempty"`,
	// Positions in the tab's nodes, set for a split.
	first:        int `json:"first,omitempty"`,
	second:       int `json:"second,omitempty"`,
}

// Names a pane by what it shows. Each kind counts its ids on its own, so kind and id together name it: a
// terminal's id is its pane id, and a workspace's Settings is always 0.
View_Content_Ref :: struct {
	// terminal, settings, markdown, changes, web or neovim.
	kind: string,
	id:   u32,
}

// One pane that is not a terminal, and what it shows. Strings are temporary. A JSON reply leaves out empty
// strings and absent values; a flag or count the kind does not have is false or 0.
View_Content_Report :: struct {
	// settings, markdown, changes, web or neovim.
	kind:           string,
	id:             u32,
	workspace:      u32,
	workspace_name: string `json:"workspace_name,omitempty"`,
	// The tab's position in its workspace, from 1, as Pane_Report.tab counts.
	tab:            int,
	// What the pane's header calls it.
	title:          string `json:"title,omitempty"`,
	// As Pane_Report's.
	focused:        bool,
	hidden:         bool,
	rect:           Maybe(Rect) `json:"rect,omitempty"`,
	// The Markdown file the pane reads or edits, or the file Neovim edits ("" for an unnamed buffer).
	file:           string `json:"file,omitempty"`,
	// The Markdown file's folder, Neovim's working directory, or the folder Agent changes reads.
	directory:      string `json:"directory,omitempty"`,
	// Markdown: the pane is in edit mode.
	editing:        bool `json:"editing,omitempty"`,
	// Web: the page's address, and whether it is still loading.
	url:            string `json:"url,omitempty"`,
	loading:        bool `json:"loading,omitempty"`,
	// Neovim: the terminal pane it opened over, which shows again when Neovim quits; 0 for none.
	shell:          u32 `json:"shell,omitempty"`,
	// Neovim: the changed buffers :qa would refuse to drop.
	unsaved:        int `json:"unsaved,omitempty"`,
	// Neovim: it has exited, and the pane says why.
	exited:         bool `json:"exited,omitempty"`,
	// Neovim: it was opened to show a Markdown file, and :q closes the pane.
	markdown:       bool `json:"markdown,omitempty"`,
	// Agent changes: the scope as a layout file names it (Agent, Repository, Uncommitted, Staged or
	// Unstaged), what the pane's header row calls its source, and the worktree picked for a git scope.
	scope:          string `json:"scope,omitempty"`,
	source:         string `json:"source,omitempty"`,
	worktree:       string `json:"worktree,omitempty"`,
}

View_Float_Report :: struct {
	// x, y, width and height, as shares of the window's floating work area.
	bounds:    [4]f32,
	// The same rectangle in terminal cells when a window shows the tab.
	cells:     Maybe([4]int) `json:"cells,omitempty"`,
	stack:     u64,
	minimized: bool,
	// The float's tree, a position in the tab's nodes.
	root:      int,
}

// One option of a command as help reports it.
Option_Report :: struct {
	// How usage writes the option, such as `--ratio 0.05-0.95` or `<text>`.
	option, description: string,
	// What the command does without the option; empty for a required one.
	default, example:    string,
	required:            bool,
}

// Every command takes --pane; aio wait reads the same targets.
PANE_OPTION :: Option_Report {
	option      = PANE_OPTION_WORD + " <pane>",
	description = "the pane to act on: a pane id, a pane name, here or focused",
	default     = "here (the pane aio runs in), or the focused pane outside AIODev",
	example     = "--pane 3",
}

Command_Report :: struct {
	name, title, usage: string,
	// What help says beyond the title; often empty.
	summary:            string,
	// The command's options with their help; filled only by help for one command.
	options:            []Option_Report,
}

// Writes a command's help as aio help prints it: usage, title and summary, then one line per option
// with what it does, its default and an example.
command_report_write :: proc(b: ^strings.Builder, report: Command_Report) {
	strings.write_string(b, report.usage)
	strings.write_byte(b, '\n')
	strings.write_string(b, report.title)
	if report.summary != "" {
		strings.write_byte(b, '\n')
		strings.write_string(b, report.summary)
	}
	if len(report.options) == 0 {return}
	strings.write_byte(b, '\n')
	width := 0
	for option in report.options {width = max(width, len(option.option))}
	for option in report.options {
		fmt.sbprintf(b, "\n  %s", option.option)
		for _ in len(option.option) ..< width {strings.write_byte(b, ' ')}
		fmt.sbprintf(b, "  %s; ", option.description)
		if option.required {
			strings.write_string(b, "required")
		} else {
			fmt.sbprintf(b, "default: %s", option.default)
		}
		fmt.sbprintf(b, "; example: %s", option.example)
	}
}

// The reply document of a json-format request. aio reads the same shape back. Every reply carries
// ok and status; the other fields appear only when the command filled them.
Reply_Json :: struct {
	ok:         bool,
	status:     u8,
	error:      string `json:"error,omitempty"`,
	pane:       Maybe(u32) `json:"pane,omitempty"`,
	text:       string `json:"text,omitempty"`,
	result:     json.Value `json:"result,omitempty"`,
	panes:      []Pane_Report `json:"panes,omitempty"`,
	commands:   []Command_Report `json:"commands,omitempty"`,
	tabs:       []Tab_Report `json:"tabs,omitempty"`,
	workspaces: []Workspace_Report `json:"workspaces,omitempty"`,
	process:    Maybe(Process_Report) `json:"process,omitempty"`,
	prompt:     Maybe(u64) `json:"prompt,omitempty"`,
	view:       Maybe(View_Report) `json:"view,omitempty"`,
}

// Writes a reply document; false when the builder's allocator cannot hold it.
@(require_results)
reply_write :: proc(b: ^strings.Builder, reply: Reply_Json) -> bool {
	options: json.Marshal_Options
	return json.marshal_to_builder(b, reply, &options) == nil
}

// The reply a caller answers with when no memory was left to write one: a script and aio both still
// read a document, and it says what went wrong. Built by reply_write in the tests, so its shape
// follows Reply_Json.
REPLY_UNWRITTEN :: `{"ok":false,"status":1,"error":"not enough memory for the reply"}`
