package main

import "aio:layout"
import "cosmos:platform"
import "cosmos:render"
import "aio:settings"
import "aio:term"
import "aio:views"
import "core:fmt"
import "core:log"
import "core:math/rand"
import "core:slice"
import "core:strings"
import "cosmos:ui"

// render and term are used only when AIO_CONTROL is set.
_ :: render
_ :: term

Tab :: struct {
	id: u32,
	marked: bool,
	tree: layout.Layout,
	title: string,
	name: string,
	// The tab's Tab_Group in its workspace, 0 for none.
	group: u32,
	documents: Document_List,
}

Workspace :: struct {
	provisional: bool, // A tear-off preview borrows a runtime until the drop commits.
	id: u32,
	name: string,
	icon: Workspace_Icon,
	tabs: [dynamic]^Tab,
	selected: int,
	next_tab_id: u32,
	selection_anchor: u32,
	// The settings page's reading position and open rows while no window shows this workspace.
	settings_scroll: f32,
	settings_view: views.Editor_View,
	documents: Document_List,
	// The labels on runs of tabs, in no particular order; tabs name them by id.
	groups: [dynamic]Tab_Group,
	next_group_id: u32,
}

@(require_results)
workspace_default_name :: proc(app: ^App) -> string {
	adjectives := [?]string{
		"Quiet", "Bright", "Gentle", "Brave", "Curious", "Happy", "Misty", "Sunny",
		"Calm", "Clever", "Cozy", "Daring", "Distant", "Dreamy", "Eager", "Fair",
		"Friendly", "Hidden", "Jolly", "Kind", "Lively", "Lucky", "Merry", "Nimble",
		"Peaceful", "Playful", "Quick", "Soft", "Still", "Swift", "Warm", "Wild",
	}
	colors := [?]string{
		"Amber", "Azure", "Blue", "Bronze", "Coral", "Crimson", "Emerald", "Golden",
		"Green", "Indigo", "Ivory", "Jade", "Lavender", "Lilac", "Lime", "Maroon",
		"Mint", "Olive", "Orange", "Peach", "Pearl", "Pink", "Plum", "Purple",
		"Rose", "Ruby", "Saffron", "Scarlet", "Silver", "Teal", "Violet", "White",
	}
	nouns := [?]string{
		"Badger", "Brook", "Canyon", "Cedar", "Cloud", "Comet", "Cove", "Dawn",
		"Dune", "Falcon", "Fern", "Finch", "Forest", "Fox", "Glen", "Grove",
		"Harbor", "Heron", "Hill", "Island", "Lake", "Lark", "Maple", "Meadow",
		"Moon", "Otter", "Panda", "Pine", "River", "Sparrow", "Star", "Willow",
	}
	// Probe from a random phrase: even repeated collisions terminate without numbered suffixes.
	count := len(adjectives) * len(colors) * len(nouns)
	start := rand.int_max(count)
	for offset in 0 ..< count {
		index := (start + offset) % count
		noun := index % len(nouns)
		index /= len(nouns)
		candidate := fmt.tprintf("%s %s %s", adjectives[index / len(colors)],
			colors[index % len(colors)], nouns[noun])
		if workspace_name_taken(app, candidate, 0) {continue}
		owned, err := strings.clone(candidate)
		if err != nil {return ""}
		return owned
	}
	return ""
}

// Provisional previews never reserve names; an editor may exclude its own workspace.
workspace_name_taken :: proc(app: ^App, name: string, except: u32) -> bool {
	for workspace in app.workspaces {
		if !workspace.provisional && workspace.id != except && strings.equal_fold(workspace.name, name) {
			return true
		}
	}
	return false
}

selected_tab :: proc(workspace: ^Workspace) -> ^Tab {
	if workspace == nil || len(workspace.tabs) == 0 {return nil}
	return workspace.tabs[workspace.selected]
}

