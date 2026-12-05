package main

import "cosmos:input"
import "aio:layout"
import "core:math"
import "core:time"
import "cosmos:ui"

// One pane or tab drag per window; nil is Idle. A Left press on a pane header or a marked tab arms it, the
// threshold makes it Active, and from then on one destination at a time would take the drop. The release
// drops there; Escape, a lost capture or a release the drag does not own cancels it and puts everything back.
// The procs in this file are the only writers of Window.drag, of an active drag's destination and of its
// tear-off preview. arrange.odin, tab_drag.odin, tab_windows.odin and pane_workspace_drag.odin work out the
// destinations and carry out the drops.
//
// A pane drag is the app's one pane drag: it visits, previews in and drops into other windows, so pressing a
// pane header cancels the pane drag of every other window (pane_drag_press). A tab drag offers tabs to other
// windows only through Drop_Other_Window, which that window's own drags do not touch, so it stays per window.
Drag :: union {
	Drag_Pressed,
	Drag_Active,
}

// Below the threshold: a release here is still a click. A pane grab keeps how it holds the pane.
Drag_Pressed :: struct {
	origin: [2]f32,
	grab:   Drag_Grab,
	hold:   Pane_Hold,
}

Drag_Grab :: union #no_nil {
	Pane_Grab,
	Tab_Grab,
}

// A pane header or place strip press: the tab the window shows, which for a linked window is its private
// copy, and the pane's node there. A tab or place press holds the pane its tab focuses.
Pane_Grab :: struct {
	source: ^Tab,
	node:   layout.Node_Id,
}

// What a pane drag carries: the pane alone, the place tab holding it with the tab's whole arrangement, or
// the whole place with all its tabs (D-112).
Pane_Span :: enum u8 {
	Pane,
	Tab,
	Place,
}

// How a press holds its pane: a press on a strip's tab holds that tab `offset` pixels from its left edge,
// with the other marked tabs of its place (`place_id`) as one `block`; one on a strip's empty part carries
// the whole place `place_id`.
Pane_Hold :: struct {
	offset:   f32,
	span:     Pane_Span,
	block:    bool,
	place_id: u64,
}

// A press on a marked tab, which carries every marked tab.
Tab_Grab :: struct {
	grabbed:  ^Tab,
	// Where the pointer holds the tab: pixels from its left edge on the strip, a fraction of its row on the
	// rail.
	offset:   [2]f32,
	// A press that changed the marks keeps them when it ends without a drag.
	modified: bool,
	// A press on this group's chip: it carries the group's tabs, and a click without a drag folds the group.
	chip:     u32,
}

Drag_Active :: struct {
	carry:     Drag_Carry,
	// The latest pointer position, in the source window's coordinates.
	pointer:   [2]f32,
	preview:   Tear_Off_Preview,
	thumbnail: Drag_Thumbnail,
}

Drag_Carry :: union #no_nil {
	Pane_Carry,
	Tab_Carry,
}

Pane_Carry :: struct {
	using grab:   Pane_Grab,
	using hold:   Pane_Hold,
	destination:  Pane_Destination,
	visit:        Drag_Visit,
	// The drop outline as x, y, width and height, and its fade in.
	ghost:        [4]ui.Motion,
	reveal:       ui.Motion,
	// The strip tab the pointer rests on, by place id and key, and when resting there shows that tab.
	place_hover:  Maybe(Place_Hover),
	// Strip-lock (D-116): passing over a place's strip locks drops into that place's shown tab while the
	// pointer remains inside it.
	locked_place: u64,
	// Ctrl+wheel nesting step (D-116): 0 is the innermost pane under the pointer, +1 steps up one place.
	wheel_depth:  int,
	// Whether the latest move held Shift, to swap, and Ctrl, to drop inside a tabbed place; a hover tick
	// re-evaluates the drop with them.
	swap:         bool,
	inside:       bool,
}

Place_Hover :: struct {
	place_id: u64,
	key:      layout.Content,
	at:       time.Tick,
}

// The window a pane drag is over, 0 outside every window, and the tab it showed on arrival, which leaving the
// window shows again. Resting on another of its tabs arms a switch to that tab.
Drag_Visit :: struct {
	window:         input.Window_Id,
	original:       ^Tab,
	original_index: int,
	hover:          Maybe(Drag_Hover),
}

// The tab under the pointer and when it is shown.
Drag_Hover :: struct {
	tab: ^Tab,
	at:  time.Tick,
}

