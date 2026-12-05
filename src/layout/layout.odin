package layout

import "base:runtime"
import "core:math"

Content_Kind :: enum u8 {
	Terminal,
	Settings,
	Markdown,
	Changes,
	Web,
	Neovim,
}

// A reference to content owned elsewhere; panes display content, they never own it.
Content :: struct {
	kind: Content_Kind,
	id:   u32,
}

// The key a content's kind and id make, for places that identify content by one number.
@(require_results)
content_key :: proc(content: Content) -> u64 {
	return u64(content.kind) << 32 | u64(content.id)
}

// The content a key names; the caret's owner adds its own top bit, which this drops.
@(require_results)
content_from_key :: proc(key: u64) -> Content {
	return {kind = Content_Kind(key >> 32 & 0xff), id = u32(key)}
}

Axis :: enum u8 {
	Horizontal,
	Vertical,
}

Node_Id :: distinct u32

INVALID_NODE :: Node_Id(max(u32))
Direction :: enum {
	Left,
	Right,
	Up,
	Down,
}

// Either side of a split takes at least SPLIT_SHARE_MIN of it and at most SPLIT_SHARE_MAX. Every ratio a
// split holds stays in this range, whether a new split, a resize, a balance or a saved layout set it, and
// every share a command accepts is in it too.
SPLIT_SHARE_MIN :: f32(0.05)
SPLIT_SHARE_MAX :: f32(0.95)

@(require_results)
split_share_clamp :: proc(share: f32) -> f32 {
	return clamp(share, SPLIT_SHARE_MIN, SPLIT_SHARE_MAX)
}

// The axis a direction runs along, and whether it points before what it is beside: left of or above it.
@(require_results)
direction_parts :: proc(direction: Direction) -> (axis: Axis, before: bool) {
	switch direction {
	case .Left:
		return .Horizontal, true
	case .Right:
		return .Horizontal, false
	case .Up:
		return .Vertical, true
	case .Down:
		return .Vertical, false
	}
	return .Horizontal, false
}

// The direction a side placed `before` or after along `axis` points; the inverse of direction_parts.
@(private, require_results)
direction_of :: proc(axis: Axis, before: bool) -> Direction {
	if axis == .Horizontal {return before ? .Left : .Right}
	return before ? .Up : .Down
}

// The side a split the app places on its own opens toward beside a pane at `r`: below a pane taller than
// it is wide, else to its right, so the split halves the pane's longer side (D-109). Any uniform scale of
// `r`, such as a DPI's, gives the same side.
@(require_results)
auto_direction :: proc(r: Rect) -> Direction {
	return r.height > r.width ? .Down : .Right
}

Vacant :: struct {}

Divider :: struct {
	node:       Node_Id,
	axis:       Axis,
	area, rect: Rect,
}

// A bar the pointer can grab beside a layout's own dividers, such as an edge of the surrounding chrome.
Edge :: struct {
	axis: Axis,
	rect: Rect,
}

Pane :: struct {
	content:  Content,
	order:    u64,
	// Shown in its own window. The pane keeps its slot and takes no space here; see set_linked.
	linked:   bool,
	// Drawn above the tiled panes at its own rectangle. It too keeps its slot and takes no space;
	// see floats.odin.
	floating: bool,
	float:    Float,
	// A tab of a stack, alone in it, behind the tab its stack shows: it keeps running and takes no space.
	// See stacks.odin.
	hidden:   bool,
}

Split :: struct {
	axis:          Axis,
	ratio:         f32,
	first, second: Node_Id,
	// Shown in its own window with every pane under it, which are not marked themselves; see links.odin.
	linked:        bool,
	// Drawn as one floating pane group with every pane under it; see floats.odin.
	floating:      bool,
	float:         Float,
	// Part of a stack: its sides are tabs, or more of the stack, sharing one place and showing one at a
	// time; its axis and ratio mean nothing. See stacks.odin.
	stacked:       bool,
	// The root of a tab of a stack, holding several panes, behind the tab its stack shows.
	hidden:        bool,
	// The root of a tab: the order of the pane last focused in it, which it focuses when it shows again.
	tab_focus:     u64,
}

// A container holding one or more tabs in one place under a tab strip (D-112, D-116). Its `child` is either
// one tab (a Pane, a Split, or a nested Place) for a 1-tab group, or a tree of `Split{stacked = true}` nodes
// whose non-stacked children are the tabs. Only a Place's root carries a linked or floating mark when at top
// level; a nested Place inside an outer tab may carry `hidden` and `tab_focus` as that tab's root.
Place :: struct {
	id:        u64,
	child:     Node_Id,
	linked:    bool,
	floating:  bool,
	float:     Float,
	hidden:    bool,
	tab_focus: u64,
	// The user grouped a lone pane into this place, so it never ungroups by itself (WORK-712).
	kept:      bool,
}

Node :: union {
	Vacant,
	Pane,
	Split,
	Place,
}

Rect :: struct {
	x, y, width, height: f32,
}

Pane_Rect :: struct {
	node:     Node_Id,
	content:  Content,
	rect:     Rect,
	order:    u64,
	// Drawn in its float's frame. A floating pane a fill shows alone is placed as a tiled pane.
	floating: bool,
	// The floating group the pane is in (its Float.id), zero for a tiled pane: panes in the same group,
	// or all tiled panes, share one container.
	group:    u64,
}

@(private)
Partition :: struct {
	available:          f32,
	first, second, bar: Rect,
}

Layout :: struct {
	nodes:            [dynamic]Node,
	root, focus:      Node_Id,
	next_pane_order:  u64,
	// The tab's view, kept while other tabs show; see Pane_View. The tiling's zoom is `zoom`; a floating
	// group's is its Float.zoom. When `zoom == .Place`, `zoom_place` anchors the zoom to that Place.id while
	// focus stays inside it (D-116); zero follows the focused pane's closest place.
	fill:             Pane_Fill,
	zoom:             Pane_Zoom,
	zoom_place:       u64,
	// The floating group (its Float.id) the fill was chosen in, whose focused pane it shows alone; zero
	// when it shows the tiled pane. See fill_floating.
	fill_float:       u64,
	// See panes_changed; `panes_event` is the last change it recorded.
	panes_changed:    bool,
	panes_event:      Pane_View_Event,
	// The tiled pane focus returns to when a floating pane gives it up; see focus_set.
	tiled_focus:      Node_Id,
	next_float_stack: u64,
	next_float_id:    u64,
	next_place_id:    u64,
}

