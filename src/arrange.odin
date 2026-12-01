package main

import "aio:layout"
import "cosmos:input"
import "cosmos:render"
import "aio:views"
import "core:time"
import "cosmos:ui"
import "cosmos:host"

// A pane drag from a header: where the pointer is resolves to a Pane_Drop, the trial measures the move it
// plans (pane_moves.odin), the outline shows it and the release carries it out.

@(private)
GHOST_DURATION :: 120 * time.Millisecond

// A pane drag is the app's only one, so a press here cancels a pane drag held in any other window. `offset`
// is where a strip's tab holds its tab; `span` carries the pane's tab or whole place with it, and `block`
// the other marked tabs of its place.
pane_drag_press :: proc(
	app: ^App,
	w: ^Window,
	node: layout.Node_Id,
	x, y: f32,
	offset: f32 = 0,
	span := Pane_Span.Pane,
	block := false,
	place_id: u64 = 0,
) {
	for i := len(app.windows) - 1; i >= 0; i -= 1 {
		if i < len(app.windows) && app.windows[i] != w {pane_drag_cancel(app, app.windows[i])}
	}
	drag_press(w, x, y, Pane_Grab{selected_tab(w.workspace), node}, Pane_Hold{offset, span, block, place_id})
}

// Whether a pane drag carries its pane alone, which can go to another workspace; a carried tab or place
// keeps its panes together, and marked tabs stay together.
@(private)
pane_carry_alone :: proc(carry: ^Pane_Carry) -> bool {
	return !carry.block &&
		pane_span_root(&carry.source.tree, carry.node, carry.span, carry.place_id) == carry.node
}

// Whether a pane drag from w can tear what it carries off into a window of its own: its pane, or the tab or
// place it carries with its arrangement and the marked tabs that follow, which never leave a linked window.
@(private)
pane_carry_tears_off :: proc(app: ^App, w: ^Window, carry: ^Pane_Carry) -> bool {
	if pane_carry_alone(carry) {return pane_window_source_can_lose(app, carry.source, carry.node)}
	return !window_linked(w) &&
		pane_window_source_can_lose(app, carry.source, carry.node, carry.span, carry.place_id)
}

// The active pane drag in w, or nil.
@(private)
pane_drag_state :: proc(w: ^Window) -> (^Drag_Active, ^Pane_Carry) {
	a := drag_active(w)
	if a == nil {return nil, nil}
	carry, pane := &a.carry.(Pane_Carry)
	if !pane {return nil, nil}
	return a, carry
}

@(private)
pane_drag_show_source :: proc(app: ^App, w: ^Window, source: ^Tab) {
	for tab, i in w.workspace.tabs {if tab == source {tab_select(app, w, i, .Preserve_Marks); break}}
}

// Shows the tabs the drag found: the source's in its own window, and the original one in the window it
// visits.
@(private)
pane_drag_restore :: proc(app: ^App, w: ^Window, carry: ^Pane_Carry) {
	visit := carry.visit
	if destination := window_find(app, visit.window); destination != nil && destination != w {
		pane_drag_show_source(app, destination, visit.original)
		if destination.workspace.selected != visit.original_index &&
		   visit.original_index >= 0 &&
		   visit.original_index < len(destination.workspace.tabs) {
			tab_select(app, destination, visit.original_index, .Preserve_Marks)
		}
		destination.dirty = true
	}
	pane_drag_show_source(app, w, carry.source)
}

pane_drag_cancel :: proc(app: ^App, w: ^Window) {
	grab, held := pane_drag_grab(w)
	if !held {return}
	d := drag_end(w)
	a, active := &d.(Drag_Active)
	if !active {
		pane_drag_show_source(app, w, grab.source)
		return
	}
	drag_let_go(app, w, a)
	place_strip_drag_back(app, w)
	pane_drag_restore(app, w, &a.carry.(Pane_Carry))
}

// The edge of `r` nearest to the point, as the side the dragged pane will take.
@(private)
nearest_side :: proc(r: layout.Rect, x, y: f32) -> layout.Direction {
	left, right := (x - r.x) / max(1, r.width), (r.x + r.width - x) / max(1, r.width)
	top, bottom := (y - r.y) / max(1, r.height), (r.y + r.height - y) / max(1, r.height)
	nearest := min(left, right, top, bottom)
	switch nearest {
	case left:
		return .Left
	case right:
		return .Right
	case top:
		return .Up
	}
	return .Down
}

