package views

import "cosmos:render"
import "cosmos:ui"
import "core:math"

// Focus mode of the Agent changes pane (WORK-550): under the header row, the shown files' list at the left,
// then the pane's own Neovim with one file's before and after sides. The pane draws Neovim in g.viewport;
// this file lays out, draws and hit tests the list and, while the after side is a read-only snapshot, the
// bar over Neovim that says so, with a button that opens the work tree's file in its place.

@(private = "file")
FOCUS_SIDEBAR_WIDTH :: f32(260)
// The most of the pane the list takes, and the narrowest it shows at.
@(private = "file")
FOCUS_SIDEBAR_SHARE :: f32(0.35)
@(private = "file")
FOCUS_SIDEBAR_MINIMUM :: f32(140)

@(private = "file")
FOCUS_EDITOR_WIDTH :: f32(560)
@(private = "file")
FOCUS_EDITOR_MIN_WIDTH :: f32(200)

// Lays Focus mode out in `body`, the room under the header row and the filter bar.
@(private)
focus_place :: proc(
	g: ^Changes_Geometry,
	view: ^Changes_View,
	text: ^ui.Text,
	state: ^Changes_State,
	body: render.Rect,
) {
	s := g.scale
	rest := body
	if view.sidebar && !view.git_mode {
		width := math.round(min(FOCUS_SIDEBAR_WIDTH * s, body.width * FOCUS_SIDEBAR_SHARE))
		if width >= FOCUS_SIDEBAR_MINIMUM * s {
			g.sidebar = {body.x, body.y, width, body.height}
			rest.x += width
			rest.width -= width
		}
	}
	g.sidebar_row = math.round(ui.CHOICE_HEIGHT * s)
	if view.focus_note != "" && rest.height > 0 {
		height := min(math.round(CHANGES_ROW_HEIGHT * s), rest.height)
		g.focus_bar = {rest.x, rest.y, rest.width, height}
		rest.y += height
		rest.height -= height
		if view.focus_action != "" {
			label := ui.text_styled(text, .Body)
			width := math.ceil(ui.text_width(&label, view.focus_action) + 2 * ui.SPACE_3 * s)
			button := min(math.round(ui.HEIGHT_COMPACT * s), height)
			bar := g.focus_bar
			top := bar.y + math.round((height - button) / 2)
			g.focus_edit = {bar.x + bar.width - ui.SPACE_2 * s - width, top, width, button}
		}
	}
	g.viewport = rest
	if view.editing >= 0 && view.editor != nil && view.buffer != nil && rest.width > 0 && rest.height > 0 {
		pad := ui.SPACE_3 * s
		w := min(math.round(FOCUS_EDITOR_WIDTH * s), max(0, rest.width - 2 * pad))
		if w >= FOCUS_EDITOR_MIN_WIDTH * s {
			m := editor_metrics(s)
			area := ui.text_area_height(view.editor, view.buffer, text, w - 2 * m.pad, s, 3, 10)
			h := min(
				m.header + m.tools + 2 * m.gap + math.round(area) + m.footer,
				max(0, rest.height - 2 * pad),
			)
			if h > 0 {
				g.focus_editor = {
					math.round(rest.x + (rest.width - w) / 2),
					math.round(rest.y + rest.height - pad - h),
					w,
					h,
				}
				if state != nil {state.rows.tag_width = editor_tag_width(view, text, s)}
			}
		}
	}
}

// The list's scrolling rows: the list inside its padding, left of the hairline at its right edge.
@(private = "file")
focus_rows :: proc(g: Changes_Geometry) -> render.Rect {
	pad := ui.SPACE_1 * g.scale
	r := g.sidebar
	return {r.x + pad, r.y + pad, max(0, r.width - 2 * pad - g.scale), max(0, r.height - 2 * pad)}
}

@(private = "file")
focus_limit :: proc(g: Changes_Geometry, view: ^Changes_View) -> int {
	return max(0, len(view.files) * int(g.sidebar_row) - int(focus_rows(g).height))
}

// The list's scrollbar in `bar_state`'s look; `visible` is false when every row fits.
changes_sidebar_scrollbar :: proc(
	state: ^Changes_State, g: Changes_Geometry, view: ^Changes_View, bar_state := ui.Scrollbar_State.Collapsed,
) -> (bar: ui.Scrollbar, visible: bool) {
	if g.sidebar.width <= 0 {return}
	extent := ui.Scroll_Extent {
		total   = len(view.files) * int(g.sidebar_row),
		visible = int(focus_rows(g).height),
		offset  = state.sidebar_scroll,
	}
	return ui.scrollbar_layout(focus_rows(g), extent, bar_state, g.scale)
}

// Scrolls the list by `delta` pixels, positive toward its end; true when it moved.
changes_scroll_sidebar :: proc(
	state: ^Changes_State, g: Changes_Geometry, view: ^Changes_View, delta: int,
) -> bool {
	before := state.sidebar_scroll
	state.sidebar_scroll = clamp(before + delta, 0, focus_limit(g, view))
	return state.sidebar_scroll != before
}

