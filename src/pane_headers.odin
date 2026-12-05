package main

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
	pane_header_report(app, header, entry.id, title, directory)
	delete(header.title)
	delete(header.directory)
	header.title, header.directory = display_title(title), label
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
// panes add Float and Linked window. A pane in a place with tabs has no Add tab: its strip's + adds them.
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

// What a point on a pane header does: a button, the shell badge's menu, or nil for the title, which
// focuses and drags the pane.
Pane_Header_Target :: views.Header_Target(Pane_Header_Button)

Pane_Header_Layout :: views.Header_Layout(Pane_Header_Button)

// Where a button belongs: the panes whose header shows it, whether it ends a group, and its place in
// the order a narrow header drops buttons: the Links and Commands buttons first, then a file's controls,
// which the palette also runs, then the tiled view controls and Add tab, so splitting, floating and
// closing stay longest.
@(private = "file")
Pane_Header_Placement :: struct {
	tiled, floating, group_end: bool,
	drop:                       int,
}

@(private = "file", require_results)
pane_header_placement :: proc(button: Pane_Header_Button) -> Pane_Header_Placement {
	switch button {
	case .Links:
		return {tiled = true, floating = true, drop = 0}
	case .Commands:
		return {tiled = true, floating = true, group_end = true, drop = 1}
	case .Edit:
		return {tiled = true, floating = true, drop = 3}
	case .Default_App:
		return {tiled = true, floating = true, group_end = true, drop = 2}
	case .Split_Right:
		return {tiled = true, floating = true, drop = 9}
	case .Split_Down:
		return {tiled = true, floating = true, drop = 8}
	case .Add_Tab:
		return {tiled = true, floating = true, group_end = true, drop = 7}
	case .Zoom:
		return {tiled = true, floating = true, drop = 6}
	case .Fill_Window:
		return {tiled = true, floating = true, group_end = true, drop = 4}
	case .Dock:
		return {tiled = true, drop = 10}
	case .Linked_Window:
		return {tiled = true, group_end = true, drop = 5}
	case .Close:
		return {tiled = true, floating = true, drop = 11}
	}
	return {}
}

// Whether the pane belongs to a float, whether drawn in its frame or alone in a fill.
@(private = "file")
pane_in_float :: proc(w: ^Window, pane: layout.Pane_Rect) -> bool {
	tree := window_tree(w)
	return pane.floating || (tree != nil && layout.is_floating(tree, pane.node))
}

// The header row of a pane, which drawing and hit testing share. Every pane can split, zoom, fill and
// close; Float and Linked window apply only to the tiled layout, a pane that takes no pins has no Links
// button, a pane without a shell no Commands button and a pane that is not Markdown no Edit and Default
// App buttons. A pane shown alone by its view carries the hidden panes glyph before its buttons, which
// slides to the header's right end with the program status while the buttons hide.
pane_header_layout :: proc(w: ^Window, pane: layout.Pane_Rect) -> Pane_Header_Layout {
	r := pane.rect
	area := render.Rect{r.x, r.y, r.width, r.height}
	shown: bit_set[Pane_Header_Button]
	ends: bit_set[Pane_Header_Button]
	order: [len(Pane_Header_Button)]Pane_Header_Button
	floating := pane_in_float(w, pane)
	for button in Pane_Header_Button {
		placement := pane_header_placement(button)
		if floating ? placement.floating : placement.tiled {shown += {button}}
		if placement.group_end {ends += {button}}
		order[placement.drop] = button
	}
	if !CONTENT_POLICY[pane.content.kind].documents {shown -= {.Links}}
	if !CONTENT_POLICY[pane.content.kind].commands {shown -= {.Commands}}
	switch pane.content.kind {
	case .Markdown:
	case .Terminal, .Settings, .Changes, .Web, .Neovim:
		shown -= {.Edit, .Default_App}
	}
	tree := window_tree(w)
	// Hide Add tab only when this pane is already a solo tab of a place (its strip's + adds tabs);
	// panes sharing a split inside a tab keep Add tab so they can start a nested tabbed place (D-116).
	if tree != nil && layout.has_place(tree, pane.node) && layout.stack_tab(tree, pane.node) == pane.node {
		shown -= {.Add_Tab}
	}
	// Without a Commands button, Links ends the first group; without Add tab, Split down ends the splits.
	if .Commands not_in shown {ends += {.Links}}
	if .Add_Tab not_in shown {ends += {.Split_Down}}
	widget := hidden_panes_glyph_shown(w, pane) ? views.HIDDEN_PANES_GLYPH_BOX : [2]f32{}
	aside: f32
	if view := pane_view(w, pane.content); view != nil {aside = view.header_status.value}
	return views.header_layout(area, w.scale, shown, ends, order[:], widget, aside)
}

