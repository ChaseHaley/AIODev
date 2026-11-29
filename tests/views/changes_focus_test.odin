package views_test

import "cosmos:font"
import "cosmos:render"
import "aio:views"
import "cosmos:ui"
import "core:testing"

@(private = "file")
focus_middle :: proc(r: render.Rect) -> (x, y: f32) {return r.x + r.width / 2, r.y + r.height / 2}

// Focus mode (WORK-550) keeps the header row, swaps the overview's view buttons for the file list toggle
// beside the Neovim toggle, which stays where it was, and lays the file list at the left of Neovim's
// viewport. The bar over Neovim shows only with its note, and its button only with a label.
@(test)
changes_focus_lays_the_file_list_beside_neovim_under_the_row :: proc(t: ^testing.T) {
	f: Changes_Fixture
	view: views.Changes_View
	if !fixture_make(t, &f, &view) {return}
	defer font.system_destroy(f.fonts)
	state: views.Changes_State
	defer views.changes_state_destroy(&state)
	rows := [2]ui.Dropdown_Row{{badge = "M", primary = "a.txt"}, {badge = "M", primary = "b.txt"}}
	index := [2]int{0, 1}
	view.file_rows, view.file_index, view.rows_serial = rows[:], index[:], 1
	view.neovim = true

	overview := views.changes_geometry({0, 0, 900, 600}, 1, &view, &f.text)
	view.focus, view.sidebar, view.focus_file = true, true, 1
	g := views.changes_geometry({0, 0, 900, 600}, 1, &view, &f.text, &state)
	testing.expect_value(t, g.row, overview.row)
	testing.expect_value(t, g.neovim_button, overview.neovim_button)
	testing.expect_value(t, g.sidebar_button, render.Rect{g.neovim_button.x - 2 - 22, 5, 22, 22})
	testing.expect_value(t, g.filter_button, render.Rect{g.sidebar_button.x - 2 - 22, 5, 22, 22})
	testing.expect_value(t, g.layout_button, render.Rect{})
	testing.expect_value(t, g.fold_button, render.Rect{})
	testing.expect_value(t, g.select_lines_button, render.Rect{})
	testing.expect_value(t, g.wrap_button, render.Rect{})
	// No diff stream, overview strip or send bar: the file list and Neovim fill the rest.
	testing.expect_value(t, g.diff, render.Rect{})
	testing.expect_value(t, g.overview, render.Rect{})
	testing.expect_value(t, g.send_bar, render.Rect{})
	testing.expect_value(t, g.sidebar, render.Rect{0, 32, 260, 568})
	testing.expect_value(t, g.viewport, render.Rect{260, 32, 640, 568})
	testing.expect_value(t, g.focus_bar, render.Rect{})

	// Each part answers as its own hit, the list's rows by their file and its padding by none.
	x, y := focus_middle(g.sidebar_button)
	testing.expect_value(t, views.changes_hit(g, &view, &state, x, y), views.Changes_Hit{.Sidebar_Button, 0, 0})
	x, y = focus_middle(g.neovim_button)
	testing.expect_value(t, views.changes_hit(g, &view, &state, x, y), views.Changes_Hit{.Neovim_Button, 0, 0})
	x, y = focus_middle(views.changes_sidebar_row_rect(&state, g, &view, 1))
	testing.expect_value(t, views.changes_hit(g, &view, &state, x, y), views.Changes_Hit{.Sidebar_Row, 1, 0})
	testing.expect_value(t, views.changes_hit(g, &view, &state, 10, 500), views.Changes_Hit{.Sidebar_Row, -1, 0})
	x, y = focus_middle(g.viewport)
	testing.expect_value(t, views.changes_hit(g, &view, &state, x, y), views.Changes_Hit{.Viewport, 0, 0})

	// A read-only after side puts the bar over Neovim, with its button only when it has a label.
	view.focus_note = "Read-only"
	noted := views.changes_geometry({0, 0, 900, 600}, 1, &view, &f.text, &state)
	testing.expect_value(t, noted.focus_bar, render.Rect{260, 32, 640, 32})
	testing.expect_value(t, noted.focus_edit, render.Rect{})
	testing.expect_value(t, noted.viewport, render.Rect{260, 64, 640, 536})
	view.focus_action = "Edit current file"
	editable := views.changes_geometry({0, 0, 900, 600}, 1, &view, &f.text, &state)
	edit := editable.focus_edit
	testing.expect(t, edit.width > 0 && edit.x + edit.width <= 892 && edit.y >= 32 && edit.y + edit.height <= 64)
	x, y = focus_middle(edit)
	testing.expect_value(t, views.changes_hit(editable, &view, &state, x, y), views.Changes_Hit{.Focus_Edit, 0, 0})

	// Hidden, or on a pane too narrow for it, the list gives Neovim the whole width.
	view.focus_note, view.focus_action, view.sidebar = "", "", false
	hidden := views.changes_geometry({0, 0, 900, 600}, 1, &view, &f.text, &state)
	testing.expect_value(t, hidden.sidebar, render.Rect{})
	testing.expect_value(t, hidden.viewport, render.Rect{0, 32, 900, 568})
	view.sidebar = true
	narrow := views.changes_geometry({0, 0, 380, 600}, 1, &view, &f.text, &state)
	testing.expect_value(t, narrow.sidebar, render.Rect{})
	testing.expect_value(t, narrow.viewport.width, f32(380))
}

// A file header's Diff in Neovim button sits left of its Edit in Neovim button, or in its place for a
// deleted file; a binary file has neither.
@(test)
changes_file_header_offers_diff_in_neovim :: proc(t: ^testing.T) {
	f: Changes_Fixture
	view: views.Changes_View
	if !fixture_make(t, &f, &view) {return}
	defer font.system_destroy(f.fonts)
	state: views.Changes_State
	defer views.changes_state_destroy(&state)

	view.neovim = true
	g := views.changes_geometry({0, 0, 900, 600}, 1, &view, &f.text)
	views.changes_layout(&state, &view, &f.text, &f.mono, g.diff.width, 1)
	edit := views.changes_file_edit_button(g, &view, &state, 0)
	focus := views.changes_file_focus_button(g, &view, &state, 0)
	if !testing.expect(t, edit.width > 0) {return}
	testing.expect_value(t, focus, render.Rect{edit.x - edit.width, edit.y, edit.width, edit.height})
	x, y := focus_middle(focus)
	testing.expect_value(t, views.changes_hit(g, &view, &state, x, y), views.Changes_Hit{.File_Focus, 0, 0})

	f.files[0].status = .Deleted
	testing.expect_value(t, views.changes_file_edit_button(g, &view, &state, 0), render.Rect{})
	testing.expect_value(t, views.changes_file_focus_button(g, &view, &state, 0), edit)
	f.files[0].binary = true
	testing.expect_value(t, views.changes_file_focus_button(g, &view, &state, 0), render.Rect{})
	// Without nvim on PATH there is no Neovim to diff in.
	f.files[0].binary, view.neovim = false, false
	testing.expect_value(t, views.changes_file_focus_button(g, &view, &state, 0), render.Rect{})
}