// Where the pane `grab` holds would land on `drop` in w, and whether it fits there: the target's card for a
// swap, the new tab's place, otherwise the pane's card in a trial of the move the drop would make. A header
// drag's outline and a keyboard move (pane_steps.odin) both measure their drop here. `span` carries the
// grabbed pane's tab or whole place with it.
@(private)
pane_drop_preview :: proc(
	app: ^App,
	source_window: ^Window,
	grab: Pane_Grab,
	w: ^Window,
	drop: ^Pane_Drop,
	span := Pane_Span.Pane,
	place_id: u64 = 0,
) -> (
	layout.Rect,
	Drop_Fit,
) {
	switch drop.place {
	case .Reorder:
		// A tab moved along its own strip is already where it goes (place_strip_drag_along).
		return {}, .Fits
	case .New_Tab:
		content, is_pane := layout.pane_content(&grab.source.tree, grab.node)
		if !is_pane {return {}, .Refused}
		panes := [?]layout.Pane_Rect{{content = content, rect = window_content_area(app, w)}}
		drop.reorders_tab = pane_to_tab_reorders(app, w, grab.source, grab.node, span, place_id)
		if !drop.reorders_tab && !pane_minimum_allows(app, w, panes[:], nil, notify_failure = false) {
			return {}, .Too_Small
		}
		return pane_tab_gap_rect(app, w, drop.index), .Fits
	case .Swap:
		// Tabs and places trade only as panes do, one for one.
		if pane_span_root(&grab.source.tree, grab.node, span, place_id) != grab.node {return {}, .Refused}
		for pane in w.panes {if pane.node == drop.target {return pane.rect, .Fits}}
		return {}, .Refused
	case .Beside, .Edge, .Region, .Join:
	}
	op, resolved := pane_drop_operation(app, source_window, grab.source, grab.node, w, drop^, span, place_id)
	if !resolved {return {}, pane_drop_refusal(source_window, grab.source, w, drop^)}
	result := pane_trial_operation(app, w, op)
	#partial switch result.error {
	case .None:
		return result.rect, .Fits
	case .Minimum:
		return result.rect, .Too_Small
	}
	return result.rect, .Refused
}

// The tab a pane dropped on New tab would become: a tile at the end of the strip, or a row in the rail.
@(private)
pane_new_tab_ghost :: proc(app: ^App, w: ^Window) -> layout.Rect {
	if w.tabs_horizontal {
		bar := window_tab_bar(app, w)
		r := views.tab_drop_region(bar, f32(w.width), w.scale)
		return layout.Rect(views.tab_tile_rect(bar, r.x, min(180 * w.scale, r.width), 0, w.scale))
	}
	r := rail_new_tab_rect(w)
	inset := 2 * w.scale
	return {
		r.x + inset,
		r.y + inset,
		max(0, min(180 * w.scale, r.width) - 2 * inset),
		max(0, r.height - 2 * inset),
	}
}

// The tab a pane dropped among the window's tabs becomes: the gap its drag opens before tab `slot`, a tile
// of the strip or a row of the rail.
@(private)
pane_tab_gap_rect :: proc(app: ^App, w: ^Window, slot: int) -> layout.Rect {
	place := tab_incoming_place(app, w, slot)
	if w.tabs_horizontal {
		bar := window_tab_bar_rest(app, w, incoming = 1)
		x := bar.x + place.slot * bar.tab_width + place.offset * w.scale
		return layout.Rect(views.tab_tile_rect(bar, x, bar.tab_width, 0, w.scale))
	}
	rail, built := rail_current_layout(w)
	if !built {return {}}
	first := views.rail_row_rect(rail, 0)
	inset := 2 * w.scale
	return {
		first.x + inset,
		first.y + place.slot * rail.row_height + inset,
		max(0, first.width - 2 * inset),
		max(0, rail.row_height - 2 * inset),
	}
}

// Whether the outline shows: a destination the pane fits, or a tear-off with its window prepared. Tabs moved
// along their strip show themselves where they go.
@(private)
pane_drag_ghost_shown :: proc(a: ^Drag_Active) -> bool {
	switch d in a.carry.(Pane_Carry).destination {
	case Drop_Tear_Off:
		_, ready := a.preview.(Preview_Ready)
		return ready
	case Pane_Drop:
		return d.fit == .Fits && d.place != .Reorder
	case Drop_Workspace_Dropdown:
	}
	return false
}

// The same place to land, whatever the fit.
@(private)
pane_destination_same :: proc(a, b: Pane_Destination) -> bool {
	switch x in a {
	case nil:
		return b == nil
	case Pane_Drop:
		y, ok := b.(Pane_Drop)
		return ok && x.window == y.window && x.tab == y.tab && x.place == y.place && x.target == y.target &&
			x.direction == y.direction && x.index == y.index && x.nest == y.nest
	case Drop_Workspace_Dropdown, Drop_Tear_Off:
	}
	return false
}

// Tracks a header drag; returns whether the drag owns the pointer. `swap` is Shift held, which swaps the
// pane with the one under the pointer; `inside` is Ctrl held, which drops beside a pane inside a tabbed
// place.
pane_drag_move :: proc(app: ^App, w: ^Window, x, y: f32, swap, inside: bool) -> bool {
	hold: Pane_Hold
	if pressed, held := w.drag.(Drag_Pressed); held {hold = pressed.hold}
	if grab, passed := drag_threshold_passed(w, x, y); passed {
		pane, is_pane := grab.(Pane_Grab)
		if !is_pane {return false}
		visit := Drag_Visit{window = w.id, original_index = w.workspace.selected}
		_ = drag_activate(w, Pane_Carry{grab = pane, hold = hold, visit = visit}, x, y)
	}
	a, carry := pane_drag_state(w)
	if a == nil {return false}
	a.pointer = {x, y}
	carry.swap, carry.inside = swap, inside
	point, point_ok := drag_point(app, w, x, y)
	if !point_ok {pane_drag_cancel(app, w); return true}
	destination := point.window
	changed_window := pane_drag_visit(app, w, carry, destination)
	if destination == nil {
		pane_drag_outside(app, w, a, carry, swap, point)
		return true
	}
	return pane_drag_target_move(app, w, a, carry, destination, f32(point.x), f32(point.y), swap, inside,
		changed_window)
}

