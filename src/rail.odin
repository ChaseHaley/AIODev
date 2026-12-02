package main

import "cosmos:input"
import "aio:layout"
import "cosmos:render"
import "aio:views"
import "core:time"
import "cosmos:ui"

// The rail's presentation in vertical tab view; nil is Hidden. A docked rail takes pane space; an
// overlay slides over the panes and is removed when its closing slide ends. Only this file writes it.
//
// The automatic policy is Window.rail_wide: the window is wide enough to dock. A manual toggle
// survives resizes on the same side of that threshold; crossing it returns to automatic, so a docked
// rail docks again when the window widens and a narrow window hides it again.
Rail_Presentation :: union {
	Rail_Docked,
	Rail_Overlay,
}

Rail_Docked :: struct {}

// The slide targets 1 while Opening or Open and 0 while Closing.
Rail_Overlay :: struct {
	slide: ui.Motion,
}

Rail_Overlay_Phase :: enum {
	Opening,
	Open,
	Closing,
}

// A window's vertical tab rail, which Window embeds: its presentation, whether the window is wide enough
// to dock it, its list's scroll, the width a rail-edge drag chose (0 for none) and tabs.rail_width, the
// width a double-click on the rail edge returns to. The scroll glides where the wheel or the scrollbar's
// track sends it, and the scrollbar keeps its hover and held thumb (rail_scroll.odin).
Rail_State :: struct {
	rail:               Rail_Presentation,
	rail_wide:          bool,
	rail_scroll:        f32,
	rail_glide:         ui.Motion,
	rail_bar_hover:     bool,
	rail_bar_drag:      ui.Scroll_Drag,
	rail_width:         f32,
	rail_default_width: f32,
}

@(private = "file")
RAIL_SLIDE :: 140 * time.Millisecond

rail_auto_at :: proc(width: i32, scale: f32) -> bool {
	return f32(width) >= views.RAIL_DOCK_MIN_WIDTH * scale
}

rail_adaptive_update :: proc(w: ^Window) {
	if w.tabs_horizontal {return}
	wide := rail_auto_at(w.width, w.scale)
	if wide == w.rail_wide {return}
	rail_auto_reset(w)
}

// Automatic presentation: docked when wide and hidden when narrow. Nothing of the previous
// presentation survives, so a docked rail hidden by a crossing cannot linger as an overlay.
rail_auto_reset :: proc(w: ^Window) {
	rail_resize_cancel(w)
	w.rail_wide = rail_auto_at(w.width, w.scale)
	if w.rail_wide {w.rail = Rail_Docked{}} else {w.rail = nil}
}

rail_overlay_phase :: proc(w: ^Window) -> (Rail_Overlay_Phase, bool) {
	overlay, ok := w.rail.(Rail_Overlay)
	if !ok {return {}, false}
	if overlay.slide.target == 0 {return .Closing, true}
	return ui.motion_active(overlay.slide) ? .Opening : .Open, true
}

