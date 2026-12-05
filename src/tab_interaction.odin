package main

import "cosmos:input"
import "aio:views"
import "cosmos:render"
import "cosmos:ui"
import "cosmos:host"

// A control on the tab strip or rail: a tab, a tab group's chip, the new-tab button or the profile
// chevron. Nil is none: empty chrome or outside it.
Tab_Chrome_Target :: union {
	Tab_Chrome_Tab,
	Tab_Chrome_Group,
	Tab_Chrome_New,
	Tab_Chrome_Profiles,
}

// A tab by its id in the window's workspace, never by its place: the hover, press and Close press a target
// names stay on the tab when a reorder, insert or close moves it to another slot.
Tab_Chrome_Tab :: struct {
	id: u32,
}

// A group's chip, by the group's id in the window's workspace.
Tab_Chrome_Group :: struct {
	id: u32,
}

Tab_Chrome_New :: struct {}

Tab_Chrome_Profiles :: struct {}

// Where a point falls on the tab chrome. `inside` is false off the strip or rail; inside it, a nil
// target is empty chrome. `close` marks the target tab's close button.
Tab_Interaction_Hit :: struct {
	target:      Tab_Chrome_Target,
	inside:      bool,
	close:       bool,
	menu_anchor: [2]f32,
}

// What a chrome target under a point does: a tab marks its close button, and a menu target opens its menu
// anchored at `anchor`.
@(private)
tab_target_hit :: proc(target: Tab_Chrome_Target, anchor: [2]f32, close: bool) -> Tab_Interaction_Hit {
	hit := Tab_Interaction_Hit{target = target, inside = true}
	switch _ in target {
	case Tab_Chrome_Tab:
		hit.close = close
	case Tab_Chrome_New, Tab_Chrome_Group, Tab_Chrome_Profiles:
		hit.menu_anchor = anchor
	}
	return hit
}

// The tab whose room holds a point in the strip's `bar`, or vertically in the rail's `layout`, dragged tabs
// above the rest: -1 for none. The caller has checked the point lies in the strip or rail.
@(private)
tab_hit_scan :: proc(
	w: ^Window,
	count: int,
	x, y: f32,
	horizontal: bool,
	bar: views.Tab_Bar,
	rail: views.Rail_Layout,
) -> int {
	for pass in 0 ..< 2 {
		for index := count - 1; index >= 0; index -= 1 {
			foreground := tab_drag_active(w) && w.workspace.tabs[index].marked
			if foreground != (pass == 0) || !tab_shown(w.workspace, index) {continue}
			if horizontal {
				r := tab_strip_rect(w, bar, index)
				if x >= r.x && x < r.x + r.width {return index}
			} else if render.rect_contains(rail_tab_rect(w, rail, index), x, y) {
				return index
			}
		}
	}
	return -1
}

// The target naming tab `index` of the window's workspace.
tab_chrome_tab :: proc(w: ^Window, index: int) -> Tab_Chrome_Tab {
	return {w.workspace.tabs[index].id}
}

// Whether tab `index` of the window's workspace draws hovered: the pointer is over that tab.
tab_hovered :: proc(w: ^Window, index: int) -> bool {
	return w.tab_hover == tab_chrome_tab(w, index)
}

// Whether tab `index` draws pressed: a Left press on it is held.
tab_pressed :: proc(w: ^Window, index: int) -> bool {
	return gesture_tab_pressed(w) == tab_chrome_tab(w, index)
}

tab_chrome_hit :: proc(
	app: ^App,
	w: ^Window,
	x, y: f32,
	button: input.Mouse_Button,
) -> Tab_Interaction_Hit {
	if w.tabs_horizontal {return strip_tab_interaction_hit(app, w, x, y, button)}
	return rail_tab_interaction_hit(w, x, y, button)
}

tab_interaction_press :: proc(app: ^App, w: ^Window, e: input.Mouse_Button_Event) {
	x, y := f32(e.x), f32(e.y)
	if e.button == .Left && !w.tabs_horizontal && rail_scrollbar_press(app, w, x, y) {return}
	hit := tab_chrome_hit(app, w, x, y, e.button)
	// A Left press draws its tab, new-tab button or rail row pressed until the release; the strip's
	// profile chevron opens its menu without drawing pressed.
	if e.button == .Left && hit.target != nil {
		_, profiles := hit.target.(Tab_Chrome_Profiles)
		if !w.tabs_horizontal || !profiles {gesture_tab_press(w, hit.target)}
	}
	if !hit.inside {return}
	switch target in hit.target {
	case Tab_Chrome_Profiles:
		if e.button == .Left {profile_menu_open_new_tab(app, w, hit.menu_anchor[0], hit.menu_anchor[1])}
	case Tab_Chrome_New:
		_ = tab_strip_press(app, Window_Tab_Strip{w}, {index = -1, new = true}, e, hit.menu_anchor)
	case Tab_Chrome_Group:
		#partial switch e.button {
		case .Left:
			// A click folds the group when it ends without a drag; a drag carries the whole group. An
			// overlay rail, which cannot reorder, folds at once.
			group := tab_group_find(w.workspace, target.id)
			if group == nil {return}
			if w.tabs_horizontal || rail_docked(w) {
				tab_chip_press(app, w, target.id, x, y)
			} else {
				_ = tab_group_fold(app, w, target.id, !group.folded)
			}
		case .Right:
			tab_group_menu_open(app, w, target.id, x, y)
			rail_overlay_dismiss(app, w)
		}
	case Tab_Chrome_Tab:
		strip_hit := Tab_Strip_Hit{index = tab_index_by_id(w.workspace, target.id), close = hit.close}
		_ = tab_strip_press(app, Window_Tab_Strip{w}, strip_hit, e, hit.menu_anchor)
	}
}

