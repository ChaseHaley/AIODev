package main

import "aio:layout"
import "aio:links"
import "aio:markdown"
import "aio:neovim"
import "aio:term_view"
import "aio:views"
import "core:log"
import "core:math"
import "core:strings"
import "core:time"
import "cosmos:colour"
import "cosmos:input"
import "cosmos:platform"
import "cosmos:render"
import "cosmos:ui"

// Per-window rich Markdown rendering inside Neovim panes (WORK-685, D-111).
// Any Neovim Window grid showing a markdown buffer with rich rendering enabled draws views.Markdown_View
// inside its viewport while margins, other splits, floats (Snacks, Telescope, completion), shadows,
// blur, and the unified cursor compose normally through ext_multigrid.

Neovim_Markdown_Win :: struct {
	window:          i64,
	live:            markdown.Live,
	document:        markdown.Document,
	view:            views.Markdown_View,
	outline:         views.Markdown_Outline,
	folds:           Markdown_Folds,
	revision:        u64,
	built_revision:  u64,
	built_from:      int,
	built_to:        int,
	built:           bool,
	// Cursor position most recently revealed in `view`, so wheel scrolling is not snapped back.
	revealed_line:   int,
	revealed_col:    int,
	revealed_init:   bool,
	// Viewport pixel rect where this window last drew.
	viewport:          render.Rect,
	// Last known Neovim monospace cursor cell inside this window's grid, for anchoring floats even
	// while focus temporarily moves into a hover/docs float.
	nvim_cursor_row:   int,
	nvim_cursor_col:   int,
	nvim_cursor_valid: bool,
	// Saved x coordinate in view-local pixels for gj/gk stepping across shorter lines.
	goal_x:            f32,
	// How fast the page's glide (view.glide) is closing, in pixels a second.
	glide_velocity:    f32,
	// Heading anchor to scroll and jump to once the buffer loads.
	pending_heading: string,
	// Display-offset ranges for hlsearch and <C-v> Visual Block.
	hl_matches:      [dynamic]markdown.Match,
	block_selection: [dynamic]markdown.Match,
}

Neovim_Markdown :: struct {
	windows:         [dynamic]^Neovim_Markdown_Win,
	pending_heading: string,
	// When the pages' glides last advanced, so the next frame steps them by the time between.
	glided:          time.Tick,
}

Neovim_Md_Link_Hover :: struct {
	pane:   u32,
	window: i64,
	link:   int,
}

Neovim_Md_Outline_Hover :: struct {
	pane:    u32,
	window:  i64,
	heading: int,
}

Neovim_Md_Fold_Hover :: struct {
	pane:    u32,
	window:  i64,
	heading: int,
}

Neovim_Markdown_Hover :: union {
	Neovim_Md_Link_Hover,
	Neovim_Md_Outline_Hover,
	Neovim_Md_Fold_Hover,
}

Neovim_Md_Drag :: struct {
	window_id:   input.Window_Id,
	pane:        u32,
	nvim_win:    i64,
	anchor_line: int,
	anchor_col:  int,
	linewise:    bool,
	active:      bool,
}

@(private)
Neovim_Md_Draw_Ctx :: struct {
	app:  ^App,
	w:    ^Window,
	pane: ^Neovim_Pane,
}

@(private)
neovim_markdown_destroy :: proc(m: ^Neovim_Markdown) {
	for win in m.windows {neovim_md_win_destroy(win)}
	delete(m.windows)
	delete(m.pending_heading)
	m^ = {}
}

@(private = "file")
neovim_md_win_destroy :: proc(win: ^Neovim_Markdown_Win) {
	markdown.live_destroy(&win.live)
	markdown.document_destroy(&win.document)
	views.markdown_view_destroy(&win.view)
	views.markdown_outline_destroy(&win.outline)
	markdown_folds_destroy(&win.folds)
	delete(win.pending_heading)
	delete(win.hl_matches)
	delete(win.block_selection)
	free(win)
}

@(private = "file")
neovim_md_win_find :: proc(pane: ^Neovim_Pane, window: i64) -> ^Neovim_Markdown_Win {
	for win in pane.markdown.windows {if win.window == window {return win}}
	return nil
}

@(private = "file")
neovim_md_win_get :: proc(pane: ^Neovim_Pane, window: i64) -> ^Neovim_Markdown_Win {
	if existing := neovim_md_win_find(pane, window); existing != nil {return existing}
	win, err := new(Neovim_Markdown_Win)
	if err != nil {return nil}
	win.window = window
	win.goal_x = -1
	if _, append_err := append(&pane.markdown.windows, win); append_err != nil {
		neovim_md_win_destroy(win)
		return nil
	}
	return win
}

// Removes cached per-window views for Neovim windows that are no longer Markdown windows.
@(private)
neovim_md_prune :: proc(pane: ^Neovim_Pane) {
	for i := len(pane.markdown.windows) - 1; i >= 0; i -= 1 {
		win := pane.markdown.windows[i]
		if neovim.markdown_window_find(&pane.client.markdown, win.window) != nil {continue}
		neovim_md_win_destroy(win)
		ordered_remove(&pane.markdown.windows, i)
	}
}

// Whether rich Markdown rendering should apply to `mw`.
@(private = "file", require_results)
neovim_md_active :: proc(app: ^App, mw: ^neovim.Markdown_Window) -> bool {
	return mw != nil && mw.enabled && app.settings.neovim.rich_markdown
}

// Whether the focused window of `pane` currently renders as rich Markdown.
@(require_results)
neovim_pane_rich_markdown :: proc(app: ^App, pane: ^Neovim_Pane) -> bool {
	if pane == nil || !pane.started || pane.exited || !app.settings.neovim.rich_markdown {return false}
	mw := neovim.markdown_window_find(&pane.client.markdown, pane.client.markdown.current_win)
	return neovim_md_active(app, mw)
}

// Mode pill label and color for a Neovim pane's header when its focused window renders rich Markdown.
neovim_mode_header_pill :: proc(app: ^App, id: u32) -> (label: string, color: render.Color) {
	pane := neovim_find(app, id)
	if !neovim_pane_rich_markdown(app, pane) {return}
	switch pane.client.markdown.mode {
	case .Normal, .Operator:
		return "NORMAL", app.theme.accent
	case .Insert:
		return "INSERT", app.theme.success
	case .Replace:
		return "REPLACE", app.theme.warning
	case .Visual:
		return "VISUAL", app.theme.palette[5]
	case .Visual_Line:
		return "V-LINE", app.theme.palette[5]
	case .Visual_Block:
		return "V-BLOCK", app.theme.palette[5]
	}
	return
}

// Whether `mode` reveals raw Markdown syntax on the cursor/selection lines (D-111: Normal stays clean;
// Insert, Replace, and Visual modes reveal raw Markdown).
@(private = "file")
neovim_md_mode_reveals :: proc(mode: neovim.Markdown_Mode) -> bool {
	switch mode {
	case .Insert, .Replace, .Visual, .Visual_Line, .Visual_Block:
		return true
	case .Normal, .Operator:
		return false
	}
	return false
}

