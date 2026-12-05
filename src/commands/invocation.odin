package commands

import "aio:argv"
import "aio:layout"
import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"

// The arguments a command may take beyond its target pane. A command lists the ones it accepts.
// Directory, File, Command_File and Text_File name paths; the requester's working directory resolves a
// relative one.
Argument :: enum u8 {
	Direction,
	Ratio,
	Focus,
	Directory,
	Name,
	Profile,
	Text,
	File,
	Enter,
	Lines,
	Program,
	Tab_Name,
	Workspace,
	Command_File,
	Text_File,
	Scrollback,
	Unwrap,
	Keys,
	Title,
	Once,
	Items,
	Details,
	Bounds,
	Unit,
	Beside,
	Cells,
	Layout,
	Float,
}
Arguments :: bit_set[Argument;u32]

// One request to run a command. Text fields borrow from the arguments they were parsed from.
Invocation :: struct {
	id:                                      Command_Id,
	fields:                                  string,
	// Empty means the caller's own pane, else the focused pane; also `here`, `focused`, an id or a
	// pane name.
	pane:                                    string,
	given:                                   Arguments,
	direction:                               layout.Direction,
	ratio:                                   f32,
	focus:                                   bool,
	directory, name, profile, text, program: string,
	file, command_file, text_file:           string,
	enter:                                   bool,
	// The name a new tab takes, and a workspace id or name for commands that act on a workspace.
	tab_name, workspace:                     string,
	lines:                                   int,
	scrollback, unwrap:                      bool,
	keys, title:                            string,
	once:                                    bool,
	items, details:                          string,
	bounds:                                  layout.Rect,
	unit, beside, layout:                    string,
	cells:                                   int,
}

Parse_Error :: struct {
	argument, advice: string,
}

// The longest pane read the grammar accepts, in rows.
MAX_LINES :: 10000

// The largest command file and text file a command line may name. A Windows command line holds
// 32767 UTF-16 units, so a larger command file could not start its program anyway.
COMMAND_FILE_LIMIT :: 64 * 1024
TEXT_FILE_LIMIT :: 1024 * 1024

// A byte limit as help writes it, such as 64 KiB or 1 MiB.
@(require_results)
limit_text :: proc(bytes: i64) -> string {
	MIB :: 1024 * 1024
	if bytes % MIB == 0 {return fmt.tprintf("%d MiB", bytes / MIB)}
	return fmt.tprintf("%d KiB", bytes / 1024)
}

// The interactive split defaults; CLI requests explicitly start without focus. A split given no direction
// opens toward the pane's longer side (D-109); see given_direction.
SPLIT_DEFAULT :: Invocation{ratio = 0.5, focus = true}

// What help says a split given no --direction does.
DIRECTION_AUTO_HELP :: "the pane's longer side (down when it is taller than wide, else right)"

// The words that name a direction.
DIRECTION_WORDS :: [layout.Direction]string {
	.Left  = "left",
	.Right = "right",
	.Up    = "up",
	.Down  = "down",
}

// What help says about an argument: what it does, what a command does without it, and one use of it.
Argument_Help :: struct {
	description, default, example: string,
}

// A command's own help for an argument whose shared help does not fit it; empty fields keep the
// shared wording.
Argument_Note :: struct {
	argument: Argument,
	help:     Argument_Help,
}

// The limits a description's format verbs take, as help writes them: a row count, a byte limit and
// a pane count, each read from the parser's constant; a zero field is not part of the wording.
@(private)
Help_Limits :: struct {
	rows:  int,
	bytes: i64,
	panes: int,
}

