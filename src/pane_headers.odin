package main

import "aio:events"
import "cosmos:input"
import "aio:layout"
import "aio:localpath"
import "cosmos:render"
import "aio:settings"
import "aio:term"
import "aio:views"
import "core:fmt"
import "core:log"
import "core:strings"
import "core:unicode/utf8"
import "cosmos:ui"
import "cosmos:host"

Pane_Header_Metadata :: struct {
	executable, title, directory: string,
	command, launch_directory:    string,
	// The raw title and directory the terminal last reported, which pane.title_changed and
	// pane.cwd_changed compare against, so each fires only for its own change.
	reported_title:               string,
	reported_directory:           string,
	// The started process's image path, whose own icon stands for the shell; empty when nothing
	// started.
	executable_path:              string,
	icon:                         string, // Borrowed static shell badge.
}

pane_header_destroy :: proc(header: ^Pane_Header_Metadata) {
	delete(header.executable)
	delete(header.title)
	delete(header.directory)
	delete(header.reported_title)
	delete(header.reported_directory)
	delete(header.command)
	delete(header.launch_directory)
	delete(header.executable_path)
	header^ = {}
}

@(private)
header_clone :: proc(text: string) -> string {
	copy, err := strings.clone(text)
	if err != nil {log.error("caching pane header text failed")}
	return copy
}

pane_header_launch :: proc(header: ^Pane_Header_Metadata, config: term.Config, session: ^term.Session) {
	// A relaunch keeps what was last reported, so an unchanged title or directory is not announced again.
	reported_title, reported_directory := header.reported_title, header.reported_directory
	header.reported_title, header.reported_directory = "", ""
	pane_header_destroy(header)
	header.reported_title, header.reported_directory = reported_title, reported_directory
	header.executable = header_clone(settings.shell_executable(config.command_line))
	header.command, header.launch_directory =
		header_clone(config.command_line), header_clone(config.working_directory)
	header.icon = settings.shell_badge(config.command_line)
	header.executable_path = term.process_image(session)
}

pane_header_refresh :: proc(app: ^App, entry: ^Session_Entry) {
	header := &entry.header
	title := term.title(entry.session)
	directory := term.working_directory(entry.session)
	label, err := localpath.directory_label(directory)
	if err != nil {log.error("caching the reported pane directory failed")}
	if title != header.reported_title {
		events.push(&app.events, .Pane_Title_Changed, Event_Pane_Title{entry.id, title})
	}
	if directory != header.reported_directory {
		events.push(&app.events, .Pane_Cwd_Changed, Event_Pane_Cwd{entry.id, directory})
	}
	delete(header.title)
	delete(header.directory)
	header.title, header.directory = display_title(title), label
	delete(header.reported_title)
	delete(header.reported_directory)
	header.reported_title, header.reported_directory = title, directory
}

// A program-supplied or user-typed title as shown: control characters dropped, capped at 1024
// bytes on a complete UTF-8 rune.
display_title :: proc(raw: string, allocator := context.allocator) -> string {
	return printable_text(raw, 1024, allocator)
}

pane_header_title :: proc(header: ^Pane_Header_Metadata) -> string {
	return header.title != "" ? header.title : header.executable
}

// The pane header's buttons, left to right, in groups by what they do: Links and Commands; the splits and
// Add tab; the views that make the pane bigger; the moves that take it out of the tiling; Close. A pane in a
// float keeps its split and view controls; minimizing, docking and moving belong to the float header. Tiled
// panes add Float and Linked window. A header showing its place's tabs has its own Add tab after them.
Pane_Header_Button :: enum u8 {
	Links,
	Commands,
	// A file's own controls: Edit turns edit mode on and off, Default App hands the file to Windows.
	Edit,
	Default_App,
	Split_Right,
	Split_Down,
	Add_Tab,
	Zoom,
	Fill_Window,
	Dock,
	Linked_Window,
	Close,
}

// What a point on a pane header does: a button, the shell badge's menu, a part of its tab row, or nil for
// the title, which focuses and drags the pane, or the tab row's empty part, which drags the whole place.
Pane_Header_Target :: views.Header_Target(Pane_Header_Button)

Pane_Header_Layout :: views.Header_Layout(Pane_Header_Button)

@(private = "file")
PANE_HEADER_TILED :: bit_set[Pane_Header_Button] {
	.Links, .Commands, .Edit, .Default_App, .Split_Right, .Split_Down, .Add_Tab, .Zoom, .Fill_Window,
	.Linked_Window, .Dock, .Close,
}
@(private = "file")
PANE_HEADER_FLOATING :: bit_set[Pane_Header_Button] {
	.Links, .Commands, .Edit, .Default_App, .Split_Right, .Split_Down, .Add_Tab, .Zoom, .Fill_Window, .Close,
}
// The last button of each group, which a divider sets apart from the next group.
@(private = "file")
PANE_HEADER_GROUP_ENDS :: bit_set[Pane_Header_Button] {
	.Commands, .Default_App, .Add_Tab, .Fill_Window, .Linked_Window,
}

// The order buttons give way in a narrow header: the Links and Commands buttons first, then a file's
// controls, which the palette also runs, then the tiled view controls and Add tab, so splitting, floating and
// closing stay longest.
@(private = "file", rodata)
PANE_HEADER_DROP_ORDER := [?]Pane_Header_Button {
	.Links, .Commands, .Default_App, .Edit, .Fill_Window, .Linked_Window, .Zoom, .Add_Tab, .Split_Down,
	.Split_Right, .Dock, .Close,
}