// Rebuilds `win.document`, selection, Visual Block ranges, and hlsearch matches from Neovim's state.
@(private = "file")
neovim_md_sync :: proc(
	pane: ^Neovim_Pane,
	mw: ^neovim.Markdown_Window,
	buf: ^neovim.Markdown_Buffer,
) -> ^Neovim_Markdown_Win {
	win := neovim_md_win_get(pane, mw.window)
	if win == nil {return nil}
	if pane.markdown.pending_heading != "" && win.pending_heading == "" {
		win.pending_heading = pane.markdown.pending_heading
		pane.markdown.pending_heading = ""
	}
	ms := &pane.client.markdown
	is_cur := ms.current_win == mw.window
	reveal := is_cur && neovim_md_mode_reveals(ms.mode)
	first, last := 0, -1
	if reveal {
		line_a := mw.visual ? min(mw.anchor_line, mw.cursor_line) : mw.cursor_line
		line_b := mw.visual ? max(mw.anchor_line, mw.cursor_line) : mw.cursor_line
		first, _ = neovim.markdown_line_bounds(buf, line_a)
		_, last = neovim.markdown_line_bounds(buf, line_b)
	}
	if !win.built || win.built_revision != buf.revision || win.built_from != first || win.built_to != last {
		text := neovim.markdown_buffer_text(buf)
		if !markdown.live_build(&win.live, text, first, last, &win.document) {
			log.error("building Neovim rich Markdown document ran out of memory")
		}
		win.built, win.built_revision, win.built_from, win.built_to = true, buf.revision, first, last
		win.revision += 1
	}
	// Selection (characterwise, linewise, or blockwise).
	views.markdown_selection_clear(&win.view)
	clear(&win.block_selection)
	if is_cur && mw.visual {
		#partial switch ms.mode {
		case .Visual:
			a_src := neovim.markdown_pos_to_offset(buf, mw.anchor_line, mw.anchor_col)
			c_src := neovim.markdown_pos_to_offset(buf, mw.cursor_line, mw.cursor_col)
			lo, hi := min(a_src, c_src), max(a_src, c_src)
			// Neovim Visual selection is inclusive of the character under the end position.
			hi_line, hi_col := neovim.markdown_offset_to_pos(buf, hi)
			if hi_line >= 1 && hi_line <= len(buf.lines) {
				next_col := neovim.markdown_next_rune_col(buf.lines[hi_line - 1], hi_col)
				hi = neovim.markdown_pos_to_offset(buf, hi_line, next_col)
			}
			views.markdown_select_at(&win.view, markdown.live_display(&win.document, lo), false)
			views.markdown_select_at(&win.view, markdown.live_display(&win.document, hi), true)
		case .Visual_Line:
			lo_line := min(mw.anchor_line, mw.cursor_line)
			hi_line := max(mw.anchor_line, mw.cursor_line)
			lo, _ := neovim.markdown_line_bounds(buf, lo_line)
			_, hi := neovim.markdown_line_bounds(buf, hi_line)
			views.markdown_select_at(&win.view, markdown.live_display(&win.document, lo), false)
			views.markdown_select_at(&win.view, markdown.live_display(&win.document, hi), true)
		case .Visual_Block:
			raw_ranges := make([dynamic][2]int, 0, 16, context.temp_allocator)
			neovim.markdown_visual_block_ranges(
				buf, mw.anchor_line, mw.anchor_col, mw.cursor_line, mw.cursor_col, &raw_ranges,
			)
			for r in raw_ranges {
				ds := markdown.live_display(&win.document, r[0])
				de := markdown.live_display(&win.document, r[1])
				if de > ds {_, _ = append(&win.block_selection, markdown.Match{ds, de})}
			}
		}
	}
	// hlsearch matches mapped to display offsets.
	clear(&win.hl_matches)
	if ms.hlsearch && len(mw.matches) > 0 {
		_ = reserve(&win.hl_matches, len(mw.matches))
		for m in mw.matches {
			src_s := neovim.markdown_pos_to_offset(buf, m.line + 1, m.start)
			src_e := neovim.markdown_pos_to_offset(buf, m.line + 1, m.end)
			ds := markdown.live_display(&win.document, src_s)
			de := markdown.live_display(&win.document, src_e)
			if de > ds {_, _ = append(&win.hl_matches, markdown.Match{ds, de})}
		}
	}
	if is_cur {
		caret_src := neovim.markdown_pos_to_offset(buf, mw.cursor_line, mw.cursor_col)
		caret_disp := markdown.live_display(&win.document, caret_src)
		_ = markdown_fold_reveal_doc(&win.folds, &win.document, &win.revision, caret_disp)
	}
	return win
}

// Fits `win.view` to `viewport`, handles pending heading jumps and cursor reveal.
@(private = "file")
neovim_md_fit_window :: proc(
	app: ^App,
	w: ^Window,
	pane: ^Neovim_Pane,
	mw: ^neovim.Markdown_Window,
	buf: ^neovim.Markdown_Buffer,
	viewport: render.Rect,
) -> (
	win: ^Neovim_Markdown_Win,
	g: views.Markdown_Geometry,
) {
	win = neovim_md_sync(pane, mw, buf)
	if win == nil {return}
	win.viewport = viewport
	g = views.markdown_geometry(viewport, w.scale, app.markdown_style.column)
	markdown_folds_sync_doc(&win.folds, &win.document, win.revision)
	views.markdown_view_fit(
		&win.view, &win.document, win.revision, &w.ui_text, app.family, g.width, w.scale,
		win.folds.folded[:], app.markdown_style,
	)
	visible := int(viewport.height)
	if win.pending_heading != "" {
		if offset, found := markdown.heading_find(&win.document, win.pending_heading); found {
			if markdown_fold_reveal_doc(&win.folds, &win.document, &win.revision, offset) {
				markdown_folds_sync_doc(&win.folds, &win.document, win.revision)
				views.markdown_view_fit(
					&win.view, &win.document, win.revision, &w.ui_text, app.family, g.width, w.scale,
					win.folds.folded[:], app.markdown_style,
				)
			}
			_ = views.markdown_scroll_to_offset(&win.view, offset, visible)
			src := markdown.live_source(&win.document, offset)
			line, col := neovim.markdown_offset_to_pos(buf, src)
			if neovim.markdown_set_cursor(&pane.client, mw.window, line, col) != .None {neovim_lost(app)}
		}
		delete(win.pending_heading)
		win.pending_heading = ""
	}
	if !win.revealed_init || win.revealed_line != mw.cursor_line || win.revealed_col != mw.cursor_col {
		// The page first shows where it opens; afterwards it glides after the cursor.
		glides := win.revealed_init
		before := win.view.scroll
		win.revealed_init = true
		win.revealed_line, win.revealed_col = mw.cursor_line, mw.cursor_col
		caret_src := neovim.markdown_pos_to_offset(buf, mw.cursor_line, mw.cursor_col)
		caret_disp := markdown.live_display(&win.document, caret_src)
		if rect, _, found := views.markdown_caret_at(&win.view, &win.document, caret_disp); found {
			_ = views.markdown_scroll_to_show(&win.view, rect, visible)
		}
		if glides {neovim_md_glide(app, win, before, visible)}
	}
	_ = views.markdown_scroll_by(&win.view, 0, visible)
	return
}

