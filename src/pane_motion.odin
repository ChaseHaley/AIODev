package main

import "aio:layout"
import "cosmos:render"
import "aio:settings"
import "core:math"
import "core:time"
import "cosmos:motion"
import "cosmos:ui"

// When a split or a close changes a tab's panes, they ease from where they were drawn to their new
// rectangles together, each within its container, the tiling or its floating group; nothing here depends
// on which. A new pane opens out of the side of the pane it divides, and a closed pane keeps showing its
// last frame while it collapses under the neighbour taking its place. Only drawing moves: grids, hit
// targets and input take the new layout at once (a closed pane's session ends at once too), and each
// pane's content keeps its new size, anchored to the moving frame's corner and clipped to it. The motion
// settings of what armed the change set its duration and curve, and for a split or a close whether the
// pane opens or collapses at the side or pops, fades or slides in or out in place.
Pane_Motion :: struct {
	moving: ui.Layout_Motion,
	// The tab layout the window last placed; placing another one, a tab switch, never moves.
	tree:   ^layout.Layout,
	// The next placement of this tab layout moves: a split or close changed it, and `cause` says which
	// motion settings it takes.
	armed:  ^layout.Layout,
	cause:  settings.Motion_Context,
	// The tiled pane drawn above the others while the motion runs, as a zoomed pane shrinking back over the
	// panes it uncovers, and the one the next armed placement raises.
	raised, raise_next: Maybe(u64),
	// The place with tabs, by its motion key, drawn with its strip and panes above the other tiled panes
	// while the motion runs, as a zoomed place shrinking back, and the one the next armed placement raises;
	// zero for none.
	raised_place, raise_place_next: u64,
	// The pane a single-pane view showed alone that the armed close takes away, with the place it held in
	// the split view; see pane_motion_close_arm.
	closing: Maybe(ui.Layout_Hint),
	// The bars between tiled panes as drawn; see pane_bars.
	bars:   [dynamic]layout.Edge,
	// Where each pane, float frame and chrome region drew in the window's last frame, so one that goes
	// away can keep showing it, and where a frame or region starts moving from.
	drawn:  [dynamic]Pane_Drawn,
	// Closed panes collapsing away, each drawn from a copy of its last frame.
	ghosts: [dynamic]Pane_Ghost,
	// What the last placement showed, which the next compares with to see whether a single-pane view shows
	// another pane; see pane_slide_toward.
	stage:  Pane_Stage,
	// The panes draw above the chrome while they move: a pane growing over the window or shrinking off it,
	// or panes sliding across it, with the chrome staying where it is beneath them.
	over_chrome: bool,
	// The area panes slide within while a single-pane view shows another pane; what they draw is kept
	// inside it. Nil for any other motion.
	slide:  Maybe(render.Rect),
	// The panes a place showing another tab slides out and in, each kept inside its place's plate; see
	// pane_place_slide_begin.
	place_slides: [dynamic]Pane_Place_Slide,
	// How far the window's client area moved on the screen, as it went full screen or back, since the last
	// placement, which starts its motion from where everything was on the screen.
	shift:  [2]f32,
	// How the next armed placement moves the chrome; see pane_motion_arm_chrome.
	chrome: Pane_Chrome_Arm,
	// The chrome region its owner keeps drawing live while it leaves, which no copy of its last frame
	// stands in for; zero for none.
	live:   u64,
}

// A chrome change that times or shapes its motion itself: a duration and delay in place of the motion
// settings' own, the docked rail sliding whole across the window's left edge (or into or out of a left
// Activity panel) instead of growing from it, the Activity panel leaving its old side and coming in on its
// new one instead of moving across the panes, and the region drawn live while it leaves (see `live`).
Pane_Chrome_Arm :: struct {
	duration, delay: time.Duration,
	rail_slides:     bool,
	panel_leaves:    bool,
	live:            u64,
}

// What a placement showed: its workspace and tab, by ids that outlive a closed tab, and the index the tab
// had then; in a zoomed view, what it showed of the tiling, a pane or a place with tabs, by its motion key
// (zero for the whole tiling); and each place with tabs, with the tab it showed.
Pane_Stage :: struct {
	workspace, tab: u32,
	tab_index:      int,
	unit:           u64,
	places:         [PANE_STAGE_PLACES]Pane_Stage_Place,
	place_count:    int,
}

// A place with tabs a placement showed: its motion key, its shown tab's key (place_tab_key) as a motion
// key, and that tab's index among the place's tabs.
Pane_Stage_Place :: struct {
	key, tab: u64,
	index:    int,
}

// How many places with tabs a stage remembers; a tab shown in any further place takes its place at once.
PANE_STAGE_PLACES :: 16

// A pane sliding as its place shows another tab, by its motion key, and the inside of its place's plate,
// which keeps what it draws.
@(private)
Pane_Place_Slide :: struct {
	key:  u64,
	clip: render.Rect,
}

@(private = "file")
Pane_Drawn :: struct {
	key, container: u64,
	from, to:       render.Draw_Mark,
	rect:           layout.Rect,
}

@(private = "file")
Pane_Ghost :: struct {
	// What went away, and the pane it collapses beneath; one sent away by a hint, such as a float into its
	// capsule, has none and draws on its own (see pane_ghosts_draw_alone).
	key:       u64,
	successor: Maybe(u64),
	container: u64,
	// Where the copied drawing was drawn, and the glyph atlas it refers to.
	rect:      layout.Rect,
	list:      render.Draw_List,
	atlas:     u64,
}

// Motion keys: a pane's content (below these bits), a float's frame by its Float.id, a chrome region (the
// docked tab rail, the Activity panel, the title bar, and the Activity panel leaving the side it moved
// from), and a place with tabs, its strip and plate together (pane_motion_place_key).
PANE_MOTION_FRAME :: u64(1) << 62
PANE_MOTION_CHROME :: u64(2) << 62
PANE_MOTION_PLACE :: u64(1) << 61
PANE_MOTION_RAIL :: PANE_MOTION_CHROME | 1
PANE_MOTION_PANEL :: PANE_MOTION_CHROME | 2
PANE_MOTION_TITLE :: PANE_MOTION_CHROME | 3
PANE_MOTION_PANEL_GONE :: PANE_MOTION_CHROME | 4

// A chrome region drawing from the motion: its background at `shown`, and its content laid out at `rect`,
// the layout's rectangle, then moved with `shown`'s corner and clipped to it, as a pane's content is.
Pane_Region_Draw :: struct {
	key:           u64,
	rect, shown:   render.Rect,
	from, content: render.Draw_Mark,
}

// What the window showed before a relayout: the panes, float frames and chrome as drawn, and the float
// capsules by Float.id, which a restored float grows out of.
Pane_Motion_Shown :: struct {
	places:   []ui.Layout_Place,
	capsules: []ui.Layout_Hint,
}

