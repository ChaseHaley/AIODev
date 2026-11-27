package layout

import "base:runtime"

// A stack is a run of stacked splits whose panes share one place in the tree and show one at a time, as the
// tabs of a pane header (D-110). Its panes are ordinary panes, so every walk over a tab finds them all. All
// but the one shown are hidden: they keep running, take no space and never hold focus. A stack holds only
// panes, and only its root may carry a linked or floating mark, so a split beside any of its panes goes
// beside the whole stack (node_wrap). A pane alone is a stack of one whose root is the pane itself.

// The node standing for the stack holding `id`: its topmost stacked split, or the pane itself when alone.
stack_root :: proc(l: ^Layout, id: Node_Id) -> Node_Id {
	if int(id) >= len(l.nodes) {return INVALID_NODE}
	top := id
	for parent := parent_of(l, top); parent != INVALID_NODE; parent = parent_of(l, parent) {
		if s, ok := l.nodes[parent].(Split); !ok || !s.stacked {break}
		top = parent
	}
	return top
}

// How many panes share the stack holding pane `id`.
stack_count :: proc(l: ^Layout, id: Node_Id) -> int {
	return stack_panes(l, id, nil)
}

// Writes the panes of the stack holding pane `id` to `out` in tab order, as many as `out` holds, and counts
// them all.
stack_panes :: proc(l: ^Layout, id: Node_Id, out: []Node_Id) -> int {
	count := 0
	if root := stack_root(l, id); root != INVALID_NODE {stack_collect(l, root, out, &count)}
	return count
}

@(private)
stack_collect :: proc(l: ^Layout, id: Node_Id, out: []Node_Id, count: ^int) {
	switch node in l.nodes[id] {
	case Vacant:
	case Pane:
		if count^ < len(out) {out[count^] = id}
		count^ += 1
	case Split:
		if !node.stacked {return}
		stack_collect(l, node.first, out, count)
		stack_collect(l, node.second, out, count)
	}
}

// Where pane `node` stands in its stack's tab order, or -1 for a node that is not a pane.
stack_index :: proc(l: ^Layout, node: Node_Id) -> int {
	if int(node) >= len(l.nodes) {return -1}
	if _, is_pane := l.nodes[node].(Pane); !is_pane {return -1}
	before := 0
	return stack_before(l, stack_root(l, node), node, &before) ? before : -1
}

// Counts the panes ahead of `node` under `id`; true once it is found.
@(private)
stack_before :: proc(l: ^Layout, id, node: Node_Id, before: ^int) -> bool {
	switch n in l.nodes[id] {
	case Vacant:
	case Pane:
		if id == node {return true}
		before^ += 1
	case Split:
		if !n.stacked {return false}
		return stack_before(l, n.first, node, before) || stack_before(l, n.second, node, before)
	}
	return false
}

// The pane at `index` in the tab order of the stack holding pane `id`, or INVALID_NODE.
stack_pane_at :: proc(l: ^Layout, id: Node_Id, index: int) -> Node_Id {
	if index < 0 {return INVALID_NODE}
	root := stack_root(l, id)
	if root == INVALID_NODE {return INVALID_NODE}
	remaining := index
	return stack_nth(l, root, &remaining)
}

@(private)
stack_nth :: proc(l: ^Layout, id: Node_Id, remaining: ^int) -> Node_Id {
	switch n in l.nodes[id] {
	case Vacant:
	case Pane:
		if remaining^ == 0 {return id}
		remaining^ -= 1
	case Split:
		if !n.stacked {return INVALID_NODE}
		if found := stack_nth(l, n.first, remaining); found != INVALID_NODE {return found}
		return stack_nth(l, n.second, remaining)
	}
	return INVALID_NODE
}

// The pane the stack holding pane `id` shows.
stack_shown :: proc(l: ^Layout, id: Node_Id) -> Node_Id {
	return pane_first(l, stack_root(l, id))
}

// Whether pane `node` waits behind another pane of its stack.
pane_hidden :: proc(l: ^Layout, node: Node_Id) -> bool {
	if int(node) >= len(l.nodes) {return false}
	pane, is_pane := l.nodes[node].(Pane)
	return is_pane && pane.hidden
}

// The pane its stack shows once pane `node` leaves: the one after it, or before it when it is last.
// INVALID_NODE when it is alone.
stack_successor :: proc(l: ^Layout, node: Node_Id) -> Node_Id {
	index := stack_index(l, node)
	if index < 0 {return INVALID_NODE}
	if next := stack_pane_at(l, node, index + 1); next != INVALID_NODE {return next}
	return stack_pane_at(l, node, index - 1)
}

// Hides `from` behind `to`, which its stack shows now, and hands focus and every record of the shown pane
// over to it.
@(private)
stack_hand_over :: proc(l: ^Layout, from, to: Node_Id) {
	if pane, ok := &l.nodes[from].(Pane); ok {pane.hidden = true}
	if pane, ok := &l.nodes[to].(Pane); ok {pane.hidden = false}
	if l.focus == from {l.focus = to}
	if l.tiled_focus == from {l.tiled_focus = to}
	if floating, ok := node_float(l, float_root(l, to)); ok && floating.focus == from {floating.focus = to}
}

