package main

import "aio:layout"
import "aio:links"
import "aio:markdown"
import "aio:views"
import "cosmos:platform"
import "cosmos:ui"

// Pointer interaction a Markdown page shares between the built-in pane and Neovim's rich Markdown:
// what the pointer is over, which heading an outline click jumps to, and what a link does. Each
// editor keeps its own page state; this file decides over it.

// One Markdown page the pointer can act on: the outline and view its editor keeps for it, the
// document it shows, and where it is laid out. `open` is whether its outline's panel shows;
// `source_from`..`source_to` is the line an editor renders as source, `to` before `from` for none.
Markdown_Page :: struct {
	outline:     ^views.Markdown_Outline,
	view:        ^views.Markdown_View,
	document:    ^markdown.Document,
	g:           views.Markdown_Geometry,
	text:        ^ui.Text,
	scale:       f32,
	open:        bool,
	source_from: int,
	source_to:   int,
}

// What the pointer is over on a page; `link` and `fold` are -1 when it is over neither, and `heading`
// is -1 when the point is on the outline but not on a heading.
Markdown_Page_Hit :: struct {
	link:    int,
	fold:    int,
	outline: bool,
	heading: int,
	shape:   platform.Cursor_Shape,
}

// What a press on a page acts on, resolved in the order a press takes them: the outline, a fold's
// chevron, a link, then a task checkbox. `heading`, `fold` and `link` are -1 when the press is on
// none of them, and `task` is the source offset of the checkbox or markdown.NO_SOURCE.
Markdown_Press_Hit :: struct {
	outline: bool,
	heading: int,
	fold:    int,
	link:    int,
	task:    int,
}

// The heading under a point on the page's outline: on a bar, or on a row while the panel is open.
// `over` is whether the point is on the bars' strip or the open panel at all. The panel, about to open
// when the point is on the strip, is first scrolled to show the section being read.
@(require_results)
markdown_page_outline_under :: proc(page: Markdown_Page, x, y: f32) -> (heading: int, over: bool) {
	column, visible := views.markdown_outline_column(page.outline, page.g, page.scale)
	if !visible {return -1, false}
	bar := views.markdown_outline_bar_at(column, x, y)
	if !page.open && bar < 0 {return -1, false}
	panel := views.markdown_outline_panel(
		page.outline, page.document, column, page.g.area, page.text, page.scale,
	)
	if !page.open {
		views.markdown_outline_reveal(
			page.outline, panel, views.markdown_outline_current(page.outline, page.view), page.scale,
		)
	}
	if bar >= 0 {return views.markdown_outline_bar_heading(page.outline, column, bar), true}
	return views.markdown_outline_row_at(page.outline, panel, x, y, page.scale)
}

// What the pointer is over: the outline first, then a link, a task checkbox, or a fold's chevron.
@(require_results)
markdown_page_hit :: proc(page: Markdown_Page, control: bool, x, y: f32) -> Markdown_Page_Hit {
	hit := Markdown_Page_Hit {
		link    = -1,
		fold    = -1,
		heading = -1,
		shape   = .Text,
	}
	if heading, over := markdown_page_outline_under(page, x, y); over {
		hit.outline, hit.heading = true, heading
		hit.shape = heading >= 0 ? .Hand : .Arrow
		return hit
	}
	if link := markdown_page_link_clicked(
		page.view, page.document, page.g, x, y, control, page.source_from, page.source_to,
	); link >= 0 {
		hit.link, hit.shape = link, .Hand
		return hit
	}
	if views.markdown_task_at(page.view, page.document, page.g, x, y) != markdown.NO_SOURCE {
		hit.shape = .Hand
		return hit
	}
	if folding, on_chevron := views.markdown_fold_at(page.view, page.document, page.g, x, y);
	   folding >= 0 {
		hit.fold = folding
		if on_chevron {hit.shape = .Hand}
	}
	return hit
}

// What a press at a point acts on. A fold resolves only its chevron, which a press toggles; the
// heading line itself is text.
@(require_results)
markdown_page_press_hit :: proc(page: Markdown_Page, control: bool, x, y: f32) -> Markdown_Press_Hit {
	hit := Markdown_Press_Hit {
		heading = -1,
		fold    = -1,
		link    = -1,
		task    = markdown.NO_SOURCE,
	}
	if heading, over := markdown_page_outline_under(page, x, y); over {
		hit.outline, hit.heading = true, heading
		return hit
	}
	if folding, on_chevron := views.markdown_fold_at(page.view, page.document, page.g, x, y);
	   on_chevron {
		hit.fold = folding
		return hit
	}
	if link := markdown_page_link_clicked(
		page.view, page.document, page.g, x, y, control, page.source_from, page.source_to,
	); link >= 0 {
		hit.link = link
		return hit
	}
	hit.task = views.markdown_task_at(page.view, page.document, page.g, x, y)
	return hit
}

// The wheel over an open panel whose rows overflow scrolls them rather than the page. `moved` is
// whether the rows moved, and `row` the heading now under the pointer.
@(require_results)
markdown_page_outline_wheel :: proc(
	page: Markdown_Page,
	x, y: f32,
	rows: int,
) -> (
	handled: bool,
	moved: bool,
	row: int,
) {
	if !page.open {return}
	column, visible := views.markdown_outline_column(page.outline, page.g, page.scale)
	if !visible {return}
	panel := views.markdown_outline_panel(
		page.outline, page.document, column, page.g.area, page.text, page.scale,
	)
	if _, inside := views.markdown_outline_row_at(page.outline, panel, x, y, page.scale); !inside {
		return
	}
	if !views.markdown_outline_scrollable(panel) {return}
	if views.markdown_outline_wheel(page.outline, panel, rows, page.scale) {
		row, _ = views.markdown_outline_row_at(page.outline, panel, x, y, page.scale)
		return true, true, row
	}
	return true, false, -1
}

// The link menu at a point on a Markdown page shown from `path`, with the heading a link to this same
// document names; false when the point is on no link.
@(require_results)
markdown_page_link_menu :: proc(
	app: ^App,
	w: ^Window,
	content: layout.Content,
	document: ^markdown.Document,
	path: string,
	view: ^views.Markdown_View,
	g: views.Markdown_Geometry,
	x, y: f32,
) -> bool {
	link := views.markdown_link_at(view, g, x, y)
	if link < 0 {return false}
	buffer: [links.TARGET_BYTES]u8 = ---
	target, heading := target_from_link(document.links[link], path, buffer[:])
	document_menu_open_target(app, w, content, target, heading, x, y)
	return true
}

// The link a click at a point opens, or -1. A link on a line shown as source (`from`..`to`) is text to
// edit there, so only Ctrl+click opens it; `to` before `from` means no line is source.
@(require_results)
markdown_page_link_clicked :: proc(
	view: ^views.Markdown_View,
	document: ^markdown.Document,
	g: views.Markdown_Geometry,
	x, y: f32,
	control: bool,
	from, to: int,
) -> int {
	link := views.markdown_link_at(view, g, x, y)
	if link < 0 || control || to < from {return link}
	source := markdown.live_source(document, views.markdown_offset_at(view, document, g, x, y))
	return source >= from && source <= to ? -1 : link
}