// Builds the term_view window hook for `pane`.
@(private)
neovim_markdown_hook :: proc(ctx: ^Neovim_Md_Draw_Ctx) -> term_view.Neovim_Window_Hook {
	return {
		data          = ctx,
		draw_viewport = neovim_md_hook_draw,
		cursor_cell   = neovim_md_hook_cursor,
		hide_grid     = neovim_md_hook_hide_grid,
		grid_offset   = neovim_md_hook_grid_offset,
	}
}

@(private = "file")
neovim_md_hook_hide_grid :: proc(data: rawptr, grid: ^neovim.Grid_View) -> bool {
	if grid.kind != .Float {return false}
	ctx := (^Neovim_Md_Draw_Ctx)(data)
	if !ctx.app.settings.neovim.rich_markdown {return false}
	return neovim.markdown_float_hidden(&ctx.pane.client.markdown, grid.window)
}

@(private = "file")
neovim_md_hook_grid_offset :: proc(
	data: rawptr,
	grid: ^neovim.Grid_View,
	screen: ^neovim.Screen,
	origin: [2]f32,
	metrics: term_view.Metrics,
) -> [2]f32 {
	ctx := (^Neovim_Md_Draw_Ctx)(data)
	return neovim_md_float_offset(ctx.app, ctx.w, ctx.pane, grid, screen, origin, metrics)
}

// Computes the pixel shift for a cursor-anchored float (completion menu, child docs, scrollbars,
// LSP hover) bound to a rich-Markdown window so the whole cluster tracks the proportional Markdown
// cursor and stays clamped inside the Neovim screen.
@(private = "file")
neovim_md_float_offset :: proc(
	app: ^App,
	w: ^Window,
	pane: ^Neovim_Pane,
	grid: ^neovim.Grid_View,
	s: ^neovim.Screen,
	origin: [2]f32,
	metrics: term_view.Metrics,
) -> [2]f32 {
	if grid.kind != .Float || !app.settings.neovim.rich_markdown {return {}}
	target_win, anchored := neovim.markdown_float_anchor(&pane.client.markdown, grid.window)
	if !anchored {return {}}
	mw := neovim.markdown_window_find(&pane.client.markdown, target_win)
	if !neovim_md_active(app, mw) {return {}}
	buf := neovim.markdown_buffer_find(&pane.client.markdown, mw.buffer)
	if buf == nil {return {}}
	md_grid: ^neovim.Grid_View
	for &candidate in s.grids {
		if candidate.kind == .Window && candidate.window == target_win {
			md_grid = &candidate
			break
		}
	}
	if md_grid == nil {return {}}
	cw, ch := metrics.cell_width, metrics.cell_height
	top := clamp(md_grid.margins[0], 0, md_grid.rows)
	rows := max(0, md_grid.rows - top - max(md_grid.margins[1], 0))
	if rows <= 0 {return {}}
	viewport := render.Rect {
		origin.x + f32(md_grid.column) * cw,
		origin.y + f32(md_grid.row + top) * ch,
		f32(md_grid.columns) * cw,
		f32(rows) * ch,
	}
	win, g := neovim_md_fit_window(app, w, pane, mw, buf, viewport)
	if win == nil {return {}}
	if s.cursor_grid == md_grid.id {
		win.nvim_cursor_row, win.nvim_cursor_col, win.nvim_cursor_valid = s.cursor_row, s.cursor_column, true
	}
	if !win.nvim_cursor_valid {return {}}
	caret_src := neovim.markdown_pos_to_offset(buf, mw.cursor_line, mw.cursor_col)
	caret_disp := markdown.live_display(&win.document, caret_src)
	md_cell, found := views.markdown_caret_cell(&win.view, &win.document, caret_disp)
	if !found {return {}}
	md_cell.x += g.left
	md_cell.y += g.top - views.markdown_scroll_shown(&win.view)
	nvim_cell := render.Rect {
		origin.x + f32(md_grid.column + win.nvim_cursor_col) * cw,
		origin.y + f32(md_grid.row + win.nvim_cursor_row) * ch,
		cw,
		ch,
	}
	// Union bounding box of the whole float cluster anchored to `target_win` (menu + docs + scrollbars)
	// so every companion float moves by the exact same clamped delta and stays glued together.
	min_x, min_y := max(f32), max(f32)
	max_x, max_y := -max(f32), -max(f32)
	for &f in s.grids {
		if f.kind != .Float {continue}
		if neovim.markdown_float_hidden(&pane.client.markdown, f.window) {continue}
		ftarget, fok := neovim.markdown_float_anchor(&pane.client.markdown, f.window)
		if !fok || ftarget != target_win {continue}
		fx := origin.x + f32(f.column) * cw
		fy := origin.y + f32(f.row) * ch
		min_x = min(min_x, fx)
		min_y = min(min_y, fy)
		max_x = max(max_x, fx + f32(f.columns) * cw)
		max_y = max(max_y, fy + f32(f.rows) * ch)
	}
	if max_x <= min_x || max_y <= min_y {return {}}
	cluster := render.Rect{min_x, min_y, max_x - min_x, max_y - min_y}
	screen_rect := render.Rect{origin.x, origin.y, f32(s.columns) * cw, f32(s.rows) * ch}
	dx := md_cell.x - nvim_cell.x
	nvim_mid_y := nvim_cell.y + nvim_cell.height * 0.5
	dy: f32
	if cluster.y >= nvim_mid_y {
		// Cluster sits below Neovim's cursor: align below the Markdown cursor, flipping above if needed.
		dy = (md_cell.y + md_cell.height) - (nvim_cell.y + nvim_cell.height)
		if cluster.y + dy + cluster.height > screen_rect.y + screen_rect.height &&
		   md_cell.y - screen_rect.y >= cluster.height {
			dy = (md_cell.y - cluster.height) - cluster.y
		}
	} else if cluster.y + cluster.height <= nvim_mid_y {
		// Cluster sits above Neovim's cursor: align above the Markdown cursor, flipping below if needed.
		dy = md_cell.y - nvim_cell.y
		if cluster.y + dy < screen_rect.y &&
		   (screen_rect.y + screen_rect.height) - (md_cell.y + md_cell.height) >= cluster.height {
			dy = (md_cell.y + md_cell.height) - cluster.y
		}
	} else {
		dy = md_cell.y - nvim_cell.y
	}
	if cluster.width <= screen_rect.width {
		dx = clamp(dx, screen_rect.x - cluster.x, screen_rect.x + screen_rect.width - (cluster.x + cluster.width))
	} else {
		dx = screen_rect.x - cluster.x
	}
	if cluster.height <= screen_rect.height {
		dy = clamp(
			dy, screen_rect.y - cluster.y, screen_rect.y + screen_rect.height - (cluster.y + cluster.height),
		)
	} else {
		dy = screen_rect.y - cluster.y
	}
	return {math.round(dx), math.round(dy)}
}

