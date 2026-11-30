package views_test

import "cosmos:font"
import "cosmos:glyphs"
import "cosmos:render"
import "aio:views"
import "core:fmt"
import "core:testing"
import "cosmos:ui"

// Twelve worktrees: two with changes, two active this week and eight folded under Other worktrees.
@(private = "file")
Worktree_Fixture :: struct {
	rows:   [12]views.Changes_Worktree_Row,
	list:   [12]int,
	search: ui.Text_Field,
}

@(private = "file")
worktrees_fill :: proc(w: ^Worktree_Fixture, view: ^views.Changes_View, open: bool) {
	for &row, i in w.rows {
		group := views.Changes_Worktree_Group.Other
		if i < 2 {group = .Changes} else if i < 4 {group = .Week}
		row = {name = fmt.tprintf("feat/branch-%d", i), folder = "AIODev-folder", ago = "5h", group = group}
		row.files = i < 2 ? 3 - i : 0
		row.merged = i == 1
		w.list[i] = i
	}
	view.scope = .Uncommitted
	view.worktree_rows = w.rows[:]
	view.worktree_list = w.list[:open ? 12 : 4]
	view.worktree_other, view.worktree_other_open = 8, open
	view.worktree_follow, view.worktree_current, view.worktree_highlight = 0, -1, -1
	view.worktree_search = &w.search
}

@(private = "file")
inside :: proc(r, outer: render.Rect) -> bool {
	return r.x >= outer.x && r.y >= outer.y && r.x + r.width <= outer.x + outer.width &&
		r.y + r.height <= outer.y + outer.height
}

@(test)
a_git_scope_lists_follow_the_search_and_grouped_worktrees_at_any_width :: proc(t: ^testing.T) {
	f: Changes_Fixture
	view: views.Changes_View
	if !fixture_make(t, &f, &view) {return}
	defer font.system_destroy(f.fonts)
	w: Worktree_Fixture
	defer delete(w.search.bytes)
	state: views.Changes_State
	defer views.changes_state_destroy(&state)
	state.panel_open = true
	worktrees_fill(&w, &view, false)

	for width in ([?]f32{900, 320}) {
		g := views.changes_geometry({0, 0, width, 600}, 1, &view, &f.text)
		column_left := g.source_column.x + g.source_column.width
		// Follow the agent, then the search, then the list, one column wide, in the panel's right column.
		testing.expect(t, g.worktree_follow.x > column_left, "follow in the right column")
		testing.expect_value(t, g.worktree_follow.height, f32(28))
		testing.expect_value(t, g.worktree_search.x, g.worktree_follow.x)
		testing.expect_value(t, g.worktree_search.width, g.worktree_follow.width)
		testing.expect(t, g.worktree_search.y >= g.worktree_follow.y + g.worktree_follow.height)
		testing.expect(t, g.worktree_list.y >= g.worktree_search.y + g.worktree_search.height)
		testing.expect(t, inside(g.worktree_list, g.panel), "the list stays in the panel")
		// The groups: a caption over the worktrees with changes and over the week's, then the fold.
		kinds := [?]views.Changes_Worktree_Item_Kind{.Caption, .Row, .Row, .Caption, .Row, .Row, .Other}
		if !testing.expect_value(t, len(g.worktree_items), len(kinds)) {return}
		for kind, i in kinds {testing.expect_value(t, g.worktree_items[i].kind, kind)}
		testing.expect_value(t, g.worktree_items[0].caption, "With uncommitted changes")
		testing.expect_value(t, g.worktree_items[3].caption, "Active this week")
		// Hits: Follow, the search, each row by its place in the list, the fold, nothing on a caption.
		x, y := mid(g.worktree_follow)
		testing.expect_value(t, views.changes_hit(g, &view, &state, x, y), views.Changes_Hit{.Worktree_Follow, 0, 0})
		x, y = mid(g.worktree_search)
		testing.expect_value(t, views.changes_hit(g, &view, &state, x, y), views.Changes_Hit{.Worktree_Search, 0, 0})
		for listed in 0 ..< 4 {
			row := views.changes_worktree_row_rect(g, &state, listed)
			testing.expect_value(t, row.height, f32(28))
			x, y = mid(row)
			testing.expect_value(t, views.changes_hit(g, &view, &state, x, y), views.Changes_Hit{.Worktree_Row, listed, 0})
		}
		x, y = mid(views.changes_worktree_other_rect(g, &state))
		testing.expect_value(t, views.changes_hit(g, &view, &state, x, y), views.Changes_Hit{.Worktree_Other, 0, 0})
		x, y = g.worktree_list.x + 20, g.worktree_list.y + 4
		testing.expect_value(t, views.changes_hit(g, &view, &state, x, y), views.Changes_Hit{})
		// The search box sits between the icon and the count.
		box, shown := views.changes_worktree_search_box(g, &view, &f.text)
		testing.expect(t, shown, "the search box")
		testing.expect(t, box.rect.x > g.worktree_search.x && box.rect.x + box.rect.width < g.worktree_search.x + g.worktree_search.width)
	}
}

