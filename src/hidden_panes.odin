package main

import "cosmos:input"
import "aio:layout"
import "cosmos:render"
import "aio:term"
import "aio:term_view"
import "aio:views"
import "core:log"
import "core:time"
import "cosmos:ui"
import "cosmos:host"

// While Zoom, Fill window or Fullscreen shows one tiled pane of a tab that has others, that pane's header
// carries a glyph of the tab's tiled layout. Hovering the glyph shows every tiled pane as the taskbar
// previews a program's windows: a tile for each in layout order, its badge, title and status dot over a
// live thumbnail of its content, whatever its kind, and the shown pane's ringed in the accent; clicking
// another shows it in the same view (D-087, WORK-686). The glyph only answers "here are your other panes":
// it looks the same in every view and does not leave it. The thumbnails stay while the pointer heads from
// the glyph to them (ui.Hover_Reveal).

// The thumbnails' reveal from the glyph, the tile under the pointer, and while the thumbnails show, a
// render state for each terminal they draw.
Hidden_Panes_State :: struct {
	reveal:   ui.Hover_Reveal,
	hovered:  Maybe(int),
	previews: [dynamic]Hidden_Pane_Preview,
}

// A terminal's own view of its screen for its thumbnail, apart from the view its pane draws with.
@(private)
Hidden_Pane_Preview :: struct {
	content: layout.Content,
	view:    term_view.View,
	// Drawn by the frame being built, so the pass that ends the frame keeps it.
	used:    bool,
}

// The glyph and thumbnails of the pane a window's view shows alone, built in temporary memory. `placed`
// puts the shown pane where it is and every other tiled pane where the split view would.
@(private = "file")
Hidden_Panes :: struct {
	glyph, surface: render.Rect,
	panes:          []views.Hidden_Pane,
	placed:         []layout.Pane_Rect,
	tiles:          []views.Hidden_Panes_Tile,
}

// A tiled pane its window's view shows alone, in a tab with other tiled panes.
hidden_panes_glyph_shown :: proc(w: ^Window, pane: layout.Pane_Rect) -> bool {
	if pane.floating || !pane_view_solo(w) {return false}
	tree := window_tree(w)
	return tree != nil && pane.node == layout.focus_tiled(tree) && layout.shown_pane_count(tree) > 1
}

// Every tiled pane of the tab: the shown one where it is, the others placed as the split view would place
// them, one with a grid at that grid's size (hidden_pane_grid_size); false while no pane carries the glyph.
@(private = "file")
hidden_panes_of :: proc(app: ^App, w: ^Window) -> (h: Hidden_Panes, ok: bool) {
	for pane in window_tiled_rects(w) {
		if !hidden_panes_glyph_shown(w, pane) {continue}
		h.glyph = pane_header_layout(w, pane).widget
		area := window_content_area(app, w)
		if h.glyph.width <= 0 || area.width <= 0 || area.height <= 0 {return}
		rects := make([dynamic]layout.Pane_Rect, context.temp_allocator)
		layout.compute(window_tree(w), area, window_gap(app, w), &rects)
		h.placed = rects[:]
		h.panes = make([]views.Hidden_Pane, len(rects), context.temp_allocator)
		for &placed, i in rects {
			r := placed.rect
			entry := workspace_session_for_content(app, placed.content)
			grid, kept := hidden_pane_grid_size(app, w, placed.content, entry)
			if placed.node == pane.node {
				placed.rect = pane.rect
			} else if kept {
				placed.rect.width, placed.rect.height = grid.x, grid.y
			}
			body := pane_body_rect(w, placed)
			status, _ := pane_status_line(app, content_status(app, placed.content, entry))
			h.panes[i] = {
				rect   = {(r.x - area.x) / area.width, (r.y - area.y) / area.height,
					r.width / area.width, r.height / area.height},
				size   = {body.width, body.height},
				title  = content_pane_title(app, entry, placed.content),
				status = status,
				shown  = placed.node == pane.node,
			}
		}
		h.tiles = make([]views.Hidden_Panes_Tile, len(h.panes), context.temp_allocator)
		size := [2]f32{f32(w.width), f32(w.height)}
		h.surface = views.hidden_panes_flyout_layout(h.glyph, h.panes, size.x, size.y, w.scale, h.tiles)
		return h, true
	}
	return
}

