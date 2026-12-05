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

// How much of its container a zoom shows: everything, the place holding the focused pane (anchored to
// `zoom_place` while focus stays inside it, else the closest place), or the focused pane alone.
Pane_Zoom :: enum u8 {
	None,
	Place,
	Pane,
}

// What a tab shows of its panes. Zoom, fill and fullscreen are one choice: the one the owner last made is
// the one in force, and turning it off clears the tab's zoom as well as its fill. Zoom shows the focused
// pane's place or the pane alone; which one a press shows is the window's choice (pane.zoom_style, WORK-710).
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

Pane_View_Event :: enum u8 {
	// Zoom shows the focused pane's place (the pane itself outside every place), and again returns to the
	// split view.
	Toggle_Zoom_Place,
	// Zoom shows the focused pane alone, and again returns to the split view.
	Toggle_Zoom_Pane,
	// Shows the focused pane alone from any view: a quick second press of Zoom.
	Show_Pane,
	Toggle_Fill,
	Toggle_Screen,
	// The tab gained a pane, or lost its focused one: its panes must be seen, so every view ends.
	Panes_Changed,
	// The tab gained or lost a pane strictly inside the zoomed place, which a view of that place still shows
	// whole, as a split or a close there does (pane_view_join_event, pane_view_remove_event); every other
	// view ends.
	Place_Panes_Changed,
}

