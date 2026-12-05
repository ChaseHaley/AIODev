package main

import "cosmos:input"
import "cosmos:platform"
import "cosmos:render"
import "core:math"
import "cosmos:ui"

// Which part of the picker is open; nil is closed. workspace_picker_transition and workspace_picker_list_set
// are its only writers, so a move target, a drag hold or a row press ends with the list it belongs to.
Workspace_Picker_State :: union {
	Workspace_Picker_List,
	Workspace_Picker_Menu,
	Workspace_Picker_Rename,
	Workspace_Picker_Icons,
	Workspace_Picker_Tint,
}

Workspace_Picker_List :: struct {
	sub: Workspace_List_State,
}

// What the list does besides browsing, which is nil.
Workspace_List_State :: union {
	Workspace_Chip_Pressed,
	Workspace_Move_Target,
	Workspace_Order_Pressed,
	Workspace_Order_Lifted,
}

// The chip press that opened the list. A second press on the chip within the double-click time names the
// workspace; it lands on the list because the first press opened it.
Workspace_Chip_Pressed :: struct {
	time_ns: i64,
}

// The rows are destinations for content rather than workspaces to switch to. A pane or tab drag holds
// the list open from its chip, offering a new window as well; that drag's Drop_Workspace_Dropdown
// destination carries the pointer.
Workspace_Move_Target :: struct {
	request: Workspace_Move_Request,
	drag:    bool,
}

Workspace_Picker_Menu :: struct {
	id: u32,
}

Workspace_Picker_Rename :: struct {
	id:    u32,
	error: bool,
}

Workspace_Picker_Icons :: struct {
	id: u32,
}

Workspace_Picker_Tint :: struct {
	id: u32,
}

Workspace_Picker :: struct {
	state: Workspace_Picker_State,
	query: ui.Text_Field,
	// The row editor's text while Workspace_Picker_Rename shows. The buffer is kept for reuse.
	rename: ui.Text_Field,
	rows: [dynamic]Workspace_Row,
	// A navigation cursor over the current targets; workspace_picker_target_at says what it is on.
	selected, scroll: int,
	menu_selected: int,
	menu_hover: u32,
	menu_motion: ui.Control_Motion,
	rename_motion: ui.Motion,
	// The list's query while Icons or Tint edits the field, restored on return. The buffer is kept for reuse.
	saved_query: ui.Text_Field,
	order_positions: [dynamic]Workspace_Order_Position,
	order_settle: Maybe(Workspace_Order_Settle),
}

// What a picker position chooses. Each part of the picker lays its targets out in one order:
//
// - browsing, a row menu or a rename: each workspace row, then each of WORKSPACE_ACTIONS;
// - a keyboard move of tabs: each workspace row, then a new workspace;
// - a drag move, or a keyboard move of a pane: each workspace row, then a new workspace and a new window;
// - icons: each preset icon, then the emoji field, its Apply button and the icon colour button;
// - tint: each preset colour, then Back to icons.
Workspace_Picker_Target :: union {
	Picker_Workspace,
	Picker_Action,
	Picker_New_Workspace,
	Picker_New_Window,
	Picker_Icon,
	Picker_Emoji_Field,
	Picker_Emoji_Apply,
	Picker_Tint_Open,
	Picker_Tint,
	Picker_Tint_Back,
}

// A workspace row: switch to it, or move content into it.
Picker_Workspace :: struct {
	id: u32,
}

// A browse list's command row, one of WORKSPACE_ACTIONS.
Picker_Action :: struct {
	action: Action,
}

// A move's destination row that creates a workspace for the content.
Picker_New_Workspace :: struct {}

// A move's destination row that tears the content off into a new window, which a drag and a pane's keyboard
// move offer.
Picker_New_Window :: struct {}

// A preset icon cell, by its index in WORKSPACE_ICONS.
Picker_Icon :: struct {
	preset: int,
}

Picker_Emoji_Field :: struct {}

Picker_Emoji_Apply :: struct {}

// The icon grid's colour button, which opens the tint grid.
Picker_Tint_Open :: struct {}

// A preset colour cell, by its index in WORKSPACE_ICON_COLORS.
Picker_Tint :: struct {
	tint: int,
}

