package main

import "cosmos:input"
import "aio:layout"
import "cosmos:render"
import "aio:term"
import "aio:term_view"
import "aio:views"
import "core:log"
import "core:math"
import "core:time"
import "cosmos:ui"
import "cosmos:host"

// While Zoom, Fill window or Fullscreen shows part of a tab's tiled panes, one pane or one place with tabs,
// the focused pane's header carries a glyph of the tab's tiled layout. Hovering the glyph shows a map of
// every tiled pane, each card labelled with the pane's badge, title and status dot over a live, shrunk
// preview of its content, whatever its kind, and over each place with tabs a tick per tab; the shown panes'
// cards are ringed in the accent, and clicking another shows it in the same view (D-087, D-089, WORK-686,
// WORK-696). The glyph only answers "here are your other panes": it looks the same in every view and does
// not leave it. The map stays while the pointer heads from the glyph to it (ui.Hover_Reveal).

// The map's reveal from the glyph, the map cell under the pointer, and while the map shows, a render state
// for each terminal it previews and the schedule of the shown web page's snapshots.
Hidden_Panes_State :: struct {
	reveal:   ui.Hover_Reveal,
	hovered:  Maybe(int),
	previews: [dynamic]Hidden_Pane_Preview,
	snapshot: Hidden_Panes_Snapshot,
}

// The shown pane's page stays live in the pane, so its card shows snapshots of it instead, asked for every
// HIDDEN_PANES_SNAPSHOT_EVERY while the map shows it: the web pane by id (0 for none), the size its card
// draws the page at in pixels, and when to ask next.
@(private)
Hidden_Panes_Snapshot :: struct {
	page: u32,
	size: [2]i32,
	due:  time.Tick,
}

@(private = "file")
HIDDEN_PANES_SNAPSHOT_EVERY :: 250 * time.Millisecond

// A terminal's own view of its screen for its preview, apart from the view its pane draws with.
@(private)
Hidden_Pane_Preview :: struct {
	content: layout.Content,
	view:    term_view.View,
	// Drawn by the frame being built, so the pass that ends the frame keeps it.
	used:    bool,
}

// The glyph and map of the panes a window's view shows, built in temporary memory. `placed` puts the shown
// panes where they are and every other tiled pane where the split view would, for its preview; `places`
// are the tab's places with tabs.
@(private = "file")
Hidden_Panes :: struct {
	glyph, surface: render.Rect,
	panes:          []views.Hidden_Pane,
	places:         []views.Hidden_Place,
	placed:         []layout.Pane_Rect,
	cells:          []render.Rect,
}

// The focused tiled pane of a view that shows only part of its tab's tiled panes.
hidden_panes_glyph_shown :: proc(w: ^Window, pane: layout.Pane_Rect) -> bool {
	if pane.floating || pane_view_shows(w) == .None {return false}
	tree := window_tree(w)
	if tree == nil || pane.node != layout.focus_tiled(tree) {return false}
	return layout.shown_pane_count(tree) > len(window_tiled_rects(w))
}

