package cli_test

import "aio:cli"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

@(test)
resume_finds_programs_on_path_without_scripts :: proc(t: ^testing.T) {
	directory, directory_error := os.make_directory_temp("", "aio-resume-*", context.temp_allocator)
	if !testing.expect_value(t, directory_error, nil) {return}
	defer testing.expect_value(t, os.remove_all(directory), nil)
	first := fmt.tprintf(`%s\first`, directory)
	second := fmt.tprintf(`%s\second`, directory)
	for folder in ([?]string{first, second, fmt.tprintf(`%s\tool.exe`, first)}) {
		testing.expect_value(t, os.make_directory(folder), nil)
	}
	files := [?]string {
		fmt.tprintf(`%s\script.cmd`, first),
		fmt.tprintf(`%s\batch.bat`, first),
		fmt.tprintf(`%s\both.cmd`, first),
		fmt.tprintf(`%s\both.exe`, second),
		fmt.tprintf(`%s\order.com`, second),
		fmt.tprintf(`%s\order.exe`, second),
		fmt.tprintf(`%s\tool.exe`, second),
		fmt.tprintf(`%s\shell.ps1`, first),
		fmt.tprintf(`%s\shell.exe`, second),
		fmt.tprintf(`%s\python3.11.exe`, second),
		fmt.tprintf(`%s\given.exe`, second),
		fmt.tprintf(`%s\given.exe.exe`, first),
	}
	for file in files {
		testing.expectf(t, os.write_entire_file(file, []u8{}) == nil, "writing %s", file)
	}
	// A relative entry and an empty one are skipped, and a quoted one is unquoted.
	search := fmt.tprintf(`.;;"%s";%s`, first, second)
	extensions := ".COM;.EXE;.BAT;.CMD;.PS1"
	Case :: struct {
		program: string,
		found:   string,
	}
	cases := [?]Case {
		// .cmd and .bat in PATHEXT are skipped for the .exe in a later folder.
		{"both", fmt.tprintf(`%s\both.exe`, second)},
		// PATHEXT's order decides within a folder.
		{"order", fmt.tprintf(`%s\order.com`, second)},
		// A folder named like the program is not a program.
		{"tool.exe", fmt.tprintf(`%s\tool.exe`, second)},
		// .ps1 files are not started directly, so the search goes on.
		{"shell", fmt.tprintf(`%s\shell.exe`, second)},
		// A name with an extension is tried as given, then with each extension.
		{"python3.11", fmt.tprintf(`%s\python3.11.exe`, second)},
		{"given.exe", fmt.tprintf(`%s\given.exe.exe`, first)},
		{fmt.tprintf(`%s\order.exe`, second), fmt.tprintf(`%s\order.exe`, second)},
	}
	for c in cases {
		found, problem := cli.resume_program_find(c.program, search, extensions, context.temp_allocator)
		// The extension is spelled as PATHEXT spells it, which Windows matches in any case.
		matched := problem == .None && strings.equal_fold(found, c.found)
		testing.expectf(t, matched, "%s: %v %q, not %q", c.program, problem, found, c.found)
	}
	// Without PATHEXT, .com and .exe files are found.
	order, _ := cli.resume_program_find("order", search, "", context.temp_allocator)
	testing.expect(t, strings.equal_fold(order, fmt.tprintf(`%s\order.com`, second)))
	refused := [?]struct {
		program: string,
		problem: cli.Program_Problem,
	} {
		{"script", .Not_Found},
		{"batch", .Not_Found},
		{"script.cmd", .Script},
		{"Batch.BAT", .Script},
		{fmt.tprintf(`%s\script.cmd`, first), .Script},
		{"missing", .Not_Found},
		{fmt.tprintf(`%s\missing.exe`, first), .Not_Found},
		{fmt.tprintf(`%s\tool.exe`, first), .Not_Found},
	}
	for r in refused {
		found, problem := cli.resume_program_find(r.program, search, extensions, context.temp_allocator)
		testing.expectf(t, problem == r.problem && found == "", "%s: %v %q", r.program, problem, found)
	}
	// The current directory is not searched.
	_, unlisted := cli.resume_program_find("order", "", extensions, context.temp_allocator)
	testing.expect_value(t, unlisted, cli.Program_Problem.Not_Found)
}
