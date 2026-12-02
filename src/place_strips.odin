package main

import "cosmos:input"
import "aio:layout"
import "core:math"
import "cosmos:render"
import "aio:views"
import "cosmos:ui"
import "core:time"

// The tab strips of the places a window shows with tabs (D-112): the title bar's tab strip, adapted to the
// tabs of a place. They lay out and draw with views.Tab_Bar and views.tab_draw, keep their motion in a
// Tab_Strip_Motion keyed by each tab's key (place_tab_key), and take the pointer as the title bar's strip
// does: a click shows a tab, Ctrl and Shift mark tabs, x and the middle button close a tab or every marked
// tab, the right button opens the tab menu, and a drag moves the marked tabs along the strip live. A drag
// that leaves the strip carries on as a pane drag (arrange.odin), with the marked tabs following the one
// held. w.stacks says where each strip and plate lies. A strip shares the pane headers' pointer surface
// (pane_headers.odin), as it rearranges panes the same way.

// The most places with tabs whose strips keep their motion and marks; more strips draw at rest.
@(private = "file")
PLACE_STRIP_STATES :: 32

// A place's strip: its tabs by key in order, which marks and motion are aligned with, the tab Shift marks
// from, the tab shown and where the strip lay at the last sync.
//
// A state belongs to a place by its permanent Place.id (`place_id`), so nested places with shared leftmost
// panes never collide and each place keeps its motion and marks while its tabs change.
Place_Strip_State :: struct {
	// The place it belonged to at the last sync. A state with place_id == 0 is free.
	place_id:      u64,
	root:          layout.Node_Id,
	keys:          [dynamic]layout.Content,
	marked:        [dynamic]bool,
	anchor, shown: layout.Content,
	strip:         render.Rect,
	motion:        Tab_Strip_Motion(layout.Content),
	// The hover and press of the strip's Zoom button.
	zoom_control:  ui.Control_Motion,
}

// A tab of a strip by its key, and whether the point is on its close button.
Place_Strip_Tab :: struct {
	key:   layout.Content,
	close: bool,
}

// +, after the last tab: a new shell tab at the place's end.
Place_Strip_New :: struct {}

// The Zoom button at the strip's right end, under pane.zoom_style Buttons: the place zoomed, or unzoomed.
Place_Strip_Zoom :: struct {}

// What a point on a strip does, or nil for its empty part, which drags the whole place.
Place_Strip_Target :: union {
	Place_Strip_Tab,
	Place_Strip_New,
	Place_Strip_Zoom,
}

// A strip control of the place at `root`.
Place_Strip_Hover :: struct {
	root:   layout.Node_Id,
	target: Place_Strip_Target,
}

// A Left press on the tab with key `key` of place `place_id`, which its release finishes when no drag
// started: unless it changed the marks, the marks come back to the shown tab alone.
Place_Strip_Press :: struct {
	place_id: u64,
	key:      layout.Content,
	modified: bool,
}

// A drag of marked tabs along their own strip, which moves them live. `order` is the place's tabs as they
// were, which leaving the strip or a cancel puts back; `grabbed` is the tab the pointer holds.
Place_Strip_Reorder :: struct {
	place_id: u64,
	order:    [dynamic]layout.Content,
	grabbed:  layout.Content,
	active:   bool,
}

// The window's strips: each place's state, the control under the pointer, whether a Left press on a strip is
// held, which draws the control under the pointer pressed, the press on a tab, and a drag along a strip.
Place_Strips :: struct {
	states:  [PLACE_STRIP_STATES]Place_Strip_State,
	hover:   Maybe(Place_Strip_Hover),
	held:    bool,
	press:   Maybe(Place_Strip_Press),
	reorder: Place_Strip_Reorder,
}

// A place's strip as laid out now, with its Zoom button's rect, empty when it has none.
Place_Strip_Point :: struct {
	root:  layout.Node_Id,
	bar:   views.Tab_Bar,
	strip: render.Rect,
	zoom:  render.Rect,
}

place_strips_destroy :: proc(w: ^Window) {
	for &state in w.place_strips.states {
		delete(state.keys)
		delete(state.marked)
		tab_strip_motion_destroy(&state.motion)
	}
	delete(w.place_strips.reorder.order)
	w.place_strips = {}
}

@(private = "file")
place_rect :: proc(r: layout.Rect) -> render.Rect {
	return {r.x, r.y, r.width, r.height}
}

// A tab's key: the content of its first pane, which stays while focus moves between the tab's panes and while
// the layout renumbers its nodes.
place_tab_key :: proc(tree: ^layout.Layout, tab: layout.Node_Id) -> layout.Content {
	node := tab
	for int(node) < len(tree.nodes) {
		#partial switch n in tree.nodes[node] {
		case layout.Split:
			node = n.first
		case layout.Place:
			node = n.child
		case:
			content, _ := layout.pane_content(tree, node)
			return content
		}
	}
	content, _ := layout.pane_content(tree, node)
	return content
}

// The tab of Place `place_id` (or the nearest Place when `place_id` is 0) with key `key`, or INVALID_NODE.
place_tab_in :: proc(tree: ^layout.Layout, place_id: u64, key: layout.Content) -> layout.Node_Id {
	node := layout.find_content(tree, key)
	if node == layout.INVALID_NODE {return layout.INVALID_NODE}
	if place_id != 0 {
		root := layout.find_place(tree, place_id)
		return root == layout.INVALID_NODE ? layout.INVALID_NODE : layout.stack_tab_in(tree, root, node)
	}
	return layout.stack_tab(tree, node)
}

// The tab of w's tree with key `key`, or INVALID_NODE.
place_tab_of :: proc(tree: ^layout.Layout, key: layout.Content) -> layout.Node_Id {
	return place_tab_in(tree, 0, key)
}

place_key_index :: proc(keys: []layout.Content, key: layout.Content) -> int {
	for candidate, i in keys {if candidate == key {return i}}
	return -1
}

