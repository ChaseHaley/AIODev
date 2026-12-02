package main

import "aio:views"
import "core:math"
import "cosmos:host"
import "cosmos:platform"
import "cosmos:render"

// Each window uploads its own copy of the wallpaper behind its monitor, so two windows on different
// screens keep the right image. The key's top bits stay clear of render's rendered and target spaces.
@(private = "file")
BACKDROP_IMAGE_KEY :: u64(0x0047_4c41_5353_0000)

// Draws w's first layers: the window color, the desktop wallpaper blurred behind the window and a veil
// of the window color over it, then a fresh layer for the frame's content. The wallpaper is aligned to
// the window's screen rect, so it stays put as the window moves and as a workspace switch shrinks the
// content over it. A backdrop that cannot be read leaves the window color alone, as Opaque draws.
glass_backdrop_draw :: proc(app: ^App, w: ^Window) {
	full := render.Rect{0, 0, f32(w.width), f32(w.height)}
	if render.push_layer(&w.list, full) != .None {return}
	glass_fill(w, full, app.theme.window)
	glass := app.theme.glass
	if !glass.on || glass.brightness <= 0 || full.width <= 0 || full.height <= 0 {return}
	if w.backdrop.key == 0 {host.wallpaper_init(&w.backdrop, BACKDROP_IMAGE_KEY + u64(w.id))}
	sigma := math.round(views.BACKDROP_BLUR * w.scale * glass.softness)
	key, has_texture := host.wallpaper_blurred(
		&w.backdrop,
		&app.platform,
		w.id,
		app.device,
		sigma,
		views.BACKDROP_SATURATE,
	)
	dst, uv: render.Rect
	has_wallpaper := false
	if has_texture {
		if client, err := platform.window_client_screen_rect(&app.platform, w.id); err == .None {
			dst, uv, has_wallpaper = host.wallpaper_crop(w.backdrop, client)
		}
	}
	drew := false
	if has_wallpaper {
		if w.backdrop.position == .Fit || w.backdrop.position == .Center {
			glass_letterbox(w, full, dst, w.backdrop.background)
		}
		_ = render.push_image(&w.list, {rect = dst, uv = uv, key = key})
		drew = true
	} else if w.backdrop.loaded {
		// The desktop has only a solid color, or the window sits outside the image: fill what the image
		// would have covered.
		glass_fill(w, full, w.backdrop.background)
		drew = true
	}
	if !drew {return}
	if veil := clamp(1 - glass.brightness, 0, 1); veil > 0 {
		color := app.theme.window
		color.a = veil
		glass_fill(w, full, color)
	}
	_ = render.push_layer(&w.list, full)
}

// The wallpaper behind the desktop changed, or the device that held it was lost: every window reloads
// its backdrop on its next frame.
glass_invalidate_all :: proc(app: ^App) {
	for w in app.windows {host.wallpaper_invalidate(&w.backdrop)}
}

// A live wallpaper backdrop is a snapshot of an animating desktop, and live wallpaper apps change scenes
// without Wallpaper_Event, so a window that gains focus refetches it on its next frame. A file wallpaper
// changes only with Wallpaper_Event, so it stays cached.
glass_window_activated :: proc(app: ^App, w: ^Window) {
	if !app.theme.glass.on || !w.backdrop.live {return}
	host.wallpaper_invalidate(&w.backdrop)
	w.dirty = true
}

@(private = "file")
glass_fill :: proc(w: ^Window, r: render.Rect, color: render.Color) {
	if r.width <= 0 || r.height <= 0 || color.a <= 0 {return}
	_ = render.push_rect(&w.list, {rect = r, color = color})
}

// Fills the window around `inner` in the desktop color, for the wallpaper positions that letterbox.
@(private = "file")
glass_letterbox :: proc(w: ^Window, outer, inner: render.Rect, color: render.Color) {
	if inner.y > outer.y {
		glass_fill(w, {outer.x, outer.y, outer.width, inner.y - outer.y}, color)
	}
	inner_bottom := inner.y + inner.height
	outer_bottom := outer.y + outer.height
	if inner_bottom < outer_bottom {
		glass_fill(w, {outer.x, inner_bottom, outer.width, outer_bottom - inner_bottom}, color)
	}
	if inner.x > outer.x {
		glass_fill(w, {outer.x, inner.y, inner.x - outer.x, inner.height}, color)
	}
	inner_right := inner.x + inner.width
	outer_right := outer.x + outer.width
	if inner_right < outer_right {
		glass_fill(w, {inner_right, inner.y, outer_right - inner_right, inner.height}, color)
	}
}