// The view of the pane's container, which its Fill window button shows.
@(private = "file")
pane_header_view :: proc(w: ^Window, pane: layout.Pane_Rect) -> layout.Pane_View {
	tree := window_tree(w)
	return tree == nil ? .Split : layout.pane_view_at(tree, pane.node)
}

// The view the pane's Zoom button leads to and the event it sends: the press focuses the pane, and Zoom acts
// on its container.
@(private = "file")
pane_header_zoom :: proc(
	app: ^App,
	w: ^Window,
	pane: layout.Pane_Rect,
) -> (
	to: layout.Pane_View,
	event: layout.Pane_View_Event,
) {
	tree := window_tree(w)
	if tree == nil {return .Split, .Toggle_Zoom_Pane}
	event = pane_zoom_event(app, w, pane.node)
	to, _ = layout.pane_view_next(tree, pane.node, event)
	return
}

// The icon a header button shows, which can follow the view of the pane's container.
@(private = "file")
pane_header_icon :: proc(
	app: ^App,
	w: ^Window,
	pane: layout.Pane_Rect,
	button: Pane_Header_Button,
) -> ui.Icon {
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
		to, _ := pane_header_zoom(app, w, pane)
		return to == .Split ? .Collapse : .Expand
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
pane_header_tooltip :: proc(
	app: ^App,
	w: ^Window,
	pane: layout.Pane_Rect,
	target: Pane_Header_Target,
) -> string {
	if _, badge := target.(views.Header_Badge); badge && pane_content_menu_available(pane.content.kind) {
		return "Change pane content"
	}
	button, ok := target.(Pane_Header_Button)
	if !ok {return ""}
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
		to, event := pane_header_zoom(app, w, pane)
		tree := window_tree(w)
		in_place := tree != nil && layout.zoom_place(tree, pane.node) != layout.INVALID_NODE
		if to == .Split {return "Unzoom"}
		if event == .Toggle_Zoom_Place && in_place {return "Zoom tab area (double-click: pane alone)"}
		return in_place ? "Zoom pane" : "Zoom"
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
		face.icon = pane_header_icon(app, w, pane, button)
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
	if view != nil {
		view.header_status_drawn = status.glyph != .None || mode_label != "" || l.widget.width > 0
		aside = view.header_status.value
	}
	r := pane.rect
	// The header sits on the pane's own card. Under glass its fill would stack a second frosted wash there,
	// a darker band across the pane's top, so it draws none.
	header_fill := app.theme.glass.on ? render.Color{} : app.theme.pane
	result = views.header_draw(
		&w.list,
		&w.ui_text,
		app.theme,
		{r.x, r.y, r.width, r.height},
		l,
		buttons,
		header_fill,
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
	)
	if result == .Ok && l.widget.width > 0 {hidden_panes_glyph_draw(app, w, l.widget)}
	return result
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
	.Changes_Page, .Web_Page, .Neovim_Page, .Content,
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
@(private)
pane_header_anchor_under :: proc(w: ^Window, face: render.Rect) -> [2]f32 {
	return {face.x + face.width - ui.MENU_WIDTH * w.scale, face.y + face.height + ui.SPACE_1 * w.scale}
}

pane_header_cancel :: proc(w: ^Window) {
	for &view in w.pane_views {
		view.header_hover = nil
		ui.armed_cancel(&view.header_armed)
	}
}

// A relayout moves every header, so each drops its hover and press and its buttons restart at rest. The
// places' strips follow their tabs by key instead (place_strips_sync).
pane_header_relayout_reset :: proc(w: ^Window) {
	pane_header_cancel(w)
	for &view in w.pane_views {view.header_controls = {}}
}

// Advances every header button's hover and press, and slides each placed header's program status to
// where its buttons leave room for it, then the places' strips; true when the window must draw again. A
// status the header did not draw last time lands at once, so it appears in place.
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
	}
	return place_strips_animate(app, w, frame) || changed
}

pane_header_controls_animating :: proc(w: ^Window) -> bool {
	for pane in w.pane_views {
		if ui.motion_active(pane.header_status) {return true}
		for control in pane.header_controls {if ui.control_active(control) {return true}}
	}
	return place_strips_animating(w)
}