init :: proc(
	l: ^Layout,
	content: Content,
	allocator := context.allocator,
) -> runtime.Allocator_Error {
	l.nodes = make([dynamic]Node, allocator)
	_, err := append(&l.nodes, Pane{content = content, order = 1})
	l.root, l.focus = 0, 0
	l.next_pane_order = 1
	return err
}

destroy :: proc(l: ^Layout) {
	delete(l.nodes)
	l^ = {}
}

@(private)
allocate_node :: proc(l: ^Layout, value: Node) -> Node_Id {
	for node, i in l.nodes {
		if _, vacant := node.(Vacant); vacant {
			l.nodes[i] = value
			return Node_Id(i)
		}
	}
	id := Node_Id(len(l.nodes))
	append(&l.nodes, value)
	return id
}

parent_of :: proc(l: ^Layout, child: Node_Id) -> Node_Id {
	for node, i in l.nodes {
		#partial switch n in node {
		case Split:
			if n.first == child || n.second == child {return Node_Id(i)}
		case Place:
			if n.child == child {return Node_Id(i)}
		}
	}
	return INVALID_NODE
}

// Hangs `replacement` where `child` hung from `parent`, or makes it the root when `child` had no parent.
@(private)
node_replace :: proc(l: ^Layout, parent, child, replacement: Node_Id) {
	if parent == INVALID_NODE {
		l.root = replacement
		return
	}
	#partial switch &n in l.nodes[parent] {
	case Split:
		if n.first == child {n.first = replacement} else {n.second = replacement}
	case Place:
		n.child = replacement
	}
}

@(require_results)
split :: proc(
	l: ^Layout,
	node: Node_Id,
	axis: Axis,
	ratio: f32,
	content: Content,
) -> (
	Node_Id,
	runtime.Allocator_Error,
) {
	assert(int(node) < len(l.nodes))
	_, is_pane := l.nodes[node].(Pane)
	assert(is_pane, "only panes can be split")
	return wrap(l, node, axis, false, split_share_clamp(ratio), content)
}

// Places a new pane beside `node`, which may be a pane or a whole split, taking `share` of the
// space they then divide; `before` puts it left of or above the node. Reopening a closed pane uses
// this to return it beside the panes it was split from. With `join_slot` the pane joins the slot
// `node` is in, even when `node` is the slot itself.
@(require_results)
insert_beside :: proc(
	l: ^Layout,
	node: Node_Id,
	axis: Axis,
	before: bool,
	share: f32,
	content: Content,
	join_slot := false,
) -> (
	Node_Id,
	runtime.Allocator_Error,
) {
	if int(node) >= len(l.nodes) {return INVALID_NODE, .Invalid_Argument}
	if _, vacant := l.nodes[node].(Vacant); vacant {return INVALID_NODE, .Invalid_Argument}
	return wrap(l, node, axis, before, beside_ratio(share, before), content, join_slot)
}

// The ratio of a split that gives `share` to a new side placed before or after the other; a split's ratio
// is its first side's share.
@(private)
beside_ratio :: proc(share: f32, before: bool) -> f32 {
	part := split_share_clamp(share)
	return split_share_clamp(before ? part : 1 - part)
}

// Where a pane sits against the rest of its parent split: the sibling node, the split's axis,
// whether the pane comes first, and the pane's share. False for a lone root pane.
placement :: proc(
	l: ^Layout,
	node: Node_Id,
) -> (
	sibling: Node_Id,
	axis: Axis,
	before: bool,
	share: f32,
	ok: bool,
) {
	parent := parent_of(l, node)
	if parent == INVALID_NODE {return}
	s, is_split := l.nodes[parent].(Split)
	if !is_split || s.stacked {return}
	before = s.first == node
	sibling = before ? s.second : s.first
	share = before ? s.ratio : 1 - s.ratio
	return sibling, s.axis, before, share, true
}

// Sets the pane's share, rather than the split's first side's share.
@(require_results)
set_ratio :: proc(l: ^Layout, node: Node_Id, share: f32) -> bool {
	parent := parent_of(l, node)
	if parent == INVALID_NODE {return false}
	s, is_split := l.nodes[parent].(Split)
	if !is_split || s.stacked {return false}
	s.ratio = s.first == node ? split_share_clamp(share) : 1 - split_share_clamp(share)
	l.nodes[parent] = s
	return true
}

// The content shown by the pane at `node`; false when `node` is out of range or not a pane.
pane_content :: proc(l: ^Layout, node: Node_Id) -> (Content, bool) {
	if int(node) >= len(l.nodes) {return {}, false}
	pane, is_pane := l.nodes[node].(Pane)
	return pane.content, is_pane
}

// The content of the focused pane; false when nothing holds focus.
focused_content :: proc(l: ^Layout) -> (Content, bool) {
	return pane_content(l, l.focus)
}

// Appends the content of every pane under `node`, first to second.
contents :: proc(l: ^Layout, node: Node_Id, out: ^[dynamic]Content) {
	if int(node) >= len(l.nodes) {return}
	switch n in l.nodes[node] {
	case Vacant:
	case Pane:
		append(out, n.content)
	case Split:
		contents(l, n.first, out)
		contents(l, n.second, out)
	case Place:
		contents(l, n.child, out)
	}
}

// The first pane under `id` other than `not`, or INVALID_NODE.
@(require_results)
pane_other :: proc(l: ^Layout, id, not: Node_Id) -> Node_Id {
	if int(id) >= len(l.nodes) {return INVALID_NODE}
	switch n in l.nodes[id] {
	case Vacant:
	case Pane:
		if id != not {return id}
	case Split:
		if found := pane_other(l, n.first, not); found != INVALID_NODE {return found}
		return pane_other(l, n.second, not)
	case Place:
		return pane_other(l, n.child, not)
	}
	return INVALID_NODE
}

// The smallest node whose panes are exactly `group`, in any order, or INVALID_NODE.
find_group :: proc(l: ^Layout, group: []Content) -> Node_Id {
	if len(group) == 0 || l.root == INVALID_NODE || int(l.root) >= len(l.nodes) {return INVALID_NODE}
	found := INVALID_NODE
	group_match(l, l.root, group, &found)
	return found
}

// Counts the panes under `node` when all of them are in `group`, or -1; the first node whose count
// equals the group's size is the deepest such node.
@(private)
group_match :: proc(l: ^Layout, node: Node_Id, group: []Content, found: ^Node_Id) -> int {
	count := -1
	switch n in l.nodes[node] {
	case Vacant:
	case Pane:
		for content in group {if content == n.content {count = 1; break}}
	case Split:
		first := group_match(l, n.first, group, found)
		second := group_match(l, n.second, group, found)
		if first >= 0 && second >= 0 {count = first + second}
	case Place:
		count = group_match(l, n.child, group, found)
	}
	if count == len(group) && found^ == INVALID_NODE {found^ = node}
	return count
}

