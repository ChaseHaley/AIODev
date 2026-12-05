package views

import "cosmos:render"
import "core:fmt"
import "core:math"
import "cosmos:ui"

// A git scope's right column in the panel (D-115): Follow the agent pinned first, a search over the
// worktrees, then the worktrees with changes for the scope, those active this week and the rest folded under
// Other worktrees, scrolled with the shared scrollbar. A search lists its matches flat.

CHANGES_WORKTREE_FOLLOW :: "Follow the agent"
@(private = "file")
WORKTREE_PLACEHOLDER :: "Search worktrees"
@(private = "file")
WORKTREE_NO_MATCH :: "No worktree matches"
@(private = "file")
WORKTREE_WEEK :: "Active this week"
@(private = "file")
WORKTREE_OTHER :: "Other worktrees"
@(private = "file")
WORKTREE_MERGED :: "merged"
@(private = "file")
WORKTREE_GAP :: f32(10)
@(private = "file")
WORKTREE_TAG_PAD :: f32(5)

Changes_Worktree_Group :: enum u8 {
	Changes,
	Week,
	Other,
}

// One worktree as the list shows it; its strings are borrowed from the pane's model.
Changes_Worktree_Row :: struct {
	// Its branch or "detached at <commit>"; its folder when that says more than the branch, else ""; when it
	// was last active ("12m", "Thu", "Nov 17"), "" for never.
	name, folder, ago: string,
	// Its files for the scope shown, -1 until counted.
	files:             int,
	merged:            bool,
	group:             Changes_Worktree_Group,
}

Changes_Worktree_Item_Kind :: enum u8 {
	Caption,
	Row,
	Other,
}

// What the worktree list holds, top to bottom in its scrolled content: a group caption, a worktree's row
// (`listed` is its place in view.worktree_list, -1 for the rest) or the Other worktrees fold.
Changes_Worktree_Item :: struct {
	top, height: f32,
	kind:        Changes_Worktree_Item_Kind,
	listed:      int,
	caption:     string,
}

@(private = "file")
worktrees_searching :: proc(view: ^Changes_View) -> bool {
	return view.worktree_search != nil && len(view.worktree_search.bytes) > 0
}

// "With uncommitted changes": the caption of the worktrees with files for the scope, in temporary memory.
@(private = "file")
changes_caption :: proc(scope: Changes_Scope) -> string {
	word := "uncommitted"
	switch scope {
	case .Staged:
		word = "staged"
	case .Unstaged:
		word = "unstaged"
	case .Agent, .Repository, .Uncommitted:
	}
	return fmt.tprintf("With %s changes", word)
}

// Places Follow the agent, the search field and the list between `y` and `bottom`, `inner` wide from
// `left`. Nothing is placed where Follow the agent does not fit, and no list where the search does not.
@(private)
worktrees_place :: proc(
	g: ^Changes_Geometry, view: ^Changes_View, text: ^ui.Text, left, inner, y, bottom: f32,
) {
	s := g.scale
	row := math.round(SOURCE_ROW * s)
	gap := ui.SPACE_1 * s
	y := y
	if bottom - y < row {return}
	g.worktree_follow = {left, y, inner, row}
	y += row + gap
	if bottom - y < row {return}
	g.worktree_search = {left, y, inner, row}
	y += row + gap
	g.worktree_list = {left, y, inner, max(0, bottom - y)}
	small := ui.text_styled(text, .Detail)
	caption := math.round((CAPTION_ABOVE + CAPTION_BELOW) * s + small.line_height)
	items := make([dynamic]Changes_Worktree_Item, 0, len(view.worktree_list) + 3, context.temp_allocator)
	cursor: f32
	searching := worktrees_searching(view)
	if searching && len(view.worktree_list) == 0 {
		append(&items, Changes_Worktree_Item{0, caption + ui.SPACE_2 * s, .Caption, -1, WORKTREE_NO_MATCH})
		cursor = caption + ui.SPACE_2 * s
	}
	folded := false
	previous := Changes_Worktree_Group.Other
	for at, i in view.worktree_list {
		if at < 0 || at >= len(view.worktree_rows) {continue}
		group := view.worktree_rows[at].group
		if !searching && group == .Other && !folded {
			append(&items, Changes_Worktree_Item{cursor, row, .Other, -1, ""})
			cursor += row
			folded = true
		} else if !searching && group != .Other && (i == 0 || group != previous) {
			label := group == .Changes ? changes_caption(view.scope) : WORKTREE_WEEK
			append(&items, Changes_Worktree_Item{cursor, caption, .Caption, -1, label})
			cursor += caption
		}
		previous = group
		append(&items, Changes_Worktree_Item{cursor, row, .Row, i, ""})
		cursor += row
	}
	if !searching && !folded && view.worktree_other > 0 {
		append(&items, Changes_Worktree_Item{cursor, row, .Other, -1, ""})
		cursor += row
	}
	g.worktree_items = items[:]
	g.worktree_total = cursor
}

