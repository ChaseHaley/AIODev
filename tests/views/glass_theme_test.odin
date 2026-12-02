package views_test

import "core:math"
import "core:testing"
import "aio:settings"
import "aio:views"
import "cosmos:render"
import "cosmos:testkit"
import "cosmos:ui"
import fixtures "../fixtures"

// The family theme's palette pink (palette.5), one end of the Aurora gradient.
@(private = "file")
GLASS_PINK :: render.Color{0.878, 0.608, 0.941, 1}

@(private = "file")
glass_settings :: proc(
	style: settings.Interface_Style,
	accent: settings.Glass_Accent,
	frost: int,
) -> settings.Interface_Settings {
	interface := fixtures.default_interface()
	interface.style = style
	interface.glass_accent = accent
	interface.glass_frost = frost
	return interface
}

@(private = "file")
with_alpha :: proc(c: render.Color, k: f32) -> render.Color {
	return {c.r, c.g, c.b, c.a * k}
}

@(private = "file")
mix :: proc(x, y: render.Color, t: f32) -> render.Color {
	return x + (y - x) * t
}

@(private = "file")
expect_color :: proc(t: ^testing.T, got, want: render.Color, what: string) {
	testing.expectf(
		t,
		math.abs(got.r - want.r) < 1e-6 &&
		math.abs(got.g - want.g) < 1e-6 &&
		math.abs(got.b - want.b) < 1e-6 &&
		math.abs(got.a - want.a) < 1e-6,
		"%s: %v, want %v",
		what,
		got,
		want,
	)
}

@(test)
glass_turns_on_only_for_desktop_and_bounds_frost :: proc(t: ^testing.T) {
	interface := fixtures.default_interface()
	testing.expect(t, !views.glass_from(interface).on, "the Opaque style draws no glass")
	interface.style = .Desktop
	interface.glass_frost = 4
	testing.expect_value(t, views.glass_from(interface).on, true)
	testing.expectf(
		t,
		math.abs(views.glass_from(interface).frost - 0.10) < 1e-6,
		"frost below the slider's span is drawn at its floor",
	)
	interface.glass_frost = 140
	testing.expect_value(t, views.glass_from(interface).frost, 1)
}

@(test)
opaque_style_keeps_todays_theme :: proc(t: ^testing.T) {
	source := testkit.bundled_theme("studio-dark")
	interface := glass_settings(.Opaque, .Vibrancy, 35)
	got := views.theme_from(source, interface)
	want := ui.theme_from(source, f32(interface.hover_lift), f32(interface.hover_gloss))
	testing.expect(t, !got.glass.on)
	testing.expect_value(t, got.window, want.window)
	testing.expect_value(t, got.surface, want.surface)
	testing.expect_value(t, got.pane, want.pane)
	testing.expect_value(t, got.tab_bar, want.tab_bar)
	testing.expect_value(t, got.accent, want.accent)
	testing.expect_value(t, got.accent_text, want.accent_text)
	testing.expect_value(t, got.selection, want.selection)
	testing.expect_value(t, got.text_selection, want.text_selection)
	want_ink, want_recolour := want.text_selection_text.?
	got_ink, got_recolour := got.text_selection_text.?
	testing.expect_value(t, got_recolour, want_recolour)
	if want_recolour {testing.expect_value(t, got_ink, want_ink)}
	testing.expect_value(t, got.focus, want.focus)
	testing.expect_value(t, got.tab_active, want.tab_active)
	testing.expect_value(t, got.tab_active_text, want.tab_active_text)
	testing.expect_value(t, got.tab_indicator, want.tab_indicator)
	testing.expect_value(t, got.rail_active, want.rail_active)
	testing.expect_value(t, got.pane_focus, want.pane_focus)
	testing.expect_value(t, got.hover, want.hover)
	testing.expect_value(t, got.hover_lift, want.hover_lift)
	testing.expect_value(t, got.hover_gloss, want.hover_gloss)
	testing.expect_value(t, got.glass_blur, 0)
	testing.expect_value(t, got.glass_saturate, 0)
	// The plate is still the theme's own accent mix.
	m: f32 = source.light ? 0.12 : 0.17
	plate := want.window + (want.accent - want.window) * m
	plate.a = 1
	testing.expect_value(t, got.plate, plate)
}

