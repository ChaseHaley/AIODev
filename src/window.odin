package main

import "cosmos:colour"
import "aio:commands"
import "cosmos:input"
import "aio:layout"
import "cosmos:perf"
import "cosmos:platform"
import "cosmos:render"
import "aio:term"
import "aio:term_view"
import "aio:views"
import "core:log"
import "core:time"
import "cosmos:ui"
import "cosmos:host"

// perf is used only when FRAME_STATS is set.
_ :: perf

@(private)
FRAME_WAIT_MS :: 100

// Frame timing and counters for `aioctl perf` and the frame construction tests. Release builds
// compile none of it, so their frames read no clock and fill no sample ring.
@(private)
FRAME_STATS :: AIO_CONTROL || ODIN_TEST

// A pane's state in one window: header controls for every pane and, for a terminal, its drawing view,
// cached draw list and the links on its screen (see term_links.odin). pane_view_create makes one and
// pane_view_destroy releases it.
Pane_View :: struct {
	content: layout.Content,
	view: term_view.View,
	cache: render.Draw_List,
	links: term.Link_Map,
	valid: bool,
	generation, atlas_generation, builds: u64,
	image_epoch: u64,
	style: term_view.Style,
	frame: term_view.Frame,
	// Window-space cursor captured after the same translation as this pane's content.
	cursor: Maybe(term_view.Cursor_Paint),
	header_controls: [Pane_Header_Button]ui.Control_Motion,
	header_hover:   Pane_Header_Target,
	header_armed:   ui.Armed(Pane_Header_Target),
	// The header buttons the window would refuse for this pane, measured at the last relayout.
	header_refused: [Pane_Header_Button]Pane_Header_Refusal,
	// Where the header's program status sits: 0 beside the buttons, 1 at the header's right end while
	// they are hidden; and whether the last draw showed a status, without which it lands at once.
	header_status:       ui.Motion,
	header_status_drawn: bool,
}

Window :: struct {
	id: input.Window_Id,
	// The workspace, tab and pane this window last reported as selected and focused.
	event_focus: App_Event_Focus,
	surface: host.Surface,
	ui_text: ui.Text,
	// Every text field caret this window draws; ui_text points here.
	carets: ui.Carets,
	// The code text of Agent changes diffs: the terminal's family at turns.diff_font_size.
	diff_text: ui.Text,
	using markdown_pointer: Markdown_Pointer,
	neovim_md_hover: Neovim_Markdown_Hover,
	neovim_md_clicks: ui.Click_Run,
	using resources: Workspace_View_Resources,
	// Tiled panes easing to the places a split or close gave them; see pane_motion.odin.
	pane_motion: Pane_Motion,
	gesture: Gesture_State,
	// The pane scrollbar under the pointer and a held thumb; see pane_scrollbar.odin.
	scrollbars: Pane_Scrollbars,
	// A divider press, drag or the first click of a double-click; see divider_drag.odin.
	divider: Divider_Gesture,
	// The pane or tab drag this window's pointer holds; see drag.odin.
	drag: Drag,
	// Files dragged in from Explorer and over this window, with the outline of where they would open; see
	// file_drop.odin.
	file_drag: Maybe(File_Drag),
	// Arrange mode in this window, and its outline and key card; see arrange_mode.odin.
	arrange: Arrange_Mode,
	using floats: Float_Window_State,
	tab_incoming: Tab_Incoming,
	// The pane under the pointer. Its header shows its buttons, as the focused pane's does.
	header_pane: Maybe(layout.Content),
	// The tab strips of the places w shows with tabs, and the hovered tab's tooltip, which the tooltip keeps
	// while it shows; see place_strips.odin.
	place_strips: Place_Strips,
	// The glyph's map of the panes the view hides, while it shows.
	hidden_panes: Hidden_Panes_State,
	list: render.Draw_List,
	// The desktop wallpaper behind this window, blurred for the glass backdrop; see glass.odin.
	backdrop: host.Wallpaper_Backdrop,
	width, height: i32,
	scale: f32,
	metrics: term_view.Metrics,
	focused, dirty: bool,
	// The frame being built: when it will be on screen. Drawing that moves with time reads it.
	frame: ui.Frame_Time,
	// Some motion moved since the last present, so the next frame shows it; see render.frame_presented.
	frame_moved: bool,
	focus_order: u64,
	focus_bracket: Focus_Bracket,
	phase: Window_Phase,
	// Set once, when pane_link_window_create makes the window; see Window_Link.
	link: Maybe(Window_Link),
	generation: u64,
	// A terminal text selection drag; see terminal_selection.odin.
	selection: Maybe(Selection_Selecting),
	// Middle-click scrolling and its anchor; see autoscroll.odin.
	autoscroll: Autoscroll,
	// A track press held on a scrollbar, repeating its page; see scroll_hold.odin.
	scroll_hold: Scroll_Hold,
	// A divider grabbed in the side-by-side diff.
	changes_divider: Maybe(Changes_Divider_Drag),
	changes_divider_click: ui.Click_Run,
	// The terminal link under the pointer; see term_links.odin.
	link_hover: Maybe(Link_Hover),
	pointer: [2]f32,
	using tooltip_state: ui.Tooltip_State,
	pointer_shape: platform.Cursor_Shape,
	// The last frame drew a pointer-following rim, so pointer movement must repaint it.
	gloss_hovered: bool,
	find: ui.Find_Bar,
	using keys: Key_State,
	// Tab placement: horizontal restores the title-bar strip and the presentation arrays below.
	tabs_horizontal: bool,
	using tab_chrome: Tab_Chrome_State,
	using rail_state: Rail_State,
	// The tabs passing between the rail and the strip as the orientation changes; see tab_flip.odin.
	using tab_flip: Tab_Flip,
	// The Activity panel moving to its other side; see panel_wrap.odin.
	using panel_wrap: Panel_Wrap,
	// The Activity panel's width left of the rail; see window_dock_reserve.
	dock_left_width: f32,
	using title_controls: Title_Controls,
	// The question asked before a destructive change, with its subject; see confirmation.odin.
	confirmation: Maybe(Confirmation),
	// Which control has the keyboard and the order Tab walks (ui.Focus). Only the confirmation registers
	// controls in it; see confirmation_focus_order.
	ui_focus: ui.Focus,
	using surfaces: Overlay_Surfaces,
	workspace_picker: Workspace_Picker,
	maximized: bool,
	// The fill the window lays out with: its shown tab's; see pane_view.odin.
	pane_fill: layout.Pane_Fill,
	// The last Zoom press under pane.zoom_style Double_Press, which a quick second press on the same pane
	// turns into the pane alone; see pane_view.odin.
	zoom_press: Zoom_Press,
	// The zoomed-out flight between workspaces; see workspace_overview.odin.
	overview: Workspace_Overview,
	paste_confirm: Maybe(Paste_Armed),
	wheel_remainder: f32,
	// The sideways wheel's, kept apart so a partial notch in one direction is not spent in the other.
	wheel_remainder_x: f32,
	cursor_blink: host.Blink,
	cursor_crossing: Cursor_Crossing,
	using frame_wakes: Frame_Wakes,
	taskbar: Status_Taskbar,
	status: Status_Overview,
	// The rail height the activity panel takes in vertical view; see window_dock_reserve.
	status_rail_reserve: f32,
	// The dock edges shown beside the layout's dividers, refreshed with them by window_dividers.
	dock_edges: Dock_Edges_Shown,
	script_prompt: Script_Prompt,
	// Embedded WebView2 DirectComposition host and layer split marks; zero until a web pane shows.
	web: Web_Window_State,
}

