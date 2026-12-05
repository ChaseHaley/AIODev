package instance

import "base:runtime"
import "core:path/filepath"
import "core:strings"

APP_NAME :: "AIODev"
// The app's command-line flags; launchers build command lines from the same spellings.
FLAG_INSTANCE :: "--instance"
FLAG_DATA_DIR :: "--data-dir"
FLAG_NO_ACTIVATE :: "--no-activate"
// Writes the aio type definitions to a file and exits without opening a window; build.ps1 types runs it.
FLAG_LUA_TYPES :: "--lua-types"
USAGE ::
	"Usage: " + APP_NAME + " [" + FLAG_INSTANCE + " <name>] [" + FLAG_DATA_DIR + " <dir>] [" +
	FLAG_NO_ACTIVATE + "] [" + FLAG_LUA_TYPES + " <file>]"
// A name has 1..MAX_NAME_LENGTH ASCII letters, digits, hyphens or underscores.
MAX_NAME_LENGTH :: 32
// Compose the two-digit bound without runtime formatting or allocation.
@(private)
DECIMAL_DIGITS :: "0123456789"
#assert(MAX_NAME_LENGTH >= 10 && MAX_NAME_LENGTH < 100)
NAME_RULE ::
	"1.." + DECIMAL_DIGITS[MAX_NAME_LENGTH / 10:MAX_NAME_LENGTH / 10 + 1] +
	DECIMAL_DIGITS[MAX_NAME_LENGTH % 10:MAX_NAME_LENGTH % 10 + 1] +
	" ASCII letters, digits, hyphens, or underscores"

// Files an instance keeps in its data directory.
SETTINGS_FILE :: "settings.ini"
LOGS_DIRECTORY :: "logs"
CAPTURES_DIRECTORY :: "captures"
AGENTS_DIRECTORY :: "agent-sessions"
TURNS_DIRECTORY :: "agent-turns"
RESUME_DIRECTORY :: "program-resume"

Options :: struct {
	name:      string,
	data_dir:  string,
	inactive:  bool,
	// Where --lua-types writes the type definitions; empty to run the app.
	lua_types: string,
}

Error :: enum {
	None,
	Out_Of_Memory,
	System,
}

Parse_Error :: enum {
	None,
	Unknown_Argument,
	Missing_Value,
	Repeated_Flag,
	Invalid_Name,
	Empty_Data_Dir,
	Empty_Lua_Types,
}

@(require_results)
valid_name :: proc(name: string) -> bool {
	if len(name) < 1 || len(name) > MAX_NAME_LENGTH {return false}
	for c in transmute([]u8)name {
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '-' || c == '_') {
			return false
		}
	}
	return true
}

@(require_results)
parse :: proc(args: []string) -> (Options, Parse_Error) {
	options: Options
	i := 0
	for i < len(args) {
		switch args[i] {
		case FLAG_INSTANCE:
			if options.name != "" {return {}, .Repeated_Flag}
			value, err := flag_value(args, &i)
			if err != .None {return {}, err}
			if !valid_name(value) {return {}, .Invalid_Name}
			options.name = value
		case FLAG_DATA_DIR:
			if options.data_dir != "" {return {}, .Repeated_Flag}
			value, err := flag_value(args, &i)
			if err != .None {return {}, err}
			if value == "" {return {}, .Empty_Data_Dir}
			options.data_dir = value
		case FLAG_NO_ACTIVATE:
			if options.inactive {return {}, .Repeated_Flag}
			options.inactive = true
		case FLAG_LUA_TYPES:
			if options.lua_types != "" {return {}, .Repeated_Flag}
			value, err := flag_value(args, &i)
			if err != .None {return {}, err}
			if value == "" {return {}, .Empty_Lua_Types}
			options.lua_types = value
		case:
			return {}, .Unknown_Argument
		}
		i += 1
	}
	return options, .None
}

@(private, require_results)
flag_value :: proc(args: []string, index: ^int) -> (string, Parse_Error) {
	index^ += 1
	if index^ == len(args) || strings.has_prefix(args[index^], "--") {
		return "", .Missing_Value
	}
	return args[index^], .None
}

@(require_results)
app_id :: proc(
	options: Options,
	allocator: runtime.Allocator,
) -> (
	string,
	runtime.Allocator_Error,
) {
	if options.name == "" {return strings.clone(APP_NAME, allocator)}
	return strings.concatenate({APP_NAME, ".", options.name}, allocator)
}