@(private = "file")
worktree_item_rect :: proc(
	g: Changes_Geometry, state: ^Changes_State, item: Changes_Worktree_Item,
) -> render.Rect {
	list := g.worktree_list
	return {list.x, list.y + item.top - f32(state.worktree_scroll), list.width, item.height}
}

// Listed row `listed` as drawn, cut to the list's room; empty when it is out of view or not listed.
changes_worktree_row_rect :: proc(g: Changes_Geometry, state: ^Changes_State, listed: int) -> render.Rect {
	for item in g.worktree_items {
		if item.kind == .Row && item.listed == listed {
			return clip_rect(worktree_item_rect(g, state, item), g.worktree_list)
		}
	}
	return {}
}

// The Other worktrees fold as drawn, cut to the list's room; empty while a search lists matches.
changes_worktree_other_rect :: proc(g: Changes_Geometry, state: ^Changes_State) -> render.Rect {
	for item in g.worktree_items {
		if item.kind == .Other {return clip_rect(worktree_item_rect(g, state, item), g.worktree_list)}
	}
	return {}
}

// What lies at the point in a git scope's column: Follow the agent, the search field, a listed row or the
// fold; `inside` is false off the column's parts, true with no part over the list's captions.
@(private)
worktrees_hit :: proc(
	g: Changes_Geometry, state: ^Changes_State, x, y: f32,
) -> (
	hit: Changes_Hit,
	inside: bool,
) {
	if render.rect_contains(g.worktree_follow, x, y) {return {.Worktree_Follow, 0, 0}, true}
	if render.rect_contains(g.worktree_search, x, y) {return {.Worktree_Search, 0, 0}, true}
	if !render.rect_contains(g.worktree_list, x, y) {return {}, false}
	for item in g.worktree_items {
		if item.kind == .Caption || !render.rect_contains(worktree_item_rect(g, state, item), x, y) {continue}
		if item.kind == .Other {return {.Worktree_Other, 0, 0}, true}
		return {.Worktree_Row, item.listed, 0}, true
	}
	return {}, true
}

// The worktree search's editing box, between its search icon and its match count; false without a field.
changes_worktree_search_box :: proc(
	g: Changes_Geometry, view: ^Changes_View, text: ^ui.Text,
) -> (
	box: ui.Field_Box,
	shown: bool,
) {
	if view.worktree_search == nil || g.worktree_search.width <= 0 {return}
	s := g.scale
	r := g.worktree_search
	small := ui.text_styled(text, .Detail)
	count: [16]u8
	counted := ui.text_width(&small, worktrees_count(view, count[:]))
	start := r.x + (SOURCE_ROW_PAD + ui.ICON_INDICATOR + 6 - ui.CONTROL_INSET) * s
	end := r.x + r.width - SOURCE_ROW_PAD * s - counted - ui.SPACE_1 * s
	box = ui.field_box_standard(view.worktree_search, text, {start, r.y, max(0, end - start), r.height}, s)
	return box, true
}

// The search field's count: its matches while searching, else every worktree.
@(private = "file")
worktrees_count :: proc(view: ^Changes_View, buf: []u8) -> string {
	return fmt.bprintf(buf, "%d", worktrees_searching(view) ? len(view.worktree_list) : len(view.worktree_rows))
}

