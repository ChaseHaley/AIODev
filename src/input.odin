package main

import "aio:commands"
import "cosmos:input"
import "aio:layout"
import "cosmos:platform"
import "cosmos:render"
import "aio:term"
import "aio:views"
import "core:log"
import "core:math"
import "core:time"
import "cosmos:ui"
import "cosmos:host"

// Terminal and settings scrolling moves this many lines per wheel notch.
@(private)
WHEEL_LINES :: 3

// Whole lines a wheel delta scrolls, keeping the fraction for the next notch so small deltas add up.
@(private)
wheel_lines :: proc(remainder: ^f32, delta: f32) -> int {
	remainder^ += delta * WHEEL_LINES
	lines := int(remainder^)
	remainder^ -= f32(lines)
	return lines
}
handle_event :: proc(app: ^App, event: platform.Event) {
	switch e in event {
	case input.Key_Event:
		if w := window_find(app, e.window); w != nil {
			on_key(app, w, e)
		}
	case input.Text_Event:
		if w := window_find(app, e.window); w != nil {
			on_text(app, w, e.text)
		}
	case input.Mouse_Button_Event:
		if w := window_find(app, e.window); w != nil {
			gesture_button(app, w, e)
		}
	case input.Mouse_Move_Event:
		if w := window_find(app, e.window); w != nil {
			x, y := f32(e.x), f32(e.y)
			if w.pointer != ([2]f32{x, y}) && w.gloss_hovered {w.dirty = true}
			w.pointer = {x, y}
			// Typing into Neovim hid the pointer; any move shows it, and the hover below shapes it.
			if w.pointer_shape == .Hidden {pointer_set(app, w, .Arrow)}
			workspace_button_track(app, w, x, y)
			gesture_move(app, w, e)
		}
	case platform.Mouse_Leave_Event:
		if w := window_find(app, e.window); w != nil {
			pointer_leave(app, w)
		}
	case input.Mouse_Wheel_Event:
		if w := window_find(app, e.window); w != nil {
			on_wheel(app, w, e)
		}
	case platform.Resize_Event:
		if w := window_find(app, e.window); w != nil {
			if w.phase != .Preparing && !gesture_cancel(app, w) {return}
			window_resize(app, w, e.width, e.height)
		}
	case platform.Dpi_Event:
		if w := window_find(app, e.window); w != nil {
			if w.phase != .Preparing && !gesture_cancel(app, w) {return}
			window_set_dpi(app, w, e.dpi)
		}
	case platform.Focus_Event:
		if w := window_find(app, e.window); w != nil {
			on_focus(app, w, e.focused)
			// Returning to a window refetches a live wallpaper backdrop, whose scene moved on meanwhile.
			if e.focused {glass_window_activated(app, w)}
		}
	case platform.Capture_Lost_Event:
		if w := window_find(app, e.window); w != nil {
			_ = gesture_cancel(app, w)
		}
	case platform.Close_Request_Event:
		if w := window_find(app, e.window); w != nil {
			switch {
			case w.phase == .Preparing:
				_ = gesture_cancel(app, w)
			case window_linked(w):
				pane_link_close_request(w)
			case:
				hide_to_tray(app, w)
			}
		}
	case platform.Files_Drag_Event:
		if w := window_find(app, e.window); w != nil {
			files_drag(app, w, e)
		}
	case platform.Files_Drop_Event:
		if w := window_find(app, e.window); w != nil {
			files_dropped(app, w, e)
		}
	case platform.Tray_Event, platform.Tray_Notification_Event, platform.Tray_Menu_Event:
		tray_event(app, event)
	case platform.Notification_Error_Event:
		log.errorf("Windows notification delivery failed: HRESULT 0x%x", e.code)
		notify(app, .Error, "Windows could not deliver a status notification.")
	case platform.Activate_Request_Event:
		// Launching AIODev again means a fresh workspace window, as New Window does. With every
		// window hidden to the tray, it reopens the existing view instead.
		if app_tray_only(app) {show_window(app)} else {workspace_new(app, nil, true, name_it = false)}
	case platform.Settings_Event:
		refresh_animations(app)
	case platform.Webview_Event:
		web_events_process(app)
	case platform.Wallpaper_Event:
		// Every window's backdrop is stale, and each window redraws it on its next frame.
		glass_invalidate_all(app)
		mark_all_dirty(app)
	case platform.Window_Moved_Event:
		if w := window_find(app, e.window); w != nil {
			web_window_moved(app, w)
			// The wallpaper is aligned to the screen, so a move must redraw the backdrop it sits under.
			if app.theme.glass.on {w.dirty = true}
		}
	// AIODev keeps its own theme and dark frame and serves no accessibility tree, so these ask nothing of
	// it yet.
	case platform.Wake_Event,
	     platform.Appearance_Event,
	     platform.Access_Invoke_Event,
	     platform.Access_Focus_Event:
	}
}

