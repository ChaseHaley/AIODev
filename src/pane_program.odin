package main

import "aio:agent"
import "aio:argv"
import "aio:events"
import "aio:program_art"
import "aio:procinfo"
import "aio:settings"
import "aio:term"
import "core:slice"
import "core:strings"
import "core:time"

// Which program each pane runs (WORK-272, WORK-279): named by its executable stem, the script a
// launcher runs, or the app a WSL or SSH session reports. Split directories, remembered commands
// and program icons read it.

// A remembered command longer than this is cut; it only reminds the user what ran.
@(private)
PROGRAM_COMMAND_LIMIT :: 240

// Bridges run programs out of Windows' sight, which can only be named by what they report.
@(private, rodata)
program_bridges := [?]string{"wsl", "ssh", "mosh", "mosh-client", "docker", "podman"}

// Programs are polled only while program icons are shown; otherwise each lookup samples a
// snapshot taken at that moment. Retained policy: polling costs a snapshot every interval.
program_polling :: proc(app: ^App) -> bool {
	return app.settings.tabs.program_icons || events.wants(&app.events, .Pane_Process_Changed)
}

// The bundled artwork for an executable stem or reported app key.
program_art_find :: proc(app: ^App, name: string) -> (program_art.Art, bool) {
	return program_art.find(&app.program_art, procinfo.executable_stem(name))
}

// The pane's program as polling sees it; nil while its shell is at the prompt. A program is adopted
// only when a second poll still sees it, so a prompt helper or a short command does not flash its
// icon, while returning to the shell shows at once. Only program_update and program_forget write it.
Program :: union {
	Program_Seen,
	Program_Adopted,
	Program_Changing,
}

// Seen by one poll, with nothing adopted yet.
Program_Seen :: struct {
	id: u32,
}

// The process adopted and its image path; the name icons are looked up by and its bundled artwork;
// whether it is a WSL or SSH bridge, named by what its programs report; how it was started, as a
// reopened pane shows it; and, for a coding agent, what resuming it keeps and the Codex session a
// rollout search found, with when it last searched.
Program_Adopted :: struct {
	id:               u32,
	path:             string,
	name:             string,
	art:              program_art.Art,
	has_art:          bool,
	bridge:           bool,
	command:          string,
	launch:           agent.Launch,
	rollout:          string,
	rollout_searched: time.Tick,
}

// The adopted program stands while the last poll saw another, `id`, for the first time.
Program_Changing :: struct {
	adopted: Program_Adopted,
	id:      u32,
}

// The last poll's choice, adopted or not, so that a split right after a program starts already
// opens in its directory.
program_polled :: proc(entry: ^Session_Entry) -> u32 {
	switch program in entry.program {
	case Program_Seen:
		return program.id
	case Program_Adopted:
		return program.id
	case Program_Changing:
		return program.id
	}
	return 0
}

// The program the pane's icon and remembered command name; nil until one is adopted.
program_adopted :: proc(entry: ^Session_Entry) -> ^Program_Adopted {
	#partial switch &program in entry.program {
	case Program_Adopted:
		return &program
	case Program_Changing:
		return &program.adopted
	}
	return nil
}

// Follows the pane's program to this poll's snapshot; reports whether its icon may change.
program_update :: proc(
	app: ^App,
	entry: ^Session_Entry,
	processes: []procinfo.Process_Info,
	root: u32,
) -> bool {
	previous := program_polled(entry)
	apps := program_reporters(entry)
	index := pane_program_index(app, entry, processes, root, previous)
	if index < 0 {
		if previous != 0 {app_events_process(app, entry, processes, root, -1)}
		// A program seen once never showed, so its end changes nothing drawn or saved.
		if _, seen := entry.program.(Program_Seen); seen {entry.program = nil; return false}
		if !program_forget(entry) {return false}
		layout_state_touch(app)
		return true
	}
	id := processes[index].id
	stem := procinfo.executable_stem(processes[index].executable)
	if previous != id {app_events_process(app, entry, processes, root, index)}
	adopted := false
	switch &program in entry.program {
	case nil:
		entry.program = Program_Seen{id}
		return false
	case Program_Seen:
		if program.id != id {program.id = id; return false}
		entry.program = program_adopt(app, id, root, stem)
		adopted = true
	case Program_Adopted:
		if program.id != id {entry.program = Program_Changing{program, id}; return false}
	case Program_Changing:
		if program.id != id {
			standing := program.adopted
			if standing.id == id {entry.program = standing} else {program.id = id}
			return false
		}
		program_release(&program.adopted)
		entry.program = program_adopt(app, id, root, stem)
		adopted = true
	}
	if adopted {layout_state_touch(app)}
	program := program_adopted(entry)
	if !program.bridge {return adopted}
	// A bridge is named by the first reported app that has an icon, and by itself otherwise.
	name := stem
	for key in apps {
		if program_known(app, key) {name = key; break}
	}
	if strings.equal_fold(name, program.name) {return adopted}
	program_name_set(app, program, name)
	return true
}