@(test)
desktop_vibrancy_draws_flat_glass_surfaces :: proc(t: ^testing.T) {
	source := testkit.bundled_theme("studio-dark")
	interface := glass_settings(.Desktop, .Vibrancy, 35)
	got := views.theme_from(source, interface)
	testing.expect(t, got.glass.on)
	testing.expect_value(t, got.glass.accent, settings.Glass_Accent.Vibrancy)
	testing.expectf(t, math.abs(got.glass.frost - 0.35) < 1e-6, "frost %v", got.glass.frost)
	// Vibrancy takes its tint from the wallpaper, so its ink is the theme's text colour.
	testing.expect_value(t, got.accent, got.text)
	testing.expect_value(t, got.accent_text, got.window)
	testing.expect_value(t, got.selection, with_alpha(got.text, 0.10))
	testing.expect_value(t, got.text_selection, with_alpha(got.text, 0.22))
	_, recolour := got.text_selection_text.?
	testing.expect(t, !recolour, "selected text keeps the theme's own ink")
	testing.expect_value(t, got.focus, with_alpha(got.accent, 0.5))
	// Selected chips are frosted ink washes with the accent line, not opaque blocks.
	testing.expect_value(t, got.tab_active, with_alpha(got.text, 0.09))
	testing.expect_value(t, got.tab_active_text, got.text)
	testing.expect_value(t, got.tab_indicator, got.accent)
	testing.expect_value(t, got.rail_active, with_alpha(got.text, 0.09))
	testing.expect_value(t, got.pane_focus, with_alpha(got.accent, 0.6))
	// Hover is a flat wash, not a lifted, glossy tile.
	testing.expect_value(t, got.hover, with_alpha(got.text, views.HOVER_FILL_ALPHA))
	testing.expect_value(t, got.hover_lift, 0)
	testing.expect_value(t, got.hover_gloss, 0)
	// Panes and surfaces are the theme's colours at the frost's alpha; the tab strip shows the backdrop.
	testing.expect_value(t, got.surface.a, got.glass.frost)
	testing.expect_value(t, got.pane.a, got.glass.frost)
	testing.expect_value(t, got.tab_bar.a, 0)
	testing.expect_value(t, got.glass_blur, f32(views.GLASS_BLUR))
	testing.expect_value(t, got.glass_saturate, f32(views.GLASS_SATURATE))
	// The plate and its steps are washes of ink on glass, not the opaque theme's accent mixes.
	washes := [3]f32{0.08, 0.12, 0.16}
	for k, i in washes {
		testing.expect_value(t, got.plate_steps[i], with_alpha(got.text, k))
	}
	testing.expect_value(t, got.plate, got.plate_steps[0])
}

@(test)
aurora_accent_is_the_mix_of_its_ends :: proc(t: ^testing.T) {
	source := testkit.bundled_theme("studio-dark")
	interface := glass_settings(.Desktop, .Aurora, 35)
	got := views.theme_from(source, interface)
	testing.expect_value(t, got.glass.accent, settings.Glass_Accent.Aurora)
	original := ui.theme_from(source, f32(interface.hover_lift), f32(interface.hover_gloss))
	from := mix(original.accent, GLASS_PINK, 0.55)
	to := mix(original.accent, original.info, 0.8)
	expect_color(t, got.glass.aurora_from, from, "Aurora from")
	expect_color(t, got.glass.aurora_to, to, "Aurora to")
	testing.expect_value(t, got.accent, mix(got.glass.aurora_from, got.glass.aurora_to, 0.5))
	testing.expect_value(t, got.selection, with_alpha(got.accent, 0.16))
	testing.expect_value(t, got.text_selection, with_alpha(got.accent, 0.35))
	testing.expect_value(t, got.focus, with_alpha(got.accent, 0.5))
}

@(test)
full_frost_solidifies_surfaces_and_forces_aurora :: proc(t: ^testing.T) {
	source := testkit.bundled_theme("studio-light")
	interface := glass_settings(.Desktop, .Vibrancy, 100)
	got := views.theme_from(source, interface)
	testing.expect(t, got.glass.on)
	testing.expect_value(t, got.glass.frost, 1)
	// Solid glass has no wallpaper tint to borrow, so the accent is Aurora, as Clipmos draws it.
	testing.expect_value(t, got.glass.accent, settings.Glass_Accent.Aurora)
	testing.expect_value(t, got.surface.a, 1)
	testing.expect_value(t, got.pane.a, 1)
	testing.expect_value(t, got.window.a, 1)
	testing.expect_value(t, got.tab_bar.a, 0)
	testing.expect_value(t, got.accent, mix(got.glass.aurora_from, got.glass.aurora_to, 0.5))
	// Nothing shows through a solid surface, so floating panels skip the blur.
	testing.expect_value(t, got.glass_blur, 0)
}
