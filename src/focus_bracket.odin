package main

import "aio:layout"
import "aio:term"
import "aio:views"
import "cosmos:ui"
import "cosmos:host"

// Which pane holds a window's focus. Entered names the pane whose terminal hears the window's focus
// reports and whose finished work counts as seen; nil is Left, the gap while the window changes what
// it shows, after the old pane heard its focus-out and before any pane hears a focus-in. The procs in
// this file are the only writers.
Focus_Bracket :: union {
	Focus_Entered,
}

Focus_Entered :: struct {
	content: layout.Content,
}

// A pane's content hearing focus change: it left the pane, entered one, or its window gained or lost it.
Content_Focus_Change :: enum u8 {
	Leave,
	Enter,
	Window,
}

// Tells the entered pane's kind what the change means for it, so every focusable kind hears all three.
@(private)
content_focus_changed :: proc(
	app: ^App,
	w: ^Window,
	content: layout.Content,
	change: Content_Focus_Change,
	focused: bool,
) {
	switch content.kind {
	case .Web:
		switch change {
		case .Leave:
			web_focus_leave(app, w, content)
		case .Enter:
			web_focus_enter(app, w, content)
		case .Window:
		}
	case .Neovim:
		neovim_focus_changed(app, content, focused)
	case .Terminal, .Settings, .Markdown, .Changes:
	}
}

// A new window holds the pane it opens on. Nothing is reported: the window has no focus yet, and
// whatever the pane heard last came from the window or pane it was shown in before.
focus_init :: proc(w: ^Window) {
	content, shown := window_focused_content(w)
	w.focus_bracket = shown ? Focus_Entered{content} : nil
}

// Takes focus from the entered pane before the window changes what it shows: the pane hears a
// focus-out, and the window drops everything that belonged to it. A window that has left already
// stays as it is, so a second leave reports nothing twice.
focus_leave :: proc(app: ^App, w: ^Window) {
	entered, ok := w.focus_bracket.(Focus_Entered)
	if !ok {return}
	w.focus_bracket = nil
	views.editor_theme_delete_disarm(&w.editor)
	window_overlays_cancel(app, w)
	entry := workspace_session_for_content(app, entered.content)
	if reporter := content_status(app, entered.content, entry); reporter != nil {
		status_focus_leave(app, w, reporter)
	}
	content_focus_changed(app, w, entered.content, .Leave, false)
	leader_cancel(w)
	if entry != nil {term.send_focus(entry.session, false)}
	if ui.find_is_open(&w.find) {
		if target := find_target_content(app, entered.content, entry); target != nil {
			find_close(app, w, target)
		}
	}
	selection_cancel(w)
	divider_cancel(w)
	w.wheel_remainder = 0
	paste_confirm_cancel(app, w)
}

// Gives focus to the pane the window now shows, leaving first a different pane that still holds it.
// The pane that holds it already hears nothing again; the window is refreshed either way.
focus_enter :: proc(app: ^App, w: ^Window) {
	app.events_focus = true
	content, shown := window_focused_content(w)
	if entered, ok := w.focus_bracket.(Focus_Entered); ok && (!shown || entered.content != content) {
		focus_leave(app, w)
	}
	if shown && w.focus_bracket == nil {
		w.focus_bracket = Focus_Entered{content}
		if entry := workspace_session_for_content(app, content); entry != nil {
			term.send_focus(entry.session, w.focused)
		}
		content_focus_changed(app, w, content, .Enter, w.focused)
	}
	host.blink_reset(&w.cursor_blink, host.clock_now(&app.clock))
	status_focus_enter(app, w)
	w.dirty = true
	window_update_title(app, w)
}

// The session of the entered pane, which hears the window gain and lose focus. Nil while the window
// has left its pane, whose replacement reports the window's focus as it enters.
focus_session :: proc(app: ^App, w: ^Window) -> ^Session_Entry {
	entered, ok := w.focus_bracket.(Focus_Entered)
	return ok ? workspace_session_for_content(app, entered.content) : nil
}

// The program status of the entered pane, which the window losing focus has read up to then.
focus_status :: proc(app: ^App, w: ^Window) -> ^Session_Entry {
	entered, ok := w.focus_bracket.(Focus_Entered)
	if !ok {return nil}
	return content_status(app, entered.content, workspace_session_for_content(app, entered.content))
}

// What the window's focused pane shows; false while it shows no tab or its focus is not a pane.
window_focused_content :: proc(w: ^Window) -> (layout.Content, bool) {
	tree := window_tree(w)
	if tree == nil {return {}, false}
	return layout.focused_content(tree)
}
