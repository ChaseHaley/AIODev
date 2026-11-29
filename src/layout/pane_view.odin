package layout

// How much of a window a tab's focused pane takes. The tab owns this beside Layout.zoom, so each tab
// keeps its own view; the window applies the view of the tab it shows.
Pane_Fill :: enum u8 {
	None,
	// The focused pane fills everything under the title bar.
	Content,
	// The focused pane fills the monitor, with the title bar hidden too.
	Screen,
}

// How much of its container a zoom shows: everything, the place holding the focused pane, with that
// place's tab strip and its shown tab's panes, or the focused pane alone.
Pane_Zoom :: enum u8 {
	None,
	Place,
	Pane,
}

// What a tab shows of its panes. Zoom, fill and fullscreen are one choice: the one the owner last made is
// the one in force, and turning it off clears the tab's zoom as well as its fill. Zoom goes in two steps
// on a pane in a place with tabs, first the place and then the pane (Zoom_Place, then Zoom); see
// Pane_View_Event.
Pane_View :: enum u8 {
	Split,
	Zoom_Place,
	Zoom,
	Fill,
	Fill_Over_Zoom_Place,
	Fill_Over_Zoom,
	Screen,
	Screen_Over_Zoom_Place,
	Screen_Over_Zoom,
}

Pane_View_Event :: enum u8 {
	// Zoom, on a pane whose place zooms to something of its own (place_zoomable).
	Toggle_Zoom,
	// Zoom, on any other pane, whose place would show what the split view or the pane's zoom shows.
	// pane_view_next turns Toggle_Zoom into this there, so the place step is skipped.
	Toggle_Zoom_Pane,
	Toggle_Fill,
	Toggle_Screen,
	// The tab gained a pane, or lost its focused one: its panes must be seen, so every view ends.
	Panes_Changed,
}

// The only definition of how views change. The enumerated arrays make it a compile error to leave a
// state or an event without an answer. Switching tab, workspace or focused pane is not an event: each
// tab keeps its view, a single-pane view shows whatever pane is now focused, and Zoom_Place the place
// holding it.
@(rodata)
PANE_VIEW_TRANSITIONS := [Pane_View][Pane_View_Event]Pane_View {
	.Split = {
		.Toggle_Zoom = .Zoom_Place,
		.Toggle_Zoom_Pane = .Zoom,
		.Toggle_Fill = .Fill,
		.Toggle_Screen = .Screen,
		.Panes_Changed = .Split,
	},
	.Zoom_Place = {
		.Toggle_Zoom = .Zoom,
		// Focus moved to a place with nothing of its own to zoom: its pane already shows alone.
		.Toggle_Zoom_Pane = .Split,
		.Toggle_Fill = .Fill_Over_Zoom_Place,
		.Toggle_Screen = .Screen_Over_Zoom_Place,
		.Panes_Changed = .Split,
	},
	.Zoom = {
		.Toggle_Zoom = .Split,
		.Toggle_Zoom_Pane = .Split,
		.Toggle_Fill = .Fill_Over_Zoom,
		.Toggle_Screen = .Screen_Over_Zoom,
		.Panes_Changed = .Split,
	},
	.Fill = {
		.Toggle_Zoom = .Zoom_Place,
		.Toggle_Zoom_Pane = .Zoom,
		.Toggle_Fill = .Split,
		.Toggle_Screen = .Screen,
		.Panes_Changed = .Split,
	},
	.Fill_Over_Zoom_Place = {
		.Toggle_Zoom = .Zoom_Place,
		.Toggle_Zoom_Pane = .Zoom,
		.Toggle_Fill = .Split,
		.Toggle_Screen = .Screen_Over_Zoom_Place,
		.Panes_Changed = .Split,
	},
	.Fill_Over_Zoom = {
		.Toggle_Zoom = .Zoom,
		.Toggle_Zoom_Pane = .Zoom,
		.Toggle_Fill = .Split,
		.Toggle_Screen = .Screen_Over_Zoom,
		.Panes_Changed = .Split,
	},
	.Screen = {
		.Toggle_Zoom = .Zoom_Place,
		.Toggle_Zoom_Pane = .Zoom,
		.Toggle_Fill = .Fill,
		.Toggle_Screen = .Split,
		.Panes_Changed = .Split,
	},
	.Screen_Over_Zoom_Place = {
		.Toggle_Zoom = .Zoom_Place,
		.Toggle_Zoom_Pane = .Zoom,
		.Toggle_Fill = .Fill_Over_Zoom_Place,
		.Toggle_Screen = .Split,
		.Panes_Changed = .Split,
	},
	.Screen_Over_Zoom = {
		.Toggle_Zoom = .Zoom,
		.Toggle_Zoom_Pane = .Zoom,
		.Toggle_Fill = .Fill_Over_Zoom,
		.Toggle_Screen = .Split,
		.Panes_Changed = .Split,
	},
}

@(rodata)
PANE_VIEWS := [Pane_Fill][Pane_Zoom]Pane_View {
	.None = {.None = .Split, .Place = .Zoom_Place, .Pane = .Zoom},
	.Content = {.None = .Fill, .Place = .Fill_Over_Zoom_Place, .Pane = .Fill_Over_Zoom},
	.Screen = {.None = .Screen, .Place = .Screen_Over_Zoom_Place, .Pane = .Screen_Over_Zoom},
}

@(require_results)
pane_view_of :: proc(fill: Pane_Fill, zoom: Pane_Zoom) -> Pane_View {
	return PANE_VIEWS[fill][zoom]
}