// The terminal must not receive either half of a header click: the header swallows the press, and
// pane_header_release finishes it wherever it is released. Presses on a place's strip go to the strip.
pane_header_press :: proc(app: ^App, w: ^Window, e: input.Mouse_Button_Event) {
	if place_strip_press(app, w, e) {return}
	pane, target, hit := pane_header_hit(w, f32(e.x), f32(e.y))
	if !hit || selection_active(w) {return}
	gesture_swallow(w, e.button, .Pane_Header)
	if e.button == .Right {
		pane_header_menu_press(app, w, pane, target, f32(e.x), f32(e.y))
		return
	}
	if e.button != .Left {return}
	pane_focus(app, w, pane.node)
	switch t in target {
	case views.Header_Badge:
		if pane_content_menu_available(pane.content.kind) {profile_menu_open_pane(app, w, pane)}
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
	case nil:
	}
	if view := pane_view(w, pane.content); view != nil {ui.armed_press(&view.header_armed, target)}
	// Every pane header rearranges panes; a float moves by its own float header.
	if target == nil {pane_drag_press(app, w, pane.node, f32(e.x), f32(e.y))}
}

// A right press opens the content menu of the split it names, of the tab Add tab would open, or the pane
// header context menu (Group pane / Group parent split, D-116) on the header title.
@(private = "file")
pane_header_menu_press :: proc(
	app: ^App,
	w: ^Window,
	pane: layout.Pane_Rect,
	target: Pane_Header_Target,
	x, y: f32,
) {
	if target == nil {
		pane_header_context_menu_open(app, w, pane, x, y)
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
		profile_menu_open(app, w, Profile_Menu_Add_Tab{pane.content, 0, true}, anchor.x, anchor.y)
	}
}

pane_header_release :: proc(app: ^App, w: ^Window, e: input.Mouse_Button_Event) {
	pane, target, hit := pane_header_hit(w, f32(e.x), f32(e.y))
	if e.button == .Left && pane_drag_active(w) {
		pane_drag_move(app, w, f32(e.x), f32(e.y), .Shift in e.modifiers, .Control in e.modifiers)
		pane_header_cancel(w)
		_ = pane_drag_release(app, w)
		place_strip_release(app, w, e, dragged = true)
		return
	}
	if e.button == .Left {
		_ = pane_drag_release(app, w)
	}
	place_strip_release(app, w, e)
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
	button, chose := chosen.(Pane_Header_Button)
	if !chose {return}
	if action, runs := pane_header_command(button); runs {run_action(app, w, action, .Button)}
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
	return hit || place_strip_claims(app, w, x, y)
}

@(private)
header_hover :: proc(app: ^App, w: ^Window, owner: Pointer_Target, e: input.Mouse_Move_Event) {
	x, y := f32(e.x), f32(e.y)
	header_pane_update(w, owner, x, y)
	over, target := pane_header_pointer(w, x, y, owner == .Pane_Header && !selection_active(w))
	on_control := place_strip_pointer(app, w, x, y, owner == .Pane_Header && !selection_active(w))
	if owner != .Pane_Header {return}
	pointer_set(app, w, ((over && target != nil) || on_control) && !gesture_swallowing(w) ? .Hand : .Arrow)
}

@(private)
header_tooltip :: proc(app: ^App, w: ^Window, x, y: f32) -> string {
	if tip, on_strip := place_strip_tooltip(app, w, x, y); on_strip {return tip}
	pane, target, _ := pane_header_hit(w, x, y)
	return pane_header_tooltip(app, w, pane, target)
}

@(private)
header_tooltip_card :: proc(app: ^App, w: ^Window, x, y: f32) -> Tooltip_Card {
	if place_strip_claims(app, w, x, y) {return {}}
	pane, target, hit := pane_header_hit(w, x, y)
	button, is_button := target.(Pane_Header_Button)
	if !hit || !is_button {return {}}
	return pane_header_card(app, w, pane, button)
}

// The command a header button runs, or for Links and Commands the one that opens the same menu on the
// focused pane, which the press makes this one. A refused button names it too: the keyboard still runs it.
@(private)
header_shortcut :: proc(_: ^App, w: ^Window, x, y: f32) -> Tooltip_Shortcut {
	_, target, hit := pane_header_hit(w, x, y)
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
	place_strip_cancel(w)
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
	swap, inside := .Shift in e.modifiers, .Control in e.modifiers
	if !pane_drag_move(app, w, f32(e.x), f32(e.y), swap, inside) {return .Free}
	// Tabs moved along their strip keep the arrow, as app tabs do.
	along := false
	if _, carry := pane_drag_state(w); carry != nil {
		drop, placed := carry.destination.(Pane_Drop)
		along = placed && drop.place == .Reorder
	}
	pointer_set(app, w, along ? .Arrow : .Resize_All)
	return .Taken
}
