package main

import "cosmos:platform"
import "cosmos:render"
import "aio:views"
import "core:log"
import "cosmos:ui"

// One tab strip's interaction and motion, shared by the title bar's strip (the window's workspace tabs) and
// every place's strip (D-112), which lay out and draw with views.Tab_Bar and views.tab_draw. Each owner
// adapts its tabs to it: the workspace's by tab id (tab_presentation.odin, tab_strip.odin), a place's by
// the content of the pane each tab focuses (place_strips.odin), which survives the layout renumbering its
// nodes. `Key` is that identity.
//
// Hover and press motion follows a tab by its key wherever it moves; each tab's place in slots and its
// offset in DIPs are by index, kept aligned with the owner's tab order, and ease to where the tab rests
// (D-069) unless a drag holds them; the underline slides to the selected tab; and a Close press is held by
// the key of the tab it was on.
Tab_Strip_Motion :: struct($Key: typeid) {
	// The motion of each tab hovered or pressed, or easing back to rest after it, in no particular order. A
	// tab at rest has no entry.
	tab_controls:         [dynamic]Tab_Control(Key),
	// Each tab's place in slots: strip tab widths, or rail rows.
	tab_positions:        [dynamic]ui.Motion,
	// Each tab's strip offset in DIPs, for the group chips before it.
	tab_offsets:          [dynamic]ui.Motion,
	tab_underline:        ui.Motion,
	// The underline's strip offset in DIPs, as tab_offsets.
	tab_underline_offset: ui.Motion,
	new_tab_control:      ui.Control_Motion,
	tab_close_armed:      ui.Armed(Key),
}

// A tab's hover and press motion in the strip, by the tab's key, so it stays with the tab wherever the tab
// moves.
Tab_Control :: struct($Key: typeid) {
	id:      Key,
	control: ui.Control_Motion,
}

tab_strip_motion_init :: proc(m: ^Tab_Strip_Motion($Key)) {
	m.tab_controls = make([dynamic]Tab_Control(Key))
	m.tab_positions = make([dynamic]ui.Motion)
	m.tab_offsets = make([dynamic]ui.Motion)
}

tab_strip_motion_destroy :: proc(m: ^Tab_Strip_Motion($Key)) {
	delete(m.tab_controls)
	delete(m.tab_positions)
	delete(m.tab_offsets)
	m^ = {}
}

// Forgets every tab's motion and New tab's, keeping the storage for the tabs to come.
tab_strip_motion_clear :: proc(m: ^Tab_Strip_Motion($Key)) {
	clear(&m.tab_controls)
	clear(&m.tab_positions)
	clear(&m.tab_offsets)
	m.new_tab_control = {}
}

// Grows or shrinks the position arrays to the tab count. Only entries beyond the previous length start at
// their own index, so reordering and resizing keep an animating position on its tab.
@(require_results)
tab_strip_resize :: proc(m: ^Tab_Strip_Motion($Key), tab_count: int) -> bool {
	appended := len(m.tab_positions)
	if resize(&m.tab_positions, tab_count) != nil {return false}
	if resize(&m.tab_offsets, tab_count) != nil {return false}
	for &position, i in m.tab_positions {
		if i < appended {continue}
		position.value, position.target = f32(i), f32(i)
		m.tab_offsets[i] = {}
	}
	return true
}

@(require_results)
tab_strip_reserve :: proc(m: ^Tab_Strip_Motion($Key), tab_count: int) -> bool {
	return reserve(&m.tab_positions, tab_count) == nil && reserve(&m.tab_offsets, tab_count) == nil
}

// Tabs arriving at `at` start settled in the gap opened for them, while the tabs after it keep their motion.
// Capacity was reserved. A strip yet to lay out has nothing to shift; its next relayout sizes the arrays.
tab_strip_insert :: proc(m: ^Tab_Strip_Motion($Key), at, count: int) {
	if at > len(m.tab_positions) {return}
	for i in 0 ..< count {
		place := f32(at + i)
		inject_at(&m.tab_positions, at + i, ui.Motion{value = place, target = place})
		offset := at + i > 0 ? m.tab_offsets[at + i - 1] : ui.Motion{}
		inject_at(&m.tab_offsets, at + i, ui.Motion{value = offset.value, target = offset.target})
	}
}

// Moves the position values with the tab, keeping every motion field they already have. Hover and press
// motion follow the tab by key and need no move.
tab_strip_move :: proc(m: ^Tab_Strip_Motion($Key), from, to: int) {
	if from == to || from < 0 || to < 0 {return}
	if from >= len(m.tab_positions) || to >= len(m.tab_positions) {return}
	if from >= len(m.tab_offsets) || to >= len(m.tab_offsets) {return}
	position := m.tab_positions[from]
	offset := m.tab_offsets[from]
	ordered_remove(&m.tab_positions, from)
	ordered_remove(&m.tab_offsets, from)
	inject_at(&m.tab_positions, to, position)
	inject_at(&m.tab_offsets, to, offset)
}

// Removes the position values for a closed tab. Its hover motion, keyed by key, eases out on its own.
tab_strip_remove :: proc(m: ^Tab_Strip_Motion($Key), index: int) {
	if index < 0 {return}
	if index < len(m.tab_positions) {ordered_remove(&m.tab_positions, index)}
	if index < len(m.tab_offsets) {ordered_remove(&m.tab_offsets, index)}
}

// The motion tab `key` draws its hover and press with, or nil while it rests.
tab_strip_control_find :: proc(m: ^Tab_Strip_Motion($Key), key: Key) -> ^Tab_Control(Key) {
	for &entry in m.tab_controls {if entry.id == key {return &entry}}
	return nil
}