// Opens a tab holding one new terminal session and returns that session's id.
@(require_results)
tab_create :: proc(
	app: ^App,
	workspace: ^Workspace,
	command: string = "",
	directory: string = "",
	profile_id: string = "",
) -> (
	session: u32,
	ok: bool,
) {
	tab, reserved := tab_record_reserve(workspace)
	if !reserved {return 0, false}
	id, opened := session_open(app, command, directory, profile_id)
	if !opened {
		tab_record_free(tab)
		return 0, false
	}
	if layout.init(&tab.tree, {.Terminal, id}) != nil {
		session_close(app, id)
		tab_record_free(tab)
		return 0, false
	}
	tab_record_commit(app, workspace, tab)
	return id, true
}

workspace_destroy :: proc(workspace: ^Workspace) {
	for tab in workspace.tabs {tab_record_free(tab)}
	documents_destroy(&workspace.documents)
	views.editor_view_destroy(&workspace.settings_view)
	delete(workspace.tabs)
	for &group in workspace.groups {tab_group_destroy(&group)}
	delete(workspace.groups)
	delete(workspace.name)
	delete(workspace.icon.emoji)
	free(workspace)
}

// What showing a tab does to the marked tabs: a plain choice marks only it, while multiselection and moves
// that already set the marks keep them.
Tab_Selection_Mode :: enum {
	Replace_Marks,
	Preserve_Marks,
}

tab_select :: proc(app: ^App, w: ^Window, index: int, mode := Tab_Selection_Mode.Replace_Marks) {
	if index < 0 || index >= len(w.workspace.tabs) {return}
	if mode == .Replace_Marks {tab_select_one(w.workspace, index); mark_all_dirty(app)}
	focus_leave(app, w)
	w.workspace.selected = index
	if tab_group_reveal(w.workspace, index) {layout_state_touch(app)}
	window_relayout(app, w)
	rail_reveal_active(w)
	focus_enter(app, w)
}

// Shows a tab a person chose, as tab_select, and puts away the rail overlay that may have shown it.
tab_show :: proc(app: ^App, w: ^Window, index: int) {
	tab_select(app, w, index)
	rail_overlay_dismiss(app, w)
}

tab_select_one :: proc(workspace: ^Workspace, index: int) {
	for tab, i in workspace.tabs {tab.marked = i == index}
	workspace.selection_anchor = workspace.tabs[index].id
}

// Chooses a tab without a window's focus transition, keeping selection and its marks together.
workspace_tab_choose :: proc(workspace: ^Workspace, index: int) {
	workspace.selected = index
	_ = tab_group_reveal(workspace, index)
	tab_select_one(workspace, index)
}

tab_new :: proc(app: ^App, w: ^Window) {
	if !pane_minimum_single(app, w) {return}
	if _, created := tab_create(app, w.workspace); !created {
		notify(app, .Error, "Could not create a tab.")
		return
	}
	tab_show(app, w, len(w.workspace.tabs) - 1)
}

// Opens the Nth visible profile from profile.order, matching the profile.open_N shortcuts.
tab_new_profile :: proc(app: ^App, w: ^Window, index: int) {
	if !pane_minimum_single(app, w) {return}
	indices: [settings.PROFILE_LIMIT]int
	count := settings.profiles_in_order(&app.settings.profiles, indices[:], visible_only = true)
	if index < 0 || index >= count {
		notify(app, .Error, "That shell profile is not available.")
		return
	}
	tab_new_profile_id(app, w, app.settings.profiles.items[indices[index]].id)
}

// Opens a tab running the profile `profile_id` names, which must still have a shell to launch.
tab_new_profile_id :: proc(app: ^App, w: ^Window, profile_id: string) {
	if !pane_minimum_single(app, w) {return}
	if _, requested := settings.profile_resolve(&app.settings, profile_id); !requested {
		notify(app, .Error, "That shell profile is not available.")
		return
	}
	if _, created := tab_create(app, w.workspace, profile_id = profile_id); !created {
		notify(app, .Error, "Could not create a tab.")
		return
	}
	tab_show(app, w, len(w.workspace.tabs) - 1)
}

