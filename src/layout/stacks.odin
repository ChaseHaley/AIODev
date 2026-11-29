package layout

import "base:runtime"

// A stack is a run of stacked splits whose sides share one place in the tree and show one at a time: the
// tabs of that place, under a tab strip across its top (D-110). A tab is a pane, or a split of panes that
// keeps its arrangement while another tab shows; its panes are ordinary panes, so every walk over an app tab
// finds them all. Every tab but the shown one is hidden, marked on its root: its panes keep running, take no
// space and never hold focus. A tab holds no stack of its own, and only a stack's root may carry a linked or
// floating mark. A split beside a pane of a tab stays in that tab; a node outside every stack is a place of
// one, whose only tab is the node itself.

// The tab holding `id`: the highest node under its stack's stacked splits, or `id` itself outside a stack.
stack_tab :: proc(l: ^Layout, id: Node_Id) -> Node_Id {
	if int(id) >= len(l.nodes) {return INVALID_NODE}
	node := id
	for parent := parent_of(l, node); parent != INVALID_NODE; parent = parent_of(l, parent) {
		if s, ok := l.nodes[parent].(Split); ok && s.stacked {return node}
		node = parent
	}
	return id
}

// The node standing for the place holding `id`: its stack's topmost stacked split, or the tab itself outside
// a stack.
stack_root :: proc(l: ^Layout, id: Node_Id) -> Node_Id {
	top := stack_tab(l, id)
	if top == INVALID_NODE {return INVALID_NODE}
	for parent := parent_of(l, top); parent != INVALID_NODE; parent = parent_of(l, parent) {
		if s, ok := l.nodes[parent].(Split); !ok || !s.stacked {break}
		top = parent
	}
	return top
}

// How many tabs share the place holding `id`.
stack_count :: proc(l: ^Layout, id: Node_Id) -> int {
	return stack_tabs(l, id, nil)
}