// One page of a held track press toward (x, y) on the list's scrollbar; see ui.scrollbar_page.
changes_sidebar_page :: proc(
	state: ^Changes_State, g: Changes_Geometry, view: ^Changes_View, x, y: f32, side: ui.Scroll_Side,
) -> ui.Scroll_Page {
	bar, visible := changes_sidebar_scrollbar(state, g, view)
	if !visible {return .Off_Track}
	offset, result := ui.scrollbar_page(bar, x, y, side)
	if result == .Paged {state.sidebar_scroll = offset}
	return result
}

// Scrolls the list just far enough to show row `index` whole; true when it moved.
changes_sidebar_reveal :: proc(
	state: ^Changes_State, g: Changes_Geometry, view: ^Changes_View, index: int,
) -> bool {
	if index < 0 || index >= len(view.files) || g.sidebar_row <= 0 || g.sidebar.width <= 0 {return false}
	row, visible := int(g.sidebar_row), int(focus_rows(g).height)
	top := index * row
	target := state.sidebar_scroll
	if top < target {
		target = top
	} else if top + row > target + visible {
		target = top + row - visible
	}
	target = clamp(target, 0, focus_limit(g, view))
	moved := target != state.sidebar_scroll
	state.sidebar_scroll = target
	return moved
}

// Where row `index` of the list is drawn; empty while it is scrolled out of the list or the list is hidden.
changes_sidebar_row_rect :: proc(
	state: ^Changes_State, g: Changes_Geometry, view: ^Changes_View, index: int,
) -> render.Rect {
	rows := focus_rows(g)
	if index < 0 || index >= len(view.files) || g.sidebar.width <= 0 || g.sidebar_row <= 0 {return {}}
	y := rows.y + f32(index * int(g.sidebar_row) - state.sidebar_scroll)
	if y + g.sidebar_row <= rows.y || y >= rows.y + rows.height {return {}}
	return {rows.x, y, rows.width, g.sidebar_row}
}

// Whether row `index` of the list shortens its name or folder, so its full path is worth a tooltip. Needs
// the list drawn once, which measured its rows.
changes_sidebar_row_cut :: proc(
	state: ^Changes_State, g: Changes_Geometry, view: ^Changes_View, text: ^ui.Text, index: int,
) -> bool {
	option := changes_sidebar_row_rect(state, g, view, index)
	if option.width <= 0 || index >= len(view.file_index) || view.file_index[index] >= len(view.file_rows) {
		return false
	}
	body := ui.text_styled(text, .Body)
	detail := ui.text_styled(text, .Detail)
	entry := view.file_rows[view.file_index[index]]
	cut_buf: [ui.CLIP_BYTES + 8]u8
	l := ui.dropdown_row_layout(entry, option, state.sidebar_metrics, &body, &detail, g.scale, cut_buf[:])
	return l.cut || ui.text_width(&body, entry.primary) > l.name_room
}

// The list's row at `y`, -1 on its padding.
@(private = "file")
focus_row_at :: proc(g: Changes_Geometry, state: ^Changes_State, view: ^Changes_View, y: f32) -> int {
	rows := focus_rows(g)
	if g.sidebar_row <= 0 || y < rows.y || y >= rows.y + rows.height {return -1}
	row := int((y - rows.y + f32(state.sidebar_scroll)) / g.sidebar_row)
	return row < len(view.files) ? row : -1
}

// What lies at the point in Focus mode, under the row and the popovers.
@(private)
focus_hit :: proc(g: Changes_Geometry, view: ^Changes_View, state: ^Changes_State, x, y: f32) -> Changes_Hit {
	if render.rect_contains(g.sidebar, x, y) {
		if bar, visible := changes_sidebar_scrollbar(state, g, view); visible && ui.scrollbar_contains(bar, x, y) {
			return {.Sidebar_Scroll, 0, 0}
		}
		return {.Sidebar_Row, focus_row_at(g, state, view, y), 0}
	}
	if render.rect_contains(g.focus_edit, x, y) {return {.Focus_Edit, 0, 0}}
	if view.editing >= 0 && render.rect_contains(g.focus_editor, x, y) {
		return card_hit(g, view, state, view.editing, g.focus_editor, x, y)
	}
	if render.rect_contains(g.viewport, x, y) {return {.Viewport, 0, 0}}
	return {}
}