// The next relayout of w's visible tab eases its panes to their new places with `motion`'s settings;
// `raised` draws above the other tiled panes while they move, and the place with tabs keyed `place` with
// it, beneath it.
pane_motion_arm :: proc(
	w: ^Window,
	motion: settings.Motion_Context,
	raised: Maybe(layout.Content) = nil,
	place: u64 = 0,
) {
	w.pane_motion.armed = window_tree(w)
	w.pane_motion.cause = motion
	w.pane_motion.raise_next = nil
	w.pane_motion.raise_place_next = place
	w.pane_motion.chrome = {}
	if content, ok := raised.?; ok {w.pane_motion.raise_next = pane_motion_key(content)}
}

// As pane_motion_arm for the chrome's own motion, moved as `chrome` says.
pane_motion_arm_chrome :: proc(w: ^Window, chrome: Pane_Chrome_Arm) {
	pane_motion_arm(w, .Chrome)
	w.pane_motion.chrome = chrome
}

// The next relayout closes `node` of `tree`, which must still hold it: its neighbours ease into the space
// it leaves. When w shows it alone in Zoom, Fill window or Fullscreen, the close ends the view and nothing
// else moves; the split view it uncovers is already in place beneath it, and it leaves as from the place it
// held there, shrinking toward the edge it shares with the pane taking that place over, or by its close
// effect where it is.
pane_motion_close_arm :: proc(app: ^App, w: ^Window, tree: ^layout.Layout, node: layout.Node_Id) {
	closing: Maybe(ui.Layout_Hint)
	if window_tree(w) == tree && pane_view_solo(w) && layout.focus_tiled(tree) == node {
		split := make([dynamic]layout.Pane_Rect, context.temp_allocator)
		area := window_content_area_in(app, w, .None)
		layout.compute(tree, area, window_gap(app, w), &split, window_stack_frame(app, w))
		for pane in split {
			if pane.node != node {continue}
			r := pane.rect
			closing = ui.Layout_Hint{pane_motion_key(pane.content), {r.x, r.y, r.width, r.height}}
		}
	}
	pane_motion_arm(w, .Close)
	w.pane_motion.closing = closing
}

// Whether `pane` draws above the other tiled panes this frame; see Pane_Motion.raised.
pane_motion_raised :: proc(w: ^Window, pane: layout.Pane_Rect) -> bool {
	raised, ok := w.pane_motion.raised.?
	return ok && pane_motion_animating(w) && raised == pane_motion_key(pane.content)
}

// Whether a pane draws above the other tiled panes this frame, live or as its last frame.
pane_motion_raising :: proc(w: ^Window) -> bool {
	_, ok := w.pane_motion.raised.?
	return ok && pane_motion_animating(w)
}

// The place with tabs drawn above the other tiled panes this frame, by its root in w's tree, or
// INVALID_NODE; see Pane_Motion.raised_place.
pane_motion_raised_place :: proc(w: ^Window) -> layout.Node_Id {
	key := w.pane_motion.raised_place
	if key == 0 || !pane_motion_animating(w) {return layout.INVALID_NODE}
	tree := window_tree(w)
	for stack in w.stacks {
		if !stack.floating && pane_motion_place_key(tree, stack.root) == key {return stack.root}
	}
	return layout.INVALID_NODE
}

// The inside of the plate the pane keyed `key` slides within while its place shows another tab; nil while
// it does not.
pane_motion_place_clip :: proc(w: ^Window, key: u64) -> Maybe(render.Rect) {
	if len(w.pane_motion.place_slides) == 0 || !pane_motion_animating(w) {return nil}
	for slide in w.pane_motion.place_slides {
		if slide.key == key {return slide.clip}
	}
	return nil
}

// Whether a web pane leaves on its own while the panes move, taking its page with it.
pane_motion_leaves_web :: proc(w: ^Window) -> bool {
	if !pane_motion_animating(w) {return false}
	for ghost in w.pane_motion.ghosts {
		if _, web := pane_motion_web_id(ghost.key); web && ghost.successor == nil {return true}
	}
	return false
}

// The web pane a motion key names; false for any other key.
@(private = "file")
pane_motion_web_id :: proc(key: u64) -> (id: u32, ok: bool) {
	if key & (PANE_MOTION_FRAME | PANE_MOTION_CHROME | PANE_MOTION_PLACE) != 0 {return 0, false}
	return u32(key), layout.Content_Kind(key >> 32) == .Web
}

pane_motion_destroy :: proc(w: ^Window) {
	ui.layout_motion_destroy(&w.pane_motion.moving)
	pane_ghosts_clear(&w.pane_motion)
	delete(w.pane_motion.bars)
	delete(w.pane_motion.drawn)
	delete(w.pane_motion.ghosts)
	delete(w.pane_motion.place_slides)
}

pane_motion_animating :: proc(w: ^Window) -> bool {
	return ui.layout_motion_active(&w.pane_motion.moving)
}

// Whether the panes draw above the chrome this frame; see Pane_Motion.over_chrome.
pane_motion_over_chrome :: proc(w: ^Window) -> bool {
	return w.pane_motion.over_chrome && pane_motion_animating(w)
}

// Keeps what the panes drew since `mark` inside the area they slide within, while they slide.
pane_motion_slide_clip :: proc(w: ^Window, mark: render.Draw_Mark) {
	stage, sliding := w.pane_motion.slide.?
	if sliding && pane_motion_animating(w) {render.draw_translate(&w.list, mark, {}, stage)}
}

// The window's client area moved on the screen by `-by`; see Pane_Motion.shift.
pane_motion_shift :: proc(w: ^Window, by: [2]f32) {
	w.pane_motion.shift += by
}

// A change the window cannot show now, as while it is minimized, neither moves nor slides when it is
// shown later.
pane_motion_lapse :: proc(w: ^Window) {
	w.pane_motion.armed, w.pane_motion.closing, w.pane_motion.stage, w.pane_motion.shift = nil, nil, {}, {}
	w.pane_motion.chrome = {}
}

pane_motion_animate :: proc(app: ^App, w: ^Window, frame: ui.Frame_Time) -> bool {
	changed := ui.layout_motion_update(&w.pane_motion.moving, frame)
	if changed {pane_bars_refresh(app, w)}
	if !pane_motion_animating(w) {pane_ghosts_clear(&w.pane_motion)}
	return changed
}

// Where a pane draws this frame; its layout rectangle when nothing moves.
pane_motion_rect :: proc(w: ^Window, pane: layout.Pane_Rect) -> layout.Rect {
	r := pane.rect
	key := pane_motion_key(pane.content)
	shown := ui.layout_motion_rect(&w.pane_motion.moving, key, {r.x, r.y, r.width, r.height})
	return {shown.x, shown.y, shown.width, shown.height}
}

// Where a float's frame draws this frame, by its Float.id; `frame` when it is not moving.
pane_motion_frame :: proc(w: ^Window, id: u64, frame: layout.Rect) -> layout.Rect {
	r := frame
	shown := ui.layout_motion_rect(&w.pane_motion.moving, PANE_MOTION_FRAME | id, {r.x, r.y, r.width, r.height})
	return {shown.x, shown.y, shown.width, shown.height}
}