// Whether the pane belongs to a float, whether drawn in its frame or alone in a fill.
@(private = "file")
pane_in_float :: proc(w: ^Window, pane: layout.Pane_Rect) -> bool {
	tree := window_tree(w)
	return pane.floating || (tree != nil && layout.is_floating(tree, pane.node))
}

// The header row of a pane, which drawing and hit testing share. Every pane can split, zoom, fill and
// close; Float and Linked window apply only to the tiled layout, a pane that takes no pins has no Links
// button and a pane without a shell no Commands button. A pane shown alone by its view carries the hidden
// panes glyph before its buttons, which slides to the header's right end with the program status while the
// buttons hide.
pane_header_layout :: proc(w: ^Window, pane: layout.Pane_Rect) -> Pane_Header_Layout {
	r := pane.rect
	area := render.Rect{r.x, r.y, r.width, r.height}
	shown := pane_in_float(w, pane) ? PANE_HEADER_FLOATING : PANE_HEADER_TILED
	if !CONTENT_POLICY[pane.content.kind].documents {shown -= {.Links}}
	if !CONTENT_POLICY[pane.content.kind].commands {shown -= {.Commands}}
	if !CONTENT_POLICY[pane.content.kind].file {shown -= {.Edit, .Default_App}}
	count := pane_header_tab_count(w, pane)
	if count >= 2 {shown -= {.Add_Tab}}
	ends := PANE_HEADER_GROUP_ENDS
	// Without a Commands button, Links ends the first group; without Add tab, Split down ends the splits.
	if .Commands not_in shown {ends += {.Links}}
	if .Add_Tab not_in shown {ends += {.Split_Down}}
	widget := hidden_panes_glyph_shown(w, pane) ? views.HIDDEN_PANES_GLYPH_BOX : [2]f32{}
	aside: f32
	if view := pane_view(w, pane.content); view != nil {aside = view.header_status.value}
	// A tab row keeps room for its first tabs, so the buttons give way sooner in a header of tabs.
	minimum := count >= 2 ? views.header_tabs_title_minimum(count) : views.HEADER_TITLE_MINIMUM
	return views.header_layout(area, w.scale, shown, ends, PANE_HEADER_DROP_ORDER[:], widget, aside, minimum)
}

// How many panes share the pane's place, which its header shows as tabs from two on.
pane_header_tab_count :: proc(w: ^Window, pane: layout.Pane_Rect) -> int {
	tree := window_tree(w)
	return tree == nil ? 0 : layout.stack_count(tree, pane.node)
}

// The tab row of a pane whose place holds several, for header layout `l`; false for a pane alone. It lays
// out in what the program status left of the title's room at the last draw, so hit testing finds the tabs
// where they were drawn.
pane_header_tabs :: proc(
	w: ^Window,
	pane: layout.Pane_Rect,
	l: Pane_Header_Layout,
) -> (
	views.Header_Tabs,
	bool,
) {
	taken: f32
	if view := pane_view(w, pane.content); view != nil {taken = view.header_tabs.taken}
	return pane_header_tab_row(w, pane, l, max(0, l.title.width - taken), {gap = -1, lifted = -1})
}

// The view of the pane's container, which its Zoom and Fill window buttons show.
@(private = "file")
pane_header_view :: proc(w: ^Window, pane: layout.Pane_Rect) -> layout.Pane_View {
	tree := window_tree(w)
	return tree == nil ? .Split : layout.pane_view_at(tree, pane.node)
}

// The icon a header button shows, which can follow the view of the pane's container.
@(private = "file")
pane_header_icon :: proc(w: ^Window, pane: layout.Pane_Rect, button: Pane_Header_Button) -> ui.Icon {
	switch button {
	case .Links:
		return .Link
	case .Commands:
		return .Command
	case .Edit:
		return .Pencil
	case .Default_App:
		return .Launch
	case .Split_Right:
		return .Split_Right
	case .Split_Down:
		return .Split_Down
	case .Add_Tab:
		return .Add
	case .Zoom:
		return pane_header_view(w, pane) == .Zoom ? .Collapse : .Expand
	case .Fill_Window:
		fill, _ := layout.pane_view_parts(pane_header_view(w, pane))
		return fill == .Content ? .Restore : .Zoom
	case .Linked_Window:
		return window_linked(w) ? .Window_In : .Window_Out
	case .Dock:
		return .Float_Pane
	case .Close:
		return .Close
	}
	return .None
}

// The command a header button runs. Links and Commands open their menus on press instead.
@(private)
pane_header_command :: proc(button: Pane_Header_Button) -> (Action, bool) {
	switch button {
	case .Split_Right:
		return .Split_Right, true
	case .Split_Down:
		return .Split_Down, true
	case .Add_Tab:
		return .Pane_Add_Tab, true
	case .Zoom:
		return .Zoom_Pane, true
	case .Fill_Window:
		return .Fill_Window_Pane, true
	case .Linked_Window:
		return .Linked_Window, true
	case .Dock:
		return .Float_Pane, true
	case .Close:
		return .Close_Pane, true
	case .Edit:
		return .Edit_Markdown, true
	case .Default_App:
		return .Open_Markdown_Default_App, true
	case .Links, .Commands:
	}
	return {}, false
}

