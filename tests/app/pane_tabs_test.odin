package app_test

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import app "../../src"
import "aio:cli_protocol"
import "aio:layout"
import "aio:term"
import "cosmos:platform"
import "cosmos:ui"

// Tabs of a place (D-112): what a place's tabs, each a pane or a split of panes, keep through switching,
// saving, reports, resizing, reveals, closing, reopening, floating, linking and commands.

// A window split into a left pane and a place on the right holding `tabs` shells as tabs, named
// "left" and "a", "b", ... in tab order, the last one shown and focused.
@(private = "file")
tabs_build :: proc(t: ^testing.T, s: ^app.App, w: ^app.Window, tabs: int) -> bool {
	app.window_resize(s, w, 1600, 900)
	tree := app.window_tree(w)
	tabs_name(s, tree, tree.focus, "left")
	app.pane_split(s, w, .Right, 0.5)
	tabs_name(s, tree, tree.focus, "a")
	for i in 1 ..< tabs {
		if !testing.expect(t, app.pane_tab_add_shell(s, w, tree.focus)) {return false}
		tabs_name(s, tree, tree.focus, fmt.tprintf("%c", rune(int('a') + i)))
	}
	return testing.expect_value(t, layout.stack_count(tree, tree.focus), tabs)
}

// Splits the focused pane down inside its tab, naming the new pane, which takes focus.
@(private = "file")
tabs_split :: proc(t: ^testing.T, s: ^app.App, w: ^app.Window, name: string) -> bool {
	tree := app.window_tree(w)
	before := layout.pane_count(tree)
	app.pane_split(s, w, .Down, 0.5)
	if !testing.expect_value(t, layout.pane_count(tree), before + 1) {return false}
	tabs_name(s, tree, tree.focus, name)
	return true
}

@(private = "file")
tabs_name :: proc(s: ^app.App, tree: ^layout.Layout, node: layout.Node_Id, name: string) {
	content, _ := layout.pane_content(tree, node)
	entry := app.session_find(s, content.id)
	if entry == nil {return}
	delete(entry.name)
	entry.name = strings.clone(name)
}

@(private = "file")
tabs_content_name :: proc(s: ^app.App, content: layout.Content) -> string {
	entry := app.session_find(s, content.id)
	return entry != nil ? entry.name : "?"
}

@(private = "file")
tabs_name_of :: proc(s: ^app.App, tree: ^layout.Layout, node: layout.Node_Id) -> string {
	content, _ := layout.pane_content(tree, node)
	return tabs_content_name(s, content)
}

// The pane named `name` in the tree.
@(private = "file")
tabs_find :: proc(s: ^app.App, tree: ^layout.Layout, name: string) -> layout.Node_Id {
	for _, i in tree.nodes {
		node := layout.Node_Id(i)
		if _, is_pane := layout.pane_content(tree, node); is_pane && tabs_name_of(s, tree, node) == name {
			return node
		}
	}
	return layout.INVALID_NODE
}

// The tabs of the place holding `node` in order, each as its panes joined by '+', the shown one starred:
// "a,b+d*,c".
@(private = "file")
tabs_order :: proc(s: ^app.App, tree: ^layout.Layout, node: layout.Node_Id) -> string {
	b := strings.builder_make(context.temp_allocator)
	tabs: [16]layout.Node_Id
	count := min(layout.stack_tabs(tree, node, tabs[:]), len(tabs))
	shown := layout.stack_shown_tab(tree, node)
	for tab, i in tabs[:count] {
		if i > 0 {strings.write_byte(&b, ',')}
		panes := make([dynamic]layout.Content, context.temp_allocator)
		layout.contents(tree, tab, &panes)
		for content, j in panes {
			if j > 0 {strings.write_byte(&b, '+')}
			strings.write_string(&b, tabs_content_name(s, content))
		}
		if tab == shown {strings.write_byte(&b, '*')}
	}
	return strings.to_string(b)
}

