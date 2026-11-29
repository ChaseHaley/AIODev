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
// place's tab strip and its shown tab's panes (a pane outside a place with tabs is a place of one), or the
// focused pane alone.
Pane_Zoom :: enum u8 {
	None,
	Place,
	Pane,
}

// What a tab shows of its panes. Zoom, fill and fullscreen are one choice: the one the owner last made is
// the one in force, and turning it off clears the tab's zoom as well as its fill. Zoom first shows the
// focused pane's place; on a pane in a place with tabs, the next Zoom shows the pane alone (Zoom_Pane).
Pane_View :: enum u8 {
	Split,
	Zoom,
	Zoom_Pane,
	Fill,
	Fill_Over_Zoom,
	Fill_Over_Zoom_Pane,
	Screen,
	Screen_Over_Zoom,
	Screen_Over_Zoom_Pane,
}

// Callers send Toggle_Zoom; pane_view_next sends the table the zoom event the pane's place calls for
// (pane_view_zoom_event), so the table alone says which step Zoom skips.
Pane_View_Event :: enum u8 {
	// Zoom on a pane in a place with tabs that shares its container with other panes: both steps show
	// something of their own.
	Toggle_Zoom,
	// Zoom on a pane with no tabs beside it: its place is the pane, so there is no pane step.
	Toggle_Zoom_Alone,
	// Zoom on a pane in a place with tabs that fills its container: the place step would show the split
	// view, so there is no place step.
	Toggle_Zoom_Whole,
	Toggle_Fill,
	Toggle_Screen,
	// The tab gained a pane, or lost its focused one: its panes must be seen, so every view ends.
	Panes_Changed,
	// The tab gained or lost a pane inside the place with tabs holding its focused pane, which a view of
	// that place still shows whole, as a split or a close there does (pane_view_join_event,
	// pane_view_remove_event); every other view ends.
	Place_Panes_Changed,
}

// The only definition of how views change. The enumerated arrays make it a compile error to leave a
// state or an event without an answer. Switching tab, workspace or focused pane is not an event: each
// tab keeps its view, and a zoomed view shows the place, or the pane, now focused.
@(rodata)
PANE_VIEW_TRANSITIONS := [Pane_View][Pane_View_Event]Pane_View {
	.Split = {
		.Toggle_Zoom = .Zoom,
		.Toggle_Zoom_Alone = .Zoom,
		.Toggle_Zoom_Whole = .Zoom_Pane,
		.Toggle_Fill = .Fill,
		.Toggle_Screen = .Screen,
		.Panes_Changed = .Split,
		.Place_Panes_Changed = .Split,
	},
	.Zoom = {
		.Toggle_Zoom = .Zoom_Pane,
		.Toggle_Zoom_Alone = .Split,
		.Toggle_Zoom_Whole = .Zoom_Pane,
		.Toggle_Fill = .Fill_Over_Zoom,
		.Toggle_Screen = .Screen_Over_Zoom,
		.Panes_Changed = .Split,
		.Place_Panes_Changed = .Zoom,
	},
	.Zoom_Pane = {
		.Toggle_Zoom = .Split,
		.Toggle_Zoom_Alone = .Split,
		.Toggle_Zoom_Whole = .Split,
		.Toggle_Fill = .Fill_Over_Zoom_Pane,
		.Toggle_Screen = .Screen_Over_Zoom_Pane,
		.Panes_Changed = .Split,
		.Place_Panes_Changed = .Split,
	},
	.Fill = {
		.Toggle_Zoom = .Zoom,
		.Toggle_Zoom_Alone = .Zoom,
		.Toggle_Zoom_Whole = .Zoom_Pane,
		.Toggle_Fill = .Split,
		.Toggle_Screen = .Screen,
		.Panes_Changed = .Split,
		.Place_Panes_Changed = .Split,
	},
	.Fill_Over_Zoom = {
		.Toggle_Zoom = .Zoom,
		.Toggle_Zoom_Alone = .Zoom,
		.Toggle_Zoom_Whole = .Zoom_Pane,
		.Toggle_Fill = .Split,
		.Toggle_Screen = .Screen_Over_Zoom,
		.Panes_Changed = .Split,
		.Place_Panes_Changed = .Split,
	},
	.Fill_Over_Zoom_Pane = {
		.Toggle_Zoom = .Zoom_Pane,
		.Toggle_Zoom_Alone = .Zoom_Pane,
		.Toggle_Zoom_Whole = .Zoom_Pane,
		.Toggle_Fill = .Split,
		.Toggle_Screen = .Screen_Over_Zoom_Pane,
		.Panes_Changed = .Split,
		.Place_Panes_Changed = .Split,
	},
	.Screen = {
		.Toggle_Zoom = .Zoom,
		.Toggle_Zoom_Alone = .Zoom,
		.Toggle_Zoom_Whole = .Zoom_Pane,
		.Toggle_Fill = .Fill,
		.Toggle_Screen = .Split,
		.Panes_Changed = .Split,
		.Place_Panes_Changed = .Split,
	},
	.Screen_Over_Zoom = {
		.Toggle_Zoom = .Zoom,
		.Toggle_Zoom_Alone = .Zoom,
		.Toggle_Zoom_Whole = .Zoom_Pane,
		.Toggle_Fill = .Fill_Over_Zoom,
		.Toggle_Screen = .Split,
		.Panes_Changed = .Split,
		.Place_Panes_Changed = .Split,
	},
	.Screen_Over_Zoom_Pane = {
		.Toggle_Zoom = .Zoom_Pane,
		.Toggle_Zoom_Alone = .Zoom_Pane,
		.Toggle_Zoom_Whole = .Zoom_Pane,
		.Toggle_Fill = .Fill_Over_Zoom_Pane,
		.Toggle_Screen = .Split,
		.Panes_Changed = .Split,
		.Place_Panes_Changed = .Split,
	},
}

