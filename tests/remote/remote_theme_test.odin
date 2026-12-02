package remote_test

import "core:testing"
import "aio:views"
import "cosmos:testkit"
import fixtures "../fixtures"

// The Remote access page writes a #rrggbb colour only at an opaque alpha; below it the colour is
// rgba. The page has no wallpaper behind its chrome, so a glass theme must reach it as a plain
// window would draw it, never frosted.
@(private)
OPAQUE :: 0.996

@(test)
glass_theme_reaches_the_remote_page_without_its_frost :: proc(t: ^testing.T) {
	source := testkit.bundled_theme("studio-glass")
	interface := fixtures.default_interface()
	frosted := views.theme_from(source, interface)
	testing.expect(t, frosted.glass.on, "the bundled theme turns glass on")
	testing.expect(t, frosted.pane.a < OPAQUE, "the window frosts its pane")
	testing.expect(t, frosted.surface.a < OPAQUE, "the window frosts its surface")
	testing.expect(t, frosted.tab_bar.a < OPAQUE, "the window frosts its chrome")

	page := views.theme_without_glass(source, interface)
	testing.expect(t, !page.glass.on, "the page draws no glass")
	testing.expectf(t, page.pane.a >= OPAQUE, "pane %v is not opaque", page.pane)
	testing.expectf(t, page.surface.a >= OPAQUE, "surface %v is not opaque", page.surface)
	testing.expectf(t, page.tab_bar.a >= OPAQUE, "chrome %v is not opaque", page.tab_bar)

	// The page gets the theme's own colours, the ones a plain window draws.
	plain := source
	plain.glass.on = false
	want := views.theme_from(plain, interface)
	testing.expect_value(t, page.pane, want.pane)
	testing.expect_value(t, page.surface, want.surface)
	testing.expect_value(t, page.tab_bar, want.tab_bar)
	testing.expect_value(t, page.hover, want.hover)
}

@(test)
plain_theme_reaches_the_remote_page_unchanged :: proc(t: ^testing.T) {
	source := testkit.bundled_theme("studio-dark")
	interface := fixtures.default_interface()
	testing.expect(t, !source.glass.on, "the bundled theme draws no glass")
	want := views.theme_from(source, interface)
	page := views.theme_without_glass(source, interface)
	testing.expect(t, !page.glass.on)
	testing.expect_value(t, page.window, want.window)
	testing.expect_value(t, page.pane, want.pane)
	testing.expect_value(t, page.surface, want.surface)
	testing.expect_value(t, page.tab_bar, want.tab_bar)
	testing.expect_value(t, page.hover, want.hover)
	testing.expect_value(t, page.tab_active, want.tab_active)
	testing.expect_value(t, page.accent, want.accent)
}
