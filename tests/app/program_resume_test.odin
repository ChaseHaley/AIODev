package app_test

import "core:crypto/sha2"
import "core:encoding/base64"
import "core:encoding/json"
import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"
import "core:time"
import app "../../src"
import "aio:commands"
import "cosmos:platform"
import "aio:procinfo"
import "aio:resume"
import "aio:term"

@(private = "file")
invoke :: proc(state: ^app.App, args: ..string) -> app.Outcome {
	invocation, err := commands.parse_invocation(&state.registry, args, context.temp_allocator)
	if err.advice != "" {return {status = .Usage, message = err.advice}}
	return app.command_execute(state, app.Control_Request{caller = 0, origin = .Cli}, invocation)
}

// An OSC 7577 report as a program builds it: the body's mac is SHA-256 of the body, ':' and the token.
@(private = "file")
report :: proc(token: string, pid: u32, argv: []string, cwd: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, "pid=%d:time=%d:argv=", pid, time.to_unix_seconds(time.now()))
	for argument, i in argv {
		if i > 0 {strings.write_byte(&b, ',')}
		strings.write_string(&b, base64.encode(transmute([]u8)argument, allocator = context.temp_allocator))
	}
	fmt.sbprintf(&b, ":cwd=%s", base64.encode(transmute([]u8)cwd, allocator = context.temp_allocator))
	body := strings.to_string(b)
	ctx: sha2.Context_256
	sha2.init_256(&ctx)
	sha2.update(&ctx, transmute([]u8)body)
	sha2.update(&ctx, transmute([]u8)string(":"))
	sha2.update(&ctx, transmute([]u8)token)
	digest: [sha2.DIGEST_SIZE_256]u8
	sha2.final(&ctx, digest[:])
	mac := strings.builder_make(context.temp_allocator)
	for byte in digest {fmt.sbprintf(&mac, "%02x", byte)}
	return fmt.tprintf("\x1b]7577;%s:mac=%s\x1b\\", body, strings.to_string(mac))
}

// Has the pane's cmd print `text` through `type`, so it reaches the terminal as program output.
@(private = "file")
print_through :: proc(t: ^testing.T, state: ^app.App, entry: ^app.Session_Entry, path, text: string) {
	testing.expect_value(t, os.write_entire_file(path, text), nil)
	sent := invoke(state, "pane.send", "--pane", fmt.tprintf("%d", entry.id), "--enter", fmt.tprintf(`type "%s"`, path))
	testing.expectf(t, sent.status == .Ok, "pane.send: %s", sent.message)
}

// What the layout saves for the pane with `key`: the reported command and whether it ran first, or the
// agent resume line.
@(private = "file")
Saved :: struct {
	argv:   []string,
	cwd:    string,
	first:  bool,
	resume: string,
}

@(private = "file")
saved_pane :: proc(t: ^testing.T, state: ^app.App, key: string) -> Saved {
	text, ok := app.layout_state_encode(state, context.temp_allocator)
	if !testing.expect(t, ok) {return {}}
	layout: app.Layout_State
	decode_error := json.unmarshal(transmute([]u8)text, &layout, allocator = context.temp_allocator)
	if !testing.expect_value(t, decode_error, nil) {return {}}
	for workspace in layout.workspaces {
		for tab in workspace.tabs {
			for node in tab.nodes {
				if node.key == key {return {node.resume_argv, node.resume_cwd, node.resume_first, node.resume}}
			}
		}
	}
	testing.expectf(t, false, "no saved pane has key %s", key)
	return {}
}

// Waits until the layout saves a reported command for the pane, ticking the app so it reads reports.
@(private = "file")
saved_report :: proc(t: ^testing.T, state: ^app.App, key: string) -> Saved {
	for start := time.tick_now(); time.tick_since(start) < 15 * time.Second; {
		app.tick(state)
		if saved := saved_pane(t, state, key); len(saved.argv) > 0 {return saved}
		time.sleep(50 * time.Millisecond)
	}
	return {}
}

