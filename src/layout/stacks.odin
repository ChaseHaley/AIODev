package layout

import "base:runtime"

// A place (Place node) holds one or more tabs sharing one area in the tree under a tab strip (D-112, D-116).
// A 1-tab place has its single tab directly in `Place.child` (a Pane, a Split, or a nested Place); a place
// with two or more tabs arranges them in a binary tree of `Split{stacked = true}` nodes under `Place.child`.
// Every tab except the shown one is hidden, marked on its root: its panes keep running, take no space and
// never hold focus. Places may nest arbitrarily inside tabs; closing the last sibling beside a nested place
// keeps it nested. Reducing a multi-tab place to one tab keeps it as a 1-tab place when that tab holds
// multiple panes (a Split or nested Place) and dissolves it when only a single Pane remains. Closing a pane
// (`close`) also ungroups a 1-tab place left with one lone pane. A place the user made from a lone pane
// (`Place.kept`) never dissolves by itself (WORK-712).

// Whether `id` is a Place node.
is_place :: proc(l: ^Layout, id: Node_Id) -> bool {
	if int(id) >= len(l.nodes) {return false}
	_, ok := l.nodes[id].(Place)
	return ok
}

// The permanent id of the Place at `id`, or 0 when `id` is not a Place.
place_id :: proc(l: ^Layout, id: Node_Id) -> u64 {
	if int(id) >= len(l.nodes) {return 0}
	if p, ok := l.nodes[id].(Place); ok {return p.id}
	return 0
}

// The Place node with `id`, or INVALID_NODE.
find_place :: proc(l: ^Layout, id: u64) -> Node_Id {
	if id == 0 {return INVALID_NODE}
	for node, i in l.nodes {
		if p, ok := node.(Place); ok && p.id == id {return Node_Id(i)}
	}
	return INVALID_NODE
}

// The strictly enclosing Place above `id`, or INVALID_NODE when `id` lies outside every Place.
parent_place :: proc(l: ^Layout, id: Node_Id) -> Node_Id {
	if int(id) >= len(l.nodes) {return INVALID_NODE}
	for parent := parent_of(l, id); parent != INVALID_NODE; parent = parent_of(l, parent) {
		if _, ok := l.nodes[parent].(Place); ok {return parent}
	}
	return INVALID_NODE
}

// The highest Place on the path from `id` to the root (including `id` if it is a Place), or INVALID_NODE.
outermost_place :: proc(l: ^Layout, id: Node_Id) -> Node_Id {
	if int(id) >= len(l.nodes) {return INVALID_NODE}
	found := INVALID_NODE
	for node := id; node != INVALID_NODE; node = parent_of(l, node) {
		if _, ok := l.nodes[node].(Place); ok {found = node}
	}
	return found
}

// Whether `id` is a Place or lies inside one (including 1-tab places).
has_place :: proc(l: ^Layout, id: Node_Id) -> bool {
	return is_place(l, stack_root(l, id))
}

// Whether `node` lies inside (or equals) `ancestor`.
place_holds :: proc(l: ^Layout, ancestor, node: Node_Id) -> bool {
	if int(ancestor) >= len(l.nodes) || int(node) >= len(l.nodes) {return false}
	return node_holds(l, ancestor, node)
}

// The tab holding `id` inside its nearest enclosing Place: the highest node under that Place's stacked
// splits (or `Place.child` for a 1-tab place), or `id` itself outside every Place. For a nested Place `id`,
// returns the tab of its enclosing Place holding `id`.
stack_tab :: proc(l: ^Layout, id: Node_Id) -> Node_Id {
	if int(id) >= len(l.nodes) {return INVALID_NODE}
	node := id
	for parent := parent_of(l, node); parent != INVALID_NODE; parent = parent_of(l, parent) {
		#partial switch p in l.nodes[parent] {
		case Place:
			return node
		case Split:
			if p.stacked {return node}
		}
		node = parent
	}
	return id
}

// The direct tab of Place `place_root` holding `id`, or INVALID_NODE.
stack_tab_in :: proc(l: ^Layout, place_root, id: Node_Id) -> Node_Id {
	if int(place_root) >= len(l.nodes) || int(id) >= len(l.nodes) {return INVALID_NODE}
	p, ok := l.nodes[place_root].(Place)
	if !ok || id == place_root {return INVALID_NODE}
	return stack_tab_under(l, p.child, id)
}

@(private)
stack_tab_under :: proc(l: ^Layout, branch, id: Node_Id) -> Node_Id {
	if s, ok := l.nodes[branch].(Split); ok && s.stacked {
		if found := stack_tab_under(l, s.first, id); found != INVALID_NODE {return found}
		return stack_tab_under(l, s.second, id)
	}
	return node_holds(l, branch, id) ? branch : INVALID_NODE
}

// The node standing for the nearest place holding `id`: `id` itself if it is a Place, else its nearest
// enclosing Place, else `id` itself outside every Place.
stack_root :: proc(l: ^Layout, id: Node_Id) -> Node_Id {
	if int(id) >= len(l.nodes) {return INVALID_NODE}
	if _, ok := l.nodes[id].(Place); ok {return id}
	if p := parent_place(l, id); p != INVALID_NODE {return p}
	return id
}

// How many tabs share the place standing for `id` (1 for a standalone node or a 1-tab Place).
stack_count :: proc(l: ^Layout, id: Node_Id) -> int {
	return stack_tabs(l, id, nil)
}

// Writes the tabs of the place standing for `id` to `out` in order, as many as `out` holds, and counts them.
stack_tabs :: proc(l: ^Layout, id: Node_Id, out: []Node_Id) -> int {
	count := 0
	root := stack_root(l, id)
	if root == INVALID_NODE {return 0}
	if p, ok := l.nodes[root].(Place); ok {
		stack_collect(l, p.child, out, &count)
		return count
	}
	if len(out) > 0 {out[0] = root}
	return 1
}

@(private)
stack_collect :: proc(l: ^Layout, id: Node_Id, out: []Node_Id, count: ^int) {
	if s, ok := l.nodes[id].(Split); ok && s.stacked {
		stack_collect(l, s.first, out, count)
		stack_collect(l, s.second, out, count)
		return
	}
	if count^ < len(out) {out[count^] = id}
	count^ += 1
}

