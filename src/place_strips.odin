package main

import "cosmos:input"
import "aio:layout"
import "cosmos:render"
import "aio:views"
import "core:unicode/utf8"
import "cosmos:ui"

// The tab strips of the places a window shows with tabs (D-112): w.stacks says where each strip and plate
// lies, views/place_strip.odin lays them out and draws them, and this file keeps their motion, takes their
// pointer and opens their drops. A strip shares the pane headers' pointer surface (pane_headers.odin), as
// it rearranges panes the same way.

// The most places with tabs whose strips keep their motion; more strips draw at rest.
@(private = "file")
PLACE_STRIP_STATES :: 4

// A strip's motion: its underline, which slides to the shown tab, each visible tab's hover, close hover and
// gap offset by slot, + and the overflow button, and the ghost of a tab a drop would add.
//
// A state belongs to a place by the panes its tabs focused at the last sync, `members`, not by node id: a
// stack's root can be a different node after a reorder, a join or a closed tab, while the panes that stay
// keep their content. Each sync gives every place the state that shares the most of its panes, so a place
// keeps its motion while its tabs change, and a state no place claims frees.
Place_Strip_State :: struct {
	members:            [views.PLACE_STRIP_SLOTS]layout.Content,
	member_count:       int,
	// The place it belonged to at the last sync, or INVALID_NODE for a free state.
	root:               layout.Node_Id,
	underline:          ui.Motion,
	controls:           [views.PLACE_STRIP_SLOTS]ui.Control_Motion,
	closes, offsets:    [views.PLACE_STRIP_SLOTS]ui.Motion,
	add, overflow:      ui.Control_Motion,
	add_offset, ghost:  ui.Motion,
	ghost_shown:        bool,
}

// A strip control of the place at `root`.
Place_Strip_Control :: struct {
	root:   layout.Node_Id,
	target: views.Place_Strip_Target,
}

// The window's strips: each place's motion, the control under the pointer and the one a press armed, and
// the hovered tab's full title, which its tooltip keeps.
Place_Strips :: struct {
	states: [PLACE_STRIP_STATES]Place_Strip_State,
	hover:  Maybe(Place_Strip_Control),
	armed:  ui.Armed(Place_Strip_Control),
	tip:    [256]u8,
}

// A place's strip as laid out now.
Place_Strip_Point :: struct {
	root:  layout.Node_Id,
	strip: views.Place_Strip,
}

@(private = "file")
place_rect :: proc(r: layout.Rect) -> render.Rect {
	return {r.x, r.y, r.width, r.height}
}

// The layout of `stack`'s strip, with its place's tabs and the one it shows.
@(private = "file")
place_strip_of :: proc(w: ^Window, stack: layout.Stack_Rect) -> views.Place_Strip {
	tree := window_tree(w)
	total := layout.stack_count(tree, stack.root)
	shown := layout.stack_index(tree, layout.stack_shown_tab(tree, stack.root))
	return views.place_strip_layout(place_rect(stack.strip), total, shown, w.scale)
}

// The strip under x, y, unless a pane of another float covers it there.
place_strip_at :: proc(w: ^Window, x, y: f32) -> (Place_Strip_Point, bool) {
	#reverse for stack in w.stacks {
		strip := place_rect(stack.strip)
		if !render.rect_contains(strip, x, y) {continue}
		if pane, covered := layout.hit_test(w.panes[:], x, y);
		   covered && (!stack.floating || pane.group != stack.group) {return {}, false}
		return {stack.root, place_strip_of(w, stack)}, true
	}
	return {}, false
}

place_strip_claims :: proc(w: ^Window, x, y: f32) -> bool {
	_, on_strip := place_strip_at(w, x, y)
	return on_strip
}