// The only definition of how views change. The enumerated arrays make it a compile error to leave a
// state or an event without an answer. Switching tab, workspace or focused pane is not an event: each
// tab keeps its view, and a zoomed view stays anchored to its zoomed place while focus stays inside it.
@(rodata)
PANE_VIEW_TRANSITIONS := [Pane_View][Pane_View_Event]Pane_View {
	.Split = {
		.Toggle_Zoom_Place = .Zoom,
		.Toggle_Zoom_Pane = .Zoom_Pane,
		.Show_Pane = .Zoom_Pane,
		.Toggle_Fill = .Fill,
		.Toggle_Screen = .Screen,
		.Panes_Changed = .Split,
		.Place_Panes_Changed = .Split,
	},
	.Zoom = {
		.Toggle_Zoom_Place = .Split,
		.Toggle_Zoom_Pane = .Zoom_Pane,
		.Show_Pane = .Zoom_Pane,
		.Toggle_Fill = .Fill_Over_Zoom,
		.Toggle_Screen = .Screen_Over_Zoom,
		.Panes_Changed = .Split,
		.Place_Panes_Changed = .Zoom,
	},
	.Zoom_Pane = {
		.Toggle_Zoom_Place = .Split,
		.Toggle_Zoom_Pane = .Split,
		.Show_Pane = .Zoom_Pane,
		.Toggle_Fill = .Fill_Over_Zoom_Pane,
		.Toggle_Screen = .Screen_Over_Zoom_Pane,
		.Panes_Changed = .Split,
		.Place_Panes_Changed = .Split,
	},
	.Fill = {
		.Toggle_Zoom_Place = .Zoom,
		.Toggle_Zoom_Pane = .Zoom_Pane,
		.Show_Pane = .Zoom_Pane,
		.Toggle_Fill = .Split,
		.Toggle_Screen = .Screen,
		.Panes_Changed = .Split,
		.Place_Panes_Changed = .Split,
	},
	.Fill_Over_Zoom = {
		.Toggle_Zoom_Place = .Zoom,
		.Toggle_Zoom_Pane = .Zoom_Pane,
		.Show_Pane = .Zoom_Pane,
		.Toggle_Fill = .Split,
		.Toggle_Screen = .Screen_Over_Zoom,
		.Panes_Changed = .Split,
		.Place_Panes_Changed = .Split,
	},
	.Fill_Over_Zoom_Pane = {
		.Toggle_Zoom_Place = .Zoom_Pane,
		.Toggle_Zoom_Pane = .Zoom_Pane,
		.Show_Pane = .Zoom_Pane,
		.Toggle_Fill = .Split,
		.Toggle_Screen = .Screen_Over_Zoom_Pane,
		.Panes_Changed = .Split,
		.Place_Panes_Changed = .Split,
	},
	.Screen = {
		.Toggle_Zoom_Place = .Zoom,
		.Toggle_Zoom_Pane = .Zoom_Pane,
		.Show_Pane = .Zoom_Pane,
		.Toggle_Fill = .Fill,
		.Toggle_Screen = .Split,
		.Panes_Changed = .Split,
		.Place_Panes_Changed = .Split,
	},
	.Screen_Over_Zoom = {
		.Toggle_Zoom_Place = .Zoom,
		.Toggle_Zoom_Pane = .Zoom_Pane,
		.Show_Pane = .Zoom_Pane,
		.Toggle_Fill = .Fill_Over_Zoom,
		.Toggle_Screen = .Split,
		.Panes_Changed = .Split,
		.Place_Panes_Changed = .Split,
	},
	.Screen_Over_Zoom_Pane = {
		.Toggle_Zoom_Place = .Zoom_Pane,
		.Toggle_Zoom_Pane = .Zoom_Pane,
		.Show_Pane = .Zoom_Pane,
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

// The view the tab shows at its next layout: its own, taken where the table says by the change to its panes
// that panes_changed recorded, which the window applies then. A trial reads it to show a change as the
// window will.
@(require_results)
pane_view_pending :: proc(l: ^Layout) -> Pane_View {
	view := pane_view_of(l.fill, l.zoom)
	return l.panes_changed ? PANE_VIEW_TRANSITIONS[view][l.panes_event] : view
}

// Takes the view of the tiling, or of the floating group `floating` when given, through `event` where the
// table says from the view its `fill` gives it; the zoom stays anchored only while it still shows a place.
@(private)
view_event :: proc(
	l: ^Layout,
	fill: Pane_Fill,
	event: Pane_View_Event,
	floating: ^Float = nil,
) {
	zoom, place := &l.zoom, &l.zoom_place
	if floating != nil {zoom, place = &floating.zoom, &floating.zoom_place}
	_, zoom^ = pane_view_parts(PANE_VIEW_TRANSITIONS[pane_view_of(fill, zoom^)][event])
	if zoom^ != .Place {place^ = 0}
}

// Points the zoom anchor for Place `place` at `anchor`, the Place that takes its place (0 to forget it), in
// the tiling and in the float group holding the place. True when the tiling's zoom moved, which a rewrite
// may follow with more than the anchor's move.
@(private)
place_anchor_repoint :: proc(l: ^Layout, place: Node_Id, anchor: u64) -> bool {
	if int(place) >= len(l.nodes) {return false}
	p, ok := l.nodes[place].(Place)
	if !ok {return false}
	tiled := false
	if l.zoom_place == p.id {l.zoom_place, tiled = anchor, true}
	if root := float_root(l, place); root != INVALID_NODE {
		if f, f_ok := node_float(l, root); f_ok && f.zoom_place == p.id {f.zoom_place = anchor}
	}
	return tiled
}

// Records `event`, a change to the tab's panes (Panes_Changed or Place_Panes_Changed), which takes the
// tiling's zoom where the table says now; a fill showing a floating pane ends.
@(private)
panes_changed :: proc(l: ^Layout, event := Pane_View_Event.Panes_Changed) {
	view_event(l, l.fill_float == 0 ? l.fill : .None, event)
	l.fill_float = 0
	l.panes_changed, l.panes_event = true, event
}

// The change a pane joining beside `anchor` makes: Place_Panes_Changed when it joins strictly inside the
// zoomed Place of its container, which a view of that place still shows; Panes_Changed otherwise.
@(private, require_results)
pane_view_join_event :: proc(l: ^Layout, anchor: Node_Id) -> Pane_View_Event {
	if root := float_root(l, anchor); root != INVALID_NODE {
		place := float_zoomed_root(l, root)
		return is_place(l, place) && node_holds(l, place, anchor) ? .Place_Panes_Changed : .Panes_Changed
	}
	place := zoomed_root(l, .Place)
	return is_place(l, place) && node_holds(l, place, anchor) ? .Place_Panes_Changed : .Panes_Changed
}

// The change removing pane `node` makes to the view of its container, which centres on pane `centre` (the
// focused pane, or the pane a float's view shows), and whether it makes one; called before the removal.
// Removing a pane inside a zoomed Place keeps the Place zoomed while the Place survives (including a 1-tab
// Place keeping a multi-pane tab, or dissolving a 2-tab Place down to one lone pane).
@(private, require_results)
pane_view_remove_event :: proc(
	l: ^Layout,
	node, centre: Node_Id,
) -> (
	event: Pane_View_Event,
	changes: bool,
) {
	root := float_root(l, node)
	place := root != INVALID_NODE ? float_zoomed_root(l, root) : zoomed_root(l, .Place)
	if !is_place(l, place) {return .Panes_Changed, node == centre}
	if !node_holds(l, place, node) {return .Panes_Changed, false}
	// If removing `node` empties the entire zoomed Place, the view ends.
	if pane_outside(l, place, node) == INVALID_NODE {return .Panes_Changed, true}
	// Removing a solo tab of a place shows its next tab (keeping any 1-tab multi-pane place, or dissolving
	// to a lone pane which Zoom shows), so the view stays without a Panes_Changed event.
	if stack_tab(l, node) == node && parent_place(l, node) == place {
		return .Panes_Changed, false
	}
	return .Place_Panes_Changed, node == centre
}

// The node the tiling shows when a view shows `shows` of it: its root, the anchored or closest place holding
// the focused tiled pane, or that pane; INVALID_NODE for an empty tree.
@(require_results)
zoomed_root :: proc(l: ^Layout, shows: Pane_Zoom) -> Node_Id {
	if l.root == INVALID_NODE {return INVALID_NODE}
	switch shows {
	case .None:
		return l.root
	case .Place:
		focused := focus_tiled(l)
		if l.zoom_place != 0 {
			if anchor := find_place(l, l.zoom_place);
			   anchor != INVALID_NODE && !node_hidden_any(l, anchor) && node_holds(l, anchor, focused) {
				return anchor
			}
		}
		return stack_root(l, focused)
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

// Places only the zoomed place holding the focused tiled pane in `area`, as compute places it in its share.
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

// The place Zoom can show apart from `node` alone: `node`'s closest place, unless `node` lies outside every
// place or that place is all its container shows, so zooming it would show the split view; INVALID_NODE
// then. A place stands for itself.
@(require_results)
zoom_place :: proc(l: ^Layout, node: Node_Id) -> Node_Id {
	if !has_place(l, node) {return INVALID_NODE}
	closest := stack_root(l, node)
	if root := float_root(l, node); root != INVALID_NODE {return closest == root ? INVALID_NODE : closest}
	whole :=
		l.root == INVALID_NODE ||
		closest == l.root ||
		(shown_count(l, l.root) <= shown_count(l, closest) && parent_place(l, closest) == INVALID_NODE)
	return whole ? INVALID_NODE : closest
}

// Whether the container holding place `place_node` shows that place zoomed, with no fill over it.
@(require_results)
pane_view_place_zoomed :: proc(l: ^Layout, place_node: Node_Id) -> bool {
	if !is_place(l, place_node) || pane_view_at(l, place_node) != .Zoom {return false}
	root := float_root(l, place_node)
	shown := root != INVALID_NODE ? float_zoomed_root(l, root) : zoomed_root(l, .Place)
	return shown == place_node
}

// The floating pane the tab's fill shows alone: the focused pane, while the fill belongs to its group.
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

// Where `event` takes the view of the container holding `node`, and the fill the tab then has.
@(require_results)
pane_view_next :: proc(
	l: ^Layout,
	node: Node_Id,
	event: Pane_View_Event,
) -> (
	to: Pane_View,
	fill: Pane_Fill,
) {
	from := pane_view_at(l, node)
	to = PANE_VIEW_TRANSITIONS[from][event]
	from_fill, _ := pane_view_parts(from)
	fill, _ = pane_view_parts(to)
	if fill == from_fill {fill = l.fill}
	return
}

// The container holding `node`: its zoom, the Place that anchors it, and its group, 0 for the tiling.
@(private)
container_zoom :: proc(l: ^Layout, node: Node_Id) -> (zoom: ^Pane_Zoom, place: ^u64, group: u64) {
	if root := float_root(l, node); root != INVALID_NODE {
		floating, _ := node_float(l, root)
		return &floating.zoom, &floating.zoom_place, floating.id
	}
	return &l.zoom, &l.zoom_place, 0
}

// The Place a container's zoom anchors to when it shows the place holding `node`: that place's id, or 0 when
// the pane lies outside every place.
@(private)
zoom_anchor_of :: proc(l: ^Layout, node: Node_Id) -> u64 {
	return has_place(l, node) ? place_id(l, stack_root(l, node)) : 0
}

// Keeps a container's anchored Place zoom on the place holding `node`, re-anchoring it to `node`'s closest
// place once focus leaves the anchored one (D-116).
@(private)
zoom_anchor_follow :: proc(l: ^Layout, zoom: ^Pane_Zoom, place: ^u64, node: Node_Id) {
	if zoom^ != .Place || place^ == 0 {return}
	anchor := find_place(l, place^)
	if anchor != INVALID_NODE && node_holds(l, anchor, node) {return}
	place^ = zoom_anchor_of(l, node)
}

// Gives the container holding `node` the view `to`, as pane_view_next found it, anchoring `zoom_place` to
// `node`'s closest Place when entering `.Place`.
pane_view_set :: proc(l: ^Layout, node: Node_Id, to: Pane_View) {
	from_fill, _ := pane_view_parts(pane_view_at(l, node))
	fill, zoom := pane_view_parts(to)
	anchor := zoom == .Place ? zoom_anchor_of(l, node) : 0
	zoom_ref, place, group := container_zoom(l, node)
	zoom_ref^, place^ = zoom, anchor
	if fill != from_fill {l.fill, l.fill_float = fill, fill == .None ? 0 : group}
}

// Anchors the container's Zoom directly to the specific Place at `place_node` (e.g. from its strip menu),
// focusing a pane inside it when focus was elsewhere. False when `place_node` is not a Place or already
// fills its container.
@(require_results)
pane_view_zoom_place :: proc(l: ^Layout, place_node: Node_Id) -> bool {
	if !is_place(l, place_node) {return false}
	pid := place_id(l, place_node)
	root := float_root(l, place_node)
	if (root == INVALID_NODE && place_node == l.root) || (root != INVALID_NODE && place_node == root) {
		return false
	}
	if !node_holds(l, place_node, l.focus) {
		if target := tab_pane(l, place_node); target != INVALID_NODE {_ = focus_set(l, target)}
	}
	zoom_ref, place_ref, group := container_zoom(l, place_node)
	zoom_ref^, place_ref^ = .Place, pid
	if l.fill_float == group {l.fill, l.fill_float = .None, 0}
	return true
}