@(private = "file")
Overlay_Input_Event :: union {
	Overlay_Key,
	Overlay_Text,
	Overlay_Wheel,
}

@(private = "file")
Overlay_Key :: struct {
	event:   input.Key_Event,
	// The key as the keyboard layout's letters name it; menus navigate by it.
	logical: input.Key_Event,
}

@(private = "file")
Overlay_Text :: struct {
	text: string,
}

// `rows` is whole wheel rows; the surfaces that take the wheel first see only `delta`.
@(private = "file")
Overlay_Wheel :: struct {
	delta: f32,
	rows:  int,
}

// The surfaces that take keys, text and the wheel ahead of everything else: every overlay but None, a
// confirmation and the palette. Those three take them later: keys after the Activity inbox and a drag's
// Escape (the palette after the rail's Escape and the tab menu's keys too), the wheel in whole rows
// after the inbox, the Activity panel and the rail.
@(private = "file")
OVERLAY_FIRST :: ~bit_set[Overlay_Kind]{.None, .Confirmation, .Palette}

// Each surface's keys, text and wheel side by side. Keys a surface takes have their release
// suppressed, except a confirmation's, which suppresses its own.
@(private = "file")
overlay_input :: proc(app: ^App, w: ^Window, kind: Overlay_Kind, event: Overlay_Input_Event) {
	switch kind {
	case .None:
	case .Workspace_Picker:
		switch e in event {
		case Overlay_Key:
			key_suppress(w, e.event)
			workspace_picker_key(app, w, e.logical)
		case Overlay_Text: workspace_picker_text(app, w, e.text)
		case Overlay_Wheel: workspace_picker_wheel(w, e.delta)
		}
	case .Rename, .Chip_Name:
		switch e in event {
		case Overlay_Key:
			key_suppress(w, e.event)
			rename_key(app, w, e.event)
		case Overlay_Text:
			ui.field_text(&w.rename, e.text)
			w.dirty = true
		case Overlay_Wheel:
		}
	case .Tab_Menu:
		switch e in event {
		case Overlay_Key:
			key_suppress(w, e.event)
			tab_menu_key(app, w, e.logical)
		case Overlay_Text:
		case Overlay_Wheel: tab_menu_wheel(w, int(math.sign(e.delta)))
		}
	case .Divider_Menu:
		switch e in event {
		case Overlay_Key:
			key_suppress(w, e.event)
			dock_divider_menu_key(app, w, e.logical)
		case Overlay_Text:
		case Overlay_Wheel: dock_divider_menu_wheel(w, int(math.sign(e.delta)))
		}
	case .Activity_Menu:
		switch e in event {
		case Overlay_Key:
			key_suppress(w, e.event)
			activity_menu_key(app, w, e.logical)
		case Overlay_Text:
		case Overlay_Wheel: activity_menus_wheel(w, &w.activity_menu, int(math.sign(e.delta)))
		}
	case .Activity_Row_Menu:
		switch e in event {
		case Overlay_Key:
			key_suppress(w, e.event)
			activity_row_menu_key(app, w, e.logical)
		case Overlay_Text:
		case Overlay_Wheel: activity_menus_wheel(w, &w.activity_row_menu, int(math.sign(e.delta)))
		}
	case .Edit_Menu:
		switch e in event {
		case Overlay_Key:
			key_suppress(w, e.event)
			edit_menu_key(app, w, e.logical)
		case Overlay_Text:
		case Overlay_Wheel: edit_menu_wheel(w, int(math.sign(e.delta)))
		}
	case .Profile_Menu:
		switch e in event {
		case Overlay_Key:
			key_suppress(w, e.event)
			profile_menu_key(app, w, e.logical)
		case Overlay_Text:
		case Overlay_Wheel: profile_menu_wheel(w, int(math.sign(e.delta)))
		}
	case .Document_Menu:
		switch e in event {
		case Overlay_Key:
			key_suppress(w, e.event)
			document_menu_key(app, w, e.event, e.logical)
		case Overlay_Text: document_menu_text_input(app, w, e.text)
		case Overlay_Wheel: document_menu_wheel(app, w, int(math.sign(e.delta)))
		}
	case .Command_Menu:
		switch e in event {
		case Overlay_Key:
			key_suppress(w, e.event)
			command_menu_key(app, w, e.event, e.logical)
		case Overlay_Text: command_menu_text_input(app, w, e.text)
		case Overlay_Wheel: command_menu_wheel(app, w, int(math.sign(e.delta)))
		}
	case .Confirmation:
		switch e in event {
		case Overlay_Key: _ = confirmation_key(app, w, e.event)
		case Overlay_Text, Overlay_Wheel:
		}
	case .Palette:
		switch e in event {
		case Overlay_Key: palette_key_input(app, w, e.event, e.logical)
		case Overlay_Text: on_palette_outcome(app, w, views.palette_text(&app.palette, &app.registry, e.text), 0)
		case Overlay_Wheel:
			on_palette_outcome(app, w, views.palette_scroll(&app.palette, int(math.sign(f32(e.rows)))), 0)
		}
	}
}

