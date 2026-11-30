package turns

import "base:runtime"
import "core:strconv"
import "core:strings"

// File counts for the three plain diff scopes: index changes, worktree changes, and net tracked changes
// from HEAD; plus new files .gitignore does not rule out. A file changed in both index and worktree counts
// once in `changed`, and a change undone in the worktree does not count there.
Status_Counts :: struct {
	staged, unstaged, changed, untracked: int,
}

// Status is a cheap clean gate. Dirty tracked scopes are counted using the same git diff as diff_plain,
// without reading patches: porcelain's XY union can include edits undone relative to HEAD and can
// normalize renames differently. Optional locks and index auto-refresh are off.
@(require_results)
status_counts :: proc(worktree: string, cancel: ^Git_Cancel = nil) -> (counts: Status_Counts, err: Error) {
	args := [?]string{"status", "--porcelain=v1", "-z", "--untracked-files=all"}
	output := git_run(args[:], {cwd = worktree, cancel = cancel}, context.allocator) or_return
	defer git_output_destroy(&output, context.allocator)
	if output.code != 0 {return {}, git_failure(args[:], output)}
	counts = status_count(string(output.stdout))
	if counts.staged > 0 {counts.staged = plain_file_count(worktree, {"--cached"}, cancel) or_return}
	if counts.unstaged > 0 {counts.unstaged = plain_file_count(worktree, nil, cancel) or_return}
	if counts.changed > 0 {
		base := plain_base(worktree, cancel) or_return
		counts.changed = plain_file_count(worktree, {base}, cancel) or_return
	}
	return counts, .None
}

@(private = "file", require_results)
plain_file_count :: proc(
	worktree: string, revisions: []string, cancel: ^Git_Cancel,
) -> (count: int, err: Error) {
	output := plain_diff(
		worktree, revisions, {"--numstat", "-z", "--"}, context.allocator, cancel,
	) or_return
	defer git_output_destroy(&output, context.allocator)
	if output.code != 0 {
		args := [?]string{"diff", "--numstat"}
		return 0, git_failure(args[:], output)
	}
	rest := string(output.stdout)
	for len(rest) > 0 {
		record := git_take_record(&rest)
		_, _, removed_path := strings.partition(record, "\t")
		_, valid, path := strings.partition(removed_path, "\t")
		if valid == "" {continue}
		count += 1
		if path == "" {
			// With -z, a rename has an empty path here and two separate path records.
			_ = git_take_record(&rest)
			_ = git_take_record(&rest)
		}
	}
	return count, .None
}

// Porcelain v1 counts used only to decide which tracked scopes may be dirty. Renames consume their source
// record; a nested repository listed as a directory has no untracked-file patch.
@(require_results)
status_count :: proc(text: string) -> (counts: Status_Counts) {
	rest := text
	for len(rest) > 0 {
		record := git_take_record(&rest)
		if len(record) < 4 || record[2] != ' ' {continue}
		x, y := record[0], record[1]
		if x == 'R' || x == 'C' || y == 'R' || y == 'C' {_ = git_take_record(&rest)}
		switch {
		case x == '!':
		case x == '?':
			if record[len(record) - 1] != '/' {counts.untracked += 1}
		case x == 'U' || y == 'U' || (x == 'A' && y == 'A') || (x == 'D' && y == 'D'):
			counts.changed += 1
			counts.unstaged += 1
		case:
			counts.changed += 1
			if x != ' ' {counts.staged += 1}
			if y != ' ' {counts.unstaged += 1}
		}
	}
	return
}

// A local branch: its short name, when its tip was committed (Unix seconds), and whether it is merged into
// the commit branches_read was given.
Branch :: struct {
	name:   string,
	time:   i64,
	merged: bool,
}

// Every local branch of the repository `directory` is in, each marked when its tip is reachable from `into`
// (none when it is ""). Two git runs; read-only. The names are in `allocator`.
@(require_results)
branches_read :: proc(
	directory: string,
	into: Oid,
	allocator: runtime.Allocator,
	cancel: ^Git_Cancel = nil,
) -> (
	list: []Branch,
	err: Error,
) {
	tips := [?]string{"for-each-ref", "--format=%(committerdate:unix) %(refname)", "refs/heads"}
	output := git_run(tips[:], {cwd = directory, cancel = cancel}, context.allocator) or_return
	defer git_output_destroy(&output, context.allocator)
	if output.code != 0 {return nil, git_failure(tips[:], output)}
	found := make([dynamic]Branch, 0, 16, allocator)
	defer if err != .None {
		for branch in found {delete(branch.name, allocator)}
		delete(found)
	}
	rest := string(output.stdout)
	for line in strings.split_lines_iterator(&rest) {
		stamp, _, ref := strings.partition(line, " ")
		if !strings.has_prefix(ref, "refs/heads/") {continue}
		seconds, _ := strconv.parse_i64(stamp, 10)
		name := git_clone(ref[len("refs/heads/"):], allocator) or_return
		if _, append_error := append(&found, Branch{name = name, time = seconds}); append_error != nil {
			delete(name, allocator)
			return nil, .Out_Of_Memory
		}
	}
	if into == "" {return found[:], .None}
	merged_args := [?]string{"branch", "--merged", into, "--format=%(refname)"}
	merged := git_run(merged_args[:], {cwd = directory, cancel = cancel}, context.allocator) or_return
	defer git_output_destroy(&merged, context.allocator)
	if merged.code != 0 {return nil, git_failure(merged_args[:], merged)}
	rest = string(merged.stdout)
	for line in strings.split_lines_iterator(&rest) {
		name := strings.trim_prefix(line, "refs/heads/")
		for &branch in found {
			if branch.name == name {branch.merged = true}
		}
	}
	return found[:], .None
}