// What a header control's tooltip says it does, which can depend on the pane's view.
pane_header_tooltip :: proc(w: ^Window, pane: layout.Pane_Rect, target: Pane_Header_Target) -> string {
	switch _ in target {
	case views.Header_Badge:
		if pane_content_menu_available(pane.content.kind) {return "Change pane content"}
		return ""
	case views.Header_Tab_Close:
		return "Close tab"
	case views.Header_Tab_Add:
		return "Add tab"
	case views.Header_Tab_Overflow:
		return "All tabs"
	case views.Header_Tab, nil:
		return ""
	case Pane_Header_Button:
	}
	button := target.(Pane_Header_Button)
	switch button {
	case .Links:
		return "Links"
	case .Commands:
		return "Saved commands"
	case .Edit:
		return "Edit file"
	case .Default_App:
		return "Open in default app"
	case .Split_Right:
		return "Split right"
	case .Split_Down:
		return "Split down"
	case .Add_Tab:
		return "Add tab"
	case .Zoom:
		return pane_header_view(w, pane) == .Zoom ? "Unzoom" : "Zoom"
	case .Fill_Window:
		fill, _ := layout.pane_view_parts(pane_header_view(w, pane))
		return fill == .Content ? "Exit fill window" : "Fill window"
	case .Linked_Window:
		return window_linked(w) ? "Return pane to tab" : "Move pane to linked window"
	case .Dock:
		return "Move to a float"
	case .Close:
		return "Close pane"
	}
	return ""
}

pane_header_draw :: proc(
	app: ^App,
	w: ^Window,
	pane: layout.Pane_Rect,
	entry: ^Session_Entry,
) -> render.Build_Status {
	l := pane_header_layout(w, pane)
	open := pane_header_documents_open(w, pane)
	commands_open := command_menu_shown_for(w, pane.content)
	buttons: [Pane_Header_Button]views.Header_Button
	view := pane_view(w, pane.content)
	for &face, button in buttons {
		face.icon = pane_header_icon(w, pane, button)
		if view == nil {continue}
		face.motion = view.header_controls[button]
		face.disabled = view.header_refused[button] != .None
	}
	buttons[.Links].selected = open
	buttons[.Commands].selected = commands_open
	if pane.content.kind == .Markdown {
		buttons[.Edit].selected = markdown_editing(markdown_find(app, pane.content.id))
	}
	buttons[.Close].danger = true
	open ||= commands_open
	if !pane_header_buttons_shown(w, pane, open) {l.buttons, l.dividers = {}, {}}
	// Only a directory the shell reported (OSC 7) is shown; the launch directory may be stale.
	title := content_pane_title(app, entry, pane.content)
	directory := entry != nil ? entry.header.directory : content_directory(app, pane.content)
	badge, result := content_badge(app, entry, pane.content, ui.ICON_BUTTON * w.scale)
	change_content := pane_content_menu_available(pane.content.kind)
	if result != .Ok {return result}
	status: views.Status_Mark
	status_text: string
	if reporter := content_status(app, pane.content, entry);
	   reporter != nil && .Pane_Headers in app.settings.status.surfaces {
		status, status_text = pane_status_line(app, reporter)
	}
	mode_label, mode_color := shell_mode_header_pill(app, entry)
	if mode_label == "" && pane.content.kind == .Neovim {
		mode_label, mode_color = neovim_mode_header_pill(app, pane.content.id)
	}
	aside: f32
	tabs: views.Header_Tabs_Draw
	tabs_shown := false
	if view != nil {
		view.header_status_drawn = status.glyph != .None || mode_label != "" || l.widget.width > 0
		aside = view.header_status.value
		status_width, mode_width: f32
		if status.glyph != .None {status_width = views.header_status_width(&w.ui_text, status_text, w.scale)}
		if mode_label != "" {mode_width = views.header_mode_width(&w.ui_text, mode_label, w.scale)}
		room := views.header_title_room(l, status_width, mode_width, w.scale, aside)
		view.header_tabs.taken = l.title.width - room
		tabs_shown, result = pane_header_tabs_faces(app, w, pane, l, room, view, &tabs)
		if result != .Ok {return result}
	}
	r := pane.rect
	result = views.header_draw(
		&w.list,
		&w.ui_text,
		app.theme,
		{r.x, r.y, r.width, r.height},
		l,
		buttons,
		app.theme.pane,
		window_pane_radius(app, w),
		w.scale,
		title,
		directory,
		badge.glyph,
		pane_shows_focus(w, pane),
		badge.atlas,
		change_content && render.rect_contains(l.badge_target, w.pointer.x, w.pointer.y),
		w.pointer,
		status,
		status_text,
		status_phase(app, w, status),
		badge.icon,
		aside,
		mode_label,
		mode_color,
		tabs_shown ? &tabs : nil,
	)
	if result == .Ok && l.widget.width > 0 {hidden_panes_glyph_draw(app, w, l.widget)}
	return result
}

// A header tab row's controls in its pane's view, by slot: each tab's hover, its close button's hover, Add
// tab and the overflow chevron; how many slots each tab and Add tab sit from their own while a gap opens for
// a drop (D-069), and where a drop's ghost tab sits; and how much of the title's room the program status
// took at the last draw, which hit testing leaves to it.
Pane_Header_Tabs_State :: struct {
	controls:      [views.HEADER_TAB_SLOTS]ui.Control_Motion,
	closes:        [views.HEADER_TAB_SLOTS]ui.Motion,
	add, overflow: ui.Control_Motion,
	offsets:       [views.HEADER_TAB_SLOTS]ui.Motion,
	add_offset:    ui.Motion,
	ghost:         ui.Motion,
	ghost_shown:   bool,
	taken:         f32,
}

// A pane drag's drop on a header's tab row: the place in tab order its gap opens at, or -1 for none; the
// tab moved along its own row, or -1, and where it is drawn; the pane carried and the outline's fade.
Pane_Header_Drop :: struct {
	gap, lifted: int,
	lifted_x:    f32,
	carried:     layout.Content,
	reveal:      f32,
}