@(private)
on_key :: proc(app: ^App, w: ^Window, e: input.Key_Event) {
	if w.phase == .Preparing {return}
	// Shift and Ctrl change a pane drag's drop; the keys still take their normal route below.
	pane_drag_key(app, w, e)
	// Every surface ignores releases, so a consumed press's release is dropped before routing.
	if key_release_suppressed(w, e) {return}
	if autoscroll_key(app, w, e) {return}
	// Menus navigate by the layout's letters, so Ctrl+N and Ctrl+P match the palette on any layout.
	key := Overlay_Key{e, e}
	key.logical.key = commands.logical_key(e.key, e.unshifted)
	if drag_holds_dropdown(w) {
		key_suppress(w, e)
		if e.pressed && e.key == .Escape {_ = gesture_cancel(app, w)}
		return
	}
	kind := overlay_kind(app, w)
	if kind in OVERLAY_FIRST {
		overlay_input(app, w, kind, key)
		return
	}
	// The open Activity inbox keeps the keys it uses; every other key takes the normal route.
	if status_inbox_shown(w) && status_inbox_key(app, w, e, key.logical) {
		key_suppress(w, e)
		return
	}
	if e.pressed && e.key == .Escape && drag_active(w) != nil {
		key_suppress(w, e)
		_ = gesture_cancel(app, w)
		return
	}
	if kind == .Confirmation {
		overlay_input(app, w, kind, key)
		return
	}
	if e.pressed && e.key == .Escape && rail_overlay(w) {
		key_suppress(w, e)
		rail_overlay_dismiss(app, w)
		return
	}
	if kind != .Palette && tab_menu_key_open(app, w, e) {return}
	if kind == .Palette {
		overlay_input(app, w, kind, key)
		return
	}
	// Arrange mode takes every key the surfaces above passed on, and pauses while one of them has the keys.
	if arrange_active(w) {
		key_suppress(w, e)
		arrange_key(app, w, e, key.logical)
		return
	}
	if content, focused := window_focused_content(w); focused {
		switch content.kind {
		case .Settings:
			settings_key(app, w, e)
			return
		case .Markdown:
			markdown_key(app, w, e)
			return
		case .Changes:
			changes_key(app, w, e)
			return
		case .Web:
			web_key(app, w, e)
			return
		case .Neovim:
			neovim_key(app, w, e)
			return
		case .Terminal:
		}
	}
	terminal_key(app, w, e)
}