Picker_Tint_Back :: struct {}

// The cells after the icon grid's preset icons, in the order workspace_picker_target_at lays them out.
Workspace_Icon_Control :: enum {
	Emoji_Field,
	Emoji_Apply,
	Tint_Open,
}

workspace_picker_active :: proc(p: ^Workspace_Picker) -> bool {
	return p.state != nil
}

// Advances the picker's motion: rows settling after a reorder, the rename field and the hovered row's
// menu button. True when the window must draw again.
workspace_picker_animate :: proc(app: ^App, w: ^Window, frame: ui.Frame_Time) -> bool {
	p := &w.workspace_picker
	changed := workspace_order_animate(w, app.animations, frame)
	changed = workspace_row_rename_animate(w, app.animations, frame) || changed
	hovered := p.menu_hover != 0 && workspace_row_index(w, p.menu_hover) >= 0
	return ui.control_update(&p.menu_motion, hovered, false, app.animations, frame) || changed
}

// Only a shown picker keeps the loop awake for its motion.
workspace_picker_animating :: proc(w: ^Window) -> bool {
	p := &w.workspace_picker
	if !workspace_picker_active(p) {return false}
	return workspace_order_animating(p) || ui.motion_active(p.rename_motion) || ui.control_active(p.menu_motion)
}

// The grid the picker lays out; each lays out its presets, then the cells after them.
Workspace_Picker_Grid :: enum {
	None,
	Icons,
	Tint,
}

@(require_results)
workspace_picker_grid :: proc(p: ^Workspace_Picker) -> Workspace_Picker_Grid {
	#partial switch _ in p.state {
	case Workspace_Picker_Icons: return .Icons
	case Workspace_Picker_Tint: return .Tint
	}
	return .None
}

// The icon grid or the tint grid it opens shows.
workspace_picker_icons :: proc(p: ^Workspace_Picker) -> bool {
	return workspace_picker_grid(p) != .None
}

// The workspace whose row menu shows, or 0.
workspace_picker_menu_id :: proc(p: ^Workspace_Picker) -> u32 {
	menu, _ := p.state.(Workspace_Picker_Menu)
	return menu.id
}

// The workspace the row editor renames, or 0.
workspace_picker_rename_id :: proc(p: ^Workspace_Picker) -> u32 {
	rename, _ := p.state.(Workspace_Picker_Rename)
	return rename.id
}

// The workspace whose icon the icon or tint grid edits, or 0.
workspace_picker_icon_id :: proc(p: ^Workspace_Picker) -> u32 {
	#partial switch s in p.state {
	case Workspace_Picker_Icons: return s.id
	case Workspace_Picker_Tint: return s.id
	}
	return 0
}

workspace_picker_move :: proc(p: ^Workspace_Picker) -> (move: Workspace_Move_Target, moving: bool) {
	list := p.state.(Workspace_Picker_List) or_return
	return list.sub.(Workspace_Move_Target)
}

// Whether a pane or tab drag holds the list open as its drop target.
workspace_picker_held :: proc(p: ^Workspace_Picker) -> bool {
	move, moving := workspace_picker_move(p)
	return moving && move.drag
}

// Whether a move offers a new window: every drag does, and a pane's keyboard move.
@(private)
workspace_move_offers_window :: proc(move: Workspace_Move_Target) -> bool {
	return move.drag || (!move.request.whole_tab && move.request.group == 0)
}

// The list shows workspaces to switch to: rows offer their menu and a press may reorder them.
workspace_picker_browsing :: proc(p: ^Workspace_Picker) -> bool {
	list, listing := p.state.(Workspace_Picker_List)
	_, moving := list.sub.(Workspace_Move_Target)
	return listing && !moving
}

workspace_picker_rename_error :: proc(p: ^Workspace_Picker) -> bool {
	rename, renaming := p.state.(Workspace_Picker_Rename)
	return renaming && rename.error
}

// How many preset cells a grid lays out before the cells after them.
@(private, require_results)
workspace_picker_grid_presets :: proc(grid: Workspace_Picker_Grid) -> int {
	presets := 0
	switch grid {
	case .Icons: presets = len(WORKSPACE_ICONS)
	case .Tint: presets = len(WORKSPACE_ICON_COLORS)
	case .None:
	}
	return presets
}