when AIO_CONTROL {
	// The rail's verification keys, read without storing the scroll clamp the layout applies.
	rail_state_report :: proc(r: ^State_Report, w: ^Window) {
		// How far the rail is out: 1 docked, 0 hidden, and the slide's position for an overlay.
		slide: f32
		switch rail in w.rail {
		case Rail_Docked: slide = 1
		case Rail_Overlay: slide = rail.slide.value
		}
		toggle := tab_orientation_button_rect(w)
		state_value(r, "rail.visible", rail_visible(w))
		state_value(r, "rail.docked", rail_docked(w))
		state_rect(r, "rail.rect", rail_area(w))
		state_rect(r, "rail.resize", rail_resize_rect(w))
		state_value(r, "rail.resizing", rail_resizing(w))
		state_value(r, "rail.overlay", rail_overlay(w))
		state_valuef(r, "rail.scroll", "%g", w.rail_scroll)
		state_valuef(r, "rail.slide", "%g", slide)
		state_value(r, "rail.rows", rail_row_count(w))
		state_valuef(r, "rail.row.height", "%g", views.RAIL_ROW_HEIGHT * w.scale)
		// rail.toggle is the published name of the orientation button the tab strip also reports.
		state_rect(r, "rail.toggle", toggle)
		state_rect(r, "tabs.orientation_button", toggle)
		layout, ok := rail_layout_query(w)
		state_rect(r, "rail.new_tab", ok ? views.rail_new_tab_tile(layout) : render.Rect{})
		state_rect(r, "rail.profile", ok ? views.rail_profile_rect(layout) : render.Rect{})
		bar, bar_shown := rail_scrollbar(w)
		state_rect(r, "rail.scrollbar", bar_shown ? bar.track : render.Rect{})
		state_rect(r, "rail.scrollbar.thumb", bar_shown ? bar.thumb : render.Rect{})
		if !ok {return}
		places := tab_layout(nil, w, false).places
		for tab, i in w.workspace.tabs {
			n := i + 1
			row := i < len(places) ? int(places[i].slot) : i
			state_text(r, state_key("rail.row.%d.kind", n), "tab")
			state_text(r, state_key("rail.row.%d.title", n), tab.title)
			state_rect(r, state_key("rail.row.%d.rect", n), views.rail_row_rect(layout, row))
			state_value(r, state_key("rail.row.%d.selected", n), i == w.workspace.selected)
			state_value(r, state_key("rail.row.%d.marked", n), tab.marked)
			state_value(r, state_key("rail.row.%d.workspace", n), w.workspace.id)
			state_value(r, state_key("rail.row.%d.tab", n), n)
		}
	}

	// tab.N's rail row index (-1 on a tab strip), row and close button, as rail_tab_rect,
	// rail_tab_close_rect and the drawer place them, mid-reorder included.
	rail_tab_report_rects :: proc(w: ^Window, tab: int) -> (index: int, row, close: render.Rect) {
		layout, ok := rail_layout_query(w)
		index = w.tabs_horizontal ? -1 : tab
		if ok && tab >= 0 && tab < rail_tab_count(w) {row = rail_tab_rect(w, layout, tab)}
		return index, row, rail_tab_close_rect(w, layout, index)
	}
}

rail_sliding :: proc(w: ^Window) -> bool {
	overlay, ok := w.rail.(Rail_Overlay)
	return ok && ui.motion_active(overlay.slide)
}

// Advances the overlay slide; a finished closing slide hides the rail.
rail_slide_update :: proc(w: ^Window, frame: ui.Frame_Time) -> bool {
	overlay, ok := &w.rail.(Rail_Overlay)
	if !ok {return false}
	changed := ui.motion_update(&overlay.slide, frame)
	rail_overlay_settle(w)
	return changed
}

@(private = "file")
rail_overlay_settle :: proc(w: ^Window) {
	overlay, ok := w.rail.(Rail_Overlay)
	if ok && overlay.slide.target == 0 && !ui.motion_active(overlay.slide) {w.rail = nil}
}

@(private = "file")
rail_overlay_slide :: proc(app: ^App, w: ^Window, target: f32) {
	if _, ok := w.rail.(Rail_Overlay); !ok {w.rail = Rail_Overlay{}}
	overlay := &w.rail.(Rail_Overlay)
	ui.motion_target(&overlay.slide, target, RAIL_SLIDE, .Decelerate, app.animations)
	rail_overlay_settle(w)
}

rail_visible :: proc(w: ^Window) -> bool {
	return rail_visible_in(w, w.pane_fill)
}

// Whether the rail shows when the window's pane fill is `fill`; a filling pane covers it.
rail_visible_in :: proc(w: ^Window, fill: layout.Pane_Fill) -> bool {
	if w.tabs_horizontal || fill != .None {return false}
	phase, overlay := rail_overlay_phase(w)
	return overlay ? phase != .Closing : w.rail != nil
}

rail_docked :: proc(w: ^Window) -> bool {
	return rail_docked_in(w, w.pane_fill)
}

rail_docked_in :: proc(w: ^Window, fill: layout.Pane_Fill) -> bool {
	_, docked := w.rail.(Rail_Docked)
	return docked && rail_visible_in(w, fill)
}

rail_overlay :: proc(w: ^Window) -> bool {
	_, overlay := w.rail.(Rail_Overlay)
	return overlay && rail_visible(w)
}

rail_area :: proc(w: ^Window) -> render.Rect {
	return {
		w.dock_left_width,
		ui.TITLE_BAR_HEIGHT * w.scale,
		rail_width_pixels(w),
		max(0, f32(w.height) - ui.TITLE_BAR_HEIGHT * w.scale),
	}
}

