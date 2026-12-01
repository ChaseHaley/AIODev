package main

import "aio:layout"
import "cosmos:platform"
import "cosmos:render"
import "cosmos:ui"

// What a window's surfaces keep: the one showing, and the storage the menus and name fields reuse while
// one shows. Window embeds it; overlay_surfaces_init and overlay_surfaces_destroy are its lifetime.
Overlay_Surfaces :: struct {
	overlay:           Window_Overlay,
	tab_menu:          Tab_Menu,
	divider_menu:      ui.Menu,
	activity_menu:     ui.Menu,
	activity_row_menu: ui.Menu,
	edit_menu:         ui.Menu,
	profile_menu:      Profile_Menu,
	document_menu:     Document_Menu,
	command_menu:      Command_Menu,
	// The name Overlay_Rename, Overlay_Chip_Name or the picker's rename mode edits. They share it because
	// they exclude each other: opening one closes the others, and each releases the text when it ends.
	rename:            ui.Text_Field,
}

overlay_surfaces_init :: proc(s: ^Overlay_Surfaces) {
	tab_menu_init(&s.tab_menu)
	ui.menu_init(&s.divider_menu)
	ui.menu_init(&s.activity_menu)
	ui.menu_init(&s.activity_row_menu)
	ui.menu_init(&s.edit_menu)
	profile_menu_init(&s.profile_menu)
	document_menu_init(&s.document_menu)
	command_menu_init(&s.command_menu)
}

// Takes w because a document or command menu still showing holds text in w.overlay.
overlay_surfaces_destroy :: proc(w: ^Window) {
	tab_menu_destroy(&w.tab_menu)
	ui.menu_destroy(&w.divider_menu)
	ui.menu_destroy(&w.activity_menu)
	ui.menu_destroy(&w.activity_row_menu)
	ui.menu_destroy(&w.edit_menu)
	profile_menu_destroy(&w.profile_menu)
	document_menu_destroy(w)
	command_menu_destroy(w)
	delete(w.rename.bytes)
}

// The surface a window shows over its content and takes input with, holding what only that surface
// needs. overlay_open and overlay_close are its only writers; each surface's own file changes the
// payload of its variant while it shows.
//
// The palette, the workspace picker and confirmations also take a window's input, but they keep their
// own state: the palette is one app-wide surface (palette_owner.odin), and the picker's modes and the
// confirmation subjects belong to their own files. Holding them here as well would repeat that state,
// so overlay_kind folds them in, and overlay_open and window_overlays_cancel close them, which is what
// keeps every surface exclusive.
Window_Overlay :: union {
	Overlay_Rename,
	Overlay_Chip_Name,
	Overlay_Group_Name,
	Overlay_Tab_Menu,
	Overlay_Divider_Menu,
	Overlay_Activity_Menu,
	Overlay_Activity_Row_Menu,
	Overlay_Edit_Menu,
	Overlay_Profile_Menu,
	Overlay_Document_Menu,
	Overlay_Command_Menu,
	Overlay_Input,
}

// A tab or pane renames in a dialog; the text is w.rename.
Overlay_Rename :: struct {
	target: Rename_Target,
}

// A script input reuses the rename field but never commits a name.
Overlay_Input :: struct {
	title: string,
}

// The window's workspace names in place, in its chip; the text is w.rename.
Overlay_Chip_Name :: struct {
	workspace: u32,
	// The last save found the name in use. Editing the field clears it.
	error:     bool,
}

// A tab group names in place, in its chip, or, just made, in an editor below the chip that also picks its
// colour. The text is w.rename.
Overlay_Group_Name :: struct {
	group:  u32,
	editor: bool,
	// The last save found another group with the name in the group's colour. Editing clears it.
	error:  bool,
}

// The right-clicked tab, or the right-clicked chip's group and that group's first tab, or the right-clicked
// place strip (`place_id`, with `place` naming the right-clicked tab by key, or nil on the empty strip).
// The menu acts on the tab, or on its marked group, or on the group, without activating anything.
Overlay_Tab_Menu :: struct {
	tab:      u32,
	group:    u32,
	place_id: u64,
	place:    Maybe(layout.Content),
}