@(private = "file")
tabs_session :: proc(s: ^app.App, tree: ^layout.Layout, node: layout.Node_Id) -> ^app.Session_Entry {
	content, _ := layout.pane_content(tree, node)
	return app.session_find(s, content.id)
}

@(private = "file")
tabs_shows :: proc(w: ^app.Window, node: layout.Node_Id) -> bool {
	for pane in w.panes {if pane.node == node {return true}}
	return false
}

@(private = "file")
Saving_Fixture :: struct {
	state: app.App,
	ready: bool,
}

@(private = "file")
saving_start :: proc(t: ^testing.T, f: ^Saving_Fixture, directory, layout_path: string, run: int) -> bool {
	f.state.options = {data_dir = directory, inactive = true}
	f.state.app_id = fmt.aprintf("AIODev.Test.PaneTabsSave.%d.%d", os.get_pid(), run)
	app.layout_state_enable(&f.state, strings.clone(layout_path))
	if !testing.expect_value(t, platform.init(&f.state.platform, f.state.app_id), platform.Init_Result.Primary) {
		return false
	}
	f.state.platform_ready = true
	f.ready = testing.expect(t, app.app_init(&f.state))
	return f.ready
}

// A tab of two panes keeps its place in the order and stays hidden through a save and a restore.
@(test)
pane_tabs_save_and_restore_their_order_and_shown_tab :: proc(t: ^testing.T) {
	directory, directory_error := os.make_directory_temp("", "aio-pane-tabs-*", context.allocator)
	if !testing.expect_value(t, directory_error, nil) {return}
	defer delete(directory)
	defer testing.expect_value(t, os.remove_all(directory), nil)
	settings_path := strings.concatenate({directory, "/settings.ini"}, context.temp_allocator)
	layout_path := strings.concatenate({directory, "/layout.json"}, context.temp_allocator)
	settings := idle_shell_settings(t, "cursor.blink = false\n")
	if !testing.expect_value(t, os.write_entire_file(settings_path, settings), nil) {return}

	first: Saving_Fixture
	if !saving_start(t, &first, directory, layout_path, 1) {app.app_destroy(&first.state); return}
	w := first.state.windows[0]
	if !tabs_build(t, &first.state, w, 3) {app.app_destroy(&first.state); return}
	tree := app.window_tree(w)
	testing.expect(t, app.pane_tab_select(&first.state, w, 1))
	if !tabs_split(t, &first.state, w, "d") {app.app_destroy(&first.state); return}
	testing.expect(t, app.pane_tab_move(&first.state, w, -1))
	testing.expect_value(t, tabs_order(&first.state, tree, tree.focus), "b+d*,a,c")

	// The arrangement change schedules the save, without an input event to do it, and so does showing
	// another tab when the tab it hides holds two panes.
	app.app_events_layout_track(&first.state)
	app.layout_state_disable(&first.state)
	app.layout_state_enable(&first.state, strings.clone(layout_path))
	testing.expect(t, app.pane_tab_step(&first.state, w, 1))
	app.app_events_layout_track(&first.state)
	_, scheduled := first.state.layout_save.(app.Layout_Save_Scheduled)
	testing.expect(t, scheduled, "showing another tab schedules the layout save")
	testing.expect_value(t, tabs_order(&first.state, tree, tree.focus), "b+d,a*,c")

	app.layout_state_save(&first.state)
	app.app_destroy(&first.state)

	second: Saving_Fixture
	defer app.app_destroy(&second.state)
	if !saving_start(t, &second, directory, layout_path, 2) {return}
	if !testing.expect_value(t, len(second.state.sessions), 5) {return}
	restored := &second.state.workspaces[0].tabs[0].tree
	shown := tabs_find(&second.state, restored, "a")
	if !testing.expect(t, shown != layout.INVALID_NODE) {return}
	testing.expect_value(t, tabs_order(&second.state, restored, shown), "b+d,a*,c")
	testing.expect_value(t, restored.focus, shown)
	testing.expect(t, layout.pane_hidden(restored, tabs_find(&second.state, restored, "d")))
}