// The drop any window's pane drag would make on the tab row of `pane`'s place in w.
pane_header_drop :: proc(app: ^App, w: ^Window, pane: layout.Pane_Rect) -> Pane_Header_Drop {
	tree := window_tree(w)
	if tree == nil {return {gap = -1, lifted = -1}}
	for source in app.windows {
		a, carry := pane_drag_state(source)
		if a == nil {continue}
		drop, placed := carry.destination.(Pane_Drop)
		if !placed || drop.window != w.id || drop.fit != .Fits || (drop.place != .Join && drop.place != .Reorder) {
			continue
		}
		if int(drop.target) >= len(tree.nodes) ||
		   layout.stack_root(tree, drop.target) != layout.stack_root(tree, pane.node) {continue}
		carried, _ := layout.pane_content(&carry.source.tree, carry.node)
		result := Pane_Header_Drop{drop.index, -1, 0, carried, carry.reveal.value}
		if drop.place == .Reorder {
			result.lifted = layout.stack_index(tree, carry.node)
			result.lifted_x = a.pointer.x - carry.offset
		}
		return result
	}
	return {gap = -1, lifted = -1}
}

// The tab row `pane`'s header shows in `room` of its title's room: its place's tabs from two on, and for a
// pane alone while a drop would add a tab to it.
@(private = "file")
pane_header_tab_row :: proc(
	w: ^Window,
	pane: layout.Pane_Rect,
	l: Pane_Header_Layout,
	room: f32,
	drop: Pane_Header_Drop,
) -> (
	views.Header_Tabs,
	bool,
) {
	count := pane_header_tab_count(w, pane)
	if count < 2 && drop.gap < 0 {return {}, false}
	index := layout.stack_index(window_tree(w), pane.node)
	return views.header_tabs_layout(l.panel, l.title.x + room, count, index, w.scale), true
}

// Where a pane dropped at `x` on `pane`'s header joins its place's tab order: before the first tab whose
// middle lies past it, leaving out tab `skip` as it moves along its own row; on a header with no tabs,
// before the pane when left of its title's middle and after it otherwise.
pane_header_drop_index :: proc(app: ^App, w: ^Window, pane: layout.Pane_Rect, x: f32, skip := -1) -> int {
	l := pane_header_layout(w, pane)
	if tabs, shown := pane_header_tabs(w, pane, l); shown {return views.header_tabs_index_at(tabs, x, skip)}
	strong := ui.text_styled(&w.ui_text, .Strong)
	title := content_pane_title(app, workspace_session_for_content(app, pane.content), pane.content)
	return x < l.title.x + min(l.title.width, ui.text_width(&strong, title)) / 2 ? 0 : 1
}

// Starts the tab showing `content` in w on its way from `x`, where a drag let it go, to its slot.
pane_header_tab_settle :: proc(app: ^App, w: ^Window, content: layout.Content, x: f32) {
	view := pane_view(w, content)
	if view == nil {return}
	for pane in w.panes {
		if pane.content != content {continue}
		tabs, shown := pane_header_tabs(w, pane, pane_header_layout(w, pane))
		slot := layout.stack_index(window_tree(w), pane.node) - tabs.first
		if !shown || slot < 0 || slot >= tabs.count || tabs.pitch <= 0 {return}
		offset := &view.header_tabs.offsets[slot]
		offset.value = (x - tabs.slots[slot].x) / tabs.pitch
		offset.target = offset.value
		ui.motion_target(offset, 0, ui.REORDER_DURATION, .Decelerate, app.animations)
		w.dirty = true
		return
	}
}

// Fills `out` with the tab row `pane`'s header draws in `room`; false for a header without one.
@(private = "file")
pane_header_tabs_faces :: proc(
	app: ^App,
	w: ^Window,
	pane: layout.Pane_Rect,
	l: Pane_Header_Layout,
	room: f32,
	view: ^Pane_View,
	out: ^views.Header_Tabs_Draw,
) -> (
	bool,
	render.Build_Status,
) {
	drop := pane_header_drop(app, w, pane)
	t, shown := pane_header_tab_row(w, pane, l, room, drop)
	if !shown {return false, .Ok}
	tree := window_tree(w)
	state := &view.header_tabs
	out.layout = t
	out.shown = layout.stack_index(tree, pane.node)
	out.lifted, out.lifted_x = drop.lifted, drop.lifted_x
	for i in 0 ..< t.count {
		content, _ := layout.pane_content(tree, layout.stack_pane_at(tree, pane.node, t.first + i))
		face := &out.faces[i]
		if result := pane_header_tab_face(app, w, content, face); result != .Ok {return false, result}
		face.hover, face.press = state.controls[i].hover.value, state.controls[i].press.value
		face.close, face.offset = state.closes[i].value, state.offsets[i].value
	}
	out.add, out.overflow, out.add_offset = state.add, state.overflow, state.add_offset.value
	out.ghost = -1
	if drop.gap >= 0 && drop.lifted < 0 {
		if result := pane_header_tab_face(app, w, drop.carried, &out.ghost_face); result != .Ok {
			return false, result
		}
		out.ghost, out.ghost_opacity = state.ghost.value, drop.reveal
	}
	return true, .Ok
}

// A tab's badge, title and program status, as the header of its pane would show them.
@(private = "file")
pane_header_tab_face :: proc(
	app: ^App,
	w: ^Window,
	content: layout.Content,
	face: ^views.Header_Tab_Face,
) -> render.Build_Status {
	entry := workspace_session_for_content(app, content)
	face.title = content_pane_title(app, entry, content)
	badge, result := content_badge(app, entry, content, ui.ICON_BUTTON * w.scale)
	if result != .Ok {return result}
	face.badge, face.atlas, face.icon = badge.glyph, badge.atlas, badge.icon
	reporter := content_status(app, content, entry)
	if reporter == nil || .Pane_Headers not_in app.settings.status.surfaces {return .Ok}
	summary: Status_Summary
	status_summary_add(app, &summary, reporter)
	if !summary.found {return .Ok}
	face.status = status_presentation(summary.top).mark
	face.status_phase = status_phase(app, w, face.status)
	return .Ok
}