// What the last frame drew that asks for another frame. build_frame clears it and drawing fills it in,
// because only drawing knows which of these it showed; the loop's wake inventory reads it.
Frame_Wakes :: struct {
	// A spinner drew, so frames follow the display until one draws none; see status_spin_active.
	status_spinning: bool,
	// The earliest end of a synchronized-output hold the frame drew through: the frame showed the held
	// screen, so the window draws again then even if the program writes nothing more.
	capture_hold: Maybe(time.Tick),
}

// Windows reports DPI with 96 as 100%.
dpi_scale :: proc(dpi: u32) -> f32 {
	return f32(dpi) / 96
}

// Font points to pixels at a window scale: a point is 1/72 inch and scale 1 is 96 pixels per inch.
points_pixels :: proc(points, scale: f32) -> f32 {
	return points * scale * 96 / 72
}

window_metrics :: proc(app: ^App, scale: f32) -> term_view.Metrics {
	return term_view.compute_metrics(
		app.fonts,
		app.family,
		points_pixels(app.font_points, scale),
		f32(app.settings.font.line_height),
	)
}

// --no-activate runs the app for automation without taking the user's focus: no window activates or
// maximizes itself, window_activate only shows one, and a drag treats its own occluded window as under
// the pointer. Every such decision asks here.
activation_suppressed :: proc(app: ^App) -> bool {
	return app.options.inactive
}

@(require_results)
window_open :: proc(app: ^App, workspace: ^Workspace) -> bool {
	if workspace == nil || selected_tab(workspace) == nil {return false}
	if existing := window_for_workspace(app, workspace); existing != nil {
		return window_activate(app, existing)
	}
	w := window_prepare(app, workspace)
	if w == nil {return false}
	if !window_commit(app, w) {window_close(app, w); return false}
	// Settings applied while Preparing; a shown window lays out all of its chrome and panes.
	window_relayout(app, w)
	if !activation_suppressed(app) {_ = window_activate(app, w)}
	return true
}

@(require_results)
window_prepare :: proc(app: ^App, workspace: ^Workspace) -> ^Window {
	if workspace == nil ||
	   selected_tab(workspace) == nil ||
	   window_for_workspace(app, workspace) != nil {
		return nil
	}
	if reserve(&app.windows, len(app.windows) + 1) != nil {return nil}
	w, allocation_error := new(Window)
	if allocation_error != nil {
		return nil
	}
	w.phase = .Preparing
	w.scale = dpi_scale(platform.primary_dpi(&app.platform))
	w.list = render.draw_list_init()
	ui.find_init(&w.find)
	overlay_surfaces_init(&w.surfaces)
	floating_window_init(&w.floats)
	w.pointer_shape = .Text
	w.dirty = true
	if !workspace_view_init(app, &w.resources, workspace) {window_free(w); return nil}
	focus_init(w)
	if w.workspace.selection_anchor == 0 {tab_select_one(w.workspace, w.workspace.selected)}
	tab_chrome_reset(w)
	// Every new window opens at the configured size, whatever window its content last filled.
	g := initial_geometry(app)
	desc := platform.Window_Desc {
		title = app.app_id,
		hidden = true,
		tabbed_title_bar = true,
		// AIODev's frame stays dark whatever the theme or the system's light or dark setting.
		dark = true,
		width = i32(g.surface_width),
		height = i32(g.surface_height),
	}
	id, err := platform.window_create(&app.platform, desc)
	if err != .None {
		log.errorf("creating the window failed: %v", err)
		window_free(w)
		return nil
	}
	w.id = id
	w.width, w.height = desc.width, desc.height
	append(&app.windows, w)
	if render_error := window_surface_create(app, w); render_error != .None {
		log.errorf("creating the window surface failed: %v", render_error)
		window_close(app, w)
		return nil
	}
	// The settings apply once, at the scale of the monitor the window opened on.
	if dpi := platform.window_dpi(&app.platform, id); dpi != 0 {
		window_set_dpi(app, w, dpi)
	} else {
		window_apply_settings(app, w)
	}
	rail_reveal_active(w)
	if platform.window_set_cursor(&app.platform, id, .Text) != .None {
		log.error("setting the window cursor failed")
	}
	window_update_title(app, w)
	return w
}

// Preparing → Shown: the window owns its content from here and takes input. A show the OS refuses leaves it
// Preparing, so callers commit before moving content in and can still discard the window. A Preparing
// window skips most of window_relayout, title-bar hit area included, so every caller lays the shown
// window out before returning to the loop: window_open at once, a tear-off once its content has moved.
@(require_results)
window_commit :: proc(app: ^App, w: ^Window) -> bool {
	assert(w.phase == .Preparing)
	show_error := platform.window_show_inactive(&app.platform, w.id)
	if show_error != .None {
		log.errorf("showing the window failed: %v", show_error)
		return false
	}
	w.phase, w.dirty = .Shown, true
	// A preview a drop discards is never announced, so only a window that shows is created.
	app_event_push(app, .Window_Created, Event_Window{w.id})
	app.events_focus = true
	return true
}

@(require_results)
window_activate :: proc(app: ^App, w: ^Window) -> bool {
	err: platform.Error
	if activation_suppressed(app) {
		err = platform.window_show_inactive(&app.platform, w.id)
	} else {
		err = platform.window_focus(&app.platform, w.id)
	}
	if err != .None {
		log.errorf("activating the workspace window failed: %v", err)
		notify(app, .Error, "Could not activate the existing workspace window.")
		return false
	}
	return true
}

window_for_workspace :: proc(app: ^App, workspace: ^Workspace) -> ^Window {
	for w in app.windows {if w.workspace == workspace {return w}}
	return nil
}

// The layout w shows, derived from its workspace's selected tab; nil while it has no tab to show.
window_tree :: proc(w: ^Window) -> ^layout.Layout {
	return w == nil ? nil : workspace_view_tree(&w.resources)
}