// Moves the visit to the window under the pointer, showing again the tab the previous one showed. Returns
// whether the window changed.
@(private)
pane_drag_visit :: proc(app: ^App, w: ^Window, carry: ^Pane_Carry, destination: ^Window) -> bool {
	visit := &carry.visit
	previous := visit.window
	if previous == w.id && destination != w && selected_tab(w.workspace) != carry.source {
		pane_drag_show_source(app, w, carry.source)
	}
	id := destination == nil ? 0 : destination.id
	if id == previous {return false}
	if old := window_find(app, previous); old != nil && old != w {
		pane_drag_show_source(app, old, visit.original)
		old.dirty = true
	}
	visit.window, visit.original, visit.hover = id, nil, nil
	carry.locked_place, carry.wheel_depth = 0, 0
	if destination != nil && destination != w {
		visit.original = selected_tab(destination.workspace)
		visit.original_index = destination.workspace.selected
	}
	return true
}

// Past every app window the drag offers a window of its own, when its source can lose the pane; while Shift
// is held it offers nothing there.
@(private)
pane_drag_outside :: proc(
	app: ^App,
	w: ^Window,
	a: ^Drag_Active,
	carry: ^Pane_Carry,
	swap: bool,
	point: Drag_Point,
) {
	next: Pane_Destination
	carry.locked_place, carry.wheel_depth = 0, 0
	place_strip_drag_back(app, w)
	if swap {
	} else if pane_carry_tears_off(app, w, carry) {
		next = Drop_Tear_Off{}
		_ = tear_off_preview_ensure(app, a, true)
	} else {
		tear_off_preview_discard(app, a)
	}
	pane_drag_retarget(app, w, a, next)
	_, tear_off := next.(Drop_Tear_Off)
	shown := pane_drag_ghost_shown(a)
	pane_drag_thumbnail_sync(app, w, a, carry, shown, point.screen_x, point.screen_y)
	rect: layout.Rect
	if tear_off {for pane in w.panes {if pane.node == carry.node {rect = pane.rect; break}}}
	values := [4]f32{rect.x, rect.y, rect.width, rect.height}
	for &m, i in carry.ghost {ui.motion_target(&m, values[i], 0, .Linear, false)}
	w.dirty = true
}

@(private)
pane_drag_target_move :: proc(
	app: ^App,
	source_window: ^Window,
	a: ^Drag_Active,
	carry: ^Pane_Carry,
	w: ^Window,
	x, y: f32,
	swap, inside, changed_window: bool,
) -> bool {
	// A carried tab or place goes only where its panes can stay together, which a workspace's dropdown is not.
	if !window_linked(w) &&
	   pane_carry_alone(carry) &&
	   pane_workspace_drag_move(app, source_window, w, x, y, swap) {
		return true
	}
	tabs := pane_drop_tabs(app, w, x, y, swap, slots = true)
	pane_drag_hover(app, source_window, carry, w, tabs.destination, tabs.on_tab, swap,
		host.clock_now(&app.clock))
	own := tabs.destination == carry.source
	place_drag_hover(app, w, carry, x, y, own, host.clock_now(&app.clock))
	// Strip-lock (D-116): crossing a place's strip locks drops into that place's shown tab while the pointer
	// stays inside that place.
	if tree := window_tree(w); tree != nil {
		moved := own ? pane_span_root(tree, carry.node, carry.span, carry.place_id) : layout.INVALID_NODE
		if !swap && !tabs.over_rail && tabs.on_tab < 0 {
			if point, on_strip := place_strip_at(app, w, x, y); on_strip {
				if !(own && layout.place_holds(tree, moved, point.root)) {
					pid := layout.place_id(tree, point.root)
					if carry.locked_place != pid {
						carry.locked_place = pid
						carry.wheel_depth = 0
					}
				}
			} else if carry.locked_place != 0 {
				locked := layout.find_place(tree, carry.locked_place)
				whole, ok := place_rect_of(w, locked)
				if locked == layout.INVALID_NODE || !ok ||
				   !render.rect_contains({whole.x, whole.y, whole.width, whole.height}, x, y) {
					carry.locked_place = 0
				}
			}
		} else {
			carry.locked_place = 0
		}
	}
	next := pane_drop_place(app, w, x, y, tabs, carry.source, carry.node, swap, span = carry.span,
		inside = inside, place_id = carry.place_id, locked_place = carry.locked_place,
		wheel_depth = &carry.wheel_depth)
	// Tabs moved along their own strip move live, as app tabs do; anywhere else they are back in their order.
	if drop, placed := &next.(Pane_Drop); placed && drop.place == .Reorder {
		drop.index = place_strip_drag_along(app, w, carry, x)
	} else {
		place_strip_drag_back(app, source_window)
	}
	if pane_destination_same(carry.destination, next) && !changed_window {
		if drop, placed := next.(Pane_Drop); placed && drop.place == .Reorder {w.dirty = true}
		return true
	}
	rect: layout.Rect
	if drop, placed := &next.(Pane_Drop); placed {
		rect, drop.fit = pane_drop_preview(app, source_window, carry.grab, w, drop, carry.span, carry.place_id)
	}
	shown := pane_drag_ghost_shown(a)
	pane_drag_retarget(app, source_window, a, next)
	drop_ghost_move(app, carry, rect, shown)
	w.dirty = true
	source_window.dirty = true
	return true
}