// Whether the pane's started process is itself its program, as when `aio pane.split -- claude` runs
// Claude Code in place of a shell: a program known by name (bundled artwork or the user's PNG) that
// is not a known shell. Its own helpers, such as the cmd.exe running a hook, never name the pane. A
// shell, or an unknown program such as a custom shell, has its direct child named instead.
program_at_root :: proc(app: ^App, processes: []procinfo.Process_Info, root: u32) -> bool {
	for p in processes {
		if p.id != root {continue}
		stem := procinfo.executable_stem(p.executable)
		return settings.shell_kind(stem) == .Other && program_known(app, stem)
	}
	return false
}

// A process's program name, how it was started and the arguments it was started with, read now: the
// executable's stem, or the script a launcher runs when it is a known program. `scripted` says the name
// is that script, whose launcher's icon would show Node or cmd. The launch's strings are in `allocator`.
@(private, require_results)
program_reading :: proc(
	app: ^App,
	id, root: u32,
	stem: string,
	allocator := context.allocator,
) -> (
	name: string,
	launch: agent.Launch,
	arguments: []string,
	scripted: bool,
) {
	name = stem
	arguments, _ = procinfo.process_arguments(id, root, context.temp_allocator)
	if procinfo.is_launcher(stem) {
		if script := procinfo.process_script(arguments); program_known(app, script) {
			name, scripted = script, true
		}
	}
	launch = program_launch(app, arguments, stem, allocator)
	return
}

// What a program confirmed by a second poll shows: its image, name and command.
@(private)
program_adopt :: proc(app: ^App, id, root: u32, stem: string) -> (program: Program_Adopted) {
	name, launch, arguments, scripted := program_reading(app, id, root, stem)
	path, ok := procinfo.process_image(id, root)
	if scripted {delete(path); path, ok = "", false}
	program.id, program.path = id, ok ? path : ""
	program_name_set(app, &program, name)
	program.command = program_command(arguments, stem)
	program.launch = launch
	program.bridge = program_listed(program_bridges[:], stem)
	return
}

// The apps the pane's program status names, most important first, in temporary memory.
program_reporters :: proc(entry: ^Session_Entry) -> []string {
	records := slice.clone(entry.statuses, context.temp_allocator)
	slice.sort_by(records, status_before)
	apps := make([dynamic]string, 0, len(records), context.temp_allocator)
	for record in records {if record.app != "" {append(&apps, record.app)}}
	return apps[:]
}

// How the program was started, as someone would type it: the executable's stem, or the script a
// launcher runs, then the remaining arguments, quoted so a Windows command line splits them back.
// Control characters are dropped so the text is safe to write to a terminal. Empty when the arguments
// are unreadable.
program_command :: proc(arguments: []string, stem: string, allocator := context.allocator) -> string {
	name, rest := program_invocation(arguments, stem)
	if name == "" {return ""}
	line, join_error := argv.join_program(name, rest, context.temp_allocator)
	if join_error != nil {return ""}
	return printable_command(line, allocator)
}