@(private)
DRAG_THRESHOLD :: 5

@(private)
DRAG_HOVER_DELAY :: 350 * time.Millisecond

Tab_Carry :: struct {
	using grab:  Tab_Grab,
	destination: Tab_Destination,
	// The tabs in their order at the threshold, which a cancel restores.
	order:       [dynamic]^Tab,
	// The grabbed tab's place among the marked tabs.
	rank:        int,
	// The dragged tabs are whole groups, which they keep.
	whole:       bool,
	// Otherwise the group they join where they would drop now, 0 for none; their own holds them a little past
	// its edge, so leaving it takes a deliberate pull.
	group:       u32,
}

// Where a pane drop would land now. Nil lands nowhere and puts the pane back.
Pane_Destination :: union {
	Pane_Drop,
	Drop_Workspace_Dropdown,
	Drop_Tear_Off,
}

// Where a tab drop would land now. Nil lands nowhere and puts the tabs back.
Tab_Destination :: union {
	Drop_Reorder,
	Drop_Other_Window,
	Drop_Workspace_Dropdown,
	Drop_Tear_Off,
}

// Whether a pane lands where the outline shows, from the trial that placed the outline. A drop that does not
// fit shows no outline; the release reports the refusals worth a notice.
Drop_Fit :: enum u8 {
	Fits,
	// Nothing to report, such as a move that would change nothing.
	Refused,
	// It would leave a pane below the minimum pane size, which the drop reports.
	Too_Small,
	// The move between a linked window and another window is refused; the pane stays in its tab.
	Refused_Source_Kept,
	// The move to another tab is refused; both tabs stay as they were.
	Refused_Tabs_Kept,
}

// How a dropped pane joins the tab it lands in.
Pane_Place :: enum u8 {
	// Beside `target`, on its `direction` side.
	Beside,
	// Along the `direction` edge of the whole tab, from the band at the edge of the content area. `target`
	// is the pane focused there, which a linked destination resolves to its slot.
	Edge,
	// Trading places with `target` in its own tab while Shift is held.
	Swap,
	// In a new tab of the window. The pane's own tab, when it is that tab's only pane, only moves to the end.
	New_Tab,
	// Along the `direction` edge of `target`, a split holding the pane in its own tree: a keyboard move's
	// step outward (layout.step_plan), which no drag makes.
	Region,
	// Into the place of `target`, at `index` of its tab order among the tabs already there: a drop on a
	// place's strip or on the header of a pane in a place (D-112).
	Join,
	// To `index` of its own place's tab order among the other tabs there: a tab moved along its own strip.
	Reorder,
}

// A pane landing in `window`, which shows `tab`: the plan the outline measures and the release carries out.
// `target` is a pane of the tree the window shows; a new tab has none. `fit` is the trial's verdict.
Pane_Drop :: struct {
	window:       input.Window_Id,
	tab:          ^Tab,
	place:        Pane_Place,
	target:       layout.Node_Id,
	direction:    layout.Direction,
	fit:          Drop_Fit,
	// A New_Tab drop of the source's root in its own workspace only reorders that tab.
	reorders_tab: bool,
	// Where a Join or Reorder puts the carried tab in its place's tab order.
	index:        int,
	// A Join onto the header of a pane sharing a split tab wraps that pane into a nested 2-tab place (D-116).
	nest:         bool,
}

// Tabs in the order their own strip or rail shows as they move.
Drop_Reorder :: struct {}

// Tabs joining another window's workspace at `slot`, where that window opens a gap for them.
Drop_Other_Window :: struct {
	window: input.Window_Id,
	slot:   int,
}

// A drag holding `window`'s workspace dropdown open. `row` is the row under `pointer`, in that window's
// coordinates, or -1; the dropdown keeps its own side, so one closed under the drag no longer takes the drop.
Drop_Workspace_Dropdown :: struct {
	window:  input.Window_Id,
	pointer: [2]f32,
	row:     int,
}

// A window of its own at the pointer, which the drag's preview window becomes.
Drop_Tear_Off :: struct {}

// The hidden window a tear-off drop commits. Nil is Pending: none until the drag first offers a tear-off.
// Ready lasts until the drop commits it or the drag discards it; Failed lasts for the rest of the drag.
Tear_Off_Preview :: union {
	Preview_Ready,
	Preview_Failed,
}

Preview_Ready :: struct {
	window: input.Window_Id,
}

