package main

import "aio:atomicfile"
import "aio:procinfo"
import "aio:resume"
import "aio:term"
import "core:crypto"
import "core:fmt"
import "core:log"
import "core:os"
import "core:path/filepath"
import "core:time"

// Resuming programs that report how (the Program Resume Protocol, OSC 7577; WORK-706). The terminal
// gives each process a token and passes on only the reports that prove they hold it; here those
// reports become records, kept per owning process while it runs below the pane's first process.
// Saving the layout or recording a close keeps the record of the owner nearest that first process,
// and restoring the pane brings it back: as the pane's first process again when it was one, else as a
// job of the pane's fresh shell, which runs `aio resume` to start it from a file it reads once, so no
// argument is ever typed as shell text. A pane whose program reports nothing still resumes through
// agent_resume.odin's resume line.

// Records a pane keeps; a new owner past this replaces one that has exited, else the oldest.
@(private)
RESUME_RECORD_LIMIT :: 8

// What a pane's shell types to start a restored command; it names nothing the command holds.
@(private)
RESUME_LINE :: "aio resume"

// One owner's latest accepted report.
@(private)
Resume_Record :: struct {
	pid:     u32,
	// When the owner started, which tells it from a later process given the same pid.
	started: time.Time,
	// Steps from the pane's first process down to the owner; 0 when the owner is that process.
	depth:   int,
	// The `time` of the owner's last accepted report, which an earlier report cannot replace.
	time:    i64,
	// The owner sent clear, or its report was rejected: nothing to resume, but its time is kept.
	cleared: bool,
	command: resume.Command,
}

// Whether reports are accepted now. An elevated AIODev accepts none: a program that kept the token
// with fewer rights would otherwise have its command run with an administrator's.
@(private)
program_resume_accepting :: proc(app: ^App) -> bool {
	return app.settings.pane.resume_programs && !procinfo.process_elevated()
}

// Turns the verified reports the pane's process sent into records, and saves the layout when they
// changed, so a crash keeps what the program last reported.
@(private)
program_resume_reports :: proc(app: ^App, entry: ^Session_Entry) {
	reports := term.take_resume_reports(entry.session)
	if reports == nil {return}
	defer term.destroy_resume_reports(reports)
	if !program_resume_accepting(app) {return}
	now := time.to_unix_seconds(time.now())
	root := term.process_id(entry.session)
	changed := false
	for body in reports {
		report, outcome := resume.report_parse(body, now, context.temp_allocator)
		if outcome == .Ignored {continue}
		index := resume_record_find(entry, report.pid)
		if index >= 0 && report.time < entry.resume_records[index].time {continue}
		depth, started, owned := 0, time.Time{}, false
		if outcome == .Accepted {depth, started, owned = resume_owner(root, report.pid)}
		if !owned {
			// A rejected report still means the owner's command changed, so its record goes.
			if index >= 0 {
				record := &entry.resume_records[index]
				resume.command_destroy(&record.command)
				record.command, record.cleared = {}, true
				changed = true
			}
			log.warnf("ignoring a program resume report for process %d of pane %d", report.pid, entry.id)
			continue
		}
		if index < 0 {index = resume_record_add(entry, root)}
		if index < 0 {continue}
		record := &entry.resume_records[index]
		resume.command_destroy(&record.command)
		record^ = {pid = report.pid, started = started, depth = depth, time = report.time, cleared = report.clear}
		if !report.clear {
			command, cloned := resume.command_clone(report.command)
			if cloned {record.command = command} else {record.cleared = true}
		}
		changed = true
	}
	if changed {layout_state_touch(app)}
}

@(private)
resume_record_find :: proc(entry: ^Session_Entry, pid: u32) -> int {
	if pid == 0 {return -1}
	for record, i in entry.resume_records {
		if record.pid == pid {return i}
	}
	return -1
}

// A free record slot, reusing an exited owner's, else the oldest report's, when the pane holds the
// limit; -1 when none can be made.
@(private)
resume_record_add :: proc(entry: ^Session_Entry, root: u32) -> int {
	if len(entry.resume_records) < RESUME_RECORD_LIMIT {
		if _, err := append(&entry.resume_records, Resume_Record{}); err != nil {return -1}
		return len(entry.resume_records) - 1
	}
	oldest := 0
	for record, i in entry.resume_records {
		if !resume_record_running(record, root) {return i}
		if record.time < entry.resume_records[oldest].time {oldest = i}
	}
	return oldest
}

// Whether the record's owner still runs: the same process, not a later one given its pid.
@(private)
resume_record_running :: proc(record: Resume_Record, root: u32) -> bool {
	started, alive := procinfo.process_alive(record.pid, root)
	return alive && started == record.started
}

