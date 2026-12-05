package main

import "cosmos:input"
import "cosmos:render"
import "aio:settings"
import "aio:views"
import "cosmos:ui"

// settings is used only when AIO_CONTROL is set.
_ :: settings

// Horizontal tab-strip geometry and drawing. The strip shares the 40 DIP title bar with the
// workspace chip and the caption controls, so both the tab bar and the controls end read the same
// layout. Vertical mode uses the rail instead.
window_tab_bar :: proc(app: ^App, w: ^Window) -> views.Tab_Bar {
	bar := window_tab_bar_rest(app, w)
	// While a group folds the tabs' width and the strip's end ease with the tabs, so the tabs start from where
	// they were and New tab moves with them (WORK-454). They hold from the fold's first frame, before the
	// motions take their targets.
	if w.folding != 0 && w.strip_width.value > 0 {
		bar.tab_width = w.strip_width.value
		bar.end = w.strip_end.value
	}
	return bar
}

// The strip's usable width, from `left`, the workspace chip's end, to the native caption controls' clear
// margin, which stays empty so the title bar can be dragged.
strip_usable_width :: proc(w: ^Window, left: f32) -> f32 {
	return max(0, f32(w.width) - window_caption_reserve(w) - left)
}

// Where a pane dropped in the room after the strip's `bar` goes: a new tab. The room runs to the caption
// buttons, so it also takes the margin the strip leaves free for dragging the window.
@(require_results)
tab_drop_region :: proc(w: ^Window, bar: views.Tab_Bar) -> render.Rect {
	return views.tab_drop_region(bar, max(0, f32(w.width) - ui.CAPTION_WIDTH * w.scale - bar.x))
}

// The strip as the tabs will rest, with room for `incoming` tabs a drag offers, by default those it does.
window_tab_bar_rest :: proc(app: ^App, w: ^Window, incoming := -1) -> views.Tab_Bar {
	if w.workspace == nil {return {}}
	left := workspace_button_width(app, w)
	layout := tab_layout(w, app)
	return views.tab_bar_layout(
		left,
		strip_usable_width(w, left),
		w.scale,
		len(w.workspace.tabs),
		incoming < 0 ? w.tab_incoming.count : incoming,
		layout.slots,
		layout.chips * w.scale,
	)
}

tab_chevron_rect :: proc(app: ^App, w: ^Window) -> render.Rect {
	bar := window_tab_bar(app, w)
	button := window_tab_new_rect(app, w)
	return {button.x + button.width, 0, bar.button_width, bar.height}
}

tab_position :: proc(w: ^Window, index: int) -> f32 {
	return index >= 0 && index < len(w.tab_positions) ? w.tab_positions[index].value : f32(index)
}

// Where tab `index` draws in the strip, following its motion. While a group folds, the tabs' width eases
// with their places, and a place times a width would bow off a straight path, starting some tabs too far
// right; each tab instead goes straight from where it drew to where it rests, at the fold's pace.
tab_strip_x :: proc(w: ^Window, bar: views.Tab_Bar, index: int) -> f32 {
	width := w.strip_width
	if w.folding != 0 && width.value > 0 && ui.motion_active(width) && width.target != width.from &&
	   index >= 0 && index < len(w.tab_positions) && index < len(w.tab_offsets) {
		ends :: proc(m: ui.Motion) -> (from, to: f32) {
			if ui.motion_active(m) {return m.from, m.target}
			return m.value, m.value
		}
		slot_from, slot_to := ends(w.tab_positions[index])
		offset_from, offset_to := ends(w.tab_offsets[index])
		from := tab_strip_place_x(bar, slot_from, width.from, offset_from, w.scale)
		to := tab_strip_place_x(bar, slot_to, width.target, offset_to, w.scale)
		pace := (width.value - width.from) / (width.target - width.from)
		return from + (to - from) * pace
	}
	return tab_strip_motion_x(&w.tab_strip, bar, index, w.scale)
}

window_tab_rect :: proc(app: ^App, w: ^Window, index: int) -> render.Rect {
	return tab_strip_rect(w, window_tab_bar(app, w), index)
}

// Tab `index`'s rect in `bar`, so a caller holding the bar does not lay the strip out again.
tab_strip_rect :: proc(w: ^Window, bar: views.Tab_Bar, index: int) -> render.Rect {
	if index < 0 || index >= bar.count {return {}}
	return {tab_strip_x(w, bar, index), 0, bar.tab_width, bar.height}
}

window_tab_new_rect :: proc(app: ^App, w: ^Window) -> render.Rect {
	return views.tab_new_rect(window_tab_bar(app, w))
}

window_tab_close_rect :: proc(app: ^App, w: ^Window, index: int) -> render.Rect {
	return tab_strip_close_rect(w, window_tab_bar(app, w), index)
}

@(private = "file")
tab_strip_close_rect :: proc(w: ^Window, bar: views.Tab_Bar, index: int) -> render.Rect {
	if index < 0 || index >= bar.count {return {}}
	return views.tab_close_rect(bar, tab_strip_x(w, bar, index), w.scale)
}

window_tab_hit :: proc(app: ^App, w: ^Window, bar: views.Tab_Bar, x, y: f32) -> Tab_Chrome_Target {
	if !render.rect_contains(tab_space_bounds(bar), x, y) {return nil}
	if index := tab_hit_scan(w, bar, x, y); index >= 0 {
		return tab_chrome_tab(w, index)
	}
	for run in tab_layout(w, app).runs {
		chip := tab_chip_strip_rect(w, bar, run)
		if render.rect_contains(chip, x, y) {return Tab_Chrome_Group{run.group.id}}
	}
	if bar.count > 0 && render.rect_contains(views.tab_new_rect(bar), x, y) {return Tab_Chrome_New{}}
	return nil
}