// Starts drawing chrome region `key`, which the layout puts at `rect`: draw its background at `shown`,
// then call pane_motion_region_content before its content and pane_motion_region_end after it.
pane_motion_region_begin :: proc(w: ^Window, key: u64, rect: render.Rect) -> Pane_Region_Draw {
	shown := ui.layout_motion_rect(&w.pane_motion.moving, key, rect)
	mark := render.draw_mark(&w.list)
	return {key, rect, shown, mark, mark}
}

pane_motion_region_content :: proc(w: ^Window, region: ^Pane_Region_Draw) {
	region.content = render.draw_mark(&w.list)
}

pane_motion_region_end :: proc(w: ^Window, region: ^Pane_Region_Draw) {
	r, s := region.rect, region.shown
	if s != r {
		offset := [2]f32{math.round(s.x - r.x), math.round(s.y - r.y)}
		render.draw_translate(&w.list, region.content, offset, s)
	}
	pane_motion_region_drawn(w, region.key, {s.x, s.y, s.width, s.height}, region.from)
}

// What the window shows now, collected before a relayout replaces w.panes; float frames come first, so a
// float's frame copy draws beneath its panes' copies.
@(require_results)
pane_motion_shown :: proc(w: ^Window) -> Pane_Motion_Shown {
	places := make([dynamic]ui.Layout_Place, 0, len(w.panes) + 4, context.temp_allocator)
	// Float frames, chrome, and copies still on their way out, from where the last frame drew them.
	outer: for drawn in w.pane_motion.drawn {
		if drawn.key & (PANE_MOTION_FRAME | PANE_MOTION_CHROME) == 0 {
			for pane in w.panes {if pane_motion_key(pane.content) == drawn.key {continue outer}}
		}
		r := drawn.rect
		append(&places, ui.Layout_Place{drawn.key, {r.x, r.y, r.width, r.height}, drawn.container})
	}
	pane_places_add(w, &places, true)
	return {places[:], pane_motion_capsules(w)}
}

// The float capsules the window shows, by Float.id.
@(private = "file")
pane_motion_capsules :: proc(w: ^Window) -> []ui.Layout_Hint {
	capsules := make([dynamic]ui.Layout_Hint, 0, len(w.float_capsules), context.temp_allocator)
	if tree := window_tree(w); tree != nil {
		for capsule in w.float_capsules {
			if floating, ok := layout.float_of(tree, capsule.root); ok {
				append(&capsules, ui.Layout_Hint{floating.id, capsule.rect})
			}
		}
	}
	return capsules[:]
}

// After a relayout placed w.panes: a zoomed view showing another pane or place, or another tab or
// workspace, slides to it, an armed change of the same tab starts the motion from `shown`, a place showing
// another tab slides its tabs, any other change of that tab carries a running motion to the new rectangles,
// and another tab stops it.
pane_motion_placed :: proc(app: ^App, w: ^Window, shown: Pane_Motion_Shown) {
	m := &w.pane_motion
	tree := window_tree(w)
	armed := m.armed != nil && m.armed == tree && m.tree == tree
	raise, raise_place, closing, chrome := m.raise_next, m.raise_place_next, m.closing, m.chrome
	m.armed, m.raise_next, m.raise_place_next, m.closing, m.chrome = nil, nil, 0, nil, {}
	before := m.stage
	m.stage = pane_stage(w)
	// The temporary places are this placement's own, so they move with the screen in place.
	places := shown.places
	for &place in places {place.rect.x, place.rect.y = place.rect.x + m.shift.x, place.rect.y + m.shift.y}
	m.shift = {}
	defer m.tree = tree
	if toward, slides := pane_slide_toward(app, w, before, m.stage).?; slides && !armed {
		pane_slide_begin(app, w, places, toward)
		return
	}
	if m.tree != tree {
		ui.layout_motion_stop(&m.moving)
		pane_ghosts_clear(m)
		return
	}
	if !armed && pane_place_slide_begin(app, w, places, before, m.stage) {return}
	defer pane_bars_refresh(app, w)
	targets := pane_motion_targets(app, w)
	if !armed {
		ui.layout_motion_retarget(&m.moving, targets)
		return
	}
	pane_ghosts_clear(m)
	m.raised, m.raised_place, m.slide, m.live = raise, raise_place, nil, chrome.live
	if chrome.panel_leaves {pane_motion_rekey(m, places, PANE_MOTION_PANEL, PANE_MOTION_PANEL_GONE)}
	// A view grows the focused pane over everything else, or shrinks it back off it, so nothing else moves:
	// what it covers stays drawn where it was until covered, and what it uncovers is already in place. Closing
	// the pane a view shows alone ends the view the same way, with the pane leaving above what it uncovers.
	closed, closes_solo := closing.?
	closes_solo = closes_solo && !pane_place_find(targets, closed.key)
	m.over_chrome = m.cause == .View || closes_solo
	hints := pane_motion_hints(app, w, shown, targets, chrome.rail_slides)
	if m.over_chrome {hints = pane_hints_in_place(places, targets)}
	stood: []ui.Layout_Hint
	if closes_solo {
		m.raised, stood = closed.key, make([]ui.Layout_Hint, 1, context.temp_allocator)
		stood[0] = closed
		for hint, i in hints {
			if hint.key != closed.key {continue}
			hints[i] = hints[len(hints) - 1]
			hints = hints[:len(hints) - 1]
			break
		}
	}
	resolved := settings.motion_resolve(&app.settings, m.cause)
	duration := chrome.duration > 0 ? chrome.duration : settings.motion_duration(&app.settings, resolved)
	// Only a split brings a pane in, and only a close takes one away, in the ways their settings choose.
	enter, leave: motion.Effect
	if m.cause == .Split {enter = resolved.effect}
	if m.cause == .Close {leave = resolved.effect}
	ui.layout_motion_begin(
		&m.moving,
		shown.places,
		targets,
		duration,
		resolved.curve,
		app.animations && resolved.on && duration > 0,
		hints,
		enter,
		leave,
		stood,
		chrome.delay,
	)
	pane_ghosts_capture_leaving(app, w, shown.places)
}

// Copies the last frame of everything leaving the motion that just began, while it goes.
@(private = "file")
pane_ghosts_capture_leaving :: proc(app: ^App, w: ^Window, places: []ui.Layout_Place) {
	if !pane_motion_animating(w) {return}
	for place in places {
		if place.key == w.pane_motion.live && place.key != 0 {continue}
		successor, leaving := ui.layout_motion_leaving(&w.pane_motion.moving, place.key)
		if leaving {pane_ghost_capture(app, w, place.key, successor)}
	}
}

// Renames `from` to `to` in what the window showed and drew, so the motion takes it as another item.
@(private = "file")
pane_motion_rekey :: proc(m: ^Pane_Motion, places: []ui.Layout_Place, from, to: u64) {
	for &place in places {
		if place.key == from {place.key, place.container = to, to}
	}
	for &drawn in m.drawn {
		if drawn.key == from {drawn.key, drawn.container = to, to}
	}
}

