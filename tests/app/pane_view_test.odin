package app_test

import "core:testing"
import app "../../src"
import "aio:layout"

@(test)
pane_view_fullscreen_pane_reaches_every_client_edge :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	s, w, ok := view_fixture(t, &f, "view-screen-edges")
	if !ok {return}
	for scale in ([?]f32{1, 1.25, 1.75, 2}) {
		w.scale = scale
		for gap in ([?]int{0, 4, 24}) {
			s.settings.pane.gap = gap
			view_set(w, .Screen)
			app.window_relayout(s, w)
			testing.expect_value(t, len(w.panes), 1)
			testing.expect_value(t, w.panes[0].rect, layout.Rect{0, 0, f32(w.width), f32(w.height)})
			view_set(w, .Split)
			app.window_relayout(s, w)
			testing.expect_value(t, len(w.panes), 2)
			testing.expect(t, w.panes[0].rect.y >= app.window_title_height(w))
		}
	}
}

// A fullscreen state is set by hand because leaving one the platform never entered does nothing, so
// these tests check every path out of it without covering the owner's monitor. tests/live enters it.
@(private = "file")
view_set :: proc(w: ^app.Window, view: layout.Pane_View) {
	tree := app.window_tree(w)
	tree.fill, tree.zoom = layout.pane_view_parts(view)
	w.pane_fill = tree.fill
}

@(private = "file")
view_fixture :: proc(t: ^testing.T, f: ^Palette_Fixture, name: string) -> (^app.App, ^app.Window, bool) {
	if !palette_fixture_create(t, f, name, second_window = false) {return nil, nil, false}
	s, w := &f.state, f.state.windows[0]
	app.pane_split(s, w, .Right)
	return s, w, testing.expect_value(t, len(w.panes), 2)
}

// What must hold in every view: one place decides the pane count, the dividers and the chrome.
@(private = "file")
view_expect_coherent :: proc(t: ^testing.T, s: ^app.App, w: ^app.Window, loc := #caller_location) {
	tree := app.window_tree(w)
	shows := app.pane_view_shows(w)
	// One tiled pane shows alone, without a tab strip, in a pane zoom or fill and in a zoomed place of one.
	alone := shows != .None && len(app.window_tiled_rects(w)) == 1 && len(w.stacks) == 0
	testing.expect_value(t, app.pane_view_solo(w), alone, loc = loc)
	switch shows {
	case .None:
		testing.expect_value(t, app.pane_view_current(w), layout.Pane_View.Split, loc = loc)
		testing.expect_value(t, len(w.panes), app.tab_pane_count(app.selected_tab(w.workspace)), loc = loc)
	case .Place:
		// Only panes of the focused pane's place show, the focused one among them.
		place := layout.stack_root(tree, layout.focus_tiled(tree))
		focused := false
		for pane in w.panes {
			testing.expect_value(t, layout.stack_root(tree, pane.node), place, loc = loc)
			focused ||= pane.node == tree.focus
		}
		testing.expect(t, focused, loc = loc)
	case .Pane:
		testing.expect_value(t, len(w.panes), 1, loc = loc)
		testing.expect_value(t, w.panes[0].node, tree.focus, loc = loc)
		testing.expect_value(t, len(w.dividers), 0, loc = loc)
	}
	testing.expect_value(t, w.pane_fill, tree.fill, loc = loc)
	testing.expect_value(t, app.window_title_height(w) == 0, w.pane_fill == .Screen, loc = loc)
	testing.expect_value(t, app.rail_visible(w) && w.pane_fill != .None, false, loc = loc)
}

@(test)
pane_view_split_ends_every_view :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	s, w, ok := view_fixture(t, &f, "view-split")
	if !ok {return}
	for fill in layout.Pane_Fill {
		for zoom in layout.Pane_Zoom {
			view_set(w, layout.pane_view_of(fill, zoom))
			app.window_relayout(s, w)
			view_expect_coherent(t, s, w)
			app.pane_split(s, w, .Down)
			testing.expect_value(t, app.pane_view_current(w), layout.Pane_View.Split)
			testing.expect_value(t, len(w.panes), 3)
			view_expect_coherent(t, s, w)
			app.pane_close(s, w)
			testing.expect_value(t, len(w.panes), 2)
		}
	}
}

