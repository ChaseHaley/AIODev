package views

import "cosmos:render"
import tr "aio:turns"
import "core:fmt"
import "core:math"
import "core:strings"
import "cosmos:ui"

// Neogit Reborn Git sidebar & bottom transient command deck inside the Agent changes pane (WORK-550).
// The right side is always the embedded Neovim diff; the left sidebar swaps its change sections to match
// what is being inspected:
//   - Working_Tree: Unstaged changes, Staged changes, Untracked files, Stashes, Recent commits
//   - Commit:       Context back bar, Committed changes (for the chosen commit), Recent commits
//   - Agent_Turns:  Context bar (Stage files / Working tree), Turn changes (for the chosen agent/turns)

Git_Sidebar_Mode :: enum u8 {
	Working_Tree,
	Commit,
	Agent_Turns,
}

Git_Section :: enum u8 {
	Unstaged,
	Staged,
	Untracked,
	Stashes,
	Commits,
	Committed,
	Turn_Changes,
	Notes,
}

Git_Transient :: enum u8 {
	None,
	Commit,
	Branch,
	Worktree,
	Push,
	Stash,
}

Git_Key_Action :: enum u8 {
	Commit,
	Branch,
	Worktree,
	Push,
	Pull,
	Stash,
	Note,
}

Git_Row_Kind :: enum u8 {
	Section_Header,
	Unstaged_File,
	Staged_File,
	Untracked_File,
	Committed_File,
	Turn_File,
	Note,
	Stash,
	Commit,
	Empty,
}

Git_Note_Row :: struct {
	path:        string,
	first, last: i32,
	old:         bool,
	kind:        Changes_Note_Kind,
	label, text: string,
}

// One laid-out row in the Git sidebar. `index` is the section for Section_Header, else the index into the
// matching slice of Git_View_Data.
Git_Row :: struct {
	top, height: f32,
	kind:        Git_Row_Kind,
	index:       int,
	action_rect: render.Rect, // Stage all / Unstage all / + Stash on header, or + / x / Pop on item
	second_rect: render.Rect, // Discard on unstaged / untracked item
}

Git_View_Data :: struct {
	mode:            Git_Sidebar_Mode,
	branch:          string,
	head_short:      string,
	upstream:        string,
	ahead, behind:   int,
	loading:         bool,
	busy:            bool,
	unstaged:        []tr.Git_File,
	staged:          []tr.Git_File,
	untracked:       []tr.Git_File,
	commit_files:    []tr.Git_File,
	turn_files:      []tr.Git_File,
	notes:           []Git_Note_Row,
	stashes:         []tr.Git_Stash,
	commits:         []tr.Git_Commit,
	branches:        []tr.Git_Branch,
	// Active selection in the sidebar.
	selected_kind:   Git_Row_Kind,
	selected_path:   string,
	selected_commit: string,
	// Context banner inside the sidebar when in Commit or Agent_Turns mode.
	context_label:   string,
	// Collapsible section open states.
	sections:        [Git_Section]bool,
	// Open transient popover and its inputs/flags.
	transient:       Git_Transient,
	transient_field: ^ui.Text_Field,
	amend:           bool,
	no_verify:       bool,
	force_lease:     bool,
}

Git_Geometry :: struct {
	sidebar:           render.Rect,
	header:            render.Rect,
	fetch_btn:         render.Rect,
	pull_btn:          render.Rect,
	push_btn:          render.Rect,
	context_bar:       render.Rect,
	context_back_btn:  render.Rect,
	stage_session_btn: render.Rect,
	list:              render.Rect,
	rows:              []Git_Row,
	total:             f32,
	keys_bar:          render.Rect,
	key_btns:          [Git_Key_Action]render.Rect,
	// Floating transient popover above `keys_bar`.
	transient:         render.Rect,
	tr_close:          render.Rect,
	tr_field:          render.Rect,
	tr_flag1:          render.Rect,
	tr_flag2:          render.Rect,
	tr_primary:        render.Rect,
	tr_secondary:      render.Rect,
	tr_tertiary:       render.Rect,
	tr_list:           render.Rect,
	tr_items:          []render.Rect,
}

@(private = "file")
GIT_SIDEBAR_WIDTH :: f32(368)
@(private = "file")
GIT_SIDEBAR_SHARE :: f32(0.40)
@(private = "file")
GIT_SIDEBAR_MIN :: f32(210)
@(private = "file")
GIT_ROW_HEIGHT :: ui.HEIGHT_TOOLBAR
@(private = "file")
GIT_SEC_HEIGHT :: ui.HEIGHT_TOOLBAR
@(private = "file")
GIT_KEYS_HEIGHT :: f32(34)

GIT_KEY_SPECS :: [Git_Key_Action]struct {
	key:   string,
	label: string,
} {
	.Commit   = {"c", "Commit"},
	.Branch   = {"b", "Branch"},
	.Worktree = {"w", "Worktree"},
	.Push     = {"P", "Push"},
	.Pull     = {"F", "Pull"},
	.Stash    = {"z", "Stash"},
	.Note     = {"n", "Note"},
}

@(private = "file")
GIT_SECTION_TITLES :: [Git_Section]string {
	.Unstaged     = "Unstaged changes",
	.Staged       = "Staged changes",
	.Untracked    = "Untracked files",
	.Stashes      = "Stashes",
	.Commits      = "Recent commits",
	.Committed    = "Committed changes",
	.Turn_Changes = "Turn changes",
	.Notes        = "Review notes",
}

// Lays out the Neogit Reborn left sidebar and returns the remaining rectangle for the right Neovim viewport.
@(private)
git_sidebar_place :: proc(
	g: ^Changes_Geometry,
	view: ^Changes_View,
	text: ^ui.Text,
	body: render.Rect,
) -> render.Rect {
	s := g.scale
	rest := body
	if !view.sidebar {return rest}
	width := math.round(min(GIT_SIDEBAR_WIDTH * s, body.width * GIT_SIDEBAR_SHARE))
	if width < GIT_SIDEBAR_MIN * s {return rest}
	side := render.Rect{body.x, body.y, width, body.height}
	rest.x += width
	rest.width -= width

	gg := &g.git
	gg.sidebar = side
	inner_w := max(0, side.width - s)
	y := side.y
	bottom := side.y + side.height

	// Top branch & sync strip
	head_h := min(math.round(CHANGES_ROW_HEIGHT * s), max(0, bottom - y))
	gg.header = {side.x, y, inner_w, head_h}
	y += head_h
	git_header_buttons_place(gg, &view.git, text, s)

	// Mode context strip when viewing a commit or agent turns
	if view.git.mode != .Working_Tree && bottom - y > head_h {
		bar_h := math.round(CHANGES_ROW_HEIGHT * s)
		gg.context_bar = {side.x, y, inner_w, bar_h}
		small := ui.text_styled(text, .Detail)
		btn_h := math.round(ui.HEIGHT_COMPACT * s)
		top := y + math.round((bar_h - btn_h) / 2)
		right := side.x + inner_w - ui.SPACE_2 * s

		back_lbl :: "Working tree"
		bw := math.ceil(ui.text_width(&small, back_lbl) + 2 * ui.SPACE_2 * s)
		gg.context_back_btn = {right - bw, top, bw, btn_h}
		right -= bw + ui.SPACE_1 * s

		if view.git.mode == .Agent_Turns && len(view.git.turn_files) > 0 {
			sw := math.ceil(ui.text_width(&small, "Stage all") + 2 * ui.SPACE_2 * s)
			gg.stage_session_btn = {right - sw, top, sw, btn_h}
		}
		y += bar_h
	}

	// Bottom transient key bar
	keys_h := min(math.round(GIT_KEYS_HEIGHT * s), max(0, bottom - y))
	gg.keys_bar = {side.x, bottom - keys_h, inner_w, keys_h}
	git_keys_place(gg, text, s)

	// Scrollable status sections list
	list_h := max(0, gg.keys_bar.y - y)
	gg.list = {side.x, y, inner_w, list_h}
	git_rows_place(gg, &view.git, text, s)

	// Floating transient popover anchored above keys_bar
	if view.git.transient != .None {
		git_transient_place(gg, view, text, s)
	}
	return rest
}