// Switching to a tab of two panes shows both, and each tab focuses again the pane last focused in it.
@(test)
a_tab_of_two_panes_shows_and_hides_them_together :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	if !palette_fixture_create(t, &f, "pane-tabs-switch", second_window = false) {return}
	s := &f.state
	w := s.windows[0]
	if !tabs_build(t, s, w, 2) {return}
	if !tabs_split(t, s, w, "d") {return}
	tree := app.window_tree(w)
	a, b, d := tabs_find(s, tree, "a"), tabs_find(s, tree, "b"), tabs_find(s, tree, "d")
	testing.expect(t, tabs_shows(w, b) && tabs_shows(w, d) && !tabs_shows(w, a))
	app.pane_focus(s, w, b)

	testing.expect(t, app.pane_tab_step(s, w, 1))
	testing.expect_value(t, tree.focus, a)
	testing.expect(t, tabs_shows(w, a) && !tabs_shows(w, b) && !tabs_shows(w, d))
	testing.expect(t, layout.pane_hidden(tree, b) && layout.pane_hidden(tree, d))

	testing.expect(t, app.pane_tab_step(s, w, -1))
	testing.expect_value(t, tree.focus, b)
	testing.expect(t, tabs_shows(w, b) && tabs_shows(w, d) && !tabs_shows(w, a))

	// Showing a tab through the strip focuses the pane it remembers, here the one focused in it last.
	app.pane_focus(s, w, d)
	testing.expect(t, app.place_tab_show(s, w, layout.stack_tab(tree, a)))
	testing.expect_value(t, tree.focus, a)
	testing.expect(t, app.place_tab_show(s, w, layout.stack_tab(tree, b)))
	testing.expect_value(t, tree.focus, d)
	testing.expect_value(t, tabs_order(s, tree, d), "a,b+d*")
}

// Add tab makes the pane alone a place of two tabs; its split neighbour stays beside it. The strip's +
// adds the last tab.
@(test)
add_tab_stacks_only_the_pane_it_is_on :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	if !palette_fixture_create(t, &f, "pane-tabs-add", second_window = false) {return}
	s := &f.state
	w := s.windows[0]
	if !tabs_build(t, s, w, 1) {return}
	tree := app.window_tree(w)
	left := tabs_find(s, tree, "left")
	testing.expect_value(t, layout.stack_count(tree, tree.focus), 1)

	testing.expect(t, app.pane_tab_add_shell(s, w, tabs_find(s, tree, "a")))
	tabs_name(s, tree, tree.focus, "b")
	testing.expect_value(t, tabs_order(s, tree, tree.focus), "a,b*")
	testing.expect_value(t, layout.stack_count(tree, left), 1)
	testing.expect(t, tabs_shows(w, left) && tabs_shows(w, tree.focus))

	testing.expect(t, app.pane_tab_select(s, w, 0))
	testing.expect(t, app.place_tab_add(s, w, layout.stack_root(tree, tree.focus)))
	tabs_name(s, tree, tree.focus, "c")
	testing.expect_value(t, tabs_order(s, tree, tree.focus), "a,b,c*")
	testing.expect_value(t, layout.stack_count(tree, left), 1)
}

