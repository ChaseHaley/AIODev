package main

import "cosmos:input"
import "aio:layout"
import "cosmos:ui"

// What a press, release and the pointer do on a tab strip, the same for the title bar's strip and the rail
// (the window's workspace tabs) and for every place's strip (D-112). Each owner hit-tests its own strip,
// handles its own controls first (the window's groups, profile chevron and rail scrollbar; a place's empty
// part, which drags the whole place) and hands a hit on a tab, its close button or New tab here. The owner,
// a Tab_Strip_Owner, supplies the rest through the procs below: its marks and the tab they extend from,
// showing a tab, closing tabs, its tab menu, adding a tab and New tab's menu, and its drag.

// The owner of a tab strip: the window's workspace, or a place of the tree the window shows, by its root.
Tab_Strip_Owner :: union {
	Window_Tab_Strip,
	Place_Tab_Strip,
}

Window_Tab_Strip :: struct {
	w: ^Window,
}

Place_Tab_Strip :: struct {
	w:    ^Window,
	root: layout.Node_Id,
}

// A point on a strip: tab `index` in its owner's order, -1 for none, and whether on its close button; or
// New tab.
Tab_Strip_Hit :: struct {
	index:      int,
	close, new: bool,
}

// A press on `hit`. On a tab: Left on its close button arms the close for the release; Left marks as Ctrl
// and Shift ask from the tab marked last, shows the tab and, on a marked tab, arms a drag of every marked
// tab; the middle button closes the tab, or every marked tab with it; the right button opens the tab menu.
// On New tab: Left adds a tab and the right button offers what it opens, from `anchor`. True when the
// press was on one of these.
tab_strip_press :: proc(
	app: ^App,
	o: Tab_Strip_Owner,
	hit: Tab_Strip_Hit,
	e: input.Mouse_Button_Event,
	anchor: [2]f32,
) -> bool {
	x, y := f32(e.x), f32(e.y)
	if hit.new {
		#partial switch e.button {
		case .Left: tab_strip_new(app, o)
		case .Right: tab_strip_new_menu(app, o, anchor.x, anchor.y)
		}
		return true
	}
	if hit.index < 0 {return false}
	#partial switch e.button {
	case .Left:
		if hit.close {
			tab_strip_close_arm(o, hit.index)
			return true
		}
		toggle, range := .Control in e.modifiers, .Shift in e.modifiers
		if marked, chosen := tab_strip_select(app, o, hit.index, toggle, range); chosen && marked {
			tab_strip_drag_begin(app, o, hit.index, x, y, toggle || range)
		}
	case .Middle:
		tab_strip_close(app, o, hit.index)
	case .Right:
		tab_strip_menu(app, o, hit.index, x, y)
	}
	return true
}

// A click on tab `index`: `toggle` (Ctrl) marks it too or unmarks it, `range` (Shift) marks the tabs from the
// one clicked last, and a plain click on an unmarked tab marks it alone; then the tab shows. Returns whether
// it is marked after; false for `chosen` when the marks could not be had.
tab_strip_select :: proc(
	app: ^App,
	o: Tab_Strip_Owner,
	index: int,
	toggle, range: bool,
) -> (
	marked, chosen: bool,
) {
	marks, ok := tab_strip_marks(app, o)
	if !ok {return false, false}
	// A place past the strips that keep marks has none: its tabs show and drag on their own.
	if index >= len(marks) {
		tab_strip_show(app, o, index)
		return true, true
	}
	if toggle || range || !marks[index] {
		ui.tab_selection_update(marks, index, tab_strip_anchor(o), toggle = toggle, range = range)
		tab_strip_marks_store(o, marks)
	}
	if !range {tab_strip_anchor_set(o, index)}
	tab_strip_show(app, o, index)
	return marks[index], true
}

// A Left release finishing a close press: over the close button it was pressed on, `released` (-1 for
// none), the tab closes, or every marked tab with it. False when no close was pressed.
tab_strip_close_release :: proc(app: ^App, o: Tab_Strip_Owner, released: int) -> bool {
	switch s in o {
	case Window_Tab_Strip:
		w := s.w
		if !ui.armed_down(w.tab_close_armed) {return false}
		// Tab ids start at 1, so 0 is no Close button under the release.
		id := released >= 0 ? w.workspace.tabs[released].id : 0
		fired, ok := ui.armed_release(&w.tab_close_armed, id)
		tab_strip_close(app, o, ok ? tab_index_by_id(w.workspace, fired) : -1)
	case Place_Tab_Strip:
		state := place_strip_state(s.w, s.root)
		if state == nil || !ui.armed_down(state.motion.tab_close_armed) {return false}
		key: layout.Content
		if released >= 0 && released < len(state.keys) {key = state.keys[released]}
		if fired, ok := ui.armed_release(&state.motion.tab_close_armed, key); ok {
			tab_strip_close(app, o, place_key_index(state.keys[:], fired))
		}
	}
	return true
}

// A tab pressed and released without a drag: unless the press changed the marks, the tab the strip shows is
// the only one marked.
tab_strip_click_end :: proc(o: Tab_Strip_Owner, modified: bool) {
	if modified {return}
	switch s in o {
	case Window_Tab_Strip:
		workspace_tab_choose(s.w.workspace, s.w.workspace.selected)
	case Place_Tab_Strip:
		state := place_strip_state(s.w, s.root)
		if state == nil {return}
		if index := place_key_index(state.keys[:], state.shown); index >= 0 {place_strip_mark_only(state, index)}
	}
}

// The tooltip over `hit`: its close button names its command, New tab says so, and a tab says nothing.
tab_strip_tooltip :: proc(hit: Tab_Strip_Hit) -> string {
	if hit.new {return "New tab"}
	return hit.index >= 0 && hit.close ? "Close tab" : ""
}