@(private = "file")
git_header_buttons_place :: proc(gg: ^Git_Geometry, git: ^Git_View_Data, text: ^ui.Text, s: f32) {
	h := gg.header
	if h.width <= 0 || h.height <= 0 {return}
	small := ui.text_styled(text, .Detail)
	btn_h := min(math.round(ui.HEIGHT_COMPACT * s), h.height)
	top := h.y + math.round((h.height - btn_h) / 2)
	gap := ui.SPACE_1 * s
	right := h.x + h.width - ui.SPACE_2 * s

	push_buf, pull_buf: [24]u8
	push_lbl := git.ahead > 0 ? fmt.bprintf(push_buf[:], "Push %d", git.ahead) : "Push"
	pull_lbl := git.behind > 0 ? fmt.bprintf(pull_buf[:], "Pull %d", git.behind) : "Pull"
	pw := math.ceil(ui.text_width(&small, push_lbl) + 2 * ui.SPACE_2 * s)
	gg.push_btn = {right - pw, top, pw, btn_h}
	right -= pw + gap

	plw := math.ceil(ui.text_width(&small, pull_lbl) + 2 * ui.SPACE_2 * s)
	gg.pull_btn = {right - plw, top, plw, btn_h}
	right -= plw + gap

	fw := math.ceil(ui.text_width(&small, "Fetch") + 2 * ui.SPACE_2 * s)
	gg.fetch_btn = {right - fw, top, fw, btn_h}
}

@(private = "file")
git_keys_place :: proc(gg: ^Git_Geometry, text: ^ui.Text, s: f32) {
	bar := gg.keys_bar
	if bar.width <= 0 || bar.height <= 0 {return}
	specs := GIT_KEY_SPECS
	small := ui.text_styled(text, .Detail)
	btn_h := math.round(ui.HEIGHT_COMPACT * s)
	pad_x := ui.SPACE_1 * s
	x0 := bar.x + ui.SPACE_1 * s
	x := x0
	y := bar.y + math.round((bar.height - btn_h) / 2)
	gap := math.round(2 * s)
	right := bar.x + bar.width - ui.SPACE_1 * s
	for spec, act in specs {
		label_w := ui.text_width(&small, spec.key) + ui.SPACE_1 * s + ui.text_width(&small, spec.label)
		w := math.ceil(label_w + 2 * pad_x)
		if x + w > right {break}
		gg.key_btns[act] = {x, y, w, btn_h}
		x += w + gap
	}
}