// Adds a new pane for `content` beside `node`; `ratio` is the first side's share.
@(private, require_results)
wrap :: proc(
	l: ^Layout,
	node: Node_Id,
	axis: Axis,
	before: bool,
	ratio: f32,
	content: Content,
	join_slot := false,
) -> (
	Node_Id,
	runtime.Allocator_Error,
) {
	if err := reserve(&l.nodes, len(l.nodes) + 2); err != nil {return INVALID_NODE, err}
	l.next_pane_order += 1
	pane := Pane{content = content, order = l.next_pane_order}
	added := node_wrap(l, node, pane, axis, before, ratio, join_slot)
	return added, nil
}

// Puts a split where `node` is, holding `node` and `pane` side by side along `axis`, the pane first when
// `before`; `ratio` is the first side's share. A floating group's frame moves from `node` to the split, so
// the group keeps every pane under it; with `join_slot`, a slot's link mark moves the same way. Allocates
// two nodes, which the caller has reserved or just freed. With `stacked` the pane joins the stack of tab
// `node` as a tab beside it, and shows there.
@(private)
node_wrap :: proc(
	l: ^Layout,
	node: Node_Id,
	pane: Pane,
	axis: Axis,
	before: bool,
	ratio: f32,
	join_slot := false,
	stacked := false,
) -> Node_Id {
	added := pane
	added.hidden = false
	return node_join(l, node, allocate_node(l, added), axis, before, ratio, join_slot, stacked)
}

// Puts a split where `anchor` is, holding `anchor` and `added`, a subtree outside the tree, side by side
// along `axis`, `added` first when `before`, as node_wrap does with a new pane. A split inside a tab stays
// in that tab, which the split now roots. With `stacked`, `added` joins the stack of tab `anchor` beside it
// and shows; a whole stack added so joins its tabs to that stack.
@(private)
node_join :: proc(
	l: ^Layout,
	anchor, added: Node_Id,
	axis: Axis,
	before: bool,
	ratio: f32,
	join_slot := false,
	stacked := false,
) -> Node_Id {
	// Before the new split exists: it also holds `anchor`, and a vacant node can put it first in the scan.
	parent := parent_of(l, anchor)
	shown := stacked ? stack_shown_tab(l, anchor) : INVALID_NODE
	// A floating group gaining a pane changes nothing the tiling shows, so the tiling keeps its zoom and
	// fill. Each container's view takes the change where the table says: most end, so the new pane shows,
	// as does a fill showing one of the group's panes alone, but a Zoom of the place the pane joins stays. A
	// stack gaining a tab still shows one tab in its place, so every view stays.
	if !stacked {
		group_root := float_root(l, anchor)
		group, in_float := node_float(l, group_root)
		event := pane_view_join_event(l, anchor)
		if in_float {
			view_event(l, .None, event, group)
			if float_root(l, fill_floating(l)) == group_root {panes_changed(l)}
		} else {
			panes_changed(l, event)
		}
	}
	first, second := anchor, added
	if before {first, second = added, anchor}
	branch := allocate_node(
		l,
		Split{axis = axis, ratio = ratio, first = first, second = second, stacked = stacked},
	)
	node_marks_move(l, anchor, branch, linked = join_slot || stacked, hidden = !stacked)
	node_replace(l, parent, anchor, branch)
	if shown != INVALID_NODE {stack_hand_over(l, shown, added)}
	return added
}

// Places a moved pane beside `target`, taking half the space they then divide.
@(private)
place_pane :: proc(
	l: ^Layout,
	target: Node_Id,
	pane: Pane,
	direction: Direction,
	join_slot := false,
) -> Node_Id {
	axis, before := direction_parts(direction)
	return node_wrap(l, target, pane, axis, before, 0.5, join_slot)
}

// Splits the pane at `node`; the new pane takes `ratio` on the `direction` side. With `join_slot` the new
// pane joins the slot `node` is in, even when `node` is the slot itself.
@(require_results)
split_direction :: proc(
	l: ^Layout,
	node: Node_Id,
	direction: Direction,
	ratio: f32,
	content: Content,
	join_slot := false,
) -> (
	Node_Id,
	runtime.Allocator_Error,
) {
	assert(int(node) < len(l.nodes))
	_, is_pane := l.nodes[node].(Pane)
	assert(is_pane, "only panes can be split")
	axis, before := direction_parts(direction)
	return wrap(l, node, axis, before, beside_ratio(ratio, before), content, join_slot)
}

// Trades the places of two panes. A pane that is a whole tab of a stack trades its whole stack's place, so
// the tabs stay together, and two tabs of one stack trade nothing.
@(require_results)
swap :: proc(l: ^Layout, first, second: Node_Id) -> bool {
	if int(first) >= len(l.nodes) || int(second) >= len(l.nodes) || first == second {return false}
	a, a_ok := l.nodes[first].(Pane)
	b, b_ok := l.nodes[second].(Pane)
	if !a_ok || !b_ok {return false}
	a_tab := stack_tab(l, first) == first && has_place(l, first)
	b_tab := stack_tab(l, second) == second && has_place(l, second)
	if a_tab || b_tab {
		a_root, b_root := stack_root(l, first), stack_root(l, second)
		if a_root == b_root || node_holds(l, a_root, b_root) || node_holds(l, b_root, a_root) {return false}
		stacks_trade(l, a_root, b_root)
		return true
	}
	// Contents trade places; each slot keeps whether it floats, so a swap never reshapes either layout.
	a.content, b.content = b.content, a.content
	l.nodes[first], l.nodes[second] = a, b
	if l.focus == first {l.focus = second} else if l.focus == second {l.focus = first}
	return true
}

// Trades the places of the stacks rooted at `a` and `b`, whose panes keep their nodes; each place keeps its
// marks, as swap's slots do.
@(private)
stacks_trade :: proc(l: ^Layout, a, b: Node_Id) {
	a_parent, b_parent := parent_of(l, a), parent_of(l, b)
	a_linked, b_linked := node_linked(l, a), node_linked(l, b)
	a_frame, a_floating := node_float(l, a)
	b_frame, b_floating := node_float(l, b)
	a_float, b_float: Float
	if a_floating {a_float = a_frame^}
	if b_floating {b_float = b_frame^}
	if a_parent == b_parent {
		s := &l.nodes[a_parent].(Split)
		s.first, s.second = s.second, s.first
	} else {
		node_replace(l, a_parent, a, b)
		node_replace(l, b_parent, b, a)
	}
	node_set_linked(l, a, b_linked)
	node_set_linked(l, b, a_linked)
	node_set_float(l, a, b_floating, b_float)
	node_set_float(l, b, a_floating, a_float)
}