// The strip of `stack` as laid out now, opening room for a tab a drop would add and keeping room for its
// Zoom button.
@(private = "file")
place_strip_bar :: proc(app: ^App, w: ^Window, stack: layout.Stack_Rect) -> views.Tab_Bar {
	tree := window_tree(w)
	room := stack.floating ? app.theme.tab_bar : app.theme.window
	if app.theme.glass.on {
		// The strip's island (place_strip_draw) is the room its tabs stand on.
		room = render.Color{0, 0, 0, 0}
	} else if stack.depth > 1 {
		room = views.place_plate_color(app.theme, stack.depth - 1)
	}
	plate := views.place_plate_color(app.theme, stack.depth)
	incoming := place_strip_gap(app, w, stack.root) >= 0 ? 1 : 0
	count := layout.stack_count(tree, stack.root)
	trailing := place_strip_zoom(app, w, stack).width
	return views.place_strip_bar(place_rect(stack.strip), count, incoming, room, plate, w.scale, trailing)
}

// The Zoom button of `stack`'s strip, under pane.zoom_style Buttons for a place Zoom can show apart from
// its panes (layout.zoom_place); empty otherwise.
@(private = "file")
place_strip_zoom :: proc(app: ^App, w: ^Window, stack: layout.Stack_Rect) -> render.Rect {
	if app.settings.pane.zoom_style != .Buttons {return {}}
	tree := window_tree(w)
	if tree == nil || layout.zoom_place(tree, stack.root) != stack.root {return {}}
	return views.place_strip_zoom_rect(place_rect(stack.strip), w.scale)
}

// The strip under x, y, unless a pane of another float covers it there.
place_strip_at :: proc(app: ^App, w: ^Window, x, y: f32) -> (Place_Strip_Point, bool) {
	#reverse for stack in w.stacks {
		strip := place_rect(stack.strip)
		if !render.rect_contains(strip, x, y) {continue}
		if pane, covered := layout.hit_test(w.panes[:], x, y);
		   covered && (!stack.floating || pane.group != stack.group) {return {}, false}
		place_strips_sync(w)
		return {stack.root, place_strip_bar(app, w, stack), strip, place_strip_zoom(app, w, stack)}, true
	}
	return {}, false
}

place_strip_claims :: proc(app: ^App, w: ^Window, x, y: f32) -> bool {
	_, on_strip := place_strip_at(app, w, x, y)
	return on_strip
}

// Gives each place with tabs its strip state, matched by its permanent Place.id (`stack.id`), and aligns
// the state's keys, marks and motion with the place's tabs as they are now: a tab that moved takes its motion
// and mark along, a new one rests in its place unmarked, and one that left takes them away. A new state lands
// at rest with the shown tab marked; a shown tab that changed while unmarked becomes the only one marked, as
// showing an app tab does.
@(private = "file")
place_strips_sync :: proc(w: ^Window) {
	tree := window_tree(w)
	if tree == nil {return}
	states := &w.place_strips.states
	claimed: [PLACE_STRIP_STATES]bool
	for stack in w.stacks {
		best := -1
		for &state, i in states {
			if !claimed[i] && state.place_id != 0 && state.place_id == stack.id {best = i; break}
		}
		fresh := best < 0
		if fresh {
			for state, i in states {if !claimed[i] && state.place_id == 0 && len(state.keys) == 0 {best = i; break}}
			if best < 0 {continue}
		}
		claimed[best] = true
		state := &states[best]
		state.place_id = stack.id
		state.root = stack.root
		// A strip that moved or changed its tab count moves its tabs under a still pointer, so the strips
		// forget the hover until the pointer moves, as the title bar's strip does when its count changes.
		count := len(state.keys)
		place_strip_align(state, tree, stack.root)
		if strip := place_rect(stack.strip); strip != state.strip || count != len(state.keys) {
			state.strip = strip
			if w.place_strips.hover != nil {w.place_strips.hover, w.dirty = nil, true}
		}
		shown := place_tab_key(tree, layout.stack_shown_tab(tree, stack.root))
		index := place_key_index(state.keys[:], shown)
		if fresh {
			state.motion.tab_underline = {value = f32(index), target = f32(index)}
			state.shown = {}
		}
		if shown == state.shown || index < 0 {continue}
		state.shown = shown
		if !state.marked[index] {place_strip_mark_only(state, index)}
	}
	for &state, i in states {
		if claimed[i] || (state.place_id == 0 && len(state.keys) == 0) {continue}
		state.place_id = 0
		clear(&state.keys)
		clear(&state.marked)
		tab_strip_motion_clear(&state.motion)
		state.motion.tab_underline, state.motion.tab_underline_offset = {}, {}
		ui.armed_cancel(&state.motion.tab_close_armed)
		state.zoom_control = {}
		state.anchor, state.shown = {}, {}
	}
}

// Moves `state`'s keys, marks and positions to the order of the place at `root`'s tabs.
@(private = "file")
place_strip_align :: proc(state: ^Place_Strip_State, tree: ^layout.Layout, root: layout.Node_Id) {
	count := layout.stack_count(tree, root)
	for i in 0 ..< count {
		key := place_tab_key(tree, layout.stack_tab_at(tree, root, i))
		at := -1
		if i < len(state.keys) {
			at = place_key_index(state.keys[i:], key)
			if at >= 0 {at += i}
		}
		switch {
		case at == i:
		case at > i:
			marked := state.marked[at]
			ordered_remove(&state.keys, at)
			ordered_remove(&state.marked, at)
			inject_at(&state.keys, i, key)
			inject_at(&state.marked, i, marked)
			tab_strip_move(&state.motion, at, i)
		case:
			inject_at(&state.keys, i, key)
			inject_at(&state.marked, i, false)
			tab_strip_insert(&state.motion, i, 1)
		}
	}
	resize(&state.keys, count)
	resize(&state.marked, count)
	_ = tab_strip_resize(&state.motion, count)
}

// Marks tab `index` of `state` alone, as the tab Shift marks from.
place_strip_mark_only :: proc(state: ^Place_Strip_State, index: int) {
	for &marked, i in state.marked {marked = i == index}
	state.anchor = state.keys[index]
}

place_strip_state :: proc(w: ^Window, root: layout.Node_Id) -> ^Place_Strip_State {
	for &state in w.place_strips.states {
		if len(state.keys) > 0 && state.root == root {return &state}
	}
	return nil
}