window_close :: proc(app: ^App, w: ^Window) {
	announced := w.phase == .Shown || w.phase == .Hidden
	switch w.phase {
	case .Closing:
		return
	case .Preparing:
		// A window still Preparing (a preview, or one whose show failed) stays Preparing through the
		// cancel: cancelling the drag that made a preview is how it is discarded, and that discard closes
		// it from inside this call, which leaves nothing more to do here.
		if !gesture_cancel(app, w) {return}
		w.phase = .Closing
	case .Shown, .Hidden:
		// Closing first, so nothing the cancel sets off takes w for a live window or closes it again;
		// window_close returns at once for a Closing window, so w outlives the cancel.
		w.phase = .Closing
		_ = gesture_cancel(app, w)
	}
	script_prompt_cancel(app, w)
	if announced {app_event_push(app, .Window_Closed, Event_Window{w.id})}
	window_overlays_cancel(app, w)
	// A file dialog belongs to its native window, so it closes before the window does.
	file_dialogs_window_closed(app, w.id)
	web_window_destroy(app, w)
	view, id := window_linked(w) ? w.workspace : nil, w.id
	for i in 0 ..< len(app.windows) {
		if app.windows[i] == w {
			ordered_remove(&app.windows, i)
			break
		}
	}
	window_surface_release(w)
	if platform.window_destroy(&app.platform, w.id) != .None {
		log.error("destroying the window failed")
	}
	window_free(w)
	// A linked window's workspace is its private view of the tab's panes.
	if view != nil {workspace_destroy(view)}
	// The notices and the jump list move on to the window focused most recently.
	window_notices_sync(app)
	focus_jumps_window_closed(app, id)
}

// Each feature releases what it keeps in w; zero state is safe, so a window that failed part way
// through window_prepare is freed the same way.
@(private)
window_free :: proc(w: ^Window) {
	commands.key_state_destroy(&w.bindings)
	workspace_view_destroy(&w.resources)
	place_strips_destroy(w)
	drag_destroy(w)
	ui.find_destroy(&w.find)
	overlay_surfaces_destroy(w)
	workspace_picker_destroy(w)
	floating_window_destroy(&w.floats)
	confirmation_clear(w)
	ui.focus_destroy(&w.ui_focus)
	pane_motion_destroy(w)
	panel_wrap_destroy(w)
	workspace_overview_destroy(w)
	hidden_panes_destroy(w)
	render.draw_list_destroy(&w.list)
	free(w)
}

window_find :: proc(app: ^App, id: input.Window_Id) -> ^Window {
	for w in app.windows {
		if w.id == id {
			return w
		}
	}
	return nil
}

window_set_dpi :: proc(app: ^App, w: ^Window, dpi: u32) {
	if dpi == 0 {
		return
	}
	w.scale = dpi_scale(dpi)
	rail_adaptive_update(w)
	window_apply_settings(app, w)
}

// After the OS placed w, as a tear-off drop or a restored linked window does, w takes the DPI of the
// monitor it landed on and the client size it now has. False when the size cannot be read.
@(require_results)
window_sync_placement :: proc(app: ^App, w: ^Window) -> bool {
	if dpi := platform.window_dpi(&app.platform, w.id); dpi != 0 && dpi_scale(dpi) != w.scale {
		window_set_dpi(app, w, dpi)
	}
	width, height, size_error := platform.window_client_size(&app.platform, w.id)
	if size_error != .None {return false}
	if width != w.width || height != w.height {window_resize(app, w, width, height)}
	return true
}

// What a window derives from the settings at a scale, without side effects. window_apply_settings
// stores it; initial_geometry sizes the first window by it before any window exists.
Window_Settings_Fields :: struct {
	metrics:            term_view.Metrics,
	rail_default_width: f32,
	tabs_horizontal:    bool,
}

window_settings_fields :: proc(app: ^App, scale: f32, linked: bool) -> Window_Settings_Fields {
	return {
		metrics = window_metrics(app, scale),
		rail_default_width = f32(app.settings.tabs.rail_width),
		// A linked window has no tabs to place, and the rail is the only placement that takes pane space.
		tabs_horizontal = linked || app.settings.tabs.orientation == .Horizontal,
	}
}

window_apply_settings :: proc(app: ^App, w: ^Window) {
	w.ui_text = app.ui_text
	w.ui_text.carets = &w.carets
	ui.text_set_size(&w.ui_text, points_pixels(f32(app.settings.interface.font_size), w.scale))
	// A diff size of zero keeps the code at nine tenths of the interface text, as Markdown code is.
	w.diff_text = ui.text_mono(&w.ui_text, app.family)
	if points := f32(app.settings.turns.diff_font_size); points > 0 {
		ui.text_set_size(&w.diff_text, points_pixels(points, w.scale))
	}
	fields := window_settings_fields(app, w.scale, window_linked(w))
	w.metrics = fields.metrics
	w.rail_default_width = fields.rail_default_width
	colors := app.settings.active_theme.colors
	if platform.window_set_frame_color(&app.platform, w.id, colors[.Tab_Bar].rgb, colors[.Text].rgb) !=
	   .None {
		log.error("setting the window frame color failed")
	}
	horizontal := fields.tabs_horizontal
	placement_changed := horizontal != w.tabs_horizontal
	rail, reserve, was_docked := rail_area(w), w.status_rail_reserve, rail_docked(w)
	w.tabs_horizontal = horizontal
	if placement_changed {
		rail_resize_cancel(w)
		tab_chrome_forget_hover(w)
	}
	if placement_changed && !horizontal {
		// Returning from the strip restores the rail's automatic state; a manual hide or overlay
		// does not survive the mode switch.
		rail_auto_reset(w)
	}
	if placement_changed {tab_flip_begin(app, w, rail, reserve, was_docked)}
	panel_side_apply(app, w)
	window_relayout(app, w)
}

window_resize :: proc(app: ^App, w: ^Window, width, height: i32) {
	w.maximized = platform.window_maximized(&app.platform, w.id)
	w.width, w.height = width, height
	if window_minimized(w) {
		return
	}
	rail_adaptive_update(w)
	window_surface_resize(app, w, width, height)
	window_relayout(app, w)
}

// Recomputes pane rectangles and resizes every session to the grid that fits its pane.
window_relayout :: proc(app: ^App, w: ^Window) {
	pane_view_sync(app, w)
	w.dirty = true
	window_dock_reserve(app, w)
	workspace_picker_layout_changed(w)
	if palette_visible(app, w) {
		views.palette_fit(&app.palette, f32(w.width), f32(w.height), w.scale)
	}
	if w.phase == .Preparing || window_minimized(w) {
		// A change the window cannot show now does not move when it is shown later.
		pane_motion_lapse(w)
		workspace_overview_lapse(w)
		return
	}
	bar_height := window_title_height(w)
	tab_presentation_fit(app, w)
	platform.window_title_bar(
		&app.platform,
		w.id,
		i32(bar_height),
		i32(window_title_controls_end(app, w)),
	)
	// The rail owner stores its scroll clamp for the new size.
	rail_scroll_clamp(w)
	pane_header_relayout_reset(w)
	shown := pane_motion_shown(w)
	g := window_geometry(app, w, w.pane_fill)
	layout.place_shown(window_tree(w), g, pane_view_shows(w), &w.panes, &w.stacks)
	// After the capsules are placed, which a float shrinking into one heads for.
	window_panes_placed(app, w, 0)
	pane_motion_placed(app, w, shown)
	workspace_overview_placed(app, w)
	rail_reveal_active(w)
	// The strips' states follow the places and tabs just placed, so every reader finds them in step.
	place_strips_sync(w)
}