// Whether a close of tab `index`, which must exist, covers tab `i`: the whole marked group when `index` is
// marked, otherwise that tab alone.
@(private)
tab_close_covers :: proc(workspace: ^Workspace, index, i: int) -> bool {
	return workspace.tabs[index].marked ? workspace.tabs[i].marked : i == index
}

tab_close :: proc(app: ^App, w: ^Window, index: int) {
	workspace := w.workspace
	if index < 0 || index >= len(workspace.tabs) {return}
	several := workspace.tabs[index].marked
	// Closing one tab can clear the marks on the rest, so the covered tabs are named by id before any close.
	ids := make([dynamic]u32, 0, len(workspace.tabs), context.temp_allocator)
	for tab, i in workspace.tabs {if tab_close_covers(workspace, index, i) {_ = append(&ids, tab.id)}}
	for id in ids {
		if current := tab_index_by_id(workspace, id); current >= 0 {
			closed_record_tab(app, workspace, current)
			workspace_close_tab_retire(app, workspace, current)
			// The close retired a workspace left with no tabs.
			if !workspace_registered(app, workspace) {return}
		}
	}
	if several && len(workspace.tabs) > 0 {workspace_tab_choose(workspace, workspace.selected)}
}

// The tabs a close of `index` affects, its whole selected group when marked, and their panes.
@(private)
tab_close_scope :: proc(workspace: ^Workspace, index: int) -> (tabs, panes: int, split: bool) {
	if index < 0 || index >= len(workspace.tabs) {return}
	for tab, i in workspace.tabs {
		if !tab_close_covers(workspace, index, i) {continue}
		count := tab_pane_count(tab)
		tabs, panes = tabs + 1, panes + count
		split ||= count > 1
	}
	return
}

// Reported running or blocked work always needs confirmation, including in selected groups.
tab_close_has_work :: proc(app: ^App, workspace: ^Workspace, index: int) -> bool {
	if index < 0 || index >= len(workspace.tabs) {return false}
	for tab, i in workspace.tabs {
		if !tab_close_covers(workspace, index, i) {continue}
		walk := tab_status_panes(app, &tab.tree, i)
		for pane, ok := workspace_pane_next(&walk); ok; pane, ok = workspace_pane_next(&walk) {
			if status_has_work(pane.status) {return true}
		}
	}
	return false
}

// Whether `status`, a pane's program status or nil, reports running or blocked work.
status_has_work :: proc(status: ^Session_Entry) -> bool {
	if status == nil {return false}
	for record in status.statuses {
		if record.state == .Working || record.state == .Blocked {return true}
	}
	return false
}

// Whether a close of tab `index` covers a Neovim with unsaved buffers.
tab_close_has_unsaved :: proc(app: ^App, workspace: ^Workspace, index: int) -> bool {
	if index < 0 || index >= len(workspace.tabs) {return false}
	for tab, i in workspace.tabs {
		if tab_close_covers(workspace, index, i) && neovim_unsaved_in(app, &tab.tree) {return true}
	}
	return false
}

// The split-tab preference does not disable protection for explicitly reported ongoing work or unsaved
// Neovim buffers. `restore` is a close subset's replaced marks, which a question takes when it asks.
tab_close_request :: proc(app: ^App, w: ^Window, index: int, restore: ^[dynamic]u32 = nil) {
	_, _, split := tab_close_scope(w.workspace, index)
	confirm := .Close_Split_Tab in app.settings.interface.confirm
	guarded := tab_close_has_work(app, w.workspace, index) || tab_close_has_unsaved(app, w.workspace, index)
	if !guarded && (!split || !confirm) {
		tab_close(app, w, index)
		return
	}
	pending_close_open_tab(app, w, index, restore)
}