// Translates a pointer point inside a shifted rich-Markdown float back into Neovim's unshifted grid
// coordinates so mouse clicks and wheel events hit the right cell inside completion/docs/hover floats.
@(private)
neovim_md_unmap_float_point :: proc(
	app: ^App,
	w: ^Window,
	pane: ^Neovim_Pane,
	origin: [2]f32,
	x, y: f32,
) -> (
	px, py: f32,
) {
	if !app.settings.neovim.rich_markdown || !pane.started || pane.exited {return x, y}
	s := &pane.client.screen
	cw, ch := w.metrics.cell_width, w.metrics.cell_height
	#reverse for &grid in s.grids {
		if grid.kind != .Float || !grid.focusable {continue}
		if neovim.markdown_float_hidden(&pane.client.markdown, grid.window) {continue}
		off := neovim_md_float_offset(app, w, pane, &grid, s, origin, w.metrics)
		gr := render.Rect {
			origin.x + f32(grid.column) * cw + off.x,
			origin.y + f32(grid.row) * ch + off.y,
			f32(grid.columns) * cw,
			f32(grid.rows) * ch,
		}
		if render.rect_contains(gr, x, y) {return x - off.x, y - off.y}
	}
	return x, y
}

@(private = "file")
neovim_md_hook_cursor :: proc(
	data: rawptr,
	grid: ^neovim.Grid_View,
	viewport: render.Rect,
) -> (
	cell: render.Rect,
	hidden: bool,
	override: bool,
) {
	ctx := (^Neovim_Md_Draw_Ctx)(data)
	mw := neovim.markdown_window_find(&ctx.pane.client.markdown, grid.window)
	if !neovim_md_active(ctx.app, mw) {return}
	buf := neovim.markdown_buffer_find(&ctx.pane.client.markdown, mw.buffer)
	if buf == nil {return}
	win, g := neovim_md_fit_window(ctx.app, ctx.w, ctx.pane, mw, buf, viewport)
	if win == nil {return}
	s := &ctx.pane.client.screen
	if s.cursor_grid == grid.id {
		win.nvim_cursor_row, win.nvim_cursor_col, win.nvim_cursor_valid = s.cursor_row, s.cursor_column, true
	}
	caret_src := neovim.markdown_pos_to_offset(buf, mw.cursor_line, mw.cursor_col)
	caret_disp := markdown.live_display(&win.document, caret_src)
	found: bool
	cell, found = views.markdown_caret_cell(&win.view, &win.document, caret_disp)
	if !found {return {}, true, true}
	cell.x += g.left
	cell.y += g.top - views.markdown_scroll_shown(&win.view)
	if cell.y + cell.height <= viewport.y || cell.y >= viewport.y + viewport.height {
		return {}, true, true
	}
	return cell, false, true
}

@(private = "file")
neovim_md_hook_draw :: proc(
	data: rawptr,
	grid: ^neovim.Grid_View,
	viewport: render.Rect,
	clip: render.Rect,
	list: ^render.Draw_List,
) -> (
	handled: bool,
	result: render.Build_Status,
) {
	ctx := (^Neovim_Md_Draw_Ctx)(data)
	app, w, pane := ctx.app, ctx.w, ctx.pane
	mw := neovim.markdown_window_find(&pane.client.markdown, grid.window)
	if !neovim_md_active(app, mw) {return false, .Ok}
	buf := neovim.markdown_buffer_find(&pane.client.markdown, mw.buffer)
	if buf == nil {return false, .Ok}
	win, g := neovim_md_fit_window(app, w, pane, mw, buf, viewport)
	if win == nil {return false, .Ok}
	if clip.width <= 0 || clip.height <= 0 {return true, .Ok}
	if render.push_layer(list, clip, 0) != .None {return true, .Ok}
	ui.draw_rect(list, {rect = clip, color = app.theme.pane})
	g_draw := g
	g_draw.area = clip
	find: views.Markdown_Find
	if len(win.hl_matches) > 0 {
		c := app.settings.colors
		selected := -1
		caret_src := neovim.markdown_pos_to_offset(buf, mw.cursor_line, mw.cursor_col)
		caret_disp := markdown.live_display(&win.document, caret_src)
		for m, idx in win.hl_matches {
			if caret_disp >= m.start && caret_disp < m.end {
				selected = idx
				break
			}
		}
		find = {
			matches             = win.hl_matches[:],
			selected            = selected,
			foreground          = colour.rgba(c.search_foreground),
			background          = colour.rgba(c.search_background),
			selected_background = colour.rgba(c.search_selected_background),
		}
	}
	hover_link := -1
	if h, ok := w.neovim_md_hover.(Neovim_Md_Link_Hover); ok && h.pane == pane.id && h.window == mw.window {
		hover_link = h.link
	}
	folds := views.Markdown_Folds{win.folds.folded[:], -1}
	if h, ok := w.neovim_md_hover.(Neovim_Md_Fold_Hover); ok && h.pane == pane.id && h.window == mw.window {
		folds.hover = h.heading
	}
	result = views.markdown_draw(
		&win.view, &win.document, g_draw, list, &w.ui_text, app.theme, find, hover_link, -1, folds,
		win.block_selection[:],
	)
	if result != .Ok {return true, result}
	views.markdown_outline_sync(&win.outline, &win.view, &win.document)
	outline_hover, open := w.neovim_md_hover.(Neovim_Md_Outline_Hover)
	open &&= outline_hover.pane == pane.id && outline_hover.window == mw.window
	result = views.markdown_outline_draw(
		&win.outline, &win.view, &win.document, g_draw, list, &w.ui_text, app.theme, open,
		open ? outline_hover.heading : -1, w.scale,
	)
	return true, result
}

// --- gj / gk visual-row stepping ---