// The first process below the pane's shell whose executable is `name`, once it appears.
@(private = "file")
child_named :: proc(t: ^testing.T, entry: ^app.Session_Entry, name: string) -> u32 {
	root := term.process_id(entry.session)
	for start := time.tick_now(); time.tick_since(start) < 15 * time.Second; {
		processes, err := procinfo.process_snapshot(context.temp_allocator)
		if err == .None {
			for p in processes {
				if p.parent == root && strings.equal_fold(p.executable, name) {return p.id}
			}
		}
		time.sleep(50 * time.Millisecond)
	}
	testing.expectf(t, false, "%s did not start in the pane", name)
	return 0
}

@(private = "file")
reopened_with_key :: proc(state: ^app.App, key: string) -> ^app.Session_Entry {
	for &candidate in state.sessions {
		if candidate.key == key {return &candidate}
	}
	return nil
}

@(test)
programs_that_report_how_to_resume_come_back :: proc(t: ^testing.T) {
	// App ticks free temporary memory, so strings the test keeps across them live in this arena.
	arena: virtual.Arena
	if !testing.expect_value(t, virtual.arena_init_growing(&arena), nil) {return}
	defer virtual.arena_destroy(&arena)
	keep := virtual.arena_allocator(&arena)
	directory, directory_error := os.make_directory_temp("", "aio-resume-*", keep)
	if !testing.expect_value(t, directory_error, nil) {return}
	defer testing.expect_value(t, os.remove_all(directory), nil)
	fixture, _ := os.get_executable_directory(context.temp_allocator)
	idle, _ := os.read_entire_file(fmt.tprintf("%s/idle-shell.exe", fixture), context.temp_allocator)
	programs := fmt.aprintf(`%s\bin`, directory, allocator = keep)
	testing.expect_value(t, os.make_directory_all(programs), nil)
	// The program that resumes, and an aio that only records it was run, on a PATH holding nothing else
	// but cmd's folder.
	for name in ([?]string{"resumer", "aio"}) {
		testing.expect_value(t, os.write_entire_file(fmt.tprintf(`%s\%s.exe`, programs, name), string(idle)), nil)
	}
	system := os.get_env("SystemRoot", context.temp_allocator)
	previous, had_path := os.lookup_env("PATH", keep)
	testing.expect_value(t, os.set_env("PATH", fmt.tprintf(`%s;%s\System32`, programs, system)), nil)
	defer if had_path {_ = os.set_env("PATH", previous)} else {os.unset_env("PATH")}
	settings := "shell.command = cmd.exe /d\ntabs.program_icons = false\n" +
		"interface.confirm = shell_switch, multiline_paste\ncursor.blink = false\n"
	testing.expect_value(t, os.write_entire_file(fmt.tprintf("%s/settings.ini", directory), settings), nil)
	state := app.App{options = {data_dir = directory, inactive = true}}
	state.app_id = fmt.aprintf("AIODev.Test.ProgramResume.%d", os.get_pid())
	defer app.app_destroy(&state)
	if !testing.expect_value(t, platform.init(&state.platform, state.app_id), platform.Init_Result.Primary) {
		return
	}
	state.platform_ready = true
	if !testing.expect(t, app.app_init(&state)) {return}
	testing.expect(t, state.settings.pane.resume_programs, "resuming programs is on by default")
	delete(state.cli_directory)
	state.cli_directory = strings.clone(programs)
	w := state.windows[0]
	shell := &state.sessions[0]
	shell_key := strings.clone(shell.key, keep)
	app.pane_split(&state, w, .Right, 0.5)
	if !testing.expect_value(t, len(state.sessions), 2) {return}
	job := &state.sessions[1]
	job_key := strings.clone(job.key, keep)
	resumer := fmt.aprintf(`%s\resumer.exe`, programs, allocator = keep)
	argv := []string{resumer, "--resume", "a b", ""}
	report_path := fmt.aprintf(`%s\report.txt`, directory, allocator = keep)

	// The shell gets its own token, never one AIODev inherited.
	token := strings.clone(string(job.session.resume_token[:]), keep)
	testing.expect_value(t, len(token), resume.TOKEN_LENGTH)
	testing.expect(t, token != string(shell.session.resume_token[:]), "each pane has its own token")

	// A process below the shell reports; ping stands in for it, as it reads no input.
	sent := invoke(&state, "pane.send", "--pane", fmt.tprintf("%d", job.id), "--enter", `start "" /b ping -n 120 127.0.0.1`)
	testing.expectf(t, sent.status == .Ok, "pane.send: %s", sent.message)
	owner := child_named(t, job, "PING.EXE")
	if !testing.expect(t, owner != 0) {return}
	// A report signed with another token, or for a process outside the pane, keeps nothing.
	print_through(t, &state, job, report_path, report("wrong-token-wrong-token-0", owner, argv, directory))
	print_through(t, &state, job, report_path, report(token, u32(os.get_pid()), argv, directory))
	for _ in 0 ..< 20 {app.tick(&state); time.sleep(50 * time.Millisecond)}
	testing.expect_value(t, len(saved_pane(t, &state, job_key).argv), 0)
	print_through(t, &state, job, report_path, report(token, owner, argv, directory))
	saved := saved_report(t, &state, job_key)
	testing.expectf(t, len(saved.argv) == 4 && saved.argv[2] == "a b" && saved.argv[3] == "", "saved %v", saved.argv)
	testing.expect_value(t, saved.cwd, directory)
	testing.expect(t, !saved.first, "a program below the shell resumes as a job of it")
	testing.expect_value(t, saved.resume, "")
	state.settings.pane.resume_programs = false
	testing.expect_value(t, len(saved_pane(t, &state, job_key).argv), 0)
	state.settings.pane.resume_programs = true

	// The shell itself reports, as a program the pane started in place of a shell would.
	shell_token := strings.clone(string(shell.session.resume_token[:]), keep)
	shell_pid := term.process_id(shell.session)
	print_through(t, &state, shell, report_path, report(shell_token, shell_pid, argv[:2], directory))
	if !testing.expect(t, saved_report(t, &state, shell_key).first, "the pane's first process resumes as one") {return}

	// Reopened, that pane starts the command in the shell's place, each argument whole.
	closed := invoke(&state, "pane.close", "--pane", fmt.tprintf("%d", shell.id))
	testing.expectf(t, closed.status == .Ok, "pane.close: %s", closed.message)
	app.closed_reopen(&state, w)
	first := reopened_with_key(&state, shell_key)
	if !testing.expect(t, first != nil, "the reopened pane keeps its key") {return}
	root := term.process_id(first.session)
	arguments, _ := procinfo.process_arguments(root, root, context.temp_allocator)
	testing.expectf(t, len(arguments) == 2 && arguments[1] == "--resume", "first process %v", arguments)

	// Reopened, the other pane's shell runs `aio resume`, which reads the command from its file once.
	job = reopened_with_key(&state, job_key)
	closed = invoke(&state, "pane.close", "--pane", fmt.tprintf("%d", job.id))
	testing.expectf(t, closed.status == .Ok, "pane.close: %s", closed.message)
	app.closed_reopen(&state, w)
	job = reopened_with_key(&state, job_key)
	if !testing.expect(t, job != nil, "the reopened pane keeps its key") {return}
	file := strings.clone(job.resume_file, keep)
	if !testing.expect(t, file != "" && filepath.dir(file) == state.paths.resume) {return}
	data, read_error := os.read_entire_file(file, context.temp_allocator)
	testing.expect_value(t, read_error, nil)
	command, decoded := resume.command_decode(data, context.temp_allocator)
	testing.expect(t, decoded && len(command.argv) == 4 && command.argv[2] == "a b" && command.cwd == directory)
	aio := child_named(t, job, "aio.exe")
	aio_arguments, _ := procinfo.process_arguments(aio, term.process_id(job.session), context.temp_allocator)
	testing.expectf(t, len(aio_arguments) == 2 && aio_arguments[1] == "resume", "aio %v", aio_arguments)
	// Until the shell has used the file, a save keeps the command for the next start.
	testing.expect_value(t, len(saved_pane(t, &state, job_key).argv), 4)
	testing.expect_value(t, os.remove(file), nil)
	testing.expect_value(t, len(saved_pane(t, &state, job_key).argv), 0)
}
