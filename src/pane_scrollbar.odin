package main

import "cosmos:input"
import "aio:layout"
import "cosmos:render"
import "aio:term"
import "aio:views"
import "cosmos:ui"
import "cosmos:host"

// The overlay scrollbar of terminal, Markdown and Neovim panes: one hover and one held thumb per window,
// keyed by the bar (Pane_Bar). A terminal scrolls by rows and only shows its bar when the setting asks; a
// Markdown page scrolls by pixels; a Neovim pane shows a bar on each of its windows (neovim_scrollbar.odin).
// Each content kind reaches the bar through its own pointer surface (the Scrollbar surface for terminals,
// the page for Markdown and Neovim, which also focuses its pane), so each surface clears only its own
// kind. The procs in this file are the only writers.
Pane_Scrollbars :: struct {
	hover: Maybe(Pane_Bar),
	drag:  Maybe(Pane_Scroll_Drag),
}

// One pane bar: the content whose bar it is and, in a Neovim pane, the Neovim window it scrolls; 0 for
// every other content.
Pane_Bar :: struct {
	content: layout.Content,
	window:  i64,
}

// A held thumb: the bar and where the pointer grabbed it.
Pane_Scroll_Drag :: struct {
	content: layout.Content,
	window:  i64,
	grab:    ui.Scroll_Drag,
}

// The bar sits inside the content area, clear of the card's rounded edge and bottom.
pane_scrollbar_area :: proc(area: render.Rect, scale: f32) -> render.Rect {
	return {area.x, area.y, area.width - 2 * scale, area.height - 4 * scale}
}

pane_scrollbar_state :: proc(w: ^Window, content: layout.Content, window := i64(0)) -> ui.Scrollbar_State {
	drag: ui.Scroll_Drag
	if held, ok := w.scrollbars.drag.?; ok && held.content == content && held.window == window {drag = held.grab}
	hover, hovering := w.scrollbars.hover.?
	return ui.scrollbar_state(hovering && hover == {content, window}, drag)
}

pane_scrollbar_dragging :: proc(w: ^Window) -> bool {
	return w.scrollbars.drag != nil
}

// Where the bar of the shown pane is, when it has one; in a Neovim pane, the bar of its `window`.
// Terminal extents are rows, Markdown extents pixels and Neovim extents lines or pixels; each content
// kind lays out its own content area first.
pane_scrollbar_geometry :: proc(
	app: ^App,
	w: ^Window,
	pane: layout.Pane_Rect,
	window := i64(0),
) -> (
	bar: ui.Scrollbar,
	visible: bool,
) {
	extent: ui.Scroll_Extent
	area: render.Rect
	#partial switch pane.content.kind {
	case .Terminal:
		entry := workspace_session_for_content(app, pane.content)
		if entry == nil || !app.settings.terminal.scrollbar {return}
		// The bar the drawn screen was captured with; reading it again would wait on the session
		// lock, which output holds while it is parsed.
		lines: term.Scrollbar
		if state := pane_view(w, pane.content); state != nil && state.view.scrollbar != nil {
			lines = state.view.scrollbar.?
		} else {
			ok: bool
			lines, ok = term.scrollbar(entry.session)
			if !ok {return}
		}
		area = pane_scrollbar_area(pane_body_rect(w, pane), w.scale)
		extent = {int(lines.total), int(lines.len), int(lines.offset)}
	case .Markdown:
		page := markdown_find(app, pane.content.id)
		if page == nil || markdown_document(page) == nil {return}
		area = pane_scrollbar_area(markdown_geometry_of(app, w, pane).area, w.scale)
		extent = {views.markdown_total(&page.view), int(area.height), page.view.scroll}
	case .Neovim:
		return neovim_scrollbar_geometry(app, w, pane, window)
	case:
		return
	}
	return ui.scrollbar_layout(area, extent, pane_scrollbar_state(w, pane.content), w.scale)
}

pane_scrollbar_draw :: proc(app: ^App, w: ^Window, pane: layout.Pane_Rect) {
	bar, visible := pane_scrollbar_geometry(app, w, pane)
	if visible {ui.scrollbar_draw(&w.list, app.theme, bar, pane_scrollbar_state(w, pane.content))}
}