// The program's name as someone would type it, and the arguments that follow it, in temporary
// memory: the executable's stem, or the script a launcher runs and the arguments after the script.
// Empty when the arguments are unreadable.
program_invocation :: proc(arguments: []string, stem: string) -> (name: string, rest: []string) {
	if len(arguments) == 0 || stem == "" {return "", nil}
	name = stem
	tokens := make([dynamic]string, 0, len(arguments), context.temp_allocator)
	first := 1
	if procinfo.is_launcher(stem) {
		if script := procinfo.process_script(arguments); script != "" {
			// The argument naming the script; anything after the script in it (cmd's quoted
			// command) is kept.
			for argument, i in arguments[1:] {
				text := strings.trim(argument, "\" ")
				lower := strings.to_lower(text, context.temp_allocator)
				at := strings.index(lower, strings.to_lower(script, context.temp_allocator))
				if at < 0 || argument == "" || argument[0] == '-' {continue}
				name = script
				after := text[at + len(script):]
				if space := strings.index_byte(after, ' '); space >= 0 {
					argv.split(strings.trim_left(after[space:], "\" "), &tokens)
				}
				first = i + 2
				break
			}
		}
	}
	append(&tokens, ..arguments[min(first, len(arguments)):])
	return name, tokens[:]
}

// The text without control characters, cut to PROGRAM_COMMAND_LIMIT bytes, so it can be written
// to a terminal as plain text.
printable_command :: proc(text: string, allocator := context.allocator) -> string {
	return printable_text(text, PROGRAM_COMMAND_LIMIT, allocator, drop_replacement = true)
}

@(private)
program_known :: proc(app: ^App, name: string) -> bool {
	if name == "" {return false}
	if _, found := program_art_find(app, name); found {return true}
	_, found := settings.program_icon_file(&app.settings, name)
	return found
}

@(private)
program_listed :: proc(names: []string, stem: string) -> bool {
	for name in names {if strings.equal_fold(name, stem) {return true}}
	return false
}

@(private)
program_name_set :: proc(app: ^App, program: ^Program_Adopted, name: string) {
	lower := strings.to_lower(name)
	delete(program.name)
	program.name = lower
	program.art, program.has_art = program_art_find(app, lower)
}

@(private)
program_release :: proc(program: ^Program_Adopted) {
	delete(program.path)
	delete(program.name)
	delete(program.command)
	launch_release(&program.launch)
	delete(program.rollout)
}

// Drops the pane's program; reports whether it had one.
program_forget :: proc(entry: ^Session_Entry) -> bool {
	if entry.program == nil {return false}
	if program := program_adopted(entry); program != nil {program_release(program)}
	entry.program = nil
	return true
}

// The pane's running program. Polling already tracks it, including one seen once but not yet
// adopted; without polling it is chosen the same way from the panes' processes read now.
@(private)
pane_program :: proc(app: ^App, entry: ^Session_Entry) -> u32 {
	if program_polling(app) {
		return program_polled(entry)
	}
	processes := session_processes(app)
	if processes == nil {return 0}
	program, _ := pane_running(app, entry, processes)
	return program
}

// The processes to read running programs from when a pane is remembered: nil while polling
// tracks them, otherwise the panes' processes read now, in temporary memory.
pane_processes :: proc(app: ^App) -> []procinfo.Process_Info {
	if program_polling(app) || len(app.sessions) == 0 {return nil}
	return session_processes(app)
}

// The index in `processes` of the program the pane under `root` runs: one a reporting app names at any
// depth, else the shell's direct child. `current` keeps a sibling choice stable; -1 when none runs.
@(private)
pane_program_index :: proc(
	app: ^App,
	entry: ^Session_Entry,
	processes: []procinfo.Process_Info,
	root, current: u32,
) -> int {
	return procinfo.process_program(
		processes, root, program_reporters(entry), current, program_at_root(app, processes, root),
	)
}

// The pane's running program and how it was started, in temporary memory: polling's choice, or the
// one `processes` names; none without either.
pane_running :: proc(
	app: ^App,
	entry: ^Session_Entry,
	processes: []procinfo.Process_Info,
) -> (
	program: u32,
	command: string,
) {
	if program_polling(app) {
		if adopted := program_adopted(entry); adopted != nil {command = adopted.command}
		return program_polled(entry), command
	}
	root := term.process_id(entry.session)
	index := pane_program_index(app, entry, processes, root, 0)
	if index < 0 {return}
	program = processes[index].id
	arguments, _ := procinfo.process_arguments(program, root, context.temp_allocator)
	stem := procinfo.executable_stem(processes[index].executable)
	return program, program_command(arguments, stem, context.temp_allocator)
}