// The most urgent status `entry`'s programs report and the line that names it, in temporary memory: the
// headline, then the program's message after a dot; a working program without progress shows its message
// alone. No mark and an empty line when nothing reports.
pane_status_line :: proc(app: ^App, entry: ^Session_Entry) -> (views.Status_Mark, string) {
	summary: Status_Summary
	status_summary_add(app, &summary, entry)
	if !summary.found {return {}, ""}
	status := status_presentation(summary.top).mark
	buffer: [8]u8
	headline := status_headline(status, buffer[:])
	if summary.top.message == "" {return status, strings.clone(headline, context.temp_allocator)}
	if status.glyph == .Working && status.progress < 0 {return status, summary.top.message}
	return status, fmt.tprintf("%s · %s", headline, summary.top.message)
}

// A header row shows its buttons on the focused pane, the pane under the pointer and a pane whose Links or
// Commands menu is open. The others keep the buttons' space, so their titles stay put when the buttons
// appear; their program status and hidden panes glyph move to the header's right end instead
// (header_status_layout).
@(private = "file")
pane_header_buttons_shown :: proc(w: ^Window, pane: layout.Pane_Rect, menu_open: bool) -> bool {
	hovered, found := w.header_pane.?
	return menu_open || pane_shows_focus(w, pane) || (found && hovered == pane.content)
}

@(private = "file")
pane_header_documents_open :: proc(w: ^Window, pane: layout.Pane_Rect) -> bool {
	return CONTENT_POLICY[pane.content.kind].documents && document_menu_shown_for(w, pane.content)
}

// The surfaces that lie on a pane's card, so the pointer over one is over that pane.
@(private = "file")
PANE_HOVER_SURFACES :: bit_set[Pointer_Target] {
	.Find, .Hidden_Panes, .Pane_Header, .Scrollbar, .Settings_Page, .Markdown_Page,
	.Changes_Page, .Web_Page, .Content,
}

// Follows the pane under the pointer, whose header shows its buttons.
@(private = "file")
header_pane_update :: proc(w: ^Window, owner: Pointer_Target, x, y: f32) {
	hovered: Maybe(layout.Content)
	if owner in PANE_HOVER_SURFACES {
		if pane, found := layout.hit_test(w.panes[:], x, y); found {hovered = pane.content}
	}
	if hovered == w.header_pane {return}
	w.header_pane = hovered
	w.dirty = true
}

// The header under the point, on the topmost pane there: a floating pane covers the headers below it.
pane_header_hit :: proc(w: ^Window, x, y: f32) -> (layout.Pane_Rect, Pane_Header_Target, bool) {
	pane, found := layout.hit_test(w.panes[:], x, y)
	if !found {return {}, nil, false}
	l := pane_header_layout(w, pane)
	if !views.header_contains(l, x, y) {return {}, nil, false}
	if tabs, shown := pane_header_tabs(w, pane, l); shown {
		return pane, views.header_hit_test(l, x, y, &tabs), true
	}
	return pane, views.header_hit_test(l, x, y), true
}

// Where a pane's Links or Commands menu hangs from: under its button, or under the header's right end
// when a narrow header has dropped the button.
pane_header_menu_anchor :: proc(w: ^Window, pane: layout.Pane_Rect, button: Pane_Header_Button) -> [2]f32 {
	r := pane.rect
	s := w.scale
	face := pane_header_layout(w, pane).buttons[button]
	if face.width == 0 {
		return {r.x + r.width - ui.MENU_WIDTH * s - ui.SPACE_2 * s, r.y + views.HEADER_HEIGHT * s + ui.SPACE_1 * s}
	}
	return pane_header_anchor_under(w, face)
}

// Where a menu hangs from a header control at `face`: below it, ending where it ends.
@(private = "file")
pane_header_anchor_under :: proc(w: ^Window, face: render.Rect) -> [2]f32 {
	return {face.x + face.width - ui.MENU_WIDTH * w.scale, face.y + face.height + ui.SPACE_1 * w.scale}
}

pane_header_cancel :: proc(w: ^Window) {
	for &view in w.pane_views {
		view.header_hover = nil
		ui.armed_cancel(&view.header_armed)
	}
}

// A relayout moves every header, so each drops its hover and press and its buttons and tabs restart at rest.
pane_header_relayout_reset :: proc(w: ^Window) {
	pane_header_cancel(w)
	for &view in w.pane_views {
		view.header_controls = {}
		tabs := &view.header_tabs
		tabs.controls, tabs.closes, tabs.add, tabs.overflow = {}, {}, {}, {}
	}
}

// Advances every header button's hover and press, and slides each placed header's program status to
// where its buttons leave room for it; true when the window must draw again. A status the header did
// not draw last time lands at once, so it appears in place.
pane_header_controls_animate :: proc(app: ^App, w: ^Window, frame: ui.Frame_Time) -> bool {
	changed := false
	for &pane in w.pane_views {
		for &control, button in pane.header_controls {
			hovered, armed := pane.header_hover == button, ui.armed_is(pane.header_armed, button)
			changed = ui.control_update(&control, hovered, armed, app.animations, frame) || changed
		}
		placed: Maybe(layout.Pane_Rect)
		for rect in w.panes {if rect.content == pane.content {placed = rect}}
		rect, found := placed.?
		if !found {pane.header_status_drawn = false; continue}
		menu_open := pane_header_documents_open(w, rect) || command_menu_shown_for(w, rect.content)
		aside := !pane_header_buttons_shown(w, rect, menu_open)
		animate := app.animations && pane.header_status_drawn
		changed = views.header_status_update(&pane.header_status, aside, animate, frame) || changed
		changed = pane_header_tabs_animate(app, w, &pane, rect, frame) || changed
	}
	return changed
}