// The list's room and the content it scrolls over.
@(private = "file")
worktrees_extent :: proc(g: Changes_Geometry, state: ^Changes_State) -> ui.Scroll_Extent {
	return {int(math.ceil(g.worktree_total)), int(g.worktree_list.height), state.worktree_scroll}
}

@(private = "file")
worktrees_limit :: proc(g: Changes_Geometry) -> int {
	return max(0, int(math.ceil(g.worktree_total)) - int(g.worktree_list.height))
}

// The worktree list's scrollbar in `bar_state`'s look; `visible` is false when its rows fit.
changes_worktrees_scrollbar :: proc(
	state: ^Changes_State, g: Changes_Geometry, bar_state := ui.Scrollbar_State.Collapsed,
) -> (bar: ui.Scrollbar, visible: bool) {
	if g.worktree_list.height <= 0 {return}
	return ui.scrollbar_layout(g.worktree_list, worktrees_extent(g, state), bar_state, g.scale)
}

// One page of a held track press toward (x, y) on the worktree list's scrollbar; see scrollbar_page.
changes_worktrees_page :: proc(
	state: ^Changes_State, g: Changes_Geometry, x, y: f32, side: ui.Scroll_Side,
) -> ui.Scroll_Page {
	bar, visible := changes_worktrees_scrollbar(state, g)
	if !visible {return .Off_Track}
	offset, result := ui.scrollbar_page(bar, x, y, side)
	if result == .Paged {state.worktree_scroll = offset}
	return result
}

// Scrolls the worktree list by `delta` pixels; true when it moved.
changes_scroll_worktrees :: proc(state: ^Changes_State, g: Changes_Geometry, delta: int) -> bool {
	before := state.worktree_scroll
	state.worktree_scroll = clamp(before + delta, 0, worktrees_limit(g))
	return state.worktree_scroll != before
}

// Scrolls the worktree list just far enough to show listed row `listed` whole; true when it moved.
changes_worktree_reveal :: proc(state: ^Changes_State, g: Changes_Geometry, listed: int) -> bool {
	for item in g.worktree_items {
		if item.kind != .Row || item.listed != listed {continue}
		target := state.worktree_scroll
		visible := g.worktree_list.height
		if item.top < f32(target) {
			target = int(item.top)
		} else if item.top + item.height > f32(target) + visible {
			target = int(math.ceil(item.top + item.height - visible))
		}
		target = clamp(target, 0, worktrees_limit(g))
		moved := target != state.worktree_scroll
		state.worktree_scroll = target
		return moved
	}
	return false
}

// "3 files" in the warning colour, ending at `right`; returns where what precedes it must end. Nothing for a
// worktree without files or not counted yet.
@(private = "file")
files_draw :: proc(
	list: ^render.Draw_List, small: ^ui.Text, theme: Theme, files: int, right, baseline, scale: f32,
) -> (
	left: f32,
	status: render.Build_Status,
) {
	if files <= 0 {return right, .Ok}
	buf: [32]u8
	label := fmt.bprintf(buf[:], "%d %s", files, files == 1 ? "file" : "files")
	width := ui.text_width(small, label)
	status = ui.draw_text(small, list, label, right - width, baseline, theme.warning)
	return right - width - WORKTREE_GAP * scale, status
}

