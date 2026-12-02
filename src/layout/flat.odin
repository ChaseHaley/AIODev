package layout

import "base:runtime"
import "core:math"

// Copies, saved layouts and other trees built outside this package go through the procedures here, which
// keep the node representation, focus order, stacking and detached-group invariants inside the package.

// An exact copy of `l` in `allocator`, with room to add a pane without growing. A trial changes a copy to
// measure a change without making it.
@(require_results)
clone :: proc(l: ^Layout, allocator := context.allocator) -> (Layout, runtime.Allocator_Error) {
	copied := l^
	nodes, err := make([dynamic]Node, len(l.nodes), len(l.nodes) + 3, allocator)
	if err != nil {return {}, err}
	copy(nodes[:], l.nodes[:])
	copied.nodes = nodes
	return copied, nil
}

// One node of a tree flattened root first: a split or place comes before its child subtrees and names them
// by index (`first` and `second` for a Split, `first` for a Place), so the first pane under any node is the
// first pane at or after it. `linked` and `floating` mark the root of a linked slot or a floating group.
// A `place` node wraps one or more tabs (a `stacked` split tree for 2+ tabs, or one tab directly for a
// 1-tab group); `hidden` tabs wait behind the one their place shows.
Flat_Node :: struct {
	split:         bool,
	place:         bool,
	axis:          Axis,
	ratio:         f32,
	first, second: int,
	content:       Content,
	linked:        bool,
	floating:      bool,
	float:         Float,
	stacked:       bool,
	hidden:        bool,
	// A place the user made from a lone pane, which never ungroups by itself.
	kept:          bool,
}

// Appends the tree in flat form and returns the index of its focused pane, 0 when focus is elsewhere.
// False for a tree that has lost its shape.
@(require_results)
flatten :: proc(l: ^Layout, out: ^[dynamic]Flat_Node) -> (focus: int, ok: bool) {
	ok = flatten_node(l, l.root, out, &focus) >= 0
	return
}

@(private)
flatten_node :: proc(l: ^Layout, id: Node_Id, out: ^[dynamic]Flat_Node, focus: ^int) -> int {
	if int(id) >= len(l.nodes) {return -1}
	index := len(out)
	switch node in l.nodes[id] {
	case Vacant:
		return -1
	case Pane:
		flat := Flat_Node {
			content  = node.content,
			linked   = node.linked,
			floating = node.floating,
			float    = node.float,
			hidden   = node.hidden,
		}
		append(out, flat)
		if id == l.focus {focus^ = index}
	case Place:
		flat := Flat_Node {
			place    = true,
			linked   = node.linked,
			floating = node.floating,
			float    = node.float,
			hidden   = node.hidden,
			kept     = node.kept,
		}
		append(out, flat)
		child := flatten_node(l, node.child, out, focus)
		if child < 0 {return -1}
		out[index].first = child
	case Split:
		flat := Flat_Node {
			split    = true,
			axis     = node.axis,
			ratio    = node.ratio,
			linked   = node.linked,
			floating = node.floating,
			float    = node.float,
			stacked  = node.stacked,
			hidden   = node.hidden,
		}
		append(out, flat)
		first := flatten_node(l, node.first, out, focus)
		second := flatten_node(l, node.second, out, focus)
		if first < 0 || second < 0 {return -1}
		out[index].first, out[index].second = first, second
	}
	return index
}

// Rebuilds `l` from flat nodes; node i of the tree is flat node i, so the caller can find each pane again.
// Legacy bare `stacked` split runs (saved before explicit Place nodes existed) are wrapped in Place nodes
// appended after the flat nodes so every restored node keeps its saved index. Places may nest arbitrarily
// inside tabs (D-116).
@(require_results)
unflatten :: proc(
	l: ^Layout,
	flat: []Flat_Node,
	focus: int,
	linkable: bit_set[Content_Kind],
	allocator := context.allocator,
) -> bool {
	count := len(flat)
	if count == 0 {return false}
	visited, visited_error := make([]bool, count, context.temp_allocator)
	if visited_error != nil {return false}
	nodes, nodes_error := make([dynamic]Node, count, count + 8, allocator)
	if nodes_error != nil {return false}
	l^ = {nodes = nodes}
	if !unflatten_node(l, flat, 0, visited, linkable, false, false, false) {
		destroy(l)
		return false
	}
	for reached in visited {if !reached {destroy(l); return false}}
	l.root = 0
	focused := focus
	if focused < 0 || focused >= count || flat[focused].split || flat[focused].place {
		for node, i in flat {if !node.split && !node.place {focused = i; break}}
	}
	l.focus = Node_Id(focused)
	stacks_wrap_legacy(l)
	stacks_repair(l)
	stack_show(l, l.focus)
	float_stack_restore(l)
	links_repair(l)
	return true
}