// Holds whatever comes or goes where it is: leaving, at the rectangle it was drawn at, and entering, at the
// one the layout gives it.
@(private = "file")
pane_hints_in_place :: proc(places, targets: []ui.Layout_Place) -> []ui.Layout_Hint {
	hints := make([dynamic]ui.Layout_Hint, 0, len(places) + len(targets), context.temp_allocator)
	for place in places {
		if !pane_place_find(targets, place.key) {append(&hints, ui.Layout_Hint{place.key, place.rect})}
	}
	for target in targets {
		if !pane_place_find(places, target.key) {append(&hints, ui.Layout_Hint{target.key, target.rect})}
	}
	return hints[:]
}

// What the window shows now; see Pane_Stage.
@(private = "file")
pane_stage :: proc(w: ^Window) -> Pane_Stage {
	tab := selected_tab(w.workspace)
	if tab == nil {return {}}
	stage := Pane_Stage{workspace = w.workspace.id, tab = tab.id, tab_index = w.workspace.selected}
	tree := window_tree(w)
	if pane_view_shows(w) != .None {stage.unit = pane_motion_node_key(tree, pane_view_unit(w))}
	for stack in w.stacks {
		if stage.place_count == PANE_STAGE_PLACES {break}
		shown := layout.stack_shown_tab(tree, stack.root)
		if shown == layout.INVALID_NODE {continue}
		stage.places[stage.place_count] = {
			key   = pane_motion_place_key(tree, stack.root),
			tab   = pane_motion_key(place_tab_key(tree, shown)),
			index = layout.stack_index(tree, shown),
		}
		stage.place_count += 1
	}
	return stage
}

// The side what the window now shows comes in from, when it shows another tab of its workspace, or when a
// zoomed view shows another pane or place. Another tab comes from further along the tabs: the right of the
// strip, or below in the rail. Another tab of the same place comes from further along its strip, and
// anything else of the same tab from the side it lies on in the split view. Another workspace does not
// slide; the workspace overview plays instead.
@(private = "file")
pane_slide_toward :: proc(app: ^App, w: ^Window, before, now: Pane_Stage) -> Maybe([2]f32) {
	if before.workspace == 0 || before.workspace != now.workspace {return nil}
	// A tab that is gone counts from where it was, which its successor takes.
	side :: proc(from, to: int) -> f32 {return to >= from ? 1 : -1}
	if before.tab != now.tab {
		from := tab_index_by_id(w.workspace, before.tab)
		if from < 0 {from = before.tab_index}
		along := side(from, now.tab_index)
		return w.tabs_horizontal ? [2]f32{along, 0} : [2]f32{0, along}
	}
	if before.unit == 0 || now.unit == 0 || before.unit == now.unit {return nil}
	tree := window_tree(w)
	if from, to, tabs := pane_tabs_of(tree, before.unit, now.unit); tabs {return [2]f32{side(from, to), 0}}
	return pane_side(app, w, tree, before.unit, now.unit)
}

// The indices of the tabs holding the panes keyed `a` and `b` when they are different tabs of one place.
@(private = "file")
pane_tabs_of :: proc(tree: ^layout.Layout, a, b: u64) -> (from, to: int, ok: bool) {
	first := pane_motion_node(tree, a)
	second := pane_motion_node(tree, b)
	if first == layout.INVALID_NODE || second == layout.INVALID_NODE {return}
	place := layout.stack_root(tree, first)
	if layout.stack_count(tree, first) < 2 || place != layout.stack_root(tree, second) {return}
	if layout.stack_tab(tree, first) == layout.stack_tab(tree, second) {return}
	return layout.stack_index(tree, first), layout.stack_index(tree, second), true
}

// The side the pane or place keyed `to` lies on from the one keyed `from` in `tree`'s split view in `w`:
// along the larger of the horizontal and vertical offsets between their centres. A floating pane counts
// from its float's frame, and a place from its strip and plate. Nil when either is not in the tree or the
// two share a centre. A zoomed view slides between panes and places this way, and a tab's label turns this
// way (WORK-483).
pane_side :: proc(app: ^App, w: ^Window, tree: ^layout.Layout, from, to: u64) -> Maybe([2]f32) {
	area := window_content_area_in(app, w, .None)
	split := make([dynamic]layout.Pane_Rect, context.temp_allocator)
	stacks := make([dynamic]layout.Stack_Rect, context.temp_allocator)
	layout.compute(tree, area, window_gap(app, w), &split, window_stack_frame(app, w), &stacks)
	old, new: Maybe(layout.Rect)
	for pane in split {
		key := pane_motion_key(pane.content)
		if key == from {old = pane.rect}
		if key == to {new = pane.rect}
	}
	if (from | to) & PANE_MOTION_PLACE != 0 {
		for stack in stacks {
			key := pane_motion_place_key(tree, stack.root)
			if key == from {old = place_area(stack)}
			if key == to {new = place_area(stack)}
		}
	}
	for _, i in tree.nodes {
		if old != nil && new != nil {break}
		content, is_pane := layout.pane_content(tree, layout.Node_Id(i))
		if !is_pane {continue}
		key := pane_motion_key(content)
		if key != from && key != to {continue}
		frame, floating := layout.float_rect(tree, layout.Node_Id(i), area)
		if !floating {continue}
		if key == from && old == nil {old = frame}
		if key == to && new == nil {new = frame}
	}
	a, had := old.?
	b, has := new.?
	if !had || !has {return nil}
	d := [2]f32{b.x + b.width / 2 - (a.x + a.width / 2), b.y + b.height / 2 - (a.y + a.height / 2)}
	if d == {} {return nil}
	if abs(d.x) >= abs(d.y) {return [2]f32{math.sign(d.x), 0}}
	return [2]f32{0, math.sign(d.y)}
}