// Processes pending gj/gk visual-row step requests from Neovim for `pane`.
@(private)
neovim_md_process_visual_moves :: proc(app: ^App, pane: ^Neovim_Pane) {
	if len(pane.client.markdown.visual_moves) == 0 {return}
	defer clear(&pane.client.markdown.visual_moves)
	for mv in pane.client.markdown.visual_moves {
		mw := neovim.markdown_window_find(&pane.client.markdown, mv.window)
		if !neovim_md_active(app, mw) {continue}
		buf := neovim.markdown_buffer_find(&pane.client.markdown, mw.buffer)
		win := neovim_md_win_find(pane, mv.window)
		if buf == nil || win == nil || len(win.view.lines) == 0 {continue}
		caret_src := neovim.markdown_pos_to_offset(buf, mw.cursor_line, mw.cursor_col)
		caret_disp := markdown.live_display(&win.document, caret_src)
		rect, row, found := views.markdown_caret_at(&win.view, &win.document, caret_disp)
		if !found {continue}
		x := win.goal_x >= 0 ? win.goal_x : rect.x
		target_row := clamp(row + mv.direction * mv.count, 0, len(win.view.lines) - 1)
		top, height := views.markdown_line_band(&win.view, target_row)
		disp_target := views.markdown_offset_near(&win.view, &win.document, x, top + height / 2)
		src_target := markdown.live_source(&win.document, disp_target)
		line, col := neovim.markdown_offset_to_pos(buf, src_target)
		win.goal_x = x
		if neovim.markdown_set_cursor(&pane.client, mv.window, line, col, keep_mode = true) != .None {
			neovim_lost(app)
			return
		}
	}
}

// --- zt / zz / zb ---

// Where each of zt, zz and zb puts the cursor's line, as views.markdown_scroll_align's `place`.
@(private = "file")
NEOVIM_MD_ALIGN_PLACE := [neovim.Markdown_Align]f32 {
	.Top    = 0,
	.Center = 0.5,
	.Bottom = 1,
}

// Scrolls each rich-Markdown page whose window ran zt, zz or zb so the cursor's line takes that place on
// the page, as Neovim places it in its own grid, which the page hides.
@(private)
neovim_md_process_aligns :: proc(app: ^App, pane: ^Neovim_Pane) {
	ms := &pane.client.markdown
	if len(ms.aligns) == 0 {return}
	defer clear(&ms.aligns)
	for request in ms.aligns {
		mw := neovim.markdown_window_find(ms, request.window)
		if !neovim_md_active(app, mw) {continue}
		buf := neovim.markdown_buffer_find(ms, mw.buffer)
		win := neovim_md_win_find(pane, request.window)
		if buf == nil || win == nil || len(win.view.lines) == 0 {continue}
		start, end := neovim.markdown_line_bounds(buf, request.line)
		caret_src := neovim.markdown_pos_to_offset(buf, request.line, request.column)
		caret_disp := markdown.live_display(&win.document, caret_src)
		caret, _, _ := views.markdown_caret_at(&win.view, &win.document, caret_disp)
		before := win.view.scroll
		visible := int(win.viewport.height)
		_ = views.markdown_scroll_align(
			&win.view, markdown.live_display(&win.document, start), markdown.live_display(&win.document, end),
			caret, NEOVIM_MD_ALIGN_PLACE[request.align], request.scrolloff * views.markdown_line(&win.view),
			visible,
		)
		neovim_md_glide(app, win, before, visible)
		// The command left the cursor on that line; its report must not scroll the page again.
		win.revealed_init = true
		win.revealed_line, win.revealed_col = request.line, request.column
	}
}

// --- Smooth scrolling ---

// Lets the page's drawing glide from scroll `before` to where it is now, as a Neovim window's text glides
// when Neovim scrolls it; at most a viewport `visible` high of it, so a long jump glides only its end. With
// smooth scrolling or animations off the page jumps.
@(private = "file")
neovim_md_glide :: proc(app: ^App, win: ^Neovim_Markdown_Win, before, visible: int) {
	if !app.animations || !app.settings.neovim.smooth_scroll {
		win.view.glide, win.glide_velocity = 0, 0
		return
	}
	if win.view.glide == 0 {win.glide_velocity = 0}
	reach := f32(max(visible, 0))
	win.view.glide = clamp(win.view.glide + f32(before - win.view.scroll), -reach, reach)
}

// Advances the glide of every rich-Markdown page of `pane` to `frame` on the spring Neovim's own windows
// scroll with, settling in about `duration`; true while any page moved. Without `enabled` they land.
@(private)
neovim_md_glide_animate :: proc(
	pane: ^Neovim_Pane,
	frame: render.Frame_Time,
	duration: time.Duration,
	enabled: bool,
) -> bool {
	m := &pane.markdown
	dt := f32(time.duration_seconds(frame.period))
	if m.glided != {} {dt = clamp(f32(time.duration_seconds(time.tick_diff(m.glided, frame.display))), 0, 0.1)}
	m.glided = frame.display
	length := f32(time.duration_seconds(duration))
	moved := false
	for win in m.windows {
		if win.view.glide == 0 {continue}
		moved = true
		if !enabled || frame.display == {} || length <= dt {
			win.view.glide, win.glide_velocity = 0, 0
			continue
		}
		term_view.neovim_spring_step(&win.view.glide, &win.glide_velocity, dt, length)
		if abs(win.view.glide) < 0.5 {win.view.glide, win.glide_velocity = 0, 0}
	}
	if !moved {m.glided = {}}
	return moved
}

// Whether a rich-Markdown page of `pane` is still gliding to its scroll.
@(private)
neovim_md_gliding :: proc(pane: ^Neovim_Pane) -> bool {
	for win in pane.markdown.windows {if win.view.glide != 0 {return true}}
	return false
}

// Resets stored visual goal_x for all rich-Markdown windows in `pane` after non-gj/gk input.
@(private)
neovim_md_reset_goal :: proc(pane: ^Neovim_Pane) {
	for win in pane.markdown.windows {win.goal_x = -1}
}

// --- Mouse hit-testing & interaction ---

// The topmost grid of `pane` that takes the mouse at (x, y), and where it is drawn: a float that takes no
// input, or that rich Markdown hides, lets the point through, and the base grid is never the one. Respects
// ext_multigrid z-order, so focusable floats (Snacks, Telescope, completion) win over the windows below.
@(private)
neovim_grid_at :: proc(
	app: ^App,
	w: ^Window,
	pane: ^Neovim_Pane,
	origin: [2]f32,
	x, y: f32,
) -> (
	grid: ^neovim.Grid_View,
	rect: render.Rect,
) {
	s := &pane.client.screen
	cw, ch := w.metrics.cell_width, w.metrics.cell_height
	rich := app.settings.neovim.rich_markdown
	#reverse for &candidate in s.grids {
		if candidate.kind == .Base {continue}
		off: [2]f32
		if candidate.kind == .Float {
			if !candidate.focusable {continue}
			if rich && neovim.markdown_float_hidden(&pane.client.markdown, candidate.window) {continue}
			off = neovim_md_float_offset(app, w, pane, &candidate, s, origin, w.metrics)
		}
		r := render.Rect {
			origin.x + f32(candidate.column) * cw + off.x,
			origin.y + f32(candidate.row) * ch + off.y,
			f32(candidate.columns) * cw,
			f32(candidate.rows) * ch,
		}
		if render.rect_contains(r, x, y) {return &candidate, r}
	}
	return
}