@(rodata)
PANE_VIEWS := [Pane_Fill][Pane_Zoom]Pane_View {
	.None = {.None = .Split, .Place = .Zoom, .Pane = .Zoom_Pane},
	.Content = {.None = .Fill, .Place = .Fill_Over_Zoom, .Pane = .Fill_Over_Zoom_Pane},
	.Screen = {.None = .Screen, .Place = .Screen_Over_Zoom, .Pane = .Screen_Over_Zoom_Pane},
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
	case .Zoom:
		return .None, .Place
	case .Zoom_Pane:
		return .None, .Pane
	case .Fill:
		return .Content, .None
	case .Fill_Over_Zoom:
		return .Content, .Place
	case .Fill_Over_Zoom_Pane:
		return .Content, .Pane
	case .Screen:
		return .Screen, .None
	case .Screen_Over_Zoom:
		return .Screen, .Place
	case .Screen_Over_Zoom_Pane:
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

// Records `event`, a change to the tab's panes (Panes_Changed or Place_Panes_Changed), which takes the
// tiling's zoom where the table says now; a fill showing a floating pane ends. The window showing the tab
// learns of it at its next layout, whichever change or mutation path caused it, and takes the fill where
// the table says.
@(private)
panes_changed :: proc(l: ^Layout, event := Pane_View_Event.Panes_Changed) {
	view := pane_view_of(l.fill_float == 0 ? l.fill : .None, l.zoom)
	_, l.zoom = pane_view_parts(PANE_VIEW_TRANSITIONS[view][event])
	l.fill_float = 0
	l.panes_changed, l.panes_event = true, event
}

// The change a pane joining beside `anchor` makes: Place_Panes_Changed when it joins the place with tabs
// holding the pane its container's view centres on (the focused tiled pane, or the pane a float shows),
// which a view of that place still shows; Panes_Changed otherwise.
@(private, require_results)
pane_view_join_event :: proc(l: ^Layout, anchor: Node_Id) -> Pane_View_Event {
	if stack_count(l, anchor) < 2 {return .Panes_Changed}
	place := stack_root(l, anchor)
	if root := float_root(l, anchor); root != INVALID_NODE {
		return stack_root(l, float_shown(l, root)) == place ? .Place_Panes_Changed : .Panes_Changed
	}
	return zoomed_root(l, .Place) == place ? .Place_Panes_Changed : .Panes_Changed
}

// The change removing pane `node` makes to the view of its container, which centres on pane `centre` (the
// focused pane, or the pane a float's view shows), and whether it makes one; called before the removal.
// Removing `centre` does: Place_Panes_Changed while its tab keeps other panes, so its place keeps its tabs,
// and Panes_Changed for a pane outside a place with tabs. Removing a whole tab shows the next one, which
// leaves the place's views as they are, unless the place is left with one tab of several panes: a view of
// the place would then show only the focused one, so every view ends.
@(private, require_results)
pane_view_remove_event :: proc(
	l: ^Layout,
	node, centre: Node_Id,
) -> (
	event: Pane_View_Event,
	changes: bool,
) {
	count := stack_count(l, node)
	if count < 2 {return .Panes_Changed, node == centre}
	if stack_tab(l, node) != node {return .Place_Panes_Changed, node == centre}
	if count > 2 || stack_root(l, node) != stack_root(l, centre) {return .Panes_Changed, false}
	_, alone := l.nodes[stack_successor(l, node)].(Pane)
	return .Panes_Changed, !alone
}

// The node the tiling shows when a view shows `shows` of it: its root, the place holding the focused tiled
// pane, or that pane; INVALID_NODE for an empty tree.
@(require_results)
zoomed_root :: proc(l: ^Layout, shows: Pane_Zoom) -> Node_Id {
	if l.root == INVALID_NODE {return INVALID_NODE}
	switch shows {
	case .None:
		return l.root
	case .Place:
		return stack_root(l, focus_tiled(l))
	case .Pane:
		return focus_tiled(l)
	}
	return l.root
}

// Places only the focused tiled pane in `area`.
compute_focused :: proc(l: ^Layout, area: Rect, out: ^[dynamic]Pane_Rect) {
	clear(out)
	if shown := zoomed_root(l, .Pane); shown != INVALID_NODE {place(l, shown, area, 0, {}, out, nil)}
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
	if shown := zoomed_root(l, .Place); shown != INVALID_NODE {place(l, shown, area, gap, frame, out, stacks)}
}

// The zoom event Zoom on `node` sends the table: a place of one has no pane step, and a place with tabs that
// is all its container, the tiling or the pane's float, shows has no place step.
@(require_results)
pane_view_zoom_event :: proc(l: ^Layout, node: Node_Id) -> Pane_View_Event {
	if stack_count(l, node) < 2 {return .Toggle_Zoom_Alone}
	place := stack_root(l, node)
	whole: bool
	if root := float_root(l, node); root != INVALID_NODE {
		whole = place == root
	} else {
		whole = l.root == INVALID_NODE || shown_count(l, l.root) <= shown_count(l, place)
	}
	return whole ? .Toggle_Zoom_Whole : .Toggle_Zoom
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
	if input == .Toggle_Zoom {input = pane_view_zoom_event(l, node)}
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
