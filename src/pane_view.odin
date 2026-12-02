package main

import "aio:layout"
import "cosmos:platform"
import "cosmos:ui"
import "core:time"

// The window's half of layout.PANE_VIEW_TRANSITIONS. Each tab owns its view, tree.fill and the zooms of
// its tiling and floats, and keeps it while other tabs show; only pane_view_apply changes it. A view acts
// on the focused pane's container, tiled or floating. The window applies the view of the tab it shows:
// w.pane_fill is the fill it lays out with, which pane_view_sync takes from that tab at every layout, so it
// differs from the tab's only between a tab change and the layout that follows.

// The tab's view as its tiling holds it, which is the window's fill whatever pane it shows. The shown tree
// is nil only for the moment a window has lost its last tab.
pane_view_current :: proc(w: ^Window) -> layout.Pane_View {
	tree := window_tree(w)
	if tree == nil {return .Split}
	return layout.pane_view_of(tree.fill, tree.zoom)
}

// How much of the tiling the window shows: every pane, the focused pane's place, or the focused pane
// alone, which is also all it shows beside a filling floating pane.
pane_view_shows :: proc(w: ^Window) -> layout.Pane_Zoom {
	return layout.pane_view_shows(pane_view_current(w))
}

// What the window's view shows of the tiling: its root, the focused pane's place or the focused pane;
// INVALID_NODE without a tree.
pane_view_unit :: proc(w: ^Window) -> layout.Node_Id {
	tree := window_tree(w)
	if tree == nil {return layout.INVALID_NODE}
	return layout.zoomed_root(tree, pane_view_shows(w))
}

// Whether the tiling shows one pane alone: the focused pane, filling or zoomed, or a place of one zoomed;
// or nothing beside a filling floating pane.
pane_view_solo :: proc(w: ^Window) -> bool {
	if pane_view_shows(w) == .None {return false}
	_, is_pane := layout.pane_content(window_tree(w), pane_view_unit(w))
	return is_pane
}

pane_fill_active :: proc(w: ^Window) -> bool {
	return w.pane_fill != .None
}

window_title_height :: proc(w: ^Window) -> f32 {
	return window_title_height_in(w, w.pane_fill)
}

// The title bar space the window reserves under `fill`; Screen fills the monitor without it.
window_title_height_in :: proc(w: ^Window, fill: layout.Pane_Fill) -> f32 {
	if fill == .Screen {return 0}
	return ui.TITLE_BAR_HEIGHT * w.scale
}

// The owner chose a view for the focused pane. The window follows at once, unless the operating system
// refused, and the pane eases there above everything else, growing over the window or shrinking back off
// it; a tiled pane in a place with tabs takes the place's strip and its other panes with it.
pane_view_toggle :: proc(app: ^App, w: ^Window, event: layout.Pane_View_Event) {
	tree := window_tree(w)
	node := tree.focus
	before_place := !layout.is_floating(tree, node) ? layout.zoomed_root(tree, .Place) : layout.INVALID_NODE
	if !pane_view_apply(app, w, node, event) {return}
	content, _ := layout.pane_content(tree, node)
	place: u64
	if !layout.is_floating(tree, node) && layout.has_place(tree, node) {
		after_place := layout.zoomed_root(tree, .Place)
		raised := layout.stack_root(tree, node)
		if layout.is_place(tree, after_place) {
			raised = after_place
		} else if layout.is_place(tree, before_place) {
			raised = before_place
		}
		place = pane_motion_place_key(tree, raised)
	}
	pane_motion_arm(w, .View, content, place)
	window_relayout(app, w)
}

// Zooms directly onto `place_node` (anchored outer-place zoom from its strip menu, D-116).
pane_view_zoom_place_apply :: proc(app: ^App, w: ^Window, place_node: layout.Node_Id) -> bool {
	tree := window_tree(w)
	if tree == nil || !layout.is_place(tree, place_node) {return false}
	if !pane_fill_set(app, w, .None) {return false}
	if !layout.pane_view_zoom_place(tree, place_node) {return false}
	divider_cancel(w)
	content, _ := layout.pane_content(tree, tree.focus)
	place: u64
	if !layout.is_floating(tree, place_node) {
		place = pane_motion_place_key(tree, place_node)
	}
	pane_motion_arm(w, .View, content, place)
	window_relayout(app, w)
	return true
}

// A Zoom press under pane.zoom_style Double_Press: when, and on which pane.
Zoom_Press :: struct {
	at:      time.Tick,
	content: layout.Content,
}