// The viewport of a Window grid drawn at `rect`: its rows between the top and bottom margins.
@(private)
neovim_window_viewport :: proc(w: ^Window, grid: ^neovim.Grid_View, rect: render.Rect) -> render.Rect {
	top, rows := term_view.neovim_viewport(grid)
	ch := w.metrics.cell_height
	return {rect.x, rect.y + f32(top) * ch, rect.width, f32(rows) * ch}
}

// The page a rich-Markdown window shows, or nil while Neovim draws the window itself.
@(private)
neovim_md_view :: proc(app: ^App, pane: ^Neovim_Pane, window: i64) -> ^views.Markdown_View {
	if !neovim_md_active(app, neovim.markdown_window_find(&pane.client.markdown, window)) {return nil}
	win := neovim_md_win_find(pane, window)
	return win != nil ? &win.view : nil
}

// Returns the rich-Markdown window under (x, y) inside `pane`; a float or a non-Markdown split above the
// point wins over it.
@(private = "file")
neovim_md_window_at :: proc(
	app: ^App,
	w: ^Window,
	pane: ^Neovim_Pane,
	shown: layout.Pane_Rect,
	x, y: f32,
) -> (
	mw: ^neovim.Markdown_Window,
	buf: ^neovim.Markdown_Buffer,
	win: ^Neovim_Markdown_Win,
	g: views.Markdown_Geometry,
	ok: bool,
) {
	if !app.settings.neovim.rich_markdown || !pane.started || pane.exited {return}
	box := neovim_box(app, w, shown)
	grid, rect := neovim_grid_at(app, w, pane, box.origin, x, y)
	if grid == nil || grid.kind != .Window {return}
	vp := neovim_window_viewport(w, grid, rect)
	if !render.rect_contains(vp, x, y) {return}
	mw = neovim.markdown_window_find(&pane.client.markdown, grid.window)
	if !neovim_md_active(app, mw) {return}
	buf = neovim.markdown_buffer_find(&pane.client.markdown, mw.buffer)
	if buf == nil {return}
	win, g = neovim_md_fit_window(app, w, pane, mw, buf, vp)
	if win == nil {return}
	return mw, buf, win, g, true
}

@(private = "file")
neovim_md_hover_set :: proc(w: ^Window, next: Neovim_Markdown_Hover) {
	if w.neovim_md_hover != next {w.neovim_md_hover, w.dirty = next, true}
}

@(private)
neovim_md_leave :: proc(w: ^Window) {
	neovim_md_hover_set(w, nil)
}

@(private = "file")
neovim_md_outline_under :: proc(
	w: ^Window,
	pane: ^Neovim_Pane,
	win: ^Neovim_Markdown_Win,
	g: views.Markdown_Geometry,
	x, y: f32,
) -> (
	heading: int,
	over: bool,
) {
	views.markdown_outline_sync(&win.outline, &win.view, &win.document)
	column, visible := views.markdown_outline_column(&win.outline, g, w.scale)
	if !visible {return -1, false}
	h, is_open := w.neovim_md_hover.(Neovim_Md_Outline_Hover)
	open := is_open && h.pane == pane.id && h.window == win.window
	bar := views.markdown_outline_bar_at(column, x, y)
	if !open && bar < 0 {return -1, false}
	panel := views.markdown_outline_panel(&win.outline, &win.document, column, g.area, &w.ui_text, w.scale)
	if !open {
		views.markdown_outline_reveal(
			&win.outline, panel, views.markdown_outline_current(&win.outline, &win.view), w.scale,
		)
	}
	if bar >= 0 {return views.markdown_outline_bar_heading(&win.outline, column, bar), true}
	return views.markdown_outline_row_at(&win.outline, panel, x, y, w.scale)
}

// The link a click at (x, y) opens, or -1. On revealed source lines (Insert/Visual), plain click places
// the cursor and Ctrl+click opens the link (matching D-094).
@(private = "file")
neovim_md_link_clicked :: proc(
	win: ^Neovim_Markdown_Win,
	g: views.Markdown_Geometry,
	x, y: f32,
	control: bool,
) -> int {
	link := views.markdown_link_at(&win.view, g, x, y)
	if link < 0 || control || win.built_to < win.built_from {return link}
	src := markdown.live_source(&win.document, views.markdown_offset_at(&win.view, &win.document, g, x, y))
	return src >= win.built_from && src <= win.built_to ? -1 : link
}

@(private = "file")
neovim_md_link_open :: proc(
	app: ^App,
	w: ^Window,
	pane: ^Neovim_Pane,
	mw: ^neovim.Markdown_Window,
	buf: ^neovim.Markdown_Buffer,
	win: ^Neovim_Markdown_Win,
	link: int,
) {
	buffer: [links.TARGET_BYTES]u8 = ---
	path := buf.path != "" ? buf.path : pane.file
	target, heading := target_from_link(win.document.links[link], path, buffer[:])
	file, local := target.(File_Target)
	switch {
	case !local:
		target_open(app, w, target)
	case path != "" && document_same(file.path, path):
		if heading != "" {
			if offset, found := markdown.heading_find(&win.document, heading); found {
				_ = markdown_fold_reveal_doc(&win.folds, &win.document, &win.revision, offset)
				_ = views.markdown_scroll_to_offset(&win.view, offset, int(win.viewport.height))
				src := markdown.live_source(&win.document, offset)
				line, col := neovim.markdown_offset_to_pos(buf, src)
				if neovim.markdown_set_cursor(&pane.client, mw.window, line, col) != .None {neovim_lost(app)}
				w.dirty = true
			}
		}
	case:
		target_open_file(app, w, file.path, heading)
	}
}

// Continues a rich-Markdown text drag, which this window owns; false when it has none.
@(private, require_results)
neovim_md_drag_hover :: proc(app: ^App, w: ^Window, e: input.Mouse_Move_Event) -> bool {
	drag := &app.neovim_md_drag
	if !drag.active || drag.window_id != w.id {return false}
	pane := neovim_find(app, drag.pane)
	if pane == nil {
		drag^ = {}
		return true
	}
	mw := neovim.markdown_window_find(&pane.client.markdown, drag.nvim_win)
	win := neovim_md_win_find(pane, drag.nvim_win)
	buf := mw != nil ? neovim.markdown_buffer_find(&pane.client.markdown, mw.buffer) : nil
	if mw == nil || buf == nil || win == nil {
		drag^ = {}
		return true
	}
	x, y := f32(e.x), f32(e.y)
	g := views.markdown_geometry(win.viewport, w.scale, app.markdown_style.column)
	clamped_y := clamp(y, g.area.y, max(g.area.y, g.area.y + g.area.height - 1))
	disp := views.markdown_offset_at(&win.view, &win.document, g, x, clamped_y)
	src := markdown.live_source(&win.document, disp)
	hl, hc := neovim.markdown_offset_to_pos(buf, src)
	if hl != drag.anchor_line || hc != drag.anchor_col || drag.linewise {
		if neovim.markdown_select_range(
			&pane.client, drag.nvim_win, drag.anchor_line, drag.anchor_col, hl, hc, drag.linewise,
		) != .None {
			neovim_lost(app)
		}
	}
	pointer_set(app, w, .Text)
	return true
}

