package main

import "aio:commands"
import "aio:layout"
import "cosmos:render"
import "aio:views"

// Why the window would refuse a pane header button for a pane. A refused button draws disabled, takes no
// press, and its tooltip says why.
Pane_Header_Refusal :: enum u8 {
	None,
	// A pane would end up below the minimum pane size.
	Minimum,
	// Floating would leave the tab without a tiled pane.
	Last_Tiled,
	// The pane's kind cannot have a linked window; its link_refusal says why.
	Not_Linkable,
	// Linking would leave this window without a pane of the tab.
	Keeps_One,
}

@(rodata)
PANE_HEADER_REFUSAL_TEXT := #partial [Pane_Header_Refusal]string {
	.None       = "",
	.Minimum    = "Too small to split: a pane would be below the minimum pane size.",
	.Last_Tiled = "The tab keeps one tiled pane; split it before floating this one.",
	.Keeps_One  = "A tab must keep one pane in this window.",
}

// The sentence that says why a window refuses a header button for `kind`'s pane.
@(require_results)
pane_header_refusal_text :: proc(kind: layout.Content_Kind, refusal: Pane_Header_Refusal) -> string {
	switch refusal {
	case .Not_Linkable:
		return CONTENT_POLICY[kind].link_refusal
	case .None, .Minimum, .Last_Tiled, .Keeps_One:
		return PANE_HEADER_REFUSAL_TEXT[refusal]
	}
	return ""
}

// Measures, on copies of the window's tree, which of `pane`'s header buttons the window would refuse.
// Every relayout stores the answer in the pane's view, so drawing and pointer handling only read it.
pane_header_refusals :: proc(
	app: ^App,
	w: ^Window,
	pane: layout.Pane_Rect,
) -> (
	refused: [Pane_Header_Button]Pane_Header_Refusal,
) {
	if _, refusal := pane_trial_split_minimum(app, w, pane.node, .Right); refusal != .None {
		refused[.Split_Right] = refusal
	}
	if _, refusal := pane_trial_split_minimum(app, w, pane.node, .Down); refusal != .None {
		refused[.Split_Down] = refusal
	}
	if !layout.is_floating(window_tree(w), pane.node) {
		refused[.Dock] = pane_trial_float(app, w, pane.node)
		refused[.Linked_Window] = pane_trial_link(app, w, pane)
	}
	return
}

// The refusal the window stored for a header button, from its last relayout.
pane_header_refused :: proc(
	w: ^Window,
	pane: layout.Pane_Rect,
	button: Pane_Header_Button,
) -> Pane_Header_Refusal {
	view := pane_view(w, pane.content)
	return view != nil ? view.header_refused[button] : .None
}

// A pane header button's tooltip card: under the label, a picture of the window as the button would leave
// it, measured on a copy of the window's tree, and a sentence telling the button apart from its neighbours.
// A refused button shows why instead of a picture.
pane_header_card :: proc(
	app: ^App,
	w: ^Window,
	pane: layout.Pane_Rect,
	button: Pane_Header_Button,
) -> Tooltip_Card {
	if refusal := pane_header_refused(w, pane, button); refusal != .None {
		return {description = pane_header_refusal_text(pane.content.kind, refusal)}
	}
	switch button {
	case .Links, .Commands, .Close:
	case .Edit:
		return {description = "Edit the file here; only the caret's line shows its markup. Edits save as you go."}
	case .Default_App:
		return {description = "Open the file in the program Windows opens Markdown files with."}
	case .Split_Right:
		return pane_preview_split(app, w, pane.node, .Right, "Right-click to choose what opens to the right.")
	case .Split_Down:
		return pane_preview_split(app, w, pane.node, .Down, "Right-click to choose what opens below.")
	case .Add_Tab:
		return {description = "Right-click to choose what opens as a tab."}
	case .Zoom:
		return pane_preview_view(app, w, pane.node, pane_zoom_event(app, w, pane.node))
	case .Fill_Window:
		return pane_preview_view(app, w, pane.node, .Toggle_Fill)
	case .Dock:
		return pane_preview_float(app, w, pane.node)
	case .Linked_Window:
		return pane_preview_linked(app, w, pane)
	}
	return {}
}

