package turns

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"

// Read-write Git operations for AIODev's Neogit Reborn Git view (WORK-550). Every procedure blocks on git
// and runs on the turn worker thread, never on the UI thread. All returned slices and strings live in the
// caller's arena or allocator.

Git_File :: struct {
	path, old_path: string,
	status:         File_Status,
	untracked:      bool,
	added, removed: int,
}

Git_Stash :: struct {
	ref, message, ago: string,
}

Git_Commit :: struct {
	hash, short_hash, subject, author, ago: string,
}

Git_Branch :: struct {
	name, upstream, worktree: string,
	ahead, behind:            int,
	current, merged:          bool,
}

Git_Status :: struct {
	worktree:   string,
	branch:     string,
	head_short: string,
	upstream:   string,
	ahead:      int,
	behind:     int,
	unstaged:   []Git_File,
	staged:     []Git_File,
	untracked:  []Git_File,
	stashes:    []Git_Stash,
	commits:    []Git_Commit,
	branches:   []Git_Branch,
}

Git_Op :: enum u8 {
	Stage_File,
	Unstage_File,
	Stage_Paths,
	Unstage_Paths,
	Stage_All,
	Unstage_All,
	Discard_File,
	Commit,
	Fetch,
	Pull,
	Push,
	Checkout_Branch,
	Create_Branch,
	Create_Worktree,
	Stash_Push,
	Stash_Pop,
}

Git_Op_Request :: struct {
	op:       Git_Op,
	worktree: string,
	arg1:     string,
	arg2:     string,
	paths:    []string,
	flag1:    bool,
	flag2:    bool,
}

Git_Op_Reply :: struct {
	ok:           bool,
	message:      string,
	new_worktree: string,
}

@(private = "file")
GIT_FIELD_SEP :: "\x1f"

// Reads branch, upstream ahead/behind, staged/unstaged/untracked files with line stats, stashes, recent
// commits and local branches for `worktree` into `allocator` (typically a result arena).
@(require_results)
git_status_read :: proc(
	worktree: string,
	allocator: runtime.Allocator,
	cancel: ^Git_Cancel = nil,
) -> (
	status: Git_Status,
	err: Error,
) {
	status.worktree = git_clone(worktree, allocator) or_return
	git_slashes(status.worktree)

	args := [?]string{"status", "--porcelain=v2", "--branch", "-z", "--untracked-files=all"}
	out := git_run(args[:], {cwd = worktree, cancel = cancel}, context.allocator) or_return
	defer git_output_destroy(&out, context.allocator)
	if out.code != 0 {return {}, git_failure(args[:], out)}

	unstaged := make([dynamic]Git_File, 0, 16, allocator)
	staged := make([dynamic]Git_File, 0, 16, allocator)
	untracked := make([dynamic]Git_File, 0, 16, allocator)
	git_parse_porcelain_v2(string(out.stdout), &status, &unstaged, &staged, &untracked, allocator) or_return

	if len(unstaged) > 0 {git_fill_numstat(worktree, false, unstaged[:], cancel)}
	if len(staged) > 0 {git_fill_numstat(worktree, true, staged[:], cancel)}

	status.unstaged = unstaged[:]
	status.staged = staged[:]
	status.untracked = untracked[:]
	status.stashes = git_read_stashes(worktree, allocator, cancel)
	status.commits = git_read_commits(worktree, 20, allocator, cancel)
	status.branches = git_read_branches(worktree, allocator, cancel)
	return status, .None
}

// Parses `git status --porcelain=v2 --branch -z` output.
@(require_results)
git_parse_porcelain_v2 :: proc(
	text: string,
	status: ^Git_Status,
	unstaged, staged, untracked: ^[dynamic]Git_File,
	allocator: runtime.Allocator,
) -> Error {
	rest := text
	for len(rest) > 0 {
		rec := git_take_record(&rest)
		if len(rec) == 0 {continue}
		switch rec[0] {
		case '#':
			git_parse_branch_header(rec, status, allocator) or_return
		case '?':
			if len(rec) < 3 {continue}
			path := rec[2:]
			if len(path) == 0 || path[len(path) - 1] == '/' {continue}
			cloned := git_clone(path, allocator) or_return
			if _, aerr := append(untracked, Git_File {
				path      = cloned,
				status    = .Added,
				untracked = true,
			}); aerr != nil {return .Out_Of_Memory}
		case '1', '2', 'u':
			if len(rec) < 5 {continue}
			x, y := rec[2], rec[3]
			path, old_path := git_porcelain_paths(rec, &rest)
			if path == "" {continue}
			if x != '.' && x != ' ' {
				cp := git_clone(path, allocator) or_return
				cop := old_path != "" ? (git_clone(old_path, allocator) or_return) : ""
				if _, aerr := append(staged, Git_File {
					path     = cp,
					old_path = cop,
					status   = git_status_code(x),
				}); aerr != nil {return .Out_Of_Memory}
			}
			if y != '.' && y != ' ' {
				cp := git_clone(path, allocator) or_return
				cop := old_path != "" ? (git_clone(old_path, allocator) or_return) : ""
				if _, aerr := append(unstaged, Git_File {
					path     = cp,
					old_path = cop,
					status   = git_status_code(y),
				}); aerr != nil {return .Out_Of_Memory}
			}
		}
	}
	return .None
}