// Closing a tab closes every pane in it, as closing an app tab of those panes would ask, and the place
// shows the tab to its right; Reopen brings the panes back as they were.
@(test)
closing_a_tab_of_two_panes_closes_both :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	if !palette_fixture_create(t, &f, "pane-tabs-close", second_window = false) {return}
	s := &f.state
	w := s.windows[0]
	if !tabs_build(t, s, w, 3) {return}
	tree := app.window_tree(w)
	testing.expect(t, app.pane_tab_select(s, w, 1))
	if !tabs_split(t, s, w, "d") {return}
	testing.expect_value(t, tabs_order(s, tree, tree.focus), "a,b+d*,c")
	sessions := len(s.sessions)

	// Two panes ask as a split app tab does, while that question is on.
	s.settings.interface.confirm += {.Close_Split_Tab}
	app.place_tabs_close(s, w, []layout.Node_Id{layout.stack_tab(tree, tree.focus)})
	if !testing.expect(t, ui.confirmation_asking(&w.confirmation, app.Pending_Close) != nil) {return}
	testing.expect_value(t, layout.pane_count(tree), 5)
	app.confirmation_finish(s, w, true)
	testing.expect_value(t, layout.pane_count(tree), 3)
	testing.expect_value(t, len(s.sessions), sessions - 2)
	c := tabs_find(s, tree, "c")
	testing.expect_value(t, tabs_order(s, tree, c), "a,c*")
	testing.expect_value(t, tree.focus, c)
	testing.expect(t, tabs_shows(w, c))

	// Reopen brings the last pane closed back as the tab, then the other into it beside its neighbour.
	app.closed_reopen(s, w)
	app.closed_reopen(s, w)
	testing.expect_value(t, tabs_order(s, tree, c), "a,b+d*,c")

	// One idle pane closes without a question.
	app.place_tabs_close(s, w, []layout.Node_Id{layout.stack_tab(tree, tabs_find(s, tree, "a"))})
	testing.expect(t, ui.confirmation_asking(&w.confirmation, app.Pending_Close) == nil)
	testing.expect_value(t, tabs_order(s, tree, c), "b+d*,c")
}

// A hidden tab keeps every pane's grid at the pane's own rect in its tab, so showing it resizes nothing.
@(test)
hidden_pane_tabs_keep_their_size :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	if !palette_fixture_create(t, &f, "pane-tabs-size", second_window = false) {return}
	s := &f.state
	w := s.windows[0]
	if !tabs_build(t, s, w, 2) {return}
	if !tabs_split(t, s, w, "d") {return}
	tree := app.window_tree(w)
	a := tabs_session(s, tree, tabs_find(s, tree, "a"))
	b := tabs_session(s, tree, tabs_find(s, tree, "b"))
	d := tabs_session(s, tree, tabs_find(s, tree, "d"))
	testing.expect(t, app.pane_tab_select(s, w, 0))
	testing.expect_value(t, term.geometry(a.session).columns, term.geometry(b.session).columns)
	testing.expect(t, term.geometry(b.session).rows < term.geometry(a.session).rows)

	app.window_resize(s, w, 1100, 700)
	hidden_b, hidden_d := term.geometry(b.session), term.geometry(d.session)
	testing.expect_value(t, hidden_b.columns, term.geometry(a.session).columns)
	testing.expect(t, hidden_b.rows < term.geometry(a.session).rows, "a hidden pane takes its own rect")
	testing.expect(t, app.pane_tab_select(s, w, 1))
	testing.expect_value(t, term.geometry(b.session), hidden_b)
	testing.expect_value(t, term.geometry(d.session), hidden_d)
}

@(test)
pane_tabs_report_in_app_view_and_pane_list :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	if !palette_fixture_create(t, &f, "pane-tabs-view", second_window = false) {return}
	s := &f.state
	w := s.windows[0]
	if !tabs_build(t, s, w, 3) {return}
	tree := app.window_tree(w)
	testing.expect(t, app.pane_tab_select(s, w, 1))
	ids: [3]u32
	for i in 0 ..< 3 {ids[i] = tabs_session(s, tree, layout.stack_tab_at(tree, tree.focus, i)).id}

	outcome := app.control_view(s)
	view, is_view := outcome.payload.(app.Outcome_View)
	if !testing.expect(t, is_view) {return}
	stack: Maybe(cli_protocol.View_Node_Report)
	for node in view.workspaces[0].tabs[0].nodes {if len(node.tabs) > 0 {stack = node}}
	node, found := stack.?
	if !testing.expect(t, found, "the place is one leaf listing its tabs") {return}
	testing.expect_value(t, len(node.tabs), 3)
	for i in 0 ..< 3 {testing.expect_value(t, node.tabs[i], ids[i])}
	testing.expect_value(t, node.pane, ids[1])
	testing.expect_value(t, node.split, "")
	hidden := 0
	for pane in view.panes {
		if pane.hidden {hidden += 1}
		testing.expect_value(t, pane.hidden, pane.id == ids[0] || pane.id == ids[2])
	}
	testing.expect_value(t, hidden, 2)
}