// What a point of a window offers a dropped pane before any pane is looked at: the tab it would land in
// and what the tab strip or rail says about the point.
Drop_Tabs :: struct {
	// The window's selected tab, or the tab under the pointer.
	destination: ^Tab,
	// The index of the tab under the pointer, or -1.
	on_tab:      int,
	over_rail:   bool,
	// A floating window covers the rail and the tiling's edge bands: a drop over it lands on its panes.
	over_float:  bool,
	// The strip's New tab zone, the rail's New tab row, or for a pane drag the room between two tabs.
	new_tab:     bool,
	// Where that new tab goes in the window's tab order.
	slot:        int,
}

// A header drag and files dragged in from Explorer find their drop through this and pane_drop_place. With
// `slots`, a pane drag's, the strip or rail offers the room between its tabs as well as the tabs themselves
// (pane_tab_zone).
@(private, require_results)
pane_drop_tabs :: proc(app: ^App, w: ^Window, x, y: f32, swap: bool, slots := false) -> Drop_Tabs {
	tabs := Drop_Tabs {
		destination = selected_tab(w.workspace),
		on_tab      = -1,
		slot        = len(w.workspace.tabs),
	}
	rail_new_tab := false
	if w.tabs_horizontal {
		if tab, ok := window_tab_hit(app, w, window_tab_bar(app, w), x, y).(Tab_Chrome_Tab); ok {
			if index := tab_index_by_id(w.workspace, tab.id); index >= 0 {
				tabs.on_tab, tabs.destination = index, w.workspace.tabs[index]
			}
		}
	} else {
		rail_tab, new_tab_target, over := rail_pane_target(w, x, y)
		tabs.over_rail, rail_new_tab = over, new_tab_target
		if over && rail_tab >= 0 {
			tabs.on_tab = rail_tab
			if rail_tab < len(w.workspace.tabs) {tabs.destination = w.workspace.tabs[rail_tab]}
		}
	}
	_, _, tabs.over_float = floating_frame_at(w, x, y)
	if tabs.over_float {
		tabs.on_tab, tabs.over_rail, rail_new_tab = -1, false, false
		tabs.destination = selected_tab(w.workspace)
	}
	tabs.new_tab = !swap && !window_linked(w) &&
		(w.tabs_horizontal
				? views.tab_drop_hit(window_tab_bar(app, w), f32(w.width), w.scale, x, y)
				: tabs.over_rail && rail_new_tab)
	if !slots || swap || tabs.over_float || window_linked(w) {return tabs}
	if on_tab, slot, over := pane_tab_zone(app, w, x, y); over {
		tabs.on_tab, tabs.new_tab = on_tab, on_tab < 0
		tabs.destination = on_tab >= 0 ? w.workspace.tabs[on_tab] : selected_tab(w.workspace)
		if on_tab < 0 {tabs.slot = slot}
	}
	return tabs
}

// Where a pane dropped on w's tabs at x, y lands among them, judged from where they rest without a gap, so
// the gap a new tab opens never changes the judgement: the middle half of a tab is that tab, `on_tab`, and
// its outer quarters, a group's chip and the room after the tabs a new tab before tab `slot`, as a dragged
// tab would go. False off the strip and the rail.
@(private = "file", require_results)
pane_tab_zone :: proc(app: ^App, w: ^Window, x, y: f32) -> (on_tab, slot: int, over: bool) {
	position, unit, scale: f32
	tabs: Tab_Layout
	if w.tabs_horizontal {
		bar := window_tab_bar_rest(app, w, incoming = 0)
		if bar.tab_width <= 0 || y < 0 || y >= bar.height || x < bar.x {return -1, -1, false}
		if x >= bar.end && !views.tab_drop_hit(bar, f32(w.width), w.scale, x, y) {return -1, -1, false}
		position, unit, scale = x - bar.x, bar.tab_width, w.scale
		tabs = tab_layout(app, w, true)
	} else {
		area := rail_area(w)
		if !rail_visible(w) || x < area.x || x >= area.x + area.width || y < area.y {return -1, -1, false}
		rail, built := rail_current_layout(w)
		if !built || rail.row_height <= 0 {return -1, -1, false}
		position, unit = y - views.rail_row_rect(rail, 0).y, rail.row_height
		tabs = tab_layout(nil, w, false)
	}
	for place, i in tabs.places {
		at := (position - place.slot * unit - place.offset * scale) / unit
		// A folded group's tabs take no room: the room past its chip is after them.
		if !tab_shown(w.workspace, i) {
			if at < 0 {return -1, i, true}
			continue
		}
		switch {
		case at < 0.25:
			return -1, i, true
		case at < 0.75:
			return i, -1, true
		}
	}
	return -1, len(tabs.places), true
}