balance :: proc(l: ^Layout) {
	for node, i in l.nodes {
		// A slot's arrangement belongs to the window showing it.
		if s, ok := node.(Split); ok && link_root(l, Node_Id(i)) == INVALID_NODE {
			s.ratio = 0.5
			l.nodes[i] = s
		}
	}
}

@(private)
first_shown :: proc(l: ^Layout, id: Node_Id) -> Node_Id {
	switch node in l.nodes[id] {
	case Vacant:
	case Pane:
		if !node.linked && !node.floating && !node.hidden {return id}
	case Split:
		if node.linked || node.floating || node.hidden {return INVALID_NODE}
		if found := first_shown(l, node.first); found != INVALID_NODE {return found}
		return first_shown(l, node.second)
	case Place:
		if node.linked || node.floating || node.hidden {return INVALID_NODE}
		return first_shown(l, node.child)
	}
	return INVALID_NODE
}

@(private)
shown_count :: proc(l: ^Layout, id: Node_Id) -> int {
	switch node in l.nodes[id] {
	case Vacant:
	case Pane:
		return node.linked || node.floating || node.hidden ? 0 : 1
	case Split:
		hidden := node.linked || node.floating || node.hidden
		return hidden ? 0 : shown_count(l, node.first) + shown_count(l, node.second)
	case Place:
		hidden := node.linked || node.floating || node.hidden
		return hidden ? 0 : shown_count(l, node.child)
	}
	return 0
}

// Whether both sides of a split take space, which is what gives it a divider and a ratio that shows.
@(private)
split_divides :: proc(l: ^Layout, s: Split) -> bool {
	return first_shown(l, s.first) != INVALID_NODE && first_shown(l, s.second) != INVALID_NODE
}

// Whether `id` is a split Group can wrap in a Place: a plain split, not a stack, not under a link root, and
// not already a Place's tab.
@(require_results)
split_takes_group :: proc(l: ^Layout, id: Node_Id) -> bool {
	if int(id) >= len(l.nodes) {return false}
	s, is_split := l.nodes[id].(Split)
	if !is_split || s.stacked || link_root(l, id) != INVALID_NODE {return false}
	parent := parent_of(l, id)
	return parent == INVALID_NODE || !is_place(l, parent)
}

// Moves a pane, or a whole slot on its way back, to or from its own window. Its slot stays, so it returns
// exactly where it was. A tree must keep one pane it can show and focus, so the last shown pane cannot leave.
// A pane in a stack leaves it first (stack_leave); a slot never splits a stack.
@(require_results)
set_linked :: proc(l: ^Layout, node: Node_Id, linked: bool) -> bool {
	if int(node) >= len(l.nodes) {return false}
	if _, vacant := l.nodes[node].(Vacant); vacant || node_linked(l, node) == linked {return false}
	if linked && (is_floating(l, node) || in_stack(l, node)) {return false}
	if linked && (l.root == INVALID_NODE || shown_count(l, l.root) <= 1) {return false}
	sibling, _, _, _, placed := placement(l, node)
	node_set_linked(l, node, linked)
	if linked && l.focus == node {l.focus = placed ? first_shown(l, sibling) : INVALID_NODE}
	links_repair(l)
	panes_changed(l)
	return true
}

// Restores what the rest of the package relies on: some pane is shown, and focus is on a shown pane or a
// floating pane that is not minimized. Linked and floating panes return to the tree when no other pane
// would be left, as when the last shown pane closes.
links_repair :: proc(l: ^Layout) {
	if l.root == INVALID_NODE {return}
	if first_shown(l, l.root) == INVALID_NODE {
		for _, i in l.nodes {
			node_set_linked(l, Node_Id(i), false)
			node_set_float(l, Node_Id(i), false)
		}
	}
	if focus_valid(l, l.focus) {return}
	l.focus = focus_behind(l)
}

@(require_results)
remove :: proc(l: ^Layout, node: Node_Id) -> bool {
	if int(node) >= len(l.nodes) {return false}
	if _, ok := l.nodes[node].(Pane); !ok {return false}
	// Each container's view takes the close where the table says, judged before anything moves: a close
	// inside the place a Zoom shows keeps it (pane_view_remove_event).
	float_group := float_root(l, node)
	centre := float_group == INVALID_NODE ? l.focus : float_shown(l, float_group)
	event, changes := pane_view_remove_event(l, node, centre)
	if float_group == INVALID_NODE {
		// A floating pane takes no part in the tiled arrangement, so its close leaves any zoom in place.
		if changes {panes_changed(l, event)}
	} else {
		// A fill showing the pane ends with it; the group's zoom goes where the table says.
		if fill_floating(l) == node {panes_changed(l)}
		if group, has_group := node_float(l, float_group); changes && has_group {
			view_event(l, .None, event, group)
		}
	}
	sibling := node_close_collapse(l, node)
	if l.root == INVALID_NODE {
		l.focus = INVALID_NODE
	} else if l.focus == node {
		if sibling == INVALID_NODE {
			l.focus = INVALID_NODE
		} else if float_group != INVALID_NODE && float_group != node {
			l.focus = pane_first(l, sibling)
		} else {
			l.focus = float_group != INVALID_NODE ? INVALID_NODE : first_shown(l, sibling)
		}
	}
	l.nodes[node] = Vacant{}
	links_repair(l)
	return true
}

// Closes pane `node` as `remove` does, then ungroups each place around it, innermost first, that is left
// holding one lone pane, unless the user grouped that pane alone (`Place.kept`, WORK-712). Moves use
// `remove`, so a place a pane leaves on its way elsewhere stays for the move to judge.
@(require_results)
close :: proc(l: ^Layout, node: Node_Id) -> bool {
	around := make([dynamic]Node_Id, context.temp_allocator)
	for place := parent_place(l, node); place != INVALID_NODE; place = parent_place(l, place) {
		append(&around, place)
	}
	if !remove(l, node) {return false}
	// `remove` allocates nothing, so a place it vacated is Vacant here, never a new node.
	for place in around {
		p, ok := l.nodes[place].(Place)
		if ok && !p.kept && place_lone(l, p.child) {_ = place_ungroup(l, place)}
	}
	return true
}