// What the window showed slides out across the stage, the area panes take before and after, while what it
// shows now slides in from the side `toward` points to, with the Switch Pane motion settings. The
// chrome stays where it is beneath them, and what comes or goes of it does so in place.
@(private = "file")
pane_slide_begin :: proc(app: ^App, w: ^Window, places: []ui.Layout_Place, toward: [2]f32) {
	m := &w.pane_motion
	pane_ghosts_clear(m)
	m.live = 0
	defer pane_bars_refresh(app, w)
	targets := pane_motion_targets(app, w)
	// A slide still running already spans what the window showed; its panes, part way out, do not.
	before, shown := m.slide.?
	if !shown || !pane_motion_animating(w) {before, shown = pane_stage_rect(places).?}
	after, placed := pane_stage_rect(targets).?
	if !shown || !placed {
		ui.layout_motion_stop(&m.moving)
		return
	}
	left, top := min(before.x, after.x), min(before.y, after.y)
	right := max(before.x + before.width, after.x + after.width)
	bottom := max(before.y + before.height, after.y + after.height)
	stage := render.Rect{left, top, right - left, bottom - top}
	m.raised, m.raised_place, m.over_chrome, m.slide = nil, 0, true, stage
	gap := window_gap(app, w)
	offset := toward * ([2]f32{stage.width, stage.height} + gap)
	hints := make([dynamic]ui.Layout_Hint, 0, len(places) + len(targets), context.temp_allocator)
	for place in places {
		if pane_place_find(targets, place.key) {continue}
		r := place.rect
		if place.key & PANE_MOTION_CHROME == 0 {r.x, r.y = r.x - offset.x, r.y - offset.y}
		append(&hints, ui.Layout_Hint{place.key, r})
	}
	for target in targets {
		if pane_place_find(places, target.key) {continue}
		r := target.rect
		if target.key & PANE_MOTION_CHROME == 0 {r.x, r.y = r.x + offset.x, r.y + offset.y}
		append(&hints, ui.Layout_Hint{target.key, r})
	}
	motion := settings.motion_resolve(&app.settings, .Switch)
	duration := settings.motion_duration(&app.settings, motion)
	enabled := app.animations && motion.on && duration > 0
	ui.layout_motion_begin(&m.moving, places, targets, duration, motion.curve, enabled, hints[:])
	pane_ghosts_capture_leaving(app, w, places)
}

// The smallest rectangle holding every pane and float frame in `places`; nil when there is none.
@(private = "file")
pane_stage_rect :: proc(places: []ui.Layout_Place) -> Maybe(render.Rect) {
	lo, hi := [2]f32{math.INF_F32, math.INF_F32}, [2]f32{math.NEG_INF_F32, math.NEG_INF_F32}
	for place in places {
		if place.key & PANE_MOTION_CHROME != 0 {continue}
		r := place.rect
		lo = {min(lo.x, r.x), min(lo.y, r.y)}
		hi = {max(hi.x, r.x + r.width), max(hi.y, r.y + r.height)}
	}
	if hi.x <= lo.x || hi.y <= lo.y {return nil}
	return render.Rect{lo.x, lo.y, hi.x - lo.x, hi.y - lo.y}
}

// A float that went into its capsule shrinks into it, frame and panes together, and one that came back
// out grows from where its capsule was. Chrome that appears or goes away slides from or into the window
// edge it lies against; with `rail_slides`, the rail slides whole (see pane_rail_away).
@(private = "file")
pane_motion_hints :: proc(
	app: ^App,
	w: ^Window,
	shown: Pane_Motion_Shown,
	targets: []ui.Layout_Place,
	rail_slides: bool,
) -> []ui.Layout_Hint {
	hints := make([dynamic]ui.Layout_Hint, 0, 8, context.temp_allocator)
	for key in ([?]u64{PANE_MOTION_RAIL, PANE_MOTION_PANEL, PANE_MOTION_PANEL_GONE}) {
		before, after := pane_place_get(shown.places, key), pane_place_get(targets, key)
		edge := pane_region_edge
		if key == PANE_MOTION_RAIL && rail_slides {edge = pane_rail_away}
		if r, gone := before.?; gone && after == nil {append(&hints, edge(w, key, r, targets))}
		if r, came := after.?; came && before == nil {append(&hints, edge(w, key, r, shown.places))}
	}
	now := pane_motion_capsules(w)
	// The frame and panes of float `id` in `places` that `others` does not have head for `capsule`.
	add :: proc(
		hints: ^[dynamic]ui.Layout_Hint,
		places, others: []ui.Layout_Place,
		id: u64,
		capsule: render.Rect,
	) {
		for place in places {
			if place.key != PANE_MOTION_FRAME | id && place.container != id {continue}
			if pane_place_find(others, place.key) {continue}
			append(hints, ui.Layout_Hint{place.key, capsule})
		}
	}
	for target in targets {
		if target.key & PANE_MOTION_FRAME == 0 || pane_place_find(shown.places, target.key) {continue}
		id := target.key &~ PANE_MOTION_FRAME
		for capsule in shown.capsules {
			if capsule.key == id {add(&hints, targets, shown.places, id, capsule.rect)}
		}
	}
	for place in shown.places {
		if place.key & PANE_MOTION_FRAME == 0 || pane_place_find(targets, place.key) {continue}
		id := place.key &~ PANE_MOTION_FRAME
		for capsule in now {
			if capsule.key == id {add(&hints, shown.places, targets, id, capsule.rect)}
		}
	}
	return hints[:]
}

// The zero-width rectangle on the window edge chrome region `key` at `r` slides from or into: the left
// edge for the rail and a left panel, the right edge for a right panel, and the rail's bottom for a panel
// under the tabs.
@(private = "file")
pane_region_edge :: proc(w: ^Window, key: u64, r: render.Rect, _: []ui.Layout_Place) -> ui.Layout_Hint {
	edge := render.Rect{r.x, r.y, 0, r.height}
	if key != PANE_MOTION_RAIL {
		rail := rail_area(w)
		if abs(r.x - rail.x) < 1 && abs(r.width - rail.width) < 1 && r.y > rail.y + 1 {
			edge = {r.x, r.y + r.height, r.width, 0}
		} else if r.x + r.width / 2 > f32(w.width) / 2 {
			edge.x = r.x + r.width
		}
	}
	return {key, edge}
}

// Where the rail at `r` comes from or goes to as the tabs change orientation: the left Activity panel in
// `others`, the arrangement on the other side of the change, which it turns into or out of; without one,
// its own size just beyond the window's left edge, so it slides on or off whole.
@(private = "file")
pane_rail_away :: proc(w: ^Window, key: u64, r: render.Rect, others: []ui.Layout_Place) -> ui.Layout_Hint {
	panel, ok := pane_place_get(others, PANE_MOTION_PANEL).?
	if ok && panel.x + panel.width / 2 < f32(w.width) / 2 {
		return {key, panel}
	}
	return {key, {-r.width, r.y, r.width, r.height}}
}

@(private = "file")
pane_place_get :: proc(places: []ui.Layout_Place, key: u64) -> Maybe(render.Rect) {
	for place in places {
		if place.key == key {return place.rect}
	}
	return nil
}

@(private = "file")
pane_place_find :: proc(places: []ui.Layout_Place, key: u64) -> bool {
	for place in places {
		if place.key == key {return true}
	}
	return false
}

// Notes where build_frame drew a pane, from `from` to the list's end.
pane_motion_drawn :: proc(w: ^Window, pane: layout.Pane_Rect, from: render.Draw_Mark) {
	key, to := pane_motion_key(pane.content), render.draw_mark(&w.list)
	// Without room to note it, a closed pane collapses as background instead.
	_, _ = append(&w.pane_motion.drawn, Pane_Drawn{key, pane.group, from, to, pane_motion_rect(w, pane)})
}