// The layout suite owns the exhaustive transition table. Here each action must also update chrome
// and pane geometry, including the regression where leaving Fill used to leave the tab zoomed.
@(test)
pane_view_leaving_fill_clears_the_tabs_zoom :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	s, w, ok := view_fixture(t, &f, "view-actions")
	if !ok {return}
	cases := [?]struct {action: app.Action, expected: layout.Pane_View} {
		{.Fill_Window_Pane, .Fill},
		{.Zoom_Pane, .Zoom},
		{.Fill_Window_Pane, .Fill_Over_Zoom},
		{.Zoom_Pane, .Zoom},
		{.Zoom_Pane, .Split},
		{.Zoom_Pane, .Zoom},
		{.Fill_Window_Pane, .Fill_Over_Zoom},
		{.Fill_Window_Pane, .Split},
		{.Fill_Window_Pane, .Fill},
		{.Fill_Window_Pane, .Split},
	}
	for c in cases {
		app.run_action(s, w, c.action)
		testing.expect_value(t, app.pane_view_current(w), c.expected)
		view_expect_coherent(t, s, w)
		if c.expected == .Split {
			testing.expect(t, app.window_tree(w).zoom == .None)
			testing.expect_value(t, len(w.panes), 2)
		}
	}
}

@(test)
pane_view_leaving_fullscreen_by_any_toggle_lands_where_the_table_says :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	s, w, ok := view_fixture(t, &f, "view-screen")
	if !ok {return}
	cases := [?]struct {
		action:   app.Action,
		zoom:     layout.Pane_Zoom,
		expected: layout.Pane_View,
	} {
		{.Zoom_Pane, .None, .Zoom},
		{.Fill_Window_Pane, .None, .Fill},
		{.Fullscreen_Pane, .None, .Split},
		{.Zoom_Pane, .Place, .Zoom},
		{.Fill_Window_Pane, .Place, .Fill_Over_Zoom},
		{.Fullscreen_Pane, .Place, .Split},
		{.Zoom_Pane, .Pane, .Zoom_Pane},
		{.Fill_Window_Pane, .Pane, .Fill_Over_Zoom_Pane},
	}
	for c in cases {
		view_set(w, layout.pane_view_of(.Screen, c.zoom))
		app.run_action(s, w, c.action)
		testing.expect_value(t, app.pane_view_current(w), c.expected)
		view_expect_coherent(t, s, w)
	}
}

// Each tab keeps its own view: a window showing a tab takes that tab's, and the tab it leaves keeps its.
@(test)
pane_view_each_tab_keeps_its_own_view :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	s, w, ok := view_fixture(t, &f, "view-tabs")
	if !ok {return}
	first := app.window_tree(w)
	app.tab_new(s, w)
	app.pane_split(s, w, .Right)
	second := app.window_tree(w)
	testing.expect(t, first != second)

	for left in layout.Pane_View {
		for right in layout.Pane_View {
			app.tab_select(s, w, 0)
			view_set(w, left)
			app.tab_select(s, w, 1)
			view_set(w, right)
			app.window_relayout(s, w)
			app.tab_select(s, w, 0)
			testing.expect_value(t, app.pane_view_current(w), left)
			testing.expect_value(t, layout.pane_view_of(second.fill, second.zoom), right)
			view_expect_coherent(t, s, w)
			app.tab_select(s, w, 1)
			testing.expect_value(t, app.pane_view_current(w), right)
			testing.expect_value(t, layout.pane_view_of(first.fill, first.zoom), left)
			view_expect_coherent(t, s, w)
		}
	}
}

// Closing the shown tab shows the next one in the view that tab kept.
@(test)
pane_view_closing_the_shown_tab_shows_the_next_tabs_view :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	s, w, ok := view_fixture(t, &f, "view-tab-close")
	if !ok {return}
	app.run_action(s, w, .Zoom_Pane)
	app.tab_new(s, w)
	app.run_action(s, w, .Fill_Window_Pane)
	app.tab_close(s, w, w.workspace.selected)
	testing.expect_value(t, len(w.workspace.tabs), 1)
	testing.expect_value(t, app.pane_view_current(w), layout.Pane_View.Zoom)
	view_expect_coherent(t, s, w)
}