// Handles hover over a rich-Markdown Neovim window. Returns true when handled.
@(private)
neovim_md_hover :: proc(
	app: ^App,
	w: ^Window,
	pane: ^Neovim_Pane,
	shown: layout.Pane_Rect,
	e: input.Mouse_Move_Event,
) -> bool {
	x, y := f32(e.x), f32(e.y)
	mw, _, win, g, ok := neovim_md_window_at(app, w, pane, shown, x, y)
	if !ok {
		neovim_md_leave(w)
		return false
	}
	hover: Neovim_Markdown_Hover
	shape := platform.Cursor_Shape.Text
	if heading, over := neovim_md_outline_under(w, pane, win, g, x, y); over {
		hover = Neovim_Md_Outline_Hover{pane.id, mw.window, heading}
		shape = heading >= 0 ? .Hand : .Arrow
	} else if link := neovim_md_link_clicked(win, g, x, y, .Control in e.modifiers); link >= 0 {
		hover, shape = Neovim_Md_Link_Hover{pane.id, mw.window, link}, .Hand
	} else if views.markdown_task_at(&win.view, &win.document, g, x, y) != markdown.NO_SOURCE {
		shape = .Hand
	} else if folding, on_chevron := views.markdown_fold_at(&win.view, &win.document, g, x, y); folding >= 0 {
		hover = Neovim_Md_Fold_Hover{pane.id, mw.window, folding}
		if on_chevron {shape = .Hand}
	}
	neovim_md_hover_set(w, hover)
	pointer_set(app, w, shape)
	return true
}

// Handles mouse press over a rich-Markdown Neovim window. Returns true when handled.
@(private)
neovim_md_press :: proc(
	app: ^App,
	w: ^Window,
	pane: ^Neovim_Pane,
	shown: layout.Pane_Rect,
	e: input.Mouse_Button_Event,
) -> bool {
	x, y := f32(e.x), f32(e.y)
	mw, buf, win, g, ok := neovim_md_window_at(app, w, pane, shown, x, y)
	if !ok {return false}
	if e.button == .Right {
		link := views.markdown_link_at(&win.view, g, x, y)
		if link >= 0 {
			buffer: [links.TARGET_BYTES]u8 = ---
			path := buf.path != "" ? buf.path : pane.file
			target, _ := target_from_link(win.document.links[link], path, buffer[:])
			gesture_swallow(w, .Right, .Neovim_Page)
			document_menu_open_target(app, w, shown.content, target, x, y)
			return true
		}
		return false
	}
	if e.button != .Left {return false}
	w.dirty = true
	neovim_md_reset_goal(pane)
	// Outline click jumps to heading and moves Neovim cursor there.
	if heading, over := neovim_md_outline_under(w, pane, win, g, x, y); over {
		if heading >= 0 {
			start := win.outline.headings[heading].start
			if markdown_fold_reveal_doc(&win.folds, &win.document, &win.revision, start) {
				markdown_folds_sync_doc(&win.folds, &win.document, win.revision)
				views.markdown_view_fit(
					&win.view, &win.document, win.revision, &w.ui_text, app.family, g.width, w.scale,
					win.folds.folded[:], app.markdown_style,
				)
			}
			_ = views.markdown_scroll_to_offset(&win.view, start, int(g.area.height))
			src := markdown.live_source(&win.document, start)
			line, col := neovim.markdown_offset_to_pos(buf, src)
			if neovim.markdown_set_cursor(&pane.client, mw.window, line, col) != .None {neovim_lost(app)}
		}
		return true
	}
	// Heading fold chevron click.
	if heading, on_chevron := views.markdown_fold_at(&win.view, &win.document, g, x, y); on_chevron {
		if markdown_fold_toggle_doc(&win.folds, &win.document, heading) {
			win.revision += 1
		}
		return true
	}
	// Link click (plain on rendered lines, Ctrl+click anywhere).
	if .Shift not_in e.modifiers || .Control in e.modifiers {
		if link := neovim_md_link_clicked(win, g, x, y, .Control in e.modifiers); link >= 0 {
			neovim_md_link_open(app, w, pane, mw, buf, win, link)
			return true
		}
	}
	// Task checkbox click: undoable Neovim edit via nvim_buf_set_text.
	if mark := views.markdown_task_at(&win.view, &win.document, g, x, y); mark != markdown.NO_SOURCE {
		text := neovim.markdown_buffer_text(buf)
		if mark >= 0 && mark < len(text) {
			next_ch: u8 = text[mark] == ' ' ? 'x' : ' '
			line1, col0 := neovim.markdown_offset_to_pos(buf, mark)
			if neovim.markdown_toggle_task(&pane.client, mw.buffer, line1 - 1, col0, next_ch) != .None {
				neovim_lost(app)
			}
		}
		return true
	}
	// Text click: double-click selects word (viw), triple-click selects line (V), single places cursor.
	disp := views.markdown_offset_at(&win.view, &win.document, g, x, y)
	src := markdown.live_source(&win.document, disp)
	line, col := neovim.markdown_offset_to_pos(buf, src)
	if .Shift not_in e.modifiers {
		if count := ui.click_run_count(w.neovim_md_clicks, pane.id, x, y, e.time_ns); count > 1 {
			at := w.neovim_md_clicks.at
			cl, cc := neovim.markdown_offset_to_pos(buf, at)
			w.neovim_md_clicks = {pane.id, x, y, e.time_ns, count, at}
			if count == 2 {
				if neovim.markdown_select_word(&pane.client, mw.window, cl, cc) != .None {neovim_lost(app)}
			} else {
				if neovim.markdown_select_line(&pane.client, mw.window, cl) != .None {neovim_lost(app)}
			}
			app.neovim_md_drag = {
				window_id   = w.id,
				pane        = pane.id,
				nvim_win    = mw.window,
				anchor_line = cl,
				anchor_col  = cc,
				linewise    = count >= 3,
				active      = true,
			}
			return true
		}
	}
	if .Shift in e.modifiers {
		if neovim.markdown_select_range(
			&pane.client, mw.window, mw.cursor_line, mw.cursor_col, line, col, false,
		) != .None {
			neovim_lost(app)
		}
		w.neovim_md_clicks = {}
	} else {
		if neovim.markdown_set_cursor(&pane.client, mw.window, line, col) != .None {neovim_lost(app)}
		w.neovim_md_clicks = {pane.id, x, y, e.time_ns, 1, src}
	}
	app.neovim_md_drag = {
		window_id   = w.id,
		pane        = pane.id,
		nvim_win    = mw.window,
		anchor_line = line,
		anchor_col  = col,
		active      = true,
	}
	return true
}