// The window as it shows `trial`, with `fill` and `shows` as its view, and `node` as the button's pane.
@(private = "file")
pane_preview_of :: proc(
	app: ^App,
	w: ^Window,
	trial: ^layout.Layout,
	fill: layout.Pane_Fill,
	shows: layout.Pane_Zoom,
	node: layout.Node_Id,
) -> views.Pane_Preview {
	g := window_geometry(app, w, fill)
	rects := make([dynamic]layout.Pane_Rect, 0, len(trial.nodes), context.temp_allocator)
	layout.place_shown(trial, g, shows, &rects)
	return pane_preview_rects(w, g.tiled, window_title_height_in(w, fill), rects[:], node)
}

@(private = "file")
pane_preview_rects :: proc(
	w: ^Window,
	content: layout.Rect,
	title: f32,
	rects: []layout.Pane_Rect,
	node: layout.Node_Id,
) -> views.Pane_Preview {
	panes := make([]render.Rect, len(rects), context.temp_allocator)
	chosen := -1
	for pane, i in rects {
		panes[i] = {pane.rect.x, pane.rect.y, pane.rect.width, pane.rect.height}
		if pane.node == node {chosen = i}
	}
	return {
		size = {f32(w.width), f32(w.height)},
		title = title,
		content = {content.x, content.y, content.width, content.height},
		panes = panes,
		pane = chosen,
	}
}

// The tree after a split, with the new pane `added`. A split takes each view where the table says: one in
// the tiling ends any zoom or fill but a Zoom of the place it splits in, and one in a float only that
// float's zoom and a fill showing one of its panes, so the tiling keeps any other view.
// Refused with .Minimum when a pane would fall below the minimum size, as the split itself is.
@(private = "file")
Split_Trial :: struct {
	trial: layout.Layout,
	added: layout.Node_Id,
}

@(private = "file")
pane_trial_split_minimum :: proc(
	app: ^App,
	w: ^Window,
	node: layout.Node_Id,
	direction: layout.Direction,
) -> (
	Split_Trial,
	Pane_Header_Refusal,
) {
	tree := window_tree(w)
	trial, copy_error := layout.clone(tree, context.temp_allocator)
	if copy_error != nil {return {added = layout.INVALID_NODE}, .None}
	added, split_error := layout.split_direction(
		&trial, node, direction, commands.SPLIT_DEFAULT.ratio, PANE_MEASUREMENT_CONTENT,
	)
	if split_error != nil {return {added = layout.INVALID_NODE}, .None}
	g := window_geometry(app, w, .None)
	after := make([dynamic]layout.Pane_Rect, 0, len(trial.nodes), context.temp_allocator)
	before := make([dynamic]layout.Pane_Rect, 0, len(tree.nodes), context.temp_allocator)
	layout.place_shown(&trial, g, .None, &after)
	layout.place_shown(tree, g, .None, &before)
	if !pane_minimum_allows(app, w, after[:], before[:], false) {return {trial, added}, .Minimum}
	return {trial, added}, .None
}

@(private = "file")
pane_preview_split :: proc(
	app: ^App,
	w: ^Window,
	node: layout.Node_Id,
	direction: layout.Direction,
	description: string,
) -> Tooltip_Card {
	split, _ := pane_trial_split_minimum(app, w, node, direction)
	if split.added == layout.INVALID_NODE {return {description = description}}
	view := layout.pane_view_pending(&split.trial)
	fill, _ := layout.pane_view_parts(view)
	preview := pane_preview_of(app, w, &split.trial, fill, layout.pane_view_shows(view), split.added)
	return {description = description, preview = preview}
}