rail_width_pixels :: proc(w: ^Window) -> f32 {
	width := w.rail_width > 0 ? w.rail_width : w.rail_default_width
	return views.rail_pixel_width(w.scale, width > 0 ? width : views.RAIL_WIDTH, f32(w.width))
}

when AIO_CONTROL {
	// DIVIDER_GRAB either side of the rail's right side, where a press starts resizing it, as verify reports
	// it; divider_hits finds the same band from the rail's dock edge.
	rail_resize_rect :: proc(w: ^Window) -> render.Rect {
		if w.phase == .Preparing || !rail_visible(w) {return {}}
		area := rail_area(w)
		grab := DIVIDER_GRAB * w.scale
		return {area.x + area.width - grab, area.y, 2 * grab, area.height}
	}
}

rail_resize_cancel :: proc(w: ^Window) {
	if !rail_resizing(w) {return}
	gesture_cancel_button(w, .Left)
	divider_cancel(w)
}

// The rail shows the tabs of the window's workspace in tab order, and each tab group's chip in a row above
// its tabs. A folded group's tabs take no row.
rail_tab_count :: proc(w: ^Window) -> int {
	return w.tabs_horizontal || w.workspace == nil ? 0 : len(w.workspace.tabs)
}

rail_row_count :: proc(w: ^Window) -> int {
	return rail_tab_count(w) == 0 ? 0 : tab_layout(nil, w, false).slots
}

// The rail's layout with its scroll clamped to the rows, stored so later readers start from it.
@(require_results)
rail_current_layout :: proc(w: ^Window) -> (layout: views.Rail_Layout, ok: bool) {
	layout, ok = rail_layout_query(w)
	if ok {w.rail_scroll = layout.scroll}
	return
}

// The rail's layout with its scroll clamped to the rows, leaving the window unchanged. While a group folds,
// the rows' end and the footer below them ease with the rows (WORK-454), held from the fold's first frame.
@(require_results)
rail_layout_query :: proc(w: ^Window) -> (layout: views.Rail_Layout, ok: bool) {
	layout, ok = rail_layout_rest(w)
	if ok && w.folding != 0 && w.rail_footer.value > 0 {
		layout.footer.y = layout.area.y + w.rail_footer.value
		layout.list.height = max(0, layout.footer.y - layout.list.y)
	}
	return
}

// The rail's layout as its rows will rest.
@(require_results)
rail_layout_rest :: proc(w: ^Window) -> (layout: views.Rail_Layout, ok: bool) {
	if w.tabs_horizontal {return {}, false}
	area := rail_area(w)
	area.height = max(0, area.height - w.status_rail_reserve)
	return views.rail_layout(area, w.scale, rail_row_count(w) + w.tab_incoming.count, w.rail_scroll), true
}

// Scrolls the rail just enough to show the selected tab. A tab drag reorders the tabs one step at a time,
// so while one goes on the rail stays where the pointer and the drag's own edge scrolling put it.
rail_reveal_active :: proc(w: ^Window) {
	if w.tabs_horizontal || tab_drag_active(w) {return}
	layout, ok := rail_current_layout(w)
	if !ok {return}
	index := w.workspace.selected
	places := tab_layout(nil, w, false).places
	if index < 0 || index >= rail_tab_count(w) || index >= len(places) {return}
	scroll := views.rail_reveal_row(layout, int(places[index].slot))
	if scroll != w.rail_scroll {rail_scroll_set(w, scroll)}
}

// Empty while the window has no title bar, as in Fullscreen, which places no title controls after it.
tab_orientation_button_rect :: proc(w: ^Window) -> render.Rect {
	s := w.scale
	if window_title_height(w) <= 0 {return {}}
	return {4 * s, 4 * s, ui.TITLE_BUTTON_WIDTH * s, ui.HEIGHT_STANDARD * s}
}

tab_orientation_button_hit :: proc(w: ^Window, x, y: f32) -> bool {
	r := tab_orientation_button_rect(w)
	return r.width >= 24 * w.scale && render.rect_contains(r, x, y)
}