// The marks of `o`'s tabs, in its order, which tab_strip_marks_store keeps: a place's own, or a copy of the
// workspace tabs' in temporary memory; none for a place past the strips that keep marks. False when they
// cannot be had.
@(private = "file")
tab_strip_marks :: proc(app: ^App, o: Tab_Strip_Owner) -> ([]bool, bool) {
	switch s in o {
	case Window_Tab_Strip:
		tabs := s.w.workspace.tabs
		marked, err := make([]bool, len(tabs), context.temp_allocator)
		if err != nil {notify(app, .Error, "Could not select tabs."); return nil, false}
		for tab, i in tabs {marked[i] = tab.marked}
		return marked, true
	case Place_Tab_Strip:
		if state := place_strip_state(s.w, s.root); state != nil {return state.marked[:], true}
	}
	return nil, true
}

@(private = "file")
tab_strip_marks_store :: proc(o: Tab_Strip_Owner, marks: []bool) {
	if s, window := o.(Window_Tab_Strip); window {
		for tab, i in s.w.workspace.tabs {tab.marked = marks[i]}
	}
}

// The tab Shift marks from: the one clicked last without Shift, else the shown one.
@(private = "file")
tab_strip_anchor :: proc(o: Tab_Strip_Owner) -> int {
	switch s in o {
	case Window_Tab_Strip:
		for tab, i in s.w.workspace.tabs {if tab.id == s.w.workspace.selection_anchor {return i}}
		return s.w.workspace.selected
	case Place_Tab_Strip:
		state := place_strip_state(s.w, s.root)
		if anchor := place_key_index(state.keys[:], state.anchor); anchor >= 0 {return anchor}
		return place_key_index(state.keys[:], state.shown)
	}
	return -1
}

@(private = "file")
tab_strip_anchor_set :: proc(o: Tab_Strip_Owner, index: int) {
	switch s in o {
	case Window_Tab_Strip:
		s.w.workspace.selection_anchor = s.w.workspace.tabs[index].id
	case Place_Tab_Strip:
		if state := place_strip_state(s.w, s.root); state != nil {state.anchor = state.keys[index]}
	}
}

// Shows tab `index`, keeping the marks.
@(private = "file")
tab_strip_show :: proc(app: ^App, o: Tab_Strip_Owner, index: int) {
	switch s in o {
	case Window_Tab_Strip:
		tab_select(app, s.w, index, .Preserve_Marks)
		mark_all_dirty(app)
	case Place_Tab_Strip:
		place_strip_show(app, s.w, s.root, index)
	}
}

@(private = "file")
tab_strip_drag_begin :: proc(app: ^App, o: Tab_Strip_Owner, index: int, x, y: f32, modified: bool) {
	switch s in o {
	case Window_Tab_Strip:
		// Overlay selection dismisses its rows; only a stable surface can start reordering.
		if s.w.tabs_horizontal || rail_docked(s.w) {tab_press(app, s.w, index, x, y, modified)}
	case Place_Tab_Strip:
		place_strip_drag_begin(app, s.w, s.root, index, x, y, modified)
	}
}

@(private = "file")
tab_strip_close_arm :: proc(o: Tab_Strip_Owner, index: int) {
	switch s in o {
	case Window_Tab_Strip:
		ui.armed_press(&s.w.tab_close_armed, s.w.workspace.tabs[index].id)
	case Place_Tab_Strip:
		if state := place_strip_state(s.w, s.root); state != nil {
			ui.armed_press(&state.motion.tab_close_armed, state.keys[index])
		}
	}
}

// Closes tab `index`, or every marked tab with it, asking as closing them asks; -1 closes nothing.
@(private = "file")
tab_strip_close :: proc(app: ^App, o: Tab_Strip_Owner, index: int) {
	switch s in o {
	case Window_Tab_Strip:
		tab_interaction_close(app, s.w, index)
	case Place_Tab_Strip:
		if state := place_strip_state(s.w, s.root); state != nil && index >= 0 && index < len(state.keys) {
			place_tab_close_request(app, s.w, state.place_id, state.keys[index])
		}
	}
}

@(private = "file")
tab_strip_menu :: proc(app: ^App, o: Tab_Strip_Owner, index: int, x, y: f32) {
	switch s in o {
	case Window_Tab_Strip:
		tab_menu_open(app, s.w, index, x, y)
		rail_overlay_dismiss(app, s.w)
	case Place_Tab_Strip:
		if state := place_strip_state(s.w, s.root); state != nil {
			place_tab_menu_open(app, s.w, state.place_id, state.keys[index], x, y)
		}
	}
}

@(private = "file")
tab_strip_new :: proc(app: ^App, o: Tab_Strip_Owner) {
	switch s in o {
	case Window_Tab_Strip:
		tab_new(app, s.w)
		rail_overlay_dismiss(app, s.w)
	case Place_Tab_Strip:
		_ = place_tab_add(app, s.w, s.root)
	}
}

// New tab's menu, below the point pressed: the title bar's offers profiles, a place's what a new tab opens.
@(private = "file")
tab_strip_new_menu :: proc(app: ^App, o: Tab_Strip_Owner, x, y: f32) {
	switch s in o {
	case Window_Tab_Strip:
		profile_menu_open_new_tab(app, s.w, x, y)
	case Place_Tab_Strip:
		tree := window_tree(s.w)
		content, _ := layout.pane_content(tree, layout.tab_pane(tree, s.root))
		profile_menu_open(app, s.w, Profile_Menu_Add_Tab{content, layout.place_id(tree, s.root), false}, x, y)
	}
}