@(require_results)
focus_direction :: proc(rects: []Pane_Rect, focus: Node_Id, direction: Direction) -> Node_Id {
	for pane, i in rects {
		if pane.node != focus {continue}
		nearest := nearest_toward(rects, i, direction)
		return nearest < 0 ? focus : rects[nearest].node
	}
	return focus
}

// The index in `rects` of the nearest pane toward `direction` from rects[from], or -1 when none lies that
// way. The rects may come from several windows, placed in one coordinate space. A pane beside the origin,
// overlapping it across the direction with its centre further along, wins: the nearest by the centres'
// distance along the direction plus their offset across it. Only when none is beside it, a pane wholly
// past the origin's edge is taken: the nearest by the gap along the direction plus the gap across it.
// Inside one tiling a pane past an edge always has one beside it, so that second rule only reaches panes
// the tiling does not join, such as another window's. A tie keeps the earlier pane.
@(require_results)
nearest_toward :: proc(rects: []Pane_Rect, from: int, direction: Direction) -> int {
	axis, before := direction_parts(direction)
	across: Axis = axis == .Horizontal ? .Vertical : .Horizontal
	origin := rects[from].rect
	start, end := span(origin, axis)
	side_start, side_end := span(origin, across)
	beside, past := -1, -1
	beside_score, past_score := f32(1e30), f32(1e30)
	for pane, i in rects {
		if i == from {continue}
		s, e := span(pane.rect, axis)
		a, b := span(pane.rect, across)
		overlap := min(side_end, b) - max(side_start, a)
		if overlap > 0 {
			along := ((s + e) - (start + end)) / 2
			if before {along = -along}
			if along <= 0 {continue}
			score := along + abs((a + b) - (side_start + side_end)) / 2
			if score < beside_score {beside_score, beside = score, i}
		} else {
			gap := before ? start - e : s - end
			if gap < 0 {continue}
			score := gap - overlap
			if score < past_score {past_score, past = score, i}
		}
	}
	return beside >= 0 ? beside : past
}

// Where `r` starts and ends along `axis`.
@(private, require_results)
span :: proc(r: Rect, axis: Axis) -> (start, end: f32) {
	if axis == .Horizontal {return r.x, r.x + r.width}
	return r.y, r.y + r.height
}

@(require_results)
resize :: proc(l: ^Layout, node: Node_Id, axis: Axis, delta: f32) -> bool {
	parent := parent_of(l, node)
	for parent != INVALID_NODE {
		if s, ok := l.nodes[parent].(Split); ok && !s.stacked && s.axis == axis && split_divides(l, s) {
			s.ratio = split_share_clamp(s.ratio + delta)
			l.nodes[parent] = s
			return true
		}
		parent = parent_of(l, parent)
	}
	return false
}

@(require_results)
resize_pixels :: proc(
	l: ^Layout,
	node: Node_Id,
	axis: Axis,
	delta: f32,
	dividers: []Divider,
) -> bool {
	parent := parent_of(l, node)
	for parent != INVALID_NODE {
		if s, ok := l.nodes[parent].(Split); ok && !s.stacked && s.axis == axis && split_divides(l, s) {
			for d in dividers {
				if d.node != parent {continue}
				p := partition(d.area, axis, s.ratio, extent(d.rect, axis))
				if p.available <= 0 {return false}
				return resize(l, node, axis, delta / p.available)
			}
			return false
		}
		parent = parent_of(l, parent)
	}
	return false
}

@(require_results)
focus_cycle :: proc(rects: []Pane_Rect, focus: Node_Id, delta: int) -> Node_Id {
	if len(rects) == 0 {return focus}
	order: u64
	found := false
	for pane in rects {
		if pane.node == focus {order, found = pane.order, true; break}
	}
	if !found {return focus}
	steps := delta % len(rects)
	result := focus
	for steps != 0 {
		forward := steps > 0
		wrap := rects[0]
		candidate: Pane_Rect
		have_candidate := false
		for pane in rects {
			if forward ? pane.order < wrap.order : pane.order > wrap.order {wrap = pane}
			eligible := forward ? pane.order > order : pane.order < order
			if eligible &&
			   (!have_candidate ||
					   (forward ? pane.order < candidate.order : pane.order > candidate.order)) {
				candidate, have_candidate = pane, true
			}
		}
		if !have_candidate {candidate = wrap}
		result, order = candidate.node, candidate.order
		steps += forward ? -1 : 1
	}
	return result
}

// Where a window places a tree: tiled panes share `tiled` with `gap` between them, and floating groups are
// fractions of `floating`, each under a `header` strip. A stack's place is framed by `stack`. A window's
// layout and a trial of a change read the same value, so a trial judges the placement the change would get.
Geometry :: struct {
	tiled, floating: Rect,
	gap, header:     f32,
	stack:           Stack_Frame,
}

// How a stack's place frames the tab it shows: a `strip` high tab strip across its top, and below it a
// plate whose panes sit `inset` inside its edges.
Stack_Frame :: struct {
	strip, inset: f32,
}

// Where a shown place draws its tab strip and the plate below it, which holds its shown tab's panes: `root`
// is the Place node, `id` is its permanent Place.id, `depth` is its nesting level (1 for outermost), and
// `floating` and `group` say which floating group, if any, holds it, as for a Pane_Rect.
Stack_Rect :: struct {
	root:         Node_Id,
	id:           u64,
	strip, plate: Rect,
	depth:        int,
	floating:     bool,
	group:        u64,
}

// Places the panes a window shows: every tiled pane, only the focused one's place or only the focused one,
// as `shows` says, then the floating groups above them, and writes where the stacks they show draw to
// `stacks` when given. The window's view decides what shows, not the tab's zoom. A fill showing a floating
// pane places it alone in `tiled`, outside its float, as the tiled pane it stands in for. A pane shown
// alone shows no tab strip.
place_shown :: proc(
	l: ^Layout,
	g: Geometry,
	shows: Pane_Zoom,
	out: ^[dynamic]Pane_Rect,
	stacks: ^[dynamic]Stack_Rect = nil,
) {
	if stacks != nil {clear(stacks)}
	if filled := fill_floating(l); filled != INVALID_NODE {
		clear(out)
		pane := l.nodes[filled].(Pane)
		append(out, Pane_Rect{filled, pane.content, g.tiled, pane.order, false, 0})
		return
	}
	switch shows {
	case .None:
		compute(l, g.tiled, g.gap, out, g.stack, stacks)
	case .Place:
		compute_place(l, g.tiled, g.gap, out, g.stack, stacks)
	case .Pane:
		compute_focused(l, g.tiled, out)
	}
	floats_place(l, g.floating, g.gap, g.header, out, g.stack, stacks)
}