// Zoom and Fill window follow the one view table, acting on the pane's container, so the picture shows the
// view the button leads to.
@(private = "file")
pane_preview_view :: proc(
	app: ^App,
	w: ^Window,
	node: layout.Node_Id,
	event: layout.Pane_View_Event,
) -> Tooltip_Card {
	trial, copy_error := layout.clone(window_tree(w), context.temp_allocator)
	if copy_error != nil {return {}}
	// Pressing the header focuses its pane first, and the view acts on the focused pane.
	_ = layout.focus_set(&trial, node)
	from := layout.pane_view_at(&trial, node)
	to, fill := layout.pane_view_next(&trial, node, event)
	floating := layout.is_floating(&trial, node)
	description: string
	switch to {
	case .Split:
		description = "Show the tab's other panes again."
		if floating {
			_, zoom := layout.pane_view_parts(from)
			description = zoom != .None ? "Show the float's other panes again." : "Return this pane to its float."
		}
	case .Zoom:
		if layout.has_place(&trial, node) {
			description = "This pane's tab area fills the tab, its tabs still there to switch. The tab bar and " +
				"panels stay."
			if floating {description = "This pane's tab area fills its float, its tabs still there to switch."}
			break
		}
		description = "This pane fills the tab. The tab bar and panels stay."
		if floating {description = "This pane fills its float."}
	case .Zoom_Pane:
		description = "This pane fills the tab. The tab bar and panels stay."
		if floating {description = "This pane fills its float."}
	case .Fill, .Fill_Over_Zoom, .Fill_Over_Zoom_Pane:
		description = "This pane covers the window. The tabs and panels slide away."
	case .Screen, .Screen_Over_Zoom, .Screen_Over_Zoom_Pane:
		description = "This pane covers the screen."
	}
	layout.pane_view_set(&trial, node, to)
	shows := layout.pane_view_shows(layout.pane_view_of(trial.fill, trial.zoom))
	preview := pane_preview_of(app, w, &trial, fill, shows, node)
	return {description = description, preview = preview}
}

// Floats `node` on a copy of the window's tree, as Float would, and returns where it floats there;
// .Last_Tiled when the tab would keep none.
@(private = "file")
pane_trial_float_layout :: proc(
	app: ^App,
	w: ^Window,
	node: layout.Node_Id,
) -> (
	layout.Layout,
	layout.Node_Id,
	Pane_Header_Refusal,
	bool,
) {
	tree := window_tree(w)
	trial, copy_error := layout.clone(tree, context.temp_allocator)
	if copy_error != nil {return {}, node, .None, false}
	floated := pane_tab_take_out(app, w, &trial, node, .Longer)
	if !layout.set_floating(&trial, floated, true, floating_bounds_new(w, tree)) {
		return {}, node, .Last_Tiled, false
	}
	return trial, floated, .None, true
}

@(private = "file")
pane_trial_float :: proc(app: ^App, w: ^Window, node: layout.Node_Id) -> Pane_Header_Refusal {
	_, _, refusal, _ := pane_trial_float_layout(app, w, node)
	return refusal
}

// Floating, like linking, changes which panes the tiling shows, which ends any zoom or fill.
@(private = "file")
pane_preview_float :: proc(app: ^App, w: ^Window, node: layout.Node_Id) -> Tooltip_Card {
	description := "Lift this pane above the tab, in this window, to move and size freely."
	trial, floated, _, ok := pane_trial_float_layout(app, w, node)
	if !ok {return {description = description}}
	return {description = description, preview = pane_preview_of(app, w, &trial, .None, .None, floated)}
}

// Links `pane` on a copy of the window's tree, as Linked window would. A linked window's own button
// returns the pane to its tab, which is never refused.
@(private = "file")
pane_trial_link_layout :: proc(
	app: ^App,
	w: ^Window,
	pane: layout.Pane_Rect,
) -> (
	layout.Layout,
	Pane_Header_Refusal,
	bool,
) {
	if window_linked(w) {return {}, .None, false}
	if !CONTENT_POLICY[pane.content.kind].linkable {return {}, .Not_Linkable, false}
	trial, copy_error := layout.clone(window_tree(w), context.temp_allocator)
	if copy_error != nil {return {}, .None, false}
	if !layout.set_linked(&trial, pane_tab_take_out(app, w, &trial, pane.node, .Longer), true) {
		return {}, .Keeps_One, false
	}
	return trial, .None, true
}

@(private = "file")
pane_trial_link :: proc(app: ^App, w: ^Window, pane: layout.Pane_Rect) -> Pane_Header_Refusal {
	_, refusal, _ := pane_trial_link_layout(app, w, pane)
	return refusal
}

// The pane leaves for a window of its own, sized as it is now; this window shows the panes it keeps.
@(private = "file")
pane_preview_linked :: proc(app: ^App, w: ^Window, pane: layout.Pane_Rect) -> Tooltip_Card {
	if window_linked(w) {return {description = "Put this pane back in its tab's window."}}
	description := "Move this pane to a window of its own. It stays part of this tab."
	trial, _, linked := pane_trial_link_layout(app, w, pane)
	if !linked {return {description = description}}
	preview := pane_preview_of(app, w, &trial, .None, .None, layout.INVALID_NODE)
	preview.away = {pane.rect.width, pane.rect.height}
	return {description = description, preview = preview}
}