@(private)
on_text :: proc(app: ^App, w: ^Window, text: string) {
	if w.phase == .Preparing {return}
	if kind := overlay_kind(app, w); kind != .None {
		overlay_input(app, w, kind, Overlay_Text{text})
		return
	}
	if arrange_active(w) {return}
	status_inbox_close(w)
	content, focused := window_focused_content(w)
	// The settings page keeps text even while the find bar has the keyboard.
	if focused && content.kind == .Settings {
		views.editor_text(&w.editor, text)
		w.dirty = true
		return
	}
	if ui.find_has_keyboard(&w.find) {
		on_find_outcome(app, w, find_target(app, w), ui.find_text(&w.find, text))
		return
	}
	if focused {
		switch content.kind {
		case .Markdown:
			markdown_text(app, w, text)
			return
		case .Changes:
			if changes_text(app, w, text) {return}
		case .Web:
			web_text(app, w, text)
			return
		case .Neovim:
			neovim_text(app, w, text)
			return
		case .Terminal, .Settings:
		}
	}
	if entry := focused_session(app, w); entry != nil && entry.status == .Running {
		term.send_text(entry.session, text)
		host.blink_reset(&w.cursor_blink, host.clock_now(&app.clock))
	}
}

// What the start every content pane's keys share found, for the pane to act on in its own order.
Content_Key :: struct {
	// The key as the keyboard layout's letters name it, for chords.
	logical:   input.Key_Event,
	// The leader was pressed twice, so the key goes to the pane, past every shortcut.
	literal:   bool,
	clipboard: Clipboard_Chord,
	// The shortcut a fresh press that is not literal runs; found is false otherwise.
	action:    Action,
	command:   commands.Command_Id,
	runtime:   bool,
	found:     bool,
}

// The start of the keys of the terminal, Markdown and settings panes: Escape closes a find bar that has
// the keyboard (when `find_escape`), then the leader chord. Consumed when either took the key. Each pane
// then decides between the clipboard chord, the shortcut and its own keys in its own order.
@(private)
content_key_prelude :: proc(
	app: ^App,
	w: ^Window,
	e: input.Key_Event,
	find_escape: bool,
) -> (
	key: Content_Key,
	consumed: bool,
) {
	if find_escape && e.pressed && e.key == .Escape && ui.find_has_keyboard(&w.find) && !leader_armed(w) {
		key_suppress(w, e)
		find_close(app, w, find_target(app, w))
		return {}, true
	}
	if keymap_key(app, w, e) {return {}, true}
	switch leader_key(app, w, e) {
	case .Consumed:
		return {}, true
	case .Literal:
		key.literal = true
	case .None:
	}
	key.logical = e
	key.logical.key = commands.logical_key(e.key, e.unshifted)
	key.clipboard = clipboard_chord(key.logical)
	if e.pressed && !key.literal {
		if command := commands.find_by_key(&app.registry, e.key, e.modifiers, e.unshifted); command != nil {
			key.command, key.found = command.id, true
			builtin: bool
			key.action, builtin = action_builtin(command.id)
			key.runtime = !builtin
		}
	}
	return key, false
}