// A dock edge's, split divider's, or pane header's context menu. Its rows are w.divider_menu.
Overlay_Divider_Menu :: struct {
	target: Divider_Menu_Target,
}

Divider_Menu_Target :: union #no_nil {
	Dock_Edge,
	Divider_Split_Target,
	Pane_Header_Menu_Target,
}

Divider_Split_Target :: struct {
	split: layout.Node_Id,
}

Pane_Header_Menu_Target :: struct {
	pane: layout.Content,
}

// One of the Activity header's menus. Its rows are w.activity_menu.
Overlay_Activity_Menu :: struct {
	kind: Activity_Menu_Kind,
}

// An Activity row's menu, which acts on the pane the row came from. Its rows are w.activity_row_menu.
Overlay_Activity_Row_Menu :: struct {
	session: u32,
}

// The edit menu of a text surface, which acts on the text of the pane `target` names. Its rows are
// w.edit_menu.
Overlay_Edit_Menu :: struct {
	target: Edit_Menu_Target,
}

// What an edit menu edits. Each names its pane by id, never by pointer, so a pane closed while the menu
// is open is simply not found.
Edit_Menu_Target :: union #no_nil {
	Edit_Menu_Markdown,
	Edit_Menu_Web_Url,
}

// A Markdown pane's edit buffer.
Edit_Menu_Markdown :: struct {
	pane: u32,
}

// A web pane's address field.
Edit_Menu_Web_Url :: struct {
	pane: u32,
}

Overlay_Profile_Menu :: struct {
	mode: Profile_Menu_Mode,
}

Overlay_Document_Menu :: struct {
	// The pane whose documents the menu shows and adds to.
	content: layout.Content,
	mode:    Document_Menu_Mode,
}

Overlay_Command_Menu :: struct {
	// The pane whose saved commands the menu shows, runs beside and types into.
	content: layout.Content,
	mode:    Command_Menu_Mode,
}

// Which surface has the window's input. When more than one claims it, which only commands driven from
// outside can arrange, the order here decides, as the order of on_key's checks did.
Overlay_Kind :: enum u8 {
	None,
	Workspace_Picker,
	Rename,
	Chip_Name,
	Tab_Menu,
	Divider_Menu,
	Activity_Menu,
	Activity_Row_Menu,
	Edit_Menu,
	Profile_Menu,
	Document_Menu,
	Command_Menu,
	Confirmation,
	Palette,
}

overlay_kind :: proc(app: ^App, w: ^Window) -> Overlay_Kind {
	if workspace_picker_active(&w.workspace_picker) {return .Workspace_Picker}
	switch _ in w.overlay {
	case Overlay_Rename, Overlay_Input: return .Rename
	case Overlay_Chip_Name, Overlay_Group_Name: return .Chip_Name
	case Overlay_Tab_Menu: return .Tab_Menu
	case Overlay_Divider_Menu: return .Divider_Menu
	case Overlay_Activity_Menu: return .Activity_Menu
	case Overlay_Activity_Row_Menu: return .Activity_Row_Menu
	case Overlay_Edit_Menu: return .Edit_Menu
	case Overlay_Profile_Menu: return .Profile_Menu
	case Overlay_Document_Menu: return .Document_Menu
	case Overlay_Command_Menu: return .Command_Menu
	}
	if ui.confirmation_current(&w.confirmation) != nil {return .Confirmation}
	if palette_active(app, w) {return .Palette}
	return .None
}

// How the window's surface ends when something other than its own controls closes it.
Overlay_Exit :: enum u8 {
	Cancel,
	// The window lost focus or a press landed elsewhere. The chip's name field is not modal, so it keeps
	// the typed name when no other workspace uses it; everything else cancels.
	Leave,
}

// Shows `next` in place of whatever had the window's input, so no two surfaces take it together.
// Callers that cancel the pointer gesture do so first.
overlay_open :: proc(app: ^App, w: ^Window, next: Window_Overlay) {
	overlay_close_all(app, w)
	platform.window_reclaim_focus(&app.platform, w.id)
	w.overlay = next
}