@(private = "file")
git_rows_place :: proc(gg: ^Git_Geometry, git: ^Git_View_Data, text: ^ui.Text, s: f32) {
	list := gg.list
	if list.width <= 0 {return}
	pad := ui.SPACE_1 * s
	row_w := max(0, list.width - 2 * pad)
	row_h := math.round(GIT_ROW_HEIGHT * s)
	sec_h := math.round(GIT_SEC_HEIGHT * s)
	small := ui.text_styled(text, .Detail)
	act_h := math.round(ui.HEIGHT_COMPACT * s)
	act_btn := math.round(22 * s)

	rows := make([dynamic]Git_Row, 0, 32, context.temp_allocator)
	cursor := pad

	add_sec :: proc(
		rows: ^[dynamic]Git_Row,
		cursor: ^f32,
		sec: Git_Section,
		sec_h, row_w, act_h, s: f32,
		small: ^ui.Text,
		btn_label: string,
	) {
		r := Git_Row{top = cursor^, height = sec_h, kind = .Section_Header, index = int(sec)}
		if btn_label != "" {
			bw := math.ceil(ui.text_width(small, btn_label) + 2 * ui.SPACE_2 * s)
			r.action_rect = {
				row_w - bw - ui.SPACE_1 * s,
				cursor^ + math.round((sec_h - act_h) / 2),
				bw,
				act_h,
			}
		}
		append(rows, r)
		cursor^ += sec_h
	}

	switch git.mode {
	case .Working_Tree:
		// Unstaged
		add_sec(&rows, &cursor, .Unstaged, sec_h, row_w, act_h, s, &small,
			len(git.unstaged) > 0 ? "Stage all" : "")
		if git.sections[.Unstaged] {
			if len(git.unstaged) == 0 {
				append(&rows, Git_Row{top = cursor, height = row_h, kind = .Empty, index = int(Git_Section.Unstaged)})
				cursor += row_h
			} else {
				for _, i in git.unstaged {
					ay := cursor + math.round((row_h - act_btn) / 2)
					r := Git_Row {
						top         = cursor,
						height      = row_h,
						kind        = .Unstaged_File,
						index       = i,
						action_rect = {row_w - act_btn - ui.SPACE_1 * s, ay, act_btn, act_btn},
						second_rect = {row_w - 2 * act_btn - ui.SPACE_2 * s, ay, act_btn, act_btn},
					}
					append(&rows, r)
					cursor += row_h
				}
			}
		}

		// Staged
		add_sec(&rows, &cursor, .Staged, sec_h, row_w, act_h, s, &small,
			len(git.staged) > 0 ? "Unstage all" : "")
		if git.sections[.Staged] {
			if len(git.staged) == 0 {
				append(&rows, Git_Row{top = cursor, height = row_h, kind = .Empty, index = int(Git_Section.Staged)})
				cursor += row_h
			} else {
				for _, i in git.staged {
					ay := cursor + math.round((row_h - act_btn) / 2)
					r := Git_Row {
						top         = cursor,
						height      = row_h,
						kind        = .Staged_File,
						index       = i,
						action_rect = {row_w - act_btn - ui.SPACE_1 * s, ay, act_btn, act_btn},
					}
					append(&rows, r)
					cursor += row_h
				}
			}
		}

		// Untracked
		add_sec(&rows, &cursor, .Untracked, sec_h, row_w, act_h, s, &small, "")
		if git.sections[.Untracked] {
			if len(git.untracked) == 0 {
				append(&rows, Git_Row{top = cursor, height = row_h, kind = .Empty, index = int(Git_Section.Untracked)})
				cursor += row_h
			} else {
				for _, i in git.untracked {
					ay := cursor + math.round((row_h - act_btn) / 2)
					r := Git_Row {
						top         = cursor,
						height      = row_h,
						kind        = .Untracked_File,
						index       = i,
						action_rect = {row_w - act_btn - ui.SPACE_1 * s, ay, act_btn, act_btn},
						second_rect = {row_w - 2 * act_btn - ui.SPACE_2 * s, ay, act_btn, act_btn},
					}
					append(&rows, r)
					cursor += row_h
				}
			}
		}

		// Stashes
		add_sec(&rows, &cursor, .Stashes, sec_h, row_w, act_h, s, &small, "+ Stash")
		if git.sections[.Stashes] {
			if len(git.stashes) == 0 {
				append(&rows, Git_Row{top = cursor, height = row_h, kind = .Empty, index = int(Git_Section.Stashes)})
				cursor += row_h
			} else {
				pop_w := math.ceil(ui.text_width(&small, "Pop") + 2 * ui.SPACE_2 * s)
				for _, i in git.stashes {
					ay := cursor + math.round((row_h - act_h) / 2)
					r := Git_Row {
						top         = cursor,
						height      = row_h,
						kind        = .Stash,
						index       = i,
						action_rect = {row_w - pop_w - ui.SPACE_1 * s, ay, pop_w, act_h},
					}
					append(&rows, r)
					cursor += row_h
				}
			}
		}

		// Recent commits
		add_sec(&rows, &cursor, .Commits, sec_h, row_w, act_h, s, &small, "")
		if git.sections[.Commits] {
			for _, i in git.commits {
				append(&rows, Git_Row{top = cursor, height = row_h, kind = .Commit, index = i})
				cursor += row_h
			}
		}

	case .Commit:
		// Swapped section: Committed changes for the selected commit, plus Recent commits below.
		add_sec(&rows, &cursor, .Committed, sec_h, row_w, act_h, s, &small, "")
		if git.sections[.Committed] {
			if len(git.commit_files) == 0 {
				append(&rows, Git_Row{top = cursor, height = row_h, kind = .Empty, index = int(Git_Section.Committed)})
				cursor += row_h
			} else {
				for _, i in git.commit_files {
					append(&rows, Git_Row{top = cursor, height = row_h, kind = .Committed_File, index = i})
					cursor += row_h
				}
			}
		}
		add_sec(&rows, &cursor, .Commits, sec_h, row_w, act_h, s, &small, "")
		if git.sections[.Commits] {
			for _, i in git.commits {
				append(&rows, Git_Row{top = cursor, height = row_h, kind = .Commit, index = i})
				cursor += row_h
			}
		}

	case .Agent_Turns:
		// Swapped section: Turn changes for the selected agent session / turn range.
		add_sec(&rows, &cursor, .Turn_Changes, sec_h, row_w, act_h, s, &small,
			len(git.turn_files) > 0 ? "Stage all" : "")
		if git.sections[.Turn_Changes] {
			if len(git.turn_files) == 0 {
				append(&rows, Git_Row{top = cursor, height = row_h, kind = .Empty, index = int(Git_Section.Turn_Changes)})
				cursor += row_h
			} else {
				for _, i in git.turn_files {
					ay := cursor + math.round((row_h - act_btn) / 2)
					r := Git_Row {
						top         = cursor,
						height      = row_h,
						kind        = .Turn_File,
						index       = i,
						action_rect = {row_w - act_btn - ui.SPACE_1 * s, ay, act_btn, act_btn},
					}
					append(&rows, r)
					cursor += row_h
				}
			}
		}
	}

	if len(git.notes) > 0 {
		add_sec(&rows, &cursor, .Notes, sec_h, row_w, act_h, s, &small, "+ Note")
		if git.sections[.Notes] {
			for _, i in git.notes {
				ay := cursor + math.round((row_h - act_btn) / 2)
				r := Git_Row {
					top         = cursor,
					height      = row_h,
					kind        = .Note,
					index       = i,
					action_rect = {row_w - act_btn - ui.SPACE_1 * s, ay, act_btn, act_btn},
					second_rect = {row_w - 2 * act_btn - ui.SPACE_2 * s, ay, act_btn, act_btn},
				}
				append(&rows, r)
				cursor += row_h
			}
		}
	}

	cursor += pad
	gg.rows = rows[:]
	gg.total = cursor
}