Preview_Failed :: struct {}

// Any drag, pressed or active.
drag_held :: proc(w: ^Window) -> bool {
	return w.drag != nil
}

// The active drag, or nil.
drag_active :: proc(w: ^Window) -> ^Drag_Active {
	a, active := &w.drag.(Drag_Active)
	return active ? a : nil
}

// The pane a held pane drag carries.
pane_drag_grab :: proc(w: ^Window) -> (Pane_Grab, bool) {
	switch d in w.drag {
	case Drag_Pressed:
		grab, pane := d.grab.(Pane_Grab)
		return grab, pane
	case Drag_Active:
		carry, pane := d.carry.(Pane_Carry)
		return carry.grab, pane
	}
	return {}, false
}

pane_drag_active :: proc(w: ^Window) -> bool {
	a := drag_active(w)
	if a == nil {return false}
	_, pane := a.carry.(Pane_Carry)
	return pane
}

tab_drag_held :: proc(w: ^Window) -> bool {
	switch d in w.drag {
	case Drag_Pressed:
		_, tab := d.grab.(Tab_Grab)
		return tab
	case Drag_Active:
		_, tab := d.carry.(Tab_Carry)
		return tab
	}
	return false
}

// Tabs following the pointer: the marked tabs draw above the others and keep the place it gives them.
tab_drag_active :: proc(w: ^Window) -> bool {
	a := drag_active(w)
	if a == nil {return false}
	_, tab := a.carry.(Tab_Carry)
	return tab
}

// The destination of w's pane drag, nil while it holds none or carries tabs.
pane_drag_destination :: proc(w: ^Window) -> Pane_Destination {
	a := drag_active(w)
	if a == nil {return nil}
	carry, pane := a.carry.(Pane_Carry)
	return pane ? carry.destination : nil
}

// The workspace dropdown an active drag holds open, whatever it carries.
drag_held_dropdown :: proc(a: ^Drag_Active) -> (Drop_Workspace_Dropdown, bool) {
	switch carry in a.carry {
	case Pane_Carry:
		held, ok := carry.destination.(Drop_Workspace_Dropdown)
		return held, ok
	case Tab_Carry:
		held, ok := carry.destination.(Drop_Workspace_Dropdown)
		return held, ok
	}
	return {}, false
}

// Whether an active drag offers a window of its own at the pointer, whatever it carries.
drag_tearing_off :: proc(a: ^Drag_Active) -> bool {
	switch carry in a.carry {
	case Pane_Carry:
		_, tear_off := carry.destination.(Drop_Tear_Off)
		return tear_off
	case Tab_Carry:
		_, tear_off := carry.destination.(Drop_Tear_Off)
		return tear_off
	}
	return false
}

// An active drag holding a workspace dropdown open, which takes every key and the release.
drag_holds_dropdown :: proc(w: ^Window) -> bool {
	a := drag_active(w)
	if a == nil {return false}
	_, held := drag_held_dropdown(a)
	return held
}

// The window a pane drop at `destination` would land in, or 0; a tear-off lands in the preview.
pane_destination_window :: proc(destination: Pane_Destination) -> input.Window_Id {
	switch d in destination {
	case Pane_Drop:
		return d.window
	case Drop_Workspace_Dropdown:
		return d.window
	case Drop_Tear_Off:
	}
	return 0
}

// The window a drop at an active drag's destination would land in, or 0; a tear-off lands in the preview.
drag_destination_window :: proc(a: ^Drag_Active) -> input.Window_Id {
	switch carry in a.carry {
	case Pane_Carry:
		return pane_destination_window(carry.destination)
	case Tab_Carry:
		switch d in carry.destination {
		case Drop_Other_Window:
			return d.window
		case Drop_Workspace_Dropdown:
			return d.window
		case Drop_Reorder, Drop_Tear_Off:
		}
	}
	return 0
}

// When a resting pane drag next switches the tab under it.
drag_hover_deadline :: proc(w: ^Window) -> (time.Tick, bool) {
	a := drag_active(w)
	if a == nil {return {}, false}
	carry, pane := a.carry.(Pane_Carry)
	if !pane {return {}, false}
	if hover, armed := carry.visit.hover.?; armed {return hover.at, true}
	place, resting := carry.place_hover.?
	return place.at, resting
}