// Gives each place with tabs its strip state, matched by the panes its tabs focus (see Place_Strip_State),
// and records those panes for the next sync. A new state lands at rest, so a strip that appears does not
// slide.
@(private = "file")
place_strips_sync :: proc(w: ^Window) {
	tree := window_tree(w)
	states := &w.place_strips.states
	claimed: [PLACE_STRIP_STATES]bool
	for stack in w.stacks {
		best, score := -1, 0
		for &state, i in states {
			if claimed[i] {continue}
			shared := 0
			for content in state.members[:state.member_count] {
				node := layout.find_content(tree, content)
				if node != layout.INVALID_NODE && layout.stack_root(tree, node) == stack.root {shared += 1}
			}
			if shared > score {best, score = i, shared}
		}
		if best < 0 {
			for state, i in states {
				if !claimed[i] && state.member_count == 0 {best = i; break}
			}
			if best < 0 {continue}
			states[best] = {}
			shown := f32(layout.stack_index(tree, layout.stack_shown_tab(tree, stack.root)))
			states[best].underline = {value = shown, target = shown}
		}
		claimed[best] = true
		state := &states[best]
		state.root = stack.root
		tabs: [views.PLACE_STRIP_SLOTS]layout.Node_Id
		state.member_count = min(layout.stack_tabs(tree, stack.root, tabs[:]), len(tabs))
		for tab, i in tabs[:state.member_count] {
			state.members[i], _ = layout.pane_content(tree, layout.tab_pane(tree, tab))
		}
	}
	for &state, i in states {if !claimed[i] {state = {root = layout.INVALID_NODE}}}
}

@(private = "file")
place_strip_state :: proc(w: ^Window, root: layout.Node_Id) -> ^Place_Strip_State {
	for &state in w.place_strips.states {
		if state.member_count > 0 && state.root == root {return &state}
	}
	return nil
}

// A pane drag's drop on the strip of the place at `root` in w: the index in tab order its gap opens at,
// or -1 for none; the tab moved along the strip, or -1, and where it is drawn; the pane carried and the
// outline's fade.
@(private = "file")
Place_Strip_Drop :: struct {
	gap, lifted: int,
	lifted_x:    f32,
	carried:     layout.Content,
	reveal:      f32,
}

@(private = "file")
place_strip_drop :: proc(app: ^App, w: ^Window, root: layout.Node_Id) -> Place_Strip_Drop {
	tree := window_tree(w)
	for source in app.windows {
		a, carry := pane_drag_state(source)
		if a == nil {continue}
		drop, placed := carry.destination.(Pane_Drop)
		if !placed || drop.window != w.id || drop.fit != .Fits || (drop.place != .Join && drop.place != .Reorder) {
			continue
		}
		if int(drop.target) >= len(tree.nodes) || layout.stack_root(tree, drop.target) != root {continue}
		carried, _ := layout.pane_content(&carry.source.tree, carry.node)
		result := Place_Strip_Drop{drop.index, -1, 0, carried, carry.reveal.value}
		if drop.place == .Reorder {
			result.lifted = layout.stack_index(tree, carry.node)
			result.lifted_x = a.pointer.x - carry.offset
		}
		return result
	}
	return {gap = -1, lifted = -1}
}

// How many slots tab `index` sits from its own while `drop` opens a gap: one on for a tab at or past the gap
// a joining tab opens; along its own strip, the tabs past the moved one close up behind it and those at or
// past the gap make room.
@(private = "file")
place_strip_offset :: proc(index: int, drop: Place_Strip_Drop) -> f32 {
	if drop.gap < 0 {return 0}
	if drop.lifted < 0 {return index >= drop.gap ? 1 : 0}
	if index == drop.lifted {return 0}
	among := index > drop.lifted ? index - 1 : index
	return f32(among - index) + (among >= drop.gap ? 1 : 0)
}