tab_duplicate :: proc(app: ^App, w: ^Window, index: int) {
	pane, _ := workspace_focused_session_pane(app, w.workspace, index)
	entry := pane.session
	if entry == nil || !pane_minimum_single(app, w) {return}
	directory, refused := pane_directory(app, entry)
	if refused {notify_directory_refused(app)}
	// Opening a session can move app.sessions, and `entry` with it.
	pinned := entry.documents[:]
	session, created := tab_create(app, w.workspace, entry.header.command, directory, entry.profile_id)
	if !created {
		notify(app, .Error, "Could not duplicate the tab.")
		return
	}
	copy_tab := w.workspace.tabs[len(w.workspace.tabs) - 1]
	_ = documents_copy(&copy_tab.documents, w.workspace.tabs[index].documents[:])
	// The copy opens outside the group, so it takes the group's links to list what the original lists.
	if group := tab_group_of(w.workspace, index); group != nil && copy_tab.group != group.id {
		documents_hand_down(&copy_tab.documents, group.documents[:])
	}
	_ = documents_copy(&session_find(app, session).documents, pinned)
	tab_show(app, w, len(w.workspace.tabs) - 1)
}

tab_move_marked :: proc(app: ^App, w: ^Window, end: bool) {
	order := slice.clone(w.workspace.tabs[:], context.temp_allocator)
	marked := make([]bool, len(order), context.temp_allocator)
	indices := make([]int, len(order), context.temp_allocator)
	slot := 0
	for tab, i in order {marked[i] = tab.marked; if end && !tab.marked {slot += 1}}
	if !ui.tab_marked_order(marked, slot, indices) {return}
	desired := make([]^Tab, len(order), context.temp_allocator)
	for original, to in indices {desired[to] = order[original]}
	tabs_apply_order(app, w, desired)
	moved := make([dynamic]^Tab, 0, len(order), context.temp_allocator)
	for tab in w.workspace.tabs {if tab.marked {append(&moved, tab)}}
	tab_groups_settle(w.workspace, moved[:])
	layout_state_touch(app)
}

// Puts back the marks a subset close replaced and releases the list, falling back to the active tab
// when all of them closed. The one exit of a close subset, whether its question was answered,
// dismissed or never asked.
tab_close_restore :: proc(w: ^Window, restore: ^[dynamic]u32) {
	defer {
		delete(restore^)
		restore^ = {}
	}
	if len(restore^) == 0 {return}
	kept := false
	for tab in w.workspace.tabs {
		tab.marked = false
		for id in restore^ {tab.marked ||= tab.id == id}
		kept ||= tab.marked
	}
	if !kept && len(w.workspace.tabs) > 0 {workspace_tab_choose(w.workspace, w.workspace.selected)}
	w.dirty = true
}

// Closes the tabs right of `anchor`, or every tab outside it: its marked group when it is marked,
// otherwise every other tab. The marks show the tabs closing until the question, if one asks, is
// answered; the question then holds the marks to put back.
tab_close_subset :: proc(app: ^App, w: ^Window, right: bool, anchor: int) {
	if anchor < 0 || anchor >= len(w.workspace.tabs) {return}
	several := w.workspace.tabs[anchor].marked
	restore, err := make([dynamic]u32, 0, len(w.workspace.tabs))
	if err != nil {
		notify(app, .Error, "Could not select tabs to close.")
		return
	}
	for tab in w.workspace.tabs {if tab.marked {append(&restore, tab.id)}}
	first := -1
	for tab, i in w.workspace.tabs {
		tab.marked = right ? i > anchor : (several ? !tab.marked : i != anchor)
		if tab.marked && first < 0 {first = i}
	}
	if first >= 0 {tab_close_request(app, w, first, &restore)}
	tab_close_restore(w, &restore)
}

tab_index_by_id :: proc(workspace: ^Workspace, id: u32) -> int {
	for tab, i in workspace.tabs {if tab.id == id {return i}}
	return -1
}