place_strip_state_by_id :: proc(w: ^Window, place_id: u64) -> ^Place_Strip_State {
	if place_id == 0 {return nil}
	place_strips_sync(w)
	for &state in w.place_strips.states {
		if len(state.keys) > 0 && state.place_id == place_id {return &state}
	}
	return nil
}

// The state of the place holding the tab with key `key` in w (in `place_id` when nonzero).
@(private = "file")
place_strip_state_of :: proc(w: ^Window, place_id: u64, key: layout.Content) -> ^Place_Strip_State {
	if place_id != 0 {return place_strip_state_by_id(w, place_id)}
	place_strips_sync(w)
	tree := window_tree(w)
	node := layout.find_content(tree, key)
	if node == layout.INVALID_NODE {return nil}
	return place_strip_state(w, layout.stack_root(tree, node))
}

// Whether `state`'s marked tabs ride on the pointer along their strip.
@(private = "file")
place_strip_lifted :: proc(w: ^Window, state: ^Place_Strip_State) -> bool {
	reorder := w.place_strips.reorder
	return state != nil && reorder.active && state.place_id == reorder.place_id &&
		place_key_index(state.keys[:], reorder.grabbed) >= 0
}

// Where tab `index` of the strip `bar` draws: following its motion, or in its slot without a state.
@(private = "file")
place_tab_x :: proc(state: ^Place_Strip_State, bar: views.Tab_Bar, index: int, scale: f32) -> f32 {
	if state == nil {return bar.x + f32(index) * bar.tab_width}
	return tab_strip_motion_x(&state.motion, bar, index, scale)
}

// The index in tab order the gap a pane drag's Join opens in the strip of the place at `root` in w is at, or
// -1 for none. A drag from any window can drop here.
@(private = "file")
place_strip_gap :: proc(app: ^App, w: ^Window, root: layout.Node_Id) -> int {
	tree := window_tree(w)
	for source in app.windows {
		_, carry := pane_drag_state(source)
		if carry == nil {continue}
		drop, placed := carry.destination.(Pane_Drop)
		if !placed || drop.window != w.id || drop.fit != .Fits || drop.place != .Join || drop.nest {continue}
		if int(drop.target) >= len(tree.nodes) || layout.stack_root(tree, drop.target) != root {continue}
		return drop.index
	}
	return -1
}

// Advances every strip as the title bar's strip advances: tabs easing to their slots (D-069), opening the gap
// a pane drag's Join asks for, while marked tabs dragged along their strip ride on the pointer; the underline
// sliding to the shown tab; and each tab's and +'s hover and press.
place_strips_animate :: proc(app: ^App, w: ^Window, frame: ui.Frame_Time) -> bool {
	place_strips_sync(w)
	animate := app.animations
	changed := false
	tree := window_tree(w)
	pressed := w.place_strips.held && !pane_drag_active(w)
	for stack in w.stacks {
		state := place_strip_state(w, stack.root)
		if state == nil {continue}
		gap := place_strip_gap(app, w, stack.root)
		lifted := place_strip_lifted(w, state)
		for i in 0 ..< len(state.keys) {
			slot := f32(i + (gap >= 0 && i >= gap ? 1 : 0))
			held := lifted && state.marked[i]
			changed = tab_strip_position_animate(&state.motion, i, slot, 0, held, animate, frame) || changed
		}
		shown := layout.stack_index(tree, layout.stack_shown_tab(tree, stack.root))
		if shown >= 0 {
			slot := f32(shown + (gap >= 0 && shown >= gap ? 1 : 0))
			tab_strip_underline_aim(&state.motion, slot, 0, animate)
		}
		changed = ui.motion_update(&state.motion.tab_underline, frame) || changed
		hovered: Maybe(layout.Content)
		on_new, on_zoom := false, false
		if over, found := w.place_strips.hover.?; found && over.root == stack.root {
			switch t in over.target {
			case Place_Strip_Tab: if place_key_index(state.keys[:], t.key) >= 0 {hovered = t.key}
			case Place_Strip_New: on_new = true
			case Place_Strip_Zoom: on_zoom = true
			}
		}
		changed = tab_strip_controls_update(&state.motion, hovered, pressed, animate, frame) || changed
		new_tab := &state.motion.new_tab_control
		changed = ui.control_update(new_tab, on_new, on_new && pressed, animate, frame) || changed
		changed = ui.control_update(&state.zoom_control, on_zoom, on_zoom && pressed, animate, frame) || changed
	}
	return changed
}

place_strips_animating :: proc(w: ^Window) -> bool {
	for &state in w.place_strips.states {
		if len(state.keys) == 0 {continue}
		if tab_strip_motion_animating(&state.motion) || ui.control_active(state.zoom_control) {return true}
	}
	return false
}

place_strip_cancel :: proc(w: ^Window) {
	strips := &w.place_strips
	if strips.hover != nil || strips.held {w.dirty = true}
	strips.hover, strips.held, strips.press = nil, false, nil
	for &state in strips.states {ui.armed_cancel(&state.motion.tab_close_armed)}
}

// Draws the plate and strip of each place with tabs among the tiled panes, or with `floating` in floating
// group `group`, before the panes, which sit on the plate; `skip`, a place raised above the other tiled
// panes while they move, waits for place_strip_draw_raised.
place_strips_draw :: proc(
	app: ^App,
	w: ^Window,
	floating: bool,
	group: u64,
	skip := layout.INVALID_NODE,
) -> render.Build_Status {
	place_strips_sync(w)
	tree := window_tree(w)
	for stack in w.stacks {
		if stack.floating != floating || (floating && stack.group != group) {continue}
		if skip != layout.INVALID_NODE && layout.place_holds(tree, skip, stack.root) {continue}
		if result := place_strip_draw(app, w, stack); result != .Ok {return result}
	}
	return .Ok
}

// Draws the plate and strip of the tiled place at `root` and any nested places inside it, which draw above
// the other tiled panes while they move (pane_motion_raised_place).
place_strip_draw_raised :: proc(app: ^App, w: ^Window, root: layout.Node_Id) -> render.Build_Status {
	tree := window_tree(w)
	for stack in w.stacks {
		if stack.floating || !layout.place_holds(tree, root, stack.root) {continue}
		if result := place_strip_draw(app, w, stack); result != .Ok {return result}
	}
	return .Ok
}