// A hidden terminal or Neovim keeps the grid it had when it last showed, which the view shows again if it
// is chosen. Its thumbnail draws it at that grid's size, so it shows the whole screen; false for any other
// pane, or before the grid is sized.
@(private = "file")
hidden_pane_grid_size :: proc(
	app: ^App,
	w: ^Window,
	content: layout.Content,
	entry: ^Session_Entry,
) -> (
	size: [2]f32,
	ok: bool,
) {
	columns, rows: int
	insets: Pane_Insets
	#partial switch content.kind {
	case .Terminal:
		if entry == nil {return}
		g := term.geometry(entry.session)
		columns, rows, insets = int(g.columns), int(g.rows), pane_insets(app, w, entry)
	case .Neovim:
		pane := neovim_find(app, content.id)
		if pane == nil || pane.exited {return}
		columns, rows = int(pane.client.screen.columns), int(pane.client.screen.rows)
		insets = neovim_insets(app, w)
	case:
		return
	}
	if columns <= 0 || rows <= 0 {return}
	padding := 2 * insets.padding
	return {
			f32(columns) * w.metrics.cell_width + padding,
			f32(rows) * w.metrics.cell_height + padding + insets.header + insets.footer,
		},
		true
}

// Draws the glyph into its place in the shown pane's header.
hidden_panes_glyph_draw :: proc(app: ^App, w: ^Window, box: render.Rect) {
	h, ok := hidden_panes_of(app, w)
	if !ok {return}
	views.hidden_panes_glyph_draw(&w.list, app.theme, box, h.panes, w.hidden_panes.reveal.open, w.scale)
}

// Draws the thumbnails above the panes while they show: the flyout and each tile's row, each pane's content
// shrunk into its tile, then the thumbnails' outlines.
hidden_panes_draw :: proc(app: ^App, w: ^Window) -> render.Build_Status {
	if !w.hidden_panes.reveal.open {return .Ok}
	h, ok := hidden_panes_of(app, w)
	if !ok {return .Ok}
	for &pane, i in h.panes {
		entry := workspace_session_for_content(app, h.placed[i].content)
		badge, result := content_badge(app, entry, h.placed[i].content, ui.ICON_BUTTON * w.scale)
		if result != .Ok {return result}
		pane.icon, pane.glyph, pane.atlas = badge.icon, badge.glyph, badge.atlas
	}
	width, height := f32(w.width), f32(w.height)
	hovered := w.hidden_panes.hovered.? or_else -1
	open, result := views.hidden_panes_flyout_open(
		&w.list, &w.ui_text, app.theme, h.surface, h.tiles, h.panes, hovered, width, height, w.scale,
	)
	if !open || result != .Ok {return result}
	for &preview in w.hidden_panes.previews {preview.used = false}
	// A thumbnail shows the pane as it is, not as the pointer over the flyout would hover it.
	pointer := w.pointer
	w.pointer = {-width, -height}
	defer w.pointer = pointer
	for pane, i in h.panes {
		result = hidden_pane_thumbnail_draw(app, w, h.placed[i], h.tiles[i].thumbnail, pane.shown)
		if result != .Ok {
			return result
		}
	}
	hidden_panes_previews_prune(w)
	web_overlay_split_over_pages(w)
	views.hidden_panes_flyout_finish(&w.list, app.theme, h.surface, h.tiles, h.panes, w.scale)
	_ = render.push_layer(&w.list, {0, 0, width, height})
	return .Ok
}

// Draws `pane` below its header where it is laid out, then shrinks the drawing, and a hidden web pane's
// page, into `thumbnail`. The shown web pane's page stays in its pane, so its thumbnail has the page's
// frame only.
@(private = "file")
hidden_pane_thumbnail_draw :: proc(
	app: ^App,
	w: ^Window,
	pane: layout.Pane_Rect,
	thumbnail: render.Rect,
	shown: bool,
) -> render.Build_Status {
	body := pane_body_rect(w, pane)
	if body.width < 1 || body.height < 1 || thumbnail.width < 1 || thumbnail.height < 1 {return .Ok}
	factor := thumbnail.width / body.width
	mark := render.draw_mark(&w.list)
	if render.push_layer(&w.list, body, views.hidden_panes_thumbnail_radius(w.scale) / factor) != .None {
		return .Ok
	}
	card := len(w.list.rects)
	_ = render.push_rect(&w.list, {rect = body, color = app.theme.pane})
	page := pane.content.kind == .Web ? web_find(app, pane.content.id) : nil
	placement: Web_Placement
	if page != nil {placement = page.placement}
	background, result := hidden_pane_content_draw(app, w, pane)
	if page != nil && shown {page.placement = placement}
	if result != .Ok {return result}
	if card < len(w.list.rects) {w.list.rects[card].color = background}
	render.draw_scale(&w.list, mark, {body.x, body.y}, factor)
	render.draw_translate(&w.list, mark, {thumbnail.x - body.x, thumbnail.y - body.y}, thumbnail)
	if page != nil && !shown {
		origin := [2]f32{thumbnail.x - body.x * factor, thumbnail.y - body.y * factor}
		web_page_shrink(app, w, pane.content.id, factor, origin)
	}
	return .Ok
}