// Advances every strip: hovers, the underline's slide to the shown tab (140 ms, decelerating, as app tabs'
// does) and the gap a drop opens, which the tabs ease aside for (D-069). A ghost tab appears in its gap and
// then follows it.
place_strips_animate :: proc(app: ^App, w: ^Window, frame: ui.Frame_Time) -> bool {
	place_strips_sync(w)
	enabled := app.animations
	changed := false
	tree := window_tree(w)
	for stack in w.stacks {
		state := place_strip_state(w, stack.root)
		if state == nil {continue}
		s := place_strip_of(w, stack)
		drop := place_strip_drop(app, w, stack.root)
		hover: views.Place_Strip_Target
		if over, hovered := w.place_strips.hover.?; hovered && over.root == stack.root {hover = over.target}
		for i in 0 ..< s.count {
			index := s.first + i
			close := hover == views.Place_Tab_Close{index}
			hovered := close || hover == views.Place_Tab{index}
			changed = ui.control_update(&state.controls[i], hovered, false, enabled, frame) || changed
			ui.motion_target(&state.closes[i], close ? 1 : 0, ui.CONTROL_MOTION_DURATION, .Linear, enabled)
			changed = ui.motion_update(&state.closes[i], frame) || changed
			ui.motion_target(&state.offsets[i], place_strip_offset(index, drop), ui.REORDER_DURATION,
				.Decelerate, enabled)
			changed = ui.motion_update(&state.offsets[i], frame) || changed
		}
		add := Place_Strip_Control{stack.root, views.Place_Tab_Add{}}
		armed := ui.armed_is(w.place_strips.armed, add)
		changed = ui.control_update(&state.add, hover == views.Place_Tab_Add{}, armed, enabled, frame) || changed
		changed = ui.control_update(&state.overflow, hover == views.Place_Tab_Overflow{}, false, enabled, frame) ||
			changed
		joining := drop.gap >= 0 && drop.lifted < 0
		ui.motion_target(&state.add_offset, joining ? 1 : 0, ui.REORDER_DURATION, .Decelerate, enabled)
		changed = ui.motion_update(&state.add_offset, frame) || changed
		if joining {
			ui.motion_target(&state.ghost, f32(drop.gap - s.first), ui.REORDER_DURATION, .Decelerate,
				enabled && state.ghost_shown)
			changed = ui.motion_update(&state.ghost, frame) || changed
		}
		state.ghost_shown = joining
		shown := f32(layout.stack_index(tree, layout.stack_shown_tab(tree, stack.root)))
		ui.motion_target(&state.underline, shown, ui.REORDER_DURATION, .Decelerate, enabled)
		changed = ui.motion_update(&state.underline, frame) || changed
	}
	return changed
}

place_strips_animating :: proc(w: ^Window) -> bool {
	for state in w.place_strips.states {
		if state.member_count == 0 {continue}
		if ui.motion_active(state.underline) || ui.motion_active(state.add_offset) ||
		   ui.motion_active(state.ghost) || ui.control_active(state.add) || ui.control_active(state.overflow) {
			return true
		}
		for i in 0 ..< views.PLACE_STRIP_SLOTS {
			if ui.control_active(state.controls[i]) || ui.motion_active(state.closes[i]) ||
			   ui.motion_active(state.offsets[i]) {return true}
		}
	}
	return false
}

// A relayout moves every strip, so each drops its hover and press and its controls restart at rest.
place_strips_relayout_reset :: proc(w: ^Window) {
	place_strip_cancel(w)
	for &state in w.place_strips.states {
		state.controls, state.closes = {}, {}
		state.add, state.overflow = {}, {}
	}
}

place_strip_cancel :: proc(w: ^Window) {
	if w.place_strips.hover != nil {w.dirty = true}
	w.place_strips.hover = nil
	ui.armed_cancel(&w.place_strips.armed)
}

// Starts the tab showing `content` in w on its way from `x`, where a drag let it go, to its slot.
place_strip_settle :: proc(app: ^App, w: ^Window, content: layout.Content, x: f32) {
	tree := window_tree(w)
	node := layout.find_content(tree, content)
	if node == layout.INVALID_NODE {return}
	place_strips_sync(w)
	root := layout.stack_root(tree, node)
	state := place_strip_state(w, root)
	if state == nil {return}
	for stack in w.stacks {
		if stack.root != root {continue}
		s := place_strip_of(w, stack)
		slot := layout.stack_index(tree, node) - s.first
		if slot < 0 || slot >= s.count || s.pitch <= 0 {return}
		offset := &state.offsets[slot]
		offset.value = (x - s.slots[slot].x) / s.pitch
		offset.target = offset.value
		ui.motion_target(offset, 0, ui.REORDER_DURATION, .Decelerate, app.animations)
		w.dirty = true
		return
	}
}