// How many cells the icon or tint grid lays out, and whether one is open.
@(private, require_results)
workspace_picker_grid_count :: proc(p: ^Workspace_Picker) -> (cells: int, open: bool) {
	switch grid := workspace_picker_grid(p); grid {
	case .Icons: cells, open = len(WORKSPACE_ICONS) + len(Workspace_Icon_Control), true
	case .Tint: cells, open = len(WORKSPACE_ICON_COLORS) + 1, true
	case .None: return 0, false
	}
	return
}

// The cell at `index` of a grid: its presets, then the cells after them; nil past the last cell. The one
// order each grid's cells are laid out in.
@(private, require_results)
workspace_picker_grid_target :: proc(grid: Workspace_Picker_Grid, index: int) -> Workspace_Picker_Target {
	presets := workspace_picker_grid_presets(grid)
	switch grid {
	case .Icons:
		if index < presets {return Picker_Icon{index}}
		offset := index - presets
		if offset >= len(Workspace_Icon_Control) {return nil}
		switch Workspace_Icon_Control(offset) {
		case .Emoji_Field: return Picker_Emoji_Field{}
		case .Emoji_Apply: return Picker_Emoji_Apply{}
		case .Tint_Open: return Picker_Tint_Open{}
		}
	case .Tint:
		if index < presets {return Picker_Tint{index}}
		if index == presets {return Picker_Tint_Back{}}
	case .None:
	}
	return nil
}

// The target after the workspace rows: a move's destinations or the browse actions, in their one order.
@(private, require_results)
workspace_picker_tail_at :: proc(p: ^Workspace_Picker, index: int) -> Workspace_Picker_Target {
	if move, moving := workspace_picker_move(p); moving {
		switch index {
		case 0: return Picker_New_Workspace{}
		case 1:
			if workspace_move_offers_window(move) {return Picker_New_Window{}}
		}
		return nil
	}
	@(static, rodata) actions := WORKSPACE_ACTIONS
	if index >= len(actions) {return nil}
	return Picker_Action{actions[index]}
}

// How many targets the current part of the picker lays out: one ordered list, whose end is the nil
// workspace_picker_target_at reports past it.
workspace_picker_count :: proc(w: ^Window) -> int {
	p := &w.workspace_picker
	if cells, open := workspace_picker_grid_count(p); open {return cells}
	tail := 0
	for workspace_picker_tail_at(p, tail) != nil {tail += 1}
	return len(p.rows) + tail
}

// The target at a cursor position: the picker's one ordered target list of workspace rows, a move's
// destinations or a grid's cells. Nil past the last target.
workspace_picker_target_at :: proc(w: ^Window, index: int) -> Workspace_Picker_Target {
	p := &w.workspace_picker
	if index < 0 {return nil}
	if grid := workspace_picker_grid(p); grid != .None {return workspace_picker_grid_target(grid, index)}
	if index < len(p.rows) {return Picker_Workspace{p.rows[index].id}}
	return workspace_picker_tail_at(p, index - len(p.rows))
}

// The cursor position of a target, and whether the current part of the picker shows it.
workspace_picker_target_index :: proc(w: ^Window, target: Workspace_Picker_Target) -> (int, bool) {
	if target == nil {return -1, false}
	for index := 0; ; index += 1 {
		at := workspace_picker_target_at(w, index)
		if at == nil {return -1, false}
		if at == target {return index, true}
	}
}

// The target under the cursor.
workspace_picker_selection :: proc(w: ^Window) -> Workspace_Picker_Target {
	return workspace_picker_target_at(w, w.workspace_picker.selected)
}

// Moves the cursor onto a target the current part of the picker shows; any other target leaves it.
workspace_picker_select_target :: proc(w: ^Window, target: Workspace_Picker_Target) {
	if index, shown := workspace_picker_target_index(w, target); shown {
		w.workspace_picker.selected, w.dirty = index, true
	}
}