// Draws a place's plate and strip where its motion has them, as one region of the panes' motion: the plate
// at the region's rectangle, and the tabs as the title bar's strip draws them, laid out where the layout
// puts them and moved with the region's corner, clipped to it: marked tabs dragged along the strip in
// front, the underline and +.
@(private = "file")
place_strip_draw :: proc(app: ^App, w: ^Window, stack: layout.Stack_Rect) -> render.Build_Status {
	tree := window_tree(w)
	area := place_area(stack)
	region := pane_motion_region_begin(w, pane_motion_place_key(tree, stack.root), place_rect(area))
	defer pane_motion_region_end(w, &region)
	window := render.Rect{0, 0, f32(w.width), f32(w.height)}
	if render.push_layer(&w.list, window) != .None {return .Ok}
	bar := place_strip_bar(app, w, stack)
	state := place_strip_state(w, stack.root)
	shown := layout.stack_index(tree, layout.stack_shown_tab(tree, stack.root))
	// The plate's corner under a first tab resting in its slot is square, so the two join straight.
	left := shown >= 0 ? place_tab_x(state, bar, shown, w.scale) + 2 * w.scale : -1
	first := shown >= 0 && abs(left - stack.strip.x) < 0.5
	at := region.shown
	strip := stack.strip.height
	plate := render.Rect{at.x, at.y + strip, at.width, max(0, at.height - strip)}
	views.place_plate_draw(&w.list, app.theme, plate, first, w.scale, stack.depth)
	if app.theme.glass.on {
		window_island_draw(
			app, w, {at.x, at.y, at.width, strip}, app.theme.surface, window_island_radius(app, w),
		)
	}
	pane_motion_region_content(w, &region)
	if render.push_layer(&w.list, window) != .None {return .Ok}
	lifted := place_strip_lifted(w, state)
	for pass in 0 ..< (lifted ? 2 : 1) {
		for i in 0 ..< bar.count {
			if (lifted && state.marked[i]) != (pass == 1) {continue}
			tab := layout.stack_tab_at(tree, stack.root, i)
			tile, built := place_tab_tile(app, w, tree, tab, i == shown, place_marked_shown(w, state, i))
			if built != .Ok {return built}
			control: ui.Control_Motion
			if state != nil {control = tab_strip_control(&state.motion, state.keys[i])}
			x := place_tab_x(state, bar, i, w.scale)
			hover, press := control.hover.value, control.press.value
			text := &w.ui_text
			drawn := views.tab_draw(&w.list, text, app.theme, bar, x, tile, hover, press, w.scale,
				w.pointer)
			if drawn != .Ok {return drawn}
		}
	}
	if zoom := place_strip_zoom(app, w, stack); zoom.width > 0 {
		icon: ui.Icon = layout.pane_view_place_zoomed(tree, stack.root) ? .Collapse : .Expand
		control: ui.Control_Motion
		if state != nil {control = state.zoom_control}
		drawn := views.tab_button_draw(&w.list, app.theme, bar, zoom, icon, control.hover.value,
			control.press.value, w.scale, w.pointer)
		if drawn != .Ok {return drawn}
	}
	if shown < 0 || render.push_layer(&w.list, place_rect(stack.strip)) != .None {return .Ok}
	motion: Tab_Strip_Motion(layout.Content)
	underline_at: Maybe(f32)
	hover: f32
	if state != nil {
		motion = state.motion
		hover = tab_strip_control(&state.motion, state.keys[shown]).hover.value
		if lifted || tab_strip_moving(&state.motion) {underline_at = place_tab_x(state, bar, shown, w.scale)}
	} else {
		underline_at = place_tab_x(state, bar, shown, w.scale)
	}
	drawn := tab_strip_underline_draw(&w.list, app.theme, bar, &motion, underline_at, hover, w.scale)
	if drawn != .None {return .Ok}
	// As in the title bar, + gives way while a drop offers a tab.
	if place_strip_gap(app, w, stack.root) >= 0 {return .Ok}
	new_tab := motion.new_tab_control
	return views.tab_new_draw(&w.list, app.theme, bar, new_tab.hover.value, new_tab.press.value, w.scale,
		w.pointer)
}

// Whether tab `index` of `state` draws as marked. While the tab menu is open on an unmarked tab of the place,
// only that tab does, as in the title bar.
@(private = "file")
place_marked_shown :: proc(w: ^Window, state: ^Place_Strip_State, index: int) -> bool {
	if state == nil || index >= len(state.marked) {return false}
	place_id, place_key := tab_menu_place(w)
	if key, open := place_key.?; open && (place_id == 0 || place_id == state.place_id) {
		target := place_key_index(state.keys[:], key)
		if target >= 0 && !state.marked[target] {return index == target}
	}
	return state.marked[index]
}

// What tab `tab` of a place shows, as an app tab shows its own: the title and mark of the pane it focuses,
// stacked over another of its panes' marks for a tab of several, and the most urgent status of all its panes,
// so a pane needing attention in a hidden tab shows on its tab.
@(private = "file")
place_tab_tile :: proc(
	app: ^App,
	w: ^Window,
	tree: ^layout.Layout,
	tab: layout.Node_Id,
	selected, marked: bool,
) -> (
	views.Tab_Tile,
	render.Build_Status,
) {
	front := layout.tab_pane(tree, tab)
	content, _ := layout.pane_content(tree, front)
	shows_status := app.settings.status.enabled && .Pane_Headers in app.settings.status.surfaces
	t := views.Tab_Tile {
		title       = content_pane_title(app, workspace_session_for_content(app, content), content),
		status_slot = shows_status,
		selected    = selected,
		marked      = marked,
	}
	behind: layout.Content
	rear := place_tab_other_pane(tree, tab, front)
	if rear != layout.INVALID_NODE {behind, _ = layout.pane_content(tree, rear)}
	result: render.Build_Status
	t.badge, t.behind, result = tab_marks(app, w, content, behind, rear != layout.INVALID_NODE)
	if result != .Ok || !shows_status {return t, result}
	summary: Status_Summary
	place_tab_status(app, tree, tab, &summary)
	if summary.found {
		t.status = status_presentation(summary.top).mark
		t.status_phase = status_phase(app, w, t.status)
	}
	return t, .Ok
}