// One worktree: its name and dimmed folder fading before the merged tag, its file count and when it was last
// active at the right; the picked one on the selection fill, the one under the pointer or the keys on the
// hover fill.
@(private = "file")
worktree_row_draw :: proc(
	list: ^render.Draw_List,
	body, small: ^ui.Text,
	theme: Theme,
	rect: render.Rect,
	row: ^Changes_Worktree_Row,
	current, lit: bool,
	scale: f32,
) -> render.Build_Status {
	s := scale
	row_fill_draw(list, theme, rect, current, lit, s)
	pad := SOURCE_ROW_PAD * s
	x, right := rect.x + pad, rect.x + rect.width - pad
	baseline := ui.baseline_in(rect.y, rect.height, small)
	if row.ago != "" {
		width := ui.text_width(small, row.ago)
		if status := ui.draw_text(small, list, row.ago, right - width, baseline, theme.faint); status != .Ok {
			return status
		}
	}
	right -= math.round(TURN_TIME_WIDTH * s) + WORKTREE_GAP * s
	status: render.Build_Status
	right, status = files_draw(list, small, theme, row.files, right, baseline, s)
	if status != .Ok {return status}
	if row.merged {
		width := math.ceil(ui.text_width(small, WORKTREE_MERGED) + 2 * WORKTREE_TAG_PAD * s)
		height := math.round(small.line_height + 2 * s)
		if right - width > x {
			tag := render.Rect{right - width, rect.y + math.round((rect.height - height) / 2), width, height}
			ui.draw_rect(list, {rect = tag, color = theme.hover, radius = ui.RADIUS_CONTROL * s})
			label_x := tag.x + WORKTREE_TAG_PAD * s
			status = ui.draw_text(small, list, WORKTREE_MERGED, label_x, baseline, theme.muted)
			if status != .Ok {return status}
			right = tag.x - WORKTREE_GAP * s
		}
	}
	room := max(0, right - x)
	name_width := min(ui.text_width(body, row.name), room)
	status = ui.draw_fading_text(
		body, list, ui.clip_bytes(row.name, ui.CLIP_BYTES), x, ui.baseline_in(rect.y, rect.height, body),
		theme.text, room,
	)
	if status != .Ok || row.folder == "" {return status}
	folder_x := x + name_width + ui.SPACE_2 * s
	if folder_x >= right {return .Ok}
	return ui.draw_fading_text(
		small, list, ui.clip_bytes(row.folder, ui.CLIP_BYTES), folder_x, baseline, theme.faint, right - folder_x,
	)
}

// Follow the agent: its label, then the worktree it leads to (its name and folder) dimmed, and that
// worktree's file count at the right; on the selection fill while the pane follows the agent.
@(private = "file")
follow_draw :: proc(
	list: ^render.Draw_List,
	body, small: ^ui.Text,
	theme: Theme,
	view: ^Changes_View,
	state: ^Changes_State,
	rect: render.Rect,
	scale: f32,
) -> render.Build_Status {
	s := scale
	row_fill_draw(list, theme, rect, view.worktree_current < 0, state.hover == {.Worktree_Follow, 0, 0}, s)
	pad := SOURCE_ROW_PAD * s
	x, right := rect.x + pad, rect.x + rect.width - pad
	baseline := ui.baseline_in(rect.y, rect.height, small)
	detail := ""
	if view.worktree_follow >= 0 && view.worktree_follow < len(view.worktree_rows) {
		target := &view.worktree_rows[view.worktree_follow]
		detail = target.name
		if target.folder != "" {detail = fmt.tprintf("%s \u00b7 %s", target.name, target.folder)}
		status: render.Build_Status
		right, status = files_draw(list, small, theme, target.files, right, baseline, s)
		if status != .Ok {return status}
	}
	room := max(0, right - x)
	width := min(ui.text_width(body, CHANGES_WORKTREE_FOLLOW), room)
	status := ui.draw_fading_text(
		body, list, CHANGES_WORKTREE_FOLLOW, x, ui.baseline_in(rect.y, rect.height, body), theme.text, room,
	)
	if status != .Ok || detail == "" {return status}
	detail_x := x + width + ui.SPACE_2 * s
	if detail_x >= right {return .Ok}
	return ui.draw_fading_text(
		small, list, ui.clip_bytes(detail, ui.CLIP_BYTES), detail_x, baseline, theme.faint, right - detail_x,
	)
}