rail_toggle :: proc(app: ^App, w: ^Window) {
	if w.tabs_horizontal {return}
	rail_resize_cancel(w)
	was_docked := rail_docked(w)
	if rail_visible(w) {
		if rail_overlay(w) {rail_overlay_slide(app, w, 0)} else {w.rail = nil}
	} else if w.rail_wide {
		w.rail = Rail_Docked{}
	} else {
		rail_overlay_slide(app, w, 1)
	}
	if was_docked != rail_docked(w) {
		// The docked rail slides in or out and the panes ease into the space.
		pane_motion_arm(w, .Chrome)
		window_relayout(app, w)
	} else {
		window_dividers(app, w)
	}
	w.dirty = true
}

rail_overlay_dismiss :: proc(app: ^App, w: ^Window) {
	if !rail_overlay(w) {return}
	rail_resize_cancel(w)
	rail_overlay_slide(app, w, 0)
	window_dividers(app, w)
	w.dirty = true
}

rail_row_rect_for_tab :: proc(w: ^Window, tab: int) -> render.Rect {
	layout, ok := rail_current_layout(w)
	if !ok || tab < 0 || tab >= rail_tab_count(w) {return {}}
	return rail_tab_rect(w, layout, tab)
}

@(private)
rail_tab_rect :: proc(w: ^Window, layout: views.Rail_Layout, index: int) -> render.Rect {
	if index < 0 || w.workspace == nil || index >= len(w.workspace.tabs) {return {}}
	r := views.rail_row_rect(layout, 0)
	r.y += rail_tab_row(w, index) * layout.row_height
	return r
}

@(private)
rail_tab_close_rect :: proc(w: ^Window, layout: views.Rail_Layout, index: int) -> render.Rect {
	if index < 0 || w.workspace == nil || index >= len(w.workspace.tabs) {return {}}
	r := views.rail_close_rect(layout, 0, w.scale)
	r.y += rail_tab_row(w, index) * layout.row_height
	return r
}

// The row tab `index` draws at in the rail. While the strip shows, the tabs' positions are the strip's, so a
// rail still drawing then, as when the tabs pass up into the strip, keeps the tab in its resting row.
@(private)
rail_tab_row :: proc(w: ^Window, index: int) -> f32 {
	if !w.tabs_horizontal {return tab_position(w, index)}
	places := tab_layout(nil, w, false).places
	return index < len(places) ? places[index].slot : f32(index)
}

// The tab whose row is under the point, or -1. Dragged tabs draw above the rest, so they hit first.
rail_tab_hit :: proc(w: ^Window, layout: views.Rail_Layout, x, y: f32) -> int {
	if !render.rect_contains(layout.list, x, y) {return -1}
	for pass in 0 ..< 2 {
		for index := rail_tab_count(w) - 1; index >= 0; index -= 1 {
			foreground := tab_drag_active(w) && w.workspace.tabs[index].marked
			if foreground != (pass == 0) || !tab_shown(w.workspace, index) {continue}
			if render.rect_contains(rail_tab_rect(w, layout, index), x, y) {return index}
		}
	}
	return -1
}

rail_tab_interaction_hit :: proc(w: ^Window, x, y: f32, button: input.Mouse_Button) -> Tab_Interaction_Hit {
	if !rail_visible(w) || !render.rect_contains(rail_area(w), x, y) {return {}}
	layout, ok := rail_current_layout(w)
	if !ok {return {inside = true}}
	if views.rail_footer_hit(layout, x, y) {
		if button == .Left && views.rail_profile_hit(layout, x, y) {
			tile := rail_profile_rect(w)
			anchor := [2]f32{tile.x, tile.y + tile.height}
			return {target = Tab_Chrome_Profiles{}, inside = true, menu_anchor = anchor}
		}
		tile := views.rail_footer_tile(layout)
		return {target = Tab_Chrome_New{}, inside = true, menu_anchor = {tile.x, tile.y + tile.height}}
	}
	index := rail_tab_hit(w, layout, x, y)
	if index < 0 {
		if !render.rect_contains(layout.list, x, y) {return {inside = true}}
		for run in tab_layout(nil, w, false).runs {
			chip := tab_chip_rail_rect(w, layout, run)
			if render.rect_contains(chip, x, y) {
				anchor := [2]f32{x, chip.y + chip.height}
				return {target = Tab_Chrome_Group{run.group.id}, inside = true, menu_anchor = anchor}
			}
		}
		return {inside = true}
	}
	close := render.rect_contains(rail_tab_close_rect(w, layout, index), x, y)
	return {target = tab_chrome_tab(w, index), inside = true, close = close}
}