// The content whose visible bar holds the point, on the topmost pane there.
pane_scrollbar_at :: proc(app: ^App, w: ^Window, x, y: f32) -> (content: layout.Content, found: bool) {
	pane, hit := layout.hit_test(w.panes[:], x, y)
	if !hit {return}
	bar, visible := pane_scrollbar_geometry(app, w, pane)
	if !visible || !ui.scrollbar_contains(bar, x, y) {return}
	return pane.content, true
}

// Moves the held bar's view to `offset` on it: rows for a terminal, pixels for a page, a window's first
// line or page pixels for Neovim. Moves come faster than frames, so a terminal's bar may be the one
// captured before earlier moves scrolled; the view goes to the row rather than by the difference from
// that bar.
@(private = "file")
pane_scrollbar_drag_to :: proc(app: ^App, content: layout.Content, window: i64, offset: int) {
	#partial switch content.kind {
	case .Terminal:
		if entry := workspace_session_for_content(app, content); entry != nil {
			term.scroll_viewport_to(entry.session, offset)
		}
	case .Markdown:
		if page := markdown_find(app, content.id); page != nil {page.view.scroll = offset}
	case .Neovim:
		neovim_scrollbar_scroll_to(app, content.id, window, offset)
	}
}

// A Left press on the bar of the shown pane (of its `window` in a Neovim pane): a track press pages once
// and holds the track, a thumb press holds the thumb. False when the point is not on that bar.
pane_scrollbar_press :: proc(
	app: ^App,
	w: ^Window,
	pane: layout.Pane_Rect,
	x, y: f32,
	window := i64(0),
) -> bool {
	bar, visible := pane_scrollbar_geometry(app, w, pane, window)
	if !visible || !ui.scrollbar_contains(bar, x, y) {return false}
	grab: ui.Scroll_Drag
	// A track press pages once from wherever the view is; a thumb press leaves it in place.
	side := ui.scrollbar_side(bar, y)
	offset := ui.scrollbar_press(&grab, bar, y)
	#partial switch pane.content.kind {
	case .Terminal:
		entry := workspace_session_for_content(app, pane.content)
		if entry != nil && offset != bar.extent.offset {
			term.scroll_viewport(entry.session, offset - bar.extent.offset)
		}
	case .Markdown:
		if page := markdown_find(app, pane.content.id); page != nil {page.view.scroll = offset}
	case .Neovim:
		if offset != bar.extent.offset {neovim_scrollbar_scroll_to(app, pane.content.id, window, offset)}
	}
	w.scrollbars.drag = nil
	if grab.active {
		w.scrollbars.drag = Pane_Scroll_Drag{pane.content, window, grab}
	} else {
		scroll_hold_begin(app, w, .Pane, pane.content, x, y, side, window)
	}
	w.dirty = true
	return true
}

// One page of a held track press toward (x, y) on the bar of the pane showing `content` (of its `window` in
// a Neovim pane). `shown` is false when that pane is gone. A terminal's pages go to the row, as a drag's
// moves do.
pane_scrollbar_page :: proc(
	app: ^App,
	w: ^Window,
	content: layout.Content,
	x, y: f32,
	side: ui.Scroll_Side,
	window := i64(0),
) -> (
	result: ui.Scroll_Page,
	shown: bool,
) {
	for pane in w.panes {
		if pane.content != content {continue}
		bar, visible := pane_scrollbar_geometry(app, w, pane, window)
		if !visible {return .Off_Track, true}
		offset, page := ui.scrollbar_page(bar, x, y, side)
		if page == .Paged {pane_scrollbar_drag_to(app, content, window, offset)}
		return page, true
	}
	return
}