// Draws what `pane` shows, as its own view would at its place, and returns its background.
@(private = "file")
hidden_pane_content_draw :: proc(
	app: ^App,
	w: ^Window,
	pane: layout.Pane_Rect,
) -> (
	background: render.Color,
	result: render.Build_Status,
) {
	background = app.theme.pane
	switch pane.content.kind {
	case .Terminal:
		entry := workspace_session_for_content(app, pane.content)
		view := hidden_panes_preview(w, pane.content)
		if entry == nil || view == nil {return}
		style := terminal_style(app, w, pane)
		// The thumbnail's own view starts with no cursor, which must not fly in from its corner.
		style.cursor_effects = {}
		box := pane_box(w.metrics, pane.rect, pane_insets(app, w, entry))
		frame: term_view.Frame
		frame, result = term_view.build(
			view, entry.session, app.fonts, &app.cache, &w.list, box.origin, w.metrics, style, w.frame,
		)
		if held, ok := frame.capture.(term.Capture_Held); ok {capture_hold_note(w, held.until)}
		background = frame.background
	case .Settings:
		result = settings_pane_draw(app, w, pane)
	case .Markdown:
		_, result = markdown_pane_draw(app, w, pane)
	case .Changes:
		_, result = changes_pane_draw(app, w, pane)
	case .Web:
		result = web_pane_draw(app, w, pane)
	case .Neovim:
		frame: term_view.Neovim_Frame
		frame, result = neovim_pane_draw(app, w, pane, pane.rect)
		background = frame.background
	}
	return
}

// Whether the open thumbnails show the hidden pane holding `content`, or with no content, any web page.
hidden_panes_previewing :: proc(app: ^App, w: ^Window, content: Maybe(layout.Content) = nil) -> bool {
	if !w.hidden_panes.reveal.open {return false}
	h, ok := hidden_panes_of(app, w)
	if !ok {return false}
	for placed, i in h.placed {
		if h.panes[i].shown {continue}
		if wanted, given := content.?; given ? placed.content == wanted : placed.content.kind == .Web {
			return true
		}
	}
	return false
}

// The thumbnail render state for `content`, made the first time the flyout shows it; nil when it cannot be
// made.
@(private = "file")
hidden_panes_preview :: proc(w: ^Window, content: layout.Content) -> ^term_view.View {
	previews := &w.hidden_panes.previews
	for &preview in previews {
		if preview.content == content {
			preview.used = true
			return &preview.view
		}
	}
	preview := Hidden_Pane_Preview{content = content, used = true}
	if !term_view.create(&preview.view) {
		log.error("creating a hidden pane preview failed")
		return nil
	}
	if _, err := append(previews, preview); err != nil {
		term_view.destroy(&preview.view)
		log.error("storing a hidden pane preview failed")
		return nil
	}
	return &previews[len(previews) - 1].view
}

// Drops the previews of panes the flyout no longer shows.
@(private = "file")
hidden_panes_previews_prune :: proc(w: ^Window) {
	previews := &w.hidden_panes.previews
	for i := len(previews) - 1; i >= 0; i -= 1 {
		if previews[i].used {continue}
		term_view.destroy(&previews[i].view)
		unordered_remove(previews, i)
	}
}

// Releases every preview, as the flyout closes, and their storage, as the window goes.
hidden_panes_previews_clear :: proc(w: ^Window) {
	for &preview in w.hidden_panes.previews {term_view.destroy(&preview.view)}
	clear(&w.hidden_panes.previews)
}

hidden_panes_destroy :: proc(w: ^Window) {
	hidden_panes_previews_clear(w)
	delete(w.hidden_panes.previews)
}

// Adds the generations of the hidden terminals the open flyout shows, so their output redraws it.
hidden_panes_generation :: proc(app: ^App, w: ^Window) -> (generation: u64) {
	for preview in w.hidden_panes.previews {
		if entry := workspace_session_for_content(app, preview.content); entry != nil {
			generation += term.generation(entry.session)
		}
	}
	return
}