@(require_results)
rail_pane_target :: proc(w: ^Window, x, y: f32) -> (tab: int, new_tab, ok: bool) {
	hit := rail_tab_interaction_hit(w, x, y, .Left)
	if !hit.inside {return -1, false, false}
	if target, on_tab := hit.target.(Tab_Chrome_Tab); on_tab {
		return tab_index_by_id(w.workspace, target.id), false, true
	}
	return -1, true, true
}

@(require_results)
rail_new_tab_rect :: proc(w: ^Window) -> render.Rect {
	layout, ok := rail_current_layout(w)
	if !ok {return {}}
	return views.rail_new_tab_tile(layout)
}

rail_profile_rect :: proc(w: ^Window) -> render.Rect {
	layout, ok := rail_current_layout(w)
	if !ok {return {}}
	return views.rail_profile_rect(layout)
}

@(private)
rail_text_baseline :: proc(w: ^Window, row: render.Rect) -> f32 {
	return row.y + (row.height - w.ui_text.line_height) / 2 + w.ui_text.ascent
}

@(private)
rail_row_draw :: proc(
	app: ^App,
	w: ^Window,
	layout: views.Rail_Layout,
	index: int,
	moving: bool,
) -> render.Build_Status {
	s := w.scale
	hover := tab_hovered(w, index)
	pressed := tab_pressed(w, index)
	tile := rail_tab_rect(w, layout, index)
	list_bottom := layout.list.y + layout.list.height
	if tile.width <= 0 || tile.y + tile.height <= layout.list.y || tile.y >= list_bottom {
		return .Ok
	}
	if moving {
		if render.push_layer(&w.list, layout.list) != .None {return .Ok}
		if rail_docked(w) {
			if app.theme.glass.on {
				ui.draw_rect(
					&w.list,
					{
						rect = tile,
						color = window_glass_fill(app, app.theme.surface),
						radius = window_island_radius(app, w),
					},
				)
			} else {
				ui.draw_rect(&w.list, {rect = tile, color = app.theme.tab_bar})
			}
		}
	}
	t, built := tab_tile(app, w, index)
	if built != .Ok {return built}
	has_badge := views.tab_badge_shown(t.badge)
	close := rail_tab_close_rect(w, layout, index)
	show_close := hover || pressed || ui.armed_is(w.tab_close_armed, w.workspace.tabs[index].id)
	// Every row keeps the badge column, so titles line up whatever each row's badge is.
	leading := (views.TAB_BADGE_COLUMN + ui.SPACE_2) * s
	trailing := show_close ? tile.x + tile.width - close.x - 4 * s : 0
	// Status sits at the right, before Close when it shows, with its place kept while tab status is on.
	status_right := show_close ? close.x : tile.x + tile.width - 4 * s
	if t.status_slot || t.status.glyph != .None {
		trailing = tile.x + tile.width - status_right + (ui.ICON_INDICATOR + ui.SPACE_1) * s
	}
	// The row's part of its group's tray reaches past its sides; the row closing the tray leaves room below
	// its tile.
	row := tile
	if t.tray.a > 0 {
		inset := views.TAB_TRAY_INSET * s
		slice := render.Rect{tile.x - inset, tile.y, tile.width + 2 * inset, tile.height}
		if views.tab_tray_draw(&w.list, slice, t.tray, t.tray_ends, t.tray_state, true, s) != .None {return .Ok}
		if .End in t.tray_ends {row.height -= 2 * s}
	}
	// The title draws as the strip's does, so a turning label slides it the same way.
	nav := ui.Navigation_Row {
		selected       = t.selected,
		marked         = t.marked,
		hovered        = hover,
		pressed        = pressed,
		mark_elsewhere = true,
		leading        = leading,
		trailing       = trailing,
	}
	if ui.navigation_row_surface_draw(&w.list, app.theme, row, nav, s, w.pointer) != .None {return .Ok}
	ink := t.selected ? app.theme.tab_active_text : app.theme.tab_text
	title := ui.navigation_row_title_box(row, nav, s)
	if result := views.tab_title_draw(&w.list, &w.ui_text, t, title, ink, s); result != .Ok {return result}
	if t.status.glyph != .None {
		band := render.Rect{row.x, row.y + s, row.width, row.height - 3 * s}
		views.tab_progress_draw(&w.list, app.theme, band, t.status, s)
		size := ui.ICON_INDICATOR * s
		mark := render.Rect{status_right - ui.SPACE_1 * s - size, row.y + (row.height - size) / 2, size, size}
		if result := views.status_glyph_draw(&w.list, &w.ui_text, app.theme, mark, t.status, t.status_phase, s);
		   result != .Ok {return result}
	}
	if has_badge {
		badge := views.tab_badge_draw(&w.list, &w.ui_text, app.theme, row, t, s)
		if badge != .Ok {return badge}
	}
	if show_close {
		ui.icon_draw(&w.list, .Close, close, app.theme.tab_text, ui.ICON_INDICATOR, s)
	}
	return .Ok
}