// The first pane under `id` other than `not`, or INVALID_NODE.
@(private = "file")
place_tab_other_pane :: proc(tree: ^layout.Layout, id, not: layout.Node_Id) -> layout.Node_Id {
	switch node in tree.nodes[id] {
	case layout.Vacant:
	case layout.Pane:
		if id != not {return id}
	case layout.Place:
		return place_tab_other_pane(tree, node.child, not)
	case layout.Split:
		if found := place_tab_other_pane(tree, node.first, not); found != layout.INVALID_NODE {return found}
		return place_tab_other_pane(tree, node.second, not)
	}
	return layout.INVALID_NODE
}

@(private = "file")
place_tab_status :: proc(app: ^App, tree: ^layout.Layout, id: layout.Node_Id, summary: ^Status_Summary) {
	switch node in tree.nodes[id] {
	case layout.Vacant:
	case layout.Pane:
		status_summary_add(app, summary, content_status(app, node.content,
			workspace_session_for_content(app, node.content)))
	case layout.Place:
		place_tab_status(app, tree, node.child, summary)
	case layout.Split:
		place_tab_status(app, tree, node.first, summary)
		place_tab_status(app, tree, node.second, summary)
	}
}

// What a point on `point`'s strip does: the tabs a drag holds first, as they draw in front, then the others
// from the last, each across its slot as it draws now, then +.
place_strip_hit :: proc(app: ^App, w: ^Window, point: Place_Strip_Point, x, y: f32) -> Place_Strip_Target {
	if !render.rect_contains(point.strip, x, y) {return nil}
	if render.rect_contains(point.zoom, x, y) {return Place_Strip_Zoom{}}
	bar := point.bar
	tree := window_tree(w)
	state := place_strip_state(w, point.root)
	lifted := place_strip_lifted(w, state)
	for pass in 0 ..< 2 {
		for i := bar.count - 1; i >= 0; i -= 1 {
			if (lifted && state.marked[i]) != (pass == 0) {continue}
			left := place_tab_x(state, bar, i, w.scale)
			if x < left || x >= left + bar.tab_width {continue}
			tab := layout.stack_tab_at(tree, point.root, i)
			key := state != nil ? state.keys[i] : place_tab_key(tree, tab)
			close := views.tab_close_rect(bar, left, w.scale)
			return Place_Strip_Tab{key, close.width > 0 && render.rect_contains(close, x, y)}
		}
	}
	if place_strip_gap(app, w, point.root) < 0 && render.rect_contains(views.tab_new_rect(bar), x, y) {
		return Place_Strip_New{}
	}
	return nil
}

// Follows the strip control under the pointer; true where the pointer takes the hand, as on the title bar's
// strip: over every tab but the shown one, their close buttons and +.
place_strip_pointer :: proc(app: ^App, w: ^Window, x, y: f32, enabled: bool) -> bool {
	hover: Maybe(Place_Strip_Hover)
	if point, on_strip := place_strip_at(app, w, x, y); on_strip && enabled {
		if target := place_strip_hit(app, w, point, x, y); target != nil {
			hover = Place_Strip_Hover{point.root, target}
		}
	}
	if hover != w.place_strips.hover {
		w.place_strips.hover = hover
		w.dirty = true
	}
	over, found := hover.?
	if !found {return false}
	switch t in over.target {
	case Place_Strip_Tab:
		tree := window_tree(w)
		shown := place_tab_key(tree, layout.stack_shown_tab(tree, over.root)) == t.key
		return tab_strip_pointer(true, shown, t.close) == .Hand
	case Place_Strip_New, Place_Strip_Zoom:
		return true
	}
	return false
}

// A press on a strip, which the strip swallows as a header does: a tab, its close button or + take it as the
// title bar's strip takes it (tab_strip_input.odin); the empty part drags the whole place. False off every
// strip.
place_strip_press :: proc(app: ^App, w: ^Window, e: input.Mouse_Button_Event) -> bool {
	x, y := f32(e.x), f32(e.y)
	point, on_strip := place_strip_at(app, w, x, y)
	if !on_strip {return false}
	if selection_active(w) {return true}
	gesture_swallow(w, e.button, .Pane_Header)
	target := place_strip_hit(app, w, point, x, y)
	if _, zoom := target.(Place_Strip_Zoom); zoom && e.button == .Left {
		w.place_strips.held = true
		_ = pane_view_toggle_place(app, w, point.root)
		return true
	}
	hit := place_strip_tab_hit(w, point.root, target)
	if hit.index >= 0 || hit.new {
		if e.button == .Left {w.place_strips.held = true}
		anchor := [2]f32{x, point.strip.y + point.strip.height}
		_ = tab_strip_press(app, Place_Tab_Strip{w, point.root}, hit, e, anchor)
		return true
	}
	tree := window_tree(w)
	place_id := layout.place_id(tree, point.root)
	if e.button == .Right {
		place_strip_menu_open(app, w, place_id, x, y)
		return true
	}
	if e.button != .Left {return true}
	pane := layout.tab_pane(tree, point.root)
	pane_focus(app, w, pane)
	pane_drag_press(app, w, pane, x, y, span = .Place, place_id = place_id)
	return true
}

// `target` on the strip of the place at `root` as the shared strip input takes it.
@(private = "file")
place_strip_tab_hit :: proc(
	w: ^Window,
	root: layout.Node_Id,
	target: Place_Strip_Target,
) -> Tab_Strip_Hit {
	switch t in target {
	case Place_Strip_Tab:
		return {index = place_strip_index(w, root, t.key), close = t.close}
	case Place_Strip_New:
		return {index = -1, new = true}
	case Place_Strip_Zoom:
	}
	return {index = -1}
}