// The list, the read-only bar, and any open floating D-100 note editor; Neovim is the pane's.
@(private)
focus_draw :: proc(
	list: ^render.Draw_List,
	text, mono: ^ui.Text,
	theme: Theme,
	g: Changes_Geometry,
	view: ^Changes_View,
	state: ^Changes_State,
	pointer: [2]f32,
) -> render.Build_Status {
	if status := focus_list_draw(list, text, theme, g, view, state, pointer); status != .Ok {return status}
	bar := g.focus_bar
	if bar.width > 0 && bar.height > 0 {
		s := g.scale
		ui.draw_rect(list, {rect = bar, color = theme.surface})
		ui.draw_rect(list, {rect = {bar.x, bar.y + bar.height - s, bar.width, s}, color = theme.border})
		body := ui.text_styled(text, .Body)
		x := bar.x + ui.SPACE_3 * s
		room := (g.focus_edit.width > 0 ? g.focus_edit.x - ui.SPACE_2 * s : bar.x + bar.width - ui.SPACE_3 * s) - x
		if status := ui.draw_fading_text(
			&body, list, view.focus_note, x, ui.baseline_in(bar.y, bar.height, &body), theme.muted, room,
		); status != .Ok {return status}
		if status := ui.text_button_draw(list, &body, theme, g.focus_edit, view.focus_action, false, s, pointer);
		   status != .Ok {return status}
	}
	if view.editing >= 0 && g.focus_editor.width > 0 && g.focus_editor.height > 0 {
		body := ui.text_styled(text, .Body)
		small := ui.text_styled(text, .Detail)
		strong := ui.text_styled(text, .Strong)
		paint := Diff_Paint {
			list    = list,
			mono    = mono,
			small   = &small,
			strong  = &strong,
			body    = &body,
			theme   = theme,
			scale   = g.scale,
			view    = view,
			state   = state,
			pointer = pointer,
		}
		return paint_editor_card(&paint, g.focus_editor, view.editing)
	}
	return .Ok
}

@(private = "file")
focus_list_draw :: proc(
	list: ^render.Draw_List,
	text: ^ui.Text,
	theme: Theme,
	g: Changes_Geometry,
	view: ^Changes_View,
	state: ^Changes_State,
	pointer: [2]f32,
) -> render.Build_Status {
	side := g.sidebar
	if side.width <= 0 || side.height <= 0 {return .Ok}
	s := g.scale
	ui.draw_rect(list, {rect = {side.x + side.width - s, side.y, s, side.height}, color = theme.border})
	state.sidebar_scroll = clamp(state.sidebar_scroll, 0, focus_limit(g, view))
	rows := focus_rows(g)
	row := int(g.sidebar_row)
	if row <= 0 {return .Ok}
	// Cosmos measures rows through a Dropdown; this one holds only the list's kept metrics.
	measured := ui.Dropdown{metrics = state.sidebar_metrics}
	ui.dropdown_measure(&measured, {rows = view.file_rows, rows_serial = view.rows_serial}, text, s)
	state.sidebar_metrics = measured.metrics
	body := ui.text_styled(text, .Body)
	detail := ui.text_styled(text, .Detail)
	scope, opened := ui.clip_scope_open(list, rows)
	if !opened {return .Ok}
	// With no files, the list says why, as the overview's notice does.
	if title, _ := changes_notice_text(view); len(view.files) == 0 && title != "" {
		x := rows.x + ui.DROPDOWN_ROW_INSET * s
		baseline := ui.baseline_in(rows.y, g.sidebar_row, &body)
		status := ui.draw_fading_text(&body, list, title, x, baseline, theme.muted, rows.width - (x - rows.x))
		ui.clip_scope_close(list, scope)
		return status
	}
	for i := state.sidebar_scroll / row; i < len(view.files); i += 1 {
		y := rows.y + f32(i * row - state.sidebar_scroll)
		if y >= rows.y + rows.height {break}
		if i >= len(view.file_index) || view.file_index[i] >= len(view.file_rows) {continue}
		option := render.Rect{rows.x, y, rows.width, g.sidebar_row}
		hit := Changes_Hit{.Sidebar_Row, i, 0}
		nav := ui.Navigation_Row {
			selected = i == view.focus_file,
			hovered  = state.hover == hit,
			pressed  = state.hover == hit && state.press == hit,
		}
		if ui.navigation_row_surface_draw(list, theme, option, nav, s, pointer) != .None {break}
		entry := view.file_rows[view.file_index[i]]
		cut_buf: [ui.CLIP_BYTES + 8]u8
		l := ui.dropdown_row_layout(entry, option, state.sidebar_metrics, &body, &detail, s, cut_buf[:])
		// A binary file has no text for Neovim to show.
		faded := view.files[i].binary
		if status := ui.dropdown_row_draw(list, text, theme, entry, l, state.sidebar_metrics, option, faded, s);
		   status != .Ok {
			ui.clip_scope_close(list, scope)
			return status
		}
	}
	ui.clip_scope_close(list, scope)
	if track, shown := changes_sidebar_scrollbar(state, g, view); shown {
		over := render.rect_contains(track.track, pointer.x, pointer.y)
		bar_state := ui.scrollbar_state(over, state.sidebar_bar)
		if bar, drawn := changes_sidebar_scrollbar(state, g, view, bar_state); drawn {
			ui.scrollbar_draw(list, theme, bar, bar_state)
		}
	}
	return .Ok
}
