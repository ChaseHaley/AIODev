package main

import "cosmos:render"
import "aio:views"
import "cosmos:ui"

// Where a window draws its tabs: the strip's bar or the rail's layout. The one value names the axis as well
// as its geometry, so drawing takes the space the window is in and never mixes the two. A place strip draws
// its own tabs, in place_strips.odin.
Tab_Space :: union {
	views.Tab_Bar,
	views.Rail_Layout,
}

// A place strip's tabs as they draw now, for the shared hit scan.
Place_Tab_Space :: struct {
	point:  Place_Strip_Point,
	state:  ^Place_Strip_State,
	lifted: bool,
}

// Every space a hit scan walks: a window's tab strip or rail, or a place strip.
Tab_Hit_Space :: union {
	views.Tab_Bar,
	views.Rail_Layout,
	Place_Tab_Space,
}

// The space's rectangle: the strip's bar or the rail's rows.
@(private)
tab_space_bounds :: proc(space: Tab_Space) -> render.Rect {
	switch s in space {
	case views.Tab_Bar: return {s.x, 0, s.width, s.height}
	case views.Rail_Layout: return s.list
	}
	return {}
}

// What a hit scan clips to: the bar, the rows or the place strip.
@(private)
tab_hit_bounds :: proc(space: Tab_Hit_Space) -> render.Rect {
	switch s in space {
	case views.Tab_Bar: return tab_space_bounds(s)
	case views.Rail_Layout: return tab_space_bounds(s)
	case Place_Tab_Space: return s.point.strip
	}
	return {}
}

@(private)
tab_hit_count :: proc(w: ^Window, space: Tab_Hit_Space) -> int {
	switch s in space {
	case views.Tab_Bar: return s.count
	case views.Rail_Layout: return w.workspace == nil ? 0 : len(w.workspace.tabs)
	case Place_Tab_Space: return s.point.bar.count
	}
	return 0
}

@(private)
tab_hit_rect :: proc(w: ^Window, space: Tab_Hit_Space, index: int) -> render.Rect {
	switch s in space {
	case views.Tab_Bar: return tab_strip_rect(w, s, index)
	case views.Rail_Layout: return rail_tab_rect(w, s, index)
	case Place_Tab_Space:
		bar := s.point.bar
		x := place_tab_x(s.state, bar, index, w.scale)
		return {x, bar.y, bar.tab_width, bar.height}
	}
	return {}
}

// Whether the tab at `index` rides above the rest, as the block of tabs a drag holds does.
@(private)
tab_hit_held :: proc(w: ^Window, space: Tab_Hit_Space, index: int) -> bool {
	switch s in space {
	case views.Tab_Bar, views.Rail_Layout:
		return tab_drag_active(w) && w.workspace.tabs[index].marked
	case Place_Tab_Space:
		return s.lifted && s.state != nil && index < len(s.state.marked) && s.state.marked[index]
	}
	return false
}

// Whether the space shows the tab at `index`: the strip and rail hide a folded group's tabs.
@(private)
tab_hit_shows :: proc(w: ^Window, space: Tab_Hit_Space, index: int) -> bool {
	switch _ in space {
	case views.Tab_Bar, views.Rail_Layout:
		return tab_shown(w.workspace, index)
	case Place_Tab_Space:
		return true
	}
	return false
}

// The tab whose room holds a point in `space`, dragged tabs above the rest: -1 for none or outside.
tab_hit_scan :: proc(w: ^Window, space: Tab_Hit_Space, x, y: f32) -> int {
	if !render.rect_contains(tab_hit_bounds(space), x, y) {return -1}
	count := tab_hit_count(w, space)
	for pass in 0 ..< 2 {
		for index := count - 1; index >= 0; index -= 1 {
			held := tab_hit_held(w, space, index)
			if held != (pass == 0) || !tab_hit_shows(w, space, index) {continue}
			if render.rect_contains(tab_hit_rect(w, space, index), x, y) {return index}
		}
	}
	return -1
}