// Brings hidden pane `node` to the front of its stack; false when it already shows.
stack_show :: proc(l: ^Layout, node: Node_Id) -> bool {
	if !pane_hidden(l, node) {return false}
	if shown := stack_shown(l, node); shown != INVALID_NODE {
		stack_hand_over(l, shown, node)
	} else if pane, ok := &l.nodes[node].(Pane); ok {
		pane.hidden = false
	}
	return true
}

// Whether `node` is the one pane the tiling shows, which it must keep: no other pane of its stack would show
// in its place.
@(private)
pane_last_shown :: proc(l: ^Layout, node: Node_Id) -> bool {
	return pane_tiled(l, node) && shown_count(l, l.root) <= 1 && stack_successor(l, node) == INVALID_NODE
}

// Puts `pane` into the stack holding pane `target`, at `index` of its tab order, and shows it there.
@(private)
stack_place :: proc(l: ^Layout, target: Node_Id, index: int, pane: Pane) -> Node_Id {
	count := stack_count(l, target)
	at := clamp(index, 0, count)
	anchor := stack_pane_at(l, target, min(at, count - 1))
	return node_wrap(l, anchor, pane, .Horizontal, at < count, 0.5, stacked = true)
}

// Moves pane `node` into the stack holding pane `target`, to `index` among that stack's other panes, and
// shows it there. The place it leaves collapses as for move_pane, and a stack it leaves shows its next pane;
// within its own stack it only changes places. Focus follows a focused pane. A stack in a linked slot changes
// in its window's tree, and the tiling must keep a pane to show.
@(require_results)
stack_join :: proc(l: ^Layout, node, target: Node_Id, index: int) -> (Node_Id, bool) {
	if node == target || int(node) >= len(l.nodes) || int(target) >= len(l.nodes) {return INVALID_NODE, false}
	pane, ok := l.nodes[node].(Pane)
	_, target_ok := l.nodes[target].(Pane)
	if !ok || !target_ok || link_root(l, target) != INVALID_NODE {return INVALID_NODE, false}
	if pane_last_shown(l, node) && float_root(l, target) != INVALID_NODE {return INVALID_NODE, false}
	if reserve(&l.nodes, len(l.nodes) + 2) != nil {return INVALID_NODE, false}
	pane_settle(&pane)
	focused := l.focus == node
	if !remove(l, node) {return INVALID_NODE, false}
	added := stack_place(l, target, index, pane)
	if focused {l.focus = added}
	return added, true
}

// Moves pane `node` `delta` places along its stack's tab order, where it shows; false past either end.
@(require_results)
stack_move :: proc(l: ^Layout, node: Node_Id, delta: int) -> (Node_Id, bool) {
	index := stack_index(l, node)
	to := index + delta
	if index < 0 || delta == 0 || to < 0 || to >= stack_count(l, node) {return INVALID_NODE, false}
	return stack_join(l, node, stack_successor(l, node), to)
}

// Adds a pane for `content` to the stack holding pane `target`, at `index` of its tab order, and shows it.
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
	if _, is_pane := l.nodes[target].(Pane); !is_pane {return INVALID_NODE, .Invalid_Argument}
	if err := reserve(&l.nodes, len(l.nodes) + 2); err != nil {return INVALID_NODE, err}
	l.next_pane_order += 1
	return stack_place(l, target, index, Pane{content = content, order = l.next_pane_order}), nil
}

// Takes pane `node` out of its stack to the `direction` side of the stack, which shows its next pane.
@(require_results)
stack_leave :: proc(l: ^Layout, node: Node_Id, direction: Direction) -> (Node_Id, bool) {
	successor := stack_successor(l, node)
	if successor == INVALID_NODE {return INVALID_NODE, false}
	return move_pane(l, node, successor, direction)
}

// Moves pane `node` from another tree into the stack holding pane `target`, at `index` of its tab order, as
// transfer_pane moves one beside a pane. Reserve before detaching, so allocation failure leaves both trees
// untouched.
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
	if _, target_ok := destination.nodes[target].(Pane); !target_ok {return INVALID_NODE, false}
	if link_root(destination, target) != INVALID_NODE {return INVALID_NODE, false}
	// Content is a reference owned elsewhere, so it may appear once in a tree.
	if find_content(destination, pane.content) != INVALID_NODE {return INVALID_NODE, false}
	if reserve(&destination.nodes, len(destination.nodes) + 2) != nil {return INVALID_NODE, false}
	if !remove(source, node) {return INVALID_NODE, false}
	destination.next_pane_order += 1
	pane.order = destination.next_pane_order
	added := stack_place(destination, target, index, pane)
	destination.focus = added
	return added, true
}

// Gives every stack exactly one shown pane, the first marked shown or else its first, and shows every pane
// outside a stack, as a tree built outside this package may not.
@(private)
stacks_repair :: proc(l: ^Layout) {
	for node, i in l.nodes {
		pane, is_pane := node.(Pane)
		if !is_pane {continue}
		id := Node_Id(i)
		hide := false
		if stack_root(l, id) != id {
			shown := stack_shown(l, id)
			hide = shown == INVALID_NODE ? stack_pane_at(l, id, 0) != id : shown != id
		}
		if hide != pane.hidden {
			if repaired, ok := &l.nodes[i].(Pane); ok {repaired.hidden = hide}
		}
	}
}