// Where a pane dropped at x, y lands, before its fit is judged: New tab on that zone, beside the focused
// pane of the tab under the pointer, along a window edge in its band, into the place whose strip is under
// the pointer at the pointer's index, after the shown tab of the place whose pane header is under it, or
// beside the pane under the pointer on its nearest side. Over a place with several tabs it lands beside the
// whole place unless `inside` (Ctrl held), when it lands beside the pane under the pointer in the shown tab.
// `source` and `node` name the pane being moved, with the tab or place `span` carries; what it carries is no
// target for itself. Files dragged in have no source and never join a place. `edges` is false where a window
// offers no edge dock. Nil lands nowhere.
@(private, require_results)
pane_drop_place :: proc(
	app: ^App,
	w: ^Window,
	x, y: f32,
	tabs: Drop_Tabs,
	source: ^Tab,
	node: layout.Node_Id,
	swap: bool,
	edges := true,
	span := Pane_Span.Pane,
	inside := false,
	place_id: u64 = 0,
	locked_place: u64 = 0,
	wheel_depth: ^int = nil,
) -> Pane_Destination {
	destination := tabs.destination
	target, direction := layout.INVALID_NODE, layout.Direction.Left
	place := Pane_Place.Beside
	index := 0
	nest := false
	area := window_content_area(app, w)
	strip: Maybe(Place_Strip_Point)
	header: Maybe(layout.Pane_Rect)
	if source != nil && !swap && !tabs.over_rail && tabs.on_tab < 0 {
		if point, on_strip := place_strip_at(app, w, x, y); on_strip {
			strip = point
		} else if pane, _, over := pane_header_hit(w, x, y); over {
			header = pane
		}
	}
	// Over a header or strip the edge band narrows, so the places along the window's edges take most drops.
	reach := f32(header != nil || strip != nil ? 8 : 24)
	band := min(reach * w.scale, area.width / 5, area.height / 5)
	if destination != nil && tabs.on_tab >= 0 && tabs.on_tab < len(w.workspace.tabs) {
		if destination != source && !swap {
			target = destination.tree.focus
			direction = pane_auto_direction(app, w, &destination.tree, target)
		}
	} else if !tabs.over_rail &&
	   destination != nil &&
	   x >= 0 &&
	   x < f32(w.width) &&
	   y >= window_title_height(w) &&
	   y < f32(w.height) {
		tree := window_tree(w)
		own := destination == source
		moved := own ? pane_span_root(tree, node, span, place_id) : layout.INVALID_NODE
		if edges &&
		   !swap &&
		   !tabs.over_float &&
		   (x < area.x + band ||
				   x >= area.x + area.width - band ||
				   y < area.y + band ||
				   y >= area.y + area.height - band) {
			place, direction, target = .Edge, nearest_side(area, x, y), destination.tree.focus
			if own && moved == destination.tree.root {target = layout.INVALID_NODE}
		} else if point, on_strip := strip.?; on_strip {
			place, target, index = pane_strip_drop(tree, point, x, own, moved, span, place_id)
		} else if row, over := header.?;
		   over && !(own && layout.place_holds(tree, moved, row.node)) {
			if layout.has_place(tree, row.node) && layout.stack_tab(tree, row.node) == row.node {
				row_place := layout.stack_root(tree, row.node)
				if !(own && layout.parent_place(tree, moved) == row_place && moved == row.node) {
					shown := layout.stack_shown_tab(tree, row_place)
					place, target = .Join, row_place
					index = layout.stack_index_in(tree, row_place, shown) + 1
				}
			} else {
				// Standalone pane or pane sharing a split inside a tab: stack directly with this pane,
				// creating a nested 2-tab place when it shares a split tab (D-116).
				place, target, index, nest = .Join, row.node, 1, true
			}
		} else if pane, found := layout.hit_test(w.panes[:], x, y); found {
			if swap {
				if !own || !node_under(tree, moved, pane.node) {
					target, direction = pane.node, nearest_side(pane.rect, x, y)
				}
			} else {
				// Build the enclosing Place chain [outermost, ..., innermost, pane.node] (D-116 D3):
				// plain drag targets outermost place; strip-lock targets inside the locked place;
				// Ctrl+wheel steps from innermost pane upward through each enclosing place.
				chain: [32]layout.Node_Id
				count := 0
				for cur := pane.node;
				    cur != layout.INVALID_NODE && count < len(chain);
				    cur = layout.parent_of(tree, cur) {
					if cur == pane.node || layout.is_place(tree, cur) {
						chain[count] = cur
						count += 1
					}
				}
				// Reverse so chain[0] is outermost and chain[count-1] is pane.node.
				for i in 0 ..< count / 2 {
					chain[i], chain[count - 1 - i] = chain[count - 1 - i], chain[i]
				}
				chosen := chain[0]
				if inside {
					depth := wheel_depth != nil ? clamp(wheel_depth^, 0, count - 1) : 0
					if wheel_depth != nil {wheel_depth^ = depth}
					chosen = chain[count - 1 - depth]
				} else if locked_place != 0 {
					for i in 0 ..< count {
						if layout.is_place(tree, chain[i]) && layout.place_id(tree, chain[i]) == locked_place {
							chosen = chain[min(i + 1, count - 1)]
							break
						}
					}
				}
				if !(own && layout.place_holds(tree, moved, chosen)) {
					rect := pane.rect
					if layout.is_place(tree, chosen) {
						if whole, placed := place_rect_of(w, chosen); placed {rect = whole}
					}
					target, direction = chosen, nearest_side(rect, x, y)
				}
			}
		}
	}
	if swap && destination != source {target = layout.INVALID_NODE}
	// Each place keeps only the fields it uses, so the same place compares equal wherever the pointer is.
	switch {
	case tabs.new_tab:
		return Pane_Drop{w.id, destination, .New_Tab, layout.INVALID_NODE, .Left, .Fits, false, tabs.slot, false}
	case target == layout.INVALID_NODE:
		return nil
	case swap:
		return Pane_Drop{w.id, destination, .Swap, target, .Left, .Fits, false, 0, false}
	case place == .Join || place == .Reorder:
		return Pane_Drop{w.id, destination, place, target, .Left, .Fits, false, index, nest}
	}
	return Pane_Drop{w.id, destination, place, target, direction, .Fits, false, 0, false}
}

