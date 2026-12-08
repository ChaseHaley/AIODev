package turns_test

import "aio:turns"
import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:testing"

@(private = "file")
gui_git_ok :: proc(t: ^testing.T, dir: string, args: ..string) -> bool {
	out, err := turns.git_run(args, {cwd = dir}, context.temp_allocator)
	if !testing.expectf(t, err == .None, "git %v: %v", args, err) {return false}
	return testing.expectf(t, out.code == 0, "git %v exited %d: %s", args, out.code, out.stderr)
}

@(private = "file")
gui_write :: proc(t: ^testing.T, dir, name, text: string) -> bool {
	path := fmt.tprintf("%s/%s", dir, name)
	err := os.write_entire_file(path, transmute([]u8)text)
	return testing.expectf(t, err == nil, "write %s: %v", path, err)
}

@(test)
git_gui_stage_commit_branch_and_stash_roundtrip :: proc(t: ^testing.T) {
	out, ver_err := turns.git_run({"--version"}, {}, context.temp_allocator)
	if ver_err != .None || out.code != 0 {return}

	dir, derr := os.make_directory_temp("", "aio-gitgui-*", context.allocator)
	if !testing.expectf(t, derr == nil, "temp dir: %v", derr) {return}
	defer {
		_ = turns.store_delete_all(dir)
		delete(dir)
	}
	turns.git_slashes(dir)

	if !gui_git_ok(t, dir, "init", "-b", "main") {return}
	if !gui_git_ok(t, dir, "config", "user.name", "Tester") {return}
	if !gui_git_ok(t, dir, "config", "user.email", "tester@example.com") {return}

	if !gui_write(t, dir, "a.txt", "line1\nline2\n") {return}
	if !gui_git_ok(t, dir, "add", "a.txt") {return}
	if !gui_git_ok(t, dir, "commit", "-m", "initial commit") {return}

	if !gui_write(t, dir, "a.txt", "line1\nline2-edited\n") {return}
	if !gui_write(t, dir, "b.txt", "brand new\n") {return}

	arena: virtual.Arena
	_ = virtual.arena_init_growing(&arena)
	defer virtual.arena_destroy(&arena)
	a := virtual.arena_allocator(&arena)

	st, err := turns.git_status_read(dir, a)
	testing.expect_value(t, err, turns.Error.None)
	testing.expect_value(t, st.branch, "main")
	testing.expect_value(t, len(st.unstaged), 1)
	testing.expect_value(t, len(st.staged), 0)
	testing.expect_value(t, len(st.untracked), 1)
	testing.expect_value(t, len(st.commits), 1)
	testing.expect_value(t, len(st.branches), 1)

	blob, berr := turns.git_show_blob(dir, ":0:a.txt", a)
	testing.expect_value(t, berr, turns.Error.None)
	testing.expect_value(t, blob, "line1\nline2\n")

	r1 := turns.git_op_run({op = .Stage_File, worktree = dir, arg1 = "a.txt"}, a)
	testing.expect(t, r1.ok, r1.message)
	st2, err2 := turns.git_status_read(dir, a)
	testing.expect_value(t, err2, turns.Error.None)
	testing.expect_value(t, len(st2.unstaged), 0)
	testing.expect_value(t, len(st2.staged), 1)

	r2 := turns.git_op_run({op = .Commit, worktree = dir, arg1 = "edit a"}, a)
	testing.expect(t, r2.ok, r2.message)
	st3, err3 := turns.git_status_read(dir, a)
	testing.expect_value(t, err3, turns.Error.None)
	testing.expect_value(t, len(st3.staged), 0)
	testing.expect_value(t, len(st3.commits), 2)
	testing.expect_value(t, st3.commits[0].subject, "edit a")

	// Commit diff returns full patch for both root and child commits.
	cpatch, cerr := turns.diff_commit_patch(dir, st3.commits[0].hash, a)
	testing.expect_value(t, cerr, turns.Error.None)
	cdiff, cok := turns.diff_parse(cpatch, a)
	testing.expect(t, cok)
	testing.expect_value(t, len(cdiff.files), 1)
	testing.expect_value(t, cdiff.files[0].new_path, "a.txt")
	testing.expect(t, cdiff.files[0].old_oid != "" && cdiff.files[0].new_oid != "")

	r3 := turns.git_op_run({op = .Create_Branch, worktree = dir, arg1 = "feat/demo"}, a)
	testing.expect(t, r3.ok, r3.message)
	st4, err4 := turns.git_status_read(dir, a)
	testing.expect_value(t, err4, turns.Error.None)
	testing.expect_value(t, st4.branch, "feat/demo")
	testing.expect_value(t, len(st4.branches), 2)

	if !gui_write(t, dir, "a.txt", "stashed edit\n") {return}
	r4 := turns.git_op_run({op = .Stash_Push, worktree = dir, arg1 = "wip stash"}, a)
	testing.expect(t, r4.ok, r4.message)
	st5, err5 := turns.git_status_read(dir, a)
	testing.expect_value(t, err5, turns.Error.None)
	testing.expect_value(t, len(st5.stashes), 1)
	testing.expect_value(t, len(st5.unstaged), 0)

	r5 := turns.git_op_run({op = .Stash_Pop, worktree = dir, arg1 = "stash@{0}"}, a)
	testing.expect(t, r5.ok, r5.message)
	st6, err6 := turns.git_status_read(dir, a)
	testing.expect_value(t, err6, turns.Error.None)
	testing.expect_value(t, len(st6.stashes), 0)
	testing.expect_value(t, len(st6.unstaged), 1)

	r6 := turns.git_op_run({op = .Discard_File, worktree = dir, arg1 = "b.txt", flag1 = true}, a)
	testing.expect(t, r6.ok, r6.message)
	testing.expect(t, !os.exists(fmt.tprintf("%s/b.txt", dir)))
}
