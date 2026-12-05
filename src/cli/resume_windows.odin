package cli

import "aio:argv"
import "aio:cli_protocol"
import "aio:resume"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import w "core:sys/windows"

RESUME_COMMAND :: "resume"

// AIODev writes a few hundred bytes; anything this large did not come from it.
@(private)
RESUME_FILE_LIMIT :: 64 * 1024

// Why resume_program_find found no program to start.
Program_Problem :: enum u8 {
	None,
	Not_Found,
	// A .bat or .cmd file, which CreateProcess hands to cmd.exe, which would read the arguments as
	// shell text.
	Script,
}

// aio resume, which AIODev types into a restored pane's shell (Program Resume Protocol, OSC 7577): runs
// the command in the file AIODEV_RESUME names, once, as the shell's foreground program. The shell has
// run its profile, so the program gets the user's environment, OSC7577_TOKEN included, which it needs
// to report again. aio finds the program on PATH itself, so no alias, function or builtin replaces it
// and no shell parses an argument. It needs no control pipe.
@(private)
resume_run :: proc(args: []string) -> cli_protocol.Status {
	if len(args) != 0 {
		fmt.eprintln("aio: resume takes no arguments")
		return .Usage
	}
	path, named := os.lookup_env(resume.RESUME_VARIABLE, context.temp_allocator)
	if !named || path == "" {
		fmt.eprintln("aio: this pane has nothing to resume")
		return .Failed
	}
	data, read_problem := resume_file_read(path)
	// The command runs at most once, so a file that stays behind means it does not run at all.
	if remove_error := os.remove(path); remove_error != nil {
		fmt.eprintfln("aio: could not delete %s, so nothing is resumed: %v", path, remove_error)
		return .Failed
	}
	if read_problem != "" {
		fmt.eprintfln("aio: could not read %s: %s", path, read_problem)
		return .Failed
	}
	command, valid := resume.command_decode(data, context.temp_allocator)
	if !valid {
		fmt.eprintfln("aio: %s does not hold a command to resume", path)
		return .Failed
	}
	program := command.argv[0]
	search, _ := os.lookup_env("PATH", context.temp_allocator)
	extensions, _ := os.lookup_env("PATHEXT", context.temp_allocator)
	application, problem := resume_program_find(program, search, extensions, context.temp_allocator)
	switch problem {
	case .None:
	case .Not_Found:
		fmt.eprintfln("aio: could not resume %s: no such program on PATH", program)
		return .Failed
	case .Script:
		fmt.eprintfln(
			"aio: could not resume %s: aio does not run .bat or .cmd files, because cmd.exe would read " +
			"their arguments as commands",
			program,
		)
		return .Failed
	}
	// A working directory the report named matters to the program, so it does not start elsewhere.
	if command.cwd != "" && !os.is_dir(command.cwd) {
		fmt.eprintfln(
			"aio: could not resume %s: its working directory %s no longer exists",
			program,
			command.cwd,
		)
		return .Failed
	}
	application_wide := w.utf8_to_wstring(application, context.temp_allocator)
	text, text_error := argv.join(command.argv, context.temp_allocator)
	if text_error != nil {
		fmt.eprintfln("aio: could not resume %s: out of memory", program)
		return .Failed
	}
	line := w.utf8_to_wstring(text, context.temp_allocator)
	directory: w.wstring
	if command.cwd != "" {directory = w.utf8_to_wstring(command.cwd, context.temp_allocator)}
	if application_wide == nil || line == nil || command.cwd != "" && directory == nil {
		fmt.eprintfln("aio: could not resume %s: out of memory", program)
		return .Failed
	}
	failure := console_run(application_wide, line, directory)
	fmt.eprintfln("aio: could not resume %s: %s", program, win32_reason(failure))
	return .Failed
}

// The program file to start for argv[0] `program`, in `allocator`. A drive-absolute path is used when
// it is a file. A bare name is looked up in the absolute directories of `search`, a PATH value, in
// order, never in the current directory: in each, the name as given when it has an extension, then
// the name with each .com or .exe extension `extensions`, a PATHEXT value, lists, in its order. Other
// PATHEXT extensions name files CreateProcess does not start itself. A .bat or .cmd program is refused.
resume_program_find :: proc(
	program, search, extensions: string,
	allocator := context.allocator,
) -> (
	string,
	Program_Problem,
) {
	extension := filepath.ext(program)
	if strings.equal_fold(extension, ".bat") || strings.equal_fold(extension, ".cmd") {return "", .Script}
	// command_valid allows a colon in argv[0] only as a drive-absolute path's.
	if strings.contains_rune(program, ':') {
		if !os.is_file(program) {return "", .Not_Found}
		return strings.clone(program, allocator), .None
	}
	listed := extensions != "" ? extensions : ".COM;.EXE"
	rest := search
	for entry in strings.split_iterator(&rest, ";") {
		directory := strings.trim(entry, `"`)
		if directory == "" || !filepath.is_abs(directory) {continue}
		if extension != "" {
			if found, ok := program_in(directory, program, "", allocator); ok {return found, .None}
		}
		suffixes := listed
		for suffix in strings.split_iterator(&suffixes, ";") {
			if !strings.equal_fold(suffix, ".exe") && !strings.equal_fold(suffix, ".com") {continue}
			if found, ok := program_in(directory, program, suffix, allocator); ok {return found, .None}
		}
	}
	return "", .Not_Found
}

// `directory`\`name``suffix` in `allocator` when it is a file.
@(private)
program_in :: proc(directory, name, suffix: string, allocator := context.allocator) -> (string, bool) {
	parts := [2]string{directory, strings.concatenate({name, suffix}, context.temp_allocator)}
	candidate, join_error := filepath.join(parts[:], context.temp_allocator)
	if join_error != nil || !os.is_file(candidate) {return "", false}
	return strings.clone(candidate, allocator), true
}

// The resume file's bytes in temporary memory, or why they could not be read. The file is closed on
// return, so it can be deleted.
@(private)
resume_file_read :: proc(path: string) -> ([]u8, string) {
	f, open_error := os.open(path)
	if open_error != nil {return nil, fmt.tprint(open_error)}
	defer os.close(f)
	size, size_error := os.file_size(f)
	if size_error != nil {return nil, fmt.tprint(size_error)}
	if size > RESUME_FILE_LIMIT {return nil, "it is too large"}
	data, read_error := os.read_entire_file_from_file(f, context.temp_allocator)
	if read_error != nil {return nil, fmt.tprint(read_error)}
	return data, ""
}

// The system's text for a Win32 error, with its number, in temporary memory.
@(private)
win32_reason :: proc(code: w.DWORD) -> string {
	buffer: [512]u16
	flags: w.DWORD = w.FORMAT_MESSAGE_FROM_SYSTEM | w.FORMAT_MESSAGE_IGNORE_INSERTS
	length := w.FormatMessageW(flags, nil, code, 0, raw_data(buffer[:]), len(buffer), nil)
	text, convert_error := w.utf16_to_utf8(buffer[:length], context.temp_allocator)
	text = strings.trim_right(text, " \r\n.")
	if length == 0 || convert_error != nil || text == "" {return fmt.tprintf("Win32 error %d", code)}
	return fmt.tprintf("%s (Win32 %d)", text, code)
}