// How each argument is written: the option naming it, empty for the positional text and program, and
// what usage shows after that option; then its help, worded to hold for every command that takes it.
// Help for an argument with a limit is a format string whose verbs argument_limits fills from that
// parser's constant.
@(private, rodata)
argument_grammar := [Argument]struct {
	option, usage: string,
	help:          Argument_Help,
} {
	.Direction = {
		"--direction", " left|right|up|down",
		{"the side of the pane the new pane opens on", DIRECTION_AUTO_HELP, "--direction down"},
	},
	// This range and parse's message spell layout's split share, and help spells the defaults; the
	// asserts below hold them together.
	.Ratio     = {
		"--ratio", " 0.05-0.95",
		{
			"the new pane's share of the split pane's width (left, right) or height (up, down)",
			"0.5 (half)",
			"--ratio 0.3",
		},
	},
	.Focus     = {"--focus", "", {"moves focus to the new pane", "off (focus stays where it is)", "--focus"}},
	// Where a new pane starts, unless a command's note says otherwise.
	.Directory = {
		"--cwd", " <directory>",
		{
			"the directory the new pane starts in (a relative path is from aio's working directory)",
			"aio's working directory",
			`--cwd C:\src\app`,
		},
	},
	.Name      = {
		"--name", " <name>",
		{
			"names the new pane, not its tab (--pane then accepts the name)",
			"none (the pane shows its program's title)",
			"--name build",
		},
	},
	.Profile   = {
		"--profile", " <id>",
		{
			"the shell profile the new pane runs, by id",
			"the default profile (shell.default_profile)",
			"--profile pwsh",
		},
	},
	.Text      = {"", "<text>", {"the command's text", "none", `"hello"`}},
	.File      = {
		"", "<file>",
		{
			"the file to open (a relative path is from aio's working directory)",
			"none (required)",
			"README.md",
		},
	},
	.Enter     = {"--enter", "", {"presses Enter after the text", "off", "--enter"}},
	.Lines     = {
		"--lines", " <rows>",
		{"keeps only the last rows (joined lines with --unwrap), 1 to %d", "every row read", "--lines 20"},
	},
	.Program   = {
		"", "-- <program> [arguments]",
		{
			"runs this program in the new pane instead of the profile's shell (only .exe names resolve: " +
			"run .cmd and .ps1 through a shell)",
			"the profile's shell",
			"-- pwsh -NoLogo",
		},
	},
	.Tab_Name  = {
		"--tab-name", " <name>",
		{"names the new tab (--name names its pane)", "none (the tab shows its pane's title)", "--tab-name Agents"},
	},
	.Workspace = {
		"--workspace", " <workspace>",
		{
			"the workspace to act on, by id or exact name; digits are always an id",
			"none (the command opens its dialog)",
			"--workspace Agents",
		},
	},
	.Command_File = {
		"--command-file", " <file>",
		{
			"reads the program and its arguments from a UTF-8 JSON array of strings, program first, so no " +
			"shell quotes them; at most %s, relative to aio's working directory; not with --",
			"none (the profile's shell)",
			"--command-file fork.json",
		},
	},
	.Text_File = {
		"--file", " <file>",
		{
			"types a UTF-8 file's text exactly instead of <text>; one leading BOM is dropped, CR acts as " +
			"Enter; at most %s, relative to aio's working directory",
			"none (give <text> or --file)",
			"--file prompt.txt",
		},
	},
	.Scrollback = {
		"--scrollback", "",
		{
			"adds the history above the screen, up to the last %d rows; a read over about 1 MiB keeps " +
			"its last whole lines",
			"off (the visible screen only)",
			"--scrollback --lines 200",
		},
	},
	.Unwrap    = {
		"--unwrap", "",
		{"joins rows the terminal soft-wrapped into one line", "off (one line per row)", "--unwrap"},
	},
	.Keys = {
		"--keys", " <chords>",
		{
			"space-separated shortcut chords, or a JSON array of chord strings",
			"none (required)",
			`--keys "Ctrl+C Escape Up"`,
		},
	},
	.Title = {
		"--title", " <title>",
		{"the notification's title", "AIODev", `--title "Build finished"`},
	},
	.Once      = {"--once", "", {"leaves the mode after one completed binding", "off", "--once"}},
	.Items = {
		"--items", " <json>",
		{"the selectable strings as a JSON array", "none (required)", `--items '["Build","Test"]'`},
	},
	.Details = {
		"--details", " <json>",
		{"secondary text for each item as a JSON array of strings", "none", `--details '["Compile","Run tests"]'`},
	},
	.Bounds = {
		"--bounds", " x,y,w,h",
		{"the float's position and size in the chosen unit", "a centered float", "--bounds 0.1,0.1,0.6,0.6"},
	},
	.Unit = {
		"--unit", " share|cells",
		{"the bounds' unit, fractions of the float area or terminal cells", "share", "--unit cells"},
	},
	.Beside = {
		"--beside", " <pane>",
		{"the pane beside which to move, in the same tab", "none (required)", "--beside 3"},
	},
	.Cells = {
		"--cells", " <n>",
		{"the number of terminal cells to move the border", "none (required)", "--cells 2"},
	},
	.Layout = {
		"--layout", " <json>",
		{
			"the inline JSON layout instead of a file, at most %s and %d panes",
			"none (give a file or --layout)",
			`--layout '{"root":{}}'`,
		},
	},
	.Float = {
		"--float", "",
		{
			"opens a separate float; cannot be combined with --direction or --ratio",
			"the command's usual placement",
			"--float",
		},
	},
}