// Lays out only the floating panes, after one opened, moved, resized, rose or was minimized. The tiled
// panes keep their rectangles, grids and cached drawing, which holds only while those rectangles still
// show panes of the tree: a float that Fill window or Fullscreen showed alone was placed among them, and
// once it closes or docks the whole window lays out again.
window_floats_layout :: proc(app: ^App, w: ^Window) {
	tree := window_tree(w)
	if w.phase == .Preparing || window_minimized(w) || tree == nil {
		w.pane_motion.armed = nil
		return
	}
	for pane in window_tiled_rects(w) {
		if content, live := layout.pane_content(tree, pane.node); !live || content != pane.content {
			window_relayout(app, w)
			return
		}
	}
	shown := pane_motion_shown(w)
	tiled := len(window_tiled_rects(w))
	resize(&w.panes, tiled)
	// The tiled places keep their strips; the floating ones are placed again with their floats.
	kept := 0
	for stack in w.stacks {
		if !stack.floating {w.stacks[kept] = stack; kept += 1}
	}
	resize(&w.stacks, kept)
	g := window_geometry(app, w, w.pane_fill)
	layout.floats_place(tree, g.floating, g.gap, g.header, &w.panes, g.stack, &w.stacks)
	window_panes_placed(app, w, tiled)
	pane_motion_placed(app, w, shown)
	place_strips_sync(w)
}

// What follows placing w.panes[first:], for the full and the floats-only relayout alike: the dividers,
// the views of panes no longer shown, each placed pane's grid and cached drawing, the grids of the panes in
// the hidden tabs of the places just placed, and the capsules.
@(private)
window_panes_placed :: proc(app: ^App, w: ^Window, first: int) {
	window_dividers(app, w)
	window_views_prune(w)
	for pane in w.panes[first:] {
		pane_fit(app, w, pane)
		for &view in w.pane_views {if view.content == pane.content {view.valid = false}}
	}
	window_hidden_tabs_fit(app, w, first > 0)
	floating_capsules_refresh(app, w)
	// Any pane's room can change when one moves, so every pane's buttons are measured again.
	for pane in w.panes {
		view := pane_view(w, pane.content)
		if view != nil {view.header_refused = pane_header_refusals(app, w, pane)}
	}
	w.dirty = true
}

// Sizes the grids of the panes in the hidden tabs of the places w shows, each to the rect it takes in its
// own tab, so showing a tab never resizes its programs. Only the floating places when `floating_only`, as
// the tiled ones kept their size.
@(private)
window_hidden_tabs_fit :: proc(app: ^App, w: ^Window, floating_only: bool) {
	if len(w.stacks) == 0 {return}
	tree := window_tree(w)
	g := window_geometry(app, w, w.pane_fill)
	for node, i in tree.nodes {
		pane, is_pane := node.(layout.Pane)
		id := layout.Node_Id(i)
		if !is_pane || !layout.pane_hidden(tree, id) {continue}
		placed := false
		for stack in w.stacks {
			if (!floating_only || stack.floating) && layout.place_holds(tree, stack.root, id) {
				placed = true
				break
			}
		}
		if !placed {continue}
		rect, shown := layout.pane_rect(tree, g, id)
		if !shown {continue}
		_ = pane_grid_fit(app, w, {id, pane.content, rect, pane.order, layout.is_floating(tree, id), 0})
	}
}

// Releases the views of content the window no longer shows.
@(private)
window_views_prune :: proc(w: ^Window) {
	for i := len(w.pane_views) - 1; i >= 0; i -= 1 {
		visible := false
		for pane in w.panes {visible ||= pane.content == w.pane_views[i].content}
		if visible {continue}
		pane_view_destroy(&w.pane_views[i])
		ordered_remove(&w.pane_views, i)
	}
}

// Sizes a pane's terminal to its rectangle and makes sure the window keeps a view for it.
@(private)
pane_fit :: proc(app: ^App, w: ^Window, pane: layout.Pane_Rect) {
	terminal := pane_grid_fit(app, w, pane)
	if pane_view(w, pane.content) != nil {return}
	if !terminal {
		cached, _ := pane_view_create(pane.content, false)
		if _, err := append(&w.pane_views, cached); err != nil {
			log.error("storing a pane's header state failed")
		}
		return
	}
	cached, created := pane_view_create(pane.content, true)
	if !created {
		log.error("creating a terminal view failed")
		return
	}
	if _, err := append(&w.pane_views, cached); err != nil {
		pane_view_destroy(&cached)
		log.error("storing a terminal view failed")
	}
}

// Sizes the terminal or Neovim grid of the pane's content to its rectangle; true when it has a terminal.
@(private)
pane_grid_fit :: proc(app: ^App, w: ^Window, pane: layout.Pane_Rect) -> bool {
	entry := workspace_session_for_content(app, pane.content)
	if entry == nil {
		switch pane.content.kind {
		case .Neovim:
			neovim_pane_fit(app, w, pane)
		case .Terminal, .Settings, .Markdown, .Changes, .Web:
		}
		return false
	}
	box := pane_box(
		w.metrics,
		pane.rect,
		pane_insets(app, w, entry),
	)
	g := pane_box_geometry(box, w.metrics, w.width, w.height)
	previous := term.geometry(entry.session)
	// A floating pane that only moved keeps its grid, so its program sees no resize.
	if g != previous && !(pane.floating && term.reposition(entry.session, g)) {
		term.resize(entry.session, g)
		if previous.columns != g.columns || previous.rows != g.rows {
			app_event_push(app, .Pane_Resized, Event_Pane_Size{entry.id, g.columns, g.rows})
		}
	}
	return true
}

// The one lookup of the state a window keeps for the pane showing `content`; nil when it has none.
@(private)
pane_view :: proc(w: ^Window, content: layout.Content) -> ^Pane_View {
	for &pane in w.pane_views {
		if pane.content == content {
			return &pane
		}
	}
	return nil
}

// A terminal's view, cache and link index are made together; any other pane keeps only its header
// state. A failure leaves nothing to release.
@(require_results)
pane_view_create :: proc(content: layout.Content, terminal: bool) -> (pane: Pane_View, ok: bool) {
	pane.content = content
	if !terminal {return pane, true}
	if !term_view.create(&pane.view) {return {}, false}
	if !term.link_map_create(&pane.links) {
		term_view.destroy(&pane.view)
		return {}, false
	}
	pane.cache = render.draw_list_init()
	return pane, true
}