// The command a key names, when the app can run it now: the shortcut gate every content pane shares,
// after the pane's own keys and before its plain keys. Suppresses the key's release and runs it; false
// when no command ran, so the pane keeps the key.
@(private, require_results)
content_key_command :: proc(app: ^App, w: ^Window, e: input.Key_Event, key: Content_Key) -> bool {
	if !key.found || !(key.runtime || action_available(app, w, key.action)) {return false}
	key_suppress(w, e)
	run_window_command(app, w, key.command, .Key)
	return true
}

// Keys for the focused terminal. Its Copy shortcut runs only for a native selection or the find bar; a
// fullscreen program owns its selection and receives the key.
@(private)
terminal_key :: proc(app: ^App, w: ^Window, e: input.Key_Event) {
	entry := focused_session(app, w)
	if entry == nil {
		return
	}
	key, consumed := content_key_prelude(app, w, e, true)
	if consumed {return}
	if key.found {
		// A held Copy key stays with the app once its first press copied and ended the selection.
		held_copy := !key.runtime && key.action == .Copy && e.repeat && key_suppressed(w, e.key)
		if held_copy {
			key_suppress(w, e)
			return
		}
		if content_key_command(app, w, e, key) {return}
	}
	status_inbox_typed(w, e)
	if ui.find_has_keyboard(&w.find) {
		find_bar_key(app, w, e, key.logical)
		return
	}
	if e.pressed {
		// A stopped session takes no keys; Restart Stopped Pane, on Enter by default, runs it again.
		if entry.status != .Running {return}
		if !input.is_modifier_key(e.key) {
			if term.has_selection(entry.session) {
				term.clear_selection(entry.session)
			}
			paste_confirm_cancel(app, w)
			host.blink_reset(&w.cursor_blink, host.clock_now(&app.clock))
		}
	}
	term.send_key(entry.session, e)
	// The leader's own release stays suppressed, so the shell receives the whole keystroke now.
	if key.literal {
		up := e
		up.pressed, up.repeat, up.text = false, false, ""
		term.send_key(entry.session, up)
	}
}

@(private)
on_wheel :: proc(app: ^App, w: ^Window, e: input.Mouse_Wheel_Event) {
	if w.phase == .Preparing {return}
	if autoscroll_active(w) {
		autoscroll_end(app, w)
		return
	}
	if drag_wheel(app, w, e.delta_y) {return}
	if pane_drag_wheel(app, w, e.delta_y, .Control in e.modifiers) {return}
	kind := overlay_kind(app, w)
	if kind in OVERLAY_FIRST {
		overlay_input(app, w, kind, Overlay_Wheel{delta = e.delta_y})
		return
	}
	if status_inbox_shown(w) {
		status_inbox_wheel(app, w, e.delta_y)
		return
	}
	if status_panel_wheel(app, w, f32(e.x), f32(e.y), e.delta_y) {return}
	rail_area_rect := rail_area(w)
	if rail_visible(w) &&
	   f32(e.x) >= rail_area_rect.x &&
	   f32(e.x) < rail_area_rect.x + rail_area_rect.width &&
	   f32(e.y) >= rail_area_rect.y &&
	   f32(e.y) < rail_area_rect.y + rail_area_rect.height {
		rail_wheel(app, w, e.delta_y)
		return
	}
	pointed, shown := layout.hit_test(w.panes[:], f32(e.x), f32(e.y))
	if kind != .None {
		rows := wheel_lines(&w.wheel_remainder, e.delta_y)
		_ = wheel_lines(&w.wheel_remainder_x, e.delta_x)
		if rows != 0 {overlay_input(app, w, kind, Overlay_Wheel{e.delta_y, rows})}
		return
	}
	// Web and Neovim take the wheel raw, before it becomes whole lines.
	consumed := false
	if shown {
		switch pointed.content.kind {
		case .Web:
			if page := web_find(app, pointed.content.id); page != nil {
				consumed = web_wheel(app, w, page, pointed, e)
			}
		case .Neovim: consumed = neovim_wheel(app, w, pointed, e)
		case .Settings, .Markdown, .Changes, .Terminal:
		}
	}
	if consumed {return}
	rows := wheel_lines(&w.wheel_remainder, e.delta_y)
	columns := wheel_lines(&w.wheel_remainder_x, e.delta_x)
	if rows == 0 {
		// A sideways wheel alone scrolls the code of an Agent changes pane, and nothing else.
		if columns != 0 && shown && pointed.content.kind == .Changes {
			if pane := changes_find(app, pointed.content.id); pane != nil {
				changes_wheel(app, w, pane, pointed, f32(e.x), f32(e.y), 0, columns, e.modifiers)
			}
		}
		return
	}
	if !shown {return}
	if _, _, header := pane_header_hit(w, f32(e.x), f32(e.y)); header && pointed.content.kind != .Settings {
		return
	}
	switch pointed.content.kind {
	case .Settings:
		views.editor_wheel(&w.editor, settings_layout_for(w, pointed), f32(e.x), f32(e.y), rows)
		w.dirty = true
	case .Markdown:
		if pane := markdown_find(app, pointed.content.id); pane != nil {
			markdown_wheel(app, w, pane, pointed, f32(e.x), f32(e.y), rows)
		}
	case .Changes:
		if pane := changes_find(app, pointed.content.id); pane != nil {
			changes_wheel(app, w, pane, pointed, f32(e.x), f32(e.y), rows, columns, e.modifiers)
		}
	case .Terminal:
		if entry := pane_at(app, w, pointed.content, shown); entry != nil {
			term.scroll(entry.session, rows, e.modifiers, f32(e.x), f32(e.y))
			w.dirty = true
		}
	case .Web, .Neovim:
	}
}