// Whether w's drag reaches window `id`: by visiting it, dropping there or preparing it.
drag_involves :: proc(w: ^Window, id: input.Window_Id) -> bool {
	a := drag_active(w)
	if a == nil {return false}
	if drag_destination_window(a) == id {return true}
	if ready, ok := a.preview.(Preview_Ready); ok && ready.window == id {return true}
	carry, pane := a.carry.(Pane_Carry)
	return pane && carry.visit.window == id
}

// Idle → Pressed.
drag_press :: proc(w: ^Window, x, y: f32, grab: Drag_Grab, hold := Pane_Hold{}) {
	w.drag = Drag_Pressed{{x, y}, grab, hold}
}

// The pressed drag's grab, once the pointer has left the threshold around the press.
@(require_results)
drag_threshold_passed :: proc(w: ^Window, x, y: f32) -> (Drag_Grab, bool) {
	pressed, ok := w.drag.(Drag_Pressed)
	if !ok {return {}, false}
	if math.hypot(x - pressed.origin.x, y - pressed.origin.y) < DRAG_THRESHOLD * w.scale {return {}, false}
	return pressed.grab, true
}

// Pressed → Active, with no destination yet.
drag_activate :: proc(w: ^Window, carry: Drag_Carry, x, y: f32) -> ^Drag_Active {
	w.drag = Drag_Active{carry = carry, pointer = {x, y}}
	return &w.drag.(Drag_Active)
}

// Any phase → Idle, returning the drag so the release or cancel can finish it. Content moved by a drop may
// end this window's gestures, which must then find nothing to put back.
drag_end :: proc(w: ^Window) -> Drag {
	d := w.drag
	w.drag = nil
	if d != nil {w.dirty = true}
	return d
}

// A destination's gap for the window that takes what the drag carries: items land there at `slot`, and
// `marked` counts the drag's marked tabs rather than one.
@(private = "file")
Drag_Gap :: struct {
	window: input.Window_Id,
	slot:   int,
	marked: bool,
}

// The one change of an active drag's destination: the gap the old destination opened closes when the new
// one does not open it too, the new one opens, and what the next destination does not hold is let go.
@(private)
drag_retarget :: proc(
	app: ^App,
	w: ^Window,
	a: ^Drag_Active,
	was, now: Maybe(Drag_Gap),
	next_held: Maybe(Drop_Workspace_Dropdown),
	tear_off: bool,
) {
	if gap, had := was.?; had {
		if next, still := now.?; !still || next.window != gap.window {
			tab_incoming_set(app, gap.window, {})
		}
	}
	if gap, has := now.?; has {
		count := gap.marked ? tabs_marked_count(w.workspace) : 1
		tab_incoming_set(app, gap.window, {source = w.id, count = count, slot = gap.slot})
	}
	drag_destination_leave(app, w, a, next_held, tear_off)
}

// The only change of an active pane drag's destination: a new tab among a window's tabs opens their gap,
// and leaving it closes the gap.
pane_drag_retarget :: proc(app: ^App, w: ^Window, a: ^Drag_Active, next: Pane_Destination) {
	carry := &a.carry.(Pane_Carry)
	next_held: Maybe(Drop_Workspace_Dropdown)
	if held, holds := next.(Drop_Workspace_Dropdown); holds {next_held = held}
	_, tear_off := next.(Drop_Tear_Off)
	drag_retarget(app, w, a, pane_gap(carry.destination), pane_gap(next), next_held, tear_off)
	carry.destination = next
}

// The drop of a pane drag that makes a new tab, which opens a gap among its window's tabs.
@(private = "file")
pane_drop_gap :: proc(destination: Pane_Destination) -> (Pane_Drop, bool) {
	drop, placed := destination.(Pane_Drop)
	return drop, placed && drop.place == .New_Tab
}

// The gap a pane destination opens for a new tab among its window's tabs.
@(private = "file")
pane_gap :: proc(destination: Pane_Destination) -> Maybe(Drag_Gap) {
	drop, placed := pane_drop_gap(destination)
	if !placed {return nil}
	return Drag_Gap{window = drop.window, slot = drop.index}
}

// The only change of an active tab drag's destination: the window offered the tabs opens its gap, and one
// no longer offered them closes it.
tab_drag_retarget :: proc(app: ^App, w: ^Window, a: ^Drag_Active, next: Tab_Destination) {
	carry := &a.carry.(Tab_Carry)
	next_held: Maybe(Drop_Workspace_Dropdown)
	if held, holds := next.(Drop_Workspace_Dropdown); holds {next_held = held}
	_, tear_off := next.(Drop_Tear_Off)
	drag_retarget(app, w, a, tab_gap(carry.destination), tab_gap(next), next_held, tear_off)
	carry.destination = next
}