// The selected row's accent mark slides between rows on the selection underline's motion, as the strip's
// underline does; while tabs move it rides on the selected tab instead.
@(private)
rail_selection_mark_draw :: proc(app: ^App, w: ^Window, layout: views.Rail_Layout, moving: bool) {
	selected := w.workspace.selected
	if selected < 0 || selected >= len(w.workspace.tabs) {return}
	position := moving ? tab_position(w, selected) : w.tab_underline.value
	if w.tabs_horizontal {position = rail_tab_row(w, selected)}
	row := views.rail_row_rect(layout, 0)
	row.y += position * layout.row_height
	mark := ui.navigation_row_mark_rect(row, w.scale)
	ui.draw_rect(&w.list, {rect = mark, color = app.theme.tab_indicator, radius = ui.pill_radius(mark)})
}

// A group's chip in the row above its tabs, aligned with their tiles, on the start of its group's tray, which
// leaves a gap above the chip row; a folded chip has no tray. While the group folds or unfolds the chip lies
// on its whole tray, gathering into it or spreading out of it.
@(private)
rail_chip_draw :: proc(
	app: ^App,
	w: ^Window,
	layout: views.Rail_Layout,
	run: Tab_Run,
) -> render.Build_Status {
	row := tab_chip_rail_rect(w, layout, run)
	if row.width <= 0 || row.y + row.height <= layout.list.y || row.y >= layout.list.y + layout.list.height {
		return .Ok
	}
	color, state := tab_group_color(app, run.group), tab_group_state(w, run.group.id)
	if run.group.id == w.folding {
		shape := rail_fold_rect(app, w, layout, run)
		views.tab_tray_fold_draw(&w.list, shape, color, state, w.fold.value, w.scale)
		return tab_chip_draw(app, w, run, row, bare = true)
	}
	if tab_group_tray_shown(w, run.group) {
		inset := views.TAB_TRAY_INSET * w.scale
		slice := render.Rect{row.x - inset, row.y + inset, row.width + 2 * inset, row.height - inset}
		if views.tab_tray_draw(&w.list, slice, color, {.Start}, state, true, w.scale) != .None {return .Ok}
	}
	return tab_chip_draw(app, w, run, row)
}

// Where folding group `run`'s tray lies in the rail: from its tray at rest open, its chip row and its tabs'
// rows, to its chip folded, by how open the group is, so it gathers from the bottom right into the chip's
// top left corner and spreads back out the same way.
@(private)
rail_fold_rect :: proc(app: ^App, w: ^Window, layout: views.Rail_Layout, run: Tab_Run) -> render.Rect {
	s := w.scale
	row := tab_chip_rail_rect(w, layout, run)
	count := 0
	for tab in w.workspace.tabs {if tab.group == run.group.id {count += 1}}
	inset := views.TAB_TRAY_INSET * s
	tray := render.Rect {
		row.x - inset,
		row.y + inset,
		row.width + 2 * inset,
		row.height - inset + f32(count) * layout.row_height,
	}
	chip := tab_chip(app, w, run.group, true)
	height := ui.HEIGHT_COMPACT * s
	width := views.tab_chip_width(&w.ui_text, chip, s, row.width)
	closed := render.Rect{row.x, row.y + (row.height - height) / 2, width, height}
	return views.tab_tray_fold_rect(closed, tray, w.fold.value)
}