// Where the tab holding `id` stands in its owning place's order, or -1 for a node outside the tree.
stack_index :: proc(l: ^Layout, id: Node_Id) -> int {
	if int(id) >= len(l.nodes) {return -1}
	if _, vacant := l.nodes[id].(Vacant); vacant {return -1}
	tab := stack_tab(l, id)
	place := parent_place(l, tab)
	if place == INVALID_NODE {return 0}
	return stack_index_in(l, place, tab)
}

// Where `tab` stands in the order of Place `place_root`, or -1.
stack_index_in :: proc(l: ^Layout, place_root, tab: Node_Id) -> int {
	p, ok := l.nodes[place_root].(Place)
	if !ok {return -1}
	before := 0
	return stack_before(l, p.child, tab, &before) ? before : -1
}

// Counts the tabs ahead of `tab` in the stack run at `id`; true once it is found.
@(private)
stack_before :: proc(l: ^Layout, id, tab: Node_Id, before: ^int) -> bool {
	if id == tab {return true}
	if s, ok := l.nodes[id].(Split); ok && s.stacked {
		return stack_before(l, s.first, tab, before) || stack_before(l, s.second, tab, before)
	}
	before^ += 1
	return false
}

// The tab at `index` in the order of the place standing for `id`, or INVALID_NODE.
stack_tab_at :: proc(l: ^Layout, id: Node_Id, index: int) -> Node_Id {
	if index < 0 {return INVALID_NODE}
	root := stack_root(l, id)
	if root == INVALID_NODE {return INVALID_NODE}
	if p, ok := l.nodes[root].(Place); ok {
		remaining := index
		return stack_nth(l, p.child, &remaining)
	}
	return index == 0 ? root : INVALID_NODE
}

@(private)
stack_nth :: proc(l: ^Layout, id: Node_Id, remaining: ^int) -> Node_Id {
	if s, ok := l.nodes[id].(Split); ok && s.stacked {
		if found := stack_nth(l, s.first, remaining); found != INVALID_NODE {return found}
		return stack_nth(l, s.second, remaining)
	}
	if remaining^ == 0 {return id}
	remaining^ -= 1
	return INVALID_NODE
}

// The tab the place standing for `id` shows, or INVALID_NODE when none does.
stack_shown_tab :: proc(l: ^Layout, id: Node_Id) -> Node_Id {
	root := stack_root(l, id)
	if root == INVALID_NODE {return INVALID_NODE}
	if p, ok := l.nodes[root].(Place); ok {return stack_first_shown(l, p.child)}
	return node_hidden(l, root) ? INVALID_NODE : root
}

// The least content, by kind and id, of the panes under `id`, shown or not. False when `id` holds no pane.
@(require_results)
place_name :: proc(l: ^Layout, id: Node_Id) -> (name: Content, found: bool) {
	if int(id) >= len(l.nodes) {return}
	switch node in l.nodes[id] {
	case Vacant:
	case Pane:
		return node.content, true
	case Place:
		return place_name(l, node.child)
	case Split:
		a, has_a := place_name(l, node.first)
		b, has_b := place_name(l, node.second)
		if !has_a {return b, has_b}
		if !has_b {return a, true}
		if b.kind < a.kind || (b.kind == a.kind && b.id < a.id) {return b, true}
		return a, true
	}
	return
}

// The first tab of the stack run at `id` that is not hidden.
@(private)
stack_first_shown :: proc(l: ^Layout, id: Node_Id) -> Node_Id {
	if s, ok := l.nodes[id].(Split); ok && s.stacked {
		if found := stack_first_shown(l, s.first); found != INVALID_NODE {return found}
		return stack_first_shown(l, s.second)
	}
	return node_hidden(l, id) ? INVALID_NODE : id
}

// Whether `id` or any ancestor up to the root is hidden behind an inactive tab.
@(private)
node_hidden_any :: proc(l: ^Layout, id: Node_Id) -> bool {
	if int(id) >= len(l.nodes) {return false}
	for node := id; node != INVALID_NODE; node = parent_of(l, node) {
		if node_hidden(l, node) {return true}
	}
	return false
}

// Whether `id` waits in a hidden tab of any enclosing place.
pane_hidden :: proc(l: ^Layout, id: Node_Id) -> bool {
	return node_hidden_any(l, id)
}

@(private)
node_hidden :: proc(l: ^Layout, id: Node_Id) -> bool {
	#partial switch node in l.nodes[id] {
	case Pane:
		return node.hidden
	case Split:
		return node.hidden
	case Place:
		return node.hidden
	}
	return false
}

// Marks the root of a tab hidden or shown; a stacked split is never a tab, so it takes no mark.
@(private)
node_set_hidden :: proc(l: ^Layout, id: Node_Id, hidden: bool) {
	#partial switch &node in l.nodes[id] {
	case Pane:
		node.hidden = hidden
	case Split:
		if !node.stacked {node.hidden = hidden}
	case Place:
		node.hidden = hidden
	}
}

// Moves the marks that place `from` in its tree, a slot of its own, a float and a hidden tab, onto `to`,
// leaving `from` plain. `linked` and `hidden` say whether those two marks travel too: a rewrite that keeps
// part of a node's place keeps them where they are.
@(private)
node_marks_move :: proc(l: ^Layout, from, to: Node_Id, linked := true, hidden := true) {
	if linked && node_linked(l, from) {
		node_set_linked(l, from, false)
		node_set_linked(l, to, true)
	}
	if floating, marked := node_float(l, from); marked {
		frame := floating^
		node_set_float(l, from, false)
		node_set_float(l, to, true, frame)
	}
	if hidden && node_hidden(l, from) {
		node_set_hidden(l, from, false)
		node_set_hidden(l, to, true)
	}
}

// Whether `node` is hidden beneath `ancestor` (exclusive of `ancestor` itself).
@(private)
hidden_below :: proc(l: ^Layout, ancestor, node: Node_Id) -> bool {
	for x := node; x != INVALID_NODE && x != ancestor; x = parent_of(l, x) {
		if node_hidden(l, x) {return true}
	}
	return false
}