// The gap a tab destination opens for the tabs at its window's slot.
@(private = "file")
tab_gap :: proc(destination: Tab_Destination) -> Maybe(Drag_Gap) {
	offer, offered := destination.(Drop_Other_Window)
	if !offered {return nil}
	return Drag_Gap{window = offer.window, slot = offer.slot, marked = true}
}

// What leaving the current destination lets go of, whatever the drag carries: a dropdown the next one does
// not hold, and the tear-off thumbnail once no tear-off is offered.
@(private)
drag_destination_leave :: proc(
	app: ^App,
	w: ^Window,
	a: ^Drag_Active,
	next_held: Maybe(Drop_Workspace_Dropdown),
	tear_off: bool,
) {
	if held, was := drag_held_dropdown(a); was {
		if now, still := next_held.?; !still || now.window != held.window {
			workspace_picker_drag_leave(app, held)
		}
	}
	was_tear_off := drag_tearing_off(a)
	if !tear_off {drag_thumbnail_sync(app, w, &a.thumbnail, {}, false, 0, 0)}
	if was_tear_off != tear_off {w.dirty = true}
}

// Releases everything an ended drag holds outside its content: the other windows it reached, then its own
// resources.
drag_let_go :: proc(app: ^App, w: ^Window, a: ^Drag_Active) {
	switch _ in a.carry {
	case Pane_Carry:
		pane_drag_retarget(app, w, a, nil)
	case Tab_Carry:
		tab_drag_retarget(app, w, a, nil)
	}
	drag_free(app, a)
}

// An ended drag's thumbnail, uncommitted preview and saved tab order. A drop that moved content calls this
// alone: its destination let go as the content arrived, and the source window may be gone.
drag_free :: proc(app: ^App, a: ^Drag_Active) {
	drag_thumbnail_destroy(&a.thumbnail)
	tear_off_preview_discard(app, a)
	if carry, tab := &a.carry.(Tab_Carry); tab {
		delete(carry.order)
		carry.order = nil
	}
}

// The memory a window's drag owns, as the window is freed.
drag_destroy :: proc(w: ^Window) {
	if a, active := &w.drag.(Drag_Active); active {
		if carry, tab := &a.carry.(Tab_Carry); tab {delete(carry.order)}
	}
	w.drag = nil
}