@(private)
workspace_close_tab :: proc(app: ^App, workspace: ^Workspace, original_index: int) {
	index := original_index
	if index < 0 || index >= len(workspace.tabs) {return}
	tab := workspace.tabs[index]
	for w in app.windows {if w.workspace == workspace {_ = gesture_cancel(app, w)}}
	for current, i in workspace.tabs {if current == tab {index = i; break}}
	was_selected := index == workspace.selected
	if was_selected {
		for w in app.windows {if w.workspace == workspace {focus_leave(app, w)}}
	}
	terminal := tab_session_panes(app, &tab.tree, index)
	for pane, ok := workspace_pane_next(&terminal); ok; pane, ok = workspace_pane_next(&terminal) {
		session_close(app, pane.content.id)
	}
	// The record leaves the list and selection names a remaining tab before anything can observe either.
	ordered_remove(&workspace.tabs, index)
	workspace.selected = tab_selected_after_remove(workspace.selected, index, len(workspace.tabs))
	// A close never uncovers a folded tab: the nearest shown one takes its place. With none shown, tidying
	// unfolds the selected tab's group.
	if len(workspace.tabs) > 0 && !tab_shown(workspace, workspace.selected) {
		if next := tab_nearest_shown(workspace, workspace.selected); next >= 0 {workspace.selected = next}
	}
	tab_groups_tidy(workspace)
	app_event_push(app, .Tab_Closed, Event_Tab{tab.id, workspace.id})
	tab_record_free(tab)
	workspace_mutation_finish(app, workspace, {.Structure})
	for i := len(app.windows) - 1; i >= 0; i -= 1 {
		w := app.windows[i]
		if w.workspace != workspace {continue}
		tab_strip_remove(&w.tab_strip, index)
		if len(workspace.tabs) > 0 {
			window_relayout(app, w)
			rail_reveal_active(w)
			if was_selected {focus_enter(app, w)}
		}
	}
}

// Closes a tab and retires the workspace when it was the last, as workspace_close_empty does: the window
// showing it receives the replacement workspace or closes.
@(private)
workspace_close_tab_retire :: proc(
	app: ^App,
	workspace: ^Workspace,
	original_index: int,
	replace_window := true,
) {
	workspace_close_tab(app, workspace, original_index)
	workspace_close_empty(app, workspace, replace_window)
}

window_update_title :: proc(app: ^App, w: ^Window) {
	tab := selected_tab(w.workspace)
	tab_update_title(app, tab)
	title := tab.title != "" ? tab.title : app.app_id
	if !app.platform_ready {return}
	if platform.window_set_title(&app.platform, w.id, title) != .None {
		log.error("setting the window title failed")
	}
}