@(private = "file", require_results)
git_parse_branch_header :: proc(rec: string, status: ^Git_Status, allocator: runtime.Allocator) -> Error {
	if strings.has_prefix(rec, "# branch.oid ") {
		oid := rec[len("# branch.oid "):]
		if oid != "(initial)" {
			short := len(oid) > 8 ? oid[:8] : oid
			status.head_short = git_clone(short, allocator) or_return
		}
	} else if strings.has_prefix(rec, "# branch.head ") {
		head := rec[len("# branch.head "):]
		if head != "(detached)" {
			status.branch = git_clone(head, allocator) or_return
		}
	} else if strings.has_prefix(rec, "# branch.upstream ") {
		up := rec[len("# branch.upstream "):]
		status.upstream = git_clone(up, allocator) or_return
	} else if strings.has_prefix(rec, "# branch.ab ") {
		ab := rec[len("# branch.ab "):]
		ahead_s, _, behind_s := strings.partition(ab, " ")
		if strings.has_prefix(ahead_s, "+") {
			status.ahead, _ = strconv.parse_int(ahead_s[1:], 10)
		}
		if strings.has_prefix(behind_s, "-") {
			status.behind, _ = strconv.parse_int(behind_s[1:], 10)
		}
	}
	return .None
}

@(private = "file")
git_porcelain_paths :: proc(rec: string, rest: ^string) -> (path, old_path: string) {
	// Ordinary '1': 8 space-separated fields before path; '2': 9 fields then path + NUL + origPath;
	// Unmerged 'u': 10 fields before path.
	fields := 8
	if rec[0] == '2' {fields = 9}
	if rec[0] == 'u' {fields = 10}
	pos := 0
	seen := 0
	for pos < len(rec) && seen < fields {
		if rec[pos] == ' ' {seen += 1}
		pos += 1
	}
	if seen < fields || pos >= len(rec) {return "", ""}
	path = rec[pos:]
	if rec[0] == '2' {old_path = git_take_record(rest)}
	return path, old_path
}

@(private = "file")
git_status_code :: proc(c: u8) -> File_Status {
	switch c {
	case 'A': return .Added
	case 'D': return .Deleted
	case 'R': return .Renamed
	case 'C': return .Copied
	}
	return .Modified
}

@(private = "file")
git_fill_numstat :: proc(worktree: string, cached: bool, files: []Git_File, cancel: ^Git_Cancel) {
	revs: []string = cached ? {"--cached"} : nil
	out, err := plain_diff(worktree, revs, {"--numstat", "-z", "--"}, context.allocator, cancel)
	if err != .None {return}
	defer git_output_destroy(&out, context.allocator)
	if out.code != 0 {return}
	rest := string(out.stdout)
	for len(rest) > 0 {
		rec := git_take_record(&rest)
		add_s, _, after_add := strings.partition(rec, "\t")
		del_s, ok, path := strings.partition(after_add, "\t")
		if ok == "" {continue}
		if path == "" {
			_ = git_take_record(&rest)
			path = git_take_record(&rest)
		}
		added, _ := strconv.parse_int(add_s, 10)
		removed, _ := strconv.parse_int(del_s, 10)
		for &f in files {
			if f.path == path {
				f.added, f.removed = added, removed
				break
			}
		}
	}
}