@(private)
neovim_md_release :: proc(app: ^App, w: ^Window) -> bool {
	if !app.neovim_md_drag.active || app.neovim_md_drag.window_id != w.id {return false}
	app.neovim_md_drag = {}
	return true
}

@(private)
neovim_md_cancel :: proc(app: ^App, w: ^Window) {
	if app.neovim_md_drag.active && app.neovim_md_drag.window_id == w.id {
		app.neovim_md_drag = {}
	}
}

// Handles mouse wheel over a rich-Markdown Neovim window (scrolls outline or Markdown_View).
@(private, require_results)
neovim_md_wheel :: proc(
	app: ^App,
	w: ^Window,
	pane: ^Neovim_Pane,
	shown: layout.Pane_Rect,
	e: input.Mouse_Wheel_Event,
) -> bool {
	x, y := f32(e.x), f32(e.y)
	mw, _, win, g, ok := neovim_md_window_at(app, w, pane, shown, x, y)
	if !ok {return false}
	rows := wheel_lines(&pane.wheel_remainder.y, e.delta_y)
	if rows == 0 {return true}
	// If the outline panel is open and overflows under the pointer, scroll it first.
	if h, open := w.neovim_md_hover.(Neovim_Md_Outline_Hover);
	   open && h.pane == pane.id && h.window == mw.window {
		if column, visible := views.markdown_outline_column(&win.outline, g, w.scale); visible {
			panel := views.markdown_outline_panel(&win.outline, &win.document, column, g.area, &w.ui_text, w.scale)
			if _, inside := views.markdown_outline_row_at(&win.outline, panel, x, y, w.scale); inside &&
			   views.markdown_outline_scrollable(panel) {
				if views.markdown_outline_wheel(&win.outline, panel, rows, w.scale) {
					row, _ := views.markdown_outline_row_at(&win.outline, panel, x, y, w.scale)
					neovim_md_hover_set(w, Neovim_Md_Outline_Hover{pane.id, mw.window, row})
					w.dirty = true
				}
				return true
			}
		}
	}
	before := win.view.scroll
	if views.markdown_scroll_by(&win.view, -rows * views.markdown_line(&win.view), int(g.area.height)) {
		neovim_md_glide(app, win, before, int(g.area.height))
		w.dirty = true
	}
	return true
}

// --- Settings sync, palette toggle, and opening Markdown files in Neovim ---

// Propagates neovim.rich_markdown setting changes to every running Neovim pane.
@(private)
neovim_markdown_settings_apply :: proc(app: ^App) {
	enabled := app.settings.neovim.rich_markdown
	for pane in app.neovim_panes {
		if !pane.started || pane.exited {continue}
		if neovim.markdown_set_global(&pane.client, enabled) != .None {neovim_lost(app)}
	}
}

// Palette command: toggles rich Markdown in the focused Neovim pane (window-local); with no Neovim pane
// focused it says so.
neovim_markdown_toggle_command :: proc(app: ^App, w: ^Window) {
	if pane := neovim_focused(app, w); pane != nil {
		if neovim.markdown_toggle_current(&pane.client) != .None {neovim_lost(app)}
		w.dirty = true
		return
	}
	notify(app, .Info, "Focus a Neovim pane to toggle rich Markdown rendering.")
}

// Whether opening a Markdown file should use a Neovim pane with rich Markdown rendering (D-111).
@(require_results)
markdown_uses_neovim :: proc(app: ^App) -> bool {
	return app.settings.markdown.editor == .Neovim && app.settings.neovim.rich_markdown && neovim_installed(app)
}

// Opens a verified Markdown file in a Neovim pane with AIODEV_ROLE=markdown and rich Markdown active,
// reusing an existing Neovim pane in `workspace` already showing that file.
@(private, require_results)
neovim_markdown_open_at :: proc(
	app: ^App,
	w: ^Window,
	workspace: ^Workspace,
	tab_index: int,
	node: layout.Node_Id,
	path: string,
	direction: Maybe(layout.Direction) = nil,
	ratio: f32 = 0.5,
	focus := true,
	floating := false,
	heading := "",
) -> bool {
	walk := workspace_panes(app, workspace)
	for shown, ok := workspace_pane_next(&walk); ok; shown, ok = workspace_pane_next(&walk) {
		if shown.content.kind != .Neovim {continue}
		pane := neovim_find(app, shown.content.id)
		if pane == nil || pane.exited {continue}
		file := neovim_file(pane)
		if file == "" || !document_same(file, path) {continue}
		if heading != "" {
			delete(pane.markdown.pending_heading)
			pane.markdown.pending_heading, _ = strings.clone(heading)
			if w != nil {w.dirty = true}
		}
		if focus && w != nil {
			if workspace.selected != shown.tab {tab_select(app, w, shown.tab)}
			pane_focus(app, w, shown.node)
		}
		return true
	}
	tree := &workspace.tabs[tab_index].tree
	placement: Pane_Placement = floating && !layout.is_floating(tree, node) ? .Float : .Split_Auto
	return neovim_markdown_place(
		app, w, workspace, tab_index, node, path, placement, focus, ratio, direction, heading,
	)
}

// Shows `path` in a new Neovim pane with rich Markdown at `placement` beside `node` of the workspace's tab
// at `tab_index`, as pane_place places content. An explicit --float names .Float here, which adds a float
// even beside a floating pane.
@(require_results)
neovim_markdown_place :: proc(
	app: ^App,
	w: ^Window,
	workspace: ^Workspace,
	tab_index: int,
	node: layout.Node_Id,
	path: string,
	placement: Pane_Placement,
	focus: bool,
	ratio: f32 = 0.5,
	direction: Maybe(layout.Direction) = nil,
	heading := "",
) -> bool {
	pane := neovim_pane_create(app, path, filepath_dir_or_home(path), markdown_pane = true)
	if pane == nil {return false}
	if heading != "" {pane.markdown.pending_heading, _ = strings.clone(heading)}
	content := layout.Content{.Neovim, pane.id}
	if !pane_place(app, w, workspace, tab_index, node, content, placement, focus, ratio, direction) {
		neovim_pane_remove(app, pane.id)
		return false
	}
	if w != nil {w.dirty = true}
	return true
}

@(private, require_results)
neovim_markdown_open_placed :: proc(
	app: ^App,
	w: ^Window,
	node: layout.Node_Id,
	path: string,
	placement: Pane_Placement,
) -> bool {
	acting, beside, found := pane_placement_window(app, w, node, placement)
	if !found {return false}
	tab := acting.workspace.selected
	return neovim_markdown_place(app, acting, acting.workspace, tab, beside, path, placement, true)
}

@(private = "file")
filepath_dir_or_home :: proc(path: string) -> string {
	dir := localpath_dir(path)
	return dir != "" ? dir : home_directory()
}

@(private = "file")
localpath_dir :: proc(path: string) -> string {
	i := strings.last_index_any(path, `\/`)
	if i <= 0 {return ""}
	return path[:i]
}