@(test)
the_worktree_list_unfolds_scrolls_and_lists_a_search_flat :: proc(t: ^testing.T) {
	f: Changes_Fixture
	view: views.Changes_View
	if !fixture_make(t, &f, &view) {return}
	defer font.system_destroy(f.fonts)
	w: Worktree_Fixture
	defer delete(w.search.bytes)
	state: views.Changes_State
	defer views.changes_state_destroy(&state)
	state.panel_open = true
	worktrees_fill(&w, &view, true)

	// Unfolded, the fold heads the eight others, and the rows outgrow the list, which scrolls.
	g := views.changes_geometry({0, 0, 900, 420}, 1, &view, &f.text)
	if !testing.expect_value(t, len(g.worktree_items), 15) {return}
	testing.expect_value(t, g.worktree_items[6].kind, views.Changes_Worktree_Item_Kind.Other)
	testing.expect_value(t, g.worktree_items[7].listed, 4)
	testing.expect(t, g.worktree_total > g.worktree_list.height, "the rows outgrow the list")
	_, visible := views.changes_worktrees_scrollbar(&state, g)
	testing.expect(t, visible, "the shared scrollbar shows")
	testing.expect(t, views.changes_worktree_reveal(&state, g, 11), "revealing the last row scrolls")
	last := views.changes_worktree_row_rect(g, &state, 11)
	testing.expect_value(t, last.height, f32(28))
	testing.expect(t, abs(last.y + last.height - (g.worktree_list.y + g.worktree_list.height)) < 1, "at the bottom")
	testing.expect_value(t, views.changes_worktree_row_rect(g, &state, 0).height, f32(0))
	testing.expect(t, !views.changes_scroll_worktrees(&state, g, 50), "the end holds")
	testing.expect(t, views.changes_scroll_worktrees(&state, g, -10_000), "back to the top")
	testing.expect_value(t, state.worktree_scroll, 0)

	// A search lists its matches flat, without captions or the fold; none says so.
	testing.expect(t, ui.field_set(&w.search, "branch") == nil)
	view.worktree_list = w.list[:3]
	g = views.changes_geometry({0, 0, 900, 420}, 1, &view, &f.text)
	if !testing.expect_value(t, len(g.worktree_items), 3) {return}
	for item in g.worktree_items {testing.expect_value(t, item.kind, views.Changes_Worktree_Item_Kind.Row)}
	testing.expect_value(t, views.changes_worktree_other_rect(g, &state), render.Rect{})
	view.worktree_list = w.list[:0]
	g = views.changes_geometry({0, 0, 900, 420}, 1, &view, &f.text)
	if !testing.expect_value(t, len(g.worktree_items), 1) {return}
	testing.expect_value(t, g.worktree_items[0].caption, "No worktree matches")

	// A turn scope has no worktree column.
	view.scope = .Agent
	turns := views.changes_geometry({0, 0, 900, 420}, 1, &view, &f.text)
	testing.expect_value(t, turns.worktree_follow, render.Rect{})
	testing.expect_value(t, len(turns.worktree_items), 0)
}

@(test)
the_worktree_column_draws_its_rows_at_wide_and_narrow_widths :: proc(t: ^testing.T) {
	device, device_error := render.device_create(.Warp)
	if !testing.expect_value(t, device_error, render.Error.None) {return}
	defer render.device_destroy(device)
	f: Changes_Fixture
	view: views.Changes_View
	if !fixture_make(t, &f, &view) {return}
	defer font.system_destroy(f.fonts)
	cache: glyphs.Cache
	glyphs.init(&cache, f.fonts, device)
	defer glyphs.destroy(&cache)
	if !testing.expect(t, ui.text_init(&f.text, f.fonts, &cache, 13)) {return}
	f.mono = ui.text_mono(&f.text, f.text.family)
	w: Worktree_Fixture
	defer delete(w.search.bytes)
	state: views.Changes_State
	defer views.changes_state_destroy(&state)
	state.panel_open = true
	worktrees_fill(&w, &view, true)
	view.worktree_current = 2
	list := render.draw_list_init()
	defer render.draw_list_destroy(&list)
	for width in ([?]f32{900, 320, 200}) {
		g := views.changes_geometry({0, 0, width, 600}, 1, &view, &f.text)
		views.changes_layout(&state, &view, &f.text, &f.mono, g.diff.width, 1)
		if !draw_into(t, &f, &list, &view, &state, g) {return}
		// Text lands on the rows of the list and stays inside the panel.
		drawn := 0
		for glyph in list.glyphs {
			x, y := glyph.rect.x + glyph.rect.width / 2, glyph.rect.y + glyph.rect.height / 2
			if render.rect_contains(g.worktree_list, x, y) {drawn += 1}
		}
		testing.expectf(t, drawn > 0, "glyphs in the list at %v", width)
	}
}

@(private = "file")
mid :: proc(r: render.Rect) -> (x, y: f32) {return r.x + r.width / 2, r.y + r.height / 2}