// The pane tab `tab` focuses when it shows: the one last focused in it (provided it is shown inside `tab`),
// or else its first shown pane. A whole Place focuses the pane its shown tab does.
tab_pane :: proc(l: ^Layout, tab: Node_Id) -> Node_Id {
	if int(tab) >= len(l.nodes) {return INVALID_NODE}
	switch n in l.nodes[tab] {
	case Vacant:
		return INVALID_NODE
	case Pane:
		return tab
	case Place:
		if shown := stack_first_shown(l, n.child); shown != INVALID_NODE {return tab_pane(l, shown)}
		return first_pane(l, n.child)
	case Split:
		if n.stacked {return tab_pane(l, stack_first_shown(l, tab))}
		if remembered := pane_ordered(l, tab, n.tab_focus);
		   remembered != INVALID_NODE && !hidden_below(l, tab, remembered) {
			return remembered
		}
		if shown := pane_first_below(l, tab); shown != INVALID_NODE {return shown}
		return first_pane(l, tab)
	}
	return INVALID_NODE
}

// The first pane under `id` that is not hidden inside a nested place's inactive tab (ignoring `id`'s own
// hidden mark, since `id` may be a hidden tab being inspected or revealed).
@(private)
pane_first_below :: proc(l: ^Layout, id: Node_Id) -> Node_Id {
	switch node in l.nodes[id] {
	case Vacant:
	case Pane:
		return id
	case Place:
		if shown := stack_first_shown(l, node.child); shown != INVALID_NODE {
			return pane_first_below(l, shown)
		}
	case Split:
		if node.stacked {
			if shown := stack_first_shown(l, id); shown != INVALID_NODE {return pane_first_below(l, shown)}
			return INVALID_NODE
		}
		if !node_hidden(l, node.first) {
			if found := pane_first_below(l, node.first); found != INVALID_NODE {return found}
		}
		if !node_hidden(l, node.second) {
			return pane_first_below(l, node.second)
		}
	}
	return INVALID_NODE
}

// The first pane under `id`, shown or not; INVALID_NODE when it holds none.
@(require_results)
first_pane :: proc(l: ^Layout, id: Node_Id) -> Node_Id {
	if int(id) >= len(l.nodes) {return INVALID_NODE}
	switch node in l.nodes[id] {
	case Vacant:
	case Pane:
		return id
	case Place:
		return first_pane(l, node.child)
	case Split:
		if found := first_pane(l, node.first); found != INVALID_NODE {return found}
		return first_pane(l, node.second)
	}
	return INVALID_NODE
}

// The pane after `pane` in first_pane's order under `id`, or INVALID_NODE at the end or when `pane` is not
// under `id`; the step of a walk over a subtree's panes.
@(require_results)
next_pane :: proc(l: ^Layout, id: Node_Id, pane: Node_Id) -> Node_Id {
	passed := false
	return pane_after(l, id, pane, &passed)
}

@(private, require_results)
pane_after :: proc(l: ^Layout, id: Node_Id, after: Node_Id, passed: ^bool) -> Node_Id {
	if int(id) >= len(l.nodes) {return INVALID_NODE}
	switch node in l.nodes[id] {
	case Vacant:
	case Pane:
		if passed^ {return id}
		passed^ = id == after
	case Place:
		return pane_after(l, node.child, after, passed)
	case Split:
		if found := pane_after(l, node.first, after, passed); found != INVALID_NODE {return found}
		return pane_after(l, node.second, after, passed)
	}
	return INVALID_NODE
}

// The pane under `id` with focus order `order`, or INVALID_NODE.
@(private)
pane_ordered :: proc(l: ^Layout, id: Node_Id, order: u64) -> Node_Id {
	if order == 0 {return INVALID_NODE}
	switch node in l.nodes[id] {
	case Vacant:
	case Pane:
		if node.order == order {return id}
	case Place:
		return pane_ordered(l, node.child, order)
	case Split:
		if found := pane_ordered(l, node.first, order); found != INVALID_NODE {return found}
		return pane_ordered(l, node.second, order)
	}
	return INVALID_NODE
}

// Remembers pane `node` as the pane every enclosing tab focuses when it shows again.
@(private)
tab_remember :: proc(l: ^Layout, node: Node_Id) {
	pane, is_pane := l.nodes[node].(Pane)
	if !is_pane {return}
	for cur := node; cur != INVALID_NODE; {
		tab := stack_tab(l, cur)
		place := parent_place(l, tab)
		if place == INVALID_NODE {break}
		if tab != node {
			#partial switch &t in l.nodes[tab] {
			case Split:
				t.tab_focus = pane.order
			case Place:
				t.tab_focus = pane.order
			}
		}
		cur = place
	}
}

// The tab its owning place shows once tab `id` leaves: the one after it, or before it when it is last.
// INVALID_NODE when it is alone in its place (or outside every place).
stack_successor :: proc(l: ^Layout, id: Node_Id) -> Node_Id {
	tab := stack_tab(l, id)
	place := parent_place(l, tab)
	if place == INVALID_NODE {return INVALID_NODE}
	index := stack_index_in(l, place, tab)
	if index < 0 {return INVALID_NODE}
	if next := stack_tab_at(l, place, index + 1); next != INVALID_NODE {return next}
	return stack_tab_at(l, place, index - 1)
}

// Hides tab `from` behind `to`, a tab or a stacked subtree joining a place, which the place shows now.
// Focus held in `from`, and every record of it, moves to the pane `to` focuses.
@(private)
stack_hand_over :: proc(l: ^Layout, from, to: Node_Id) {
	node_set_hidden(l, from, true)
	node_set_hidden(l, to, false)
	moved := tab_pane(l, to)
	if moved == INVALID_NODE {return}
	if focus_within(l, from, l.focus) {l.focus = moved}
	if focus_within(l, from, l.tiled_focus) {l.tiled_focus = moved}
	if floating, ok := node_float(l, float_root(l, to)); ok && focus_within(l, from, floating.focus) {
		floating.focus = moved
	}
}