// Ends whatever has the window's input before something else takes it: the window's surface with its
// cancel exit, a palette owned here (which fades out), the picker, an open confirmation and the Activity
// inbox. `reopening` is a confirmation its caller rewrites in place: cancelling it would undo what the
// caller prepared for the new question, such as the tabs a close subset just marked.
overlay_close_all :: proc(app: ^App, w: ^Window, reopening: ^ui.Confirm = nil) {
	overlay_close(app, w)
	palette_close(app, w)
	if workspace_picker_active(&w.workspace_picker) {workspace_picker_cancel(w)}
	current := ui.confirmation_current(&w.confirmation)
	if current != nil && current != reopening {confirmation_cancel(app, w)}
	status_inbox_close(w)
	w.dirty = true
}

// Ends the window's surface, releasing what its variant holds. A rename's saving exit is
// rename_finish, which calls this once the name is stored.
overlay_close :: proc(app: ^App, w: ^Window, exit := Overlay_Exit.Cancel) {
	switch current in w.overlay {
	case nil:
		return
	case Overlay_Chip_Name:
		if exit == .Leave {_ = chip_name_save(app, w, current.workspace)}
		ui.field_release(&w.rename)
	case Overlay_Rename:
		ui.field_release(&w.rename)
	case Overlay_Input:
		script_prompt_cancel(app, w)
		delete(current.title)
		ui.field_release(&w.rename)
	case Overlay_Group_Name:
		if exit == .Leave && !group_name_save(app, w, current.group) {
			notify(app, .Warning, "Another group of this colour has that name, so the name was not changed.")
		}
		ui.field_release(&w.rename)
	case Overlay_Document_Menu:
		document_menu_close(&w.document_menu, current.mode)
	case Overlay_Command_Menu:
		command_menu_close(&w.command_menu, current.mode)
	case Overlay_Tab_Menu:
		_ = ui.submenu_close(&w.tab_menu.submenu)
	case Overlay_Divider_Menu, Overlay_Activity_Menu, Overlay_Activity_Row_Menu, Overlay_Edit_Menu,
	     Overlay_Profile_Menu:
	}
	w.overlay, w.dirty = nil, true
}

// Draws what takes the window's input, in stacking order: a name field, then a confirmation over it, then
// a menu, then the workspace picker.
overlay_draw :: proc(app: ^App, w: ^Window) -> render.Build_Status {
	#partial switch _ in w.overlay {
	case Overlay_Rename, Overlay_Input, Overlay_Chip_Name:
		if result := rename_draw(app, w); result != .Ok {return result}
	case Overlay_Group_Name:
		if result := group_name_draw(app, w); result != .Ok {return result}
	}
	if result := confirmation_draw(app, w); result != .Ok {return result}
	menu: render.Build_Status
	switch _ in w.overlay {
	case Overlay_Tab_Menu:
		menu = tab_menu_draw(app, w)
	case Overlay_Divider_Menu:
		menu = dock_divider_menu_draw(app, w)
	case Overlay_Activity_Menu:
		menu = activity_menu_draw(app, w)
	case Overlay_Activity_Row_Menu:
		menu = activity_row_menu_draw(app, w)
	case Overlay_Edit_Menu:
		menu = edit_menu_draw(app, w)
	case Overlay_Profile_Menu:
		menu = profile_menu_draw(app, w)
	case Overlay_Document_Menu:
		menu = document_menu_draw(app, w)
	case Overlay_Command_Menu:
		menu = command_menu_draw(app, w)
	case nil, Overlay_Rename, Overlay_Input, Overlay_Chip_Name, Overlay_Group_Name:
	}
	if menu != .Ok {return menu}
	if !workspace_picker_active(&w.workspace_picker) {return .Ok}
	return workspace_picker_draw(app, w)
}

// Ends everything that takes the window's input: the window's surface, the palette, the picker and any
// confirmation, plus the transient rail overlay and Activity inbox. Losing focus keeps a chip name that
// can be kept and an icon picker the emoji panel took focus from.
window_overlays_cancel :: proc(app: ^App, w: ^Window, focus_lost := false) {
	palette_release(app, w)
	workspace_picker_cancel(w, focus_lost)
	overlay_close(app, w, focus_lost ? .Leave : .Cancel)
	confirmation_cancel(app, w)
	rail_overlay_dismiss(app, w)
	status_overview_cancel(w)
	w.dirty = true
}