// A drop on the strip of `point`'s place: a tab of the place at the pointer's index. Dragging a place or
// tab onto itself or a nested place inside itself lands nowhere; dragging a tab along its own strip reorders
// it live; dragging a nested place's empty strip onto an outer strip merges its tabs there (D-116).
@(private = "file")
pane_strip_drop :: proc(
	tree: ^layout.Layout,
	point: Place_Strip_Point,
	x: f32,
	own: bool,
	moved: layout.Node_Id,
	span: Pane_Span,
	place_id: u64,
) -> (
	Pane_Place,
	layout.Node_Id,
	int,
) {
	if own && moved != layout.INVALID_NODE && layout.place_holds(tree, moved, point.root) {
		return .Beside, layout.INVALID_NODE, 0
	}
	if own && span == .Tab && place_id != 0 && place_id == layout.place_id(tree, point.root) {
		return .Reorder, point.root, 0
	}
	return .Join, point.root, views.tab_bar_index_at(point.bar, x)
}

// Sends the outline's place to `rect`: it eases there and fades in, as every drop kind does, so crossing
// between the tab strip and a pane never flashes between faded and opaque. `shown` is whether it showed
// before this move.
@(private)
drop_ghost_move :: proc(app: ^App, carry: ^Pane_Carry, rect: layout.Rect, shown: bool) {
	ui.motion_target(&carry.reveal, 1, GHOST_DURATION, .Decelerate, app.animations)
	values := [4]f32{rect.x, rect.y, rect.width, rect.height}
	for &m, i in carry.ghost {
		ui.motion_target(&m, values[i], GHOST_DURATION, .Decelerate, app.animations && shown)
	}
}

// Resting on another tab of the window shows it after a moment; it must not move the tab marked selection.
// A drag from a linked window never arms the switch: pane_links_sync shows a linked window only while its own
// tab is on screen, so switching away would hide the window being dragged from.
pane_drag_hover :: proc(
	app: ^App,
	source_window: ^Window,
	carry: ^Pane_Carry,
	w: ^Window,
	destination: ^Tab,
	on_tab: int,
	swap: bool,
	now: time.Tick,
) {
	visit := &carry.visit
	if destination == nil ||
	   destination == selected_tab(w.workspace) ||
	   on_tab < 0 ||
	   swap ||
	   window_linked(source_window) {
		visit.hover = nil
		return
	}
	hover, armed := visit.hover.?
	if !armed || hover.tab != destination {
		visit.hover = Drag_Hover{destination, time.tick_add(now, DRAG_HOVER_DELAY)}
	} else if time.tick_diff(now, hover.at) <= 0 {
		tab_select(app, w, on_tab, .Preserve_Marks)
		visit.hover = nil
	}
}

