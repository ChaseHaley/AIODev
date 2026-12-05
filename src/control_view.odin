package main

import "aio:cli_protocol"
import "aio:layout"
import "core:math"

// The snapshot borrows titles and names; its arrays and tree nodes live until the tick ends.
control_view :: proc(app: ^App) -> Outcome {
	windows := make([dynamic]cli_protocol.View_Window_Report, 0, len(app.windows), context.temp_allocator)
	for w in app.windows {
		if w.phase == .Preparing || w.phase == .Closing {continue}
		workspace := window_link_workspace(w)
		if !window_linked(w) && w.workspace != nil {workspace = w.workspace.id}
		append(&windows, cli_protocol.View_Window_Report {
			id = u64(w.id),
			focused = w.focused,
			workspace = workspace,
			linked = window_linked(w),
		})
	}
	selected := window_focused_or_primary(app)
	workspaces := make(
		[dynamic]cli_protocol.View_Workspace_Report, 0, len(app.workspaces), context.temp_allocator,
	)
	for workspace in app.workspaces {
		if !workspace_listed(workspace) {continue}
		w := window_for_workspace(app, workspace)
		report := cli_protocol.View_Workspace_Report {
			id = workspace.id,
			name = workspace.name,
			selected = selected != nil &&
				(selected.workspace == workspace || window_link_workspace(selected) == workspace.id),
			tabs = make([]cli_protocol.View_Tab_Report, len(workspace.tabs), context.temp_allocator),
		}
		for tab, index in workspace.tabs {
			shown := w != nil && w.phase == .Shown && workspace.selected == index
			report.tabs[index] = view_tab_report(tab, index, workspace.selected == index, shown ? w : nil)
		}
		append(&workspaces, report)
	}
	return {payload = Outcome_View(cli_protocol.View_Report {
		revision = app.events.revision,
		windows = windows[:],
		workspaces = workspaces[:],
		panes = pane_reports(app, nil),
		contents = view_content_reports(app),
	})}
}

// Every pane that is not a terminal, in workspace and tab order, and what it shows.
@(private = "file")
view_content_reports :: proc(app: ^App) -> []cli_protocol.View_Content_Report {
	reports := make([dynamic]cli_protocol.View_Content_Report, context.temp_allocator)
	for workspace in app.workspaces {
		if !workspace_listed(workspace) {continue}
		w := window_for_workspace(app, workspace)
		placer := pane_placer_make(app, w)
		walk := workspace_other_panes(app, workspace)
		for pane, ok := workspace_pane_next(&walk); ok; pane, ok = workspace_pane_next(&walk) {
			content := pane.content
			report := cli_protocol.View_Content_Report {
				kind           = CONTENT_POLICY[content.kind].word,
				id             = content.id,
				workspace      = workspace.id,
				workspace_name = workspace.name,
				tab            = pane.tab + 1,
				title          = content_title(app, content),
				focused        = pane_report_focused(app, w, workspace, pane),
				hidden         = layout.pane_hidden(&workspace.tabs[pane.tab].tree, pane.node),
				rect           = pane_placer_rect(&placer, workspace, pane),
			}
			switch content.kind {
			case .Terminal, .Settings:
			case .Markdown:
				if markdown := markdown_find(app, content.id); markdown != nil {
					report.file, report.directory = markdown.path, markdown.directory
					report.editing = markdown_editing(markdown)
				}
			case .Changes:
				if changes := changes_find(app, content.id); changes != nil {
					report.directory = changes.directory
					report.scope = changes_scope_name(changes.scope)
					report.source = changes.model.view.source_label
					report.worktree = changes.worktree_pick
				}
			case .Web:
				if web := web_find(app, content.id); web != nil {
					report.url, report.loading = web.url, web.loading
				}
			case .Neovim:
				if neovim := neovim_find(app, content.id); neovim != nil {
					report.file, report.directory = neovim_file(neovim), neovim_directory(neovim)
					report.shell = neovim.shell
					report.unsaved = neovim_unsaved_buffers(neovim)
					report.exited, report.markdown = neovim.exited, neovim.markdown_pane
				}
			}
			append(&reports, report)
		}
	}
	return reports[:]
}

// How app.view names content.
@(private = "file", require_results)
view_content_ref :: proc(content: layout.Content) -> cli_protocol.View_Content_Ref {
	return {CONTENT_POLICY[content.kind].word, content.id}
}