@(private = "file")
git_transient_place :: proc(gg: ^Git_Geometry, view: ^Changes_View, text: ^ui.Text, s: f32) {
	side := gg.sidebar
	pad := ui.SPACE_3 * s
	w := max(f32(200) * s, side.width - 2 * ui.SPACE_2 * s)
	row_h := math.round(ui.HEIGHT_TOOLBAR * s)
	btn_h := math.round(ui.HEIGHT_COMPACT * s)
	field_h := math.round(ui.HEIGHT_STANDARD * s)
	gap := ui.SPACE_2 * s

	h := pad * 2 + row_h
	list_count := 0
	switch view.git.transient {
	case .None:
		return
	case .Commit:
		h += gap + btn_h + gap + field_h + gap + btn_h
	case .Branch:
		list_count = min(len(view.git.branches), 7)
		h += gap + field_h + (list_count > 0 ? gap + f32(list_count) * row_h : 0)
	case .Worktree:
		list_count = min(len(view.worktree_rows), 7)
		h += gap + field_h + (list_count > 0 ? gap + f32(list_count) * row_h : 0)
	case .Push:
		h += gap + btn_h + gap + btn_h
	case .Stash:
		h += gap + field_h + gap + btn_h
	}
	max_h := max(f32(120) * s, gg.keys_bar.y - gg.header.y - ui.SPACE_2 * s)
	h = min(h, max_h)
	box := render.Rect{side.x + ui.SPACE_2 * s, gg.keys_bar.y - ui.SPACE_1 * s - h, w, h}
	gg.transient = box
	inner_x := box.x + pad
	inner_w := max(0, box.width - 2 * pad)
	y := box.y + pad

	close_sz := math.round(22 * s)
	gg.tr_close = {inner_x + inner_w - close_sz, y + math.round((row_h - close_sz) / 2), close_sz, close_sz}
	y += row_h + gap

	body := ui.text_styled(text, .Body)
	switch view.git.transient {
	case .None:
	case .Commit:
		fw1 := math.ceil(ui.text_width(&body, "Amend") + 2 * ui.SPACE_2 * s)
		fw2 := math.ceil(ui.text_width(&body, "No verify") + 2 * ui.SPACE_2 * s)
		gg.tr_flag1 = {inner_x, y, fw1, btn_h}
		gg.tr_flag2 = {inner_x + fw1 + gap, y, fw2, btn_h}
		y += btn_h + gap
		gg.tr_field = {inner_x, y, inner_w, field_h}
		y += field_h + gap
		pw := math.ceil(ui.text_width(&body, "Commit staged") + 2 * ui.SPACE_3 * s)
		gg.tr_primary = {inner_x + inner_w - pw, y, pw, btn_h}
	case .Branch:
		bw := math.ceil(ui.text_width(&body, "Checkout -b") + 2 * ui.SPACE_2 * s)
		gg.tr_field = {inner_x, y, max(0, inner_w - bw - gap), field_h}
		gg.tr_primary = {inner_x + inner_w - bw, y + math.round((field_h - btn_h) / 2), bw, btn_h}
		y += field_h + gap
		gg.tr_list = {inner_x, y, inner_w, max(0, box.y + box.height - pad - y)}
		items := make([dynamic]render.Rect, 0, list_count, context.temp_allocator)
		for i in 0 ..< list_count {
			iy := y + f32(i) * row_h
			if iy + row_h > gg.tr_list.y + gg.tr_list.height + 1 {break}
			append(&items, render.Rect{inner_x, iy, inner_w, row_h})
		}
		gg.tr_items = items[:]
	case .Worktree:
		bw := math.ceil(ui.text_width(&body, "+ Worktree") + 2 * ui.SPACE_2 * s)
		gg.tr_field = {inner_x, y, max(0, inner_w - bw - gap), field_h}
		gg.tr_primary = {inner_x + inner_w - bw, y + math.round((field_h - btn_h) / 2), bw, btn_h}
		y += field_h + gap
		gg.tr_list = {inner_x, y, inner_w, max(0, box.y + box.height - pad - y)}
		items := make([dynamic]render.Rect, 0, list_count, context.temp_allocator)
		for i in 0 ..< list_count {
			iy := y + f32(i) * row_h
			if iy + row_h > gg.tr_list.y + gg.tr_list.height + 1 {break}
			append(&items, render.Rect{inner_x, iy, inner_w, row_h})
		}
		gg.tr_items = items[:]
	case .Push:
		fw := math.ceil(ui.text_width(&body, "--force-with-lease") + 2 * ui.SPACE_2 * s)
		gg.tr_flag1 = {inner_x, y, fw, btn_h}
		y += btn_h + gap
		third := math.floor((inner_w - 2 * gap) / 3)
		gg.tr_primary = {inner_x, y, third, btn_h}
		gg.tr_secondary = {inner_x + third + gap, y, third, btn_h}
		gg.tr_tertiary = {inner_x + 2 * (third + gap), y, inner_w - 2 * (third + gap), btn_h}
	case .Stash:
		gg.tr_field = {inner_x, y, inner_w, field_h}
		y += field_h + gap
		pw := math.ceil(ui.text_width(&body, "Stash changes") + 2 * ui.SPACE_3 * s)
		gg.tr_primary = {inner_x + inner_w - pw, y, pw, btn_h}
	}
}

changes_git_transient_field_box :: proc(
	g: Changes_Geometry,
	view: ^Changes_View,
	text: ^ui.Text,
) -> (
	box: ui.Field_Box,
	shown: bool,
) {
	if view.git.transient == .None || view.git.transient_field == nil || g.git.tr_field.width <= 0 {return}
	return ui.field_box_standard(view.git.transient_field, text, g.git.tr_field, g.scale), true
}

@(private = "file")
git_list_limit :: proc(g: Changes_Geometry) -> int {
	return max(0, int(math.ceil(g.git.total)) - int(g.git.list.height))
}

changes_git_scrollbar :: proc(
	state: ^Changes_State,
	g: Changes_Geometry,
	bar_state := ui.Scrollbar_State.Collapsed,
) -> (
	bar: ui.Scrollbar,
	visible: bool,
) {
	if g.git.list.height <= 0 {return}
	extent := ui.Scroll_Extent {
		total   = int(math.ceil(g.git.total)),
		visible = int(g.git.list.height),
		offset  = state.git_scroll,
	}
	return ui.scrollbar_layout(g.git.list, extent, bar_state, g.scale)
}

changes_scroll_git :: proc(state: ^Changes_State, g: Changes_Geometry, delta: int) -> bool {
	before := state.git_scroll
	state.git_scroll = clamp(before + delta, 0, git_list_limit(g))
	return state.git_scroll != before
}

changes_git_reveal_selected :: proc(state: ^Changes_State, g: Changes_Geometry, view: ^Changes_View) -> bool {
	if g.git.list.height <= 0 {return false}
	git := &view.git
	for row in g.git.rows {
		matched := false
		#partial switch row.kind {
		case .Unstaged_File:
			matched = git.selected_kind == .Unstaged_File &&
				row.index < len(git.unstaged) && git.unstaged[row.index].path == git.selected_path
		case .Staged_File:
			matched = git.selected_kind == .Staged_File &&
				row.index < len(git.staged) && git.staged[row.index].path == git.selected_path
		case .Untracked_File:
			matched = git.selected_kind == .Untracked_File &&
				row.index < len(git.untracked) && git.untracked[row.index].path == git.selected_path
		case .Committed_File:
			matched = git.selected_kind == .Committed_File &&
				row.index < len(git.commit_files) && git.commit_files[row.index].path == git.selected_path
		case .Turn_File:
			matched = git.selected_kind == .Turn_File &&
				row.index < len(git.turn_files) && git.turn_files[row.index].path == git.selected_path
		}
		if !matched {continue}
		top := int(math.floor(row.top))
		bot := int(math.ceil(row.top + row.height))
		vis := int(g.git.list.height)
		before := state.git_scroll
		if top < before {
			state.git_scroll = top
		} else if bot > before + vis {
			state.git_scroll = bot - vis
		}
		state.git_scroll = clamp(state.git_scroll, 0, git_list_limit(g))
		return state.git_scroll != before
	}
	return false
}

changes_git_page :: proc(
	state: ^Changes_State,
	g: Changes_Geometry,
	x, y: f32,
	side: ui.Scroll_Side,
) -> ui.Scroll_Page {
	bar, visible := changes_git_scrollbar(state, g)
	if !visible {return .Off_Track}
	offset, result := ui.scrollbar_page(bar, x, y, side)
	if result == .Paged {state.git_scroll = offset}
	return result
}

@(private = "file")
git_row_rect :: proc(g: Changes_Geometry, state: ^Changes_State, row: Git_Row) -> render.Rect {
	pad := ui.SPACE_1 * g.scale
	list := g.git.list
	return {list.x + pad, list.y + row.top - f32(state.git_scroll), max(0, list.width - 2 * pad), row.height}
}

@(private = "file")
git_row_subrect :: proc(g: Changes_Geometry, state: ^Changes_State, r: render.Rect) -> render.Rect {
	if r.width <= 0 {return {}}
	pad := ui.SPACE_1 * g.scale
	list := g.git.list
	return {list.x + pad + r.x, list.y + r.y - f32(state.git_scroll), r.width, r.height}
}