// The limits a format-string description takes, from the parser's constant; an argument absent here
// has wording that is complete as written.
@(private, rodata)
argument_limits := #partial [Argument]Help_Limits {
	.Lines        = {rows = MAX_LINES},
	.Scrollback   = {rows = MAX_LINES},
	.Command_File = {bytes = COMMAND_FILE_LIMIT},
	.Text_File    = {bytes = TEXT_FILE_LIMIT},
	.Layout       = {bytes = LAYOUT_FILE_SIZE_MAX, panes = LAYOUT_PANES_MAX},
}

#assert(layout.SPLIT_SHARE_MIN == 0.05 && layout.SPLIT_SHARE_MAX == 0.95)
#assert(SPLIT_DEFAULT.ratio == 0.5)
#assert(MAX_LINES == 10000)

// Whether the argument takes a value after its option; one that shows nothing after the option is a
// flag and stands alone.
@(private, require_results)
argument_takes_value :: proc(argument: Argument) -> bool {
	return argument_grammar[argument].usage != ""
}

// Each argument's type as a Lua fields table gives it, for the aio type definitions. A string where a
// value is JSON, a list or a pane is also accepted; these name what a script most likely writes.
ARGUMENT_LUA_TYPES :: [Argument]string {
	.Direction    = `"left"|"right"|"up"|"down"`,
	.Ratio        = "number",
	.Focus        = "boolean",
	.Directory    = "string",
	.Name         = "string",
	.Profile      = "string",
	.Text         = "string",
	.File         = "string",
	.Enter        = "boolean",
	.Lines        = "integer",
	.Program      = "string[]",
	.Tab_Name     = "string",
	.Workspace    = "string|integer",
	.Command_File = "string",
	.Text_File    = "string",
	.Scrollback   = "boolean",
	.Unwrap       = "boolean",
	.Keys         = "string|string[]",
	.Title        = "string",
	.Once         = "boolean",
	.Items        = "string[]|string",
	.Details      = "string[]|string",
	.Bounds       = "number[]",
	.Unit         = `"share"|"cells"`,
	.Beside       = "string|integer",
	.Cells        = "integer",
	.Layout       = "table|string",
	.Float        = "boolean",
}

// Each argument with the option that reads it from a file instead, so no shell's quoting touches it.
// A command accepting both takes one or the other.
@(private, rodata)
file_alternatives := [?][2]Argument{{.Program, .Command_File}, {.Text, .Text_File}, {.File, .Layout}}

// The argument the command also accepts in place of `argument`, which then stops being required:
// the file form of a value, or the value a file form stands for.
@(require_results)
argument_alternative :: proc(command: ^Command, argument: Argument) -> (Argument, bool) {
	for pair in file_alternatives {
		if pair[0] == argument && pair[1] in command.arguments {return pair[1], true}
		if pair[1] == argument && pair[0] in command.arguments {return pair[0], true}
	}
	return {}, false
}

// The defaults every interface starts from: a new pane splits toward the pane's longer side, taking half
// the space. `focus` says whether a pane a command creates takes focus: interactive commands always focus
// it, a CLI request only when it passes --focus (D-046).
invocation :: proc(id: Command_Id, focus: bool) -> Invocation {
	return {id = id, ratio = SPLIT_DEFAULT.ratio, focus = focus}
}

// The direction the invocation names, or none when it was not given and the pane's longer side decides.
@(require_results)
given_direction :: proc(invocation: Invocation) -> Maybe(layout.Direction) {
	if .Direction not_in invocation.given {return nil}
	return invocation.direction
}

// A direction word, such as `left`.
@(require_results)
parse_direction :: proc(word: string) -> (layout.Direction, bool) {
	@(static, rodata)
	words := DIRECTION_WORDS
	for spelling, direction in words {
		if spelling == word {return direction, true}
	}
	return {}, false
}