@(private)
tab_interaction_close :: proc(app: ^App, w: ^Window, index: int) {
	id := w.id
	if index >= 0 {tab_close_request(app, w, index)}
	// Closing the last tab may retire this window.
	if current := window_find(app, id); current != nil {rail_overlay_dismiss(app, current)}
}

@(require_results)
tab_interaction_release :: proc(app: ^App, w: ^Window, x, y: f32) -> bool {
	if !ui.armed_down(w.tab_close_armed) {return false}
	hit := tab_chrome_hit(app, w, x, y, .Left)
	released := -1
	if tab, on_tab := hit.target.(Tab_Chrome_Tab); on_tab && hit.close {
		released = tab_index_by_id(w.workspace, tab.id)
	}
	return tab_strip_close_release(app, Window_Tab_Strip{w}, released)
}

// Tab strip and rail pointer surface

@(private)
tabs_claims :: proc(app: ^App, w: ^Window, x, y: f32) -> bool {
	return tab_chrome_hit(app, w, x, y, .Left).inside
}

@(private)
tabs_hover :: proc(app: ^App, w: ^Window, owner: Pointer_Target, e: input.Mouse_Move_Event) {
	x, y := f32(e.x), f32(e.y)
	// The rail's scrollbar lies over the right of its rows and takes the pointer from them.
	on_bar := owner == .Tabs && !w.tabs_horizontal && rail_scrollbar_hover(w, x, y)
	if owner != .Tabs && w.rail_bar_hover {w.rail_bar_hover, w.dirty = false, true}
	hover: Tab_Chrome_Target
	if owner == .Tabs && !on_bar {hover = tab_chrome_hit(app, w, x, y, .Left).target}
	if hover != w.tab_hover {w.tab_hover, w.dirty = hover, true}
	if owner == .Tabs {pointer_set(app, w, on_bar ? .Arrow : chrome_pointer(app, w, x, y))}
}

@(private)
tabs_tooltip :: proc(app: ^App, w: ^Window, x, y: f32) -> string {
	hit := tab_chrome_hit(app, w, x, y, .Left)
	switch target in hit.target {
	case Tab_Chrome_Tab:
		return tab_strip_tooltip({index = tab_index_by_id(w.workspace, target.id), close = hit.close})
	case Tab_Chrome_Group:
		group := tab_group_find(w.workspace, target.id)
		if group != nil {return group.folded ? "Unfold group" : "Fold group"}
	case Tab_Chrome_Profiles: return "Choose new tab content"
	case Tab_Chrome_New: if w.tabs_horizontal {return tab_strip_tooltip({index = -1, new = true})}
	case nil:
	}
	return ""
}

// The commands that do from the keyboard what a tab's close button and a group chip do for the selected
// tab: close it, and fold or unfold its group.
@(private)
tabs_shortcut :: proc(app: ^App, w: ^Window, x, y: f32) -> Tooltip_Shortcut {
	hit := tab_chrome_hit(app, w, x, y, .Left)
	switch _ in hit.target {
	case Tab_Chrome_Tab: if hit.close {return Action.Close_Tab}
	case Tab_Chrome_Group: return Action.Fold_Tab_Group
	case Tab_Chrome_New: return Action.New_Tab
	case Tab_Chrome_Profiles, nil:
	}
	return nil
}

// A tab close fires on a matching release; a tab drag settles wherever it is released.
@(private)
tabs_release :: proc(app: ^App, w: ^Window, e: input.Mouse_Button_Event) -> bool {
	if e.button != .Left {return false}
	if rail_scrollbar_release(w) {return true}
	w.dirty = true
	if tab_interaction_release(app, w, f32(e.x), f32(e.y)) {return true}
	if !tab_drag_held(w) {return false}
	// A drag holding a workspace dropdown open drops on the row under the release.
	if drag_holds_dropdown(w) {_ = tab_drag_move(app, w, f32(e.x), f32(e.y))}
	tab_drag_finish(app, w)
	return true
}

@(private)
tabs_cancel :: proc(_: ^App, w: ^Window) {
	w.tab_hover = nil
	ui.armed_cancel(&w.tab_close_armed)
	_ = rail_scrollbar_release(w)
}

@(private)
tabs_leave :: proc(_: ^App, w: ^Window) {
	w.tab_hover = nil
	w.rail_bar_hover = false
	gesture_tab_unpress(w)
}

// A tab drag follows the pointer once it has started, or while no modal surface is under it.
@(private)
tabs_held :: proc(
	app: ^App,
	w: ^Window,
	under: Pointer_Target,
	e: input.Mouse_Move_Event,
) -> host.Pointer_Held {
	if .Left in e.buttons && rail_scrollbar_move(w, f32(e.y)) {return .Taken}
	if !tab_drag_held(w) || drag_active(w) == nil && pointer_modal(under) {return .Free}
	if .Left not_in e.buttons {tab_drag_cancel(app, w); return .Ended}
	if !tab_drag_move(app, w, f32(e.x), f32(e.y)) {return .Free}
	if a, carry := tab_drag_state(w); a != nil {
		_, reorder := carry.destination.(Drop_Reorder)
		pointer_set(app, w, carry.destination == nil || reorder ? .Arrow : .Resize_All)
	}
	return .Taken
}