@(private)
focus_within :: proc(l: ^Layout, region, node: Node_Id) -> bool {
	return int(node) < len(l.nodes) && node_holds(l, region, node)
}

// Brings the tab holding `id` (and every enclosing tab up to the root) to the front of its place; false
// when already shown at every level. Focus held in a hidden sibling tab moves to the pane the newly shown
// tab focuses.
stack_show :: proc(l: ^Layout, id: Node_Id) -> bool {
	if int(id) >= len(l.nodes) {return false}
	changed := false
	for cur := id; cur != INVALID_NODE; {
		tab := stack_tab(l, cur)
		place := parent_place(l, tab)
		if place == INVALID_NODE {break}
		if node_hidden(l, tab) {
			if shown := stack_shown_tab(l, place); shown != INVALID_NODE {
				stack_hand_over(l, shown, tab)
			} else {
				node_set_hidden(l, tab, false)
			}
			changed = true
		}
		cur = place
	}
	return changed
}

// Whether `node` is the one pane the tiling shows, which it must keep: no other tab of any enclosing place
// would show in its place.
@(private)
pane_last_shown :: proc(l: ^Layout, node: Node_Id) -> bool {
	if !pane_tiled(l, node) || shown_count(l, l.root) > 1 {return false}
	return !has_ancestor_successor(l, node)
}

// Whether some enclosing place has another tab that would show if `id` left.
@(private)
has_ancestor_successor :: proc(l: ^Layout, id: Node_Id) -> bool {
	for cur := id; cur != INVALID_NODE; {
		tab := stack_tab(l, cur)
		place := parent_place(l, tab)
		if place == INVALID_NODE {return false}
		if tab == cur && stack_successor(l, tab) != INVALID_NODE {return true}
		// If `cur` is the sole child of a 1-tab place, removing `cur` empties that place too.
		if p, ok := l.nodes[place].(Place); ok && p.child == cur {
			cur = place
			continue
		}
		return false
	}
	return false
}

// Whether the tiling still shows a pane once the subtree at `id` leaves it: a pane outside `id`, or another
// tab of an enclosing place that will show in its stead.
@(private)
tiling_keeps_pane :: proc(l: ^Layout, id: Node_Id) -> bool {
	if shown_count(l, l.root) > shown_count(l, id) {return true}
	return has_ancestor_successor(l, id)
}

// Whether `id` lies strictly inside a Place.
@(private)
in_stack :: proc(l: ^Layout, id: Node_Id) -> bool {
	return parent_place(l, id) != INVALID_NODE
}

// Detaches `id` from its parent without vacating `id`, returning the surviving sibling (or INVALID_NODE if
// the tree emptied). When a Place drops from 2 tabs to 1 tab, it stays as a 1-tab Place if that tab holds
// multiple panes (Split or nested Place) and dissolves back into the Pane if only a single Pane remains
// (D-116), unless the user grouped a lone pane into it (`kept`). When a 1-tab Place loses its sole tab, the
// Place itself collapses out of its parent.
@(private)
node_collapse :: proc(l: ^Layout, id: Node_Id, dissolve, hand_over: bool) -> Node_Id {
	parent := parent_of(l, id)
	if parent == INVALID_NODE {
		l.root = INVALID_NODE
		return INVALID_NODE
	}
	#partial switch parent_node in l.nodes[parent] {
	case Place:
		// Emptying a 1-tab Place collapses the Place itself out of its parent.
		place_anchor_repoint(l, parent, 0)
		if !parent_node.hidden && stack_tab(l, parent) == parent {
			if successor := stack_successor(l, parent); successor != INVALID_NODE {
				if hand_over {stack_hand_over(l, parent, successor)} else {node_set_hidden(l, successor, false)}
			}
		}
		sibling := node_collapse(l, parent, dissolve, hand_over)
		l.nodes[parent] = Vacant{}
		return sibling
	case Split:
		branch := parent_node
		if branch.stacked && !node_hidden(l, id) {
			if successor := stack_successor(l, id); successor != INVALID_NODE {
				if hand_over {stack_hand_over(l, id, successor)} else {node_set_hidden(l, successor, false)}
			}
		}
		sibling := branch.first == id ? branch.second : branch.first
		grandparent := parent_of(l, parent)
		node_replace(l, grandparent, parent, sibling)
		node_marks_move(l, parent, sibling)
		l.nodes[parent] = Vacant{}
		// D-116 2 -> 1 rule: dissolve only when dropping from 2+ tabs to 1 tab of a single lone Pane.
		if dissolve && branch.stacked && grandparent != INVALID_NODE {
			if p, ok := l.nodes[grandparent].(Place); ok {
				if _, lone := l.nodes[sibling].(Pane); lone && !p.kept {
					place_anchor_repoint(l, grandparent, 0)
					node_replace(l, parent_of(l, grandparent), grandparent, sibling)
					node_marks_move(l, grandparent, sibling)
					l.nodes[grandparent] = Vacant{}
				}
			}
		}
		return sibling
	}
	return INVALID_NODE
}

// Collapses what pane `node` leaves behind as it closes: a place it leaves shows its next tab, and a place
// left holding one lone pane dissolves.
@(private)
node_close_collapse :: proc(l: ^Layout, node: Node_Id) -> Node_Id {
	return node_collapse(l, node, true, true)
}

// Collapses what `node` leaves behind as it is detached for a move, keeping focus in it; `keep_place` leaves
// a place holding one lone pane intact, which a reorder inside it needs.
@(private)
node_detach_collapse :: proc(l: ^Layout, node: Node_Id, keep_place: bool) -> Node_Id {
	return node_collapse(l, node, !keep_place, false)
}