// The hover and press tab `key` draws with.
tab_strip_control :: proc(m: ^Tab_Strip_Motion($Key), key: Key) -> ui.Control_Motion {
	if entry := tab_strip_control_find(m, key); entry != nil {return entry.control}
	return {}
}

// Eases each tab's hover and press by the tab's key: the tab under the pointer, `hovered`, hovers, and draws
// pressed while a press is held. The hovered tab gains an entry, and an entry goes once its motion rests at
// zero, so a tab that closed or left the strip takes its entry with it.
tab_strip_controls_update :: proc(
	m: ^Tab_Strip_Motion($Key),
	hovered: Maybe(Key),
	pressed, enabled: bool,
	frame: ui.Frame_Time,
) -> bool {
	if key, on_tab := hovered.?; on_tab && tab_strip_control_find(m, key) == nil {
		if _, err := append(&m.tab_controls, Tab_Control(Key){id = key}); err != nil {
			log.error("adding a tab's hover motion failed")
		}
	}
	changed := false
	#reverse for &entry, i in m.tab_controls {
		over := hovered == entry.id
		changed = ui.control_update(&entry.control, over, over && pressed, enabled, frame) || changed
		c := entry.control
		at_rest := !ui.control_active(c) && c.hover.value == 0 && c.press.value == 0
		if at_rest {unordered_remove(&m.tab_controls, i)}
	}
	return changed
}

// Eases tab `index` to `slot` and `offset` DIPs past it unless the pointer holds it, `held`, and advances
// its motion. True while it moves.
tab_strip_position_animate :: proc(
	m: ^Tab_Strip_Motion($Key),
	index: int,
	slot, offset: f32,
	held, animate: bool,
	frame: ui.Frame_Time,
) -> bool {
	position, shift := &m.tab_positions[index], &m.tab_offsets[index]
	if !held {
		ui.motion_target(position, slot, ui.REORDER_DURATION, .Decelerate, animate)
		ui.motion_target(shift, offset, ui.REORDER_DURATION, .Decelerate, animate)
	}
	moved := ui.motion_update(position, frame)
	return ui.motion_update(shift, frame) || moved
}

// Puts tab `index` where the pointer holds it, `slot` slots in, at once.
tab_strip_follow :: proc(m: ^Tab_Strip_Motion($Key), index: int, slot: f32) {
	if index < len(m.tab_positions) {ui.motion_target(&m.tab_positions[index], slot, 0, .Linear, false)}
	if index < len(m.tab_offsets) {ui.motion_target(&m.tab_offsets[index], 0, 0, .Linear, false)}
}

// Slides the underline toward the selected tab's `slot` and `offset`.
tab_strip_underline_aim :: proc(m: ^Tab_Strip_Motion($Key), slot, offset: f32, animate: bool) {
	ui.motion_target(&m.tab_underline, slot, ui.REORDER_DURATION, .Decelerate, animate)
	ui.motion_target(&m.tab_underline_offset, offset, ui.REORDER_DURATION, .Decelerate, animate)
}

tab_strip_motion_animating :: proc(m: ^Tab_Strip_Motion($Key)) -> bool {
	if ui.motion_active(m.tab_underline) || ui.motion_active(m.tab_underline_offset) {return true}
	for entry in m.tab_controls {if ui.control_active(entry.control) {return true}}
	if ui.control_active(m.new_tab_control) {return true}
	for position in m.tab_positions {if ui.motion_active(position) {return true}}
	for offset in m.tab_offsets {if ui.motion_active(offset) {return true}}
	return false
}

// Whether any tab is still on its way to its slot.
tab_strip_moving :: proc(m: ^Tab_Strip_Motion($Key)) -> bool {
	for motion in m.tab_positions {if ui.motion_active(motion) {return true}}
	return false
}

// Where a tab `slot` places in, `offset` DIPs past it, draws in `bar`, at `width` per slot.
tab_strip_place_x :: proc(bar: views.Tab_Bar, slot, width, offset, scale: f32) -> f32 {
	return bar.x + slot * width + offset * scale
}

// Where tab `index` draws in `bar`, following its motion.
tab_strip_motion_x :: proc(m: ^Tab_Strip_Motion($Key), bar: views.Tab_Bar, index: int, scale: f32) -> f32 {
	slot := index >= 0 && index < len(m.tab_positions) ? m.tab_positions[index].value : f32(index)
	offset := index >= 0 && index < len(m.tab_offsets) ? m.tab_offsets[index].value : 0
	return tab_strip_place_x(bar, slot, bar.tab_width, offset, scale)
}

// Draws the selected tab's underline: sliding to its slot, or under it at `x` while tabs move, raised with
// its hover.
tab_strip_underline_draw :: proc(
	list: ^render.Draw_List,
	theme: views.Theme,
	bar: views.Tab_Bar,
	m: ^Tab_Strip_Motion($Key),
	x: Maybe(f32),
	hover, scale: f32,
) -> render.Error {
	at := x.? or_else bar.x + m.tab_underline.value * bar.tab_width + m.tab_underline_offset.value * scale
	// The selected tab rises with its hover, so its underline rises with it.
	lift := ui.hover_lift_at(theme, hover, scale)
	underline := views.tab_underline_rect(bar, at, lift, scale)
	color := theme.tab_indicator
	return render.push_rect(list, {rect = underline, color = color, radius = ui.pill_radius(underline)})
}

// The pointer over a strip: a hand over a control whose click changes something, which is every tab but
// the selected one, already shown, and every button; the arrow elsewhere.
tab_strip_pointer :: proc(on_tab, selected, on_button: bool) -> platform.Cursor_Shape {
	return on_button || (on_tab && !selected) ? .Hand : .Arrow
}