// Presents what build_frame drew for `pane` since `from` as its split's effect has it now.
pane_motion_present :: proc(w: ^Window, pane: layout.Pane_Rect, from: render.Draw_Mark) {
	r := pane_motion_rect(w, pane)
	pane_look_apply(w, pane_motion_key(pane.content), {r.x, r.y, r.width, r.height}, from)
}

// Notes where build_frame drew a float frame or chrome region under `key`, at `rect`, from `from` to the
// list's end. Each is its own container: it never takes an edge from another.
pane_motion_region_drawn :: proc(w: ^Window, key: u64, rect: layout.Rect, from: render.Draw_Mark) {
	to := render.draw_mark(&w.list)
	_, _ = append(&w.pane_motion.drawn, Pane_Drawn{key, key, from, to, rect})
}

// A new frame starts recording where the panes draw. An arm no relayout took, as when focus restored
// nothing, lapses here, so it never moves a later, unrelated change.
pane_motion_drawn_reset :: proc(w: ^Window) {
	clear(&w.pane_motion.drawn)
	w.pane_motion.armed, w.pane_motion.raise_next, w.pane_motion.closing = nil, nil, nil
	w.pane_motion.raise_place_next = 0
	w.pane_motion.chrome = {}
}

// Whether the window has drawn a frame to move from: a window still being made, or one that cannot draw,
// takes any change at once.
pane_motion_has_drawn :: proc(w: ^Window) -> bool {
	return len(w.pane_motion.drawn) > 0
}

// Draws the last frame of each closed pane collapsing beneath `pane`, just before `pane` draws, so it sits
// in the same container and stacking position: moved with its collapsing rectangle and clipped to it, or
// in place, presented by its close effect.
pane_ghosts_draw :: proc(app: ^App, w: ^Window, pane: layout.Pane_Rect) {
	if len(w.pane_motion.ghosts) == 0 {return}
	key := pane_motion_key(pane.content)
	for &ghost in w.pane_motion.ghosts {
		if successor, ok := ghost.successor.?; ok && successor == key {pane_ghost_draw(app, w, &ghost)}
	}
}

// Draws what went away on its own, such as a float shrinking into its capsule or a pane sliding away: the
// chrome regions when `chrome`, the panes otherwise, each where the live one would draw. A raised pane
// waits for pane_ghost_raised_draw.
pane_ghosts_draw_alone :: proc(app: ^App, w: ^Window, chrome: bool) {
	ghosts := w.pane_motion.ghosts[:]
	alone :: proc(g: Pane_Ghost, kind: u64) -> bool {
		return g.successor == nil && g.key & (PANE_MOTION_FRAME | PANE_MOTION_CHROME) == kind
	}
	if chrome {
		for &ghost in ghosts {if alone(ghost, PANE_MOTION_CHROME) {pane_ghost_draw(app, w, &ghost)}}
		return
	}
	// Places' strips and plates beneath the panes that sat on them, then tiled panes beneath every float,
	// then float by float, each frame beneath its own panes, then panes whose frame stayed.
	for &place in ghosts {
		if place.successor == nil && place.key & PANE_MOTION_PLACE != 0 {pane_ghost_draw(app, w, &place)}
	}
	raised, has_raised := w.pane_motion.raised.?
	for &pane in ghosts {
		if !alone(pane, 0) || pane.container != 0 || (has_raised && raised == pane.key) {continue}
		if pane_motion_place_clip(w, pane.key) != nil {continue}
		pane_ghost_draw(app, w, &pane)
	}
	for &frame in ghosts {
		if !alone(frame, PANE_MOTION_FRAME) {continue}
		pane_ghost_draw(app, w, &frame)
		for &pane in ghosts {
			if !alone(pane, 0) || pane.container != frame.key &~ PANE_MOTION_FRAME {continue}
			if pane_motion_place_clip(w, pane.key) == nil {pane_ghost_draw(app, w, &pane)}
		}
		web_float_group_end(w)
	}
	framed :: proc(ghosts: []Pane_Ghost, container: u64) -> bool {
		for g in ghosts {if g.successor == nil && g.key == PANE_MOTION_FRAME | container {return true}}
		return false
	}
	for &pane in ghosts {
		if !alone(pane, 0) || pane.container == 0 || framed(ghosts, pane.container) {continue}
		if pane.key & PANE_MOTION_PLACE != 0 {continue}
		if pane_motion_place_clip(w, pane.key) != nil {continue}
		pane_ghost_draw(app, w, &pane)
		web_float_group_end(w)
	}
}

// Draws the pane a single-pane view showed alone as it closes, above the tiled panes it uncovers.
pane_ghost_raised_draw :: proc(app: ^App, w: ^Window) {
	raised, ok := w.pane_motion.raised.?
	if !ok || !pane_motion_animating(w) {return}
	for &ghost in w.pane_motion.ghosts {
		if ghost.key == raised && ghost.successor == nil {pane_ghost_draw(app, w, &ghost)}
	}
}

// Draws the panes of a place's tab sliding away in container `container`, the tiling for zero, just after
// that container's strips, where the live panes of its places draw.
pane_ghosts_draw_sliding :: proc(app: ^App, w: ^Window, container: u64) {
	if len(w.pane_motion.place_slides) == 0 {return}
	for &ghost in w.pane_motion.ghosts {
		if ghost.successor != nil || ghost.container != container {continue}
		if pane_motion_place_clip(w, ghost.key) != nil {pane_ghost_draw(app, w, &ghost)}
	}
}

// Draws a copy where its motion has it now, and notes it as drawn there, so a change that brings it back
// before it has gone continues from there.
@(private = "file")
pane_ghost_draw :: proc(app: ^App, w: ^Window, ghost: ^Pane_Ghost) {
	shown := ui.layout_motion_rect(&w.pane_motion.moving, ghost.key, {})
	if shown.width < 1 || shown.height < 1 || ghost.atlas != render.atlas_generation(app.device) {return}
	mark := render.draw_mark(&w.list)
	if render.append_list(&w.list, &ghost.list) != .None {return}
	offset := [2]f32{math.round(shown.x - ghost.rect.x), math.round(shown.y - ghost.rect.y)}
	render.draw_translate(&w.list, mark, offset, shown)
	if clip, sliding := pane_motion_place_clip(w, ghost.key).?; sliding {
		render.draw_translate(&w.list, mark, {}, clip)
	}
	pane_look_apply(w, ghost.key, shown, mark)
	to := render.draw_mark(&w.list)
	r := layout.Rect{shown.x, shown.y, shown.width, shown.height}
	_, _ = append(&w.pane_motion.drawn, Pane_Drawn{ghost.key, ghost.container, mark, to, r})
	// A web pane's page goes with a copy that moves by its rectangle; one presented by an effect, or
	// collapsing beneath the pane taking its place, has no page to show.
	id, web := pane_motion_web_id(ghost.key)
	look := ui.layout_motion_look(&w.pane_motion.moving, ghost.key)
	if web && ghost.successor == nil && look.effect == .Edge {
		web_ghost_place(app, w, id, ghost.rect, r, ghost.container != 0)
	}
}