// Advances a header's tab row: each tab's hover, close and Add tab hovers, and the gap a drop opens, which
// its neighbours ease aside for (D-069). A ghost tab appears in its gap and then follows it.
@(private = "file")
pane_header_tabs_animate :: proc(
	app: ^App,
	w: ^Window,
	view: ^Pane_View,
	pane: layout.Pane_Rect,
	frame: ui.Frame_Time,
) -> bool {
	state := &view.header_tabs
	drop := pane_header_drop(app, w, pane)
	l := pane_header_layout(w, pane)
	t, shown := pane_header_tab_row(w, pane, l, max(0, l.title.width - state.taken), drop)
	if !shown {
		state.offsets, state.add_offset, state.ghost_shown = {}, {}, false
		return false
	}
	enabled := app.animations
	changed := false
	hover := view.header_hover
	for i in 0 ..< t.count {
		index := t.first + i
		close := hover == views.Header_Tab_Close{index}
		hovered := close || hover == views.Header_Tab{index}
		changed = ui.control_update(&state.controls[i], hovered, false, enabled, frame) || changed
		ui.motion_target(&state.closes[i], close ? 1 : 0, ui.CONTROL_MOTION_DURATION, .Linear, enabled)
		changed = ui.motion_update(&state.closes[i], frame) || changed
		ui.motion_target(&state.offsets[i], pane_header_tab_offset(index, drop), ui.REORDER_DURATION, .Decelerate,
			enabled)
		changed = ui.motion_update(&state.offsets[i], frame) || changed
	}
	add := views.Header_Tab_Add{}
	overflow := views.Header_Tab_Overflow{}
	changed = ui.control_update(&state.add, hover == add, ui.armed_is(view.header_armed, add), enabled, frame) ||
		changed
	changed = ui.control_update(&state.overflow, hover == overflow, false, enabled, frame) || changed
	joining := drop.gap >= 0 && drop.lifted < 0
	ui.motion_target(&state.add_offset, joining ? 1 : 0, ui.REORDER_DURATION, .Decelerate, enabled)
	changed = ui.motion_update(&state.add_offset, frame) || changed
	if joining {
		ui.motion_target(&state.ghost, f32(drop.gap - t.first), ui.REORDER_DURATION, .Decelerate,
			enabled && state.ghost_shown)
		changed = ui.motion_update(&state.ghost, frame) || changed
	}
	state.ghost_shown = joining
	return changed
}

// How many slots tab `index` sits from its own while `drop` opens a gap: one on for a tab at or past the gap
// a joining tab opens; along its own row, the tabs past the moved one close up behind it and those at or past
// the gap make room.
@(private = "file")
pane_header_tab_offset :: proc(index: int, drop: Pane_Header_Drop) -> f32 {
	if drop.gap < 0 {return 0}
	if drop.lifted < 0 {return index >= drop.gap ? 1 : 0}
	if index == drop.lifted {return 0}
	among := index > drop.lifted ? index - 1 : index
	return f32(among - index) + (among >= drop.gap ? 1 : 0)
}

pane_header_controls_animating :: proc(w: ^Window) -> bool {
	for pane in w.pane_views {
		if ui.motion_active(pane.header_status) {return true}
		for control in pane.header_controls {if ui.control_active(control) {return true}}
		tabs := pane.header_tabs
		for i in 0 ..< views.HEADER_TAB_SLOTS {
			if ui.control_active(tabs.controls[i]) || ui.motion_active(tabs.closes[i]) ||
			   ui.motion_active(tabs.offsets[i]) {return true}
		}
		if ui.control_active(tabs.add) || ui.control_active(tabs.overflow) || ui.motion_active(tabs.add_offset) ||
		   ui.motion_active(tabs.ghost) {return true}
	}
	return false
}

// The terminal must not receive either half of a header click: the header swallows the press, and
// pane_header_release finishes it wherever it is released. A tab shows its pane and drags it; the tab row's
// empty part drags the whole place.
pane_header_press :: proc(app: ^App, w: ^Window, e: input.Mouse_Button_Event) {
	pane, target, hit := pane_header_hit(w, f32(e.x), f32(e.y))
	if !hit || selection_active(w) {return}
	gesture_swallow(w, e.button, .Pane_Header)
	if e.button == .Right {
		pane_header_menu_press(app, w, pane, target)
		return
	}
	if e.button != .Left {return}
	x, y := f32(e.x), f32(e.y)
	l := pane_header_layout(w, pane)
	tabs, tabbed := pane_header_tabs(w, pane, l)
	if tab, on_tab := target.(views.Header_Tab); on_tab {
		member := layout.stack_pane_at(window_tree(w), pane.node, tab.index)
		if member == layout.INVALID_NODE {return}
		slot := tabs.slots[tab.index - tabs.first]
		pane_focus(app, w, member)
		pane_drag_press(app, w, member, x, y, offset = x - slot.x)
		return
	}
	pane_focus(app, w, pane.node)
	switch t in target {
	case views.Header_Badge:
		if pane_content_menu_available(pane.content.kind) {profile_menu_open_pane(app, w, pane)}
		return
	case views.Header_Tab_Overflow:
		anchor := pane_header_anchor_under(w, tabs.overflow)
		profile_menu_open_tabs(app, w, pane, anchor.x, anchor.y)
		return
	case Pane_Header_Button:
		#partial switch t {
		case .Links:
			document_menu_open_pane(app, w, pane)
			return
		case .Commands:
			command_menu_open_pane(app, w, pane)
			return
		}
		// A refused button takes the press and does nothing; its tooltip says why.
		if pane_header_refused(w, pane, t) != .None {return}
	case views.Header_Tab, views.Header_Tab_Close, views.Header_Tab_Add, nil:
	}
	if view := pane_view(w, pane.content); view != nil {ui.armed_press(&view.header_armed, target)}
	// Every pane header rearranges panes; a float moves by its own float header.
	if target == nil {pane_drag_press(app, w, pane.node, x, y, whole = tabbed)}
}