// The dividers a window shows: those between the tiled panes it shows, then those inside floating groups.
dividers_shown :: proc(l: ^Layout, g: Geometry, shows: Pane_Zoom, out: ^[dynamic]Divider) {
	clear(out)
	if fill_floating(l) == INVALID_NODE {
		switch shows {
		case .None:
			dividers(l, g.tiled, g.gap, out, g.stack)
		case .Place:
			if shown := zoomed_root(l, .Place); shown != INVALID_NODE {
				place_dividers(l, shown, g.tiled, g.gap, g.stack, out)
			}
		case .Pane:
		}
	}
	floats_dividers(l, g.floating, g.gap, g.header, out, g.stack)
}

// Places the tiled panes, each stack's shown tab framed by `frame`, and adds where those stacks draw to
// `stacks` when given; floats_place adds the floating panes above them.
compute :: proc(
	l: ^Layout,
	area: Rect,
	gap: f32,
	out: ^[dynamic]Pane_Rect,
	frame: Stack_Frame = {},
	stacks: ^[dynamic]Stack_Rect = nil,
) {
	clear(out)
	if l.root == INVALID_NODE {return}
	place(l, l.root, area, gap, frame, out, stacks)
}

// Divides a stack's place into its tab strip across the top and the plate below, and gives the area inside
// the plate, which its shown tab fills.
@(private, require_results)
stack_area :: proc(area: Rect, frame: Stack_Frame) -> (strip, plate, inside: Rect) {
	height := clamp(frame.strip, 0, area.height)
	strip, plate = area, area
	strip.height = height
	plate.y, plate.height = area.y + height, area.height - height
	inset := clamp(frame.inset, 0, min(plate.width, plate.height) / 2)
	inside = {plate.x + inset, plate.y + inset, plate.width - 2 * inset, plate.height - 2 * inset}
	return
}

@(private)
extent :: proc(r: Rect, axis: Axis) -> f32 {
	return axis == .Horizontal ? r.width : r.height
}

@(private, require_results)
partition :: proc(area: Rect, axis: Axis, ratio: f32, gap: f32) -> Partition {
	p := Partition{first = area, second = area, bar = area}
	switch axis {
	case .Horizontal:
		p.available = max(0, area.width - gap)
		p.first.width = clamp(math.round(p.available * ratio), 0, p.available)
		p.second.x, p.second.width = area.x + p.first.width + gap, p.available - p.first.width
		p.bar.x, p.bar.width = area.x + p.first.width, gap
	case .Vertical:
		p.available = max(0, area.height - gap)
		p.first.height = clamp(math.round(p.available * ratio), 0, p.available)
		p.second.y, p.second.height = area.y + p.first.height + gap, p.available - p.first.height
		p.bar.y, p.bar.height = area.y + p.first.height, gap
	}
	return p
}

@(private)
place :: proc(
	l: ^Layout,
	id: Node_Id,
	area: Rect,
	gap: f32,
	frame: Stack_Frame,
	out: ^[dynamic]Pane_Rect,
	stacks: ^[dynamic]Stack_Rect,
	depth := 1,
) {
	switch node in l.nodes[id] {
	case Vacant:
	case Pane:
		if !node.linked && !node.floating && !node.hidden {
			append(out, Pane_Rect{id, node.content, area, node.order, false, 0})
		}
	case Place:
		if node.linked || node.floating || node.hidden {return}
		strip, plate, inside := stack_area(area, frame)
		if stacks != nil {append(stacks, Stack_Rect{id, node.id, strip, plate, depth, false, 0})}
		if tab := stack_first_shown(l, node.child); tab != INVALID_NODE {
			place(l, tab, inside, gap, frame, out, stacks, depth + 1)
		}
	case Split:
		if node.linked || node.floating || node.hidden {return}
		if node.stacked {
			if tab := stack_first_shown(l, id); tab != INVALID_NODE {
				place(l, tab, area, gap, frame, out, stacks, depth)
			}
			return
		}
		if !split_divides(l, node) {
			shown := first_shown(l, node.first) != INVALID_NODE ? node.first : node.second
			place(l, shown, area, gap, frame, out, stacks, depth)
			return
		}
		p := partition(area, node.axis, node.ratio, gap)
		place(l, node.first, p.first, gap, frame, out, stacks, depth)
		place(l, node.second, p.second, gap, frame, out, stacks, depth)
	}
}

// Where the split view places pane `node`, as place_shown does with nothing shown alone: its share of the
// tiling, or of its float's content below the float header. A pane in a hidden tab takes the share it
// would take were its tab shown. False for a node that is not a pane, or one in its own window.
@(require_results)
pane_rect :: proc(l: ^Layout, g: Geometry, node: Node_Id) -> (Rect, bool) {
	if int(node) < 0 || int(node) >= len(l.nodes) {return {}, false}
	if pane, is_pane := l.nodes[node].(Pane); !is_pane || pane.linked {return {}, false}
	if root := float_root(l, node); root != INVALID_NODE {
		frame, _ := float_rect(l, root, g.floating)
		return node_area(l, root, node, float_content_rect(frame, g.header), g.gap, g.stack, true)
	}
	if l.root == INVALID_NODE {return {}, false}
	return node_area(l, l.root, node, g.tiled, g.gap, g.stack, false)
}

// The area `target` takes when the subtree at `id` fills `area`, dividing as place, or float_place within
// a float, does. Every tab of a stack fills the inside of the stack's plate.
@(private, require_results)
node_area :: proc(
	l: ^Layout,
	id, target: Node_Id,
	area: Rect,
	gap: f32,
	frame: Stack_Frame,
	floating: bool,
) -> (
	Rect,
	bool,
) {
	if id == target {return area, true}
	switch n in l.nodes[id] {
	case Vacant, Pane:
		return {}, false
	case Place:
		if !floating && (n.floating || n.linked) {return {}, false}
		_, _, inside := stack_area(area, frame)
		return tab_area(l, n.child, target, inside, gap, frame, floating)
	case Split:
		if !floating && (n.floating || n.linked) {return {}, false}
		if n.stacked {
			return tab_area(l, id, target, area, gap, frame, floating)
		}
		if !floating && !split_divides(l, n) {
			shown := first_shown(l, n.first) != INVALID_NODE ? n.first : n.second
			return node_area(l, shown, target, area, gap, frame, false)
		}
		p := partition(area, n.axis, n.ratio, gap)
		if r, found := node_area(l, n.first, target, p.first, gap, frame, floating); found {return r, true}
		return node_area(l, n.second, target, p.second, gap, frame, floating)
	}
	return {}, false
}