// Whether the point is on the glyph, or on the open flyout, and the tile under it, or -1.
@(private = "file")
hidden_panes_hit :: proc(app: ^App, w: ^Window, x, y: f32) -> (h: Hidden_Panes, cell: int, on: bool) {
	cell = -1
	ok: bool
	if h, ok = hidden_panes_of(app, w); !ok {return}
	if render.rect_contains(h.glyph, x, y) {return h, cell, true}
	if !w.hidden_panes.reveal.open || !render.rect_contains(h.surface, x, y) {return}
	for tile, i in h.tiles {
		if render.rect_contains(tile.rect, x, y) {cell = i; break}
	}
	return h, cell, true
}

@(private = "file")
hidden_panes_close :: proc(w: ^Window) {
	if !w.hidden_panes.reveal.open && w.hidden_panes.hovered == nil {return}
	ui.hover_reveal_close(&w.hidden_panes.reveal)
	hidden_panes_previews_clear(w)
	w.hidden_panes.hovered, w.dirty = nil, true
}

// An aim at the flyout that stopped short of it hides the flyout.
hidden_panes_tick :: proc(w: ^Window, now: time.Tick) {
	if !ui.hover_reveal_tick(&w.hidden_panes.reveal, now) {return}
	if !w.hidden_panes.reveal.open {hidden_panes_previews_clear(w)}
	w.hidden_panes.hovered, w.dirty = nil, true
}

hidden_panes_deadline :: proc(w: ^Window) -> (time.Tick, bool) {
	return ui.hover_reveal_deadline(w.hidden_panes.reveal)
}

// Hidden panes pointer surface: the glyph opens the flyout, which stays while the pointer is on it or
// heading to it, and a tile shows its pane on press.

@(private)
hidden_panes_claims :: proc(app: ^App, w: ^Window, x, y: f32) -> bool {
	_, _, on := hidden_panes_hit(app, w, x, y)
	return on
}

// Every move reaches the reveal, whichever surface owns it, so an aim crossing a pane can keep the flyout.
@(private)
hidden_panes_hover :: proc(app: ^App, w: ^Window, owner: Pointer_Target, e: input.Mouse_Move_Event) {
	point := [2]f32{f32(e.x), f32(e.y)}
	h, cell, on := hidden_panes_hit(app, w, point.x, point.y)
	if h.glyph.width <= 0 {
		hidden_panes_close(w)
		return
	}
	mine := owner == .Hidden_Panes && on
	on_glyph := mine && render.rect_contains(h.glyph, point.x, point.y)
	reveal := &w.hidden_panes.reveal
	on_map := mine && !on_glyph
	slack := ui.HOVER_AIM_SLACK * w.scale
	now := host.clock_now(&app.clock)
	changed := ui.hover_reveal_move(reveal, point, on_glyph, on_map, false, h.glyph, h.surface, slack, now)
	hovered: Maybe(int)
	if reveal.open && mine && cell >= 0 {hovered = cell}
	if changed || hovered != w.hidden_panes.hovered {w.hidden_panes.hovered, w.dirty = hovered, true}
	if owner == .Hidden_Panes {pointer_set(app, w, hovered != nil ? .Hand : .Arrow)}
}

// The flyout takes both halves of a click; a press on another pane's tile shows that pane in the same view,
// and on the shown pane's only closes the flyout.
@(private)
hidden_panes_press :: proc(app: ^App, w: ^Window, e: input.Mouse_Button_Event) {
	gesture_swallow(w, e.button, .Hidden_Panes)
	if e.button != .Left {return}
	h, cell, _ := hidden_panes_hit(app, w, f32(e.x), f32(e.y))
	if cell < 0 {return}
	hidden_panes_close(w)
	if !h.panes[cell].shown {pane_focus(app, w, h.placed[cell].node)}
}

@(private)
hidden_panes_leave :: proc(_: ^App, w: ^Window) {
	hidden_panes_close(w)
}

when AIO_CONTROL {
	hidden_panes_state_report :: proc(r: ^State_Report, app: ^App, w: ^Window) {
		h, ok := hidden_panes_of(app, w)
		state_rect(r, "panes.hidden_glyph", ok ? h.glyph : {})
		state_rect(r, "panes.hidden_map", ok && w.hidden_panes.reveal.open ? h.surface : {})
		state_value(r, "panes.hidden_map_hover", w.hidden_panes.hovered.? or_else -1)
		state_value(r, "panes.hidden_map_aiming", w.hidden_panes.reveal.aiming)
		// Each pane's tile by its place in the tab's layout, so a drive can point at one.
		if ok && w.hidden_panes.reveal.open {
			for tile, i in h.tiles {state_rect(r, state_key("panes.hidden_tile.%d", i), tile.rect)}
		}
	}
}