@(private = "file")
view_tab_report :: proc(tab: ^Tab, index: int, selected: bool, w: ^Window) -> cli_protocol.View_Tab_Report {
	tree := &tab.tree
	nodes := make([]cli_protocol.View_Node_Report, len(tree.nodes), context.temp_allocator)
	used := 0
	report := cli_protocol.View_Tab_Report {
		id = tab.id,
		index = index + 1,
		name = tab.name,
		title = tab_display_title(tab, index + 1),
		group = tab.group,
		selected = selected,
		view = "split",
		root = view_node_report(tree, tree.root, false, nodes, &used),
	}
	if content, found := layout.focused_content(tree); found {
		report.focused_content = view_content_ref(content)
		if content.kind == .Terminal {report.focused_pane = content.id}
	}
	switch tree.fill {
	case .None:
		switch tree.zoom {
		case .None:
		case .Place:
			report.view = "zoom"
		case .Pane:
			report.view = "zoom_pane"
		}
	case .Content:
		report.view = "fill"
	case .Screen:
		report.view = "fullscreen"
	}
	floats := make([dynamic]cli_protocol.View_Float_Report, context.temp_allocator)
	for value, id in tree.nodes {
		floating: layout.Float
		is_float := false
		#partial switch node in value {
		case layout.Pane:
			floating, is_float = node.float, node.floating
		case layout.Split:
			floating, is_float = node.float, node.floating
		}
		if !is_float {continue}
		root := view_node_report(tree, layout.Node_Id(id), true, nodes, &used)
		if root == 0 {continue}
		bounds := floating.bounds
		float_report := cli_protocol.View_Float_Report {
			bounds = {bounds.x, bounds.y, bounds.width, bounds.height},
			stack = floating.stack,
			minimized = floating.minimized,
			root = root,
		}
		if w != nil && w.metrics.cell_width > 0 && w.metrics.cell_height > 0 {
			area := floating_area(w)
			if rect, found := layout.float_rect(tree, layout.Node_Id(id), area); found {
				float_report.cells = [4]int {
					int(math.round((rect.x - area.x) / w.metrics.cell_width)),
					int(math.round((rect.y - area.y) / w.metrics.cell_height)),
					int(math.round(rect.width / w.metrics.cell_width)),
					int(math.round(rect.height / w.metrics.cell_height)),
				}
			}
		}
		append(&floats, float_report)
	}
	report.floats = floats[:]
	report.nodes = nodes[:used]
	return report
}

// A floating root is reported separately, while its old slot contributes nothing to the tiled tree. A place
// with tabs is one leaf listing the panes of all its tabs in tab order, and as content the one its shown tab
// focuses. Returns the node's 1-based position in nodes, or 0 when nothing under it is reported.
@(private = "file")
view_node_report :: proc(
	tree: ^layout.Layout,
	id: layout.Node_Id,
	include_float: bool,
	nodes: []cli_protocol.View_Node_Report,
	used: ^int,
) -> int {
	if int(id) >= len(tree.nodes) {return 0}
	report: cli_protocol.View_Node_Report
	switch node in tree.nodes[id] {
	case layout.Vacant:
		return 0
	case layout.Pane:
		if node.floating && !include_float {return 0}
		report.content = view_content_ref(node.content)
		if node.content.kind == .Terminal {report.pane = node.content.id}
	case layout.Place:
		if node.floating && !include_float {return 0}
		if !view_stack_report(tree, id, &report) {return 0}
	case layout.Split:
		if node.floating && !include_float {return 0}
		if node.stacked {
			if !view_stack_report(tree, id, &report) {return 0}
			break
		}
		first := view_node_report(tree, node.first, false, nodes, used)
		second := view_node_report(tree, node.second, false, nodes, used)
		if first == 0 {return second}
		if second == 0 {return first}
		report.split = node.axis == .Horizontal ? "right" : "down"
		report.ratio, report.first, report.second = node.ratio, first, second
	}
	nodes[used^] = report
	used^ += 1
	return used^
}

// Fills a place's leaf: the panes of its tabs in tab order, and the one its shown tab focuses; false when it
// has none.
@(private = "file")
view_stack_report :: proc(
	tree: ^layout.Layout,
	root: layout.Node_Id,
	report: ^cli_protocol.View_Node_Report,
) -> bool {
	panes := make([dynamic]layout.Content, context.temp_allocator)
	layout.contents(tree, root, &panes)
	if len(panes) == 0 {return false}
	focused, _ := layout.pane_content(tree, layout.tab_pane(tree, layout.stack_shown_tab(tree, root)))
	tabs := make([dynamic]u32, 0, len(panes), context.temp_allocator)
	contents := make([]cli_protocol.View_Content_Ref, len(panes), context.temp_allocator)
	for content, i in panes {
		contents[i] = view_content_ref(content)
		if content == focused {report.content = contents[i]}
		if content.kind != .Terminal {continue}
		append(&tabs, content.id)
		if content == focused {report.pane = content.id}
	}
	report.tabs, report.tab_contents = tabs[:], contents
	return true
}