// Enters `next`, leaving any list state behind; nil closes the picker. Row motion carries on settling under
// the rows of List, Menu and Rename; the icon grids hide the rows.
@(private)
workspace_picker_transition :: proc(w: ^Window, next: Workspace_Picker_State) {
	p := &w.workspace_picker
	workspace_picker_state_set(w, next)
	switch _ in next {
	case nil, Workspace_Picker_Icons, Workspace_Picker_Tint: workspace_order_stop(p)
	case Workspace_Picker_List, Workspace_Picker_Menu, Workspace_Picker_Rename:
	}
	p.menu_hover, p.menu_selected, p.rename_motion = 0, 0, {}
	ui.field_release(&p.query)
	ui.field_release(&p.rename)
}

// Moves an open list between browsing (nil), a chip press, a move target and a row reorder. Outside the
// list it does nothing.
@(private)
workspace_picker_list_set :: proc(w: ^Window, sub: Workspace_List_State) {
	if _, listing := w.workspace_picker.state.(Workspace_Picker_List); !listing {return}
	workspace_picker_state_set(w, Workspace_Picker_List{sub})
}

// The one write of the picker's state. A lifted row that the new state lets go starts its settle.
@(private = "file")
workspace_picker_state_set :: proc(w: ^Window, next: Workspace_Picker_State) {
	p := &w.workspace_picker
	lifted: u32
	if lift := workspace_order_lift(p); lift != nil {lifted = lift.id}
	p.state = next
	if lifted != 0 && workspace_order_lift(p) == nil {p.order_settle = Workspace_Order_Settle{lifted}}
	w.dirty = true
}

workspace_picker_cancel :: proc(w: ^Window, focus_lost := false) {
	p := &w.workspace_picker
	ui.field_release(&p.query)
	ui.field_release(&p.rename)
	// Windows' emoji picker can take focus before delivering text to the icon field.
	if focus_lost && workspace_picker_icons(p) {return}
	workspace_picker_transition(w, nil)
}

workspace_picker_destroy :: proc(w: ^Window) {
	delete(w.workspace_picker.query.bytes)
	delete(w.workspace_picker.rename.bytes)
	delete(w.workspace_picker.saved_query.bytes)
	delete(w.workspace_picker.rows)
	delete(w.workspace_picker.order_positions)
	w.workspace_picker = {}
}

workspace_picker_layout_changed :: proc(w: ^Window) {
	p := &w.workspace_picker
	if !workspace_picker_active(p) {return}
	p.selected = clamp(p.selected, 0, workspace_picker_count(w) - 1)
	if workspace_picker_icons(p) {
		workspace_icon_picker_reveal(w, workspace_icon_picker_layout(w))
		return
	}
	id := workspace_picker_menu_id(p)
	if id == 0 {id = workspace_picker_rename_id(p)}
	if index := workspace_row_index(w, id); index >= 0 {p.selected = index}
	_, rows := workspace_picker_rect(w)
	p.scroll = clamp(p.scroll, max(0, p.selected - rows + 1), p.selected)
	workspace_picker_scroll(w, 0)
}

// Scrolls the list by `rows` within its current targets. A lifted row reorders among the workspace rows,
// so it scrolls them alone; otherwise every target, including a move's or drag's destinations, counts.
workspace_picker_scroll :: proc(w: ^Window, rows: int) {
	p := &w.workspace_picker
	_, visible := workspace_picker_rect(w)
	count := workspace_order_lift(p) != nil ? len(p.rows) : workspace_picker_count(w)
	p.scroll = clamp(p.scroll + rows, 0, max(0, count - visible))
}

workspace_picker_select :: proc(w: ^Window, index: int) {
	w.workspace_picker.selected, w.dirty = index, true
	workspace_picker_layout_changed(w)
}

// Opens the list from a press on the chip, keeping the press for a double-click.
workspace_picker_chip_press :: proc(app: ^App, w: ^Window, time_ns: i64) {
	workspace_picker_open(app, w)
	workspace_picker_list_set(w, Workspace_Chip_Pressed{time_ns})
}