// Wraps `node` (a Pane or non-stacked Split) in a new 1-tab Place (pane group, D-116), transferring any
// detached/hidden marks onto the Place so its position and visibility stay intact. `kept` marks a group the
// user made from a lone pane, which never dissolves by itself. Returns the Place node.
@(require_results)
place_wrap :: proc(l: ^Layout, node: Node_Id, kept := false) -> (Node_Id, runtime.Allocator_Error) {
	if int(node) >= len(l.nodes) {return INVALID_NODE, .Invalid_Argument}
	switch n in l.nodes[node] {
	case Vacant, Place:
		return INVALID_NODE, .Invalid_Argument
	case Pane:
	case Split:
		if n.stacked {return INVALID_NODE, .Invalid_Argument}
	}
	if err := reserve(&l.nodes, len(l.nodes) + 1); err != nil {return INVALID_NODE, err}
	parent := parent_of(l, node)
	focus_order: u64
	if s, is_split := &l.nodes[node].(Split); is_split {
		focus_order = s.tab_focus
		s.tab_focus = 0
	}
	l.next_place_id += 1
	place := allocate_node(
		l,
		Place {
			id        = l.next_place_id,
			child     = node,
			tab_focus = focus_order,
			kept      = kept,
		},
	)
	node_marks_move(l, node, place)
	node_replace(l, parent, node, place)
	return place, nil
}

// Dissolves a 1-tab Place, replacing it in the tree with its sole tab (`Place.child`) without closing any
// panes. Returns false if `place_node` is not a 1-tab Place.
@(require_results)
place_ungroup :: proc(l: ^Layout, place_node: Node_Id) -> bool {
	if int(place_node) >= len(l.nodes) {return false}
	p, ok := l.nodes[place_node].(Place)
	if !ok || stack_count(l, place_node) != 1 {return false}
	child := p.child
	tiled, group := place_anchor_repoint(l, place_node, 0)
	_, is_pane := l.nodes[child].(Pane)
	if tiled && !is_pane && l.zoom == .Place {panes_changed(l)}
	if group != nil && !is_pane && group.zoom == .Place {group.zoom = .None}
	node_replace(l, parent_of(l, place_node), place_node, child)
	node_marks_move(l, place_node, child)
	if p.tab_focus != 0 {
		#partial switch &c in l.nodes[child] {
		case Split: c.tab_focus = p.tab_focus
		case Place: c.tab_focus = p.tab_focus
		}
	}
	l.nodes[place_node] = Vacant{}
	return true
}

// Whether `id` is one lone pane, alone or under 1-tab places only.
@(private)
place_lone :: proc(l: ^Layout, id: Node_Id) -> bool {
	#partial switch node in l.nodes[id] {
	case Pane:
		return true
	case Place:
		return place_lone(l, node.child)
	}
	return false
}

// Promotes a nested Place's tabs up one level into its enclosing Place (D-116). When the nested Place is a
// direct tab of the enclosing Place (after its split siblings closed), its tabs replace that slot in place;
// otherwise it detaches from its siblings and joins the enclosing Place right after its tab.
@(require_results)
place_promote :: proc(l: ^Layout, place_node: Node_Id) -> bool {
	if int(place_node) >= len(l.nodes) {return false}
	p, ok := l.nodes[place_node].(Place)
	if !ok {return false}
	outer := parent_place(l, place_node)
	if outer == INVALID_NODE {return false}
	place_anchor_repoint(l, place_node, place_id(l, outer))
	tab := stack_tab(l, place_node)
	if tab == place_node {
		// Direct stack-in-stack: replace `place_node` in `outer` directly with `p.child`.
		parent := parent_of(l, place_node)
		child := p.child
		if p.hidden {hide_all_tabs(l, child)}
		node_replace(l, parent, place_node, child)
		l.nodes[place_node] = Vacant{}
		return true
	}
	// Had siblings inside `outer`'s tab: detach and insert tabs right after `tab`.
	after := stack_index_in(l, outer, tab) + 1
	if reserve(&l.nodes, len(l.nodes) + 2) != nil {return false}
	_ = subtree_detach(l, place_node)
	_ = stack_place(l, outer, after, place_node)
	return true
}

@(private)
hide_all_tabs :: proc(l: ^Layout, id: Node_Id) {
	if s, ok := l.nodes[id].(Split); ok && s.stacked {
		hide_all_tabs(l, s.first)
		hide_all_tabs(l, s.second)
		return
	}
	node_set_hidden(l, id, true)
}

// A pane of the place standing for `target` outside the subtree at `id`, which stays where it is as that
// subtree leaves; INVALID_NODE when the place holds nothing else.
@(private)
place_keeper :: proc(l: ^Layout, target, id: Node_Id) -> Node_Id {
	root := stack_root(l, target)
	if root == INVALID_NODE {return INVALID_NODE}
	return pane_outside(l, root, id)
}

@(private)
pane_outside :: proc(l: ^Layout, under, id: Node_Id) -> Node_Id {
	if under == id {return INVALID_NODE}
	switch node in l.nodes[under] {
	case Vacant:
	case Pane:
		return under
	case Place:
		return pane_outside(l, node.child, id)
	case Split:
		if found := pane_outside(l, node.first, id); found != INVALID_NODE {return found}
		return pane_outside(l, node.second, id)
	}
	return INVALID_NODE
}

// Puts subtree `added`, outside the tree, into the place standing for `target` as the tab at `index` of its
// order, and shows it there. If `target` is not yet in a Place, wraps it in a new Place first. A whole Place
// added so merges all of its tabs into the destination Place and still shows the tab it showed.
@(private)
stack_place :: proc(l: ^Layout, target: Node_Id, index: int, added: Node_Id) -> Node_Id {
	dest := stack_root(l, target)
	if !is_place(l, dest) {
		wrapped, err := place_wrap(l, dest)
		if err != nil {return INVALID_NODE}
		dest = wrapped
	}
	joining := added
	if p, is_p := l.nodes[added].(Place); is_p {
		// Unwrap a whole Place so its tabs merge cleanly into `dest`.
		joining = p.child
		l.nodes[added] = Vacant{}
	}
	count := stack_count(l, dest)
	at := clamp(index, 0, count)
	anchor := stack_tab_at(l, dest, min(at, count - 1))
	return node_join(l, anchor, joining, .Horizontal, at < count, 0.5, stacked = true)
}

