package main

import "aio:pty"
import "aio:settings"
import "core:fmt"
import "core:strings"

// Link Programs: the programs Settings lists to open links with, in its own order, and the command line
// that runs one on a path.

// The Link Programs entries in Settings' order, as indices into app.settings.openers.
@(require_results)
link_programs_ordered :: proc(app: ^App, indices: []int) -> []int {
	return indices[:settings.openers_in_order(&app.settings.openers, indices)]
}

// The Link Programs entry at `index` in settings' order, or none once settings no longer have it.
@(require_results)
link_program :: proc(app: ^App, index: int) -> (^settings.Opener, bool) {
	indices: [settings.OPENER_LIMIT]int
	ordered := link_programs_ordered(app, indices[:])
	if index < 0 || index >= len(ordered) {return nil, false}
	return &app.settings.openers.items[ordered[index]], true
}

// Whether `program` offers itself for links to files, or to folders.
@(require_results)
link_program_offers :: proc(program: ^settings.Opener, folder: bool) -> bool {
	if folder {return settings.Opener_Link.Folders in program.offers}
	return settings.Opener_Link.Files in program.offers
}

// The first Link Programs entry, in Settings' order, that is offered for files: the first program row the
// link menu lists for a file (link_choices, D-088). Nil when none is.
@(require_results)
link_program_for_files :: proc(app: ^App) -> ^settings.Opener {
	indices: [settings.OPENER_LIMIT]int
	for index in link_programs_ordered(app, indices[:]) {
		program := &app.settings.openers.items[index]
		if link_program_offers(program, false) {return program}
	}
	return nil
}

// What running a Link Programs entry on a link did.
Link_Program_Launch :: enum u8 {
	// It starts in a pane, with the command line returned.
	Pane,
	// It started as a window of its own.
	Window,
	// It did not start; a notice has shown.
	Failed,
}

// Runs `program` on `path` from `directory`: as a window of its own when `own_window`, else handing back
// the command line a pane starts it with.
@(require_results)
link_program_launch :: proc(
	app: ^App,
	program: ^settings.Opener,
	path, directory: string,
	own_window: bool,
) -> (
	line: string,
	launch: Link_Program_Launch,
) {
	prepared, ready := link_program_line(app, program, path)
	if !ready {return "", .Failed}
	if !own_window {return prepared, .Pane}
	if app.opener.program == nil || !app.opener.program(prepared, directory) {
		notify(app, .Error, fmt.tprintf("Could not start %s.", program.name))
		return "", .Failed
	}
	return "", .Window
}

// The command line that runs `program` on `path`, in temporary memory, naming its executable by the path
// found for it so nothing searches again. A batch script runs through cmd.exe, which would read some
// characters of a path as commands, so such a path is refused.
@(require_results)
link_program_line :: proc(app: ^App, program: ^settings.Opener, path: string) -> (string, bool) {
	line, err := settings.opener_command_line(program.command, path, context.temp_allocator)
	if err != nil {return "", false}
	resolved, resolve_error := pty.resolve_program(line, context.temp_allocator)
	if resolve_error.kind != .None {
		notify(app, .Error, fmt.tprintf("Could not find the program %s runs.", program.name))
		return "", false
	}
	defer pty.program_destroy(&resolved, context.temp_allocator)
	arguments := pty.command_arguments(line)
	if !resolved.batch {
		explicit, join_error := strings.concatenate({`"`, resolved.path, `" `, arguments}, context.temp_allocator)
		return strings.trim_right_space(explicit), join_error == nil
	}
	if strings.contains_any(path, `%"&|<>^!`) {
		notify(app, .Error, fmt.tprintf("%s cannot open a path containing %% \" & | < > ^ or !.", program.name))
		return "", false
	}
	batch, batch_error := pty.batch_command_line(resolved.path, arguments, context.temp_allocator)
	if batch_error.kind != .None {
		notify(app, .Error, fmt.tprintf("Could not start %s.", program.name))
		return "", false
	}
	return batch, true
}
