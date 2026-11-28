package views_test

import "core:math"
import "core:testing"
import "cosmos:render"
import "aio:views"
import "cosmos:ui"

@(private = "file")
inside :: proc(inner, outer: render.Rect) -> bool {
	return inner.x >= outer.x - 0.01 && inner.y >= outer.y - 0.01 &&
		inner.x + inner.width <= outer.x + outer.width + 0.01 &&
		inner.y + inner.height <= outer.y + outer.height + 0.01
}

// As the taskbar previews windows (WORK-686): one tile for each hidden pane, side by side under the glyph
// and ending at its right, each thumbnail in its pane's shape and inside its tile, under the tile's row.
// The shown pane gets no tile.
@(test)
hidden_panes_flyout_tiles_keep_each_pane_shape :: proc(t: ^testing.T) {
	scale := f32(1.5)
	glyph := render.Rect{1500, 40, 28 * scale, 24 * scale}
	panes := []views.Hidden_Pane {
		{size = {800, 870}, shown = true},
		{size = {800, 420}},
		{size = {800, 420}},
		{size = {400, 870}},
	}
	tiles: [4]views.Hidden_Panes_Tile
	surface := views.hidden_panes_flyout_layout(glyph, panes, 2000, 1200, scale, tiles[:])
	testing.expect_value(t, tiles[0], views.Hidden_Panes_Tile{})
	testing.expect(t, surface.y >= glyph.y + glyph.height, "the flyout hangs under the glyph")
	testing.expect(t, math.abs(surface.x + surface.width - (glyph.x + glyph.width + ui.SPACE_1 * scale)) < 1,
		"the flyout ends just past the glyph")
	for tile, i in tiles[1:] {
		pane := panes[i + 1]
		thumb := tile.thumbnail
		testing.expectf(t, inside(tile.rect, surface) && inside(thumb, tile.rect), "%d: nested", i + 1)
		testing.expectf(t, thumb.y >= tile.title.y + tile.title.height, "%d: under its row", i + 1)
		testing.expectf(t, math.abs(thumb.width / thumb.height - pane.size.x / pane.size.y) < 0.02,
			"%d: keeps the pane's shape", i + 1)
		testing.expectf(t, thumb.width <= 200 * scale + 0.5 && thumb.height <= 125 * scale + 0.5,
			"%d: fits the thumbnail box", i + 1)
		testing.expect_value(t, tile.rect.y, tiles[1].rect.y)
	}
	testing.expect(t, tiles[1].rect.x + tiles[1].rect.width < tiles[2].rect.x, "tiles run left to right")
}

// A window too narrow for the row shrinks the tiles, then wraps them into rows, always inside the window.
@(test)
hidden_panes_flyout_fits_the_window :: proc(t: ^testing.T) {
	scale := f32(1)
	glyph := render.Rect{560, 40, 28, 24}
	panes := make([]views.Hidden_Pane, 9, context.temp_allocator)
	for &pane in panes {pane.size = {640, 400}}
	panes[0].shown = true
	tiles := make([]views.Hidden_Panes_Tile, len(panes), context.temp_allocator)
	window := render.Rect{0, 0, 600, 900}
	surface := views.hidden_panes_flyout_layout(glyph, panes, window.width, window.height, scale, tiles)
	testing.expect(t, inside(surface, window), "the flyout stays inside the window")
	rows: map[f32]bool
	defer delete(rows)
	for tile in tiles[1:] {
		testing.expect(t, inside(tile.rect, surface))
		testing.expect(t, tile.thumbnail.width < 200, "the tiles shrink")
		rows[tile.rect.y] = true
	}
	testing.expect(t, len(rows) > 1, "the tiles wrap into rows")
}