@(private, require_results)
unflatten_node :: proc(
	l: ^Layout,
	flat: []Flat_Node,
	index: int,
	visited: []bool,
	linkable: bit_set[Content_Kind],
	in_slot, in_float, in_stack: bool,
) -> bool {
	if index < 0 || index >= len(flat) || visited[index] {return false}
	visited[index] = true
	node := flat[index]
	// A pane or node inside a linked or floating group, or inside a Place, cannot introduce another detached
	// linked/floating group.
	nested := in_slot || in_float || in_stack
	if node.place {
		if node.split {return false}
		floating := node.floating && !nested && !node.linked
		linked := node.linked && !nested && !floating
		nested_slot, nested_float := in_slot || linked, in_float || floating
		if !unflatten_node(l, flat, node.first, visited, linkable, nested_slot, nested_float, true) {
			return false
		}
		if linked {linked = contents_in(l, Node_Id(node.first), linkable)}
		l.next_place_id += 1
		l.nodes[index] = Place {
			id       = l.next_place_id,
			child    = Node_Id(node.first),
			linked   = linked,
			floating = floating,
			float    = floating ? float_import(node.float) : {},
			hidden   = node.hidden,
			kept     = node.kept,
		}
		return true
	}
	if !node.split {
		if node.content.kind > max(Content_Kind) {return false}
		l.next_pane_order += 1
		floating := node.floating && !nested && !node.linked
		linked := node.linked && !nested && node.content.kind in linkable
		l.nodes[index] = Pane {
			content  = node.content,
			order    = l.next_pane_order,
			linked   = linked,
			floating = floating,
			float    = floating ? float_import(node.float) : {},
			hidden   = node.hidden,
		}
		return true
	}
	if node.axis != .Horizontal && node.axis != .Vertical {return false}
	if math.is_nan(node.ratio) {return false}
	floating := node.floating && !nested && !node.linked
	linked := node.linked && !nested && !floating
	nested_slot, nested_float := in_slot || linked, in_float || floating
	stack := in_stack || node.stacked
	if !unflatten_node(l, flat, node.first, visited, linkable, nested_slot, nested_float, stack) ||
	   !unflatten_node(l, flat, node.second, visited, linkable, nested_slot, nested_float, stack) {
		return false
	}
	if linked {
		linked = contents_in(l, Node_Id(node.first), linkable) && contents_in(l, Node_Id(node.second), linkable)
	}
	l.nodes[index] = Split {
		axis     = node.axis,
		ratio    = split_share_clamp(node.ratio),
		first    = Node_Id(node.first),
		second   = Node_Id(node.second),
		linked   = linked,
		floating = floating,
		float    = floating ? float_import(node.float) : {},
		stacked  = node.stacked,
		hidden   = node.hidden && !node.stacked,
	}
	return true
}

// Wraps any bare `Split{stacked = true}` whose parent is not already a Place or stacked Split into a Place
// node appended at the end of `l.nodes`, so pre-D-116 saved layouts restore cleanly with node indices intact.
@(private)
stacks_wrap_legacy :: proc(l: ^Layout) {
	original := len(l.nodes)
	for i in 0 ..< original {
		s, is_split := l.nodes[i].(Split)
		if !is_split || !s.stacked {continue}
		id := Node_Id(i)
		parent := parent_of(l, id)
		if parent != INVALID_NODE {
			if _, is_p := l.nodes[parent].(Place); is_p {continue}
			if ps, is_ps := l.nodes[parent].(Split); is_ps && ps.stacked {continue}
		}
		frame: Float
		floating, was_floating := node_float(l, id)
		if was_floating {frame = floating^; node_set_float(l, id, false)}
		linked := node_linked(l, id)
		if linked {node_set_linked(l, id, false)}
		l.next_place_id += 1
		place := allocate_node(
			l,
			Place {
				id       = l.next_place_id,
				child    = id,
				linked   = linked,
				floating = was_floating,
				float    = frame,
			},
		)
		node_replace(l, parent, id, place)
	}
}

@(private)
float_import :: proc(saved: Float) -> Float {
	return {bounds = float_bounds_clamp(saved.bounds), stack = saved.stack, minimized = saved.minimized}
}

@(private)
contents_in :: proc(l: ^Layout, id: Node_Id, allowed: bit_set[Content_Kind]) -> bool {
	switch node in l.nodes[id] {
	case Vacant:
		return false
	case Pane:
		return node.content.kind in allowed
	case Place:
		return contents_in(l, node.child, allowed)
	case Split:
		return contents_in(l, node.first, allowed) && contents_in(l, node.second, allowed)
	}
	return false
}