// A right press opens the content menu of the split it names, or of a tab Add tab would open.
@(private = "file")
pane_header_menu_press :: proc(app: ^App, w: ^Window, pane: layout.Pane_Rect, target: Pane_Header_Target) {
	if _, add := target.(views.Header_Tab_Add); add {
		tabs, _ := pane_header_tabs(w, pane, pane_header_layout(w, pane))
		anchor := pane_header_anchor_under(w, tabs.add)
		profile_menu_open(app, w, Profile_Menu_Add_Tab{pane.content}, anchor.x, anchor.y)
		return
	}
	button, is_button := target.(Pane_Header_Button)
	if !is_button || pane_header_refused(w, pane, button) != .None {return}
	anchor := pane_header_menu_anchor(w, pane, button)
	#partial switch button {
	case .Split_Right, .Split_Down:
		direction: layout.Direction = button == .Split_Right ? .Right : .Down
		profile_menu_open(app, w, Profile_Menu_Split{pane.content, direction}, anchor.x, anchor.y)
	case .Add_Tab:
		profile_menu_open(app, w, Profile_Menu_Add_Tab{pane.content}, anchor.x, anchor.y)
	}
}

// Closes the pane at `node` of the tree w shows, in its tab's own tree for a linked window.
@(private = "file")
pane_header_close :: proc(app: ^App, w: ^Window, node: layout.Node_Id) {
	if !window_linked(w) {
		pane_close_at(app, w.workspace, w.workspace.selected, node)
		return
	}
	content, is_pane := layout.pane_content(window_tree(w), node)
	if !is_pane {return}
	if home, found := pane_link_home(app, content); found {
		pane_close_at(app, home.workspace, tab_index_by_id(home.workspace, home.tab.id), home.node)
	}
}

pane_header_release :: proc(app: ^App, w: ^Window, e: input.Mouse_Button_Event) {
	pane, target, hit := pane_header_hit(w, f32(e.x), f32(e.y))
	if e.button == .Left && pane_drag_active(w) {
		pane_drag_move(app, w, f32(e.x), f32(e.y), .Shift in e.modifiers)
		pane_header_cancel(w)
		_ = pane_drag_release(app, w)
		return
	}
	if e.button == .Left {
		_ = pane_drag_release(app, w)
	}
	chosen: Pane_Header_Target
	for &view in w.pane_views {
		if e.button == .Left {
			released: Pane_Header_Target
			if hit && view.content == pane.content {released = target}
			fired, ok := ui.armed_release(&view.header_armed, released)
			// A view armed with no target must not clear another view's choice.
			if ok && fired != nil {chosen = fired}
		}
	}
	#partial switch c in chosen {
	case Pane_Header_Button:
		if action, runs := pane_header_command(c); runs {run_action(app, w, action, .Button)}
	case views.Header_Tab_Close:
		member := layout.stack_pane_at(window_tree(w), pane.node, c.index)
		if member != layout.INVALID_NODE {pane_header_close(app, w, member)}
	case views.Header_Tab_Add:
		_ = pane_tab_add_shell(app, w, pane.node)
	}
}

// Follows the hovered header button; a refused button takes no hover, so it stays flat under the arrow.
pane_header_pointer :: proc(w: ^Window, x, y: f32, enabled: bool) -> (bool, Pane_Header_Target) {
	pane, target, hit := pane_header_hit(w, x, y)
	if button, is_button := target.(Pane_Header_Button);
	   is_button && hit && pane_header_refused(w, pane, button) != .None {target = nil}
	if _, badge := target.(views.Header_Badge); badge && !pane_content_menu_available(pane.content.kind) {
		target = nil
	}
	for &view in w.pane_views {
		hover: Pane_Header_Target
		if enabled && hit && view.content == pane.content {hover = target}
		if hover != view.header_hover {view.header_hover = hover; w.dirty = true}
	}
	if !enabled || !hit {return false, nil}
	return true, target
}

// Pane header pointer surface: the header row on every pane.

@(private)
header_claims :: proc(app: ^App, w: ^Window, x, y: f32) -> bool {
	_, _, hit := pane_header_hit(w, x, y)
	return hit
}

@(private)
header_hover :: proc(app: ^App, w: ^Window, owner: Pointer_Target, e: input.Mouse_Move_Event) {
	x, y := f32(e.x), f32(e.y)
	header_pane_update(w, owner, x, y)
	over, target := pane_header_pointer(w, x, y, owner == .Pane_Header && !selection_active(w))
	if owner != .Pane_Header {return}
	// Tabs are dragged and shown with the arrow; the other controls take the hand.
	_, on_tab := target.(views.Header_Tab)
	pointer_set(app, w, over && target != nil && !on_tab && !gesture_swallowing(w) ? .Hand : .Arrow)
}