workspace_picker_button :: proc(app: ^App, w: ^Window, e: input.Mouse_Button_Event) {
	p := &w.workspace_picker
	if !e.pressed {
		ui.field_release(&p.query)
		ui.field_release(&p.rename)
		if e.button == .Left {workspace_order_release(app, w, e)}
		return
	}
	gesture_swallow(w, e.button, .Workspace_Picker)
	x, y := f32(e.x), f32(e.y)
	r, _ := workspace_picker_rect(w)
	if list, listing := p.state.(Workspace_Picker_List); listing && e.button == .Left {
		if chip, pressed := list.sub.(Workspace_Chip_Pressed); pressed &&
		   render.rect_contains(workspace_button_rect(app, w), x, y) &&
		   e.time_ns - chip.time_ns <= ui.DOUBLE_CLICK_NS {
			workspace_name_begin(app, w)
			return
		}
	}
	if _, menu := p.state.(Workspace_Picker_Menu); menu && e.button == .Left {
		workspace_picker_click(app, w, x, y, .Shift in e.modifiers, e.time_ns)
	} else if !render.rect_contains(r, x, y) {
		workspace_picker_cancel(w)
	} else if e.button == .Left {
		if workspace_picker_browsing(p) {
			hit := workspace_picker_hit(w, x, y)
			if _, on_row := workspace_picker_target_at(w, hit).(Picker_Workspace); on_row &&
			   !render.rect_contains(workspace_picker_menu_button_rect(w, hit), x, y) {
				row := workspace_picker_row_rect(w, hit)
				workspace_picker_list_set(w, Workspace_Order_Pressed{id = p.rows[hit].id, start_x = x,
					start_y = y, grab = (y - row.y) / row.height})
				workspace_picker_select(w, hit)
				return
			}
		}
		workspace_picker_click(app, w, x, y, .Shift in e.modifiers, e.time_ns)
	}
}

workspace_picker_hover :: proc(app: ^App, w: ^Window, e: input.Mouse_Move_Event) {
	if workspace_order_hover(app, w, e) {return}
	if workspace_row_hover(app, w, e) {return}
	p := &w.workspace_picker
	x, y := f32(e.x), f32(e.y)
	hover := u32(0)
	shape := platform.Cursor_Shape.Arrow
	if p.query.dragging && .Left in e.buttons {
		workspace_picker_pointer(w, x, false, true)
		shape = .Text
	} else if hit := workspace_picker_hit(w, x, y); hit >= 0 {
		shape = .Hand
		workspace_picker_select(w, hit)
		row, on_row := workspace_picker_target_at(w, hit).(Picker_Workspace)
		if workspace_picker_browsing(p) && on_row &&
		   render.rect_contains(workspace_picker_menu_button_rect(w, hit), x, y) {
			hover = row.id
		}
	} else if render.rect_contains(workspace_picker_field_rect(w), x, y) {
		shape = .Text
	}
	if hover != p.menu_hover {
		p.menu_hover, w.dirty = hover, true
	}
	pointer_set(app, w, shape)
}

workspace_picker_wheel :: proc(w: ^Window, delta: f32) {
	p := &w.workspace_picker
	#partial switch _ in p.state {
	case Workspace_Picker_Menu, Workspace_Picker_Rename: return
	}
	if lift := workspace_order_lift(p); lift != nil {
		workspace_picker_scroll(w, -int(math.sign(delta)))
		workspace_order_move(w, lift.pointer_x, lift.pointer_y)
		w.dirty = true
		return
	}
	workspace_picker_select(w, p.selected - int(math.sign(delta)))
}