rail_draw :: proc(app: ^App, w: ^Window) -> render.Build_Status {
	// The rail the strip just replaced keeps drawing while its tabs rise into the title bar.
	if w.tabs_horizontal {return tab_flip_rail_draw(app, w)}
	// An overlay draws while open or sliding; a docked rail only in its own presentation.
	overlay, draw_overlay := w.rail.(Rail_Overlay)
	draw_overlay &&= rail_overlay(w) || overlay.slide.value > 0
	if !rail_docked(w) && !draw_overlay {return .Ok}
	layout, ok := rail_current_layout(w)
	if !ok {return .Ok}
	area := layout.area
	if draw_overlay {
		area.x -= (1 - overlay.slide.value) * area.width
		layout = views.rail_layout(area, w.scale, rail_row_count(w) + w.tab_incoming.count, w.rail_scroll)
	}
	if area.x + area.width <= 0 {return .Ok}
	// A docked rail draws from the window's motion, as when its width resets or it slides out of view.
	region := pane_motion_region_begin(w, PANE_MOTION_RAIL, area)
	defer if !draw_overlay {pane_motion_region_end(w, &region)}
	if render.push_layer(&w.list, draw_overlay ? area : region.shown) != .None {return .Ok}
	if draw_overlay {
		frame := ui.Panel {
			rect     = area,
			radius   = app.theme.glass.on ? window_island_radius(app, w) : 0,
			scale    = w.scale,
			shadow_x = 2,
			softness = 14,
		}
		if ui.panel_draw(&w.list, frame, app.theme) != .None {return .Ok}
	} else if app.theme.glass.on {
		window_island_draw(app, w, region.shown, app.theme.surface, window_island_radius(app, w))
	} else {
		ui.draw_rect(&w.list, {rect = region.shown, color = app.theme.tab_bar})
	}
	pane_motion_region_content(w, &region)
	return rail_body_draw(app, w, layout)
}