// Finishes a header drag; a drop outside another pane leaves the layout unchanged.
pane_drag_release :: proc(app: ^App, w: ^Window) -> bool {
	if _, held := pane_drag_grab(w); !held {return false}
	d := drag_end(w)
	a, active := &d.(Drag_Active)
	if !active {return false}
	carry := &a.carry.(Pane_Carry)
	drag_thumbnail_destroy(&a.thumbnail)
	// Tabs dropped along their own strip already moved there; dropped anywhere else they go from where they
	// were.
	if along, placed := carry.destination.(Pane_Drop); placed && along.place == .Reorder {
		drag_let_go(app, w, a)
		place_strip_drag_done(w)
		layout_state_touch(app)
		return true
	}
	place_strip_drag_back(app, w)
	drop: Pane_Drop
	switch destination in carry.destination {
	case Drop_Workspace_Dropdown:
		pane_workspace_drag_release(app, w, a, destination)
		return true
	case Drop_Tear_Off:
		ready, prepared := a.preview.(Preview_Ready)
		// The other marked tabs of a carried tab follow it into the new window, as into any other drop.
		carried, _ := layout.pane_content(&carry.source.tree, carry.node)
		block: []layout.Content
		before: int
		if carry.span == .Tab {block, before = place_strip_block(w, carried, carry.place_id)}
		if prepared && tear_off_commit(app, w, a) {
			if preview := window_find(app, ready.window); preview != nil {
				place_strip_carry_block(app, w, carry.source, preview, carried, block, before, carry.place_id)
			}
			drag_free(app, a)
			return true
		}
		drag_let_go(app, w, a)
		pane_drag_restore(app, w, carry)
		if prepared {notify(app, .Error, "Could not move the pane. The source was preserved.")}
		return true
	case nil:
		drag_let_go(app, w, a)
		pane_drag_restore(app, w, carry)
		return true
	case Pane_Drop:
		drop = destination
	}
	drag_let_go(app, w, a)
	destination_window := window_find(app, drop.window)
	if destination_window == nil {pane_drag_restore(app, w, carry); return true}
	destination_window.dirty = true
	if destination_window != w {pane_drag_show_source(app, w, carry.source)}
	if drop.fit != .Fits {
		pane_drop_refused(app, drop.fit)
		pane_drag_restore(app, w, carry)
		return true
	}
	carried, _ := layout.pane_content(&carry.source.tree, carry.node)
	block: []layout.Content
	before: int
	if carry.span == .Tab {block, before = place_strip_block(w, carried, carry.place_id)}
	dest_place_id: u64
	if drop.place == .Join && !drop.nest && drop.tab != nil {
		dest_place_id = layout.place_id(&drop.tab.tree, layout.stack_root(&drop.tab.tree, drop.target))
	}
	if pane_drop_commit(app, w, carry.grab, destination_window, drop, carry.span, carry.place_id) {
		place_strip_carry_block(app, w, carry.source, destination_window, carried, block, before, carry.place_id,
			dest_place_id)
		return true
	}
	pane_drag_restore(app, w, carry)
	if drop.place != .New_Tab {
		pane_drop_refused(app, pane_drop_refusal(w, carry.source, destination_window, drop))
	}
	return true
}

// Tells the user why a released drop moved nothing, once, for the refusals that need saying.
@(private)
pane_drop_refused :: proc(app: ^App, fit: Drop_Fit) {
	switch fit {
	case .Too_Small:
		pane_minimum_dock_refused(app)
	case .Refused_Source_Kept:
		notify(app, .Error, "Could not move the pane. The source was preserved.")
	case .Refused_Tabs_Kept:
		notify(app, .Error, "Could not move the pane. Both tabs were preserved.")
	case .Fits, .Refused:
	}
}

// A rest on another tab switches to it when its moment is up.
pane_drag_tick :: proc(app: ^App, w: ^Window, now: time.Tick) {
	at, armed := drag_hover_deadline(w)
	if !armed || time.tick_diff(now, at) > 0 {return}
	a, carry := pane_drag_state(w)
	_ = pane_drag_move(app, w, a.pointer.x, a.pointer.y, carry.swap, carry.inside)
}

// Pressing or releasing Shift or Ctrl during a pane drag re-targets its drop where the pointer is, so the
// outline shows what a release would do without waiting for the pointer to move.
pane_drag_key :: proc(app: ^App, w: ^Window, e: input.Key_Event) {
	a, carry := pane_drag_state(w)
	if a == nil || e.repeat {return}
	held := e.modifiers
	// The event's modifiers may predate its own key, so the key's state comes from the event itself.
	#partial switch e.key {
	case .Shift_Left, .Shift_Right:
		if e.pressed {held += {.Shift}} else {held -= {.Shift}}
	case .Control_Left, .Control_Right:
		if e.pressed {held += {.Control}} else {held -= {.Control}}
	case:
		return
	}
	swap, inside := .Shift in held, .Control in held
	if swap == carry.swap && inside == carry.inside {return}
	if inside != carry.inside {carry.wheel_depth = 0}
	_ = pane_drag_move(app, w, a.pointer.x, a.pointer.y, swap, inside)
}

// While Ctrl is held during an active pane drag, scrolling the mouse wheel steps the drop target up or down
// through the nesting levels under the pointer (D-116).
pane_drag_wheel :: proc(app: ^App, w: ^Window, delta: f32, ctrl: bool) -> bool {
	if delta == 0 {return false}
	for source in app.windows {
		a, carry := pane_drag_state(source)
		if a == nil {continue}
		inside := carry.inside || ctrl
		if !inside {return false}
		step := delta > 0 ? 1 : -1
		carry.wheel_depth = max(0, carry.wheel_depth + step)
		_ = pane_drag_move(app, source, a.pointer.x, a.pointer.y, carry.swap, inside)
		return true
	}
	return false
}

pane_drag_animating :: proc(w: ^Window) -> bool {
	carry := drop_carry(w)
	if carry == nil {return false}
	if ui.motion_active(carry.reveal) {return true}
	for m in carry.ghost {if ui.motion_active(m) {return true}}
	return false
}

// The outline state of the drop shown in w: a pane drag's, or files dragged over w. Both are a Pane_Carry
// and animate, draw and rest on tabs through the same code.
@(private)
drop_carry :: proc(w: ^Window) -> ^Pane_Carry {
	if _, carry := pane_drag_state(w); carry != nil {return carry}
	if files, over := &w.file_drag.(File_Drag); over {return &files.carry}
	return nil
}