when AIO_CONTROL {
	// The workspace button's and picker's verification keys, with the shown workspace's identity.
	workspace_picker_state_report :: proc(r: ^State_Report, app: ^App, w: ^Window) {
		p := &w.workspace_picker
		picker_rect, _ := workspace_picker_rect(w)
		menu_target := workspace_picker_menu_id(p)
		state_value(r, "workspace.id", w.workspace.id)
		state_text(r, "workspace.name", w.workspace.name)
		state_rect(r, "workspace.button", workspace_button_rect(app, w))
		state_value(r, "workspace.button.hover", w.workspace_hovered)
		state_value(r, "workspace.picker", workspace_picker_active(p))
		state_value(r, "workspace.icon.preset", w.workspace.icon.preset)
		state_text(r, "workspace.icon.emoji", w.workspace.icon.emoji)
		state_value(r, "workspace.icon.tint", w.workspace.icon.tint)
		state_value(r, "workspace.picker.colors", workspace_picker_grid(p) == .Tint)
		state_rect(r, "workspace.picker.color_button", workspace_icon_color_button(w))
		state_value(r, "workspace.picker.icons", workspace_picker_icons(p))
		state_value(r, "workspace.picker.selected", p.selected)
		state_value(r, "workspace.picker.count", workspace_picker_count(w))
		state_text(r, "workspace.picker.query", ui.field_string(&p.query))
		state_rect(r, "workspace.picker.rect", picker_rect)
		state_rect(r, "workspace.picker.field", workspace_picker_field_rect(w))
		state_rect(r, "workspace.picker.row", workspace_picker_row_rect(w, p.selected))
		state_value(r, "workspace.picker.menu_target", menu_target)
		state_value(r, "workspace.picker.menu_hover", p.menu_hover)
		state_value(r, "workspace.picker.menu_selected", p.menu_selected)
		state_value(r, "workspace.picker.window_enabled", workspace_row_window_enabled(app, w, menu_target))
		state_text(r, "workspace.picker.window_title", workspace_row_window_title(app, menu_target))
		state_rect(r, "workspace.picker.menu_button", workspace_picker_menu_button_rect(w, p.selected))
		state_rect(r, "workspace.picker.menu_item", workspace_row_menu_item_rect(w, p.menu_selected))
		state_value(r, "workspace.picker.rename_target", workspace_picker_rename_id(p))
		state_text(r, "workspace.picker.rename_value", ui.field_string(&p.rename))
		state_rect(r, "workspace.picker.rename_field", workspace_row_rename_field_rect(w))
		state_value(r, "workspace.picker.rename_error", workspace_picker_rename_error(p))
		state_value(r, "workspace.picker.icon_target", workspace_picker_icon_id(p))
	}
}

// Workspace picker pointer surface

@(private)
workspace_picker_claims :: proc(app: ^App, w: ^Window, x, y: f32) -> bool {
	return workspace_picker_active(&w.workspace_picker)
}

@(private)
workspace_picker_pointer_hover :: proc(
	app: ^App,
	w: ^Window,
	owner: Pointer_Target,
	e: input.Mouse_Move_Event,
) {
	if owner == .Workspace_Picker {workspace_picker_hover(app, w, e)}
}

@(private)
workspace_picker_tooltip :: proc(_: ^App, w: ^Window, x, y: f32) -> string {
	if workspace_picker_on_color(w, x, y) {return "Change icon color"}
	if workspace_picker_on_more(w, x, y) {return "More actions"}
	return ""
}

// The "…" button names the first key that opens the selected row's menu.
@(private)
workspace_picker_shortcut :: proc(_: ^App, w: ^Window, x, y: f32) -> Tooltip_Shortcut {
	if workspace_picker_on_more(w, x, y) {return WORKSPACE_ROW_MENU_KEYS[0]}
	return nil
}

@(private = "file")
workspace_picker_on_color :: proc(w: ^Window, x, y: f32) -> bool {
	_, icons := w.workspace_picker.state.(Workspace_Picker_Icons)
	return icons && render.rect_contains(workspace_icon_color_button(w), x, y)
}

// The row's "…" button, as the hover found it; it opens the row's menu.
@(private = "file")
workspace_picker_on_more :: proc(w: ^Window, x, y: f32) -> bool {
	p := &w.workspace_picker
	return !workspace_picker_on_color(w, x, y) && p.menu_hover != 0 && workspace_row_index(w, p.menu_hover) >= 0
}

@(private)
workspace_picker_pointer_cancel :: proc(app: ^App, w: ^Window) {
	ui.field_release(&w.workspace_picker.query)
	workspace_order_end(w)
	_ = workspace_order_animate(w, app.animations, window_frame_time(app, w))
}

@(private)
workspace_picker_leave :: proc(_: ^App, w: ^Window) {
	w.workspace_picker.menu_hover = 0
}