// A reveal from outside the place (Activity, notifications, focus history) shows a hidden tab.
@(test)
showing_a_hidden_pane_tab_brings_it_to_the_front :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	if !palette_fixture_create(t, &f, "pane-tabs-reveal", second_window = false) {return}
	s := &f.state
	w := s.windows[0]
	if !tabs_build(t, s, w, 2) {return}
	tree := app.window_tree(w)
	a, b, left := tabs_find(s, tree, "a"), tabs_find(s, tree, "b"), tabs_find(s, tree, "left")
	app.pane_focus(s, w, left)
	testing.expect(t, app.session_show(s, w, tabs_session(s, tree, a).id))
	testing.expect_value(t, tree.focus, a)
	testing.expect_value(t, tabs_order(s, tree, a), "a*,b")
	testing.expect(t, tabs_shows(w, a) && !tabs_shows(w, b), "the window shows the revealed tab")

	// Back in the focus history reaches a tab that went behind another since.
	s.focus_jumps.window = w.id
	app.focus_jumps_track(s)
	app.pane_focus(s, w, left)
	app.focus_jumps_track(s)
	testing.expect(t, layout.stack_show(tree, b))
	app.window_relayout(s, w)
	testing.expect(t, !tabs_shows(w, a))
	app.focus_jump(s, w, -1)
	testing.expect_value(t, tree.focus, a)
	testing.expect_value(t, tabs_order(s, tree, a), "a*,b")
	testing.expect(t, tabs_shows(w, a) && !tabs_shows(w, b))
}

@(test)
reopened_pane_tabs_return_to_their_place :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	if !palette_fixture_create(t, &f, "pane-tabs-reopen", second_window = false) {return}
	s := &f.state
	w := s.windows[0]
	if !tabs_build(t, s, w, 3) {return}
	workspace := w.workspace
	tree := app.window_tree(w)
	testing.expect(t, app.pane_tab_select(s, w, 1))
	testing.expect_value(t, tabs_order(s, tree, tree.focus), "a,b*,c")

	// A hidden tab comes back at its place in the order, shown.
	app.pane_close_at(s, workspace, 0, tabs_find(s, tree, "c"))
	testing.expect_value(t, tabs_order(s, tree, tree.focus), "a,b*")
	app.closed_reopen(s, w)
	c := tabs_find(s, tree, "c")
	if !testing.expect(t, c != layout.INVALID_NODE) {return}
	testing.expect_value(t, tabs_order(s, tree, c), "a,b,c*")
	testing.expect_value(t, tree.focus, c)
	testing.expect(t, tabs_shows(w, c))

	// The shown tab closes to its right neighbour and comes back between its neighbours.
	testing.expect(t, app.pane_tab_select(s, w, 1))
	app.pane_close_at(s, workspace, 0, tabs_find(s, tree, "b"))
	testing.expect_value(t, tabs_order(s, tree, tabs_find(s, tree, "a")), "a,c*")
	app.closed_reopen(s, w)
	b := tabs_find(s, tree, "b")
	if !testing.expect(t, b != layout.INVALID_NODE) {return}
	testing.expect_value(t, tabs_order(s, tree, b), "a,b*,c")
	testing.expect_value(t, tree.focus, b)
	testing.expect_value(t, layout.stack_count(tree, tabs_find(s, tree, "left")), 1)

	// A pane closed out of a tab of two returns into that tab, beside the pane it shared it with.
	if !tabs_split(t, s, w, "d") {return}
	testing.expect(t, app.pane_tab_select(s, w, 0))
	app.pane_close_at(s, workspace, 0, tabs_find(s, tree, "d"))
	testing.expect_value(t, tabs_order(s, tree, b), "a*,b,c")
	app.closed_reopen(s, w)
	testing.expect_value(t, tabs_order(s, tree, b), "a,b+d*,c")
	testing.expect_value(t, tree.focus, tabs_find(s, tree, "d"))
}