// The event a Zoom press on `node` sends under pane.zoom_style (WORK-710). Outside every place Zoom shows the
// pane, as its own place, and in a place that is all its container shows, the pane alone. In any other
// place, Buttons shows the pane alone (the place's strip has its own Zoom button), and Double_Press shows
// the place, or the pane alone when this is the same pane's second press within a double click's time.
pane_zoom_event :: proc(app: ^App, w: ^Window, node: layout.Node_Id) -> layout.Pane_View_Event {
	tree := window_tree(w)
	if tree == nil || !layout.has_place(tree, node) {return .Toggle_Zoom_Place}
	if layout.zoom_place(tree, node) == layout.INVALID_NODE || app.settings.pane.zoom_style == .Buttons {
		return .Toggle_Zoom_Pane
	}
	press := w.zoom_press
	content, _ := layout.pane_content(tree, node)
	doubled :=
		press.at != {} &&
		press.content == content &&
		time.tick_since(press.at) <= time.Duration(ui.DOUBLE_CLICK_NS)
	return doubled ? .Show_Pane : .Toggle_Zoom_Place
}

// Zoom on the focused pane (pane.zoom, the pane header's Zoom button). Under Double_Press, a press that
// shows the place or leaves it is remembered, so a quick second press shows the pane alone. A press that
// leaves the pane alone is not, so a quick press after it shows the place again; nor is the second press,
// so a third starts again.
pane_zoom_press :: proc(app: ^App, w: ^Window) {
	tree := window_tree(w)
	if tree == nil {return}
	event := pane_zoom_event(app, w, tree.focus)
	_, zoom := layout.pane_view_parts(layout.pane_view_at(tree, tree.focus))
	w.zoom_press = {}
	if event == .Toggle_Zoom_Place && zoom != .Pane && app.settings.pane.zoom_style == .Double_Press {
		content, _ := layout.pane_content(tree, tree.focus)
		w.zoom_press = {time.tick_now(), content}
	}
	pane_view_toggle(app, w, event)
}

// Zoom tab area (pane.zoom_area) on the focused pane's place: shows it, or the split view when it shows
// already. Nothing outside every place, or in a place that is all its container shows.
pane_zoom_area :: proc(app: ^App, w: ^Window) {
	tree := window_tree(w)
	if tree == nil {return}
	if place := layout.zoom_place(tree, tree.focus); place != layout.INVALID_NODE {
		_ = pane_view_toggle_place(app, w, place)
	}
}

// The Zoom button of a place's strip: shows the place at `place_node` zoomed, or the split view when it
// shows so already. Focus moves into the place first, as the view acts on the focused pane's container.
pane_view_toggle_place :: proc(app: ^App, w: ^Window, place_node: layout.Node_Id) -> bool {
	tree := window_tree(w)
	if tree == nil || !layout.is_place(tree, place_node) {return false}
	if !layout.place_holds(tree, place_node, tree.focus) {pane_focus(app, w, layout.tab_pane(tree, place_node))}
	if !layout.pane_view_place_zoomed(tree, place_node) {return pane_view_zoom_place_apply(app, w, place_node)}
	pane_view_toggle(app, w, .Toggle_Zoom_Place)
	return true
}

// Runs at the top of every layout, which every change to a shown tree reaches, so no caller can forget
// to end a view. A tab changed while hidden ends its view when it is next shown. A window showing another
// tab takes that tab's view.
pane_view_sync :: proc(app: ^App, w: ^Window) {
	tree := window_tree(w)
	if tree == nil {return}
	if tree.panes_changed {_ = pane_view_apply(app, w, layout.focus_tiled(tree), tree.panes_event)}
	if tree.fill == w.pane_fill || pane_fill_set(app, w, tree.fill) {return}
	// The window stayed in or out of full screen, so the tab takes the fill the window can give it.
	tree.fill = w.pane_fill == .Screen ? .Screen : .None
	w.pane_fill = tree.fill
}

// The operating system goes first, so a refusal leaves every part of the view as it was. The tab's panes
// changing ends the fill whichever container held it, since layout hands such a fill to the tiling.
@(private = "file", require_results)
pane_view_apply :: proc(
	app: ^App,
	w: ^Window,
	node: layout.Node_Id,
	event: layout.Pane_View_Event,
) -> bool {
	tree := window_tree(w)
	tree.panes_changed = false
	from := layout.pane_view_at(tree, node)
	to, fill := layout.pane_view_next(tree, node, event)
	if to == from {return false}
	if !pane_fill_set(app, w, fill) {return false}
	layout.pane_view_set(tree, node, to)
	divider_cancel(w)
	return true
}

// Lays the window out with `fill`, going full screen or back first when it must. The panes' next motion
// starts from where they were on the screen, as the window's client area moves with it.
@(private = "file", require_results)
pane_fill_set :: proc(app: ^App, w: ^Window, fill: layout.Pane_Fill) -> bool {
	if (fill == .Screen) != (w.pane_fill == .Screen) {
		x, y, before := platform.window_to_screen(&app.platform, w.id, 0, 0)
		if platform.window_set_screen(&app.platform, w.id, fill == .Screen) != .None {
			notify(app, .Error, "Could not change the window to full screen.")
			return false
		}
		moved_x, moved_y, after := platform.window_to_screen(&app.platform, w.id, 0, 0)
		if before == .None && after == .None {pane_motion_shift(w, {f32(x - moved_x), f32(y - moved_y)})}
	}
	w.pane_fill = fill
	return true
}
