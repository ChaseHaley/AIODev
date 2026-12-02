package views_test

import "core:math"
import "core:testing"
import "aio:views"
import "cosmos:render"
import "cosmos:testkit"
import "cosmos:theme"
import "cosmos:ui"
import fixtures "../fixtures"

// A bundled theme with glass turned on at the given levels.
@(private = "file")
glass_theme :: proc(id: string, brightness, softness, frost: int) -> theme.Theme {
	t := testkit.bundled_theme(id)
	t.glass = {on = true, brightness = brightness, softness = softness, frost = frost}
	return t
}

@(private = "file")
with_alpha :: proc(c: render.Color, k: f32) -> render.Color {
	return {c.r, c.g, c.b, c.a * k}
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
glass_comes_from_the_theme_and_bounds_frost :: proc(t: ^testing.T) {
	source := testkit.bundled_theme("studio-dark")
	testing.expect(t, !views.glass_from(source).on, "a theme without glass draws none")

	levels := glass_theme("studio-dark", 40, 70, 4)
	glass := views.glass_from(levels)
	testing.expect(t, glass.on)
	testing.expectf(t, math.abs(glass.brightness - 0.40) < 1e-6, "brightness %v", glass.brightness)
	testing.expectf(t, math.abs(glass.softness - 0.70) < 1e-6, "softness %v", glass.softness)
	testing.expectf(
		t,
		math.abs(glass.frost - 0.10) < 1e-6,
		"frost below the level's span is drawn at its floor",
	)

	levels.glass.frost = 140
	testing.expect_value(t, views.glass_from(levels).frost, 1)
}

@(test)
non_glass_theme_keeps_todays_theme :: proc(t: ^testing.T) {
	source := testkit.bundled_theme("studio-dark")
	interface := fixtures.default_interface()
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
glass_theme_draws_flat_frosted_surfaces :: proc(t: ^testing.T) {
	source := glass_theme("studio-dark", 55, 100, 35)
	interface := fixtures.default_interface()
	got := views.theme_from(source, interface)
	want := ui.theme_from(source, f32(interface.hover_lift), f32(interface.hover_gloss))
	testing.expect(t, got.glass.on)
	testing.expectf(t, math.abs(got.glass.frost - 0.35) < 1e-6, "frost %v", got.glass.frost)
	// The theme's own colours apply; glass changes only fills and the hover.
	expect_color(t, got.accent, want.accent, "accent")
	expect_color(t, got.accent_text, want.accent_text, "accent text")
	expect_color(t, got.selection, want.selection, "selection")
	expect_color(t, got.focus, want.focus, "focus")
	expect_color(t, got.tab_active, with_alpha(want.tab_active, got.glass.frost), "active tab")
	expect_color(t, got.tab_active_text, want.tab_active_text, "active tab text")
	expect_color(t, got.tab_indicator, want.tab_indicator, "tab indicator")
	expect_color(t, got.rail_active, want.rail_active, "rail active")
	expect_color(t, got.pane_focus, want.pane_focus, "pane focus")
	// Hover is a flat wash, not a lifted, glossy tile.
	expect_color(t, got.hover, with_alpha(want.text, views.HOVER_FILL_ALPHA), "hover")
	testing.expect_value(t, got.hover_lift, 0)
	testing.expect_value(t, got.hover_gloss, 0)
	// Frosted surfaces are the theme's colours at the frost's alpha, the title bar included.
	expect_color(t, got.surface, with_alpha(want.surface, got.glass.frost), "surface")
	expect_color(t, got.pane, with_alpha(want.pane, got.glass.frost), "pane")
	expect_color(t, got.tab_bar, with_alpha(want.tab_bar, got.glass.frost), "tab bar")
	testing.expect_value(t, got.glass_blur, f32(views.GLASS_BLUR))
	testing.expect_value(t, got.glass_saturate, f32(views.GLASS_SATURATE))
	// Plates are washes of ink on glass, not the opaque theme's accent mixes.
	washes := [3]f32{0.08, 0.12, 0.16}
	for k, i in washes {
		expect_color(t, got.plate_steps[i], with_alpha(got.text, k), "plate step")
	}
	expect_color(t, got.plate, got.plate_steps[0], "plate")
}

@(test)
full_frost_is_solid_and_blurs_nothing :: proc(t: ^testing.T) {
	source := glass_theme("studio-light", 55, 100, 100)
	interface := fixtures.default_interface()
	got := views.theme_from(source, interface)
	want := ui.theme_from(source, f32(interface.hover_lift), f32(interface.hover_gloss))
	testing.expect(t, got.glass.on)
	testing.expect_value(t, got.glass.frost, 1)
	// Solid glass shows no backdrop, so the theme's own fills and accent stand as they are.
	expect_color(t, got.surface, want.surface, "surface")
	expect_color(t, got.pane, want.pane, "pane")
	expect_color(t, got.tab_bar, want.tab_bar, "tab bar")
	expect_color(t, got.accent, want.accent, "accent")
	// Nothing shows through a solid surface, so floating panels skip the blur.
	testing.expect_value(t, got.glass_blur, 0)
	testing.expect_value(t, got.glass_saturate, 0)
}

@(test)
glass_opaque_active_tab_takes_the_frost :: proc(t: ^testing.T) {
	// An opaque base theme keeps its active tab opaque, which glass would show as a solid block.
	source := glass_theme("tokyonight-night", 55, 100, 35)
	got := views.theme_from(source, fixtures.default_interface())
	want := ui.theme_from(source, 0, 0)
	testing.expectf(t, math.abs(want.tab_active.a - 1) < 1e-6, "the base tab is opaque")
	expect_color(t, got.tab_active, with_alpha(want.tab_active, got.glass.frost), "active tab")
}

@(test)
glass_translucent_active_tab_keeps_its_alpha :: proc(t: ^testing.T) {
	// Studio Glass authors its active tab as a translucent ink wash that already reads right on glass.
	source := testkit.bundled_theme("studio-glass")
	got := views.theme_from(source, fixtures.default_interface())
	want := ui.theme_from(source, 0, 0)
	testing.expect(t, got.glass.on, "the theme is glass")
	testing.expectf(t, want.tab_active.a < 1, "the base tab is translucent")
	expect_color(t, got.tab_active, want.tab_active, "active tab")
}

@(test)
non_glass_active_tab_stays_opaque :: proc(t: ^testing.T) {
	source := testkit.bundled_theme("tokyonight-night")
	got := views.theme_from(source, fixtures.default_interface())
	testing.expect(t, !got.glass.on)
	testing.expectf(t, math.abs(got.tab_active.a - 1) < 1e-6, "an opaque tab stays opaque without glass")
}