when AIO_CONTROL {
	// The window's pane or tab drag in the terms its journeys check, with the tab slots it opens.
	drag_state_report :: proc(r: ^State_Report, w: ^Window) {
		pane, tab, shown, root, new_tab, tear_off: bool
		span: Pane_Span
		// A pane drag's visited window; the window a tab drag offers its tabs to.
		window, preview: input.Window_Id
		thumbnail: Drag_Thumbnail
		ghost: [4]f32
		// The pane drop's place, "none" without one, and its index in a tab order.
		place: Maybe(Pane_Place)
		index := -1
		// The node the drop lands at: a pane, or a place's root when it lands beside the whole place; empty
		// without one.
		target := ""
		locked_place: u64
		wheel_depth: int
		nest: bool
		if pressed, ok := w.drag.(Drag_Pressed); ok {
			if _, grabbed := pressed.grab.(Pane_Grab); grabbed {window = w.id}
		} else if a := drag_active(w); a != nil {
			tear_off = drag_tearing_off(a)
			if ready, ready_ok := a.preview.(Preview_Ready); ready_ok {preview = ready.window}
			thumbnail = a.thumbnail
			switch carry in a.carry {
			case Pane_Carry:
				pane = true
				shown = pane_drag_ghost_shown(a)
				span = carry.span
				locked_place = carry.locked_place
				wheel_depth = carry.wheel_depth
				if drop, placed := carry.destination.(Pane_Drop); placed {
					root = drop.place == .Edge
					new_tab = drop.place == .New_Tab
					place = drop.place
					nest = drop.nest
					switch drop.place {
					case .Join, .Reorder, .New_Tab:
						index = drop.index
					case .Beside, .Edge, .Swap, .Region:
					}
					if drop.target != layout.INVALID_NODE {target = state_key("%d", drop.target)}
				}
				window = carry.visit.window
				for m, i in carry.ghost {ghost[i] = m.target}
			case Tab_Carry:
				tab = true
				if offer, offered := carry.destination.(Drop_Other_Window); offered {window = offer.window}
			}
		}
		tab_thumbnail, pane_thumbnail: Drag_Thumbnail
		if tab {tab_thumbnail = thumbnail}
		if pane {pane_thumbnail = thumbnail}
		state_value(r, "panes.dragging", pane)
		state_value(r, "tabs.dragging", tab)
		state_value(r, "tabs.drop.new_window", tab && tear_off)
		state_value(r, "tabs.drop.preview_window", tab ? preview : 0)
		state_value(r, "tabs.drop.window", tab ? window : 0)
		state_value(r, "tabs.incoming.count", w.tab_incoming.count)
		state_value(r, "tabs.incoming.slot", w.tab_incoming.slot)
		state_value(r, "tabs.drop.thumbnail", tab && thumbnail.shown)
		state_valuef(r, "tabs.drop.thumbnail_size", "%dx%d", tab_thumbnail.width, tab_thumbnail.height)
		state_value(r, "panes.drop.shown", shown)
		state_value(r, "panes.drop.root", root)
		state_value(r, "panes.drop.new_tab", new_tab)
		state_value(r, "panes.drop.new_window", pane && tear_off)
		state_value(r, "panes.drop.window", tab ? 0 : window)
		state_value(r, "panes.drop.preview_window", pane ? preview : 0)
		state_value(r, "panes.drop.thumbnail", pane && thumbnail.shown)
		state_valuef(r, "panes.drop.thumbnail_size", "%dx%d", pane_thumbnail.width, pane_thumbnail.height)
		state_valuef(r, "panes.drop.rect", "%g,%g,%g,%g", ghost[0], ghost[1], ghost[2], ghost[3])
		if p, placed := place.?; placed {state_word(r, "panes.drop.place", p)} else {
			state_text(r, "panes.drop.place", "none")
		}
		state_value(r, "panes.drop.index", index)
		state_text(r, "panes.drop.target", target)
		state_value(r, "panes.drop.locked_place", locked_place)
		state_value(r, "panes.drop.wheel_depth", wheel_depth)
		state_value(r, "panes.drop.nest", nest)
		state_word(r, "panes.drag.span", span)
	}
}

// Pending → Ready, or → Failed when the window cannot be prepared, which `report` tells the user. Ready
// and Failed stay as they are.
tear_off_preview_ensure :: proc(app: ^App, a: ^Drag_Active, report: bool) -> ^Window {
	switch p in a.preview {
	case Preview_Ready:
		return window_find(app, p.window)
	case Preview_Failed:
		return nil
	}
	preview: ^Window
	message: string
	switch c in a.carry {
	case Pane_Carry:
		preview = pane_window_preview_create(app, c.source, c.node, c.span, c.place_id)
		message = "Could not prepare a new window. The pane was preserved."
	case Tab_Carry:
		preview = tab_window_preview_create(app, c.grabbed)
		message = "Could not prepare a new window. The tab was preserved."
	}
	if preview == nil {
		a.preview = Preview_Failed{}
		if report {notify(app, .Error, message)}
		return nil
	}
	a.preview = Preview_Ready{preview.id}
	return preview
}

// Ready → Pending, closing the preview. A failure stays latched.
tear_off_preview_discard :: proc(app: ^App, a: ^Drag_Active) {
	ready, ok := a.preview.(Preview_Ready)
	if !ok {return}
	a.preview = nil
	window_preview_discard(app, ready.window)
}

// Ready → committed: the preview moves to the pointer and takes the carried content, then names its new
// workspace. The content moves only once the window is on screen, so on failure nothing has moved and the
// preview is still the drag's to discard.
@(require_results)
tear_off_commit :: proc(app: ^App, w: ^Window, a: ^Drag_Active) -> bool {
	ready, ok := a.preview.(Preview_Ready)
	if !ok {return false}
	preview := window_find(app, ready.window)
	if preview == nil || !window_place_at_pointer(app, preview, w, a.pointer) {return false}
	moved := false
	switch c in a.carry {
	case Pane_Carry:
		moved = pane_to_window(app, w, c.source, c.node, preview.id, c.span, c.place_id)
	case Tab_Carry:
		moved = tabs_to_window(app, w, preview)
	}
	if !moved {return false}
	a.preview = nil
	workspace_name_begin(app, preview)
	return true
}