@(test)
pane_view_only_closing_the_focused_pane_ends_a_view :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	s, w, ok := view_fixture(t, &f, "view-close")
	if !ok {return}
	app.pane_split(s, w, .Down)
	hidden := w.panes[0].node
	if hidden == app.window_tree(w).focus {hidden = w.panes[1].node}
	app.run_action(s, w, .Fill_Window_Pane)
	app.pane_close_at(s, w.workspace, w.workspace.selected, hidden)
	testing.expect_value(t, w.pane_fill, layout.Pane_Fill.Content)
	view_expect_coherent(t, s, w)
	app.pane_close(s, w)
	testing.expect_value(t, app.pane_view_current(w), layout.Pane_View.Split)
	view_expect_coherent(t, s, w)
}

@(test)
pane_view_moving_focus_keeps_the_view_and_shows_the_new_pane :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	s, w, ok := view_fixture(t, &f, "view-focus")
	if !ok {return}
	app.run_action(s, w, .Fill_Window_Pane)
	before := app.window_tree(w).focus
	app.run_action(s, w, .Focus_Left)
	testing.expect(t, app.window_tree(w).focus != before)
	testing.expect_value(t, w.pane_fill, layout.Pane_Fill.Content)
	view_expect_coherent(t, s, w)
}

@(test)
pane_view_size_checks_use_the_area_panes_return_to :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	s, w, ok := view_fixture(t, &f, "view-trial")
	if !ok {return}
	before := app.pane_trial_split(s, w, .Right, 0.5)
	testing.expect_value(t, before.error, app.Pane_Trial_Error.None)
	view_set(w, .Screen)
	app.window_relayout(s, w)
	during := app.pane_trial_split(s, w, .Right, 0.5)
	testing.expect_value(t, during.error, app.Pane_Trial_Error.None)
	testing.expect_value(t, during.rect, before.rect)
	testing.expect_value(t, w.pane_fill, layout.Pane_Fill.Screen)
}

// The Zoom button's tooltip on the focused pane, which names what its press does.
@(private = "file")
view_zoom_tooltip :: proc(s: ^app.App, w: ^app.Window) -> string {
	tree := app.window_tree(w)
	for pane in w.panes {
		if pane.node == tree.focus {
			return app.pane_header_tooltip(s, w, pane, app.Pane_Header_Target(app.Pane_Header_Button.Zoom))
		}
	}
	return ""
}

// Under Zoom buttons, Zoom tab area fills the tab with the place, whose tabs still switch and whose header
// carries the hidden panes glyph; the pane's Zoom shows the pane alone from there, and again shows the
// split view. A pane outside the place zooms in one step.
@(test)
pane_view_zoom_shows_the_tab_area_then_the_pane :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	s, w, ok := view_fixture(t, &f, "view-zoom-place")
	if !ok {return}
	tree := app.window_tree(w)
	first := tree.focus
	if !testing.expect(t, app.pane_tab_add_shell(s, w, first)) {return}
	second := tree.focus
	place := layout.stack_root(tree, second)
	testing.expect_value(t, view_zoom_tooltip(s, w), "Zoom pane")

	app.run_action(s, w, .Zoom_Area)
	testing.expect_value(t, app.pane_view_current(w), layout.Pane_View.Zoom)
	testing.expect_value(t, tree.zoom, layout.Pane_Zoom.Place)
	view_expect_coherent(t, s, w)
	tiled := app.window_geometry(s, w, w.pane_fill).tiled
	if testing.expect_value(t, len(w.stacks), 1) {
		testing.expect_value(t, w.stacks[0].root, place)
		strip := w.stacks[0].strip
		// The place's strip spans the top of the tiled area.
		testing.expect_value(t, [3]f32{strip.x, strip.y, strip.width}, [3]f32{tiled.x, tiled.y, tiled.width})
	}
	testing.expect_value(t, view_zoom_tooltip(s, w), "Zoom pane")
	if testing.expect_value(t, len(w.panes), 1) {
		testing.expect(t, app.hidden_panes_glyph_shown(w, w.panes[0]), "the pane beside the place is hidden")
	}

	app.run_action(s, w, .Pane_Tab_Previous)
	testing.expect_value(t, tree.focus, first)
	testing.expect_value(t, app.pane_view_current(w), layout.Pane_View.Zoom)
	view_expect_coherent(t, s, w)
	if testing.expect_value(t, len(w.panes), 1) {testing.expect_value(t, w.panes[0].node, first)}
	testing.expect_value(t, len(w.stacks), 1)

	app.run_action(s, w, .Zoom_Pane)
	testing.expect_value(t, app.pane_view_current(w), layout.Pane_View.Zoom_Pane)
	view_expect_coherent(t, s, w)
	testing.expect_value(t, len(w.stacks), 0)
	testing.expect_value(t, view_zoom_tooltip(s, w), "Unzoom")

	app.run_action(s, w, .Zoom_Pane)
	testing.expect_value(t, app.pane_view_current(w), layout.Pane_View.Split)
	testing.expect_value(t, len(w.panes), 2)
	testing.expect_value(t, len(w.stacks), 1)

	app.run_action(s, w, .Focus_Left)
	testing.expect(t, layout.stack_root(tree, tree.focus) != place)
	testing.expect_value(t, view_zoom_tooltip(s, w), "Zoom")
	app.run_action(s, w, .Zoom_Pane)
	testing.expect_value(t, app.pane_view_current(w), layout.Pane_View.Zoom)
	view_expect_coherent(t, s, w)
	testing.expect_value(t, view_zoom_tooltip(s, w), "Unzoom")
	app.run_action(s, w, .Zoom_Pane)
	testing.expect_value(t, app.pane_view_current(w), layout.Pane_View.Split)
}