@(require_results)
pane_view_parts :: proc(view: Pane_View) -> (fill: Pane_Fill, zoom: Pane_Zoom) {
	switch view {
	case .Split:
		return .None, .None
	case .Zoom_Place:
		return .None, .Place
	case .Zoom:
		return .None, .Pane
	case .Fill:
		return .Content, .None
	case .Fill_Over_Zoom_Place:
		return .Content, .Place
	case .Fill_Over_Zoom:
		return .Content, .Pane
	case .Screen:
		return .Screen, .None
	case .Screen_Over_Zoom_Place:
		return .Screen, .Place
	case .Screen_Over_Zoom:
		return .Screen, .Pane
	}
	return .None, .None
}

// How much of its container `view` shows: a fill shows the focused pane alone whatever zoom lies under it.
@(require_results)
pane_view_shows :: proc(view: Pane_View) -> Pane_Zoom {
	fill, zoom := pane_view_parts(view)
	return fill == .None ? zoom : .Pane
}

// Records a change no single-pane view can show. The tab's zoom, and a fill showing a floating pane, end
// now; the window showing the tab learns of it at its next layout, whichever change or mutation path
// caused it, and ends the fill.
@(private)
panes_changed :: proc(l: ^Layout) {
	l.zoom = .None
	l.fill_float = 0
	l.panes_changed = true
}

// Places only the focused tiled pane in `area`.
compute_focused :: proc(l: ^Layout, area: Rect, out: ^[dynamic]Pane_Rect) {
	clear(out)
	if l.root != INVALID_NODE {place(l, focus_tiled(l), area, 0, {}, out, nil)}
}

// The place the tiling's Zoom_Place shows: the one holding the focused tiled pane, or INVALID_NODE.
@(require_results)
zoomed_place :: proc(l: ^Layout) -> Node_Id {
	return l.root == INVALID_NODE ? INVALID_NODE : stack_root(l, focus_tiled(l))
}

// Places only the place holding the focused tiled pane in `area`, as compute places it in its share: its
// tab strip framed by `frame`, written to `stacks` when given, and its shown tab's panes.
compute_place :: proc(
	l: ^Layout,
	area: Rect,
	gap: f32,
	out: ^[dynamic]Pane_Rect,
	frame: Stack_Frame = {},
	stacks: ^[dynamic]Stack_Rect = nil,
) {
	clear(out)
	if shown := zoomed_place(l); shown != INVALID_NODE {place(l, shown, area, gap, frame, out, stacks)}
}

// Whether zooming the place holding `node` shows something of its own: the place has two tabs or more,
// and its container, the tiling or the pane's float, shows panes outside it. Otherwise Zoom skips the
// place step.
@(require_results)
place_zoomable :: proc(l: ^Layout, node: Node_Id) -> bool {
	if stack_count(l, node) < 2 {return false}
	place := stack_root(l, node)
	if root := float_root(l, node); root != INVALID_NODE {return place != root}
	return l.root != INVALID_NODE && shown_count(l, l.root) > shown_count(l, place)
}

// A view acts on the container of the pane it is chosen on: the tiling, or that pane's floating group.
// Zoom fills the container; Fill window and Fullscreen show the pane alone, over every other pane and
// float. Each container has its own zoom, and the tab one fill, which belongs to the container it was
// chosen in.

// The floating pane the tab's fill shows alone: the focused pane, while the fill belongs to its group.
// INVALID_NODE when the fill, if any, shows the tiled pane with the floats above it.
fill_floating :: proc(l: ^Layout) -> Node_Id {
	if l.fill == .None || l.fill_float == 0 {return INVALID_NODE}
	floating, ok := float_of(l, l.focus)
	if !ok || floating.minimized || floating.id != l.fill_float {return INVALID_NODE}
	return l.focus
}

// The view of the container holding `node`: its zoom, and the tab's fill when it belongs there.
@(require_results)
pane_view_at :: proc(l: ^Layout, node: Node_Id) -> Pane_View {
	filled := fill_floating(l)
	root := float_root(l, node)
	if root == INVALID_NODE {return pane_view_of(filled == INVALID_NODE ? l.fill : .None, l.zoom)}
	floating, _ := node_float(l, root)
	return pane_view_of(float_root(l, filled) == root ? l.fill : .None, floating.zoom)
}

// Where `event` takes the view of the container holding `node`, and the fill the tab then has: a change
// that leaves the container's fill alone leaves the tab's, which may belong to another container.
@(require_results)
pane_view_next :: proc(
	l: ^Layout,
	node: Node_Id,
	event: Pane_View_Event,
) -> (
	to: Pane_View,
	fill: Pane_Fill,
) {
	input := event
	if input == .Toggle_Zoom && !place_zoomable(l, node) {input = .Toggle_Zoom_Pane}
	from := pane_view_at(l, node)
	to = PANE_VIEW_TRANSITIONS[from][input]
	from_fill, _ := pane_view_parts(from)
	fill, _ = pane_view_parts(to)
	if fill == from_fill {fill = l.fill}
	return
}

// Gives the container holding `node` the view `to`, as pane_view_next found it.
pane_view_set :: proc(l: ^Layout, node: Node_Id, to: Pane_View) {
	from_fill, _ := pane_view_parts(pane_view_at(l, node))
	fill, zoom := pane_view_parts(to)
	group: u64
	if root := float_root(l, node); root == INVALID_NODE {
		l.zoom = zoom
	} else {
		floating, _ := node_float(l, root)
		floating.zoom, group = zoom, floating.id
	}
	if fill != from_fill {l.fill, l.fill_float = fill, fill == .None ? 0 : group}
}
