package main

import "cosmos:input"
import "cosmos:ui"

// Key, wheel, hit, hover and button handling the Activity panel's two menus share: each is a
// ui.Menu over the window's surface, owned by its overlay.

@(private)
activity_menus_key :: proc(
	app: ^App,
	w: ^Window,
	menu: ^ui.Menu,
	e: input.Key_Event,
) -> ui.Menu_Outcome {
	if !e.pressed {return .None}
	w.dirty = true
	outcome := ui.menu_key(menu, e)
	switch outcome {
	case .Changed:
		ui.menu_reveal(menu, f32(w.width), f32(w.height), w.scale)
	case .Closed:
		overlay_close(app, w)
	case .None, .Submenu, .Chosen:
	}
	return outcome
}

@(private)
activity_menus_wheel :: proc(w: ^Window, menu: ^ui.Menu, rows: int) {
	ui.menu_wheel(menu, rows)
	ui.menu_reveal(menu, f32(w.width), f32(w.height), w.scale)
	w.dirty = true
}

@(private)
activity_menus_hit :: proc(w: ^Window, menu: ^ui.Menu, x, y: f32) -> int {
	return ui.menu_hit(menu, x, y, f32(w.width), f32(w.height), w.scale)
}

@(private)
activity_menus_hover :: proc(app: ^App, w: ^Window, menu: ^ui.Menu, e: input.Mouse_Move_Event) {
	hit := activity_menus_hit(w, menu, f32(e.x), f32(e.y))
	enabled := hit >= 0 && menu.items[hit].enabled
	if enabled && hit != ui.menu_selected(menu) {
		ui.menu_select(menu, hit)
		w.dirty = true
	}
	pointer_set(app, w, enabled ? .Hand : .Arrow)
}

// A press on a row chooses it, and one outside the menu, or not with the left button, closes it.
// True when the press chose the row under it.
@(private)
activity_menus_button :: proc(
	app: ^App,
	w: ^Window,
	menu: ^ui.Menu,
	target: Pointer_Target,
	e: input.Mouse_Button_Event,
) -> bool {
	if !e.pressed {return false}
	gesture_swallow(w, e.button, target)
	hit := activity_menus_hit(w, menu, f32(e.x), f32(e.y))
	if hit < 0 || e.button != .Left {
		overlay_close(app, w)
		return false
	}
	if !menu.items[hit].enabled {return false}
	ui.menu_select(menu, hit)
	return true
}
