package views_test

import "aio:views"
import "core:testing"
import "cosmos:render"

@(private = "file")
STRIP :: render.Rect{100, 50, 1000, 32}

// Tabs start at the plate's left edge and stand on the strip's bottom edge, sharing its room up to their
// widest with + right after the last; the strip keeps empty room past +, which drags the whole place.
@(test)
place_strip_tabs_stand_on_the_plate_up_to_their_widest :: proc(t: ^testing.T) {
	s := views.place_strip_layout(STRIP, 2, 1, 1)
	testing.expect_value(t, s.count, 2)
	testing.expect_value(t, s.slots[0].x, STRIP.x)
	testing.expect_value(t, s.slots[0].width, views.PLACE_TAB_MAX_WIDTH)
	testing.expect_value(t, s.slots[0].y + s.slots[0].height, STRIP.y + STRIP.height)
	testing.expect_value(t, s.slots[0].height, views.PLACE_TAB_HEIGHT)
	testing.expect(t, s.slots[1].x >= s.slots[0].x + s.slots[0].width, "tabs stand apart")
	testing.expect(t, s.add.x >= s.slots[1].x + s.slots[1].width)
	testing.expect_value(t, s.overflow, render.Rect{})
	end := STRIP.x + STRIP.width
	testing.expect_value(t, views.place_strip_hit(s, end - 4, STRIP.y + 20), nil)
	scaled := views.place_strip_layout({0, 0, 3000, 64}, 2, 0, 2)
	testing.expect_value(t, scaled.slots[0].width, 2 * views.PLACE_TAB_MAX_WIDTH)
}

// Tabs that no longer fit at their narrowest go to the overflow list at the strip's end; the shown tab
// always stays among those placed.
@(test)
place_strip_overflows_keeping_the_shown_tab :: proc(t: ^testing.T) {
	narrow := render.Rect{0, 0, 400, 32}
	first := views.place_strip_layout(narrow, 9, 0, 1)
	testing.expect(t, first.count < 9)
	testing.expect(t, first.overflow.width > 0)
	testing.expect_value(t, first.first, 0)
	testing.expect(t, first.slots[0].width >= views.PLACE_TAB_MIN_WIDTH)
	last := first.slots[first.count - 1]
	testing.expect(t, first.add.x + first.add.width <= first.overflow.x, "+ stays left of the overflow")
	testing.expect(t, last.x + last.width <= first.add.x)
	shown := views.place_strip_layout(narrow, 9, 8, 1)
	testing.expect_value(t, shown.first + shown.count, 9)
	hit := views.place_strip_hit(shown, shown.overflow.x + 4, shown.overflow.y + 4)
	testing.expect_value(t, hit, views.Place_Strip_Target(views.Place_Tab_Overflow{}))
}

// Each part of the strip hit tests as itself: a tab by its place in tab order, its close button at its
// right end, + and the empty part.
@(test)
place_strip_hit_finds_tabs_close_and_add :: proc(t: ^testing.T) {
	s := views.place_strip_layout(STRIP, 3, 0, 1)
	for i in 0 ..< 3 {
		slot := s.slots[i]
		testing.expect_value(t, views.place_strip_hit(s, slot.x + 4, slot.y + 4), views.Place_Strip_Target(views.Place_Tab{i}))
		close := views.place_tab_close_rect(slot, 1)
		testing.expect(t, close.x + close.width <= slot.x + slot.width)
		at := views.place_strip_hit(s, close.x + close.width / 2, close.y + close.height / 2)
		testing.expect_value(t, at, views.Place_Strip_Target(views.Place_Tab_Close{i}))
	}
	add := views.place_strip_hit(s, s.add.x + 4, s.add.y + 4)
	testing.expect_value(t, add, views.Place_Strip_Target(views.Place_Tab_Add{}))
	testing.expect_value(t, views.place_strip_hit(s, STRIP.x + 4, STRIP.y + 1), nil)
	testing.expect_value(t, views.place_strip_hit(s, STRIP.x + 4, STRIP.y - 1), nil)
}

// A drop goes before the first tab whose middle lies past the pointer; a tab moved along its own strip is
// left out of the count.
@(test)
place_strip_drop_index_follows_tab_middles :: proc(t: ^testing.T) {
	s := views.place_strip_layout(STRIP, 3, 0, 1)
	middle :: proc(s: views.Place_Strip, i: int) -> f32 {return s.slots[i].x + s.slots[i].width / 2}
	testing.expect_value(t, views.place_strip_index_at(s, s.slots[0].x + 2), 0)
	testing.expect_value(t, views.place_strip_index_at(s, middle(s, 0) + 1), 1)
	testing.expect_value(t, views.place_strip_index_at(s, middle(s, 2) + 1), 3)
	testing.expect_value(t, views.place_strip_index_at(s, middle(s, 0) - 1, skip = 0), 0)
	testing.expect_value(t, views.place_strip_index_at(s, middle(s, 0) + 1, skip = 0), 1)
	testing.expect_value(t, views.place_strip_index_at(s, middle(s, 2) + 1, skip = 0), 2)
}