// How far below the pane's first process `pid` runs, and when it started; false when it is not that
// process or one of its descendants, or has already exited.
@(private)
resume_owner :: proc(root, pid: u32) -> (depth: int, started: time.Time, owned: bool) {
	if root == 0 {return}
	if pid != root {
		roots := [1]u32{root}
		processes, err := procinfo.process_tree(roots[:], context.temp_allocator)
		if err != .None {return}
		parents := make(map[u32]u32, len(processes), context.temp_allocator)
		for p in processes {parents[p.id] = p.parent}
		current := pid
		for current != root {
			parent, found := parents[current]
			if !found || parent == 0 || parent == current || depth > len(processes) {return}
			current = parent
			depth += 1
		}
	}
	started, owned = procinfo.process_alive(pid, root)
	return
}

// The command that brings back what the pane runs, borrowed from the entry, and whether it runs as
// the pane's first process: a restored command its shell has not started yet, else the record of
// the running owner nearest the first process, the latest report breaking a tie.
@(private)
pane_resume_command :: proc(
	app: ^App,
	entry: ^Session_Entry,
) -> (
	command: resume.Command,
	first, found: bool,
) {
	if !app.settings.pane.resume_programs {return}
	if entry.resume_file != "" && os.exists(entry.resume_file) {return entry.resume_pending, false, true}
	root := term.process_id(entry.session)
	best := -1
	for record, i in entry.resume_records {
		if record.cleared {continue}
		if best >= 0 {
			chosen := entry.resume_records[best]
			if record.depth > chosen.depth || record.depth == chosen.depth && record.time <= chosen.time {continue}
		}
		if !resume_record_running(record, root) {continue}
		best = i
	}
	if best < 0 {return}
	record := entry.resume_records[best]
	return record.command, record.depth == 0, true
}

// The saved command a restored pane resumes, in temporary memory; false when resuming programs is
// off, the layout holds none or one AIODev could not have accepted, or its directory is gone, which
// the program said matters to it.
@(private)
saved_resume_command :: proc(app: ^App, saved: ^Saved_Node) -> (resume.Command, bool) {
	if !app.settings.pane.resume_programs || len(saved.resume_argv) == 0 {return {}, false}
	command := resume.Command{saved.resume_argv, saved.resume_cwd}
	if !resume.command_valid(command) {
		log.warn("ignoring a saved program resume command that AIODev did not write")
		return {}, false
	}
	if command.cwd != "" {
		if _, refused := local_launch_directory(command.cwd); refused {return {}, false}
	}
	return command, true
}

// Writes the command a restored shell is to start to a new file `aio resume` reads once; the owned
// path, or "" when it could not be written.
@(private)
resume_file_write :: proc(app: ^App, command: resume.Command) -> string {
	if app.paths.resume == "" || app.cli_directory == "" {return ""}
	if err := os.make_directory_all(app.paths.resume); err != nil && err != .Exist {
		log.errorf("creating the program resume folder failed: %v", err)
		return ""
	}
	text, encoded := resume.command_encode(command, context.temp_allocator)
	if !encoded {return ""}
	random: [16]u8
	crypto.rand_bytes(random[:])
	name := fmt.tprintf("%x.json", random[:])
	path, join_error := filepath.join({app.paths.resume, name})
	if join_error != nil {return ""}
	if !atomicfile.replace_logged(path, text) {
		delete(path)
		return ""
	}
	return path
}

// Brings back a restored pane's command as a job of its fresh shell: the shell learns the file from
// RESUME_VARIABLE and runs `aio resume` once its prompt is up. `file` becomes the entry's.
@(private)
pane_resume_program :: proc(entry: ^Session_Entry, file: string, command: resume.Command) {
	entry.resume_file = file
	pending, cloned := resume.command_clone(command)
	if cloned {entry.resume_pending = pending}
	if outcome := pane_send(entry, RESUME_LINE, true); outcome.status != .Ok {
		log.errorf("typing the program resume line failed: %s", outcome.message)
	}
}

// Forgets the pane's records and any restored command its shell has not started, as a new process
// in the pane, or closing it, makes them meaningless.
@(private)
program_resume_forget :: proc(entry: ^Session_Entry) {
	for &record in entry.resume_records {resume.command_destroy(&record.command)}
	clear(&entry.resume_records)
	resume.command_destroy(&entry.resume_pending)
	if entry.resume_file != "" {
		if err := os.remove(entry.resume_file); err != nil && err != .Not_Exist {
			log.errorf("removing the program resume file %s failed: %v", entry.resume_file, err)
		}
		delete(entry.resume_file)
		entry.resume_file = ""
	}
}

// Removes the files of commands from an earlier run that no restored pane holds, once startup has
// restored the layout; the layout still names any command a shell had not started.
program_resume_prune :: proc(app: ^App) {
	if app.paths.resume == "" || !os.is_dir(app.paths.resume) {return}
	files, err := os.read_all_directory_by_path(app.paths.resume, context.temp_allocator)
	if err != nil {
		log.errorf("listing the program resume files failed: %v", err)
		return
	}
	for file in files {
		held := false
		for &entry in app.sessions {
			if entry.resume_file != "" && filepath.base(entry.resume_file) == file.name {held = true; break}
		}
		if held {continue}
		if remove_error := os.remove(file.fullpath); remove_error != nil {
			log.errorf("removing the program resume file %s failed: %v", file.name, remove_error)
		}
	}
}