@(private)
git_sidebar_hit :: proc(
	g: Changes_Geometry,
	view: ^Changes_View,
	state: ^Changes_State,
	x, y: f32,
) -> (
	hit: Changes_Hit,
	inside: bool,
) {
	gg := g.git
	if view.git.transient != .None && render.rect_contains(gg.transient, x, y) {
		if render.rect_contains(gg.tr_close, x, y) {return {.Git_Transient_Close, 0, 0}, true}
		if render.rect_contains(gg.tr_field, x, y) {return {.Git_Transient_Field, 0, 0}, true}
		if render.rect_contains(gg.tr_flag1, x, y) {return {.Git_Transient_Flag, 0, 0}, true}
		if render.rect_contains(gg.tr_flag2, x, y) {return {.Git_Transient_Flag, 1, 0}, true}
		if render.rect_contains(gg.tr_primary, x, y) {return {.Git_Transient_Action, 0, 0}, true}
		if render.rect_contains(gg.tr_secondary, x, y) {return {.Git_Transient_Action, 1, 0}, true}
		if render.rect_contains(gg.tr_tertiary, x, y) {return {.Git_Transient_Action, 2, 0}, true}
		for item, i in gg.tr_items {
			if render.rect_contains(item, x, y) {return {.Git_Transient_Item, i, 0}, true}
		}
		return {.Git_Transient_Close, -1, 0}, true
	}
	if !render.rect_contains(gg.sidebar, x, y) {return {}, false}
	if render.rect_contains(gg.fetch_btn, x, y) {return {.Git_Header_Button, 0, 0}, true}
	if render.rect_contains(gg.pull_btn, x, y) {return {.Git_Header_Button, 1, 0}, true}
	if render.rect_contains(gg.push_btn, x, y) {return {.Git_Header_Button, 2, 0}, true}
	if render.rect_contains(gg.context_back_btn, x, y) {return {.Git_Commit_Back, 0, 0}, true}
	if render.rect_contains(gg.stage_session_btn, x, y) {return {.Git_Stage_Session, 0, 0}, true}
	for rect, act in gg.key_btns {
		if render.rect_contains(rect, x, y) {return {.Git_Key_Button, int(act), 0}, true}
	}
	if render.rect_contains(gg.list, x, y) {
		if bar, visible := changes_git_scrollbar(state, g); visible && ui.scrollbar_contains(bar, x, y) {
			return {.Git_Scroll, 0, 0}, true
		}
		for row, i in gg.rows {
			rr := git_row_rect(g, state, row)
			if !render.rect_contains(rr, x, y) {continue}
			ar := git_row_subrect(g, state, row.action_rect)
			if ar.width > 0 && render.rect_contains(ar, x, y) {
				return {.Git_Row_Action, i, 0}, true
			}
			sr := git_row_subrect(g, state, row.second_rect)
			if sr.width > 0 && render.rect_contains(sr, x, y) {
				return {.Git_Row_Action, i, 1}, true
			}
			return {.Git_Row, i, 0}, true
		}
	}
	return {}, true
}

@(private)
git_sidebar_draw :: proc(
	list: ^render.Draw_List,
	text: ^ui.Text,
	theme: Theme,
	g: Changes_Geometry,
	view: ^Changes_View,
	state: ^Changes_State,
	pointer: [2]f32,
) -> render.Build_Status {
	gg := g.git
	side := gg.sidebar
	if side.width <= 0 || side.height <= 0 {return .Ok}
	s := g.scale

	ui.draw_rect(list, {rect = {side.x + side.width - s, side.y, s, side.height}, color = theme.border})

	if status := git_header_draw(list, text, theme, g, view, pointer); status != .Ok {return status}
	if status := git_context_bar_draw(list, text, theme, g, view, pointer); status != .Ok {return status}
	if status := git_list_draw(list, text, theme, g, view, state, pointer); status != .Ok {return status}
	if status := git_keys_draw(list, text, theme, g, view, state, pointer); status != .Ok {return status}
	if view.git.transient != .None {
		if status := git_transient_draw(list, text, theme, g, view, state, pointer); status != .Ok {return status}
	}
	return .Ok
}

@(private = "file")
git_header_draw :: proc(
	list: ^render.Draw_List,
	text: ^ui.Text,
	theme: Theme,
	g: Changes_Geometry,
	view: ^Changes_View,
	pointer: [2]f32,
) -> render.Build_Status {
	gg := g.git
	h := gg.header
	if h.width <= 0 || h.height <= 0 {return .Ok}
	s := g.scale
	ui.draw_rect(list, {rect = {h.x, h.y + h.height - s, h.width, s}, color = theme.border})
	strong := ui.text_styled(text, .Strong)
	small := ui.text_styled(text, .Detail)
	git := &view.git

	label := git.branch != "" ? git.branch : (git.head_short != "" ? git.head_short : "Git")
	x := h.x + ui.SPACE_2 * s
	room := max(0, gg.fetch_btn.x - ui.SPACE_1 * s - x)
	if status := ui.draw_fading_text(
		&strong, list, label, x, ui.baseline_in(h.y, h.height, &strong), theme.text, room,
	); status != .Ok {return status}

	push_buf, pull_buf: [24]u8
	push_lbl := git.ahead > 0 ? fmt.bprintf(push_buf[:], "Push %d", git.ahead) : "Push"
	pull_lbl := git.behind > 0 ? fmt.bprintf(pull_buf[:], "Pull %d", git.behind) : "Pull"
	if status := ui.text_button_draw(list, &small, theme, gg.fetch_btn, "Fetch", false, s, pointer);
	   status != .Ok {return status}
	if status := ui.text_button_draw(list, &small, theme, gg.pull_btn, pull_lbl, false, s, pointer);
	   status != .Ok {return status}
	return ui.text_button_draw(list, &small, theme, gg.push_btn, push_lbl, false, s, pointer)
}

@(private = "file")
git_context_bar_draw :: proc(
	list: ^render.Draw_List,
	text: ^ui.Text,
	theme: Theme,
	g: Changes_Geometry,
	view: ^Changes_View,
	pointer: [2]f32,
) -> render.Build_Status {
	bar := g.git.context_bar
	if bar.width <= 0 || bar.height <= 0 {return .Ok}
	s := g.scale
	ui.draw_rect(list, {rect = bar, color = theme.selection})
	ui.draw_rect(list, {rect = {bar.x, bar.y + bar.height - s, bar.width, s}, color = theme.border})
	small := ui.text_styled(text, .Detail)
	x := bar.x + ui.SPACE_2 * s
	right := g.git.stage_session_btn.width > 0 ? g.git.stage_session_btn.x : g.git.context_back_btn.x
	room := max(0, right - ui.SPACE_1 * s - x)
	if status := ui.draw_fading_text(
		&small, list, view.git.context_label, x, ui.baseline_in(bar.y, bar.height, &small), theme.text, room,
	); status != .Ok {return status}
	if g.git.stage_session_btn.width > 0 {
		if status := ui.text_button_draw(
			list, &small, theme, g.git.stage_session_btn, "Stage all", false, s, pointer,
		); status != .Ok {return status}
	}
	return ui.text_button_draw(
		list, &small, theme, g.git.context_back_btn, "Working tree", false, s, pointer,
	)
}