// The held thumb follows the pointer, over whichever pane it passes. A page that stopped showing its
// document, or content that left the window, ends the drag; a bar that is hidden keeps it.
pane_scrollbar_move :: proc(app: ^App, w: ^Window, x, y: f32) {
	held, ok := w.scrollbars.drag.?
	if !ok {return}
	for pane in w.panes {
		if pane.content != held.content {continue}
		if held.content.kind == .Markdown {
			page := markdown_find(app, held.content.id)
			if page == nil || markdown_document(page) == nil {break}
		}
		bar, visible := pane_scrollbar_geometry(app, w, pane, held.window)
		if !visible {return}
		pane_scrollbar_drag_to(app, held.content, held.window, ui.scrollbar_drag(held.grab, bar, y))
		w.dirty = true
		return
	}
	w.scrollbars.drag = nil
	if held.content.kind == .Markdown {w.dirty = true}
}

// Ends a held thumb of `kind`; reports whether there was one.
pane_scrollbar_end :: proc(w: ^Window, kind: layout.Content_Kind) -> bool {
	held, ok := w.scrollbars.drag.?
	if !ok || held.content.kind != kind {return false}
	w.scrollbars.drag = nil
	return true
}

// Records the bar under the pointer, repainting only when that changes.
pane_scrollbar_hover_set :: proc(w: ^Window, next: Maybe(Pane_Bar)) {
	if w.scrollbars.hover != next {w.scrollbars.hover, w.dirty = next, true}
}

// The pointer left the surface that shows bars of `kind`.
pane_scrollbar_hover_leave :: proc(w: ^Window, kind: layout.Content_Kind) {
	if hover, ok := w.scrollbars.hover.?; ok && hover.content.kind == kind {pane_scrollbar_hover_set(w, nil)}
}

// Terminal bars belong to the Scrollbar pointer surface.

terminal_scrollbar_at :: proc(app: ^App, w: ^Window, x, y: f32) -> (content: layout.Content, found: bool) {
	content, found = pane_scrollbar_at(app, w, x, y)
	return content, found && content.kind == .Terminal
}

// Terminal scrollbar pointer surface

@(private)
scrollbar_claims :: proc(app: ^App, w: ^Window, x, y: f32) -> bool {
	_, found := terminal_scrollbar_at(app, w, x, y)
	return found
}

@(private)
scrollbar_hover_at :: proc(app: ^App, w: ^Window, x, y: f32) {
	content, found := terminal_scrollbar_at(app, w, x, y)
	if found {
		pane_scrollbar_hover_set(w, Pane_Bar{content = content})
	} else {
		pane_scrollbar_hover_leave(w, .Terminal)
	}
}

@(private)
scrollbar_hover :: proc(app: ^App, w: ^Window, owner: Pointer_Target, e: input.Mouse_Move_Event) {
	if owner != .Scrollbar {
		pane_scrollbar_hover_leave(w, .Terminal)
		return
	}
	scrollbar_hover_at(app, w, f32(e.x), f32(e.y))
	pointer_set(app, w, .Arrow)
}

@(private)
scrollbar_press :: proc(app: ^App, w: ^Window, e: input.Mouse_Button_Event) {
	if !e.pressed || e.button != .Left {return}
	x, y := f32(e.x), f32(e.y)
	pane, found := layout.hit_test(w.panes[:], x, y)
	if found && pane.content.kind == .Terminal {_ = pane_scrollbar_press(app, w, pane, x, y)}
}

@(private)
scrollbar_release :: proc(app: ^App, w: ^Window, e: input.Mouse_Button_Event) -> bool {
	if e.button != .Left || !pane_scrollbar_end(w, .Terminal) {return false}
	w.dirty = true
	scrollbar_hover_at(app, w, f32(e.x), f32(e.y))
	return true
}

@(private)
scrollbar_cancel :: proc(_: ^App, w: ^Window) {
	_ = pane_scrollbar_end(w, .Terminal)
}

@(private)
scrollbar_leave :: proc(_: ^App, w: ^Window) {
	pane_scrollbar_hover_leave(w, .Terminal)
}

// A held thumb of either kind follows the pointer anywhere; a Markdown thumb is pressed on its page.
@(private)
scrollbar_held :: proc(
	app: ^App,
	w: ^Window,
	_: Pointer_Target,
	e: input.Mouse_Move_Event,
) -> host.Pointer_Held {
	if !pane_scrollbar_dragging(w) {return .Free}
	pane_scrollbar_move(app, w, f32(e.x), f32(e.y))
	return .Taken
}