// A split's share for the new pane, within layout's split share range.
@(require_results)
parse_ratio :: proc(text: string) -> (f32, bool) {
	ratio, ok := strconv.parse_f32(text)
	if !ok || !(ratio >= layout.SPLIT_SHARE_MIN && ratio <= layout.SPLIT_SHARE_MAX) {return 0, false}
	return ratio, true
}

// The argument an option names, such as Directory for --cwd.
@(private, require_results)
option_argument :: proc(option: string) -> (Argument, bool) {
	for grammar, argument in argument_grammar {
		if grammar.option != "" && grammar.option == option {return argument, true}
	}
	return {}, false
}

// Where an invocation keeps a path argument; nil for an argument that names no path.
@(private)
argument_path :: proc(invocation: ^Invocation, argument: Argument) -> ^string {
	switch argument {
	case .Directory:
		return &invocation.directory
	case .File:
		return &invocation.file
	case .Command_File:
		return &invocation.command_file
	case .Text_File:
		return &invocation.text_file
	case .Direction, .Ratio, .Focus, .Name, .Profile, .Text, .Enter, .Lines, .Program, .Tab_Name,
	     .Workspace, .Scrollback, .Unwrap, .Keys, .Title, .Once, .Items, .Details, .Bounds, .Unit,
	     .Beside, .Cells, .Layout, .Float:
		return nil
	}
	return nil
}

// Makes the given path arguments absolute against `directory`, the working directory of whoever
// sent the command line; an empty directory leaves them as given. Joined paths use allocator.
@(require_results)
invocation_paths_resolve :: proc(
	invocation: ^Invocation,
	directory: string,
	allocator := context.allocator,
) -> runtime.Allocator_Error {
	if directory == "" {return nil}
	for argument in invocation.given {
		path := argument_path(invocation, argument)
		if path == nil || filepath.is_abs(path^) {continue}
		path^ = filepath.join({directory, path^}, allocator) or_return
	}
	return nil
}

// How a diagnostic names an argument: its option, or its positional form.
@(private)
argument_name :: proc(argument: Argument) -> string {
	grammar := argument_grammar[argument]
	return grammar.option != "" ? grammar.option : grammar.usage
}

// Writes how usage shows an argument, such as `--ratio 0.05-0.95`.
argument_write :: proc(b: ^strings.Builder, argument: Argument) {
	strings.write_string(b, argument_grammar[argument].option)
	strings.write_string(b, argument_grammar[argument].usage)
}

// Help text whose wording lives in the grammar and whose limits are the parser's constants.
@(private, require_results)
argument_description :: proc(argument: Argument) -> string {
	limits := argument_limits[argument]
	description := argument_grammar[argument].help.description
	if limits.panes > 0 {return fmt.tprintf(description, limit_text(limits.bytes), limits.panes)}
	if limits.bytes > 0 {return fmt.tprintf(description, limit_text(limits.bytes))}
	if limits.rows > 0 {return fmt.tprintf(description, limits.rows)}
	return description
}

// The help for one of the command's arguments: the command's own note over the shared wording.
@(require_results)
argument_help :: proc(command: ^Command, argument: Argument) -> Argument_Help {
	help := argument_grammar[argument].help
	help.description = argument_description(argument)
	for note in command.notes {
		if note.argument != argument {continue}
		if note.help.description != "" {help.description = note.help.description}
		if note.help.default != "" {help.default = note.help.default}
		if note.help.example != "" {help.example = note.help.example}
	}
	return help
}

// Parses `name [options] [text] [-- program arguments]` against the command's accepted arguments.
// Text fields borrow from args; the program line is allocated with allocator.
@(require_results)
parse_invocation :: proc(
	registry: ^Registry,
	args: []string,
	allocator := context.allocator,
) -> (
	Invocation,
	Parse_Error,
) {
	return parse_invocation_with_program(registry, args, nil, allocator)
}