@(private)
on_focus :: proc(app: ^App, w: ^Window, focused: bool) {
	// Windows can repeat an activation, so only a window that gains focus is reported.
	changed := w.focused != focused
	w.focused = focused
	w.dirty = true
	if focused {
		app.focus_jumps.window = w.id
		window_focus_note(app, w)
		if changed {app_event_push(app, .Window_Focused, Event_Window{w.id})}
	}
	window_notices_sync(app)
	if !focused {
		cursor_crossing_forget(w)
		if !gesture_cancel(app, w) {return}
		window_overlays_cancel(app, w, true)
	}
	if entry := focus_session(app, w); entry != nil {term.send_focus(entry.session, focused)}
	if reporter := focus_status(app, w); reporter != nil && !focused {status_focus_lost(app, reporter)}
	if entered, ok := w.focus_bracket.(Focus_Entered); ok {
		content_focus_changed(app, w, entered.content, .Window, focused)
	}
	if focused {status_focus_enter(app, w)}
}

// What the keyboard holds between events: the leader chord, the keys whose release is suppressed, the
// keymap's pending sequence and modes, and the keys whose press the keymap took.
Key_State :: struct {
	leader:      Leader,
	suppressed:  Suppressed_Keys,
	bindings:    commands.Key_State,
	key_until:   time.Tick,
	// Kept apart from `suppressed`, which other surfaces also set, so only the keymap's own keys have
	// their repeats swallowed and ordinary shortcuts still repeat.
	keymap_held: Suppressed_Keys,
}

// Leader chord mode: nil is Idle; Armed waits until `until` for the key that completes the chord.
Leader :: union {
	Leader_Armed,
}

Leader_Armed :: struct {
	until: time.Tick,
}

LEADER_TIMEOUT :: 2 * time.Second

leader_armed :: proc(w: ^Window) -> bool {
	return w.leader != nil
}

leader_deadline :: proc(w: ^Window) -> (time.Tick, bool) {
	armed, ok := w.leader.(Leader_Armed)
	return armed.until, ok
}

@(private)
leader_arm :: proc(w: ^Window, now: time.Tick) {
	w.leader = Leader_Armed{time.tick_add(now, LEADER_TIMEOUT)}
	w.dirty = true
}