when AIO_CONTROL {
	// The shown workspace's tabs, or the first workspace's while every window is hidden.
	verify_tabs_report :: proc(r: ^State_Report, app: ^App, w: ^Window) {
		empty: Workspace
		workspace := &empty
		if w != nil {
			workspace = w.workspace
		} else if len(app.workspaces) > 0 {
			workspace = app.workspaces[0]
		}
		state_value(r, "tabs.count", len(workspace.tabs))
		state_value(r, "tabs.selected", len(workspace.tabs) == 0 ? 0 : workspace.selected + 1)
		state_value(r, "sessions.count", len(app.sessions))
		// The tab under the pointer and the tab drawn pressed, by tab id; 0 is none.
		hovered, pressed: Tab_Chrome_Tab
		if w != nil {
			hovered, _ = w.tab_hover.(Tab_Chrome_Tab)
			pressed, _ = gesture_tab_pressed(w).(Tab_Chrome_Tab)
		}
		state_value(r, "tabs.hover", hovered.id)
		state_value(r, "tabs.pressed", pressed.id)
		for tab, i in workspace.tabs {
			n := i + 1
			row_index := -1
			row_rect, close_rect, strip_rect, strip_close: render.Rect
			position, hover, turn := f32(i), f32(0), f32(1)
			toward: [2]f32
			if w != nil {
				row_index, row_rect, close_rect = rail_tab_report_rects(w, i)
				position = tab_position(w, i)
				hover = tab_motion(w, i).hover.value
				strip_rect = window_tab_rect(app, w, i)
				strip_close = window_tab_close_rect(app, w, i)
				if label := tab_label_find(w, tab.id); label != nil && ui.motion_active(label.turn) {
					turn, toward = label.turn.value, label.toward
				}
			}
			state_value(r, state_key("tab.%d.id", n), tab.id)
			state_valuef(r, state_key("tab.%d.hover", n), "%g", hover)
			// WORK-483: the label's turn to another pane, 1 at rest, and the side the new title enters from.
			state_valuef(r, state_key("tab.%d.turn", n), "%g", turn)
			state_valuef(r, state_key("tab.%d.turn_toward", n), "%g,%g", toward.x, toward.y)
			state_value(r, state_key("tab.%d.marked", n), tab.marked)
			state_value(r, state_key("tab.%d.group", n), tab.group)
			state_value(r, state_key("tab.%d.shown", n), tab_shown(workspace, i))
			state_valuef(r, state_key("tab.%d.position", n), "%g", position)
			state_value(r, state_key("tab.%d.rail_row", n), row_index)
			state_rect(r, state_key("tab.%d.rect", n), row_rect)
			state_rect(r, state_key("tab.%d.close", n), close_rect)
			state_rect(r, state_key("tab.%d.strip_rect", n), strip_rect)
			state_rect(r, state_key("tab.%d.strip_close", n), strip_close)
			state_value(r, state_key("tab.%d.focus", n), tab.tree.focus)
			state_text(r, state_key("tab.%d.title", n), tab.title)
			state_value(r, state_key("tab.%d.zoomed", n), tab.tree.zoom != .None)
			state_word(r, state_key("tab.%d.zoom", n), tab.tree.zoom)
			count := 0
			for _, id in tab.tree.nodes {
				content, ok := layout.pane_content(&tab.tree, layout.Node_Id(id))
				if !ok {continue}
				count += 1
				if session := workspace_session_for_content(app, content); session != nil {
					g := term.geometry(session.session)
					state_valuef(r, state_key("tab.%d.pane.%d.grid", n, id), "%dx%d", g.columns, g.rows)
					state_value(r, state_key("tab.%d.pane.%d.keep_open", n, id), session.keep_open)
				}
				state_value(r, state_key("tab.%d.pane.%d.session", n, id), content.id)
				state_word(r, state_key("tab.%d.pane.%d.kind", n, id), content.kind)
				hidden := layout.pane_hidden(&tab.tree, layout.Node_Id(id))
				state_value(r, state_key("tab.%d.pane.%d.hidden", n, id), hidden)
				if floating, floated := layout.float_of(&tab.tree, layout.Node_Id(id)); floated {
					b := floating.bounds
					float_key := state_key("tab.%d.pane.%d.float", n, id)
					state_valuef(r, float_key, "%g,%g,%g,%g", b.x, b.y, b.width, b.height)
					state_value(r, state_key("tab.%d.pane.%d.minimized", n, id), floating.minimized)
					state_value(r, state_key("tab.%d.pane.%d.zoomed", n, id), floating.zoom != .None)
					state_word(r, state_key("tab.%d.pane.%d.zoom", n, id), floating.zoom)
				}
			}
			shown_floats, minimized_floats := layout.float_counts(&tab.tree)
			state_value(r, state_key("tab.%d.panes", n), count)
			state_value(r, state_key("tab.%d.floating", n), shown_floats)
			state_value(r, state_key("tab.%d.minimized", n), minimized_floats)
		}
		if w != nil {tab_groups_state_report(r, app, w)}
	}

	verify_workspace_index :: proc(app: ^App, w: ^Window) -> int {
		for workspace, i in app.workspaces {
			if workspace == w.workspace {return i + 1}
		}
		return 0
	}
}