// Where an instance keeps its files. An empty field could not be resolved.
Paths :: struct {
	// Machine-local state: --data-dir, else %LOCALAPPDATA%\AIODev.
	local:    string,
	logs:     string,
	log:      string,
	layout:   string,
	// What the everything palette has run, for its frecency order.
	palette:  string,
	// The record each pane's agent session hook writes, one file per pane key.
	agents:   string,
	// What agent turns recorded, the hook inbox and the recording marker; see package turns.
	turns:    string,
	// The commands restored panes' shells are about to resume, one file each; see program_resume.odin.
	resume:   string,
	// <--data-dir>\settings.ini, else the roaming AIODev\settings.ini, which named instances share
	// with the default instance.
	settings: string,
	// Evidence captures; only an instance with --data-dir has them.
	captures: string,
}

// Lays out the instance's files: under --data-dir when set, else machine-local files under
// local_app_data\AIODev and settings under roaming_app_data\AIODev. An empty root leaves the fields
// under it empty.
@(require_results)
paths_resolve :: proc(
	options: Options,
	local_app_data, roaming_app_data: string,
	allocator := context.allocator,
) -> (
	p: Paths,
	err: runtime.Allocator_Error,
) {
	defer if err != nil {paths_destroy(&p, allocator)}
	if options.data_dir != "" {
		p.local = strings.clone(options.data_dir, allocator) or_return
		p.settings = filepath.join({options.data_dir, SETTINGS_FILE}, allocator) or_return
		p.captures = filepath.join({options.data_dir, CAPTURES_DIRECTORY}, allocator) or_return
	} else {
		if local_app_data != "" {
			p.local = filepath.join({local_app_data, APP_NAME}, allocator) or_return
		}
		if roaming_app_data != "" {
			p.settings = strings.concatenate(
				{roaming_app_data, `\`, APP_NAME, `\`, SETTINGS_FILE},
				allocator,
			) or_return
		}
	}
	if p.local == "" {return p, nil}
	p.logs = filepath.join({p.local, LOGS_DIRECTORY}, allocator) or_return
	log_name := instance_file_name("aiodev", ".log", options.name, allocator) or_return
	defer delete(log_name, allocator)
	p.log = filepath.join({p.logs, log_name}, allocator) or_return
	layout_name := instance_file_name("layout", ".json", options.name, allocator) or_return
	defer delete(layout_name, allocator)
	p.layout = filepath.join({p.local, layout_name}, allocator) or_return
	palette_name := instance_file_name("palette", ".json", options.name, allocator) or_return
	defer delete(palette_name, allocator)
	p.palette = filepath.join({p.local, palette_name}, allocator) or_return
	agents_name := instance_file_name(AGENTS_DIRECTORY, "", options.name, allocator) or_return
	defer delete(agents_name, allocator)
	p.agents = filepath.join({p.local, agents_name}, allocator) or_return
	turns_name := instance_file_name(TURNS_DIRECTORY, "", options.name, allocator) or_return
	defer delete(turns_name, allocator)
	p.turns = filepath.join({p.local, turns_name}, allocator) or_return
	resume_name := instance_file_name(RESUME_DIRECTORY, "", options.name, allocator) or_return
	defer delete(resume_name, allocator)
	p.resume = filepath.join({p.local, resume_name}, allocator) or_return
	return p, nil
}

// The file or directory `stem` names, marked with the instance name between stem and extension:
// "layout.json" is "layout.work.json" for --instance work and unchanged for the default instance.
@(private, require_results)
instance_file_name :: proc(
	stem, extension, name: string,
	allocator := context.allocator,
) -> (
	string,
	runtime.Allocator_Error,
) {
	if name == "" {return strings.concatenate({stem, extension}, allocator)}
	return strings.concatenate({stem, ".", name, extension}, allocator)
}

paths_destroy :: proc(p: ^Paths, allocator := context.allocator) {
	delete(p.local, allocator)
	delete(p.logs, allocator)
	delete(p.log, allocator)
	delete(p.layout, allocator)
	delete(p.palette, allocator)
	delete(p.agents, allocator)
	delete(p.turns, allocator)
	delete(p.resume, allocator)
	delete(p.settings, allocator)
	delete(p.captures, allocator)
	p^ = {}
}