// Float and Linked window take a pane out of its place first, so they are offered for it.
@(test)
a_pane_tab_floats_and_links_on_its_own :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	if !palette_fixture_create(t, &f, "pane-tabs-float", second_window = false) {return}
	s := &f.state
	w := s.windows[0]
	if !tabs_build(t, s, w, 3) {return}
	tree := app.window_tree(w)
	for pane in w.panes {
		if layout.stack_count(tree, pane.node) < 2 {continue}
		refused := app.pane_header_refusals(s, w, pane)
		testing.expect_value(t, refused[.Dock], app.Pane_Header_Refusal.None)
		testing.expect_value(t, refused[.Linked_Window], app.Pane_Header_Refusal.None)
	}

	app.floating_toggle(s, w)
	c := tabs_find(s, tree, "c")
	testing.expect(t, layout.is_floating(tree, c))
	testing.expect_value(t, layout.stack_count(tree, c), 1)
	testing.expect_value(t, tabs_order(s, tree, tabs_find(s, tree, "a")), "a,b*")

	// A pane sharing a tab with another leaves the whole place for its linked window.
	app.pane_focus(s, w, tabs_find(s, tree, "b"))
	if !tabs_split(t, s, w, "d") {return}
	app.pane_link_toggle(s, w)
	d := tabs_find(s, tree, "d")
	testing.expect(t, layout.link_root(tree, d) == d, "the pane alone has the linked window")
	d_content := layout.Content{.Terminal, tabs_session(s, tree, d).id}
	testing.expect(t, app.pane_link_window_of(s, d_content) != nil)
	testing.expect_value(t, tabs_order(s, tree, tabs_find(s, tree, "a")), "a,b*")
}

// A linked window adds tabs to its place and reorders them in the tab's own tree.
@(test)
a_linked_window_keeps_its_pane_tabs_in_the_tab :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	if !palette_fixture_create(t, &f, "pane-tabs-linked", second_window = false) {return}
	s := &f.state
	w := s.windows[0]
	if !tabs_build(t, s, w, 1) {return}
	home := app.window_tree(w)
	a := tabs_session(s, home, tabs_find(s, home, "a")).id
	app.pane_link_toggle(s, w)
	linked := app.pane_link_window_of(s, {.Terminal, a})
	if !testing.expect(t, linked != nil) {return}
	view := app.window_tree(linked)

	testing.expect(t, app.pane_tab_add_shell(s, linked, view.focus))
	tabs_name(s, view, view.focus, "b")
	b := tabs_find(s, home, "b")
	if !testing.expect(t, b != layout.INVALID_NODE, "the new tab joins the tab's tree") {return}
	testing.expect(t, layout.link_root(home, b) != layout.INVALID_NODE, "it stays in the linked window")
	testing.expect_value(t, tabs_order(s, home, b), "a,b*")
	testing.expect_value(t, tabs_order(s, view, view.focus), "a,b*")

	testing.expect(t, app.pane_tab_move(s, linked, -1))
	testing.expect_value(t, tabs_order(s, home, tabs_find(s, home, "b")), "b*,a")
	testing.expect(t, app.pane_tab_step(s, linked, 1))
	testing.expect_value(t, tabs_order(s, home, tabs_find(s, home, "b")), "b,a*")
}