pane_view_destroy :: proc(pane: ^Pane_View) {
	if !pane_owns_session(pane.content.kind) {return}
	term_view.destroy(&pane.view)
	render.draw_list_destroy(&pane.cache)
	term.link_map_destroy(&pane.links)
}

// The focused pane's content and the session behind it, nil for content that runs none.
@(require_results)
focused_content_session :: proc(
	app: ^App,
	w: ^Window,
) -> (
	content: layout.Content,
	entry: ^Session_Entry,
	ok: bool,
) {
	content, ok = window_focused_content(w)
	if !ok {return {}, nil, false}
	return content, workspace_session_for_content(app, content), true
}

// The session shown in the focused pane, which receives keyboard input.
focused_session :: proc(app: ^App, w: ^Window) -> ^Session_Entry {
	_, entry, _ := focused_content_session(app, w)
	return entry
}

// Draws w once its swap chain has room for a frame. With `wait` it waits for that room, as tests and the
// modal resize loop need; the main loop passes false, having waited on frame_waitable itself. A glass
// frame inside a live move or resize skips that wait and presents at once, so the wallpaper keeps pace.
// The frame is built for the moment it will be on screen, and every motion is sampled at that moment.
window_render :: proc(app: ^App, w: ^Window, wait := true) {
	if window_minimized(w) {return}
	if !window_surface_ready(app, w) {return}
	surface := host.surface_get(w.surface)
	immediate := app.theme.glass.on && platform.window_sizing(&app.platform, w.id)
	frame, ready := host.frame_begin(
		surface,
		host.clock_now(&app.clock),
		wait ? FRAME_WAIT_MS : 0,
		immediate,
	)
	if !ready {return}
	_ = window_motion_update(app, w, frame)
	// A motion waiting on a resuming frame still needs that frame on screen so the next one is back to
	// back; it shows the window unchanged.
	if !w.dirty && !window_animating(app, w) {return}
	w.frame = frame
	background := app.theme.window
	when FRAME_STATS {build_start := time.tick_now()}
	if !window_build_frame(app, w) {return}
	when FRAME_STATS {
		perf.mark_built(&app.perf)
		build_ms := perf.since_ms(build_start)
	}
	w.gloss_hovered = ui.hover_rim_present(&w.list)
	when FRAME_STATS {render_start := time.tick_now()}
	err := window_surface_present(app, w, background, immediate)
	when FRAME_STATS {render_ms := perf.since_ms(render_start)}
	// The surface module recovered a lost device; the next frame draws on the new one.
	if err == .Device_Lost {return}
	if err != .None {
		log.errorf("rendering a frame failed: %v", err)
	}
	// A failed render still built a draw list, but only a presented frame can carry an input
	// latency sample; counting successes alone keeps frames.presented meaningful. The render
	// start tick is the idle predicate's clock, so a frame reads the clock only twice.
	when FRAME_STATS {
		if err == .None {
			perf.record_frame(&app.perf, build_ms, render_ms, perf.idle_at(&app.perf, render_start))
		}
	}
	host.frame_end(surface, frame, err == .None, w.frame_moved)
	if err == .None {w.frame_moved = false}
	w.dirty = false
}

// Only a completed draw list may be submitted or counted as built. Failed construction keeps
// the window dirty, so a later healthy attempt can recover without waiting for new terminal output.
// Field carets count the frame once, so a retried build still continues their motion.
@(require_results)
window_build_frame :: proc(app: ^App, w: ^Window) -> bool {
	ui.carets_begin(&w.carets, cursor_effects(app), w.frame)
	w.carets.style = cursor_caret_style(app, w)
	w.carets.shown = host.blink_visible(w.cursor_blink)
	Build :: struct {
		app: ^App,
		w:   ^Window,
	}
	if !host.frame_build(&w.list, app.device, Build{app, w}, proc(b: Build) {_ = build_frame(b.app, b.w)}) {
		return false
	}
	cursor_crossing_commit(app, w)
	// A caret that moved shows at once and restarts its blink, so typing never hides it.
	if w.carets.restart {host.blink_reset(&w.cursor_blink, host.clock_now(&app.clock))}
	return true
}

