package views

import "aio:settings"
import "cosmos:render"

// The frosted-glass style: a look independent of the colour theme, as in Clipmos. Under the Opaque
// style `on` is false and nothing glassy draws.
Glass :: struct {
	on:                          bool, // interface.style == .Desktop
	accent:                      settings.Glass_Accent,
	brightness, softness, frost: f32, // 0..1 (frost 0.10..1)
	// Aurora's gradient ends, valid when on and accent == .Aurora.
	aurora_from, aurora_to:      render.Color,
}

// Shared frosted-glass parameters, in DIPs, copied from Clipmos so both apps speak one visual language.
GLASS_BLUR :: 24
GLASS_SATURATE :: 0.5
// A card on glass is a wash of the text colour at this alpha; a hover is the same wash, lighter.
GLASS_CARD_ALPHA :: 0.07
HOVER_FILL_ALPHA :: GLASS_CARD_ALPHA * 1.8
ISLAND_RADIUS :: 14
ISLAND_GAP :: 10
// The wallpaper behind the window is blurred and saturated at these levels (Clipmos AMBIENT_*).
BACKDROP_BLUR :: 24
BACKDROP_SATURATE :: 0.75
// The family theme's palette pink (palette.5), one end of the Aurora gradient.
AURORA_PINK :: render.Color{0.878, 0.608, 0.941, 1}

// The glass settings as levels. Frost is bounded by its slider so a stored value outside it still draws.
glass_from :: proc(interface: settings.Interface_Settings) -> Glass {
	return {
		on = interface.style == .Desktop,
		accent = interface.glass_accent,
		brightness = f32(interface.backdrop_brightness) / 100,
		softness = f32(interface.backdrop_softness) / 100,
		frost = clamp(f32(interface.glass_frost) / 100, 0.10, 1),
	}
}

// `c` with its alpha scaled by `k`, as Clipmos tints a theme colour for glass.
@(private)
color_alpha :: proc(c: render.Color, k: f32) -> render.Color {
	return {c.r, c.g, c.b, c.a * k}
}

// The colour `t` of the way from `x` to `y`, channel by channel, as Clipmos builds the Aurora ends.
@(private)
color_mix :: proc(x, y: render.Color, t: f32) -> render.Color {
	return x + (y - x) * t
}