// As parse_invocation, with `program` a line the caller already validated and joined; args hold no
// `--`. The program is set before the checks that pair it with --command-file and require it.
@(private, require_results)
parse_invocation_with_program :: proc(
	registry: ^Registry,
	args: []string,
	program: Maybe(string),
	allocator := context.allocator,
) -> (
	Invocation,
	Parse_Error,
) {
	if len(args) == 0 || args[0] == "" {return {}, {"<command>", "name a command; use aio commands"}}
	command := find(registry, args[0])
	if command == nil {return {}, {args[0], "unknown command; use aio commands"}}
	result := invocation(command.id, focus = false)
	if line, given := program.?; given {
		result.program = line
		result.given += {.Program}
	}
	seen_pane := false
	for i := 1; i < len(args); i += 1 {
		option := args[i]
		if option == "--" {
			if .Program not_in command.arguments {return {}, {option, "this command runs no program"}}
			if i + 1 == len(args) {return {}, {option, "name a program after --"}}
			line, err := argv.join(args[i + 1:], allocator)
			if err != nil {return {}, {option, "not enough memory for the program line"}}
			result.program = line
			result.given += {.Program}
			break
		}
		if option == "--pane" {
			if seen_pane {return {}, {option, "use --pane once"}}
			if i + 1 == len(args) || args[i + 1] == "" {return {}, {option, "name a pane after --pane"}}
			i += 1
			result.pane, seen_pane = args[i], true
			continue
		}
		argument, named := option_argument(option)
		if !named {
			// The positional argument: text, or a file for a command that takes one.
			positional := .File in command.arguments ? Argument.File : Argument.Text
			if strings.has_prefix(option, "--") || positional not_in command.arguments ||
			   positional in result.given {
				return {}, {option, "unknown option; use aio help <command> for its options"}
			}
			if positional == .File {result.file = option} else {result.text = option}
			result.given += {positional}
			continue
		}
		if argument not_in command.arguments {
			return {}, {option, "this command does not take that option; use aio help <command>"}
		}
		if argument in result.given {return {}, {option, "use this option once"}}
		result.given += {argument}
		takes_value := argument_takes_value(argument)
		if takes_value {
			if i + 1 == len(args) {return {}, {option, "supply a value after this option"}}
			i += 1
		}
		value := takes_value ? args[i] : ""
		switch argument {
		case .Direction:
			direction, valid := parse_direction(value)
			if !valid {return {}, {value, "choose left, right, up or down"}}
			result.direction = direction
		case .Ratio:
			ratio, valid := parse_ratio(value)
			if !valid {return {}, {value, "use a ratio from 0.05 to 0.95"}}
			result.ratio = ratio
		case .Focus:
			result.focus = true
		case .Directory:
			if value == "" {return {}, {option, "supply a nonempty value"}}
			result.directory = value
		case .Name:
			if value == "" {return {}, {option, "supply a nonempty value"}}
			result.name = value
		case .Profile:
			if value == "" {return {}, {option, "supply a nonempty value"}}
			result.profile = value
		case .Text, .File, .Program:
			// The positional text and file, and the -- program, name no option.
		case .Enter:
			result.enter = true
		case .Lines:
			lines, ok := strconv.parse_int(value, 10)
			if !ok || lines < 1 || lines > MAX_LINES {
				return {}, {value, fmt.tprintf("use a row count from 1 to %d", MAX_LINES)}
			}
			result.lines = lines
		case .Tab_Name:
			if value == "" {return {}, {option, "supply a nonempty value"}}
			result.tab_name = value
		case .Workspace:
			if value == "" {return {}, {option, "supply a nonempty value"}}
			result.workspace = value
		case .Command_File:
			if value == "" {return {}, {option, "supply a nonempty value"}}
			result.command_file = value
		case .Text_File:
			if value == "" {return {}, {option, "supply a nonempty value"}}
			result.text_file = value
		case .Scrollback:
			result.scrollback = true
		case .Unwrap:
			result.unwrap = true
		case .Keys:
			result.keys = value
		case .Title:
			result.title = value
		case .Once:
			result.once = true
		case .Items:
			result.items = value
		case .Details:
			result.details = value
		case .Bounds:
			parts, _ := strings.split(value, ",", allocator)
			defer delete(parts, allocator)
			if len(parts) != 4 {return {}, {value, "use four finite numbers: x,y,w,h"}}
			numbers: [4]f32
			for part, n in parts {
				number, valid := strconv.parse_f32(part)
				if !valid || !(number >= -max(f32) && number <= max(f32)) {
					return {}, {value, "use four finite numbers: x,y,w,h"}
				}
				numbers[n] = number
			}
			if numbers[2] <= 0 || numbers[3] <= 0 {return {}, {value, "give positive width and height"}}
			result.bounds = {numbers[0], numbers[1], numbers[2], numbers[3]}
		case .Unit:
			if value != "share" && value != "cells" {return {}, {value, "choose share or cells"}}
			result.unit = value
		case .Beside:
			if value == "" {return {}, {option, "name a pane"}}
			result.beside = value
		case .Cells:
			cells, valid := strconv.parse_int(value, 10)
			if !valid || cells < 1 || cells > MAX_LINES {
				return {}, {value, fmt.tprintf("use a cell count from 1 to %d", MAX_LINES)}
			}
			result.cells = cells
		case .Layout:
			if value == "" {return {}, {option, "supply a JSON layout"}}
			result.layout = value
		case .Float:
		}
	}
	if .Float in command.arguments {
		if .Float in result.given && result.given & {.Direction, .Ratio} != {} {
			return {}, {"--float", "cannot be combined with --direction or --ratio"}
		}
		if .Float not_in result.given && result.given & {.Bounds, .Unit} != {} {
			return {}, {"--float", "use --float with --bounds or --unit"}
		}
	}
	missing := command.required - result.given
	for pair in file_alternatives {
		if pair[1] not_in result.given {continue}
		if pair[0] in result.given {
			file, given := argument_name(pair[1]), argument_name(pair[0])
			return {}, {file, fmt.tprintf("use either %s or %s, not both", file, given)}
		}
		missing -= {pair[0]}
	}
	for argument in Argument {
		if argument in missing {return {}, {argument_name(argument), "supply this required argument"}}
	}
	return result, {}
}