@(private = "file")
git_list_draw :: proc(
	list: ^render.Draw_List,
	text: ^ui.Text,
	theme: Theme,
	g: Changes_Geometry,
	view: ^Changes_View,
	state: ^Changes_State,
	pointer: [2]f32,
) -> render.Build_Status {
	area := g.git.list
	if area.width <= 0 || area.height <= 0 {return .Ok}
	s := g.scale
	state.git_scroll = clamp(state.git_scroll, 0, git_list_limit(g))

	clip, opened := ui.clip_scope_open(list, area)
	if !opened {return .Ok}
	body := ui.text_styled(text, .Body)
	strong := ui.text_styled(text, .Strong)
	small := ui.text_styled(text, .Detail)
	git := &view.git

	for row, i in g.git.rows {
		rr := git_row_rect(g, state, row)
		if rr.y + rr.height <= area.y || rr.y >= area.y + area.height {continue}
		status := git_row_draw(
			list, &body, &strong, &small, theme, g, git, state, row, i, rr, pointer, s,
		)
		if status != .Ok {
			ui.clip_scope_close(list, clip)
			return status
		}
	}
	ui.clip_scope_close(list, clip)

	if track, shown := changes_git_scrollbar(state, g); shown {
		over := render.rect_contains(track.track, pointer.x, pointer.y)
		bar_state := ui.scrollbar_state(over, state.git_bar)
		if bar, drawn := changes_git_scrollbar(state, g, bar_state); drawn {
			ui.scrollbar_draw(list, theme, bar, bar_state)
		}
	}
	return .Ok
}

@(private = "file")
git_row_draw :: proc(
	list: ^render.Draw_List,
	body, strong, small: ^ui.Text,
	theme: Theme,
	g: Changes_Geometry,
	git: ^Git_View_Data,
	state: ^Changes_State,
	row: Git_Row,
	row_index: int,
	rr: render.Rect,
	pointer: [2]f32,
	s: f32,
) -> render.Build_Status {
	pad := ui.SPACE_2 * s
	switch row.kind {
	case .Section_Header:
		sec := Git_Section(row.index)
		open := git.sections[sec]
		hit := Changes_Hit{.Git_Row, row_index, 0}
		if state.hover == hit {
			ui.draw_rect(list, {rect = rr, color = theme.hover, radius = ui.RADIUS_CONTROL * s})
		}
		icon_sz := ui.ICON_INDICATOR * s
		ui.icon_draw(list, open ? .Chevron_Down : .Chevron_Right,
			{rr.x + ui.SPACE_1 * s, rr.y, icon_sz, rr.height}, theme.muted, ui.ICON_INDICATOR, s)
		titles := GIT_SECTION_TITLES
		count := git_section_count(git, sec)
		buf: [48]u8
		title := fmt.bprintf(buf[:], "%s  %d", titles[sec], count)
		tx := rr.x + ui.SPACE_1 * s + icon_sz + ui.SPACE_1 * s
		ar := git_row_subrect(g, state, row.action_rect)
		room := (ar.width > 0 ? ar.x - ui.SPACE_1 * s : rr.x + rr.width - pad) - tx
		if status := ui.draw_fading_text(
			strong, list, title, tx, ui.baseline_in(rr.y, rr.height, strong), theme.text, max(0, room),
		); status != .Ok {return status}
		if ar.width > 0 {
			lbl := "Stage all"
			#partial switch sec {
			case .Staged:  lbl = "Unstage all"
			case .Stashes: lbl = "+ Stash"
			case .Notes:   lbl = "+ Note"
			}
			return ui.text_button_draw(list, small, theme, ar, lbl, false, s, pointer)
		}
		return .Ok

	case .Empty:
		return ui.draw_text(
			small, list, "None", rr.x + ui.SPACE_4 * s, ui.baseline_in(rr.y, rr.height, small), theme.faint,
		)

	case .Unstaged_File, .Staged_File, .Untracked_File, .Committed_File, .Turn_File:
		file := git_row_file(git, row)
		selected := git.selected_kind == row.kind && git.selected_path == file.path
		hit := Changes_Hit{.Git_Row, row_index, 0}
		over_row := state.hover == hit || state.hover == {.Git_Row_Action, row_index, 0} ||
			state.hover == {.Git_Row_Action, row_index, 1}
		nav := ui.Navigation_Row {
			selected = selected,
			hovered  = over_row,
			pressed  = state.press == hit && state.hover == hit,
		}
		_ = ui.navigation_row_surface_draw(list, theme, rr, nav, s, pointer)
		mark, col := git_file_mark(file, theme)
		bx := rr.x + pad
		bw := ui.text_width(small, mark)
		_ = ui.draw_text(small, list, mark, bx, ui.baseline_in(rr.y, rr.height, small), col)

		ar := git_row_subrect(g, state, row.action_rect)
		sr := git_row_subrect(g, state, row.second_rect)
		right := rr.x + rr.width - pad
		if (over_row || selected) && ar.width > 0 {
			ico: ui.Icon = row.kind == .Staged_File ? .Close : .Add
			_ = ui.icon_button_draw(list, theme, ar, ico, 0, 0, s, pointer)
			right = ar.x - ui.SPACE_1 * s
			if sr.width > 0 {
				_ = ui.icon_button_draw(list, theme, sr, .Undo, 0, 0, s, pointer)
				right = sr.x - ui.SPACE_1 * s
			}
		} else if file.added > 0 || file.removed > 0 {
			sbuf: [32]u8
			st := fmt.bprintf(sbuf[:], "+%d -%d", file.added, file.removed)
			sw := ui.text_width(small, st)
			_ = ui.draw_text(small, list, st, right - sw, ui.baseline_in(rr.y, rr.height, small), theme.faint)
			right -= sw + ui.SPACE_2 * s
		}

		name, dir := git_split_path(file.path)
		tx := bx + max(bw, 12 * s) + ui.SPACE_1 * s
		room := max(0, right - tx)
		nw := ui.text_width(body, name)
		if status := ui.draw_fading_text(
			body, list, name, tx, ui.baseline_in(rr.y, rr.height, body), theme.text, room,
		); status != .Ok {return status}
		if dir != "" && nw + ui.SPACE_2 * s < room {
			dx := tx + nw + ui.SPACE_2 * s
			return ui.draw_fading_text(
				small, list, dir, dx, ui.baseline_in(rr.y, rr.height, small), theme.faint, room - (dx - tx),
			)
		}
		return .Ok

	case .Note:
		if row.index < 0 || row.index >= len(git.notes) {return .Ok}
		n := git.notes[row.index]
		hit := Changes_Hit{.Git_Row, row_index, 0}
		over_row := state.hover == hit || state.hover == {.Git_Row_Action, row_index, 0} ||
			state.hover == {.Git_Row_Action, row_index, 1}
		if over_row {
			ui.draw_rect(list, {rect = rr, color = theme.hover, radius = ui.RADIUS_CONTROL * s})
		}
		nbuf: [16]u8
		num := fmt.bprintf(nbuf[:], "#%d", row.index + 1)
		tx := rr.x + pad
		nw := ui.text_width(small, num)
		badge_col := n.kind == .Delete ? theme.error : (n.kind == .Label ? theme.warning : theme.accent)
		_ = ui.draw_text(small, list, num, tx, ui.baseline_in(rr.y, rr.height, small), badge_col)
		tx += nw + ui.SPACE_1 * s

		ar := git_row_subrect(g, state, row.action_rect)
		sr := git_row_subrect(g, state, row.second_rect)
		right := rr.x + rr.width - pad
		if over_row && ar.width > 0 {
			_ = ui.icon_button_draw(list, theme, ar, .Trash, 0, 0, s, pointer)
			right = ar.x - ui.SPACE_1 * s
			if sr.width > 0 {
				_ = ui.icon_button_draw(list, theme, sr, .Pencil, 0, 0, s, pointer)
				right = sr.x - ui.SPACE_1 * s
			}
		}
		name, _ := git_split_path(n.path)
		lbuf: [96]u8
		loc := n.first == n.last ? fmt.bprintf(lbuf[:], "%s:%d", name, n.first) :
			fmt.bprintf(lbuf[:], "%s:%d-%d", name, n.first, n.last)
		lw := ui.text_width(small, loc)
		loc_room := max(0, right - tx)
		_ = ui.draw_fading_text(small, list, loc, tx, ui.baseline_in(rr.y, rr.height, small), theme.muted, loc_room)
		tx += lw + ui.SPACE_2 * s
		if tx < right {
			snippet := n.text
			if nl := strings.index_byte(snippet, '\n'); nl >= 0 {snippet = snippet[:nl]}
			if snippet == "" {snippet = n.kind == .Delete ? "Delete" : n.label}
			by := ui.baseline_in(rr.y, rr.height, body)
			return ui.draw_fading_text(body, list, snippet, tx, by, theme.text, right - tx)
		}
		return .Ok

	case .Stash:
		st := git.stashes[row.index]
		hit := Changes_Hit{.Git_Row, row_index, 0}
		if state.hover == hit || state.hover == {.Git_Row_Action, row_index, 0} {
			ui.draw_rect(list, {rect = rr, color = theme.hover, radius = ui.RADIUS_CONTROL * s})
		}
		ar := git_row_subrect(g, state, row.action_rect)
		tx := rr.x + pad
		room := max(0, (ar.width > 0 ? ar.x - ui.SPACE_1 * s : rr.x + rr.width - pad) - tx)
		buf: [128]u8
		lbl := fmt.bprintf(buf[:], "%s  %s", st.ref, st.message)
		if status := ui.draw_fading_text(
			small, list, lbl, tx, ui.baseline_in(rr.y, rr.height, small), theme.muted, room,
		); status != .Ok {return status}
		if ar.width > 0 {
			return ui.text_button_draw(list, small, theme, ar, "Pop", false, s, pointer)
		}
		return .Ok

	case .Commit:
		c := git.commits[row.index]
		selected := git.mode == .Commit && git.selected_commit == c.hash
		hit := Changes_Hit{.Git_Row, row_index, 0}
		nav := ui.Navigation_Row {
			selected = selected,
			hovered  = state.hover == hit,
			pressed  = state.press == hit && state.hover == hit,
		}
		_ = ui.navigation_row_surface_draw(list, theme, rr, nav, s, pointer)
		tx := rr.x + pad
		hw := ui.text_width(small, c.short_hash)
		_ = ui.draw_text(small, list, c.short_hash, tx, ui.baseline_in(rr.y, rr.height, small), theme.accent)
		aw := ui.text_width(small, c.ago)
		right := rr.x + rr.width - pad
		_ = ui.draw_text(small, list, c.ago, right - aw, ui.baseline_in(rr.y, rr.height, small), theme.faint)
		sx := tx + hw + ui.SPACE_2 * s
		room := max(0, right - aw - ui.SPACE_2 * s - sx)
		return ui.draw_fading_text(
			body, list, c.subject, sx, ui.baseline_in(rr.y, rr.height, body), theme.text, room,
		)
	}
	return .Ok
}