// A zoomed pane outside any place with tabs zooms its place, the pane itself, so moving focus into a place
// with tabs shows that place with its strip; Zoom there then shows the pane alone.
@(test)
pane_view_zoom_from_a_lone_pane_shows_a_tab_area_focus_moves_into :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	s, w, ok := view_fixture(t, &f, "view-zoom-into-place")
	if !ok {return}
	tree := app.window_tree(w)
	if !testing.expect(t, app.pane_tab_add_shell(s, w, tree.focus)) {return}
	place := layout.stack_root(tree, tree.focus)
	app.run_action(s, w, .Focus_Left)
	app.run_action(s, w, .Zoom_Pane)
	testing.expect_value(t, app.pane_view_current(w), layout.Pane_View.Zoom)
	testing.expect_value(t, len(w.stacks), 0)

	app.run_action(s, w, .Focus_Right)
	testing.expect_value(t, layout.stack_root(tree, tree.focus), place)
	testing.expect_value(t, app.pane_view_current(w), layout.Pane_View.Zoom)
	view_expect_coherent(t, s, w)
	if testing.expect_value(t, len(w.stacks), 1) {testing.expect_value(t, w.stacks[0].root, place)}

	app.run_action(s, w, .Zoom_Pane)
	testing.expect_value(t, app.pane_view_current(w), layout.Pane_View.Zoom_Pane)
	testing.expect_value(t, len(w.stacks), 0)
	view_expect_coherent(t, s, w)
}

// Splitting inside a zoomed tab area keeps the zoom, which shows both panes of the tab under its strip, and
// closing one of them keeps it too; splitting a pane zoomed alone shows the split view.
@(test)
pane_view_split_and_close_inside_a_zoomed_tab_area_keep_the_zoom :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	s, w, ok := view_fixture(t, &f, "view-zoom-place-split")
	if !ok {return}
	tree := app.window_tree(w)
	if !testing.expect(t, app.pane_tab_add_shell(s, w, tree.focus)) {return}
	place := layout.stack_root(tree, tree.focus)
	app.run_action(s, w, .Zoom_Area)
	testing.expect_value(t, app.pane_view_current(w), layout.Pane_View.Zoom)

	app.pane_split(s, w, .Down)
	testing.expect_value(t, app.pane_view_current(w), layout.Pane_View.Zoom)
	testing.expect_value(t, layout.stack_root(tree, tree.focus), place)
	view_expect_coherent(t, s, w)
	testing.expect_value(t, len(w.panes), 2)
	testing.expect_value(t, len(w.stacks), 1)

	app.pane_close(s, w)
	testing.expect_value(t, app.pane_view_current(w), layout.Pane_View.Zoom)
	testing.expect_value(t, layout.stack_root(tree, tree.focus), place)
	view_expect_coherent(t, s, w)
	testing.expect_value(t, len(w.panes), 1)

	app.run_action(s, w, .Zoom_Pane)
	testing.expect_value(t, app.pane_view_current(w), layout.Pane_View.Zoom_Pane)
	app.pane_split(s, w, .Right)
	testing.expect_value(t, app.pane_view_current(w), layout.Pane_View.Split)
	// The split view shows every pane but the hidden tab's.
	testing.expect_value(t, len(w.panes), layout.shown_pane_count(tree))
	testing.expect_value(t, len(w.panes), layout.pane_count(tree) - 1)
}
