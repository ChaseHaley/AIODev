package main

import "aio:layout"
import "aio:neovim"
import "aio:views"
import "cosmos:render"
import "cosmos:ui"

// The scrollbar of each Neovim window (WORK-703): the overlay bar of terminal and Markdown panes, on every
// window grid whose text runs past it while neovim.scrollbar is on. A window scrolls by buffer lines, as
// win_viewport reports them, and its bar asks Neovim for the line to show first; a rich-Markdown window
// scrolls its page by pixels, as a Markdown pane's bar does. A bar is named by its pane and Neovim window
// and shares the pane bars' hover, held thumb and held track press (pane_scrollbar.odin). It draws as its
// window's last layer, under every float; input finds it where the layout puts the window, and a float
// that takes the mouse covers it.

// What a window scrolls through: a rich-Markdown page in pixels, else the buffer in lines.
@(private = "file")
neovim_scroll_extent :: proc(
	app: ^App,
	pane: ^Neovim_Pane,
	grid: ^neovim.Grid_View,
	viewport: render.Rect,
) -> (
	extent: ui.Scroll_Extent,
	ok: bool,
) {
	if view := neovim_md_view(app, pane, grid.window); view != nil {
		return {views.markdown_total(view), int(viewport.height), view.scroll}, true
	}
	if grid.line_count <= 0 {return}
	return {grid.line_count, min(grid.botline, grid.line_count) - grid.topline, grid.topline}, true
}

// The bar of a window whose viewport is at `viewport`, when it shows one.
@(private = "file")
neovim_scrollbar_place :: proc(
	app: ^App,
	w: ^Window,
	pane: ^Neovim_Pane,
	grid: ^neovim.Grid_View,
	viewport: render.Rect,
) -> (
	bar: ui.Scrollbar,
	visible: bool,
) {
	if !app.settings.neovim.scrollbar || grid.kind != .Window {return}
	extent := neovim_scroll_extent(app, pane, grid, viewport) or_return
	state := pane_scrollbar_state(w, {.Neovim, pane.id}, grid.window)
	return ui.scrollbar_layout(viewport, extent, state, w.scale)
}

// The bar of Neovim window `window` in the shown pane, where the layout puts the window.
neovim_scrollbar_geometry :: proc(
	app: ^App,
	w: ^Window,
	shown: layout.Pane_Rect,
	window: i64,
) -> (
	bar: ui.Scrollbar,
	visible: bool,
) {
	pane := neovim_find(app, shown.content.id)
	if pane == nil || !pane.started || pane.exited {return}
	origin := pane_box(w.metrics, shown.rect, neovim_insets(app, w)).origin
	cw, ch := w.metrics.cell_width, w.metrics.cell_height
	for &grid in pane.client.screen.grids {
		if grid.kind != .Window || grid.window != window {continue}
		rect := render.Rect {
			origin.x + f32(grid.column) * cw, origin.y + f32(grid.row) * ch, f32(grid.columns) * cw,
			f32(grid.rows) * ch,
		}
		return neovim_scrollbar_place(app, w, pane, &grid, neovim_window_viewport(w, &grid, rect))
	}
	return
}

// The Neovim window whose bar is at (x, y) in the shown pane; a float that takes the mouse covers bars.
neovim_scrollbar_at :: proc(
	app: ^App,
	w: ^Window,
	shown: layout.Pane_Rect,
	x, y: f32,
) -> (
	window: i64,
	found: bool,
) {
	pane := neovim_find(app, shown.content.id)
	if pane == nil || !pane.started || pane.exited || !app.settings.neovim.scrollbar {return}
	origin := pane_box(w.metrics, shown.rect, neovim_insets(app, w)).origin
	grid, rect := neovim_grid_at(app, w, pane, origin, x, y)
	if grid == nil || grid.kind != .Window {return}
	bar, visible := neovim_scrollbar_place(app, w, pane, grid, neovim_window_viewport(w, grid, rect))
	if !visible || !ui.scrollbar_contains(bar, x, y) {return}
	return grid.window, true
}

// Scrolls Neovim window `window` of pane `id` to `offset` on its bar: a rich-Markdown page to that pixel,
// any other window so that line is its first.
neovim_scrollbar_scroll_to :: proc(app: ^App, id: u32, window: i64, offset: int) {
	pane := neovim_find(app, id)
	if pane == nil || !pane.started || pane.exited {return}
	if view := neovim_md_view(app, pane, window); view != nil {
		// The page follows the thumb at once, as a Markdown pane's does.
		view.scroll, view.glide = offset, 0
		return
	}
	for grid in pane.client.screen.grids {
		if grid.kind == .Window && grid.window == window && grid.topline == offset {return}
	}
	if neovim.scroll_window(&pane.client, window, offset) != .None {neovim_lost(app)}
}

// Draws a window's bar over its viewport, as term_view composes the window (Neovim_Window_Hook).
@(private)
neovim_scrollbar_hook_draw :: proc(
	data: rawptr,
	grid: ^neovim.Grid_View,
	viewport: render.Rect,
	list: ^render.Draw_List,
) {
	ctx := (^Neovim_Md_Draw_Ctx)(data)
	bar, visible := neovim_scrollbar_place(ctx.app, ctx.w, ctx.pane, grid, viewport)
	if !visible {return}
	state := pane_scrollbar_state(ctx.w, {.Neovim, ctx.pane.id}, grid.window)
	ui.scrollbar_draw(list, ctx.app.theme, bar, state)
}