// Moves pane `node` into the place standing for `target` as a tab of its own, at `index` among that place's
// other tabs, and shows it there. With `nest` on a pane sharing a split tab, wraps `target` alone into a
// nested 2-tab Place.
@(require_results)
stack_join :: proc(l: ^Layout, node, target: Node_Id, index: int, nest := false) -> (Node_Id, bool) {
	if node == target || int(node) >= len(l.nodes) || int(target) >= len(l.nodes) {return INVALID_NODE, false}
	pane, ok := l.nodes[node].(Pane)
	if _, vacant := l.nodes[target].(Vacant); !ok || vacant || link_root(l, target) != INVALID_NODE {
		return INVALID_NODE, false
	}
	if pane_last_shown(l, node) && float_root(l, target) != INVALID_NODE {return INVALID_NODE, false}
	if reserve(&l.nodes, len(l.nodes) + 3) != nil {return INVALID_NODE, false}
	if nest && !is_place(l, target) && has_place(l, target) && stack_tab(l, target) != target {
		pane_settle(&pane)
		focused := l.focus == node
		if !remove(l, node) {return INVALID_NODE, false}
		wrapped, err := place_wrap(l, target)
		if err != nil {return INVALID_NODE, false}
		added := stack_place(l, wrapped, 1, allocate_node(l, pane))
		if focused {l.focus = added}
		return added, true
	}
	// If `target` is a Place that holds `node` and might dissolve on remove, remember a surviving anchor.
	dest_root := stack_root(l, target)
	keep := place_keeper(l, target, node)
	if keep == INVALID_NODE {return INVALID_NODE, false}
	pane_settle(&pane)
	focused := l.focus == node
	if !remove(l, node) {return INVALID_NODE, false}
	anchor := is_place(l, dest_root) ? dest_root : keep
	added := stack_place(l, anchor, index, allocate_node(l, pane))
	if focused {l.focus = added}
	return added, true
}

// Whether the subtree at `id`, a tab, a pane or a whole place, may move to `target` in the same tree: it
// carries no mark of its own, neither lies in a linked slot, and the tiling keeps a pane to show.
@(private)
subtree_movable :: proc(l: ^Layout, id, target: Node_Id) -> bool {
	if int(id) >= len(l.nodes) || int(target) >= len(l.nodes) {return false}
	if _, vacant := l.nodes[id].(Vacant); vacant {return false}
	if _, vacant := l.nodes[target].(Vacant); vacant {return false}
	if node_holds(l, id, target) || node_linked(l, id) || float_is_root(l, id) {return false}
	if link_root(l, id) != INVALID_NODE || link_root(l, target) != INVALID_NODE {return false}
	tiled := float_root(l, id) == INVALID_NODE
	return !tiled || float_root(l, target) == INVALID_NODE || tiling_keeps_pane(l, id)
}

// Takes subtree `id` out of the tree, keeping its nodes for the caller to place again, shown: its parent
// collapses, and a place it leaves shows its next tab while `keep_place` keeps a place that would dissolve.
// Focus inside it stays.
@(private)
subtree_detach :: proc(l: ^Layout, id: Node_Id, keep_place := false) -> bool {
	if parent_of(l, id) == INVALID_NODE {return false}
	_ = node_detach_collapse(l, id, keep_place)
	node_set_hidden(l, id, false)
	return true
}

// Moves `id`, a tab, a pane or a whole place, into the place standing for `target` as the tab at `index`
// among that place's other tabs, and shows it there; a whole place merges all its tabs and still shows the
// one it showed. With `nest` on a pane sharing a split tab, wraps `target` in a new nested Place.
@(require_results)
tab_move :: proc(l: ^Layout, id, target: Node_Id, index: int, nest := false) -> bool {
	if !subtree_movable(l, id, target) {return false}
	if reserve(&l.nodes, len(l.nodes) + 3) != nil {return false}
	if nest && !is_place(l, target) && has_place(l, target) && stack_tab(l, target) != target {
		panes_changed(l)
		if !subtree_detach(l, id) {return false}
		wrapped, err := place_wrap(l, target)
		if err != nil {return false}
		_ = stack_place(l, wrapped, 1, id)
		return true
	}
	dest_root := stack_root(l, target)
	keep := place_keeper(l, target, id)
	if keep == INVALID_NODE {
		if is_place(l, id) && is_place(l, dest_root) && parent_place(l, id) == dest_root {
			return place_promote(l, id)
		}
		return false
	}
	same_place := is_place(l, dest_root) && parent_place(l, id) == dest_root
	if !same_place {panes_changed(l)}
	// Reordering within a 2-tab place must not dissolve it mid-move.
	if !subtree_detach(l, id, keep_place = same_place) {return false}
	anchor := is_place(l, dest_root) ? dest_root : keep
	_ = stack_place(l, anchor, index, id)
	return true
}

// Moves `id`, a tab, a pane or a whole place, beside `target` as move_pane moves a pane, keeping its nodes,
// arrangement and focus. Nested places stay intact when moved inside another tab (D-116).
@(require_results)
subtree_move :: proc(l: ^Layout, id, target: Node_Id, direction: Direction) -> bool {
	if !subtree_movable(l, id, target) {return false}
	if reserve(&l.nodes, len(l.nodes) + 2) != nil {return false}
	anchor := target
	fallback := INVALID_NODE
	if parent := parent_of(l, id); parent == target {
		if branch, is_split := l.nodes[parent].(Split); is_split {
			anchor = branch.first == id ? branch.second : branch.first
		}
	}
	if is_place(l, anchor) && node_holds(l, anchor, id) {
		if keep := place_keeper(l, anchor, id); keep != INVALID_NODE {fallback = keep}
	}
	if !subtree_detach(l, id) {return false}
	if _, vacant := l.nodes[anchor].(Vacant); vacant {anchor = fallback}
	if anchor == INVALID_NODE {return false}
	axis, before := direction_parts(direction)
	node_join(l, anchor, id, axis, before, 0.5)
	return true
}