pane_drag_animate :: proc(app: ^App, w: ^Window, enabled: bool, frame: ui.Frame_Time) {
	carry := drop_carry(w)
	if carry == nil {return}
	if !enabled && pane_drag_animating(w) {
		for &m in carry.ghost {m.value = m.target}
		carry.reveal.value = carry.reveal.target
		w.dirty = true
		return
	}
	if ui.motion_update(&carry.reveal, frame) {w.dirty = true}
	for &m in carry.ghost {if ui.motion_update(&m, frame) {w.dirty = true}}
	if w.dirty {
		if target := window_find(app, carry.visit.window); target != nil {target.dirty = true}
	}
}

// The label a drop would produce, independent of its drawing. `opening` is files being opened, not a pane
// being moved.
@(require_results)
pane_drag_label :: proc(drop: Pane_Drop, opening := false) -> string {
	switch drop.place {
	case .New_Tab:
		if drop.reorders_tab {return "Move tab here"}
		return "+ New tab"
	case .Swap:
		return "Swap panes"
	case .Edge:
		return "Dock to workspace edge"
	case .Join:
		return "Add as tab"
	case .Reorder:
		return "Move tab"
	case .Beside, .Region:
	}
	return opening ? "Open here" : "Move pane here"
}

// The outline of a pane drop: in the window it lands in, or around the pane a tear-off takes from its own;
// and of the files dragged over this window, which land where it shows.
pane_drag_draw :: proc(app: ^App, w: ^Window) -> render.Build_Status {
	a, carry := pane_drag_state(w)
	if a != nil && !drag_tearing_off(a) {a = nil}
	for source in app.windows {
		if sa, sc := pane_drag_state(source); sa != nil && pane_destination_window(sc.destination) == w.id {
			a, carry = sa, sc
			break
		}
	}
	if a == nil {
		if files, over := &w.file_drag.(File_Drag); over {return drop_outline_draw(app, w, &files.carry, true)}
		return .Ok
	}
	if !pane_drag_ghost_shown(a) {return .Ok}
	if _, placed := carry.destination.(Pane_Drop); placed {return drop_outline_draw(app, w, carry, false)}
	r := render.Rect{carry.ghost[0].value, carry.ghost[1].value, carry.ghost[2].value, carry.ghost[3].value}
	if render.push_layer(&w.list, {0, 0, f32(w.width), f32(w.height)}) != .None {return .Ok}
	// The thumbnail copies this pane live, so a tear-off marks it with an outline and nothing over its text.
	radius := f32(app.settings.pane.corner_radius) * w.scale
	_ = render.push_rect(&w.list, {rect = r, color = app.theme.accent, radius = radius, stroke = 2 * w.scale})
	return .Ok
}

// The outline and label of a drop that fits, in the window it lands in.
@(private)
drop_outline_draw :: proc(app: ^App, w: ^Window, carry: ^Pane_Carry, opening: bool) -> render.Build_Status {
	drop, placed := carry.destination.(Pane_Drop)
	if !placed || drop.fit != .Fits {return .Ok}
	r := render.Rect{carry.ghost[0].value, carry.ghost[1].value, carry.ghost[2].value, carry.ghost[3].value}
	if render.push_layer(&w.list, {0, 0, f32(w.width), f32(w.height)}) != .None {return .Ok}
	ghost := carry.ghost
	target := render.Rect{ghost[0].target, ghost[1].target, ghost[2].target, ghost[3].target}
	opacity := carry.reveal.value
	if pane_outline_draw(app, w, r, target, opacity) != .None {return .Ok}
	r = target
	label := pane_drag_label(drop, opening)
	text := ui.text_styled(&w.ui_text, .Strong)
	width := ui.text_width(&text, label)
	label_color := app.theme.text
	label_color.a *= opacity
	return ui.draw_text(
		&text,
		&w.list,
		label,
		r.x + (r.width - width) / 2,
		r.y + (r.height - text.line_height) / 2 + text.ascent,
		label_color,
		max(1, r.width - 16 * w.scale),
	)
}

// The drop outline: a faint accent fill over `fill`, the place easing toward its target, and the accent
// border at `border`, the target, both at `opacity`. Arrange mode marks the pane it moves the same way.
pane_outline_draw :: proc(app: ^App, w: ^Window, fill, border: render.Rect, opacity: f32) -> render.Error {
	radius := f32(app.settings.pane.corner_radius) * w.scale
	tint := app.theme.accent
	tint.a = 0.16 * opacity
	if err := render.push_rect(&w.list, {rect = fill, color = tint, radius = radius}); err != .None {return err}
	accent := app.theme.accent
	accent.a *= opacity
	return render.push_rect(&w.list, {rect = border, color = accent, radius = radius, stroke = 2 * w.scale})
}

// Ends every pointer arrangement gesture, restoring a dragged tab to its starting position. A drag from
// another window that reaches w ends too.
arrange_cancel :: proc(app: ^App, w: ^Window) {
	id := w.id
	// Cancellation may destroy a preview and remove it from the registry.
	for i := len(app.windows) - 1; i >= 0; i -= 1 {
		if i >= len(app.windows) {continue}
		other := app.windows[i]
		if other != w && drag_involves(other, id) {
			gesture_clear(app, other)
			pane_drag_cancel(app, other)
			tab_drag_cancel(app, other)
		}
	}
	if window_find(app, id) == nil {return}
	tab_drag_cancel(app, w)
	pane_drag_cancel(app, w)
}