// Where the tab with key `key` stands among the tabs of the place at `root`.
@(private = "file")
place_strip_index :: proc(w: ^Window, root: layout.Node_Id, key: layout.Content) -> int {
	if state := place_strip_state(w, root); state != nil {return place_key_index(state.keys[:], key)}
	tree := window_tree(w)
	tab := place_tab_in(tree, layout.place_id(tree, root), key)
	return tab == layout.INVALID_NODE ? -1 : layout.stack_index_in(tree, root, tab)
}

// Shows tab `index` of the place at `root`, keeping its marks.
place_strip_show :: proc(app: ^App, w: ^Window, root: layout.Node_Id, index: int) {
	tree := window_tree(w)
	tab := layout.stack_tab_at(tree, root, index)
	if tab == layout.INVALID_NODE {return}
	if state := place_strip_state(w, root); state != nil && index < len(state.keys) {
		state.shown = state.keys[index]
	}
	_ = place_tab_show(app, w, tab)
	w.dirty = true
}

// Arms a drag of tab `index` of the place at `root`, held where the pointer pressed it, carrying every other
// marked tab with it; its release without a drag ends the click (tab_strip_click_end).
place_strip_drag_begin :: proc(
	app: ^App,
	w: ^Window,
	root: layout.Node_Id,
	index: int,
	x, y: f32,
	modified: bool,
) {
	tree := window_tree(w)
	tab := layout.stack_tab_at(tree, root, index)
	if tab == layout.INVALID_NODE {return}
	place_id := layout.place_id(tree, root)
	key := place_tab_key(tree, tab)
	point, found := place_strip_point_for(app, w, root)
	if !found {return}
	state := place_strip_state(w, point.root)
	count := 0
	if state != nil {for mark in state.marked {if mark {count += 1}}}
	w.place_strips.press = Place_Strip_Press{place_id, key, modified}
	offset := x - place_tab_x(state, point.bar, index, w.scale)
	pane_drag_press(app, w, layout.tab_pane(tree, tab), x, y, offset, .Tab, count > 1, place_id)
}

// Finishes a strip press when it is released, as the title bar's strip finishes one: a close button pressed
// and released over closes its tab, or every marked tab with it, and a tab clicked without a drag ends the
// click. A drag that started finished elsewhere, `dragged`.
place_strip_release :: proc(app: ^App, w: ^Window, e: input.Mouse_Button_Event, dragged := false) {
	if e.button != .Left {return}
	strips := &w.place_strips
	press, pressed := strips.press.?
	strips.held, strips.press = false, nil
	released: Maybe(layout.Content)
	released_root := layout.INVALID_NODE
	if point, on_strip := place_strip_at(app, w, f32(e.x), f32(e.y)); on_strip {
		hit := place_strip_hit(app, w, point, f32(e.x), f32(e.y))
		if t, on_tab := hit.(Place_Strip_Tab); on_tab && t.close {released, released_root = t.key, point.root}
	}
	for &state in strips.states {
		if !ui.armed_down(state.motion.tab_close_armed) {continue}
		index := -1
		if key, over := released.?; over && released_root == state.root {
			index = place_key_index(state.keys[:], key)
		}
		_ = tab_strip_close_release(app, Place_Tab_Strip{w, state.root}, index)
		return
	}
	if !pressed || dragged {return}
	if state := place_strip_state_of(w, press.place_id, press.key); state != nil {
		tab_strip_click_end(Place_Tab_Strip{w, state.root}, press.modified)
	}
}

// The tabs closing the tab with key `key` in place `place_id` closes: every marked tab of its place when it
// is marked, else it alone; in temporary memory.
place_tab_scope :: proc(w: ^Window, place_id: u64, key: layout.Content) -> []layout.Node_Id {
	tree := window_tree(w)
	tabs := make([dynamic]layout.Node_Id, 0, 8, context.temp_allocator)
	state := place_strip_state_of(w, place_id, key)
	index := state != nil ? place_key_index(state.keys[:], key) : -1
	if index >= 0 && state.marked[index] {
		for marked, i in state.marked {
			if marked {append(&tabs, place_tab_in(tree, place_id, state.keys[i]))}
		}
	} else {
		append(&tabs, place_tab_in(tree, place_id, key))
	}
	return tabs[:]
}

// Closes the tab with key `key` of place `place_id`, or every marked tab with it, asking once for them all.
place_tab_close_request :: proc(app: ^App, w: ^Window, place_id: u64, key: layout.Content) {
	place_tabs_close(app, w, place_tab_scope(w, place_id, key))
}

// The tabs of place `place_id` (or the place holding `key` when `place_id` is 0) in order, in temp memory.
place_tabs_around :: proc(w: ^Window, place_id: u64, key: layout.Content) -> []layout.Node_Id {
	tree := window_tree(w)
	root := place_id != 0 ? layout.find_place(tree, place_id) : layout.INVALID_NODE
	if root == layout.INVALID_NODE {
		tab := place_tab_of(tree, key)
		if tab == layout.INVALID_NODE {return nil}
		root = layout.stack_root(tree, tab)
	}
	tabs := make([]layout.Node_Id, layout.stack_count(tree, root), context.temp_allocator)
	_ = layout.stack_tabs(tree, root, tabs)
	return tabs
}

// A strip's tooltips are the title bar's (tab_strip_tooltip). False off every strip.
place_strip_tooltip :: proc(app: ^App, w: ^Window, x, y: f32) -> (string, bool) {
	point, on_strip := place_strip_at(app, w, x, y)
	if !on_strip {return "", false}
	hit := place_strip_hit(app, w, point, x, y)
	if _, zoom := hit.(Place_Strip_Zoom); zoom {
		return layout.pane_view_place_zoomed(window_tree(w), point.root) ? "Unzoom" : "Zoom tab area", true
	}
	return tab_strip_tooltip(place_strip_tab_hit(w, point.root, hit)), true
}