// Builds the window's draw list. An atlas reset stops the build at once; window_build_frame then reads
// the draw list to decide whether to build again.
@(private)
build_frame :: proc(app: ^App, w: ^Window) -> render.Build_Status {
	blinking := false
	w.frame_wakes = {}
	web_window_prepare_frame(app, w)
	pane_motion_drawn_reset(w)
	cursor_crossing_prepare(app, w)
	// The frosted wallpaper leads every glass frame, so a workspace switch shrinks the content over a
	// backdrop that stays put; see glass.odin.
	if app.theme.glass.on {glass_backdrop_draw(app, w)}
	// While a workspace switch plays, all of this shrinks into its card; see workspace_overview.odin.
	content := workspace_overview_frame_begin(app, w)
	// Floating panes draw after the chrome, whose shared pane borders would otherwise cross them. While a
	// pane grows over the window or panes slide across it, they all draw above the chrome instead, and what
	// they cover or leave beneath them.
	over := pane_motion_over_chrome(w)
	if over {
		if result := window_chrome_layers_draw(app, w); result != .Ok {return result}
	}
	panes := render.draw_mark(&w.list)
	if over {pane_ghosts_draw_alone(app, w, false)}
	raised: Maybe(layout.Pane_Rect)
	tree := window_tree(w)
	// A place zooming in or out draws with its strip above the other tiled panes, beneath the raised pane.
	lifted := pane_motion_raised_place(w)
	if result := place_strips_draw(app, w, false, 0, lifted); result != .Ok {return result}
	pane_ghosts_draw_sliding(app, w, 0)
	for pane in w.panes {
		if pane.floating {continue}
		if pane_motion_raised(w, pane) {raised = pane; continue}
		if lifted != layout.INVALID_NODE && layout.place_holds(tree, lifted, pane.node) {continue}
		if result := pane_draw_noted(app, w, pane, &blinking); result != .Ok {return result}
	}
	// The pane growing over the others or shrinking off them covers their pages too.
	if pane_motion_raising(w) {web_overlay_split_over_pages(w)}
	if lifted != layout.INVALID_NODE {
		if result := place_strip_draw_raised(app, w, lifted); result != .Ok {return result}
		for pane in w.panes {
			if pane.floating || pane_motion_raised(w, pane) {continue}
			if !layout.place_holds(tree, lifted, pane.node) {continue}
			if result := pane_draw_noted(app, w, pane, &blinking); result != .Ok {return result}
		}
	}
	if pane, ok := raised.?; ok {
		if result := pane_draw_noted(app, w, pane, &blinking); result != .Ok {return result}
	}
	pane_ghost_raised_draw(app, w)
	panel_wrap_draw(w, panes)
	if !over {
		if result := window_chrome_layers_draw(app, w); result != .Ok {return result}
	}
	// With a web pane shown, what follows draws into overlays above the web views: one after the tiled
	// panes and chrome, and another after each floating group that shows a web pane.
	web_overlay_split(w)
	group := layout.INVALID_NODE
	for pane in w.panes {
		if !pane.floating {continue}
		// Each float's frame and header draw with it, so a higher float covers a lower one's.
		if root := layout.float_root(tree, pane.node); root != group {
			web_float_group_end(w)
			group = root
			from := render.draw_mark(&w.list)
			frame := floating_header_draw(app, w, root)
			pane_motion_region_drawn(w, PANE_MOTION_FRAME | pane.group, frame, from)
			if result := place_strips_draw(app, w, true, pane.group); result != .Ok {return result}
			pane_ghosts_draw_sliding(app, w, pane.group)
		}
		if result := pane_draw_noted(app, w, pane, &blinking); result != .Ok {return result}
	}
	web_float_group_end(w)
	// Floats shrinking into their capsules draw above the others.
	if !over {pane_ghosts_draw_alone(app, w, false)}
	if over {pane_motion_slide_clip(w, panes)}
	if result := floating_capsules_draw(app, w); result != .Ok {return result}
	if result := pane_drag_draw(app, w); result != .Ok {return result}
	if result := arrange_outline_draw(app, w); result != .Ok {return result}
	if result := tab_drag_draw(app, w); result != .Ok {return result}
	if result := window_leader_draw(app, w); result != .Ok {return result}
	autoscroll_draw(app, w)
	if result := workspace_overview_frame_end(app, w, content); result != .Ok {return result}
	size := [2]f32{f32(w.width), f32(w.height)}
	if ui.find_is_open(&w.find) {
		status, enabled := find_presentation(w, find_target(app, w))
		result := ui.find_draw(
			&w.find,
			&w.list,
			&w.ui_text,
			app.theme,
			status,
			enabled,
			size.x,
			size.y,
			w.scale,
			w.pointer,
		)
		if result != .Ok {
			return result
		}
	}
	if result := hidden_panes_draw(app, w); result != .Ok {return result}
	if result := arrange_card_draw(app, w); result != .Ok {return result}
	if palette_visible(app, w) {
		result := views.palette_draw(
			&app.palette, &w.list, &w.ui_text, app.theme, size.x, size.y, w.scale,
			ui.presence_fade(app.palette.presence, ui.RISE_DIALOG * w.scale), w.pointer,
		)
		if result != .Ok { return result }
	}
	if result := overlay_draw(app, w); result != .Ok {return result}
	// The one caret flies above every surface, the palette and the overlays; the blink follows
	// whichever surface holds it.
	cursor_crossing_draw(app, w)
	blinking ||= w.carets.claim.present && w.carets.claim.blinks
	host.blink_observe(&w.cursor_blink, blinking, cursor_blink_interval(app), host.clock_now(&app.clock))
	if result := status_inbox_draw(app, w); result != .Ok {return result}
	if result := tooltip_draw(app, w); result != .Ok {return result}
	if app.notice_window != w.id {return .Ok}
	// The spinner and sweep move one refresh per frame when read at the frame's display time, as status
	// marks are; the countdown reads the same instant.
	shown_at := w.frame.display
	if shown_at == {} {shown_at = host.clock_now(&app.clock)}
	result := ui.notices_draw(
		&app.notices,
		&w.list,
		&w.ui_text,
		app.theme,
		size.x,
		size.y,
		w.scale,
		shown_at,
		app.animations,
		w.pointer,
	)
	// A notice without a deadline spins like a working status mark, and keeps frames coming the same way.
	w.status_spinning ||= app.notices.spinning
	return result
}

// The title bar (gone in Fullscreen), the docked rail and the Activity panel, then the chrome going away,
// as the rail and panel do when they are hidden.
@(private = "file")
window_chrome_layers_draw :: proc(app: ^App, w: ^Window) -> render.Build_Status {
	if w.pane_fill != .Screen {
		if result := window_chrome_draw(app, w); result != .Ok {return result}
	}
	if result := rail_draw(app, w); result != .Ok {return result}
	panel := render.draw_mark(&w.list)
	if result := status_panel_draw(app, w); result != .Ok {return result}
	panel_wrap_draw(w, panel)
	pane_ghosts_draw_alone(app, w, true)
	return .Ok
}

// Draws a pane where its container draws it: first any closed pane collapsing beneath it, then the pane,
// presented as its split's effect has it, noting where its drawing sits so the pane can keep showing it if
// it closes; see pane_motion.odin.
@(private = "file")
pane_draw_noted :: proc(
	app: ^App,
	w: ^Window,
	pane: layout.Pane_Rect,
	blinking: ^bool,
) -> render.Build_Status {
	pane_ghosts_draw(app, w, pane)
	from := render.draw_mark(&w.list)
	if result := pane_draw(app, w, pane, blinking); result != .Ok {return result}
	pane_motion_present(w, pane, from)
	// A pane sliding in as its place shows another tab stays inside the place's plate.
	if clip, sliding := pane_motion_place_clip(w, pane_motion_key(pane.content)).?; sliding {
		render.draw_translate(&w.list, from, {}, clip)
	}
	pane_motion_drawn(w, pane, from)
	return .Ok
}