// Draws the plate and strip of each place with tabs among the tiled panes, or with `floating` in floating
// group `group`, before the panes, which sit on the plate.
place_strips_draw :: proc(app: ^App, w: ^Window, floating: bool, group: u64) -> render.Build_Status {
	place_strips_sync(w)
	tree := window_tree(w)
	for stack in w.stacks {
		if stack.floating != floating || (floating && stack.group != group) {continue}
		if render.push_layer(&w.list, {0, 0, f32(w.width), f32(w.height)}) != .None {return .Ok}
		s := place_strip_of(w, stack)
		d := views.Place_Strip_Draw {
			layout = s,
			shown  = layout.stack_index(tree, layout.stack_shown_tab(tree, stack.root)),
			ghost  = -1,
		}
		d.underline = f32(d.shown - s.first)
		views.place_plate_draw(&w.list, app.theme, place_rect(stack.plate), d.shown == 0, w.scale)
		drop := place_strip_drop(app, w, stack.root)
		d.lifted, d.lifted_x = drop.lifted, drop.lifted_x
		state := place_strip_state(w, stack.root)
		for i in 0 ..< s.count {
			tab := layout.stack_tab_at(tree, stack.root, s.first + i)
			face := &d.faces[i]
			if result := place_tab_face(app, w, tree, tab, face); result != .Ok {return result}
			if state == nil {continue}
			face.hover, face.close = state.controls[i].hover.value, state.closes[i].value
			face.offset = state.offsets[i].value
		}
		if state != nil {
			d.underline = state.underline.value - f32(s.first)
			d.add, d.overflow, d.add_offset = state.add, state.overflow, state.add_offset.value
			if drop.gap >= 0 && drop.lifted < 0 {
				if result := place_tab_face_of(app, w, drop.carried, &d.ghost_face); result != .Ok {return result}
				d.ghost, d.ghost_opacity = state.ghost.value, drop.reveal
			}
		}
		if result := views.place_strip_draw(&w.list, &w.ui_text, app.theme, &d, w.scale, w.pointer);
		   result != .Ok {return result}
	}
	return .Ok
}

// A tab's face: the title and program icon of the pane it focuses, with the icon of another of its panes
// behind for a tab of several, and the most urgent status of all its panes, so a pane needing attention in a
// hidden tab shows on its tab.
@(private = "file")
place_tab_face :: proc(
	app: ^App,
	w: ^Window,
	tree: ^layout.Layout,
	tab: layout.Node_Id,
	face: ^views.Place_Tab_Face,
) -> render.Build_Status {
	front := layout.tab_pane(tree, tab)
	content, _ := layout.pane_content(tree, front)
	if result := place_tab_face_of(app, w, content, face); result != .Ok {return result}
	if rear := place_tab_other_pane(tree, tab, front); rear != layout.INVALID_NODE {
		face.stacked = true
		other, _ := layout.pane_content(tree, rear)
		badge, result := content_badge(app, workspace_session_for_content(app, other), other,
			ui.ICON_BUTTON * w.scale)
		if result != .Ok {return result}
		face.rear = {badge.glyph, badge.atlas, badge.icon}
	}
	if .Pane_Headers not_in app.settings.status.surfaces {return .Ok}
	summary: Status_Summary
	place_tab_status(app, tree, tab, &summary)
	if !summary.found {return .Ok}
	face.status = status_presentation(summary.top).mark
	face.status_phase = status_phase(app, w, face.status)
	return .Ok
}

// The title and icon of the pane showing `content`, as its header shows them.
@(private = "file")
place_tab_face_of :: proc(
	app: ^App,
	w: ^Window,
	content: layout.Content,
	face: ^views.Place_Tab_Face,
) -> render.Build_Status {
	entry := workspace_session_for_content(app, content)
	face.title = content_pane_title(app, entry, content)
	badge, result := content_badge(app, entry, content, ui.ICON_BUTTON * w.scale)
	face.front = {badge.glyph, badge.atlas, badge.icon}
	return result
}

// The first pane under `id` other than `not`, or INVALID_NODE.
@(private = "file")
place_tab_other_pane :: proc(tree: ^layout.Layout, id, not: layout.Node_Id) -> layout.Node_Id {
	switch node in tree.nodes[id] {
	case layout.Vacant:
	case layout.Pane:
		if id != not {return id}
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
	case layout.Split:
		place_tab_status(app, tree, node.first, summary)
		place_tab_status(app, tree, node.second, summary)
	}
}

