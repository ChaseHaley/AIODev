package views

import "cosmos:render"
import "cosmos:theme"

// A theme's glass: whether the app draws it frosted over the desktop wallpaper, and its levels. A
// theme without glass leaves `on` false and draws nothing glassy.
Glass :: struct {
	on:                          bool,
	brightness, softness, frost: f32, // 0..1 (frost 0.10..1)
}

// Shared frosted-glass parameters, in DIPs, copied from Clipmos so both apps speak one visual language.
GLASS_BLUR :: 24
GLASS_SATURATE :: 0.5
// A card on glass is a wash of the text colour at this alpha; a hover is the same wash, lighter.
GLASS_CARD_ALPHA :: 0.07
HOVER_FILL_ALPHA :: GLASS_CARD_ALPHA * 1.8
// The wallpaper behind the window is blurred and saturated at these levels (Clipmos AMBIENT_*).
BACKDROP_BLUR :: 24
BACKDROP_SATURATE :: 0.75

// The glass the theme resolves to, as levels. Frost is bounded by its slider so a stored value outside
// it still draws.
glass_from :: proc(t: theme.Theme) -> Glass {
	return {
		on = t.glass.on,
		brightness = f32(t.glass.brightness) / 100,
		softness = f32(t.glass.softness) / 100,
		frost = clamp(f32(t.glass.frost) / 100, 0.10, 1),
	}
}

// `c` with its alpha scaled by `k`, as Clipmos tints a theme colour for glass.
@(private)
color_alpha :: proc(c: render.Color, k: f32) -> render.Color {
	return {c.r, c.g, c.b, c.a * k}
}