@(private = "file")
git_read_stashes :: proc(
	worktree: string,
	allocator: runtime.Allocator,
	cancel: ^Git_Cancel,
) -> []Git_Stash {
	args := [?]string{"stash", "list", "--format=%gd%x1f%gs%x1f%cr"}
	out, err := git_run(args[:], {cwd = worktree, cancel = cancel}, context.allocator)
	if err != .None {return nil}
	defer git_output_destroy(&out, context.allocator)
	if out.code != 0 {return nil}
	list := make([dynamic]Git_Stash, 0, 8, allocator)
	rest := string(out.stdout)
	for line in strings.split_lines_iterator(&rest) {
		if line == "" {continue}
		ref, _, tail := strings.partition(line, GIT_FIELD_SEP)
		msg, _, ago := strings.partition(tail, GIT_FIELD_SEP)
		cr, er1 := git_clone(ref, allocator)
		cm, er2 := git_clone(msg, allocator)
		ca, er3 := git_clone(ago, allocator)
		if er1 != .None || er2 != .None || er3 != .None {break}
		append(&list, Git_Stash{ref = cr, message = cm, ago = ca})
	}
	return list[:]
}

@(private = "file")
git_read_commits :: proc(
	worktree: string,
	limit: int,
	allocator: runtime.Allocator,
	cancel: ^Git_Cancel,
) -> []Git_Commit {
	num_buf: [16]u8
	num := fmt.bprintf(num_buf[:], "%d", limit)
	args := [?]string{"log", "-n", num, "--format=%H%x1f%h%x1f%s%x1f%an%x1f%cr"}
	out, err := git_run(args[:], {cwd = worktree, cancel = cancel}, context.allocator)
	if err != .None {return nil}
	defer git_output_destroy(&out, context.allocator)
	if out.code != 0 {return nil}
	list := make([dynamic]Git_Commit, 0, limit, allocator)
	rest := string(out.stdout)
	for line in strings.split_lines_iterator(&rest) {
		if line == "" {continue}
		hash, _, t1 := strings.partition(line, GIT_FIELD_SEP)
		short, _, t2 := strings.partition(t1, GIT_FIELD_SEP)
		subj, _, t3 := strings.partition(t2, GIT_FIELD_SEP)
		author, _, ago := strings.partition(t3, GIT_FIELD_SEP)
		c1, e1 := git_clone(hash, allocator)
		c2, e2 := git_clone(short, allocator)
		c3, e3 := git_clone(subj, allocator)
		c4, e4 := git_clone(author, allocator)
		c5, e5 := git_clone(ago, allocator)
		if e1 != .None || e2 != .None || e3 != .None || e4 != .None || e5 != .None {break}
		append(&list, Git_Commit{hash = c1, short_hash = c2, subject = c3, author = c4, ago = c5})
	}
	return list[:]
}

@(private = "file")
git_read_branches :: proc(
	worktree: string,
	allocator: runtime.Allocator,
	cancel: ^Git_Cancel,
) -> []Git_Branch {
	fmt_arg := "--format=%(HEAD)%x1f%(refname:short)%x1f%(upstream:short)" +
		"%x1f%(upstream:track)%x1f%(worktreepath)"
	args := [?]string{"for-each-ref", "--count=40", "--sort=-committerdate", fmt_arg, "refs/heads"}
	out, err := git_run(args[:], {cwd = worktree, cancel = cancel}, context.allocator)
	if err != .None {return nil}
	defer git_output_destroy(&out, context.allocator)
	if out.code != 0 {return nil}
	list := make([dynamic]Git_Branch, 0, 16, allocator)
	rest := string(out.stdout)
	for line in strings.split_lines_iterator(&rest) {
		if line == "" {continue}
		head, _, t1 := strings.partition(line, GIT_FIELD_SEP)
		name, _, t2 := strings.partition(t1, GIT_FIELD_SEP)
		up, _, t3 := strings.partition(t2, GIT_FIELD_SEP)
		track, _, wt_path := strings.partition(t3, GIT_FIELD_SEP)
		ahead, behind := git_parse_track(track)
		cn, e1 := git_clone(name, allocator)
		cu, e2 := git_clone(up, allocator)
		cw, e3 := git_clone(wt_path, allocator)
		if e1 != .None || e2 != .None || e3 != .None {break}
		git_slashes(cw)
		append(&list, Git_Branch {
			name     = cn,
			upstream = cu,
			worktree = cw,
			ahead    = ahead,
			behind   = behind,
			current  = head == "*",
		})
	}
	merged_args := [?]string{"branch", "--merged", "--format=%(refname:short)"}
	mout, merr := git_run(merged_args[:], {cwd = worktree, cancel = cancel}, context.allocator)
	if merr == .None {
		defer git_output_destroy(&mout, context.allocator)
		if mout.code == 0 {
			mrest := string(mout.stdout)
			for line in strings.split_lines_iterator(&mrest) {
				for &b in list {
					if b.name == line && !b.current {b.merged = true}
				}
			}
		}
	}
	return list[:]
}

