package views_test

import "aio:views"
import "core:testing"
import "cosmos:font"
import "cosmos:glyphs"
import "cosmos:render"
import fixtures "../fixtures"
import "cosmos:testkit"
import "cosmos:ui"

@(private = "file")
STRIP :: render.Rect{100, 50, 1000, 32}

// A place's strip is the title bar's tab strip: its tabs share the room up to the same widest, with no
// least width and no overflow, and + right after the last; their tiles start at the strip's left edge, the
// plate's, and stand on its bottom edge; the strip keeps empty room past +, which drags the whole place.
@(test)
place_strip_bar_is_the_title_bar_strip_standing_on_the_plate :: proc(t: ^testing.T) {
	for scale in ([?]f32{1, 1.5}) {
		strip := render.Rect{STRIP.x, STRIP.y, STRIP.width * scale, views.PLACE_STRIP_HEIGHT * scale}
		bar := views.place_strip_bar(strip, 2, 0, {}, {}, scale)
		testing.expect_value(t, bar.count, 2)
		testing.expect_value(t, bar.tab_width, views.TAB_MAX_WIDTH * scale)
		testing.expect(t, bar.style.standing)
		first := views.tab_tile_rect(bar, bar.x, bar.tab_width, 0, scale)
		testing.expect_value(t, first.x, strip.x)
		testing.expect_value(t, first.y + first.height, strip.y + strip.height)
		add := views.tab_new_rect(bar)
		testing.expect_value(t, add.x, bar.x + 2 * bar.tab_width)
		testing.expect(t, add.x + add.width <= strip.x + strip.width - views.PLACE_STRIP_GRAB * scale)
		// Close sits on the tile's middle, and the underline 4 DIPs above the tile's bottom edge.
		close := views.tab_close_rect(bar, bar.x, scale)
		testing.expect_value(t, close.y + close.height / 2, first.y + first.height / 2)
		underline := views.tab_underline_rect(bar, bar.x, 0, scale)
		testing.expect_value(t, underline.y, first.y + first.height - 4 * scale)
	}
	// Many tabs shrink as the title bar's do, without a least width or an overflow list.
	many := views.place_strip_bar(STRIP, 40, 0, {}, {}, 1)
	testing.expect_value(t, many.count, 40)
	testing.expect(t, many.tab_width < 30)
	testing.expect_value(t, views.tab_close_rect(many, many.x, 1), render.Rect{})
	// A tab a drop offers takes its share of the room.
	offered := views.place_strip_bar(STRIP, 39, 1, {}, {}, 1)
	testing.expect_value(t, offered.tab_width, many.tab_width)
}

// A tab dropped on a strip goes before the first tab whose middle lies past the pointer.
@(test)
tab_bar_index_follows_tab_middles :: proc(t: ^testing.T) {
	bar := views.place_strip_bar(STRIP, 3, 0, {}, {}, 1)
	middle :: proc(bar: views.Tab_Bar, i: int) -> f32 {return bar.x + (f32(i) + 0.5) * bar.tab_width}
	testing.expect_value(t, views.tab_bar_index_at(bar, bar.x + 2), 0)
	testing.expect_value(t, views.tab_bar_index_at(bar, middle(bar, 0) + 1), 1)
	testing.expect_value(t, views.tab_bar_index_at(bar, middle(bar, 2) + 1), 3)
	testing.expect_value(t, views.tab_bar_index_at(bar, bar.x - 50), 0)
	testing.expect_value(t, views.tab_bar_index_at(bar, bar.x + 5000), 3)
}

// The selected tab of a place fills its tile with the plate's colour from its top down past the strip's
// bottom edge, where the plate below takes over, and draws no border; an app tab keeps its own fill and
// border. Everything else draws as an app tab does.
@(test)
place_tab_selected_runs_into_the_plate :: proc(t: ^testing.T) {
	fonts, err := font.system_create()
	if !testing.expect_value(t, err, font.Error.None) {return}
	defer font.system_destroy(fonts)
	device, device_error := render.device_create(.Warp)
	if !testing.expect_value(t, device_error, render.Error.None) {return}
	defer render.device_destroy(device)
	cache: glyphs.Cache
	glyphs.init(&cache, fonts, device)
	defer glyphs.destroy(&cache)
	text: ui.Text
	if !testing.expect(t, ui.text_init(&text, fonts, &cache, 14)) {return}
	list := render.draw_list_init()
	defer render.draw_list_destroy(&list)
	resolved, ok := testkit.bundled_theme_file(testkit.BUNDLED_THEMES[0])
	if !testing.expect(t, ok) {return}
	theme := views.theme_from(resolved, fixtures.default_interface())
	bar := views.place_strip_bar(STRIP, 2, 0, theme.window, theme.plate, 1)
	selected := views.Tab_Tile{title = "Shell", selected = true}
	testing.expect_value(t, views.tab_draw(&list, &text, theme, bar, bar.x, selected,
		0, 0, 1), render.Build_Status.Ok)
	tile := views.tab_tile_rect(bar, bar.x, bar.tab_width, 0, 1)
	plate, border := false, false
	for r in list.rects {
		if r.color == theme.plate && r.rect.y == tile.y && r.rect.y + r.rect.height > STRIP.y + STRIP.height {
			plate = true
		}
		border ||= r.color == theme.border
	}
	testing.expect(t, plate, "the selected tab runs into the plate")
	testing.expect(t, !border, "the selected tab and the plate share no edge")
	title := views.tab_bar_layout(0, 500, 1, 2)
	render.draw_list_reset(&list)
	testing.expect_value(t, views.tab_draw(&list, &text, theme, title, 0, {title = "Shell", selected = true},
		0, 0, 1), render.Build_Status.Ok)
	active := false
	for r in list.rects {active ||= r.color == theme.tab_active}
	testing.expect(t, active)
}