// Every tiled pane of the tab: the shown ones where they are, the others placed as the split view would
// place them, one with a grid at that grid's size (hidden_pane_grid_size); false while no pane carries the
// glyph.
@(private = "file")
hidden_panes_of :: proc(app: ^App, w: ^Window) -> (h: Hidden_Panes, ok: bool) {
	tiled := window_tiled_rects(w)
	for pane in tiled {
		if !hidden_panes_glyph_shown(w, pane) {continue}
		h.glyph = pane_header_layout(w, pane).widget
		area := window_content_area(app, w)
		if h.glyph.width <= 0 || area.width <= 0 || area.height <= 0 {return}
		tree := window_tree(w)
		rects := make([dynamic]layout.Pane_Rect, context.temp_allocator)
		stacks := make([dynamic]layout.Stack_Rect, context.temp_allocator)
		layout.compute(tree, area, window_gap(app, w), &rects, window_stack_frame(app, w), &stacks)
		fraction :: proc(r, area: layout.Rect) -> render.Rect {
			return {(r.x - area.x) / area.width, (r.y - area.y) / area.height, r.width / area.width,
				r.height / area.height}
		}
		h.placed = rects[:]
		h.panes = make([]views.Hidden_Pane, len(rects), context.temp_allocator)
		for &placed, i in rects {
			r := placed.rect
			entry := workspace_session_for_content(app, placed.content)
			grid, kept := hidden_pane_grid_size(app, w, placed.content, entry)
			live, shown := hidden_panes_live(tiled, placed.node).?
			if shown {
				placed.rect = live
			} else if kept {
				placed.rect.width, placed.rect.height = grid.x, grid.y
			}
			status, _ := pane_status_line(app, content_status(app, placed.content, entry))
			h.panes[i] = {
				rect   = fraction(r, area),
				title  = content_pane_title(app, entry, placed.content),
				status = status,
				shown  = shown,
			}
		}
		unit := pane_view_unit(w)
		h.places = make([]views.Hidden_Place, len(stacks), context.temp_allocator)
		for stack, i in stacks {
			h.places[i] = {
				strip   = fraction(stack.strip, area),
				tabs    = layout.stack_count(tree, stack.root),
				shown   = layout.stack_index(tree, layout.stack_shown_tab(tree, stack.root)),
				current = stack.root == unit,
			}
		}
		h.surface = views.hidden_panes_map_rect(
			h.glyph, {area.width, area.height}, f32(w.width), f32(w.height), w.scale,
		)
		h.cells = make([]render.Rect, len(h.panes), context.temp_allocator)
		views.hidden_panes_map_cells(h.surface, h.panes, w.scale, h.cells)
		return h, true
	}
	return
}

// Where the view shows tiled pane `node` now, among `tiled`; nil when it does not show it.
@(private = "file")
hidden_panes_live :: proc(tiled: []layout.Pane_Rect, node: layout.Node_Id) -> Maybe(layout.Rect) {
	for pane in tiled {
		if pane.node == node {return pane.rect}
	}
	return nil
}

// A hidden terminal or Neovim keeps the grid it had when it last showed, which the view shows again if it
// is chosen. Its preview draws it at that grid's size, so it shows the whole screen; false for any other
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
	switch content.kind {
	case .Terminal:
		if entry == nil {return}
		g := term.geometry(entry.session)
		columns, rows, insets = int(g.columns), int(g.rows), pane_insets(app, w, entry)
	case .Neovim:
		pane := neovim_find(app, content.id)
		if pane == nil || pane.exited {return}
		columns, rows = neovim_screen_size(pane)
		insets = neovim_insets(app, w)
	case .Settings, .Markdown, .Changes, .Web:
		return
	}
	if columns <= 0 || rows <= 0 {return}
	return pane_surface_for_grid(w.metrics, insets, columns, rows), true
}

// Draws the glyph into its place in the shown pane's header.
hidden_panes_glyph_draw :: proc(app: ^App, w: ^Window, box: render.Rect) {
	h, ok := hidden_panes_of(app, w)
	if !ok {return}
	views.hidden_panes_glyph_draw(
		&w.list, app.theme, box, h.panes, h.places, w.hidden_panes.reveal.open, w.scale,
	)
}

// Draws the map above the panes while it shows: the cards, each pane's live preview in its card, then each
// card's label and ring.
hidden_panes_draw :: proc(app: ^App, w: ^Window) -> render.Build_Status {
	if !w.hidden_panes.reveal.open {return .Ok}
	h, ok := hidden_panes_of(app, w)
	if !ok {return .Ok}
	for &pane, i in h.panes {
		entry := workspace_session_for_content(app, h.placed[i].content)
		badge, result := content_badge(app, entry, h.placed[i].content, ui.ICON_INDICATOR * w.scale)
		if result != .Ok {return result}
		pane.icon, pane.glyph, pane.atlas = badge.icon, badge.glyph, badge.atlas
	}
	width, height := f32(w.width), f32(w.height)
	if !views.hidden_panes_map_open(&w.list, app.theme, h.surface, h.cells, width, height, w.scale) {
		return .Ok
	}
	views.hidden_panes_map_places(&w.list, app.theme, h.surface, h.places, w.scale)
	for &preview in w.hidden_panes.previews {preview.used = false}
	w.hidden_panes.snapshot.page = 0
	// A preview shows the pane as it is, not as the pointer over the map would hover it.
	pointer := w.pointer
	w.pointer = {-width, -height}
	defer w.pointer = pointer
	for pane, i in h.panes {
		if result := hidden_pane_preview_draw(app, w, h.placed[i], h.cells[i], pane.shown); result != .Ok {
			return result
		}
	}
	hidden_panes_previews_prune(w)
	web_overlay_split_over_pages(w)
	hovered := w.hidden_panes.hovered.? or_else -1
	return views.hidden_panes_map_labels(
		&w.list, &w.ui_text, app.theme, h.surface, h.cells, h.panes, hovered, w.scale,
	)
}