// Draws run `run`'s chip in `space`: its tray and chip in the strip, its row in the rail.
@(private)
tab_space_chip_draw :: proc(app: ^App, w: ^Window, space: Tab_Space, run: Tab_Run) -> render.Build_Status {
	switch s in space {
	case views.Tab_Bar:
		return tab_chip_strip_draw(app, w, s, run, tab_chip_strip_rect(w, s, run))
	case views.Rail_Layout:
		return rail_chip_draw(app, w, s, run)
	}
	return .Ok
}

// Draws the gaps the tabs dragged on their own leave, on the tray of the group they would join.
@(private)
tab_space_gap_tray_draw :: proc(
	app: ^App,
	w: ^Window,
	layout: Tab_Layout,
	space: Tab_Space,
) -> render.Build_Status {
	_, carry := tab_drag_state(w)
	if carry == nil || carry.whole {return .Ok}
	switch s in space {
	case views.Tab_Bar:
		y, height := views.tab_tray_band(s.height, w.scale)
		for tab, i in w.workspace.tabs {
			if !tab.marked || i >= len(layout.places) {continue}
			color, ends := tab_tray_place(app, w, i)
			if color.a <= 0 {continue}
			x := s.x + layout.places[i].slot * s.tab_width + layout.places[i].offset * w.scale
			if views.tab_tray_draw(&w.list, {x, y, s.tab_width, height}, color, ends, .Rest, false,
				w.scale) != .None {return .Ok}
		}
	case views.Rail_Layout:
		inset := views.TAB_TRAY_INSET * w.scale
		for tab, i in w.workspace.tabs {
			if !tab.marked || i >= len(layout.places) {continue}
			color, ends := tab_tray_place(app, w, i)
			if color.a <= 0 {continue}
			row := views.rail_row_rect(s, 0)
			row.y += layout.places[i].slot * s.row_height
			slice := render.Rect{row.x - inset, row.y, row.width + 2 * inset, row.height}
			if views.tab_tray_draw(&w.list, slice, color, ends, .Rest, true, w.scale) != .None {return .Ok}
		}
	}
	return .Ok
}

// Narrows `clip` to where a folding run `run` gathers: sideways only in the strip, whose tabs stand the
// full bar height, and both ways in the rail, whose rows close into the chip's height.
@(private)
tab_space_fold_clip :: proc(
	app: ^App,
	w: ^Window,
	layout: Tab_Layout,
	space: Tab_Space,
	run: Tab_Run,
	clip: render.Rect,
) -> render.Rect {
	switch s in space {
	case views.Tab_Bar:
		shape := strip_fold_rect(app, w, s, layout, run)
		left := max(clip.x, shape.x)
		right := min(clip.x + clip.width, shape.x + shape.width)
		return {left, clip.y, max(0, right - left), clip.height}
	case views.Rail_Layout:
		shape := rail_fold_rect(app, w, s, run)
		left, top := max(clip.x, shape.x), max(clip.y, shape.y)
		right := min(clip.x + clip.width, shape.x + shape.width)
		bottom := min(clip.y + clip.height, shape.y + shape.height)
		return {left, top, max(0, right - left), max(0, bottom - top)}
	}
	return clip
}

// Draws tab `index` in `space`, `moving` when the rail's rows slide; the strip's tabs follow their own
// motions.
@(private)
tab_space_tab_draw :: proc(
	app: ^App,
	w: ^Window,
	space: Tab_Space,
	index: int,
	moving: bool,
) -> render.Build_Status {
	switch s in space {
	case views.Tab_Bar:
		tile, built := tab_tile(app, w, index)
		if built != .Ok {return built}
		control := tab_motion(w, index)
		return views.tab_draw(
			&w.list,
			&w.ui_text,
			app.theme,
			s,
			tab_strip_x(w, s, index),
			tile,
			control.hover.value,
			control.press.value,
			w.scale,
			w.pointer,
		)
	case views.Rail_Layout:
		return rail_row_draw(app, w, s, index, moving)
	}
	return .Ok
}

// Patches the band under a sliding row in the rail; the strip's tabs carry their own background.
@(private)
tab_space_slide_patch :: proc(app: ^App, w: ^Window, space: Tab_Space, index: int) {
	rail, ok := space.(views.Rail_Layout)
	if !ok {return}
	rail_tile_patch_draw(app, w, rail_tab_rect(w, rail, index))
}