// The Other worktrees fold: its chevron, its label and how many it holds; on the hover fill under the
// pointer.
@(private = "file")
other_draw :: proc(
	list: ^render.Draw_List,
	small: ^ui.Text,
	theme: Theme,
	view: ^Changes_View,
	rect: render.Rect,
	lit: bool,
	scale: f32,
) -> render.Build_Status {
	s := scale
	row_fill_draw(list, theme, rect, false, lit, s)
	pad := SOURCE_ROW_PAD * s
	icon := ui.ICON_INDICATOR * s
	chevron := view.worktree_other_open ? ui.Icon.Chevron_Down : ui.Icon.Chevron_Right
	ui.icon_draw(list, chevron, {rect.x + pad, rect.y, icon, rect.height}, theme.faint, ui.ICON_INDICATOR, s)
	baseline := ui.baseline_in(rect.y, rect.height, small)
	count: [16]u8
	text := fmt.bprintf(count[:], "%d", view.worktree_other)
	width := ui.text_width(small, text)
	right := rect.x + rect.width - pad
	if status := ui.draw_text(small, list, text, right - width, baseline, theme.faint); status != .Ok {
		return status
	}
	x := rect.x + pad + icon + ui.SPACE_2 * s
	return ui.draw_fading_text(small, list, WORKTREE_OTHER, x, baseline, theme.muted, max(0, right - width - x))
}

// Draws Follow the agent, the search field with its icon and count, and the list under its captions with
// the shared scrollbar.
@(private)
worktrees_draw :: proc(
	list: ^render.Draw_List,
	text: ^ui.Text,
	theme: Theme,
	g: Changes_Geometry,
	view: ^Changes_View,
	state: ^Changes_State,
	pointer: [2]f32,
) -> (
	status: render.Build_Status,
) {
	if g.worktree_follow.width <= 0 {return .Ok}
	s := g.scale
	body := ui.text_styled(text, .Body)
	small := ui.text_styled(text, .Detail)
	status = follow_draw(list, &body, &small, theme, view, state, g.worktree_follow, s)
	if status != .Ok {return}
	field := g.worktree_search
	if field.width <= 0 {return}
	focused := view.worktree_search_focused
	ui.box_draw(list, field, theme, focused, s)
	icon := ui.ICON_INDICATOR * s
	pad := SOURCE_ROW_PAD * s
	ui.icon_draw(list, .Search, {field.x + pad, field.y, icon, field.height}, theme.faint, ui.ICON_INDICATOR, s)
	count_buf: [16]u8
	count := worktrees_count(view, count_buf[:])
	count_width := ui.text_width(&small, count)
	baseline := ui.baseline_in(field.y, field.height, &small)
	status = ui.draw_text(&small, list, count, field.x + field.width - pad - count_width, baseline, theme.faint)
	if status != .Ok {return}
	if box, shown := changes_worktree_search_box(g, view, text); shown {
		status = ui.field_box_draw(box, list, theme, ui.field_box_baseline(box), focused, WORKTREE_PLACEHOLDER)
		if status != .Ok {return}
	}
	rows := g.worktree_list
	if rows.height <= 0 {return}
	clip, opened := ui.clip_scope_open(list, rows)
	if opened {
		for item in g.worktree_items {
			r := worktree_item_rect(g, state, item)
			if r.y + r.height <= rows.y || r.y >= rows.y + rows.height {continue}
			switch item.kind {
			case .Caption:
				status = ui.draw_fading_text(
					&small, list, item.caption, r.x + pad, r.y + CAPTION_ABOVE * s + small.ascent, theme.faint,
					r.width - 2 * pad,
				)
			case .Other:
				status = other_draw(list, &small, theme, view, r, state.hover == {.Worktree_Other, 0, 0}, s)
			case .Row:
				at := view.worktree_list[item.listed]
				lit := state.hover == {.Worktree_Row, item.listed, 0} || view.worktree_highlight == item.listed
				status = worktree_row_draw(
					list, &body, &small, theme, r, &view.worktree_rows[at], at == view.worktree_current, lit, s,
				)
			}
			if status != .Ok {break}
		}
		ui.clip_scope_close(list, clip)
		if status != .Ok {return}
	}
	if bar, shown := changes_worktrees_scrollbar(state, g); shown {
		over := render.rect_contains(bar.track, pointer.x, pointer.y)
		bar_state := ui.scrollbar_state(over, state.worktree_bar)
		if drawn, visible := changes_worktrees_scrollbar(state, g, bar_state); visible {
			ui.scrollbar_draw(list, theme, drawn, bar_state)
		}
	}
	return
}