// Writes the tabs of the place holding `id` to `out` in order, as many as `out` holds, and counts them all.
stack_tabs :: proc(l: ^Layout, id: Node_Id, out: []Node_Id) -> int {
	count := 0
	if root := stack_root(l, id); root != INVALID_NODE {stack_collect(l, root, out, &count)}
	return count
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

// Where the tab holding `id` stands in its place's order, or -1 for a node outside the tree.
stack_index :: proc(l: ^Layout, id: Node_Id) -> int {
	if int(id) >= len(l.nodes) {return -1}
	if _, vacant := l.nodes[id].(Vacant); vacant {return -1}
	tab := stack_tab(l, id)
	before := 0
	return stack_before(l, stack_root(l, tab), tab, &before) ? before : -1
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

// The tab at `index` in the order of the place holding `id`, or INVALID_NODE.
stack_tab_at :: proc(l: ^Layout, id: Node_Id, index: int) -> Node_Id {
	if index < 0 {return INVALID_NODE}
	root := stack_root(l, id)
	if root == INVALID_NODE {return INVALID_NODE}
	remaining := index
	return stack_nth(l, root, &remaining)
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

// The tab the place holding `id` shows, or INVALID_NODE when none does.
stack_shown_tab :: proc(l: ^Layout, id: Node_Id) -> Node_Id {
	root := stack_root(l, id)
	return root == INVALID_NODE ? INVALID_NODE : stack_first_shown(l, root)
}

// The least content, by kind and then id, of the panes under `id`, shown or not, which names a place for as
// long as that pane stays in it, whatever its tabs' order or the tab it shows. False when `id` holds no pane.
@(require_results)
place_name :: proc(l: ^Layout, id: Node_Id) -> (name: Content, found: bool) {
	if int(id) >= len(l.nodes) {return}
	switch node in l.nodes[id] {
	case Vacant:
	case Pane:
		return node.content, true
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

// Whether `id` waits in a tab behind the tab its place shows.
pane_hidden :: proc(l: ^Layout, id: Node_Id) -> bool {
	if int(id) >= len(l.nodes) {return false}
	return node_hidden(l, stack_tab(l, id))
}

@(private)
node_hidden :: proc(l: ^Layout, id: Node_Id) -> bool {
	#partial switch node in l.nodes[id] {
	case Pane:
		return node.hidden
	case Split:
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
	}
}

// The pane tab `tab` focuses when it shows: the one last focused in it, or else its first. A whole stack
// focuses the pane its shown tab does.
tab_pane :: proc(l: ^Layout, tab: Node_Id) -> Node_Id {
	if int(tab) >= len(l.nodes) {return INVALID_NODE}
	s, is_split := l.nodes[tab].(Split)
	if !is_split {return pane_leftmost(l, tab)}
	if s.stacked {return tab_pane(l, stack_first_shown(l, tab))}
	if remembered := pane_ordered(l, tab, s.tab_focus); remembered != INVALID_NODE {return remembered}
	return pane_leftmost(l, tab)
}

// The first pane under `id`, shown or not.
@(private)
pane_leftmost :: proc(l: ^Layout, id: Node_Id) -> Node_Id {
	switch node in l.nodes[id] {
	case Vacant:
	case Pane:
		return id
	case Split:
		if found := pane_leftmost(l, node.first); found != INVALID_NODE {return found}
		return pane_leftmost(l, node.second)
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
	case Split:
		if found := pane_ordered(l, node.first, order); found != INVALID_NODE {return found}
		return pane_ordered(l, node.second, order)
	}
	return INVALID_NODE
}

// Remembers pane `node` as the pane its tab focuses when it shows again.
@(private)
tab_remember :: proc(l: ^Layout, node: Node_Id) {
	tab := stack_tab(l, node)
	if tab == node {return}
	pane, is_pane := l.nodes[node].(Pane)
	if s, ok := &l.nodes[tab].(Split); ok && is_pane {s.tab_focus = pane.order}
}

// The tab its place shows once tab `id` leaves: the one after it, or before it when it is last.
// INVALID_NODE when it is alone.
stack_successor :: proc(l: ^Layout, id: Node_Id) -> Node_Id {
	index := stack_index(l, id)
	if index < 0 {return INVALID_NODE}
	if next := stack_tab_at(l, id, index + 1); next != INVALID_NODE {return next}
	return stack_tab_at(l, id, index - 1)
}

// Hides tab `from` behind `to`, a tab or a whole stack joining one, which its place shows now. Focus held
// in `from`, and every record of it, moves to the pane `to` focuses.
@(private)
stack_hand_over :: proc(l: ^Layout, from, to: Node_Id) {
	node_set_hidden(l, from, true)
	node_set_hidden(l, to, false)
	moved := tab_pane(l, to)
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

// Brings the tab holding `id` to the front of its place; false when it already shows. Focus held in the
// tab it hides moves to the pane the shown tab focuses.
stack_show :: proc(l: ^Layout, id: Node_Id) -> bool {
	tab := stack_tab(l, id)
	if tab == INVALID_NODE || !node_hidden(l, tab) {return false}
	if shown := stack_shown_tab(l, tab); shown != INVALID_NODE {
		stack_hand_over(l, shown, tab)
	} else {
		node_set_hidden(l, tab, false)
	}
	return true
}

// Whether `node` is the one pane the tiling shows, which it must keep: no other tab of its place would show
// in its place.
@(private)
pane_last_shown :: proc(l: ^Layout, node: Node_Id) -> bool {
	return pane_tiled(l, node) && shown_count(l, l.root) <= 1 && stack_count(l, node) <= 1
}

// Whether the tiling still shows a pane once the subtree at `id` leaves it: a pane outside `id`, or, when
// `id` is a tab, the next tab of its place, which the place shows in its stead (subtree_detach).
@(private)
tiling_keeps_pane :: proc(l: ^Layout, id: Node_Id) -> bool {
	if shown_count(l, l.root) > shown_count(l, id) {return true}
	return stack_tab(l, id) == id && in_stack(l, id) && stack_successor(l, id) != INVALID_NODE
}

// Whether a stacked split lies under `id`, or is `id` itself.
@(private)
holds_stack :: proc(l: ^Layout, id: Node_Id) -> bool {
	s, is_split := l.nodes[id].(Split)
	return is_split && (s.stacked || holds_stack(l, s.first) || holds_stack(l, s.second))
}

// Whether `id` lies in a tab of a stack.
@(private)
in_stack :: proc(l: ^Layout, id: Node_Id) -> bool {
	for parent := parent_of(l, id); parent != INVALID_NODE; parent = parent_of(l, parent) {
		if s, ok := l.nodes[parent].(Split); ok && s.stacked {return true}
	}
	return false
}

// A pane of the place holding `target` outside the subtree at `id`, which stays where it is as that subtree
// leaves; INVALID_NODE when the place holds nothing else.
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
	case Split:
		if found := pane_outside(l, node.first, id); found != INVALID_NODE {return found}
		return pane_outside(l, node.second, id)
	}
	return INVALID_NODE
}

// Puts subtree `added`, outside the tree, into the place holding `target` as the tab at `index` of its
// order, and shows it there. A whole stack added so brings all its tabs.
@(private)
stack_place :: proc(l: ^Layout, target: Node_Id, index: int, added: Node_Id) -> Node_Id {
	count := stack_count(l, target)
	at := clamp(index, 0, count)
	anchor := stack_tab_at(l, target, min(at, count - 1))
	return node_join(l, anchor, added, .Horizontal, at < count, 0.5, stacked = true)
}

// Moves pane `node` into the place holding `target` as a tab of its own, at `index` among that place's
// other tabs, and shows it there. The place it leaves collapses as for move_pane, and a tab it empties
// gives its place the next tab. Focus follows a focused pane. A place in a linked slot changes in its
// window's tree, and the tiling must keep a pane to show.
@(require_results)
stack_join :: proc(l: ^Layout, node, target: Node_Id, index: int) -> (Node_Id, bool) {
	if node == target || int(node) >= len(l.nodes) || int(target) >= len(l.nodes) {return INVALID_NODE, false}
	pane, ok := l.nodes[node].(Pane)
	if _, vacant := l.nodes[target].(Vacant); !ok || vacant || link_root(l, target) != INVALID_NODE {
		return INVALID_NODE, false
	}
	if pane_last_shown(l, node) && float_root(l, target) != INVALID_NODE {return INVALID_NODE, false}
	keep := place_keeper(l, target, node)
	if keep == INVALID_NODE || reserve(&l.nodes, len(l.nodes) + 2) != nil {return INVALID_NODE, false}
	pane_settle(&pane)
	focused := l.focus == node
	if !remove(l, node) {return INVALID_NODE, false}
	added := stack_place(l, keep, index, allocate_node(l, pane))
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
// split collapses into its sibling, which takes the split's marks, and a place it leaves shows its next tab.
// Focus inside it stays. False for the root.
@(private)
subtree_detach :: proc(l: ^Layout, id: Node_Id) -> bool {
	parent := parent_of(l, id)
	if parent == INVALID_NODE {return false}
	branch := l.nodes[parent].(Split)
	if branch.stacked && !node_hidden(l, id) {
		successor := stack_successor(l, id)
		if successor != INVALID_NODE {node_set_hidden(l, successor, false)}
	}
	sibling := branch.first == id ? branch.second : branch.first
	node_replace(l, parent_of(l, parent), parent, sibling)
	if branch.linked {node_set_linked(l, sibling, true)}
	if branch.floating {node_set_float(l, sibling, true, branch.float)}
	if branch.hidden {node_set_hidden(l, sibling, true)}
	l.nodes[parent] = Vacant{}
	node_set_hidden(l, id, false)
	return true
}

// Moves `id`, a tab, a pane or a whole place, into the place holding `target` as the tab at `index` among
// that place's other tabs, and shows it there; a whole place brings all its tabs and still shows the one it
// showed. Nodes and arrangement stay, and so does focus. The place it leaves collapses as for move_pane.
// Only a node a tab could be moves: one holding no stack, or a whole place.
@(require_results)
tab_move :: proc(l: ^Layout, id, target: Node_Id, index: int) -> bool {
	if !subtree_movable(l, id, target) {return false}
	if s, is_split := l.nodes[id].(Split); is_split && !s.stacked && holds_stack(l, id) {return false}
	keep := place_keeper(l, target, id)
	if keep == INVALID_NODE || reserve(&l.nodes, len(l.nodes) + 1) != nil {return false}
	if stack_root(l, keep) != stack_root(l, id) {panes_changed(l)}
	if !subtree_detach(l, id) {return false}
	stack_place(l, keep, index, id)
	return true
}

// Moves `id`, a tab, a pane or a whole place, beside `target` as move_pane moves a pane, keeping its nodes,
// arrangement and focus. A tab holds no stack, so a node holding one stays out of every tab.
@(require_results)
subtree_move :: proc(l: ^Layout, id, target: Node_Id, direction: Direction) -> bool {
	if !subtree_movable(l, id, target) || (holds_stack(l, id) && in_stack(l, target)) {return false}
	if reserve(&l.nodes, len(l.nodes) + 1) != nil {return false}
	anchor := target
	// The split `id` leaves collapses into its sibling, which stands where it stood.
	if parent := parent_of(l, id); parent == target {
		branch := l.nodes[parent].(Split)
		anchor = branch.first == id ? branch.second : branch.first
	}
	if !subtree_detach(l, id) {return false}
	axis, before := direction_parts(direction)
	node_join(l, anchor, id, axis, before, 0.5)
	return true
}

// Moves pane `node` beside `target`, any node, such as the root of a place with tabs, on its `direction`
// side, as move_pane moves a pane beside a pane: a pane dropped on a place goes beside the whole place, out
// of its tab when it was in one. A pane leaving the split `target` itself goes beside the node that takes
// the split's place. Focus follows a focused pane; the tiling keeps a pane to show.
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
	if parent := parent_of(l, node); parent == target {
		branch := l.nodes[parent].(Split)
		anchor = branch.first == node ? branch.second : branch.first
	}
	pane_settle(&pane)
	focused := l.focus == node
	if !remove(l, node) {return INVALID_NODE, false}
	added := place_pane(l, anchor, pane, direction)
	if focused {l.focus = added}
	return added, true
}

// Moves pane `node`'s tab `delta` places along its place's order, where it shows; false past either end.
@(require_results)
stack_move :: proc(l: ^Layout, node: Node_Id, delta: int) -> bool {
	tab := stack_tab(l, node)
	index := stack_index(l, tab)
	to := index + delta
	if index < 0 || delta == 0 || to < 0 || to >= stack_count(l, tab) {return false}
	return tab_move(l, tab, stack_successor(l, tab), to)
}

// Adds a pane for `content` to the place holding `target` as a tab of its own, at `index` of its order,
// and shows it.
@(require_results)
stack_insert :: proc(
	l: ^Layout,
	target: Node_Id,
	index: int,
	content: Content,
) -> (
	Node_Id,
	runtime.Allocator_Error,
) {
	if int(target) >= len(l.nodes) {return INVALID_NODE, .Invalid_Argument}
	if _, vacant := l.nodes[target].(Vacant); vacant {return INVALID_NODE, .Invalid_Argument}
	if err := reserve(&l.nodes, len(l.nodes) + 2); err != nil {return INVALID_NODE, err}
	l.next_pane_order += 1
	added := allocate_node(l, Pane{content = content, order = l.next_pane_order})
	return stack_place(l, target, index, added), nil
}

// Takes pane `node` out of its place to the `direction` side of the whole place; a tab it empties gives the
// place its next tab.
@(require_results)
stack_leave :: proc(l: ^Layout, node: Node_Id, direction: Direction) -> (Node_Id, bool) {
	if int(node) >= len(l.nodes) {return INVALID_NODE, false}
	pane, ok := l.nodes[node].(Pane)
	if !ok || stack_count(l, node) < 2 {return INVALID_NODE, false}
	// Another tab, which stays in the place as the pane leaves.
	keep := stack_successor(l, stack_tab(l, node))
	if reserve(&l.nodes, len(l.nodes) + 2) != nil {return INVALID_NODE, false}
	pane_settle(&pane)
	focused := l.focus == node
	if !remove(l, node) {return INVALID_NODE, false}
	added := place_pane(l, stack_root(l, keep), pane, direction)
	if focused {l.focus = added}
	return added, true
}

// Moves pane `node` from another tree into the place holding `target` as a tab of its own, at `index` of its
// order, as transfer_pane moves one beside a pane. Reserve before detaching, so allocation failure leaves
// both trees untouched.
@(require_results)
transfer_to_stack :: proc(
	source, destination: ^Layout,
	node, target: Node_Id,
	index: int,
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
	// Content is a reference owned elsewhere, so it may appear once in a tree.
	if find_content(destination, pane.content) != INVALID_NODE {return INVALID_NODE, false}
	if reserve(&destination.nodes, len(destination.nodes) + 2) != nil {return INVALID_NODE, false}
	if !remove(source, node) {return INVALID_NODE, false}
	destination.next_pane_order += 1
	pane.order = destination.next_pane_order
	added := stack_place(destination, target, index, allocate_node(destination, pane))
	destination.focus = added
	return added, true
}

// Moves `id`, a tab, a pane or a whole place, from another tree into `destination`: into the place holding
// `target` as the tab at `index` when `join`, otherwise beside `target` toward `direction`. Its panes keep
// their arrangement and take new focus orders, and `destination` focuses the pane `id` would. A subtree
// leaves as subtree_leaving allows, and a tab holds no stack. Reserve before detaching, so allocation
// failure leaves both trees untouched. Returns the moved subtree's new root.
@(require_results)
transfer_subtree :: proc(
	source, destination: ^Layout,
	id, target: Node_Id,
	direction: Direction,
	index: int,
	join: bool,
) -> (
	Node_Id,
	bool,
) {
	if source == destination || int(target) >= len(destination.nodes) {return INVALID_NODE, false}
	focused, leaving := subtree_leaving(source, id)
	if !leaving {return INVALID_NODE, false}
	if _, vacant := destination.nodes[target].(Vacant); vacant {return INVALID_NODE, false}
	if link_root(destination, target) != INVALID_NODE {return INVALID_NODE, false}
	whole_place := false
	if s, is_split := source.nodes[id].(Split); is_split {whole_place = s.stacked}
	// A tab holds no stack: a subtree holding one joins a place only as a whole place, and goes beside a
	// pane only outside every tab.
	if holds_stack(source, id) && (join ? !whole_place : in_stack(destination, target)) {
		return INVALID_NODE, false
	}
	if subtree_clashes(source, id, destination) {return INVALID_NODE, false}
	if reserve(&destination.nodes, len(destination.nodes) + subtree_size(source, id) + 1) != nil {
		return INVALID_NODE, false
	}
	copied := node_copy(destination, source, id, true)
	node_set_hidden(destination, copied, false)
	subtree_take_out(source, id)
	if join {
		stack_place(destination, target, index, copied)
	} else {
		axis, before := direction_parts(direction)
		node_join(destination, target, copied, axis, before, 0.5)
	}
	destination.focus = find_content(destination, focused)
	return copied, true
}

// Takes `id`, a tab, a pane or a whole place, out of `source` into a tree of its own, as separate_pane does
// with one pane. Its panes keep their arrangement and focus orders, and the new tree focuses the pane `id`
// would. A subtree leaves as subtree_leaving allows. Allocation comes before detaching, so failure leaves
// `source` untouched.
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

// Whether `id`, a tab, a pane or a whole place, may leave `source` for another tree, and the content of the
// pane it takes focus with: the one focused in it, or the one it would focus. Its tree keeps a pane to show
// unless `id` is the whole tree, which empties it as the last pane's removal does, and nothing linked or
// floating leaves as a whole.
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

// Removes subtree `id`, which subtree_leaving let go, from `source` once copied elsewhere. A view showing
// a pane of it ends as a pane closing would end it; the whole tree leaves it empty.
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
	s, is_split := l.nodes[id].(Split)
	return is_split ? 1 + subtree_size(l, s.first) + subtree_size(l, s.second) : 1
}

// Whether a pane under `id` holds content `destination` already shows, as content may appear once in a
// tree.
@(private)
subtree_clashes :: proc(source: ^Layout, id: Node_Id, destination: ^Layout) -> bool {
	switch node in source.nodes[id] {
	case Vacant:
	case Pane:
		return find_content(destination, node.content) != INVALID_NODE
	case Split:
		return(
			subtree_clashes(source, node.first, destination) ||
			subtree_clashes(source, node.second, destination) \
		)
	}
	return false
}

// Gives every stack exactly one shown tab, the first marked shown or else its first, and shows every node
// that is not a tab of a stack, as a tree built outside this package may not.
@(private)
stacks_repair :: proc(l: ^Layout) {
	for _, i in l.nodes {
		id := Node_Id(i)
		if !node_hidden(l, id) {continue}
		parent := parent_of(l, id)
		if parent == INVALID_NODE {node_set_hidden(l, id, false); continue}
		if s, ok := l.nodes[parent].(Split); !ok || !s.stacked {node_set_hidden(l, id, false)}
	}
	for node, i in l.nodes {
		s, is_split := node.(Split)
		root := Node_Id(i)
		if !is_split || !s.stacked || stack_root(l, root) != root {continue}
		shown := stack_first_shown(l, root)
		if shown == INVALID_NODE {
			node_set_hidden(l, stack_tab_at(l, root, 0), false)
			continue
		}
		for tab in 0 ..< stack_count(l, root) {
			if other := stack_tab_at(l, root, tab); other != shown {node_set_hidden(l, other, true)}
		}
	}
}