// Draws one pane's card, content, header, scrollbar, dimming and outline. While the pane moves, its
// frame draws where the motion has it and its content, laid out at the layout rectangle, moves with the
// frame's corner inside it; see pane_motion.odin.
@(private)
pane_draw :: proc(app: ^App, w: ^Window, pane: layout.Pane_Rect, blinking: ^bool) -> render.Build_Status {
	f := pane_frame(w, pane)
	if f.shown.width < 1 || f.shown.height < 1 {return .Ok}
	framed := pane
	framed.rect = f.shown
	card := len(w.list.rects)
	window_card_draw(app, w, framed)
	content := render.draw_mark(&w.list)
	background := app.theme.pane
	entry: ^Session_Entry
	scrollbar := true
	switch pane.content.kind {
	case .Terminal:
		entry = workspace_session_for_content(app, pane.content)
		state := pane_view(w, pane.content)
		if entry == nil || state == nil {return .Ok}
		frame, result := terminal_pane_draw(app, w, pane, entry, &state.view)
		if result != .Ok {return result}
		background = frame.background
		blinking^ ||= frame.cursor_blinking && pane_has_keyboard(app, w, pane)
		state.cursor = nil
		if paint, shown := frame.cursor.?; shown {
			state.cursor = cursor_paint_translate(paint, f.offset)
			if pane_has_keyboard(app, w, pane) {
				_ = ui.caret_claim(
					&w.carets, terminal_caret_owner(pane.content), state.cursor.?, frame.cursor_blinking,
				)
			}
		}
	case .Settings:
		if result := settings_pane_draw(app, w, pane); result != .Ok {return result}
		scrollbar = false
	case .Markdown:
		drawn, result := markdown_pane_draw(app, w, pane)
		if result != .Ok {return result}
		scrollbar = drawn
	case .Changes:
		drawn, result := changes_pane_draw(app, w, pane)
		if result != .Ok {return result}
		scrollbar = drawn
	case .Web:
		if result := web_pane_draw(app, w, pane); result != .Ok {return result}
		scrollbar = false
	case .Neovim:
		frame, result := neovim_pane_draw(app, w, pane, f.shown)
		if result != .Ok {return result}
		background = frame.background
		scrollbar = false
		keyboard := pane_has_keyboard(app, w, pane)
		blinking^ ||= frame.cursor_blinking && keyboard
		if paint, shown := frame.cursor.?; shown && keyboard {
			translated := cursor_paint_translate(paint, f.offset)
			_ = ui.caret_claim(&w.carets, terminal_caret_owner(pane.content), translated, frame.cursor_blinking)
		}
	}
	pane_frame_content(w, f, content)
	if card < len(w.list.rects) {
		// The terminal and Neovim panes hand back their default background, which frosts like the rest.
		if app.theme.glass.on {background.a = app.theme.glass.frost}
		w.list.rects[card].color = background
	}
	if entry != nil && entry.status != .Running {
		message := session_message(app, entry.profile_id, term.status(entry.session))
		if message_result := views.pane_message_draw(
			&w.list,
			&w.ui_text,
			app.theme,
			{f.shown.x, f.shown.y, f.shown.width, f.shown.height},
			message,
			w.scale,
			window_pane_radius(app, w),
		); message_result != .Ok {return message_result}
	}
	if header_result := pane_header_draw(app, w, framed, entry); header_result != .Ok {return header_result}
	if mode_result := shell_mode_overlay_draw(app, w, framed, entry); mode_result != .Ok {return mode_result}
	if scrollbar {pane_scrollbar_draw(app, w, framed)}
	window_card_dim(app, w, framed, background)
	window_card_outline(app, w, framed)
	return .Ok
}

// A terminal's screen, laid out at the pane's layout rectangle.
@(private = "file")
terminal_pane_draw :: proc(
	app: ^App,
	w: ^Window,
	pane: layout.Pane_Rect,
	entry: ^Session_Entry,
	view: ^term_view.View,
) -> (
	term_view.Frame,
	render.Build_Status,
) {
	style := terminal_style(app, w, pane)
	box := pane_box(w.metrics, pane.rect, pane_insets(app, w, entry))
	frame, result := build_pane(app, w, pane, entry, view, box.origin, style)
	if result != .Ok {return frame, result}
	if term_view.cursor_animating(view) && !w.frame.resuming {w.frame_moved = true}
	if held, ok := frame.capture.(term.Capture_Held); ok {capture_hold_note(w, held.until)}
	return frame, .Ok
}

// How a terminal pane draws its screen: the theme's terminal colours and the cursor as its focus has it.
@(private)
terminal_style :: proc(app: ^App, w: ^Window, pane: layout.Pane_Rect) -> term_view.Style {
	c := app.settings.colors
	selection_foreground: Maybe(render.Color)
	if fg, ok := c.selection_foreground.?; ok {selection_foreground = colour.rgba(fg)}
	content_focused := pane_has_keyboard(app, w, pane)
	minimum_contrast := f32(1)
	if app.settings.active_theme.terminal_light {
		minimum_contrast = f32(app.settings.terminal.minimum_contrast)
	}
	return {
		family = app.family,
		glass = app.theme.glass.on,
		selection_background = colour.rgba(c.selection_background),
		selection_foreground = selection_foreground,
		search_foreground = colour.rgba(c.search_foreground),
		search_background = colour.rgba(c.search_background),
		search_selected_background = colour.rgba(c.search_selected_background),
		cursor_text = colour.rgba(c.cursor_text),
		minimum_contrast = minimum_contrast,
		focused = content_focused,
		cursor_phase_visible = !content_focused || host.blink_visible(w.cursor_blink),
		cursor_suppressed = content_focused && ui.caret_holds(&w.carets, terminal_caret_owner(pane.content)),
		cursor_hidden = !content_focused && pane_cursor_held_elsewhere(app, w, pane),
		cursor_effects = cursor_effects(app),
		cursor_trail = app.theme.caret_trail,
		cursor_dust = &w.carets.dust,
		hover = link_hover_range(w, pane.content),
	}
}

@(private)
build_pane :: proc(
	app: ^App,
	w: ^Window,
	pane: layout.Pane_Rect,
	entry: ^Session_Entry,
	view: ^term_view.View,
	origin: [2]f32,
	style: term_view.Style,
) -> (
	term_view.Frame,
	render.Build_Status,
) {
	clip := render.Rect{pane.rect.x, pane.rect.y, pane.rect.width, pane.rect.height}
	radius := window_pane_radius(app, w)
	for &cached in w.pane_views {
		if cached.content != pane.content {continue}
		if len(w.panes) == 1 {
			if render.push_layer(&w.list, clip, radius) != .None {return {}, .Ok}
			cached.builds += 1
			return term_view.build(
				view,
				entry.session,
				app.fonts,
				&app.cache,
				&w.list,
				origin,
				w.metrics,
				style,
				w.frame,
			)
		}
		atlas := render.atlas_generation(app.device)
		if !cached.valid ||
		   cached.generation != term.generation(entry.session) ||
		   cached.atlas_generation != atlas ||
		   cached.image_epoch != render.image_epoch(app.device) ||
		   cached.style != style {
			cached.valid = false
			render.draw_list_reset(&cached.cache)
			_ = render.push_layer(&cached.cache, clip, radius)
			frame, result := term_view.build(
				view,
				entry.session,
				app.fonts,
				&app.cache,
				&cached.cache,
				origin,
				w.metrics,
				style,
				w.frame,
			)
			if result != .Ok {return frame, result}
			if cached.cache.error == .None {
				cached.frame, cached.style = frame, style
				cached.atlas_generation = render.atlas_generation(app.device)
				cached.image_epoch = render.image_epoch(app.device)
				// Only a read screen is cached, under the generation it was read at. A held or
				// failed capture drew the previous screen; rebuild on the next frame.
				if updated, ok := frame.capture.(term.Capture_Updated); ok {
					cached.generation, cached.valid = updated.generation, true
				}
				cached.builds += 1
			}
		}
		_ = render.append_list(&w.list, &cached.cache)
		return cached.frame, .Ok
	}
	return {}, .Ok
}

@(private)
capture_hold_note :: proc(w: ^Window, until: time.Tick) {
	if at, held := w.capture_hold.?; held && time.tick_diff(at, until) >= 0 {return}
	w.capture_hold = until
}

capture_hold_deadline :: proc(w: ^Window) -> (time.Tick, bool) {
	until, held := w.capture_hold.?
	return until, held
}