@(test)
stack_commands_and_tab_here_place_panes_as_tabs :: proc(t: ^testing.T) {
	f: Palette_Fixture
	defer palette_fixture_destroy(t, &f)
	if !palette_fixture_create(t, &f, "pane-tabs-commands", second_window = false) {return}
	s := &f.state
	w := s.windows[0]
	if !tabs_build(t, s, w, 2) {return}
	tree := app.window_tree(w)

	// The left pane joins the place to its right as its last tab, keeping focus.
	app.pane_focus(s, w, tabs_find(s, tree, "left"))
	app.run_action(s, w, .Pane_Stack_Right)
	left := tabs_find(s, tree, "left")
	testing.expect_value(t, tabs_order(s, tree, left), "a,b,left*")
	testing.expect_value(t, tree.focus, left)
	testing.expect_value(t, len(w.panes), 1)
	app.run_action(s, w, .Pane_Stack_Left)
	testing.expect_value(t, layout.stack_count(tree, tree.focus), 3)

	// Tab here opens content after the shown tab, in front, also from a pane inside a tab of two.
	if !tabs_split(t, s, w, "d") {return}
	_, opened := app.shell_open_placed(s, w, tree.focus, {}, .Stack)
	testing.expect(t, opened)
	testing.expect_value(t, layout.stack_count(tree, tree.focus), 4)
	testing.expect_value(t, layout.stack_index(tree, tree.focus), 3)
	testing.expect_value(t, len(w.panes), 1)

	// The tab strip's label stacks only shown panes behind the focused one.
	_, behind := app.tab_pane_behind(s, w.workspace.tabs[0], 0)
	testing.expect(t, !behind, "hidden tabs are not stacked behind the label")
}

// 1-tab places and nested places survive layout.json save and restore with their depths and tab counts.
@(test)
recursive_places_save_and_restore :: proc(t: ^testing.T) {
	directory, directory_error := os.make_directory_temp("", "aio-recursive-places-*", context.allocator)
	if !testing.expect_value(t, directory_error, nil) {return}
	defer delete(directory)
	defer testing.expect_value(t, os.remove_all(directory), nil)
	settings_path := strings.concatenate({directory, "/settings.ini"}, context.temp_allocator)
	layout_path := strings.concatenate({directory, "/layout.json"}, context.temp_allocator)
	settings := idle_shell_settings(t, "cursor.blink = false\n")
	if !testing.expect_value(t, os.write_entire_file(settings_path, settings), nil) {return}

	first: Saving_Fixture
	if !saving_start(t, &first, directory, layout_path, 1) {app.app_destroy(&first.state); return}
	w := first.state.windows[0]
	if !tabs_build(t, &first.state, w, 2) {app.app_destroy(&first.state); return}
	tree := app.window_tree(w)
	// Wrap the left standalone pane in a 1-tab place.
	left := tabs_find(&first.state, tree, "left")
	testing.expect(t, app.pane_group_pane(&first.state, w, left))
	// Inside the right place's shown tab, split and start a nested 2-tab place.
	b := tabs_find(&first.state, tree, "b")
	app.pane_focus(&first.state, w, b)
	if !tabs_split(t, &first.state, w, "c") {app.app_destroy(&first.state); return}
	testing.expect(t, app.pane_tab_add_shell(&first.state, w, tree.focus))
	tabs_name(&first.state, tree, tree.focus, "d")
	app.window_relayout(&first.state, w)
	testing.expect_value(t, len(w.stacks), 3)
	app.layout_state_save(&first.state)
	app.app_destroy(&first.state)

	second: Saving_Fixture
	defer app.app_destroy(&second.state)
	if !saving_start(t, &second, directory, layout_path, 2) {return}
	w2 := second.state.windows[0]
	app.window_resize(&second.state, w2, 1600, 900)
	tree2 := app.window_tree(w2)
	testing.expect_value(t, len(w2.stacks), 3)
	// 1-tab place on left, 2-tab outer place on right, 2-tab nested place at depth 2.
	depths: [3]int
	counts: [3]int
	for stack, i in w2.stacks {
		depths[i] = stack.depth
		counts[i] = layout.stack_count(tree2, stack.root)
	}
	testing.expect_value(t, depths, [3]int{1, 1, 2})
	testing.expect_value(t, counts, [3]int{1, 2, 2})
	// The left pane was grouped alone, so its place stays when it is left alone again (WORK-712).
	testing.expect(t, tree2.nodes[w2.stacks[0].root].(layout.Place).kept)
	testing.expect(t, !tree2.nodes[w2.stacks[1].root].(layout.Place).kept)
}
