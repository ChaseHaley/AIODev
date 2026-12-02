package views

import "aio:settings"
import "cosmos:colour"
import "cosmos:render"
import "cosmos:ui"
import "cosmos:theme"

// Every interface colour, resolved from the settings theme: the roles Cosmos widgets draw with, which
// a view passes on as `theme.base`, and the colours only AIODev's views use.
Theme :: struct {
	using base:              ui.Theme,
	// The theme's glass, if it has any: `on` is false for a theme without it.
	glass:                   Glass,
	// Markdown code, inline code and frontmatter fills.
	code_background:         render.Color,
	// The colours of Markdown's elements.
	markdown:                Markdown_Colors,
	// The fills behind added and removed lines of a diff.
	diff_added, diff_removed: render.Color,
	// The terminal's 16 colours, which syntax colouring and per-agent tints take their hues from, so
	// every theme's code reads like its terminal.
	palette:                 [16]render.Color,
	// The plate under a place's shown tab and its selected tab in the strip (D-112, D-116): stepped accent
	// mix per nesting depth (1..3, capped at 3). `plate` is depth 1.
	plate:                   render.Color,
	plate_steps:             [3]render.Color,
}

// The interface theme from a resolved family theme and the interface settings that tune the hover.
theme_from :: proc(t: theme.Theme, interface: settings.Interface_Settings) -> Theme {
	c :: proc(t: theme.Theme, token: theme.Token) -> render.Color {
		value := t.colors[token]
		return colour.rgba(value.rgb, f32(value.a) / 255)
	}
	palette: [16]render.Color
	for &entry, i in palette {entry = c(t, theme.Token(int(theme.Token.Palette_0) + i))}
	base := ui.theme_from(t, f32(interface.hover_lift), f32(interface.hover_gloss))
	glass := glass_from(t)
	if glass.on {
		// Glass hovers with a flat wash of ink, not a lift or a gloss.
		base.hover_lift, base.hover_gloss = 0, 0
		base.hover = color_alpha(base.text, HOVER_FILL_ALPHA)
		// Glass surfaces are the theme's own colors at the frost's alpha, so the title bar, rail and dock
		// show the backdrop through their normal shapes. Solid frost hides what a blur would show, so it
		// blurs nothing.
		base.surface.a *= glass.frost
		base.pane.a *= glass.frost
		base.tab_bar.a *= glass.frost
		// An opaque active tab would sit as a solid block on the frosted title bar, so it takes the frost
		// too; a translucent one was authored for glass and keeps its own alpha.
		if base.tab_active.a == 1 {base.tab_active.a = glass.frost}
		if glass.frost < 1 {base.glass_blur, base.glass_saturate = GLASS_BLUR, GLASS_SATURATE}
	}
	steps: [3]render.Color
	if glass.on {
		// A place's plate is a frosted wash of ink on glass, stronger with each nesting depth.
		washes := [3]f32{0.08, 0.12, 0.16}
		for k, i in washes {steps[i] = color_alpha(base.text, k)}
	} else {
		mixes := t.light ? [3]f32{0.12, 0.20, 0.28} : [3]f32{0.17, 0.26, 0.35}
		for m, i in mixes {
			steps[i] = base.window + (base.accent - base.window) * m
			steps[i].a = 1
		}
	}
	return {
		base = base,
		glass = glass,
		palette = palette,
		plate = steps[0],
		plate_steps = steps,
		code_background = c(t, .Code_Background),
		markdown = markdown_colors_from(t),
		diff_added = c(t, .Diff_Added),
		diff_removed = c(t, .Diff_Removed),
	}
}

// The theme a surface with no wallpaper behind it draws, such as the Remote access page on a phone.
// Glass frosts its fills and flattens its hover over the desktop's backdrop, so without one the page
// takes the theme a plain window would draw: the same theme with its glass off.
theme_without_glass :: proc(t: theme.Theme, interface: settings.Interface_Settings) -> Theme {
	if !glass_from(t).on {return theme_from(t, interface)}
	plain := t
	plain.glass.on = false
	return theme_from(plain, interface)
}