@(private = "file")
git_parse_track :: proc(track: string) -> (ahead, behind: int) {
	// Format examples: "[ahead 2]", "[behind 1]", "[ahead 2, behind 1]", "[gone]"
	s := strings.trim_prefix(strings.trim_suffix(track, "]"), "[")
	for part in strings.split_iterator(&s, ",") {
		p := strings.trim_space(part)
		if strings.has_prefix(p, "ahead ") {
			ahead, _ = strconv.parse_int(p[len("ahead "):], 10)
		} else if strings.has_prefix(p, "behind ") {
			behind, _ = strconv.parse_int(p[len("behind "):], 10)
		}
	}
	return
}

// Returns the unified patch of a single commit `hash` against its first parent (or the empty tree for a
// root commit), with full blob OIDs for syntax highlighting and Neovim diffing.
@(require_results)
diff_commit_patch :: proc(
	worktree, hash: string,
	allocator: runtime.Allocator,
	cancel: ^Git_Cancel = nil,
) -> (
	patch: string,
	err: Error,
) {
	args := [?]string{
		"diff-tree", "--root", "-m", "--first-parent", "-p", "--no-color",
		"--full-index", "-M", "-C", "--histogram", hash,
	}
	out := git_run(args[:], {cwd = worktree, cancel = cancel}, context.allocator) or_return
	defer git_output_destroy(&out, context.allocator)
	if out.code != 0 {return "", git_failure(args[:], out)}
	return git_clone(string(out.stdout), allocator)
}

// Reads a blob named by a git revision spec (such as `HEAD:src/foo.odin` or `:0:src/foo.odin`) from
// `worktree`. Returns "" when the spec does not exist (for example an added file on HEAD).
@(require_results)
git_show_blob :: proc(
	worktree, spec: string,
	allocator: runtime.Allocator,
	cancel: ^Git_Cancel = nil,
) -> (
	text: string,
	err: Error,
) {
	if spec == "" {return "", .None}
	args := [?]string{"show", spec}
	edits := [?]string{"GIT_NO_LAZY_FETCH=1"}
	out := git_run(args[:], {cwd = worktree, env = edits[:], cancel = cancel}, context.allocator) or_return
	defer git_output_destroy(&out, context.allocator)
	if out.code != 0 {return "", .None}
	return git_clone(string(out.stdout), allocator)
}