// Moves pane `node` beside `target`, any node, such as a Place, on its `direction` side: a pane dropped on a
// place goes beside the whole place, out of its tab when it was in one. If removing `node` dissolves `target`
// (2 -> 1 lone pane), places `node` beside the surviving pane.
@(require_results)
move_pane_beside :: proc(l: ^Layout, node, target: Node_Id, direction: Direction) -> (Node_Id, bool) {
	if node == target || int(node) >= len(l.nodes) || int(target) >= len(l.nodes) {
		return INVALID_NODE, false
	}
	pane, ok := l.nodes[node].(Pane)
	if _, vacant := l.nodes[target].(Vacant); !ok || vacant {return INVALID_NODE, false}
	if node_linked(l, target) || link_root(l, target) != INVALID_NODE {return INVALID_NODE, false}
	if pane_tiled(l, node) && float_root(l, target) != INVALID_NODE && pane_last_shown(l, node) {
		return INVALID_NODE, false
	}
	if reserve(&l.nodes, len(l.nodes) + 2) != nil {return INVALID_NODE, false}
	anchor := target
	fallback := INVALID_NODE
	if parent := parent_of(l, node); parent == target {
		if branch, is_split := l.nodes[parent].(Split); is_split {
			anchor = branch.first == node ? branch.second : branch.first
		}
	}
	if is_place(l, anchor) && node_holds(l, anchor, node) {
		if keep := place_keeper(l, anchor, node); keep != INVALID_NODE {fallback = keep}
	}
	pane_settle(&pane)
	focused := l.focus == node
	if !remove(l, node) {return INVALID_NODE, false}
	if _, vacant := l.nodes[anchor].(Vacant); vacant {anchor = fallback}
	if anchor == INVALID_NODE {return INVALID_NODE, false}
	added := place_pane(l, anchor, pane, direction)
	if focused {l.focus = added}
	return added, true
}

// Moves pane `node`'s tab `delta` places along its place's order, where it shows; false past either end.
@(require_results)
stack_move :: proc(l: ^Layout, node: Node_Id, delta: int) -> bool {
	tab := stack_tab(l, node)
	place := parent_place(l, tab)
	if place == INVALID_NODE {return false}
	index := stack_index_in(l, place, tab)
	to := index + delta
	if index < 0 || delta == 0 || to < 0 || to >= stack_count(l, place) {return false}
	return tab_move(l, tab, place, to)
}

// Adds a pane for `content` to the place standing for `target` as a tab of its own, at `index` of its order,
// and shows it. With `nest` on a pane sharing a split tab, wraps `target` alone into a nested 2-tab Place.
@(require_results)
stack_insert :: proc(
	l: ^Layout,
	target: Node_Id,
	index: int,
	content: Content,
	nest := false,
) -> (
	Node_Id,
	runtime.Allocator_Error,
) {
	if int(target) >= len(l.nodes) {return INVALID_NODE, .Invalid_Argument}
	if _, vacant := l.nodes[target].(Vacant); vacant {return INVALID_NODE, .Invalid_Argument}
	if err := reserve(&l.nodes, len(l.nodes) + 3); err != nil {return INVALID_NODE, err}
	l.next_pane_order += 1
	added := allocate_node(l, Pane{content = content, order = l.next_pane_order})
	if nest && !is_place(l, target) && has_place(l, target) && stack_tab(l, target) != target {
		wrapped, wrap_err := place_wrap(l, target)
		if wrap_err != nil {return INVALID_NODE, wrap_err}
		return stack_place(l, wrapped, 1, added), nil
	}
	return stack_place(l, target, index, added), nil
}

// Takes pane `node` out of its nearest place to the `direction` side of that whole place; a tab it empties
// gives the place its next tab.
@(require_results)
stack_leave :: proc(l: ^Layout, node: Node_Id, direction: Direction) -> (Node_Id, bool) {
	if int(node) >= len(l.nodes) {return INVALID_NODE, false}
	pane, ok := l.nodes[node].(Pane)
	place := parent_place(l, node)
	if !ok || place == INVALID_NODE {return INVALID_NODE, false}
	keep := pane_outside(l, place, node)
	if keep == INVALID_NODE {
		// Sole pane of a 1-tab place: simply ungroup it!
		if place_ungroup(l, place) {return node, true}
		return INVALID_NODE, false
	}
	if reserve(&l.nodes, len(l.nodes) + 2) != nil {return INVALID_NODE, false}
	pane_settle(&pane)
	focused := l.focus == node
	if !remove(l, node) {return INVALID_NODE, false}
	anchor := is_place(l, place) ? place : keep
	added := place_pane(l, anchor, pane, direction)
	if focused {l.focus = added}
	return added, true
}

// Moves pane `node` from another tree into the place standing for `target` as a tab of its own, at `index`
// of its order. Reserve before detaching, so allocation failure leaves both trees untouched.
@(require_results)
transfer_to_stack :: proc(
	source, destination: ^Layout,
	node, target: Node_Id,
	index: int,
	nest := false,
) -> (
	Node_Id,
	bool,
) {
	if source == destination ||
	   int(node) >= len(source.nodes) ||
	   int(target) >= len(destination.nodes) {return INVALID_NODE, false}
	pane, ok := source.nodes[node].(Pane)
	if !ok {return INVALID_NODE, false}
	pane_settle(&pane)
	if _, vacant := destination.nodes[target].(Vacant); vacant {return INVALID_NODE, false}
	if link_root(destination, target) != INVALID_NODE {return INVALID_NODE, false}
	if find_content(destination, pane.content) != INVALID_NODE {return INVALID_NODE, false}
	if reserve(&destination.nodes, len(destination.nodes) + 3) != nil {return INVALID_NODE, false}
	if !remove(source, node) {return INVALID_NODE, false}
	destination.next_pane_order += 1
	pane.order = destination.next_pane_order
	new_node := allocate_node(destination, pane)
	if nest && !is_place(destination, target) && has_place(destination, target) &&
	   stack_tab(destination, target) != target {
		wrapped, err := place_wrap(destination, target)
		if err != nil {return INVALID_NODE, false}
		added := stack_place(destination, wrapped, 1, new_node)
		destination.focus = added
		return added, true
	}
	added := stack_place(destination, target, index, new_node)
	destination.focus = added
	return added, true
}