// A tab's tooltip names its pane in full, which its tab may fade out; the text lives in w.header_tip so
// the tooltip can keep it.
@(private)
header_tooltip :: proc(app: ^App, w: ^Window, x, y: f32) -> string {
	pane, target, hit := pane_header_hit(w, x, y)
	tab, on_tab := target.(views.Header_Tab)
	if !hit || !on_tab {return pane_header_tooltip(w, pane, target)}
	content, _ := layout.pane_content(window_tree(w), layout.stack_pane_at(window_tree(w), pane.node, tab.index))
	title := content_pane_title(app, workspace_session_for_content(app, content), content)
	length := len(title)
	if length > len(w.header_tip) {
		length = len(w.header_tip)
		for length > 0 && !utf8.rune_start(title[length]) {length -= 1}
	}
	copy(w.header_tip[:], title[:length])
	return string(w.header_tip[:length])
}

// Under a tab's title, the directory its pane shows; under Add tab, how to choose what it opens.
@(private)
header_tooltip_card :: proc(app: ^App, w: ^Window, x, y: f32) -> Tooltip_Card {
	pane, target, hit := pane_header_hit(w, x, y)
	if !hit {return {}}
	#partial switch t in target {
	case Pane_Header_Button:
		return pane_header_card(app, w, pane, t)
	case views.Header_Tab_Add:
		return {description = PANE_HEADER_ADD_TAB_HINT}
	case views.Header_Tab:
		content, _ := layout.pane_content(window_tree(w), layout.stack_pane_at(window_tree(w), pane.node, t.index))
		entry := workspace_session_for_content(app, content)
		return {description = entry != nil ? entry.header.directory : content_directory(app, content)}
	}
	return {}
}

// The right-click hint of Add tab, in the tab row and among the header's buttons.
PANE_HEADER_ADD_TAB_HINT :: "Right-click to choose what opens as a tab."

// The command a header button runs, or for Links and Commands the one that opens the same menu on the
// focused pane, which the press makes this one. A refused button names it too: the keyboard still runs it.
@(private)
header_shortcut :: proc(_: ^App, w: ^Window, x, y: f32) -> Tooltip_Shortcut {
	_, target, hit := pane_header_hit(w, x, y)
	if _, add := target.(views.Header_Tab_Add); hit && add {return Action.Pane_Add_Tab}
	button, is_button := target.(Pane_Header_Button)
	if !hit || !is_button {return nil}
	#partial switch button {
	case .Links: return Action.Show_Links
	case .Commands: return Action.Show_Commands
	}
	if action, runs := pane_header_command(button); runs {return action}
	return nil
}

// The header swallows its presses, so it also finishes a release that lands anywhere.
@(private)
header_release :: proc(app: ^App, w: ^Window, e: input.Mouse_Button_Event) -> bool {
	if palette_active(app, w) {pane_header_cancel(w)}
	pane_header_release(app, w, e)
	return true
}

@(private)
header_cancel :: proc(_: ^App, w: ^Window) {
	pane_header_cancel(w)
}

// The pointer left the window, so no pane is under it. Capture loss keeps the hovered pane, which stays
// under the pointer.
@(private)
header_leave :: proc(app: ^App, w: ^Window) {
	header_cancel(app, w)
	w.header_pane = nil
}

// A pane drag follows the pointer once it has started, or while no modal surface is under it.
@(private)
pane_drag_held :: proc(
	app: ^App,
	w: ^Window,
	under: Pointer_Target,
	e: input.Mouse_Move_Event,
) -> host.Pointer_Held {
	if _, pane := pane_drag_grab(w); !pane {return .Free}
	if drag_active(w) == nil && pointer_modal(under) {return .Free}
	if .Left not_in e.buttons {pane_drag_cancel(app, w); return .Ended}
	if !pane_drag_move(app, w, f32(e.x), f32(e.y), .Shift in e.modifiers) {return .Free}
	pointer_set(app, w, .Resize_All)
	return .Taken
}

when AIO_CONTROL {
	// The tab rows of the placed headers that show one, in the terms journeys drive them by: each visible
	// tab's rect, the pane it shows and its close button, from 1; Add tab and the overflow chevron; and the
	// hovered tab as pane:index, empty for none.
	pane_header_tabs_state_report :: proc(r: ^State_Report, w: ^Window) {
		hovered := ""
		for pane in w.panes {
			tabs, shown := pane_header_tabs(w, pane, pane_header_layout(w, pane))
			if !shown {continue}
			tree := window_tree(w)
			for i in 0 ..< tabs.count {
				n := i + 1
				slot := tabs.slots[i]
				state_rect(r, state_key("pane.%d.tab.%d.rect", pane.node, n), slot)
				state_rect(r, state_key("pane.%d.tab.%d.close", pane.node, n),
					views.header_tab_close_rect(slot, w.scale))
				member := layout.stack_pane_at(tree, pane.node, tabs.first + i)
				state_value(r, state_key("pane.%d.tab.%d.pane", pane.node, n), member)
			}
			state_value(r, state_key("pane.%d.tab_first", pane.node), tabs.first)
			state_value(r, state_key("pane.%d.tab_visible", pane.node), tabs.count)
			state_rect(r, state_key("pane.%d.tab_add", pane.node), tabs.add)
			state_rect(r, state_key("pane.%d.tab_overflow", pane.node), tabs.overflow)
			view := pane_view(w, pane.content)
			if view == nil {continue}
			if tab, on_tab := view.header_hover.(views.Header_Tab); on_tab {
				hovered = state_key("%d:%d", pane.node, tab.index + 1)
			}
		}
		state_text(r, "headers.tab_hover", hovered)
	}
}