// A hold that outlived its limit no longer stops capture, so the next frame reads the screen.
capture_hold_tick :: proc(w: ^Window, now: time.Tick) {
	until, held := w.capture_hold.?
	if !held || time.tick_diff(until, now) < 0 {return}
	w.capture_hold = nil
	w.dirty = true
}

when AIO_CONTROL {
	WINDOW_ID_KEY :: "window.id"
	WINDOW_ORIGIN_KEY :: "window.origin"
	WINDOW_SIZE_KEY :: "window.size"
	WINDOW_DPI_KEY :: "window.dpi"
	WINDOW_FOCUSED_KEY :: "window.focused"
	WINDOW_WORKSPACE_INDEX_KEY :: "window.workspace_index"
	WINDOW_SCALE_KEY :: "window.scale"
	GLASS_BACKDROP_KEY :: "glass.backdrop"

	// Every window's inventory row: where it is, what it shows and whether it is linked.
	verify_windows_report :: proc(r: ^State_Report, app: ^App) {
		for window, i in app.windows {
			n := i + 1
			x, y, err := platform.window_to_screen(&app.platform, window.id, 0, 0)
			if err != .None {state_fail(r, .System); return}
			state_value(r, state_key("window.%d.id", n), window.id)
			state_valuef(r, state_key("window.%d.origin", n), "%d,%d", x, y)
			state_valuef(r, state_key("window.%d.size", n), "%dx%d", window.width, window.height)
			state_value(r, state_key("window.%d.workspace_index", n), verify_workspace_index(app, window))
			state_value(r, state_key("window.%d.preparing", n), window.phase == .Preparing)
			state_value(r, state_key("window.%d.linked", n), window_linked(window))
			state_value(r, state_key("window.%d.link_shown", n), window_linked(window) && window.phase == .Shown)
		}
	}

	// The verified window's own keys: placement, scale, focus, pointer and grid metrics.
	verify_window_report :: proc(r: ^State_Report, app: ^App, w: ^Window, entry: ^Session_Entry) {
		x, y, err := platform.window_to_screen(&app.platform, w.id, 0, 0)
		if err != .None {state_fail(r, .System); return}
		left, top, right, bottom, area_error := platform.window_work_area(&app.platform, w.id)
		if area_error != .None {state_fail(r, .System); return}
		state_value(r, WINDOW_ID_KEY, w.id)
		state_valuef(r, WINDOW_ORIGIN_KEY, "%d,%d", x, y)
		state_valuef(r, "window.work_area", "%d,%d,%d,%d", left, top, right, bottom)
		state_valuef(r, "window.pointer", "%g,%g", w.pointer.x, w.pointer.y)
		state_valuef(r, "theme.hover_lift", "%g", app.theme.hover_lift)
		state_valuef(r, "theme.hover_gloss", "%g", app.theme.hover_gloss)
		state_value(r, WINDOW_WORKSPACE_INDEX_KEY, verify_workspace_index(app, w))
		state_word(r, "overlay", overlay_kind(app, w))
		backdrop := "none"
		if w.backdrop.loaded {
			backdrop = w.backdrop.has_image ? "image" : "solid"
		}
		state_text(r, GLASS_BACKDROP_KEY, backdrop)
		state_value(r, "arrange", arrange_active(w))
		state_value(r, "arrange.card", ui.presence_is_open(w.arrange.presence))
		state_value(r, "leader.pending", leader_armed(w))
		state_text(r, "leader.indicator", leader_armed(w) ? "pane-status-line" : "none")
		state_valuef(r, WINDOW_SIZE_KEY, "%dx%d", w.width, w.height)
		state_value(r, WINDOW_DPI_KEY, u32(w.scale * 96))
		state_valuef(r, WINDOW_SCALE_KEY, "%g", w.scale)
		state_value(r, WINDOW_FOCUSED_KEY, w.focused)
		state_value(r, "window.maximized", w.maximized)
		state_value(r, "window.pane_view", pane_view_current(w))
		view_tree := window_tree(w)
		filled := view_tree != nil && layout.fill_floating(view_tree) != layout.INVALID_NODE
		state_value(r, "window.pane_view_floating", filled)
		if camera, flying := workspace_overview_camera(w); flying {
			state_valuef(r, "workspace.overview", "%g,%g", camera.scale, camera.card)
			state_value(r, "workspace.overview_shown", workspace_overview_shown_card(w))
		} else {
			state_text(r, "workspace.overview", "none")
			state_text(r, "workspace.overview_shown", "none")
		}
		if dust, slide, deleting := workspace_overview_deletion(w); deleting {
			state_valuef(r, "workspace.overview_delete", "%g,%g", dust, slide)
		} else {
			state_text(r, "workspace.overview_delete", "none")
		}
		state_value(r, "window.preparing", w.phase == .Preparing)
		state_word(r, "pointer.shape", w.pointer_shape)
		state_value(r, "pointer.updates", app.verify.pointer_updates)
		state_valuef(r, "grid.cell", "%gx%g", w.metrics.cell_width, w.metrics.cell_height)
		state_valuef(r, "grid.padding", "%g", pane_padding(app, w.scale, entry))
		process := entry != nil ? string(entry.padding_leaf[:entry.padding_leaf_length]) : ""
		state_text(r, "session.process", process)
	}

	// The verified window's tiled panes and the views it keeps.
	verify_panes_report :: proc(r: ^State_Report, app: ^App, w: ^Window) {
		state_value(r, "panes.count", len(window_tiled_rects(w)))
		state_value(r, "panes.focused", window_tree(w).focus)
		state_valuef(r, "panes.gap", "%g", window_gap(app, w))
		state_valuef(r, "panes.header_height", "%g", pane_header_height(w.scale))
		state_value(r, "panes.moving", pane_motion_animating(w))
		for view in w.pane_views {
			if !pane_owns_session(view.content.kind) {continue}
			state_value(r, state_key("session.%d.builds", view.content.id), view.builds)
		}
		for pane in w.panes {
			p := pane.rect
			state_valuef(r, state_key("pane.%d.rect", pane.node), "%g,%g,%g,%g", p.x, p.y, p.width, p.height)
			// Where the last frame drew it; the rect while a split or close motion moves it.
			d := pane_motion_rect(w, pane)
			state_valuef(r, state_key("pane.%d.shown", pane.node), "%g,%g,%g,%g", d.x, d.y, d.width, d.height)
			// How many tabs its place holds, and where its tab stands among them.
			tree := window_tree(w)
			state_value(r, state_key("pane.%d.tabs", pane.node), layout.stack_count(tree, pane.node))
			state_value(r, state_key("pane.%d.tab_index", pane.node), layout.stack_index(tree, pane.node))
			// Where each header button it can show sits, as a narrow header drops some; journeys click these.
			for rect, button in pane_header_layout(w, pane).buttons {
				if rect.width <= 0 {continue}
				state_rect(r, state_key("pane.%d.button.%v", pane.node, button), rect)
			}
		}
	}
}