// Moves `id`, a tab, a pane or a whole place, from another tree into `destination`: into the place standing
// for `target` at `index` when `join`, otherwise beside `target` toward `direction`. Nested places stay
// intact when placed inside another tab (D-116).
@(require_results)
transfer_subtree :: proc(
	source, destination: ^Layout,
	id, target: Node_Id,
	direction: Direction,
	index: int,
	join: bool,
	nest := false,
) -> (
	Node_Id,
	bool,
) {
	if source == destination || int(target) >= len(destination.nodes) {return INVALID_NODE, false}
	focused, leaving := subtree_leaving(source, id)
	if !leaving {return INVALID_NODE, false}
	if _, vacant := destination.nodes[target].(Vacant); vacant {return INVALID_NODE, false}
	if link_root(destination, target) != INVALID_NODE {return INVALID_NODE, false}
	if subtree_clashes(source, id, destination) {return INVALID_NODE, false}
	if reserve(&destination.nodes, len(destination.nodes) + subtree_size(source, id) + 3) != nil {
		return INVALID_NODE, false
	}
	copied := node_copy(destination, source, id, true)
	node_set_hidden(destination, copied, false)
	subtree_take_out(source, id)
	if join {
		if nest && !is_place(destination, target) && has_place(destination, target) &&
		   stack_tab(destination, target) != target {
			if wrapped, err := place_wrap(destination, target); err == nil {
				_ = stack_place(destination, wrapped, 1, copied)
			}
		} else {
			_ = stack_place(destination, target, index, copied)
		}
	} else {
		axis, before := direction_parts(direction)
		node_join(destination, target, copied, axis, before, 0.5)
	}
	destination.focus = find_content(destination, focused)
	return copied, true
}

// Takes `id`, a tab, a pane or a whole place, out of `source` into a tree of its own, as separate_pane does
// with one pane.
@(require_results)
separate_subtree :: proc(source: ^Layout, id: Node_Id, allocator := context.allocator) -> (Layout, bool) {
	focused, leaving := subtree_leaving(source, id)
	if !leaving {return {}, false}
	nodes, err := make([dynamic]Node, 0, subtree_size(source, id), allocator)
	if err != nil {return {}, false}
	destination := Layout {
		nodes = nodes,
	}
	destination.root = node_copy(&destination, source, id, false)
	node_set_hidden(&destination, destination.root, false)
	destination.focus = find_content(&destination, focused)
	links_repair(&destination)
	subtree_take_out(source, id)
	return destination, true
}

// Whether `id`, a tab, a pane or a whole place, may leave `source` for another tree (subtree_leaving).
@(require_results)
subtree_can_leave :: proc(source: ^Layout, id: Node_Id) -> bool {
	_, ok := subtree_leaving(source, id)
	return ok
}

@(private, require_results)
subtree_leaving :: proc(source: ^Layout, id: Node_Id) -> (focused: Content, ok: bool) {
	if int(id) >= len(source.nodes) {return}
	if _, vacant := source.nodes[id].(Vacant); vacant {return}
	if node_linked(source, id) || float_is_root(source, id) || link_root(source, id) != INVALID_NODE {return}
	if id != source.root && float_root(source, id) == INVALID_NODE && !tiling_keeps_pane(source, id) {return}
	focus_pane := focus_within(source, id, source.focus) ? source.focus : tab_pane(source, id)
	if int(focus_pane) >= len(source.nodes) {return}
	pane, is_pane := source.nodes[focus_pane].(Pane)
	return pane.content, is_pane
}

@(private)
subtree_take_out :: proc(source: ^Layout, id: Node_Id) {
	if focus_within(source, id, source.focus) {panes_changed(source)}
	if id == source.root {
		node_vacate(source, id)
		source.root, source.focus = INVALID_NODE, INVALID_NODE
		return
	}
	subtree_detach(source, id)
	node_vacate(source, id)
	links_repair(source)
}

@(private)
subtree_size :: proc(l: ^Layout, id: Node_Id) -> int {
	switch n in l.nodes[id] {
	case Vacant, Pane:
		return 1
	case Place:
		return 1 + subtree_size(l, n.child)
	case Split:
		return 1 + subtree_size(l, n.first) + subtree_size(l, n.second)
	}
	return 1
}

@(private)
subtree_clashes :: proc(source: ^Layout, id: Node_Id, destination: ^Layout) -> bool {
	switch node in source.nodes[id] {
	case Vacant:
	case Pane:
		return find_content(destination, node.content) != INVALID_NODE
	case Place:
		return subtree_clashes(source, node.child, destination)
	case Split:
		return(
			subtree_clashes(source, node.first, destination) ||
			subtree_clashes(source, node.second, destination) \
		)
	}
	return false
}

// Gives every Place a nonzero id and exactly one shown tab (the first marked shown or else its first), and
// clears hidden on any node that is not a tab of a Place. Also assigns ids cleanly across nested Places.
@(private)
stacks_repair :: proc(l: ^Layout) {
	for &node in l.nodes {
		if p, ok := &node.(Place); ok {
			if p.id == 0 {
				l.next_place_id += 1
				p.id = l.next_place_id
			} else {
				l.next_place_id = max(l.next_place_id, p.id)
			}
		}
	}
	for _, i in l.nodes {
		id := Node_Id(i)
		if !node_hidden(l, id) {continue}
		parent := parent_of(l, id)
		if parent == INVALID_NODE {node_set_hidden(l, id, false); continue}
		#partial switch p in l.nodes[parent] {
		case Place:
		case Split:
			if !p.stacked {node_set_hidden(l, id, false)}
		case:
			node_set_hidden(l, id, false)
		}
	}
	for node, i in l.nodes {
		p, ok := node.(Place)
		if !ok {continue}
		root := Node_Id(i)
		shown := stack_first_shown(l, p.child)
		if shown == INVALID_NODE {
			if first := stack_tab_at(l, root, 0); first != INVALID_NODE {
				node_set_hidden(l, first, false)
			}
			continue
		}
		for tab in 0 ..< stack_count(l, root) {
			if other := stack_tab_at(l, root, tab); other != shown {node_set_hidden(l, other, true)}
		}
	}
}