window_tab_close_hit :: proc(app: ^App, w: ^Window, bar: views.Tab_Bar, x, y: f32) -> int {
	tab, ok := window_tab_hit(app, w, bar, x, y).(Tab_Chrome_Tab)
	if !ok {return -1}
	index := tab_index_by_id(w.workspace, tab.id)
	r := window_tab_close_rect(app, w, index)
	if r.width > 0 && render.rect_contains(r, x, y) {return index}
	return -1
}

strip_tab_interaction_hit :: proc(
	app: ^App,
	w: ^Window,
	x, y: f32,
	button: input.Mouse_Button,
) -> Tab_Interaction_Hit {
	bar := window_tab_bar(app, w)
	if y >= bar.height {return {}}
	chevron := tab_chevron_rect(app, w)
	if button == .Left && x >= chevron.x && x < chevron.x + chevron.width {
		return tab_target_hit(Tab_Chrome_Profiles{}, {x, chevron.y + chevron.height}, false)
	}
	target := window_tab_hit(app, w, bar, x, y)
	close := false
	if _, on_tab := target.(Tab_Chrome_Tab); on_tab {
		close = window_tab_close_hit(app, w, bar, x, y) >= 0
	}
	return tab_target_hit(target, {x, bar.height}, close)
}

// The rightmost point the title chrome claims before the native caption buttons start.
window_title_controls_end :: proc(app: ^App, w: ^Window) -> f32 {
	if window_linked(w) {return 0}
	left := workspace_button_width(app, w)
	if !w.tabs_horizontal {
		toggle := tab_orientation_button_rect(w)
		return max(left, toggle.x + toggle.width)
	}
	bar := window_tab_bar(app, w)
	return max(left, bar.end + 2 * bar.button_width)
}

@(private)
tab_control :: proc(w: ^Window, target: Tab_Chrome_Target) -> ui.Control_Motion {
	switch t in target {
	case Tab_Chrome_Tab:
		return tab_strip_control(&w.tab_strip, t.id)
	case Tab_Chrome_New: return w.new_tab_control
	case Tab_Chrome_Profiles: return w.profiles_control
	case Tab_Chrome_Group:
	}
	return {}
}

// The hover and press motion tab `index` of the window's workspace draws with in the strip.
tab_motion :: proc(w: ^Window, index: int) -> ui.Control_Motion {
	if index < 0 || index >= len(w.workspace.tabs) {return {}}
	return tab_control(w, tab_chrome_tab(w, index))
}

window_tab_strip_draw :: proc(app: ^App, w: ^Window) -> render.Build_Status {
	bar := window_tab_bar(app, w)
	if bar.count == 0 {return .Ok}
	layout := tab_layout(w, app)
	if render.push_layer(&w.list, {bar.x, 0, bar.width, bar.height}) != .None {return .Ok}
	pulled, _, built := tab_runs_draw(app, w, layout, bar)
	if built != .Ok {return built}
	if render.push_layer(&w.list, {0, 0, f32(w.width), bar.height}) == .None {
		at: Maybe(f32)
		if tab_drag_active(w) || tab_strip_moving(&w.tab_strip) {
			at = tab_strip_x(w, bar, w.workspace.selected)
		}
		hover := tab_motion(w, w.workspace.selected).hover.value
		drawn := tab_strip_underline_draw(&w.list, app.theme, bar, &w.tab_strip, at, hover, w.scale)
		if drawn != .None {return .Ok}
	}
	drop, placed := pane_drag_destination(w).(Pane_Drop)
	if (placed && drop.place == .New_Tab) || w.tab_incoming.count > 0 || pulled {return .Ok}
	new_tab := tab_control(w, Tab_Chrome_New{})
	if result := views.tab_new_draw(
		&w.list,
		app.theme,
		bar,
		new_tab.hover.value,
		new_tab.press.value,
		w.scale,
		w.pointer,
	); result != .Ok {return result}
	chevron := tab_chevron_rect(app, w)
	if render.push_layer(&w.list, chevron) != .None {return .Ok}
	control := tab_control(w, Tab_Chrome_Profiles{})
	_ = ui.icon_button_draw(
		&w.list,
		app.theme,
		views.tab_tile_rect(bar, chevron.x, chevron.width, 0, w.scale),
		.Chevron_Down,
		control.hover.value,
		control.press.value,
		w.scale,
		w.pointer,
		ui.ICON_INDICATOR,
	)
	return .Ok
}

when AIO_CONTROL {
	tab_strip_state_report :: proc(r: ^State_Report, app: ^App, w: ^Window) {
		bar := window_tab_bar(app, w)
		@(static, rodata)
		names := settings.TABS_ORIENTATION_NAME
		orientation: settings.Tabs_Orientation = w.tabs_horizontal ? .Horizontal : .Vertical
		state_text(r, "tabs.orientation", names[orientation])
		// How far the tabs have gone over to the strip while the orientation changes: 0 rail, 1 strip.
		state_valuef(r, "tabs.flip", "%g", w.flip.value)
		state_valuef(r, "tabs.width", "%g", bar.tab_width)
		state_valuef(r, "tabs.x", "%g", bar.x)
		state_valuef(r, "tabs.height", "%g", bar.height)
		state_rect(r, "tabs.new_tab", window_tab_new_rect(app, w))
		state_rect(r, "tabs.chevron", tab_chevron_rect(app, w))
	}
}