// Follows the strip control under the pointer; true over a button, which takes the hand.
place_strip_pointer :: proc(w: ^Window, x, y: f32, enabled: bool) -> bool {
	hover: Maybe(Place_Strip_Control)
	if point, on_strip := place_strip_at(w, x, y); on_strip && enabled {
		if target := views.place_strip_hit(point.strip, x, y); target != nil {
			hover = Place_Strip_Control{point.root, target}
		}
	}
	if hover != w.place_strips.hover {
		w.place_strips.hover = hover
		w.dirty = true
	}
	control, found := hover.?
	if !found {return false}
	_, on_tab := control.target.(views.Place_Tab)
	return !on_tab
}

// A press on a strip, which the strip swallows as a header does: a tab shows and drags with its
// arrangement, the empty part drags the whole place, the overflow button lists the tabs, and the close
// buttons, + and a middle-clicked tab act on release. False off every strip.
place_strip_press :: proc(app: ^App, w: ^Window, e: input.Mouse_Button_Event) -> bool {
	x, y := f32(e.x), f32(e.y)
	point, on_strip := place_strip_at(w, x, y)
	if !on_strip {return false}
	if selection_active(w) {return true}
	gesture_swallow(w, e.button, .Pane_Header)
	tree := window_tree(w)
	target := views.place_strip_hit(point.strip, x, y)
	if e.button == .Middle {
		if tab, on_tab := target.(views.Place_Tab); on_tab {
			ui.armed_press(&w.place_strips.armed, Place_Strip_Control{point.root, tab})
		}
		return true
	}
	if e.button != .Left {return true}
	switch t in target {
	case views.Place_Tab:
		tab := layout.stack_tab_at(tree, point.root, t.index)
		if tab == layout.INVALID_NODE {return true}
		_ = place_tab_show(app, w, tab)
		offset := x - point.strip.slots[t.index - point.strip.first].x
		pane_drag_press(app, w, layout.tab_pane(window_tree(w), tab), x, y, offset, .Tab)
	case views.Place_Tab_Close, views.Place_Tab_Add:
		ui.armed_press(&w.place_strips.armed, Place_Strip_Control{point.root, target})
	case views.Place_Tab_Overflow:
		pane := layout.tab_pane(tree, point.root)
		content, _ := layout.pane_content(tree, pane)
		anchor := pane_header_anchor_under(w, point.strip.overflow)
		profile_menu_open_tabs(app, w, {node = pane, content = content}, anchor.x, anchor.y)
	case nil:
		pane := layout.tab_pane(tree, point.root)
		pane_focus(app, w, pane)
		pane_drag_press(app, w, pane, x, y, span = .Place)
	}
	return true
}

// Finishes a strip click armed by its press, when the release lands on the same control: a close button
// or a middle-clicked tab closes that tab, and + adds a shell tab at the place's end.
place_strip_release :: proc(app: ^App, w: ^Window, e: input.Mouse_Button_Event) {
	if !ui.armed_down(w.place_strips.armed) || (e.button != .Left && e.button != .Middle) {return}
	released: Place_Strip_Control
	if point, on_strip := place_strip_at(w, f32(e.x), f32(e.y)); on_strip {
		released = {point.root, views.place_strip_hit(point.strip, f32(e.x), f32(e.y))}
	}
	fired, ok := ui.armed_release(&w.place_strips.armed, released)
	if !ok {return}
	tree := window_tree(w)
	#partial switch t in fired.target {
	case views.Place_Tab:
		if e.button == .Middle {place_tab_close(app, w, layout.stack_tab_at(tree, fired.root, t.index))}
	case views.Place_Tab_Close:
		if e.button == .Left {place_tab_close(app, w, layout.stack_tab_at(tree, fired.root, t.index))}
	case views.Place_Tab_Add:
		if e.button == .Left {_ = place_tab_add(app, w, fired.root)}
	}
}