// The size a popping pane starts from, or ends at, as a share of its own.
@(private = "file")
PANE_POP_SCALE :: f32(0.85)

// Presents what was drawn since `mark` for the entering or leaving item `key` at `rect`, as its motion has
// it now: Pop scales it about the centre of `rect` and fades it, Fade fades it, and Slide moves it across
// the edge it opens from or collapses onto, clipped to `rect`. An item moving by its rectangle stays as
// drawn.
@(private = "file")
pane_look_apply :: proc(w: ^Window, key: u64, rect: render.Rect, mark: render.Draw_Mark) {
	look := ui.layout_motion_look(&w.pane_motion.moving, key)
	opacity := clamp(look.amount, 0, 1)
	switch look.effect {
	case .Edge:
	case .Pop:
		centre := [2]f32{rect.x + rect.width / 2, rect.y + rect.height / 2}
		render.draw_scale(&w.list, mark, centre, PANE_POP_SCALE + (1 - PANE_POP_SCALE) * look.amount)
		ui.fade_draw(&w.list, mark, {opacity = opacity})
	case .Fade:
		ui.fade_draw(&w.list, mark, {opacity = opacity})
	case .Slide:
		// A whole extent beyond the edge's side when hidden; an item that shares no edge stays put. Whole
		// pixels keep its text sharp.
		edge, away := look.from, 1 - look.amount
		offset: [2]f32
		if edge.width == 0 {
			side := edge.x < rect.x + rect.width / 2 ? f32(-1) : f32(1)
			offset.x = math.round(side * away * rect.width)
		} else if edge.height == 0 {
			side := edge.y < rect.y + rect.height / 2 ? f32(-1) : f32(1)
			offset.y = math.round(side * away * rect.height)
		}
		render.draw_translate(&w.list, mark, offset, rect)
	}
}

// Copies what the last frame drew for the pane under `key` before its drawing is lost.
@(private = "file")
pane_ghost_capture :: proc(app: ^App, w: ^Window, key: u64, successor: Maybe(u64)) {
	m := &w.pane_motion
	for drawn in m.drawn {
		if drawn.key != key {continue}
		ghost := Pane_Ghost {
			key       = key,
			successor = successor,
			container = drawn.container,
			rect      = drawn.rect,
			list      = render.draw_list_init(),
			atlas     = render.atlas_generation(app.device),
		}
		if render.draw_list_copy(&ghost.list, &w.list, drawn.from, drawn.to) != .None {
			render.draw_list_destroy(&ghost.list)
			return
		}
		if _, err := append(&m.ghosts, ghost); err != nil {render.draw_list_destroy(&ghost.list)}
		return
	}
}

// Drops the copies of what went away, and the panes a place's tabs slid, as a motion ends or another
// begins.
@(private = "file")
pane_ghosts_clear :: proc(m: ^Pane_Motion) {
	for &ghost in m.ghosts {render.draw_list_destroy(&ghost.list)}
	clear(&m.ghosts)
	clear(&m.place_slides)
}

// A place showing another tab while nothing else of the tab changes slides its tabs, as the window's tabs
// slide: the panes of the tab it showed slide out across its plate and those of the tab it shows slide in
// from further along its strip, each kept inside the plate, with the Switch Pane motion settings. Its strip
// and everything else stay. False when no place shows another tab.
@(private = "file")
pane_place_slide_begin :: proc(
	app: ^App,
	w: ^Window,
	places: []ui.Layout_Place,
	before, now: Pane_Stage,
) -> bool {
	m := &w.pane_motion
	tree := window_tree(w)
	gap := window_gap(app, w)
	inset := window_stack_frame(app, w).inset
	targets: []ui.Layout_Place
	hints := make([dynamic]ui.Layout_Hint, 0, 8, context.temp_allocator)
	slides := make([dynamic]Pane_Place_Slide, 0, 8, context.temp_allocator)
	for i in 0 ..< now.place_count {
		seen := now.places[i]
		old: Maybe(Pane_Stage_Place)
		for j in 0 ..< before.place_count {if before.places[j].key == seen.key {old = before.places[j]}}
		was, found := old.?
		if !found || was.tab == seen.tab {continue}
		root := layout.INVALID_NODE
		clip: render.Rect
		for stack in w.stacks {
			if pane_motion_place_key(tree, stack.root) != seen.key {continue}
			root = stack.root
			p := stack.plate
			clip = {p.x + inset, p.y + inset, max(0, p.width - 2 * inset), max(0, p.height - 2 * inset)}
		}
		if root == layout.INVALID_NODE {continue}
		if targets == nil {targets = pane_motion_targets(app, w)}
		offset := (seen.index >= was.index ? f32(1) : f32(-1)) * (clip.width + gap)
		for place in places {
			if pane_place_find(targets, place.key) || !pane_motion_in_place(tree, place.key, root) {continue}
			r := place.rect
			append(&hints, ui.Layout_Hint{place.key, {r.x - offset, r.y, r.width, r.height}})
			append(&slides, Pane_Place_Slide{place.key, clip})
		}
		for target in targets {
			if pane_place_find(places, target.key) || !pane_motion_in_place(tree, target.key, root) {continue}
			r := target.rect
			append(&hints, ui.Layout_Hint{target.key, {r.x + offset, r.y, r.width, r.height}})
			append(&slides, Pane_Place_Slide{target.key, clip})
		}
	}
	if len(slides) == 0 {return false}
	pane_ghosts_clear(m)
	m.raised, m.raised_place, m.over_chrome, m.slide, m.live = nil, 0, false, nil, 0
	append(&m.place_slides, ..slides[:])
	motion := settings.motion_resolve(&app.settings, .Switch)
	duration := settings.motion_duration(&app.settings, motion)
	enabled := app.animations && motion.on && duration > 0
	ui.layout_motion_begin(&m.moving, places, targets, duration, motion.curve, enabled, hints[:])
	pane_ghosts_capture_leaving(app, w, places)
	pane_bars_refresh(app, w)
	return true
}

// Whether the pane keyed `key` is in the place at `root` of `tree`, shown or not.
@(private = "file")
pane_motion_in_place :: proc(tree: ^layout.Layout, key: u64, root: layout.Node_Id) -> bool {
	node := pane_motion_node(tree, key)
	return node != layout.INVALID_NODE && layout.stack_root(tree, node) == root
}

// The pane of `tree` keyed `key`, or INVALID_NODE for any other key.
@(private = "file")
pane_motion_node :: proc(tree: ^layout.Layout, key: u64) -> layout.Node_Id {
	if tree == nil || key & (PANE_MOTION_FRAME | PANE_MOTION_CHROME | PANE_MOTION_PLACE) != 0 {
		return layout.INVALID_NODE
	}
	return layout.find_content(tree, {layout.Content_Kind(key >> 32), u32(key)})
}