// The rail's rows, selection mark and footer as `laid` places them, risen together into the title bar
// by as much as the tabs have gone over to the strip while the tab orientation changes; see tab_flip.odin.
@(private)
rail_body_draw :: proc(app: ^App, w: ^Window, laid: views.Rail_Layout) -> render.Build_Status {
	layout := laid
	rise := tab_flip_rise(w, layout)
	layout.list.y -= rise
	layout.footer.y -= rise
	body := render.draw_mark(&w.list)
	defer if rise != 0 {render.draw_translate(&w.list, body, {}, laid.area)}
	if render.push_layer(&w.list, layout.list) != .None {return .Ok}
	rail := tab_layout(nil, w, false)
	runs := rail.runs
	// The folding group's tray and chip draw over its rows, which the tray clips as it gathers.
	folding: Maybe(Tab_Run)
	for run in runs {
		if run.carried {continue}
		if run.group.id == w.folding {folding = run; continue}
		if result := rail_chip_draw(app, w, layout, run); result != .Ok {return result}
	}
	dragging := tab_drag_active(w)
	// The gap a tab dragged on its own leaves lies on the tray of the group it would join.
	_, carry := tab_drag_state(w)
	for tab, i in w.workspace.tabs {
		if carry == nil || carry.whole || !tab.marked || i >= len(rail.places) {continue}
		color, ends := tab_tray_place(app, w, i)
		if color.a <= 0 {continue}
		row := views.rail_row_rect(layout, 0)
		row.y += rail.places[i].slot * layout.row_height
		inset := views.TAB_TRAY_INSET * w.scale
		slice := render.Rect{row.x - inset, row.y, row.width + 2 * inset, row.height}
		if views.tab_tray_draw(&w.list, slice, color, ends, .Rest, true, w.scale) != .None {return .Ok}
	}
	moving := dragging
	for position in w.tab_positions {moving ||= ui.motion_active(position)}
	for pass in 0 ..< (dragging ? 2 : 1) {
		foreground := pass == 1
		for tab, index in w.workspace.tabs {
			if (dragging && tab.marked) != foreground {continue}
			clip, sliding := tab_fold_clip(app, w, index)
			if !tab_shown(w.workspace, index) && !sliding {continue}
			if run, gathering := folding.?; gathering && sliding {
				shape := rail_fold_rect(app, w, layout, run)
				left, top := max(clip.x, shape.x), max(clip.y, shape.y)
				right := min(clip.x + clip.width, shape.x + shape.width)
				bottom := min(clip.y + clip.height, shape.y + shape.height)
				clip = {left, top, max(0, right - left), max(0, bottom - top)}
			}
			if sliding {
				if render.push_layer(&w.list, clip) != .None {continue}
				// Opaque, so the rows stacking into the chip cover one another.
				tile := rail_tab_rect(w, layout, index)
				if rail_docked(w) {
					if app.theme.glass.on {
						ui.draw_rect(
							&w.list,
							{
								rect = tile,
								color = window_glass_fill(app, app.theme.surface),
								radius = window_island_radius(app, w),
							},
						)
					} else {
						ui.draw_rect(&w.list, {rect = tile, color = app.theme.tab_bar})
					}
				}
			}
			if result := rail_row_draw(app, w, layout, index, moving && !sliding); result != .Ok {return result}
			if sliding {_ = render.push_layer(&w.list, layout.list)}
		}
	}
	if run, gathering := folding.?; gathering {
		if result := rail_chip_draw(app, w, layout, run); result != .Ok {return result}
	}
	// A dragged group's chip rides in front of its tabs.
	if dragging && render.push_layer(&w.list, layout.list) == .None {
		for run in runs {
			if !run.carried {continue}
			if result := rail_chip_draw(app, w, layout, run); result != .Ok {return result}
		}
	}
	rail_selection_mark_draw(app, w, layout, moving)
	if bar, visible := rail_scrollbar_place(w, layout); visible {
		if render.push_layer(&w.list, layout.list) != .None {return .Ok}
		ui.scrollbar_draw(&w.list, app.theme, bar, rail_scrollbar_state(w))
	}
	if render.push_layer(&w.list, layout.footer) != .None {return .Ok}
	tile := views.rail_new_tab_tile(layout)
	hover := w.tab_hover == Tab_Chrome_New{}
	pressed := gesture_tab_pressed(w) == Tab_Chrome_New{}
	if hover || pressed {
		fill := pressed ? app.theme.pressed : app.theme.hover
		ui.draw_rect(&w.list, {rect = tile, color = fill, radius = ui.RADIUS_CONTROL * w.scale})
	}
	// The plus sits where a tab's single mark does, and its label after the badge column, where the
	// tab titles start.
	plus := render.Rect{tile.x + ui.CONTROL_INSET * w.scale, tile.y, ui.ICON_BUTTON * w.scale, tile.height}
	ui.icon_draw(&w.list, .Add, plus, app.theme.muted, ui.ICON_INDICATOR, w.scale)
	if result := ui.draw_fading_text(
		&w.ui_text,
		&w.list,
		"New tab",
		plus.x + (views.TAB_BADGE_COLUMN + ui.SPACE_2) * w.scale,
		rail_text_baseline(w, tile),
		app.theme.muted,
		max(0, tile.width - 40 * w.scale),
	); result != .Ok {return result}
	if hover {
		radius := ui.RADIUS_CONTROL * w.scale
		if ui.hover_rim_draw(&w.list, app.theme, tile, radius, 1, w.scale, w.pointer) != .None {
			return .Ok
		}
	}
	chevron := views.rail_profile_rect(layout)
	profile_hover := f32(int(w.tab_hover == Tab_Chrome_Profiles{}))
	profile_press := f32(int(gesture_tab_pressed(w) == Tab_Chrome_Profiles{}))
	_ = ui.icon_button_draw(
		&w.list,
		app.theme,
		chevron,
		.Chevron_Down,
		profile_hover,
		profile_press,
		w.scale,
		w.pointer,
		ui.ICON_INDICATOR,
	)
	return .Ok
}

tab_orientation_button_draw :: proc(app: ^App, w: ^Window) -> render.Build_Status {
	r := tab_orientation_button_rect(w)
	if r.width < 24 * w.scale {return .Ok}
	if render.push_layer(
		   &w.list,
		   {0, 0, f32(w.width), ui.TITLE_BAR_HEIGHT * w.scale},
	   ) != .None {return .Ok}
	hover := f32(int(w.tab_orientation_button_hovered))
	press := f32(int(ui.armed_down(w.tab_orientation_button_armed)))
	icon: ui.Icon = w.tabs_horizontal ? .Layout_Top : .Layout_Left
	_ = ui.icon_button_draw(&w.list, app.theme, r, icon, hover, press, w.scale, w.pointer)
	return .Ok
}