// A tab's tooltip names its pane in full, which the tab may fade out; the text lives in the strips' `tip`
// so the tooltip can keep it. False off every strip.
place_strip_tooltip :: proc(app: ^App, w: ^Window, x, y: f32) -> (string, bool) {
	point, on_strip := place_strip_at(w, x, y)
	if !on_strip {return "", false}
	switch t in views.place_strip_hit(point.strip, x, y) {
	case views.Place_Tab:
		tree := window_tree(w)
		content := place_tab_content(tree, point.root, t.index)
		title := content_pane_title(app, workspace_session_for_content(app, content), content)
		tip := &w.place_strips.tip
		length := len(title)
		if length > len(tip) {
			length = len(tip)
			for length > 0 && !utf8.rune_start(title[length]) {length -= 1}
		}
		copy(tip[:], title[:length])
		return string(tip[:length]), true
	case views.Place_Tab_Close:
		return "Close tab", true
	case views.Place_Tab_Add:
		return "Add tab", true
	case views.Place_Tab_Overflow:
		return "All tabs", true
	case nil:
	}
	return "", true
}

// Under a tab's title, the directory the pane it focuses shows.
place_strip_tooltip_card :: proc(app: ^App, w: ^Window, x, y: f32) -> (Tooltip_Card, bool) {
	point, on_strip := place_strip_at(w, x, y)
	if !on_strip {return {}, false}
	tab, on_tab := views.place_strip_hit(point.strip, x, y).(views.Place_Tab)
	if !on_tab {return {}, true}
	tree := window_tree(w)
	content := place_tab_content(tree, point.root, tab.index)
	entry := workspace_session_for_content(app, content)
	return {description = entry != nil ? entry.header.directory : content_directory(app, content)}, true
}

// The content of the pane tab `index` of the place at `root` focuses.
@(private = "file")
place_tab_content :: proc(tree: ^layout.Layout, root: layout.Node_Id, index: int) -> layout.Content {
	content, _ := layout.pane_content(tree, layout.tab_pane(tree, layout.stack_tab_at(tree, root, index)))
	return content
}

when AIO_CONTROL {
	// The places w shows with tabs, from 1 in layout order, in the terms journeys drive them by: each place's
	// rect (strip and plate together), strip, plate, tab count, shown index (from 0), first visible tab,
	// visible count, + and overflow rects; each visible tab's rect, close button and the pane it focuses,
	// from 1; the hovered control as place:tab, empty for none; and a pane drag's drop as place:index.
	place_strips_state_report :: proc(r: ^State_Report, app: ^App, w: ^Window) {
		tree := window_tree(w)
		hovered, dropped := "", ""
		for stack, k in w.stacks {
			n := k + 1
			s := place_strip_of(w, stack)
			strip, plate := place_rect(stack.strip), place_rect(stack.plate)
			whole := render.Rect{strip.x, strip.y, strip.width, plate.y + plate.height - strip.y}
			state_rect(r, state_key("place.%d.rect", n), whole)
			state_rect(r, state_key("place.%d.strip", n), strip)
			state_rect(r, state_key("place.%d.plate", n), plate)
			state_value(r, state_key("place.%d.tabs", n), s.total)
			state_value(r, state_key("place.%d.shown", n),
				layout.stack_index(tree, layout.stack_shown_tab(tree, stack.root)))
			state_value(r, state_key("place.%d.first", n), s.first)
			state_value(r, state_key("place.%d.visible", n), s.count)
			state_rect(r, state_key("place.%d.add", n), s.add)
			state_rect(r, state_key("place.%d.overflow", n), s.overflow)
			for i in 0 ..< s.count {
				j := i + 1
				state_rect(r, state_key("place.%d.tab.%d.rect", n, j), s.slots[i])
				state_rect(r, state_key("place.%d.tab.%d.close", n, j), views.place_tab_close_rect(s.slots[i], w.scale))
				tab := layout.stack_tab_at(tree, stack.root, s.first + i)
				state_value(r, state_key("place.%d.tab.%d.pane", n, j), layout.tab_pane(tree, tab))
			}
			if over, found := w.place_strips.hover.?; found && over.root == stack.root {
				#partial switch t in over.target {
				case views.Place_Tab:
					hovered = state_key("%d:%d", n, t.index + 1)
				case views.Place_Tab_Close:
					hovered = state_key("%d:%d", n, t.index + 1)
				}
			}
			if drop := place_strip_drop(app, w, stack.root); drop.gap >= 0 {
				dropped = state_key("%d:%d", n, drop.gap)
			}
		}
		state_value(r, "places.count", len(w.stacks))
		state_text(r, "places.hover", hovered)
		state_text(r, "places.drop", dropped)
	}
}