// The motion key of `node` of `tree`: a pane's own, or for any other node, such as a place's root, the
// place's.
@(private = "file")
pane_motion_node_key :: proc(tree: ^layout.Layout, node: layout.Node_Id) -> u64 {
	if content, is_pane := layout.pane_content(tree, node); is_pane {return pane_motion_key(content)}
	return pane_motion_place_key(tree, node)
}

// The motion key of the place with tabs at `root` of `tree`, its strip and plate together: named by the
// least content in it (layout.place_name), so it stays while its tabs reorder or another tab shows; zero
// for a node holding no pane.
pane_motion_place_key :: proc(tree: ^layout.Layout, root: layout.Node_Id) -> u64 {
	name, found := layout.place_name(tree, root)
	return found ? PANE_MOTION_PLACE | pane_motion_key(name) : 0
}

// Where a place with tabs lies: its strip and the plate below it.
place_area :: proc(stack: layout.Stack_Rect) -> layout.Rect {
	s, p := stack.strip, stack.plate
	return {s.x, s.y, s.width, p.y + p.height - s.y}
}

// Where the layout now puts every pane, every shown float's frame and the chrome regions.
@(private = "file")
pane_motion_targets :: proc(app: ^App, w: ^Window) -> []ui.Layout_Place {
	places := make([dynamic]ui.Layout_Place, 0, len(w.panes) + 5, context.temp_allocator)
	if w.pane_fill != .Screen {
		bar := render.Rect{0, 0, f32(w.width), window_title_height(w)}
		append(&places, ui.Layout_Place{PANE_MOTION_TITLE, bar, PANE_MOTION_TITLE})
	}
	if rail, ok := rail_current_layout(w); ok && rail_docked(w) {
		append(&places, ui.Layout_Place{PANE_MOTION_RAIL, rail.area, PANE_MOTION_RAIL})
	}
	if panel := status_panel_rect(app, w); panel.width > 0 && panel.height > 0 {
		append(&places, ui.Layout_Place{PANE_MOTION_PANEL, panel, PANE_MOTION_PANEL})
	}
	pane_places_add(w, &places, false)
	tree := window_tree(w)
	for stack in w.stacks {
		key := pane_motion_place_key(tree, stack.root)
		if key == 0 {continue}
		r := place_area(stack)
		append(&places, ui.Layout_Place{key, {r.x, r.y, r.width, r.height}, key})
	}
	area := floating_area(w)
	for pane in w.panes {
		if !pane.floating || pane_place_find(places[:], PANE_MOTION_FRAME | pane.group) {continue}
		frame, found := layout.float_rect(tree, layout.float_root(tree, pane.node), area)
		if !found {continue}
		key := PANE_MOTION_FRAME | pane.group
		append(&places, ui.Layout_Place{key, {frame.x, frame.y, frame.width, frame.height}, key})
	}
	return places[:]
}

@(private = "file")
pane_places_add :: proc(w: ^Window, places: ^[dynamic]ui.Layout_Place, drawn: bool) {
	for pane in w.panes {
		r := drawn ? pane_motion_rect(w, pane) : pane.rect
		append(places, ui.Layout_Place{pane_motion_key(pane.content), {r.x, r.y, r.width, r.height}, pane.group})
	}
}

@(private)
pane_motion_key :: proc(content: layout.Content) -> u64 {
	return u64(content.kind) << 32 | u64(content.id)
}

// What a pane draws while its frame moves away from its layout rectangle: the frame, header and
// outline at `shown`, and the content laid out at the layout rectangle, then moved with the frame's
// corner and clipped to the frame.
Pane_Frame :: struct {
	shown:  layout.Rect,
	offset: [2]f32,
	moving: bool,
}

pane_frame :: proc(w: ^Window, pane: layout.Pane_Rect) -> Pane_Frame {
	shown := pane_motion_rect(w, pane)
	if shown == pane.rect {return {shown = shown}}
	// Whole pixels, so text drawn at the layout rectangle stays sharp.
	offset := [2]f32{math.round(shown.x - pane.rect.x), math.round(shown.y - pane.rect.y)}
	return {shown, offset, true}
}

// Moves the content drawn since `mark` with the frame and keeps it inside the frame.
pane_frame_content :: proc(w: ^Window, f: Pane_Frame, mark: render.Draw_Mark) {
	if !f.moving {return}
	render.draw_translate(&w.list, mark, f.offset, {f.shown.x, f.shown.y, f.shown.width, f.shown.height})
}

// The bars between tiled panes as drawn: the layout's dividers, or while panes move, the strips between
// drawn panes whose facing sides are one gap apart, so a gapless layout keeps one shared border between
// neighbours throughout. Panes that are not neighbours yet draw their own full outlines.
pane_bars :: proc(w: ^Window) -> []layout.Edge {
	return w.pane_motion.bars[:]
}

// Rebuilds pane_bars after the dividers or the drawn panes changed; the buffer is kept, so drawing
// allocates nothing.
pane_bars_refresh :: proc(app: ^App, w: ^Window) {
	bars := &w.pane_motion.bars
	clear(bars)
	if !pane_motion_animating(w) {
		for d in w.dividers {append(bars, layout.Edge{d.axis, d.rect})}
		return
	}
	// Sliding panes have no neighbours that stay put, so each draws its own outline.
	if _, sliding := w.pane_motion.slide.?; sliding {return}
	gap := window_gap(app, w)
	for a in w.panes {
		if a.floating {continue}
		ra := pane_motion_rect(w, a)
		for b in w.panes {
			if b.floating {continue}
			rb := pane_motion_rect(w, b)
			if abs(rb.x - (ra.x + ra.width) - gap) < 0.5 {
				top, bottom := max(ra.y, rb.y), min(ra.y + ra.height, rb.y + rb.height)
				if bottom > top {pane_bar_add(bars, {.Horizontal, {ra.x + ra.width, top, gap, bottom - top}})}
			}
			if abs(rb.y - (ra.y + ra.height) - gap) < 0.5 {
				left, right := max(ra.x, rb.x), min(ra.x + ra.width, rb.x + rb.width)
				if right > left {pane_bar_add(bars, {.Vertical, {left, ra.y + ra.height, right - left, gap}})}
			}
		}
	}
}

// Joins a strip to a collinear one it meets or crosses, so a bar beside several panes stays whole.
@(private = "file")
pane_bar_add :: proc(bars: ^[dynamic]layout.Edge, bar: layout.Edge) {
	for &other in bars {
		if other.axis != bar.axis {continue}
		a, b := other.rect, bar.rect
		if bar.axis == .Horizontal {
			if a.x != b.x || b.y > a.y + a.height + a.width || a.y > b.y + b.height + b.width {continue}
			top, bottom := min(a.y, b.y), max(a.y + a.height, b.y + b.height)
			other.rect.y, other.rect.height = top, bottom - top
		} else {
			if a.y != b.y || b.x > a.x + a.width + a.height || a.x > b.x + b.width + b.height {continue}
			left, right := min(a.x, b.x), max(a.x + a.width, b.x + b.width)
			other.rect.x, other.rect.width = left, right - left
		}
		return
	}
	append(bars, bar)
}