// The command's grammar on one line, such as `pane.send [--pane <pane>] [--enter] <text>`.
@(require_results)
usage :: proc(command: ^Command, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	strings.write_string(&b, command.name)
	strings.write_string(&b, " [--pane <pane>]")
	for argument in Argument {
		if argument not_in command.arguments {continue}
		alternative: Maybe(Argument)
		shown_with_alternative := false
		for pair in file_alternatives {
			if pair[1] in command.arguments && pair[0] in command.arguments {
				if pair[0] == argument {alternative = pair[1]}
				shown_with_alternative ||= pair[1] == argument
			}
		}
		if shown_with_alternative {continue}
		required := argument in command.required
		file, grouped := alternative.?
		strings.write_string(&b, !required ? " [" : (grouped ? " (" : " "))
		argument_write(&b, argument)
		if grouped {
			strings.write_string(&b, " | ")
			argument_write(&b, file)
		}
		if !required {strings.write_byte(&b, ']')} else if grouped {strings.write_byte(&b, ')')}
	}
	return strings.to_string(b)
}

// Reads a command file's text: a UTF-8 JSON array of strings, program first, such as
// `["claude.exe", "--resume", "the prompt"]`. Returns the program line argv.program_line makes of it,
// allocated with allocator, or advice saying what is wrong with the text.
@(require_results)
command_file_parse :: proc(text: string, allocator := context.allocator) -> (line: string, advice: string) {
	if !utf8.valid_string(text) {return "", "not UTF-8 text"}
	// The parser frees a half-read array with the context allocator, so it must be the one parsing.
	context.allocator = allocator
	parser := json.make_parser_from_string(text, .JSON)
	value, parse_error := json.parse_value(&parser)
	defer json.destroy_value(value, allocator)
	if parse_error == .Out_Of_Memory {return "", "not enough memory to read it"}
	_, is_array := value.(json.Array)
	if parse_error != .None || !is_array || parser.curr_token.kind != .EOF {
		return "", `not a JSON array of strings, such as ["program.exe", "argument"]`
	}
	joined, issue, read_error := argv.program_line(value.(json.Array), allocator)
	if read_error != nil {return "", "not enough memory for the program line"}
	switch issue.problem {
	case .None:
		return joined, ""
	case .Empty:
		return "", "the array is empty; name a program first"
	case .Not_String:
		return "", fmt.tprintf("element %d is not a string", issue.index + 1)
	case .Empty_Program:
		return "", "the program, the first element, is empty"
	case .Nul:
		return "", fmt.tprintf("element %d holds a NUL character", issue.index + 1)
	}
	return "", ""
}