@(private = "file")
git_keys_draw :: proc(
	list: ^render.Draw_List,
	text: ^ui.Text,
	theme: Theme,
	g: Changes_Geometry,
	view: ^Changes_View,
	state: ^Changes_State,
	pointer: [2]f32,
) -> render.Build_Status {
	bar := g.git.keys_bar
	if bar.width <= 0 || bar.height <= 0 {return .Ok}
	s := g.scale
	ui.draw_rect(list, {rect = bar, color = theme.surface})
	ui.draw_rect(list, {rect = {bar.x, bar.y, bar.width, s}, color = theme.border})
	small := ui.text_styled(text, .Detail)
	specs := GIT_KEY_SPECS
	for rect, act in g.git.key_btns {
		if rect.width <= 0 {continue}
		active := git_key_matches_transient(act, view.git.transient)
		hovered := state.hover == {.Git_Key_Button, int(act), 0}
		if active {
			ui.draw_rect(list, {rect = rect, color = theme.selection, radius = ui.RADIUS_CONTROL * s})
		} else if hovered {
			ui.draw_rect(list, {rect = rect, color = theme.hover, radius = ui.RADIUS_CONTROL * s})
		}
		kw := ui.text_width(&small, specs[act].key)
		kx := rect.x + ui.SPACE_1 * s
		by := ui.baseline_in(rect.y, rect.height, &small)
		_ = ui.draw_text(&small, list, specs[act].key, kx, by, theme.accent)
		ink := active || hovered ? theme.text : theme.muted
		if status := ui.draw_text(&small, list, specs[act].label, kx + kw + ui.SPACE_1 * s, by, ink);
		   status != .Ok {return status}
	}
	return .Ok
}