// Runs a write/sync Git operation in `req.worktree` and returns a concise user-facing status reply.
@(require_results)
git_op_run :: proc(
	req: Git_Op_Request,
	allocator: runtime.Allocator,
	cancel: ^Git_Cancel = nil,
) -> Git_Op_Reply {
	run := Git_Run{cwd = req.worktree, cancel = cancel}
	switch req.op {
	case .Stage_File:
		args := [?]string{"add", "--", req.arg1}
		return git_op_exec(args[:], run, "Staged file", allocator)
	case .Unstage_File:
		args := [?]string{"restore", "--staged", "--", req.arg1}
		reply := git_op_exec(args[:], run, "Unstaged file", allocator)
		if reply.ok {return reply}
		delete(reply.message, allocator)
		// Unborn HEAD fallback (initial commit with no HEAD yet).
		rm_args := [?]string{"rm", "--cached", "--", req.arg1}
		return git_op_exec(rm_args[:], run, "Unstaged file", allocator)
	case .Stage_Paths:
		if len(req.paths) == 0 {return git_op_msg(false, "No files to stage", allocator)}
		args := make([dynamic]string, 0, len(req.paths) + 2, context.temp_allocator)
		append(&args, "add", "--")
		for p in req.paths {append(&args, p)}
		return git_op_exec(args[:], run, "Staged session files", allocator)
	case .Unstage_Paths:
		if len(req.paths) == 0 {return git_op_msg(false, "No files to unstage", allocator)}
		args := make([dynamic]string, 0, len(req.paths) + 3, context.temp_allocator)
		append(&args, "restore", "--staged", "--")
		for p in req.paths {append(&args, p)}
		return git_op_exec(args[:], run, "Unstaged session files", allocator)
	case .Stage_All:
		args := [?]string{"add", "-A"}
		return git_op_exec(args[:], run, "Staged all changes", allocator)
	case .Unstage_All:
		args := [?]string{"reset"}
		return git_op_exec(args[:], run, "Unstaged all changes", allocator)
	case .Discard_File:
		if req.flag1 {
			// Untracked file: remove directly from the worktree.
			full, err := git_join_path(context.temp_allocator, req.worktree, req.arg1)
			if err != .None {return git_op_msg(false, "Out of memory", allocator)}
			if os.remove(full) != nil {return git_op_msg(false, "Could not remove untracked file", allocator)}
			return git_op_msg(true, "Removed untracked file", allocator)
		}
		args := [?]string{"checkout", "--", req.arg1}
		return git_op_exec(args[:], run, "Discarded changes", allocator)
	case .Commit:
		args := make([dynamic]string, 0, 8, context.temp_allocator)
		append(&args, "commit")
		if req.flag1 {append(&args, "--amend")}
		if req.flag2 {append(&args, "--no-verify")}
		if req.arg1 != "" {
			append(&args, "-m", req.arg1)
		} else if req.flag1 {
			append(&args, "--no-edit")
		} else {
			return git_op_msg(false, "Enter a commit message", allocator)
		}
		return git_op_exec(args[:], run, req.flag1 ? "Amended commit" : "Committed staged changes", allocator)
	case .Fetch:
		args := [?]string{"fetch", "--prune"}
		return git_op_exec(args[:], run, "Fetched remotes", allocator)
	case .Pull:
		args := [?]string{"pull"}
		return git_op_exec(args[:], run, "Pulled updates", allocator)
	case .Push:
		args := make([dynamic]string, 0, 3, context.temp_allocator)
		append(&args, "push")
		if req.flag1 {append(&args, "--force-with-lease")}
		return git_op_exec(args[:], run, "Pushed branch", allocator)
	case .Checkout_Branch:
		args := [?]string{"switch", req.arg1}
		return git_op_exec(args[:], run, "Switched branch", allocator)
	case .Create_Branch:
		if req.arg1 == "" {return git_op_msg(false, "Enter a branch name", allocator)}
		args := [?]string{"switch", "-c", req.arg1}
		return git_op_exec(args[:], run, "Created branch", allocator)
	case .Create_Worktree:
		if req.arg1 == "" || req.arg2 == "" {
			return git_op_msg(false, "Enter a branch name for the new worktree", allocator)
		}
		args := [?]string{"worktree", "add", "-b", req.arg1, req.arg2}
		reply := git_op_exec(args[:], run, "Created worktree", allocator)
		if reply.ok {
			wt, err := git_clone(req.arg2, allocator)
			if err == .None {
				git_slashes(wt)
				reply.new_worktree = wt
			}
		}
		return reply
	case .Stash_Push:
		args := make([dynamic]string, 0, 4, context.temp_allocator)
		append(&args, "stash", "push")
		if req.arg1 != "" {append(&args, "-m", req.arg1)}
		return git_op_exec(args[:], run, "Stashed changes", allocator)
	case .Stash_Pop:
		args := [?]string{"stash", "pop", req.arg1}
		return git_op_exec(args[:], run, "Popped stash", allocator)
	}
	return {}
}

@(private = "file")
git_op_msg :: proc(ok: bool, text: string, allocator: runtime.Allocator) -> Git_Op_Reply {
	msg, _ := git_clone(text, allocator)
	return {ok = ok, message = msg}
}

@(private = "file")
git_op_exec :: proc(
	args: []string,
	run: Git_Run,
	ok_text: string,
	allocator: runtime.Allocator,
) -> Git_Op_Reply {
	out, err := git_run(args, run, context.allocator)
	if err != .None {return git_op_msg(false, "Could not run git", allocator)}
	defer git_output_destroy(&out, context.allocator)
	if out.code != 0 {
		detail := strings.trim_space(out.stderr)
		if detail == "" {detail = strings.trim_space(string(out.stdout))}
		if detail == "" {detail = "Git command failed"}
		// Keep the first line concise for a notice toast.
		first, _, _ := strings.partition(detail, "\n")
		return git_op_msg(false, strings.trim_space(first), allocator)
	}
	return git_op_msg(true, ok_text, allocator)
}