// Moves the marked tabs of the place the pane drag `carry` holds a tab of along its strip in w, as the title
// bar's strip does: the block starts where the pointer at `x` holds it, kept within the strip, and passes a
// tab once its start passes that tab's middle, when the tabs move in the layout at once and the others ease
// to their new slots. The first move records the order, which leaving the strip or a cancel puts back.
// Returns how many other tabs come before the block.
place_strip_drag_along :: proc(app: ^App, w: ^Window, carry: ^Pane_Carry, x: f32) -> int {
	tree := window_tree(w)
	root := carry.place_id != 0 ? layout.find_place(tree, carry.place_id) : layout.stack_root(tree, carry.node)
	if root == layout.INVALID_NODE {return 0}
	place_id := layout.place_id(tree, root)
	tab := layout.stack_tab_in(tree, root, carry.node)
	if tab == layout.INVALID_NODE {tab = layout.stack_tab(tree, carry.node)}
	grabbed := place_tab_key(tree, tab)
	state := place_strip_state_of(w, place_id, grabbed)
	point, found := place_strip_point_for(app, w, root)
	if state == nil || !found {return 0}
	reorder := &w.place_strips.reorder
	if !reorder.active {
		clear(&reorder.order)
		append(&reorder.order, ..state.keys[:])
		reorder.place_id, reorder.grabbed, reorder.active = place_id, grabbed, true
	}
	bar := point.bar
	count, rank := 0, 0
	held := place_key_index(state.keys[:], grabbed)
	for marked, i in state.marked {
		if !marked {continue}
		count += 1
		if i < held {rank += 1}
	}
	others := len(state.keys) - count
	if others <= 0 || bar.tab_width <= 0 || count == 0 {return 0}
	start := clamp(x - bar.x - carry.offset - f32(rank) * bar.tab_width, 0, f32(others) * bar.tab_width)
	slot := clamp(int(math.floor(start / bar.tab_width + 0.5)), 0, others)
	order := make([]int, len(state.keys), context.temp_allocator)
	if ui.tab_marked_order(state.marked[:], slot, order) {
		keys := make([]layout.Content, len(order), context.temp_allocator)
		moved := false
		for original, to in order {
			keys[to] = state.keys[original]
			moved ||= original != to
		}
		if moved && place_tabs_arrange(app, w, place_id, keys) {state = place_strip_state_of(w, place_id, grabbed)}
	}
	if state == nil {return slot}
	first, ahead := start / bar.tab_width, 0
	for marked, i in state.marked {
		if !marked {continue}
		tab_strip_follow(&state.motion, i, first + f32(ahead))
		ahead += 1
	}
	w.dirty = true
	return slot
}

// The strip of the place at `root` in w.
@(private = "file")
place_strip_point_for :: proc(app: ^App, w: ^Window, root: layout.Node_Id) -> (Place_Strip_Point, bool) {
	for stack in w.stacks {
		if stack.root == root {
			return {root, place_strip_bar(app, w, stack), place_rect(stack.strip), place_strip_zoom(app, w, stack)},
				true
		}
	}
	return {}, false
}

// The whole rect of the place at `root` in w, its strip and plate together.
place_rect_of :: proc(w: ^Window, root: layout.Node_Id) -> (layout.Rect, bool) {
	for stack in w.stacks {
		if stack.root != root {continue}
		s, p := stack.strip, stack.plate
		return {s.x, s.y, s.width, p.y + p.height - s.y}, true
	}
	return {}, false
}

// Follows a pane drag `carry` over w at x, y across places' strips. Resting on a tab of a place's strip for
// DRAG_HOVER_DELAY, as on an app tab, shows that tab, so a drop can land beside a pane it holds. In its own
// place, `own`, a drag rests only on the tab it carries from, as showing another would hide what it carries.
place_drag_hover :: proc(app: ^App, w: ^Window, carry: ^Pane_Carry, x, y: f32, own: bool, now: time.Tick) {
	tree := window_tree(w)
	if tree == nil {return}
	over_place: u64
	over: Maybe(layout.Content)
	if point, on_strip := place_strip_at(app, w, x, y); on_strip {
		if t, on_tab := place_strip_hit(app, w, point, x, y).(Place_Strip_Tab); on_tab {
			carried := own ? pane_span_root(tree, carry.node, carry.span, carry.place_id) : layout.INVALID_NODE
			inside_carried := carried != layout.INVALID_NODE && layout.place_holds(tree, carried, point.root)
			pid := layout.place_id(tree, point.root)
			mine := carried != layout.INVALID_NODE && layout.parent_place(tree, carried) == point.root
			if !inside_carried && (!mine || place_tab_in(tree, pid, t.key) == carried) {
				over_place, over = pid, t.key
			}
		}
	}
	key, resting := over.?
	if !resting {
		carry.place_hover = nil
		return
	}
	hover, armed := carry.place_hover.?
	if !armed || hover.place_id != over_place || hover.key != key {
		carry.place_hover = Place_Hover{over_place, key, time.tick_add(now, DRAG_HOVER_DELAY)}
	} else if time.tick_diff(now, hover.at) <= 0 {
		carry.place_hover = nil
		_ = place_tab_show(app, w, place_tab_in(tree, hover.place_id, hover.key))
	}
}

// A drag that moved tabs along their strip left it or ended without a drop there: the tabs go back to their
// order, easing back to their slots.
place_strip_drag_back :: proc(app: ^App, w: ^Window) {
	reorder := &w.place_strips.reorder
	if !reorder.active {return}
	reorder.active = false
	_ = place_tabs_arrange(app, w, reorder.place_id, reorder.order[:])
}

// A drag along a strip was dropped there: the tabs stay where it moved them and ease into their slots.
place_strip_drag_done :: proc(w: ^Window) {
	w.place_strips.reorder.active = false
}

// The other marked tabs of place `place_id` in w holding the pane `carried` shows, which a pane drag of its
// tab carries along, by key in their order, and how many of them come before its tab; in temporary memory.
place_strip_block :: proc(
	w: ^Window,
	carried: layout.Content,
	place_id: u64 = 0,
) -> (
	others: []layout.Content,
	before: int,
) {
	tree := window_tree(w)
	node := layout.find_content(tree, carried)
	if node == layout.INVALID_NODE {return}
	root := place_id != 0 ? layout.find_place(tree, place_id) : layout.stack_root(tree, node)
	tab := layout.stack_tab(tree, node)
	if root != layout.INVALID_NODE && layout.is_place(tree, root) {tab = layout.stack_tab_in(tree, root, node)}
	grabbed := place_tab_key(tree, tab)
	state := place_strip_state_of(w, place_id, grabbed)
	held := state != nil ? place_key_index(state.keys[:], grabbed) : -1
	if held < 0 || !state.marked[held] {return}
	block := make([dynamic]layout.Content, 0, len(state.keys), context.temp_allocator)
	for marked, i in state.marked {
		if !marked || i == held {continue}
		append(&block, state.keys[i])
		if i < held {before += 1}
	}
	return block[:], before
}