@(private = "file")
git_transient_draw :: proc(
	list: ^render.Draw_List,
	text: ^ui.Text,
	theme: Theme,
	g: Changes_Geometry,
	view: ^Changes_View,
	state: ^Changes_State,
	pointer: [2]f32,
) -> render.Build_Status {
	gg := g.git
	box := gg.transient
	if box.width <= 0 || box.height <= 0 {return .Ok}
	s := g.scale
	if ui.panel_draw(list, ui.popover_panel(box, s), theme) != .None {return .Ok}
	pad := ui.SPACE_3 * s
	strong := ui.text_styled(text, .Strong)
	body := ui.text_styled(text, .Body)
	small := ui.text_styled(text, .Detail)
	git := &view.git

	title := "Commit"
	placeholder := "Commit message…"
	switch git.transient {
	case .None:
	case .Commit:
		title, placeholder = "Commit", "Commit message…"
	case .Branch:
		title, placeholder = "Branch", "New branch name…"
	case .Worktree:
		title, placeholder = "Worktree", "New worktree branch…"
	case .Push:
		title = "Push & sync"
	case .Stash:
		title, placeholder = "Stash", "Optional stash message…"
	}
	row_h := math.round(ui.HEIGHT_TOOLBAR * s)
	_ = ui.draw_text(&strong, list, title, box.x + pad, ui.baseline_in(box.y + pad, row_h, &strong), theme.text)
	_ = ui.icon_button_draw(list, theme, gg.tr_close, .Close, 0, 0, s, pointer)

	if gg.tr_flag1.width > 0 {
		lbl := git.transient == .Push ? "--force-with-lease" : "Amend"
		on := git.transient == .Push ? git.force_lease : git.amend
		git_toggle_pill_draw(list, &body, theme, gg.tr_flag1, lbl, on, s)
	}
	if gg.tr_flag2.width > 0 {
		git_toggle_pill_draw(list, &body, theme, gg.tr_flag2, "No verify", git.no_verify, s)
	}
	if fbox, shown := changes_git_transient_field_box(g, view, text); shown {
		ui.box_draw(list, gg.tr_field, theme, true, s)
		if status := ui.field_box_draw(
			fbox, list, theme, ui.field_box_baseline(fbox), true, placeholder,
		); status != .Ok {return status}
	}

	if gg.tr_primary.width > 0 {
		lbl := "Commit staged"
		switch git.transient {
		case .None:
		case .Commit:
			lbl = git.amend ? "Amend commit" : "Commit staged"
		case .Branch:
			lbl = "Checkout -b"
		case .Worktree:
			lbl = "+ Worktree"
		case .Push:
			lbl = "Push"
		case .Stash:
			lbl = "Stash changes"
		}
		hover, press := changes_lit(state, {.Git_Transient_Action, 0, 0})
		if status := ui.primary_button_draw(
			list, text, theme, gg.tr_primary, lbl, hover, press, false, s, pointer,
		); status != .Ok {return status}
	}
	if gg.tr_secondary.width > 0 {
		if status := ui.text_button_draw(list, &body, theme, gg.tr_secondary, "Pull", false, s, pointer);
		   status != .Ok {return status}
	}
	if gg.tr_tertiary.width > 0 {
		if status := ui.text_button_draw(list, &body, theme, gg.tr_tertiary, "Fetch", false, s, pointer);
		   status != .Ok {return status}
	}

	for item, i in gg.tr_items {
		hit := Changes_Hit{.Git_Transient_Item, i, 0}
		if git.transient == .Branch && i < len(git.branches) {
			b := git.branches[i]
			nav := ui.Navigation_Row{selected = b.current, hovered = state.hover == hit}
			_ = ui.navigation_row_surface_draw(list, theme, item, nav, s, pointer)
			tx := item.x + ui.SPACE_2 * s
			right := item.x + item.width - ui.SPACE_2 * s
			if b.merged {
				mw := ui.text_width(&small, "merged")
				_ = ui.draw_text(&small, list, "merged", right - mw,
					ui.baseline_in(item.y, item.height, &small), theme.faint)
				right -= mw + ui.SPACE_2 * s
			}
			_ = ui.draw_fading_text(
				&body, list, b.name, tx, ui.baseline_in(item.y, item.height, &body), theme.text, max(0, right - tx),
			)
		} else if git.transient == .Worktree && i < len(view.worktree_rows) {
			wt := view.worktree_rows[i]
			nav := ui.Navigation_Row{selected = i == view.worktree_current, hovered = state.hover == hit}
			_ = ui.navigation_row_surface_draw(list, theme, item, nav, s, pointer)
			tx := item.x + ui.SPACE_2 * s
			right := item.x + item.width - ui.SPACE_2 * s
			if wt.files > 0 {
				fbuf: [16]u8
				fl := fmt.bprintf(fbuf[:], "%d", wt.files)
				fw := ui.text_width(&small, fl)
				_ = ui.draw_text(&small, list, fl, right - fw,
					ui.baseline_in(item.y, item.height, &small), theme.warning)
				right -= fw + ui.SPACE_2 * s
			}
			_ = ui.draw_fading_text(
				&body, list, wt.name, tx, ui.baseline_in(item.y, item.height, &body), theme.text, max(0, right - tx),
			)
		}
	}
	return .Ok
}

@(private = "file")
git_toggle_pill_draw :: proc(
	list: ^render.Draw_List,
	body: ^ui.Text,
	theme: Theme,
	rect: render.Rect,
	label: string,
	on: bool,
	s: f32,
) {
	fill := on ? theme.selection : theme.hover
	ui.draw_rect(list, {rect = rect, color = fill, radius = ui.RADIUS_CONTROL * s})
	ink := on ? theme.text : theme.muted
	_ = ui.draw_text(body, list, label, rect.x + ui.SPACE_2 * s, ui.baseline_in(rect.y, rect.height, body), ink)
}

@(private = "file")
git_section_count :: proc(git: ^Git_View_Data, sec: Git_Section) -> int {
	switch sec {
	case .Unstaged:     return len(git.unstaged)
	case .Staged:       return len(git.staged)
	case .Untracked:    return len(git.untracked)
	case .Stashes:      return len(git.stashes)
	case .Commits:      return len(git.commits)
	case .Committed:    return len(git.commit_files)
	case .Turn_Changes: return len(git.turn_files)
	case .Notes:        return len(git.notes)
	}
	return 0
}

@(private = "file")
git_row_file :: proc(git: ^Git_View_Data, row: Git_Row) -> tr.Git_File {
	#partial switch row.kind {
	case .Unstaged_File:  return git.unstaged[row.index]
	case .Staged_File:    return git.staged[row.index]
	case .Untracked_File: return git.untracked[row.index]
	case .Committed_File: return git.commit_files[row.index]
	case .Turn_File:      return git.turn_files[row.index]
	}
	return {}
}

@(private = "file")
git_file_mark :: proc(file: tr.Git_File, theme: Theme) -> (string, render.Color) {
	if file.untracked {return "U", theme.info}
	switch file.status {
	case .Added:    return "A", theme.success
	case .Deleted:  return "D", theme.error
	case .Renamed:  return "R", theme.info
	case .Copied:   return "C", theme.info
	case .Modified: return "M", theme.warning
	}
	return "M", theme.warning
}

@(private = "file")
git_split_path :: proc(path: string) -> (name, dir: string) {
	idx := strings.last_index_byte(path, '/')
	if idx < 0 {return path, ""}
	return path[idx + 1:], path[:idx]
}

@(private = "file")
git_key_matches_transient :: proc(act: Git_Key_Action, tr_kind: Git_Transient) -> bool {
	#partial switch act {
	case .Commit:   return tr_kind == .Commit
	case .Branch:   return tr_kind == .Branch
	case .Worktree: return tr_kind == .Worktree
	case .Push:     return tr_kind == .Push
	case .Stash:    return tr_kind == .Stash
	}
	return false
}