// The area `target` takes in the tabs of the stack run at `id`, each filling `inside`.
@(private, require_results)
tab_area :: proc(
	l: ^Layout,
	id, target: Node_Id,
	inside: Rect,
	gap: f32,
	frame: Stack_Frame,
	floating: bool,
) -> (
	Rect,
	bool,
) {
	if id == target {return inside, true}
	s, is_split := l.nodes[id].(Split)
	if !is_split || !s.stacked {return node_area(l, id, target, inside, gap, frame, floating)}
	if r, found := tab_area(l, s.first, target, inside, gap, frame, floating); found {return r, true}
	return tab_area(l, s.second, target, inside, gap, frame, floating)
}

dividers :: proc(l: ^Layout, area: Rect, gap: f32, out: ^[dynamic]Divider, frame: Stack_Frame = {}) {
	clear(out)
	if l.root != INVALID_NODE {place_dividers(l, l.root, area, gap, frame, out)}
}

@(private)
place_dividers :: proc(
	l: ^Layout,
	id: Node_Id,
	area: Rect,
	gap: f32,
	frame: Stack_Frame,
	out: ^[dynamic]Divider,
) {
	#partial switch n in l.nodes[id] {
	case Place:
		if n.linked || n.floating || n.hidden {return}
		_, _, inside := stack_area(area, frame)
		if tab := stack_first_shown(l, n.child); tab != INVALID_NODE {
			place_dividers(l, tab, inside, gap, frame, out)
		}
	case Split:
		if n.linked || n.floating || n.hidden {return}
		if n.stacked {
			if tab := stack_first_shown(l, id); tab != INVALID_NODE {
				place_dividers(l, tab, area, gap, frame, out)
			}
			return
		}
		if !split_divides(l, n) {
			shown := first_shown(l, n.first) != INVALID_NODE ? n.first : n.second
			place_dividers(l, shown, area, gap, frame, out)
			return
		}
		p := partition(area, n.axis, n.ratio, gap)
		append(out, Divider{id, n.axis, area, p.bar})
		place_dividers(l, n.first, p.first, gap, frame, out)
		place_dividers(l, n.second, p.second, gap, frame, out)
	}
}

@(require_results)
drag_divider :: proc(l: ^Layout, d: Divider, x, y, gap: f32) -> bool {
	if int(d.node) >= len(l.nodes) {return false}
	s, ok := l.nodes[d.node].(Split)
	if !ok {return false}
	p := partition(d.area, d.axis, s.ratio, gap)
	if p.available <= 0 {return false}
	thickness := extent(p.bar, d.axis)
	position :=
		d.axis == .Horizontal ? x - d.area.x - thickness / 2 : y - d.area.y - thickness / 2
	s.ratio = split_share_clamp(position / p.available)
	l.nodes[d.node] = s
	return true
}

// The topmost pane at the point. Tiled panes never overlap, and floating panes follow them in stacking
// order, so the last match is the one drawn on top.
hit_test :: proc(rects: []Pane_Rect, x, y: f32) -> (Pane_Rect, bool) {
	#reverse for r in rects {
		if x >= r.rect.x &&
		   x < r.rect.x + r.rect.width &&
		   y >= r.rect.y &&
		   y < r.rect.y + r.rect.height {
			return r, true
		}
	}
	return {}, false
}

// The topmost split of the run of same-axis splits containing `node`: panes side by side along one axis,
// however their splits nested.
@(private)
run_top :: proc(l: ^Layout, node: Node_Id, axis: Axis) -> Node_Id {
	top := node
	floating := float_root(l, node)
	for parent := parent_of(l, top); parent != INVALID_NODE; parent = parent_of(l, parent) {
		if top == floating {break}
		s, ok := l.nodes[parent].(Split)
		if !ok || s.axis != axis {break}
		top = parent
	}
	return top
}

@(private)
run_units :: proc(l: ^Layout, id: Node_Id, axis: Axis) -> int {
	if s, ok := l.nodes[id].(Split); ok && s.axis == axis && !s.linked {
		return run_units(l, s.first, axis) + run_units(l, s.second, axis)
	}
	return first_shown(l, id) != INVALID_NODE ? 1 : 0
}

@(private)
balance_run :: proc(l: ^Layout, id: Node_Id, axis: Axis) {
	s, ok := l.nodes[id].(Split)
	if !ok || s.axis != axis || s.linked {return}
	first, second := run_units(l, s.first, axis), run_units(l, s.second, axis)
	// A side in its own window keeps the share it returns to.
	if first > 0 && second > 0 {
		s.ratio = split_share_clamp(f32(first) / f32(first + second))
		l.nodes[id] = s
	}
	balance_run(l, s.first, axis)
	balance_run(l, s.second, axis)
}

// Gives every region in the divider's same-axis run an equal share; other layout regions keep their sizes.
@(require_results)
balance_related :: proc(l: ^Layout, node: Node_Id) -> bool {
	if int(node) >= len(l.nodes) {return false}
	s, ok := l.nodes[node].(Split)
	if !ok {return false}
	balance_run(l, run_top(l, node, s.axis), s.axis)
	return true
}

// Moves a pane beside `target`, keeping its content and focus order; the split it leaves collapses. The
// pane joins whatever layout the target belongs to, so a move can take it into or out of a floating
// group. The tiling must keep a pane to show.
@(require_results)
move_pane :: proc(l: ^Layout, node, target: Node_Id, direction: Direction) -> (Node_Id, bool) {
	if node == target ||
	   int(node) >= len(l.nodes) ||
	   int(target) >= len(l.nodes) {return INVALID_NODE, false}
	pane, ok := l.nodes[node].(Pane)
	target_pane, target_ok := l.nodes[target].(Pane)
	if !ok || !target_ok || target_pane.linked {return INVALID_NODE, false}
	if pane_tiled(l, node) && !pane_tiled(l, target) && pane_last_shown(l, node) {
		return INVALID_NODE, false
	}
	pane_settle(&pane)
	focused := l.focus == node
	if !remove(l, node) {return INVALID_NODE, false}
	added := place_pane(l, target, pane, direction)
	if focused {l.focus = added}
	return added, true
}