// Fills `card` with the pane's background and draws `pane` below its header where it is laid out, shrunk to
// fit under the card's label band and centred there, with a hidden web pane's page. The shown web pane's
// page stays in its pane, so its card shows the page's last snapshot.
@(private = "file")
hidden_pane_preview_draw :: proc(
	app: ^App,
	w: ^Window,
	pane: layout.Pane_Rect,
	card: render.Rect,
	shown: bool,
) -> render.Build_Status {
	body := pane_body_rect(w, pane)
	area := views.hidden_panes_card_preview(&w.ui_text, card, w.scale)
	if body.width < 1 || body.height < 1 || area.width < 1 || area.height < 1 {return .Ok}
	factor := min(area.width / body.width, area.height / body.height)
	size := [2]f32{math.round(body.width * factor), math.round(body.height * factor)}
	at := [2]f32{area.x + (area.width - size.x) / 2, area.y + (area.height - size.y) / 2}
	at = {math.round(at.x), math.round(at.y)}
	shrunk := render.Rect{at.x, at.y, size.x, size.y}
	if render.push_layer(&w.list, card, views.hidden_panes_card_radius(card, w.scale)) != .None {return .Ok}
	fill := len(w.list.rects)
	// A preview is a card of its own, not the pane over the desktop: under glass its fill is opaque so
	// the content stays readable over whatever shows through the map.
	fill_color := app.theme.pane
	if app.theme.glass.on {fill_color.a = 1}
	_ = render.push_rect(&w.list, {rect = card, color = fill_color})
	mark := render.draw_mark(&w.list)
	if render.push_layer(&w.list, body) != .None {return .Ok}
	page: ^Web_Pane
	switch pane.content.kind {
	case .Web: page = web_find(app, pane.content.id)
	case .Terminal, .Settings, .Markdown, .Changes, .Neovim:
	}
	placement: Web_Placement
	if page != nil {placement = page.placement}
	background, result := hidden_pane_content_draw(app, w, pane)
	if page != nil && shown {
		page.placement = placement
		web_snapshot_draw(app, w, page.id, pane.rect)
		w.hidden_panes.snapshot.page = page.id
		w.hidden_panes.snapshot.size = web_page_size(app, w, page.id, pane.rect, factor)
	}
	if result != .Ok {return result}
	if fill < len(w.list.rects) {
		fill_color = background
		if app.theme.glass.on {fill_color.a = 1}
		w.list.rects[fill].color = fill_color
	}
	render.draw_scale(&w.list, mark, {body.x, body.y}, factor)
	render.draw_translate(&w.list, mark, {at.x - body.x, at.y - body.y}, shrunk)
	if page != nil && !shown {
		web_page_shrink(app, w, page.id, factor, at - [2]f32{body.x, body.y} * factor)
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
		// The preview's own view starts with no cursor, which must not fly in from its corner.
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

// Whether the open map previews the hidden pane holding `content`, or with no content, any web page.
hidden_panes_previewing :: proc(app: ^App, w: ^Window, content: Maybe(layout.Content) = nil) -> bool {
	if !w.hidden_panes.reveal.open {return false}
	h, ok := hidden_panes_of(app, w)
	if !ok {return false}
	for placed, i in h.placed {
		if h.panes[i].shown {continue}
		if wanted, given := content.?; given {
			if placed.content == wanted {return true}
			continue
		}
		switch placed.content.kind {
		case .Web: return true
		case .Terminal, .Settings, .Markdown, .Changes, .Neovim:
		}
	}
	return false
}

// The preview render state for `content`, made the first time the map shows it; nil when it cannot be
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

// Drops the previews of panes the map no longer shows.
@(private = "file")
hidden_panes_previews_prune :: proc(w: ^Window) {
	previews := &w.hidden_panes.previews
	for i := len(previews) - 1; i >= 0; i -= 1 {
		if previews[i].used {continue}
		term_view.destroy(&previews[i].view)
		unordered_remove(previews, i)
	}
}

// Releases every preview and stops the snapshots, as the map closes, and the previews' storage, as the
// window goes; the next opening asks for a snapshot at once.
hidden_panes_previews_clear :: proc(w: ^Window) {
	for &preview in w.hidden_panes.previews {term_view.destroy(&preview.view)}
	clear(&w.hidden_panes.previews)
	w.hidden_panes.snapshot = {}
}

hidden_panes_destroy :: proc(w: ^Window) {
	hidden_panes_previews_clear(w)
	delete(w.hidden_panes.previews)
}

// Adds the generations of the terminals the open map previews, so their output redraws it.
hidden_panes_generation :: proc(app: ^App, w: ^Window) -> (generation: u64) {
	for preview in w.hidden_panes.previews {
		if entry := workspace_session_for_content(app, preview.content); entry != nil {
			generation += term.generation(entry.session)
		}
	}
	return
}

// Whether the point is on the glyph, or on the open map, and the map cell under it, or -1.
@(private = "file")
hidden_panes_hit :: proc(app: ^App, w: ^Window, x, y: f32) -> (h: Hidden_Panes, cell: int, on: bool) {
	cell = -1
	ok: bool
	if h, ok = hidden_panes_of(app, w); !ok {return}
	if render.rect_contains(h.glyph, x, y) {return h, cell, true}
	if !w.hidden_panes.reveal.open || !render.rect_contains(h.surface, x, y) {return}
	for r, i in h.cells {
		if render.rect_contains(r, x, y) {cell = i; break}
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

// Asks for the shown web page's next snapshot when it is due; an aim at the map that stopped short of it
// hides the map.
hidden_panes_tick :: proc(app: ^App, w: ^Window, now: time.Tick) {
	snapshot := &w.hidden_panes.snapshot
	if w.hidden_panes.reveal.open && snapshot.page != 0 && time.tick_diff(snapshot.due, now) >= 0 {
		web_snapshot_request(app, snapshot.page, snapshot.size)
		snapshot.due = time.tick_add(now, HIDDEN_PANES_SNAPSHOT_EVERY)
	}
	if !ui.hover_reveal_tick(&w.hidden_panes.reveal, now) {return}
	if !w.hidden_panes.reveal.open {hidden_panes_previews_clear(w)}
	w.hidden_panes.hovered, w.dirty = nil, true
}

hidden_panes_deadline :: proc(w: ^Window) -> (time.Tick, bool) {
	at, pending := ui.hover_reveal_deadline(w.hidden_panes.reveal)
	snapshot := w.hidden_panes.snapshot
	if !w.hidden_panes.reveal.open || snapshot.page == 0 {return at, pending}
	if !pending || time.tick_diff(snapshot.due, at) > 0 {return snapshot.due, true}
	return at, pending
}

// Hidden panes pointer surface: the glyph opens the map, which stays while the pointer is on it or heading
// to it, and a pane on the map shows on press.

@(private)
hidden_panes_claims :: proc(app: ^App, w: ^Window, x, y: f32) -> bool {
	_, _, on := hidden_panes_hit(app, w, x, y)
	return on
}

// Every move reaches the reveal, whichever surface owns it, so an aim crossing a pane can keep the map.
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

// The map takes both halves of a click; a press on another pane shows it in the same view, and on the shown
// pane only closes the map.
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
		// Each pane's map cell by its place in the tab's layout, so a drive can point at one.
		if ok && w.hidden_panes.reveal.open {
			for cell, i in h.cells {state_rect(r, state_key("panes.hidden_cell.%d", i), cell)}
		}
	}
}
