package views_test

import "aio:views"
import "core:testing"
import "cosmos:render"
import "cosmos:ui"

@(private = "file")
HEADER_PANEL :: render.Rect{100, 50, 900, 28}

// Tabs take the room evenly up to their widest and Add tab follows the last; the room's empty rest is left.
@(test)
header_tabs_share_their_room_up_to_the_widest :: proc(t: ^testing.T) {
	room_end := HEADER_PANEL.x + 600
	tabs := views.header_tabs_layout(HEADER_PANEL, room_end, 2, 0, 1)
	testing.expect_value(t, tabs.count, 2)
	testing.expect_value(t, tabs.first, 0)
	testing.expect_value(t, tabs.pitch, views.HEADER_TAB_MAX_WIDTH)
	testing.expect_value(t, tabs.slots[0].x, HEADER_PANEL.x + ui.SPACE_1)
	testing.expect_value(t, tabs.slots[1].x, tabs.slots[0].x + tabs.pitch)
	testing.expect_value(t, tabs.add.x, tabs.slots[1].x + tabs.pitch)
	testing.expect_value(t, tabs.overflow, render.Rect{})
	testing.expect_value(t, tabs.slots[0].height, ui.HEIGHT_COMPACT)

	// Twice the scale: twice the widths.
	scaled := views.header_tabs_layout(HEADER_PANEL, HEADER_PANEL.x + 1200, 2, 0, 2)
	testing.expect_value(t, scaled.pitch, 2 * views.HEADER_TAB_MAX_WIDTH)
}

// Tabs shrink to fit; past their narrowest the rest go into the chevron at the row's end, and the shown tab
// stays among those shown.
@(test)
header_tabs_overflow_into_a_chevron_keeping_the_shown_tab :: proc(t: ^testing.T) {
	room_end := HEADER_PANEL.x + 300
	shrunk := views.header_tabs_layout(HEADER_PANEL, room_end, 4, 0, 1)
	testing.expect_value(t, shrunk.count, 4)
	testing.expect(t, shrunk.pitch < views.HEADER_TAB_MAX_WIDTH && shrunk.pitch >= views.HEADER_TAB_MIN_WIDTH)
	testing.expect_value(t, shrunk.overflow, render.Rect{})

	crowded := views.header_tabs_layout(HEADER_PANEL, room_end, 9, 8, 1)
	testing.expect(t, crowded.count < 9, "some tabs collapse")
	testing.expect(t, crowded.overflow.width > 0, "the chevron shows")
	testing.expect_value(t, crowded.overflow.x + crowded.overflow.width, room_end)
	testing.expect(t, crowded.pitch >= views.HEADER_TAB_MIN_WIDTH)
	testing.expect_value(t, crowded.first + crowded.count, 9)
	last := crowded.slots[crowded.count - 1]
	testing.expect(t, crowded.add.x >= last.x + last.width - 0.5 && crowded.add.x + crowded.add.width <= crowded.overflow.x)

	first := views.header_tabs_layout(HEADER_PANEL, room_end, 9, 0, 1)
	testing.expect_value(t, first.first, 0)
}

// A drop lands before the first tab whose middle lies past the pointer; along its own row the moved tab is
// left out.
@(test)
header_tabs_drop_index_follows_tab_middles :: proc(t: ^testing.T) {
	tabs := views.header_tabs_layout(HEADER_PANEL, HEADER_PANEL.x + 600, 3, 0, 1)
	middle :: proc(tabs: views.Header_Tabs, i: int) -> f32 {return tabs.slots[i].x + tabs.pitch / 2}
	testing.expect_value(t, views.header_tabs_index_at(tabs, tabs.slots[0].x + 2), 0)
	testing.expect_value(t, views.header_tabs_index_at(tabs, middle(tabs, 0) + 1), 1)
	testing.expect_value(t, views.header_tabs_index_at(tabs, middle(tabs, 2) + 1), 3)
	// Moving tab 0: the others close up, so the first slot's middle is now theirs.
	testing.expect_value(t, views.header_tabs_index_at(tabs, middle(tabs, 0) + 1, skip = 0), 1)
	testing.expect_value(t, views.header_tabs_index_at(tabs, middle(tabs, 0) - 1, skip = 0), 0)
	testing.expect_value(t, views.header_tabs_index_at(tabs, middle(tabs, 2), skip = 0), 2)
}

// A header with tabs hit tests them in place of its badge: a tab, its close button, Add tab, the empty rest.
@(test)
header_hit_test_finds_tab_row_parts :: proc(t: ^testing.T) {
	Buttons :: enum u8 {Close}
	l := views.header_layout(HEADER_PANEL, 1, bit_set[Buttons]{.Close}, bit_set[Buttons]{}, []Buttons{})
	tabs := views.header_tabs_layout(l.panel, l.title.x + l.title.width, 2, 1, 1)
	slot := tabs.slots[1]
	close := views.header_tab_close_rect(slot, 1)
	tab := views.header_hit_test(l, slot.x + 8, slot.y + 8, &tabs)
	testing.expect_value(t, tab, views.Header_Target(Buttons)(views.Header_Tab{1}))
	closing := views.header_hit_test(l, close.x + 2, close.y + 2, &tabs)
	testing.expect_value(t, closing, views.Header_Target(Buttons)(views.Header_Tab_Close{1}))
	add := views.header_hit_test(l, tabs.add.x + 4, tabs.add.y + 4, &tabs)
	testing.expect_value(t, add, views.Header_Target(Buttons)(views.Header_Tab_Add{}))
	empty := views.header_hit_test(l, tabs.add.x + tabs.add.width + 20, tabs.add.y + 4, &tabs)
	testing.expect_value(t, empty, nil)
	badge := views.header_hit_test(l, l.badge.x + 2, l.badge.y + 2, &tabs)
	testing.expect_value(t, badge, views.Header_Target(Buttons)(views.Header_Tab{0}))
	button := l.buttons[.Close]
	testing.expect_value(t, views.header_hit_test(l, button.x + 2, button.y + 2, &tabs),
		views.Header_Target(Buttons)(Buttons.Close))
}