// After a pane drag from `source_window`'s tab `source` dropped a marked tab of a place, its pane `carried`
// with it, somewhere in w, the other marked tabs, `block`, follow it into the place it stands in now: the
// `before` of them that came before it go before it and the rest after it, in their order, each as the drop
// of a tab on that place's strip would move it. Several tabs dropped beside a pane so become a place of their
// own there. The place shows the tab the drag held.
place_strip_carry_block :: proc(
	app: ^App,
	source_window: ^Window,
	source: ^Tab,
	w: ^Window,
	carried: layout.Content,
	block: []layout.Content,
	before: int,
	source_place_id: u64 = 0,
	dest_place_id: u64 = 0,
) {
	if len(block) == 0 {return}
	for key, k in block {
		home, node := place_pane_home(w, carried)
		moving := layout.find_content(&source.tree, key)
		if home == nil || moving == layout.INVALID_NODE {continue}
		target := node
		if dest_place_id != 0 {
			if dest := layout.find_place(&home.tree, dest_place_id); dest != layout.INVALID_NODE {
				target = dest
			}
		}
		is_p := layout.is_place(&home.tree, target)
		tab := is_p ? layout.stack_tab_in(&home.tree, target, node) : layout.stack_tab(&home.tree, node)
		base := is_p ? layout.stack_index_in(&home.tree, target, tab) : layout.stack_index(&home.tree, node)
		if base < 0 {base = 0}
		index := base + (k < before ? 0 : 1 + k - before)
		drop := Pane_Drop{window = w.id, tab = home, place = .Join, target = target, fit = .Fits, index = index}
		if !pane_drop_commit(app, source_window, {source, moving}, w, drop, .Tab, source_place_id) {
			notify(app, .Error, "Could not move every marked tab.")
			break
		}
	}
	if home, node := place_pane_home(w, carried); home != nil {
		_ = layout.stack_show(&home.tree, node)
		window_relayout(app, w)
	}
}

// The tab of w's workspace holding the pane showing `content`, and that pane, or nil.
@(private = "file")
place_pane_home :: proc(w: ^Window, content: layout.Content) -> (^Tab, layout.Node_Id) {
	for tab in w.workspace.tabs {
		if node := layout.find_content(&tab.tree, content); node != layout.INVALID_NODE {return tab, node}
	}
	return nil, layout.INVALID_NODE
}

when AIO_CONTROL {
	// The places w shows with tabs, from 1 in layout order, in the terms journeys drive them by: each place's
	// rect (strip and plate together), strip, plate, tab count, shown index (from 0), marked tab count and
	// + rect; each tab's rect as it draws, its close button, the pane it focuses and whether it is marked,
	// from 1; the hovered tab as place:tab, empty for none; and a pane drag's join as place:index.
	place_strips_state_report :: proc(r: ^State_Report, app: ^App, w: ^Window) {
		place_strips_sync(w)
		tree := window_tree(w)
		hovered, dropped := "", ""
		for stack, k in w.stacks {
			n := k + 1
			bar := place_strip_bar(app, w, stack)
			state := place_strip_state(w, stack.root)
			strip, plate := place_rect(stack.strip), place_rect(stack.plate)
			whole := render.Rect{strip.x, strip.y, strip.width, plate.y + plate.height - strip.y}
			state_rect(r, state_key("place.%d.rect", n), whole)
			// Where the place's strip and plate draw now, which differs from its rect while its motion runs.
			drawn := ui.layout_motion_rect(&w.pane_motion.moving, pane_motion_place_key(tree, stack.root), whole)
			state_rect(r, state_key("place.%d.drawn", n), drawn)
			state_rect(r, state_key("place.%d.strip", n), strip)
			state_rect(r, state_key("place.%d.plate", n), plate)
			state_value(r, state_key("place.%d.id", n), stack.id)
			state_value(r, state_key("place.%d.depth", n), stack.depth)
			state_value(r, state_key("place.%d.tabs", n), bar.count)
			state_value(r, state_key("place.%d.shown", n),
				layout.stack_index(tree, layout.stack_shown_tab(tree, stack.root)))
			state_rect(r, state_key("place.%d.add", n), views.tab_new_rect(bar))
			state_rect(r, state_key("place.%d.zoom", n), place_strip_zoom(app, w, stack))
			marks := 0
			for i in 0 ..< bar.count {
				j := i + 1
				x := place_tab_x(state, bar, i, w.scale)
				state_rect(r, state_key("place.%d.tab.%d.rect", n, j), {x, bar.y, bar.tab_width, bar.height})
				state_rect(r, state_key("place.%d.tab.%d.close", n, j), views.tab_close_rect(bar, x, w.scale))
				tab := layout.stack_tab_at(tree, stack.root, i)
				state_value(r, state_key("place.%d.tab.%d.pane", n, j), layout.tab_pane(tree, tab))
				marked := state != nil && i < len(state.marked) && state.marked[i]
				state_value(r, state_key("place.%d.tab.%d.marked", n, j), marked)
				if marked {marks += 1}
				if over, found := w.place_strips.hover.?; found && over.root == stack.root && state != nil {
					if t, on_tab := over.target.(Place_Strip_Tab); on_tab && t.key == state.keys[i] {
						hovered = state_key("%d:%d", n, j)
					}
				}
			}
			state_value(r, state_key("place.%d.marked", n), marks)
			if gap := place_strip_gap(app, w, stack.root); gap >= 0 {dropped = state_key("%d:%d", n, gap)}
		}
		state_value(r, "places.count", len(w.stacks))
		state_text(r, "places.hover", hovered)
		state_text(r, "places.drop", dropped)
	}
}