// Docks a pane along an edge of the whole tiling, which takes a floating pane out of its group; or, given a
// `region`, a split holding the pane, along that edge of the region alone (a keyboard move's step outward,
// see step_plan).
@(require_results)
dock_pane :: proc(
	l: ^Layout,
	node: Node_Id,
	direction: Direction,
	region := INVALID_NODE,
) -> (
	Node_Id,
	bool,
) {
	if node == l.root || int(node) >= len(l.nodes) {return INVALID_NODE, false}
	pane, ok := l.nodes[node].(Pane)
	// Removing the only shown pane would bring linked panes back; docking has nothing to dock beside.
	if !ok || pane_last_shown(l, node) {return INVALID_NODE, false}
	anchor := region
	if region != INVALID_NODE {
		if int(region) >= len(l.nodes) || !node_holds(l, region, node) {return INVALID_NODE, false}
		_, is_split := l.nodes[region].(Split)
		_, is_place := l.nodes[region].(Place)
		if !is_split && !is_place {return INVALID_NODE, false}
		// The pane's own split collapses into its sibling as the pane leaves; a Place dropping from 2 tabs to
		// 1 lone pane dissolves into its surviving tab.
		if is_place {
			if successor := stack_successor(l, stack_tab(l, node));
			   successor != INVALID_NODE && stack_count(l, region) == 2 {
				if _, lone := l.nodes[successor].(Pane); lone {anchor = successor}
			}
		} else if sibling, _, _, _, placed := placement(l, node); placed && parent_of(l, node) == region {
			anchor = sibling
		}
	}
	pane_settle(&pane)
	focused := l.focus == node
	if !remove(l, node) {return INVALID_NODE, false}
	added := place_pane(l, anchor == INVALID_NODE ? l.root : anchor, pane, direction)
	if focused {l.focus = added}
	return added, true
}

// Adds a pane for `content` along an edge of the whole tiling, taking half of it: dock_pane for a pane that
// does not exist yet.
@(require_results)
dock_content :: proc(
	l: ^Layout,
	direction: Direction,
	content: Content,
) -> (
	Node_Id,
	runtime.Allocator_Error,
) {
	axis, before := direction_parts(direction)
	return wrap(l, l.root, axis, before, 0.5, content)
}

// Whether `node` lies under `region`.
@(private, require_results)
node_holds :: proc(l: ^Layout, region, node: Node_Id) -> bool {
	for x := node; x != INVALID_NODE; x = parent_of(l, x) {
		if x == region {return true}
	}
	return false
}

// Reserve before detaching, so allocation failure leaves both trees untouched.
@(require_results)
separate_pane :: proc(
	source: ^Layout,
	node: Node_Id,
	allocator := context.allocator,
) -> (
	Layout,
	bool,
) {
	if int(node) >= len(source.nodes) {return {}, false}
	pane, ok := source.nodes[node].(Pane)
	if !ok {return {}, false}
	destination: Layout
	if init(&destination, pane.content, allocator) != nil {destroy(&destination); return {}, false}
	if !remove(source, node) {destroy(&destination); return {}, false}
	pane_adopt(&destination, pane)
	return destination, true
}

// Makes a one-pane tree show `pane`, which arrives tiled and shown and keeps its place in focus order. A
// pane that leaves its tree for a window of its own lands this way.
pane_adopt :: proc(l: ^Layout, pane: Pane) {
	adopted := pane
	pane_settle(&adopted)
	l.nodes[l.root] = adopted
	l.next_pane_order = adopted.order
}

// Reserve before detaching, so allocation failure leaves both trees untouched.
@(require_results)
transfer_pane :: proc(
	source, destination: ^Layout,
	node, target: Node_Id,
	direction: Direction,
	root: bool,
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
	// Content is a reference owned elsewhere, so it may appear once in a tree.
	if find_content(destination, pane.content) != INVALID_NODE {return INVALID_NODE, false}
	if reserve(&destination.nodes, len(destination.nodes) + 2) != nil {return INVALID_NODE, false}
	if !remove(source, node) {return INVALID_NODE, false}
	destination.next_pane_order += 1
	pane.order = destination.next_pane_order
	added := place_pane(destination, root ? destination.root : target, pane, direction)
	destination.focus = added
	return added, true
}

// Every bar within `tolerance` of the point, so a junction of bars can be dragged as one. The bars are
// `edges` followed by `dividers`; `out` receives the indices of those hit in that order.
divider_hit_all :: proc(
	edges: []Edge,
	dividers: []Divider,
	x, y, tolerance: f32,
	out: []int,
	junction_radius: f32 = 0,
	alignment: f32 = 0,
) -> int {
	bar :: proc(edges: []Edge, dividers: []Divider, i: int) -> Edge {
		if i < len(edges) {return edges[i]}
		d := dividers[i - len(edges)]
		return {d.axis, d.rect}
	}
	bars := len(edges) + len(dividers)
	junction: [2]f32
	closest := junction_radius + 1
	if junction_radius > 0 {
		for i in 0 ..< bars {
			vertical := bar(edges, dividers, i)
			if vertical.axis != .Horizontal {continue}
			for j in 0 ..< bars {
				horizontal := bar(edges, dividers, j)
				if horizontal.axis != .Vertical {continue}
				v, h := vertical.rect, horizontal.rect
				cx, cy := v.x + v.width / 2, h.y + h.height / 2
				joins :=
					h.x <= v.x + v.width + alignment &&
					h.x + h.width >= v.x - alignment &&
					cy >= v.y - alignment &&
					cy <= v.y + v.height + alignment
				distance := max(abs(x - cx), abs(y - cy))
				if joins && distance <= junction_radius && distance < closest {
					junction, closest = {cx, cy}, distance
				}
			}
		}
	}
	count := 0
	for i in 0 ..< bars {
		d := bar(edges, dividers, i)
		r := d.rect
		r.x, r.width = r.x - tolerance, r.width + 2 * tolerance
		r.y, r.height = r.y - tolerance, r.height + 2 * tolerance
		hit := x >= r.x && x < r.x + r.width && y >= r.y && y < r.y + r.height
		if closest <= junction_radius {
			if d.axis == .Horizontal {
				hit =
					abs(d.rect.x + d.rect.width / 2 - junction[0]) <= alignment &&
					junction[1] >= d.rect.y - alignment &&
					junction[1] <= d.rect.y + d.rect.height + alignment
			} else {
				hit =
					abs(d.rect.y + d.rect.height / 2 - junction[1]) <= alignment &&
					junction[0] >= d.rect.x - tolerance - d.rect.height &&
					junction[0] <= d.rect.x + d.rect.width + tolerance + d.rect.height
			}
		}
		if count < len(out) && hit {
			out[count] = i
			count += 1
		}
	}
	return count
}