// The clip a drag's foreground tabs take while one is pulled past the tabs' end, so pulled tabs ride over
// the New tab and profile buttons; none in the rail, and none while nothing is pulled.
@(private)
tab_space_pulled_clip :: proc(w: ^Window, space: Tab_Space) -> (clip: render.Rect, pulled: bool) {
	bar, strip := space.(views.Tab_Bar)
	if !strip || !tab_drag_active(w) {return}
	for tab, i in w.workspace.tabs {
		pulled ||= tab.marked && tab_strip_x(w, bar, i) + bar.tab_width > bar.end + w.scale
	}
	if !pulled {return}
	return {bar.x, 0, bar.end + 2 * bar.button_width - bar.x, bar.height}, true
}

// Draws a folding group's tray and chip over its tabs, gathering into the chip.
@(private)
tab_space_folding_chip_draw :: proc(
	app: ^App,
	w: ^Window,
	layout: Tab_Layout,
	space: Tab_Space,
	run: Tab_Run,
) -> render.Build_Status {
	switch s in space {
	case views.Tab_Bar:
		shape := strip_fold_rect(app, w, s, layout, run)
		color, state := tab_group_color(app, run.group), tab_group_state(w, run.group.id)
		views.tab_tray_fold_draw(&w.list, shape, color, state, w.fold.value, w.scale)
		return tab_chip_draw(app, w, run, strip_chip_rest_rect(w, s, layout, run), bare = true)
	case views.Rail_Layout:
		return rail_chip_draw(app, w, s, run)
	}
	return .Ok
}

// Draws `layout`'s group chips and tabs in `space`, in draw order: the rests' chips, the gaps tabs dragged
// on their own leave, the tabs in two passes with dragged tabs in front, the folding group's chip and the
// chips of groups being dragged. `pulled` tells whether a dragged tab rides past the tabs' end, and
// `moving` whether the rail's rows slide; the caller has pushed the space's base layer.
@(private)
tab_runs_draw :: proc(
	app: ^App,
	w: ^Window,
	layout: Tab_Layout,
	space: Tab_Space,
) -> (
	pulled, moving: bool,
	result: render.Build_Status,
) {
	base := tab_space_bounds(space)
	runs := layout.runs
	folding: Maybe(Tab_Run)
	for run in runs {
		if run.carried {continue}
		if run.group.id == w.folding {folding = run; continue}
		if result = tab_space_chip_draw(app, w, space, run); result != .Ok {return}
	}
	if result = tab_space_gap_tray_draw(app, w, layout, space); result != .Ok {return}
	dragging := tab_drag_active(w)
	moving = dragging
	if _, strip := space.(views.Tab_Bar); !strip {
		for position in w.tab_positions {moving ||= ui.motion_active(position)}
	}
	pulled_clip: render.Rect
	pulled_clip, pulled = tab_space_pulled_clip(w, space)
	for pass in 0 ..< (dragging ? 2 : 1) {
		foreground := pass == 1
		if foreground && pulled {
			if render.push_layer(&w.list, pulled_clip) != .None {continue}
		}
		for tab, index in w.workspace.tabs {
			if (dragging && tab.marked) != foreground {continue}
			clip, sliding := tab_fold_clip(app, w, index)
			if !tab_shown(w.workspace, index) && !sliding {continue}
			if run, gathering := folding.?; gathering && sliding {
				clip = tab_space_fold_clip(app, w, layout, space, run, clip)
			}
			if sliding {
				if render.push_layer(&w.list, clip) != .None {continue}
				tab_space_slide_patch(app, w, space, index)
			}
			if result = tab_space_tab_draw(app, w, space, index, moving && !sliding); result != .Ok {
				return
			}
			if sliding {_ = render.push_layer(&w.list, base)}
		}
		if foreground && pulled {_ = render.push_layer(&w.list, base)}
	}
	if run, gathering := folding.?; gathering {
		if result = tab_space_folding_chip_draw(app, w, layout, space, run); result != .Ok {return}
	}
	if dragging {
		for run in runs {
			if !run.carried {continue}
			if result = tab_space_chip_draw(app, w, space, run); result != .Ok {return}
		}
	}
	return
}