@(private)
leader_cancel :: proc(w: ^Window) {
	if w.leader != nil {w.dirty = true}
	w.leader = nil
}

// Returns to Idle once the chord window has passed; a key arriving later is not part of a chord.
@(private)
leader_expire :: proc(w: ^Window, now: time.Tick) {
	if until, armed := leader_deadline(w); armed && time.tick_diff(now, until) <= 0 {leader_cancel(w)}
}

// Literal: the leader was pressed twice, so the caller delivers that key to whatever has the keyboard.
@(private)
Leader_Result :: enum {
	None,
	Consumed,
	Literal,
}

// Every surface that takes keys calls this first, except while a shortcut field records keys.
@(private)
leader_key :: proc(app: ^App, w: ^Window, e: input.Key_Event) -> Leader_Result {
	if !e.pressed || input.is_modifier_key(e.key) {return .None}
	leader, enabled := app.leader.?
	is_leader := enabled && commands.shortcut_matches(leader, e.key, e.modifiers, e.unshifted)
	// A held leader's repeats keep the chord armed.
	if leader_armed(w) && is_leader && e.repeat {return .Consumed}
	leader_expire(w, host.clock_now(&app.clock))
	if leader_armed(w) {
		leader_cancel(w)
		key_suppress(w, e)
		if is_leader {return .Literal}
		if e.key == .Escape {return .Consumed}
		chord := e
		chord.modifiers += {.Leader}
		command := commands.find_by_key(&app.registry, chord.key, chord.modifiers, chord.unshifted)
		if command != nil && command_available(app, w, command.id) {
			run_window_command(app, w, command.id, .Key)
		}
		return .Consumed
	}
	if is_leader {
		key_suppress(w, e)
		if !e.repeat {leader_arm(w, host.clock_now(&app.clock))}
		return .Consumed
	}
	return .None
}

// While the chord is armed, the leader's name shows over the focused pane; otherwise the active key
// mode's name or the pending key sequence does.
window_leader_draw :: proc(app: ^App, w: ^Window) -> render.Build_Status {
	chord_buffer: [commands.SHORTCUT_TEXT_CAP]u8
	hint_buffer: [4 * commands.SHORTCUT_TEXT_CAP + 256]u8
	chord, hint := "", views.LEADER_STATUS_HINT
	if leader_armed(w) {
		leader, enabled := app.leader.?
		if !enabled {return .Ok}
		chord = commands.shortcut_text(leader, chord_buffer[:])
	} else {
		hint = key_mode_text(w, hint_buffer[:])
		if hint == "" {return .Ok}
	}
	tree := window_tree(w)
	if tree == nil {return .Ok}
	for pane in w.panes {
		if pane.node != tree.focus {continue}
		r := pane.rect
		return views.leader_status_draw(
			&w.list,
			&w.ui_text,
			app.theme,
			{r.x, r.y, r.width, r.height},
			chord,
			w.scale,
			hint,
		)
	}
	return .Ok
}

// Keys whose press a surface consumed, so their release must not reach the terminal. A set, because
// a second key can be pressed and consumed while the first is still held.
Suppressed_Keys :: [input.Key]bool

// The only writer of the suppression on a press: the surface consumed this key.
@(private)
key_suppress :: proc(w: ^Window, e: input.Key_Event) {
	if e.pressed {w.suppressed[e.key] = true}
}

key_suppressed :: proc(w: ^Window, key: input.Key) -> bool {
	return w.suppressed[key]
}

// Every key event passes here first. A release of a suppressed key ends its suppression and is
// consumed; a fresh press supersedes a suppression whose release went to another window.
@(private)
key_release_suppressed :: proc(w: ^Window, e: input.Key_Event) -> bool {
	held := w.suppressed[e.key]
	if !e.repeat {w.suppressed[e.key] = false}
	return held && !e.pressed
}
