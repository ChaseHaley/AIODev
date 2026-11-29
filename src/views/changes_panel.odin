package views

import "cosmos:render"
import "core:fmt"
import "core:math"
import "cosmos:ui"

// The panel under the row's summary (D-114), in two columns. The left one lists the sources: a search field,
// All agents, the repository's agents grouped by when they worked (flat while searching), and the git scopes
// pinned under them. The right one shows the source picked: an agent's name, its details and Go to pane, the
// turn strip and its turns as a list; All agents the same over every agent's turns; a git scope its worktree
// chips. It opens from the row's summary and from Ctrl+K. It is laid out whether or not it is open, so the
// strip's keys and offsets never depend on it; only drawing and hit testing do.

@(private = "file")
PANEL_WIDTH :: f32(820)
@(private = "file")
PANEL_HEIGHT :: f32(460)
// The left column: its share of the panel and its bounds, its padding (top, right, bottom, left), its rows.
@(private = "file")
SOURCE_SHARE :: f32(0.36)
@(private = "file")
SOURCE_MIN :: f32(200)
@(private = "file")
SOURCE_MAX :: f32(290)
@(private = "file")
SOURCE_PAD :: [4]f32{8, 6, 6, 8}
@(private = "file")
SOURCE_ROW :: ui.HEIGHT_TOOLBAR
@(private = "file")
SOURCE_ROW_PAD :: f32(8)
@(private = "file")
SOURCE_DOT :: f32(8)
// A group caption's room above and below its text.
@(private = "file")
CAPTION_ABOVE :: f32(6)
@(private = "file")
CAPTION_BELOW :: f32(2)
// The right column's padding (top and bottom, sides) and its turn rows.
@(private = "file")
DETAIL_PAD :: [2]f32{12, 14}
@(private = "file")
TURN_ROW :: ui.HEIGHT_TOOLBAR
@(private = "file")
TURN_ROW_PAD :: f32(6)
@(private = "file")
TURN_NUMBER_WIDTH :: f32(52)
@(private = "file")
TURN_TIME_WIDTH :: f32(40)
@(private = "file")
TURN_GAP :: f32(10)
@(private = "file")
GO_TO_PANE_HEIGHT :: f32(20)
@(private = "file")
SEARCH_PLACEHOLDER :: "Search agents"
@(private = "file")
NO_MATCH :: "No agent matches"
@(private = "file")
ALL_AGENTS :: "All agents"
@(private = "file")
GO_TO_PANE :: "Go to pane"
@(private = "file")
WORKTREE_CAPTION :: "Worktree"
@(private = "file")
TURNS_CAPTION :: "Turns"
@(private = "file")
TURNS_NOTE :: "Shift+click for a run"
@(private = "file")
FOLLOWING_LABEL :: "Following the agent"
@(private = "file")
CHIP_PAD :: f32(8)

// The git scopes pinned under the agents, in order; a source row past the agents is one of them.
CHANGES_GIT_SCOPES :: [3]Changes_Scope{.Uncommitted, .Staged, .Unstaged}

// One agent as the panel lists it. Its strings are borrowed from the pane's model.
Changes_Agent :: struct {
	// Its name; the program it runs; its work tree's name, "" when it has none or the name is it; the warning
	// its newest title gives when that is an error; when it last worked ("now", "12m", "Fri").
	name, program, worktree, error, ago: string,
	turns:                               int,
	// A turn of it is open; its pane is still open.
	live, open:                          bool,
	// Its group's rank and caption.
	group:                               int,
	caption:                             string,
}

// What the left column's list holds, top to bottom in its scrolled content: a group caption or an
// agent's row. `agent` is the agent's index in view.agents, -1 for a caption; `row` is its source row
// (changes_source_row_*).
Changes_Source_Item :: struct {
	top, height: f32,
	agent, row:  int,
	caption:     string,
}

// The source rows count from the All agents row (0), through the listed agents, to the pinned git scopes.
changes_source_rows :: proc(view: ^Changes_View) -> int {
	return 1 + len(view.agent_rows) + len(CHANGES_GIT_SCOPES)
}

// What source row `row` picks: All agents, an agent (its index in view.agents) or a git scope.
changes_source_row_target :: proc(
	view: ^Changes_View, row: int,
) -> (
	scope: Changes_Scope,
	agent: int,
	ok: bool,
) {
	listed := len(view.agent_rows)
	scopes := CHANGES_GIT_SCOPES
	switch {
	case row == 0:
		return .Repository, -1, true
	case row >= 1 && row <= listed:
		return .Agent, view.agent_rows[row - 1], true
	case row > listed && row < changes_source_rows(view):
		return scopes[row - listed - 1], -1, true
	}
	return .Agent, -1, false
}

// The label of source row `row`.
changes_source_row_label :: proc(view: ^Changes_View, row: int) -> string {
	scope, agent, ok := changes_source_row_target(view, row)
	if !ok {return ""}
	if scope == .Agent {return agent < len(view.agents) ? view.agents[agent].name : ""}
	labels := CHANGES_SCOPE_LABELS
	return labels[scope]
}

// The source row of what the pane shows, -1 when its agent is not listed.
changes_source_current :: proc(view: ^Changes_View) -> int {
	switch view.scope {
	case .Repository:
		return 0
	case .Agent:
		for agent, i in view.agent_rows {
			if agent == view.source_agent {return i + 1}
		}
		return -1
	case .Uncommitted, .Staged, .Unstaged:
		for scope, i in CHANGES_GIT_SCOPES {
			if scope == view.scope {return 1 + len(view.agent_rows) + i}
		}
	}
	return -1
}

// The source row Up and Down have reached, -1 for none.
@(private = "file")
source_highlighted :: proc(view: ^Changes_View) -> int {
	if view.source_highlight < 0 || view.source_highlight >= len(view.agent_rows) {return -1}
	return view.source_highlight + 1
}

@(private = "file")
searching :: proc(view: ^Changes_View) -> bool {
	return view.source_search != nil && len(view.source_search.bytes) > 0
}

// The agent the right column shows: the pane's own, while the Agent scope shows it; -1 otherwise.
@(private = "file")
shown_agent :: proc(view: ^Changes_View) -> int {
	if view.scope != .Agent || view.source_agent < 0 || view.source_agent >= len(view.agents) {return -1}
	return view.source_agent
}

// Places the panel under the summary, from its left edge: up to PANEL_WIDTH wide and PANEL_HEIGHT tall
// inside the pane, the source column at its left and the source's details at its right.
@(private)
panel_place :: proc(
	g: ^Changes_Geometry, view: ^Changes_View, text, body: ^ui.Text, state: ^Changes_State,
) {
	s := g.scale
	area := g.area
	margin := ui.SPACE_2 * s
	width := math.round(min(PANEL_WIDTH * s, max(0, area.width - 2 * margin)))
	if width <= 2 * DETAIL_PAD[1] * s + 8 * s {return}
	right := area.x + area.width - margin - width
	x := clamp(math.round(g.summary.x), area.x + margin, max(area.x + margin, right))
	top := g.row.y + g.row.height + ui.SPACE_1 * s
	limit := area.y + area.height - margin
	if limit <= top {return}
	height := math.round(min(PANEL_HEIGHT * s, limit - top))
	g.panel = {x, top, width, height}
	column := math.round(clamp(SOURCE_SHARE * width, SOURCE_MIN * s, SOURCE_MAX * s))
	column = min(column, math.round(width / 2))
	g.source_column = {x, top, column, height}
	sources_place(g, view, text)
	details_place(g, view, text, body, state, {x + column + s, top, width - column - s, height})
}

// The left column: the search field, the All agents row, the list and the git scopes pinned at its foot.
@(private = "file")
sources_place :: proc(g: ^Changes_Geometry, view: ^Changes_View, text: ^ui.Text) {
	s := g.scale
	c := g.source_column
	pad := SOURCE_PAD
	left, inner := c.x + pad[3] * s, max(0, c.width - (pad[1] + pad[3]) * s)
	row := math.round(SOURCE_ROW * s)
	gap := ui.SPACE_1 * s
	y := c.y + pad[0] * s
	g.source_search = {left, y, inner, row}
	y += row + gap
	g.source_all = {left, y, inner, row}
	y += row + gap
	scopes := c.y + c.height - pad[2] * s - f32(len(CHANGES_GIT_SCOPES)) * row
	rule := math.round(scopes - gap - s)
	g.source_rule = {left, rule, inner, s}
	for &scope, i in g.source_scopes {scope = {left, scopes + f32(i) * row, inner, row}}
	g.source_list = {left, y, inner, max(0, rule - gap - y)}
	small := ui.text_styled(text, .Detail)
	caption := math.round((CAPTION_ABOVE + CAPTION_BELOW) * s + small.line_height)
	count := len(view.agent_rows)
	grouped := !searching(view)
	items := make([dynamic]Changes_Source_Item, 0, 2 * count + 1, context.temp_allocator)
	cursor: f32
	if count == 0 && !grouped {
		append(&items, Changes_Source_Item{0, caption + ui.SPACE_2 * s, -1, -1, NO_MATCH})
		cursor = caption + ui.SPACE_2 * s
	}
	for agent, i in view.agent_rows {
		if agent < 0 || agent >= len(view.agents) {continue}
		group := view.agents[agent].caption
		if grouped && (i == 0 || group != view.agents[view.agent_rows[i - 1]].caption) {
			append(&items, Changes_Source_Item{cursor, caption, -1, -1, group})
			cursor += caption
		}
		append(&items, Changes_Source_Item{cursor, row, agent, i + 1, ""})
		cursor += row
	}
	g.source_items = items[:]
	g.source_total = cursor
}

// The right column for the source: its heading and meta line, Install turn hooks when offered, then the turn
// strip and the turn rows of a turn scope, or a git scope's worktree chips.
@(private = "file")
details_place :: proc(
	g: ^Changes_Geometry, view: ^Changes_View, text, body: ^ui.Text, state: ^Changes_State, column: render.Rect,
) {
	s := g.scale
	pad := DETAIL_PAD
	left, inner := column.x + pad[1] * s, max(0, column.width - 2 * pad[1] * s)
	bottom := column.y + column.height - pad[0] * s
	title := ui.text_styled(text, .Title)
	small := ui.text_styled(text, .Detail)
	y := column.y + pad[0] * s
	g.detail_title = {left, y, inner, title.line_height}
	y += title.line_height
	turns := changes_scope_turns(view.scope)
	if turns {
		y += 2 * s
		line := max(small.line_height, math.round(GO_TO_PANE_HEIGHT * s))
		g.detail_meta = {left, y, inner, line}
		g.go_to_pane = meta_parts(view, &small, g.detail_meta, s).go_to_pane
		y += line + ui.SPACE_2 * s
	} else {
		y += ui.SPACE_3 * s
	}
	if view.hooks_offer {
		wide := min(math.ceil(ui.text_width(body, CHANGES_HOOKS_LABEL) + 2 * ui.SPACE_3 * s), inner)
		height := math.round(ui.HEIGHT_COMPACT * s)
		g.hooks = {left, y, wide, height}
		y += height + ui.SPACE_3 * s
	}
	caption := small.line_height
	if turns {
		g.turns_caption = {left, y, inner, caption}
		y += caption + ui.SPACE_1 * s
		control := math.round(ui.HEIGHT_COMPACT * s)
		strip_place(g, view, body, left, left + inner, y, control, state != nil ? state.strip_offset : 0)
		y += control
		title_buf: [RANGE_TITLE_BYTES]u8
		if changes_range_title(view, title_buf[:]) != "" {
			y += ui.SPACE_1 * s
			g.turn_title = {left, y, inner, body.line_height}
			y += body.line_height
		}
		y += ui.SPACE_2 * s
		if len(view.turns) > 0 && bottom > y {
			side := TURN_ROW_PAD * s
			g.turn_list = {left - side, y, inner + 2 * side, bottom - y}
		}
	} else if len(view.worktree_labels) > 0 {
		g.worktree_caption = {left, y, inner, caption}
		y += caption + ui.SPACE_1 * s
		g.worktree_chips, _ = chips_place(view.worktree_labels, body, left, y, inner, s)
	}
}

@(private = "file")
chip_width :: proc(text: ^ui.Text, label: string, scale: f32) -> f32 {
	return math.ceil(2 * CHIP_PAD * scale + ui.text_width(text, ui.clip_bytes(label, ui.CLIP_BYTES)))
}

// Flows `labels` as chips from (`x`, `y`), wrapping at `width`; returns each chip's rectangle, in temporary
// memory, and the bottom of the last row (`y` when there are none).
@(private = "file")
chips_place :: proc(
	labels: []string, text: ^ui.Text, x, y, width, scale: f32,
) -> (
	rects: []render.Rect,
	bottom: f32,
) {
	bottom = y
	if len(labels) == 0 {return}
	made, err := make([]render.Rect, len(labels), context.temp_allocator)
	if err != nil {return}
	height, gap := math.round(ui.HEIGHT_COMPACT * scale), ui.SPACE_1 * scale
	cx, cy := x, y
	for label, i in labels {
		w := min(chip_width(text, label, scale), width)
		if cx > x && cx + w > x + width {cx, cy = x, cy + height + gap}
		made[i] = {cx, cy, w, height}
		cx += w + gap
	}
	return made, cy + height
}

// Where the right column's meta line puts its parts: the agent's dot, its details, the warning mark and
// text, and Go to pane; the details fade before what follows them.
@(private = "file")
Meta_Parts :: struct {
	dot, details, warning, error, go_to_pane: render.Rect,
	text:                                     string,
}

@(private = "file")
meta_parts :: proc(
	view: ^Changes_View, small: ^ui.Text, line: render.Rect, scale: f32,
) -> (
	parts: Meta_Parts,
) {
	s := scale
	x, right := line.x, line.x + line.width
	gap := 6 * s
	buf := make([]u8, 160, context.temp_allocator)
	agent := shown_agent(view)
	if view.scope == .Repository {
		agents, turns := len(view.agents), len(view.turns)
		parts.text = fmt.bprintf(
			buf, "%d %s · %d %s", agents, agents == 1 ? "agent" : "agents", turns, turns == 1 ? "turn" : "turns",
		)
	} else if agent >= 0 {
		a := &view.agents[agent]
		dot := math.round(SOURCE_DOT * s)
		parts.dot = {x, line.y + (line.height - dot) / 2, dot, dot}
		x += dot + gap
		parts.text = agent_meta(a, buf)
	}
	trail: f32
	error_width, go_width: f32
	if agent >= 0 && view.agents[agent].error != "" {
		error_width = ui.text_width(small, view.agents[agent].error)
		trail += gap + ui.ICON_INDICATOR * s + ui.SPACE_1 * s + error_width
	}
	if agent >= 0 && view.agents[agent].open {
		go_width = math.ceil(ui.text_width(small, GO_TO_PANE) + 2 * 6 * s)
		trail += gap + go_width
	}
	width := min(ui.text_width(small, parts.text), max(0, right - trail - x))
	parts.details = {x, line.y, width, line.height}
	x += width
	if error_width > 0 {
		x += gap
		icon := ui.ICON_INDICATOR * s
		parts.warning = {x, line.y, icon, line.height}
		x += icon + ui.SPACE_1 * s
		room := max(0, right - x - (go_width > 0 ? gap + go_width : 0))
		parts.error = {x, line.y, min(error_width, room), line.height}
		x += parts.error.width
	}
	if go_width > 0 {
		x = min(x + gap, right - go_width)
		height := math.round(GO_TO_PANE_HEIGHT * s)
		parts.go_to_pane = {x, line.y + (line.height - height) / 2, go_width, height}
	}
	return
}

// "omp · pane-area-tabs · 8 turns · last 21h": the program, the work tree when it is not the name, the
// turn count and when the agent last worked, leaving out what is missing.
@(private = "file")
agent_meta :: proc(agent: ^Changes_Agent, buf: []u8) -> string {
	n := 0
	write :: proc(buf: []u8, n: ^int, part: string) {
		if part == "" {return}
		if n^ > 0 {n^ += copy(buf[n^:], " · ")}
		n^ += copy(buf[n^:], part)
	}
	write(buf, &n, ui.clip_bytes(agent.program, 40))
	write(buf, &n, ui.clip_bytes(agent.worktree, 60))
	count: [24]u8
	write(buf, &n, fmt.bprintf(count[:], "%d %s", agent.turns, agent.turns == 1 ? "turn" : "turns"))
	if agent.ago != "" {
		last: [24]u8
		write(buf, &n, fmt.bprintf(last[:], "last %s", agent.ago))
	}
	return string(buf[:n])
}

// The search field's editing box, between its search icon and its match count; false without an editor or
// a panel.
changes_source_search_box :: proc(
	g: Changes_Geometry, view: ^Changes_View, text: ^ui.Text,
) -> (
	box: ui.Field_Box,
	shown: bool,
) {
	if view.source_search == nil || g.source_search.width <= 0 {return}
	s := g.scale
	r := g.source_search
	small := ui.text_styled(text, .Detail)
	count: [16]u8
	counted := ui.text_width(&small, fmt.bprintf(count[:], "%d", len(view.agent_rows)))
	start := r.x + (SOURCE_ROW_PAD + ui.ICON_INDICATOR + 6 - ui.CONTROL_INSET) * s
	end := r.x + r.width - SOURCE_ROW_PAD * s - counted - ui.SPACE_1 * s
	return ui.field_box_standard(view.source_search, text, {start, r.y, max(0, end - start), r.height}, s), true
}

// The list's room and the content it scrolls over.
@(private)
changes_sources_extent :: proc(g: Changes_Geometry, state: ^Changes_State) -> ui.Scroll_Extent {
	return {int(math.ceil(g.source_total)), int(g.source_list.height), state.source_scroll}
}

@(private = "file")
sources_limit :: proc(g: Changes_Geometry) -> int {
	return max(0, int(math.ceil(g.source_total)) - int(g.source_list.height))
}

// The source list's scrollbar in `bar_state`'s look; `visible` is false when its rows fit.
changes_sources_scrollbar :: proc(
	state: ^Changes_State, g: Changes_Geometry, bar_state := ui.Scrollbar_State.Collapsed,
) -> (bar: ui.Scrollbar, visible: bool) {
	if g.source_list.height <= 0 {return}
	return ui.scrollbar_layout(g.source_list, changes_sources_extent(g, state), bar_state, g.scale)
}

// One page of a held track press toward (x, y) on the source list's scrollbar; see scrollbar_page.
changes_sources_page :: proc(
	state: ^Changes_State, g: Changes_Geometry, x, y: f32, side: ui.Scroll_Side,
) -> ui.Scroll_Page {
	bar, visible := changes_sources_scrollbar(state, g)
	if !visible {return .Off_Track}
	offset, result := ui.scrollbar_page(bar, x, y, side)
	if result == .Paged {state.source_scroll = offset}
	return result
}

// Scrolls the source list by `delta` pixels; true when it moved.
changes_scroll_sources :: proc(state: ^Changes_State, g: Changes_Geometry, delta: int) -> bool {
	before := state.source_scroll
	state.source_scroll = clamp(before + delta, 0, sources_limit(g))
	return state.source_scroll != before
}

// Scrolls the source list just far enough to show source row `row` whole; true when it moved. A row that
// is not in the list (All agents, a git scope) moves nothing.
changes_source_reveal :: proc(state: ^Changes_State, g: Changes_Geometry, row: int) -> bool {
	for item in g.source_items {
		if item.row != row || item.agent < 0 {continue}
		target := state.source_scroll
		visible := g.source_list.height
		if item.top < f32(target) {
			target = int(item.top)
		} else if item.top + item.height > f32(target) + visible {
			target = int(math.ceil(item.top + item.height - visible))
		}
		target = clamp(target, 0, sources_limit(g))
		moved := target != state.source_scroll
		state.source_scroll = target
		return moved
	}
	return false
}

// Source row `row` as drawn, cut to the list's room; empty for a row out of view.
changes_source_row_rect :: proc(
	g: Changes_Geometry, state: ^Changes_State, view: ^Changes_View, row: int,
) -> render.Rect {
	if row == 0 {return g.source_all}
	listed := len(view.agent_rows)
	if row > listed && row < changes_source_rows(view) {return g.source_scopes[row - listed - 1]}
	for item in g.source_items {
		if item.row != row || item.agent < 0 {continue}
		return clip_rect(item_rect(g, state, item), g.source_list)
	}
	return {}
}

@(private = "file")
item_rect :: proc(g: Changes_Geometry, state: ^Changes_State, item: Changes_Source_Item) -> render.Rect {
	list := g.source_list
	return {list.x, list.y + item.top - f32(state.source_scroll), list.width, item.height}
}

@(private = "file")
clip_rect :: proc(r, to: render.Rect) -> render.Rect {
	x0, y0 := max(r.x, to.x), max(r.y, to.y)
	x1, y1 := min(r.x + r.width, to.x + to.width), min(r.y + r.height, to.y + to.height)
	if x1 <= x0 || y1 <= y0 {return {}}
	return {x0, y0, x1 - x0, y1 - y0}
}

// What lies at the point inside the open panel: the search field, a source row, Go to pane, the hooks
// button, a worktree chip, the strip and a turn row; nothing on its padding, a caption or a disabled step
// button.
@(private)
panel_hit :: proc(
	g: Changes_Geometry, view: ^Changes_View, state: ^Changes_State, x, y: f32,
) -> Changes_Hit {
	if render.rect_contains(g.source_search, x, y) {return {.Source_Search, 0, 0}}
	if render.rect_contains(g.source_all, x, y) {return {.Source_Row, 0, 0}}
	if render.rect_contains(g.source_list, x, y) {
		for item in g.source_items {
			if item.agent >= 0 && render.rect_contains(item_rect(g, state, item), x, y) {
				return {.Source_Row, item.row, 0}
			}
		}
		return {}
	}
	listed := len(view.agent_rows)
	for scope, i in g.source_scopes {
		if render.rect_contains(scope, x, y) {return {.Source_Row, listed + 1 + i, 0}}
	}
	if render.rect_contains(g.go_to_pane, x, y) {return {.Go_To_Pane, 0, 0}}
	if render.rect_contains(g.hooks, x, y) {return {.Hooks, 0, 0}}
	for chip, i in g.worktree_chips {
		if render.rect_contains(chip, x, y) {return {.Worktree_Chip, i, 0}}
	}
	back, forward := changes_step_enabled(view)
	if render.rect_contains(g.step_back, x, y) {return back ? {.Step_Back, 0, 0} : {}}
	if render.rect_contains(g.step_forward, x, y) {return forward ? {.Step_Forward, 0, 0} : {}}
	older := changes_strip_marker_rect(g, state, view, false)
	newer := changes_strip_marker_rect(g, state, view, true)
	if render.rect_contains(older, x, y) {return {.Strip_Older, 0, 0}}
	if render.rect_contains(newer, x, y) {return {.Strip_Newer, 0, 0}}
	if render.rect_contains(g.strip, x, y) {
		if bar := strip_bar_at(g, state, view, x); bar >= 0 {return {.Strip_Bar, bar, 0}}
		return {}
	}
	if render.rect_contains(g.turn_list, x, y) {
		if row := turn_list_row_at(g, state, view, y); row >= 0 {return {.Turn_Row, row, 0}}
	}
	return {}
}

// A section's caption: faint sentence case at the left and an optional note at the right.
@(private = "file")
caption_draw :: proc(
	list: ^render.Draw_List, small: ^ui.Text, theme: Theme, rect: render.Rect, label, note: string, scale: f32,
) -> render.Build_Status {
	if rect.width <= 0 {return .Ok}
	note_width := note != "" ? ui.text_width(small, note) : 0
	room := rect.width - (note_width > 0 ? note_width + ui.SPACE_2 * scale : 0)
	if status := ui.draw_fading_text(small, list, label, rect.x, rect.y + small.ascent, theme.faint, room);
	   status != .Ok {return status}
	if note_width <= 0 {return .Ok}
	return ui.draw_text(small, list, note, rect.x + rect.width - note_width, rect.y + small.ascent, theme.faint)
}

// A worktree chip: its label on a faint fill that deepens under the pointer; the current one has the
// selection fill and full-strength text.
@(private = "file")
chip_draw :: proc(
	list: ^render.Draw_List,
	body: ^ui.Text,
	theme: Theme,
	rect: render.Rect,
	label: string,
	current: bool,
	hit: Changes_Hit,
	state: ^Changes_State,
	scale: f32,
	pointer: [2]f32,
) -> render.Build_Status {
	if rect.width <= 0 {return .Ok}
	hover, press := changes_lit(state, hit)
	radius := ui.RADIUS_CONTROL * scale
	if !current {
		ui.draw_rect(list, {rect = rect, color = theme.hover, radius = radius})
		fill := theme.pressed
		fill.a *= clamp(hover, 0, 1)
		ui.draw_rect(list, {rect = rect, color = fill, radius = radius})
	}
	b := ui.Button {
		rect     = rect,
		hover    = hover,
		press    = press,
		radius   = ui.RADIUS_CONTROL,
		surface  = .Flat_Unfilled,
		selected = current,
	}
	face, ink, err := ui.button_draw(list, theme, b, scale, pointer)
	if err != .None {return .Ok}
	x := face.x + CHIP_PAD * scale
	return ui.draw_fading_text(
		body, list, ui.clip_bytes(label, ui.CLIP_BYTES), x, ui.baseline_in(face.y, face.height, body), ink,
		face.x + face.width - CHIP_PAD * scale - x,
	)
}

// The "Install turn hooks" button.
@(private = "file")
hooks_draw :: proc(
	list: ^render.Draw_List,
	text: ^ui.Text,
	theme: Theme,
	g: Changes_Geometry,
	state: ^Changes_State,
	pointer: [2]f32,
) -> render.Build_Status {
	if g.hooks.width <= 0 {return .Ok}
	s := g.scale
	radius := ui.RADIUS_CONTROL * s
	ui.draw_rect(list, {rect = g.hooks, color = theme.surface, radius = radius})
	ui.draw_rect(list, {rect = g.hooks, color = theme.border, radius = radius, stroke = s})
	hover, press := changes_lit(state, {.Hooks, 0, 0})
	b := ui.Button{rect = g.hooks, hover = hover, press = press, radius = ui.RADIUS_CONTROL,
		surface = .Flat_Unfilled}
	face, _, err := ui.button_draw(list, theme, b, s, pointer)
	if err != .None {return .Ok}
	body := ui.text_styled(text, .Body)
	inset := ui.CONTROL_INSET * s
	width := min(ui.text_width(&body, CHANGES_HOOKS_LABEL), max(0, face.width - 2 * inset))
	baseline := ui.baseline_in(face.y, face.height, &body)
	return ui.draw_text(
		&body, list, CHANGES_HOOKS_LABEL, face.x + (face.width - width) / 2, baseline, theme.text,
		max(1, face.width - 2 * inset),
	)
}

// An agent's mark: its tint's dot, or the working spinner in its tint while it has a turn open.
@(private = "file")
agent_mark_draw :: proc(
	list: ^render.Draw_List, rect: render.Rect, tint: render.Color, live: bool, phase, scale: f32,
) {
	if rect.width <= 0 {return}
	if live {
		size := math.round(10 * scale)
		spinner := render.Rect{rect.x + (rect.width - size) / 2, rect.y + (rect.height - size) / 2, size, size}
		ui.spinner_draw(list, spinner, tint, phase)
		return
	}
	ui.draw_rect(list, {rect = rect, color = tint, radius = rect.width / 2})
}

// The fill behind a row: the selection fill for the current one, the hover fill under the pointer or the
// keys' highlight.
@(private = "file")
row_fill_draw :: proc(
	list: ^render.Draw_List, theme: Theme, rect: render.Rect, current, lit: bool, scale: f32,
) {
	if !current && !lit {return}
	fill := current ? theme.selection : theme.hover
	ui.draw_rect(list, {rect = rect, color = fill, radius = ui.RADIUS_CONTROL * scale})
}

// One source row: its mark, its label fading before what follows it, an agent's warning mark when its newest
// title is an error, and the text at its right (when an agent worked, or All agents' count).
@(private = "file")
source_row_draw :: proc(
	list: ^render.Draw_List,
	body, small: ^ui.Text,
	theme: Theme,
	rect: render.Rect,
	label, trailing: string,
	tint: render.Color,
	live, warned, current, lit: bool,
	phase, scale: f32,
) -> render.Build_Status {
	s := scale
	row_fill_draw(list, theme, rect, current, lit, s)
	pad := SOURCE_ROW_PAD * s
	dot := math.round(SOURCE_DOT * s)
	mark := render.Rect{rect.x + pad, rect.y + (rect.height - dot) / 2, dot, dot}
	agent_mark_draw(list, mark, tint, live, phase, s)
	x := mark.x + dot + ui.SPACE_2 * s
	right := rect.x + rect.width - pad
	if trailing != "" {
		width := ui.text_width(small, trailing)
		baseline := ui.baseline_in(rect.y, rect.height, small)
		if status := ui.draw_text(small, list, trailing, right - width, baseline, theme.faint); status != .Ok {
			return status
		}
		right -= width + ui.SPACE_2 * s
	}
	if warned {
		icon := ui.ICON_INDICATOR * s
		warning := render.Rect{right - icon, rect.y, icon, rect.height}
		ui.icon_draw(list, .Warning, warning, theme.warning, ui.ICON_INDICATOR, s)
		right -= icon + ui.SPACE_1 * s
	}
	return ui.draw_fading_text(
		body, list, ui.clip_bytes(label, ui.CLIP_BYTES), x, ui.baseline_in(rect.y, rect.height, body), theme.text,
		max(0, right - x),
	)
}

// The left column: the search field with its icon and match count, All agents, the list under its group
// captions with the shared scrollbar, and the git scopes under a hairline.
@(private = "file")
sources_draw :: proc(
	list: ^render.Draw_List,
	text: ^ui.Text,
	theme: Theme,
	g: Changes_Geometry,
	view: ^Changes_View,
	state: ^Changes_State,
	pointer: [2]f32,
	phase: f32,
) -> (
	status: render.Build_Status,
	spinning: bool,
) {
	s := g.scale
	body := ui.text_styled(text, .Body)
	small := ui.text_styled(text, .Detail)
	column := g.source_column
	ui.draw_rect(list, {rect = {column.x + column.width, column.y, s, column.height}, color = theme.border})
	field := g.source_search
	ui.box_draw(list, field, theme, true, s)
	icon := ui.ICON_INDICATOR * s
	pad := SOURCE_ROW_PAD * s
	ui.icon_draw(list, .Search, {field.x + pad, field.y, icon, field.height}, theme.faint, ui.ICON_INDICATOR, s)
	count_buf: [16]u8
	count := fmt.bprintf(count_buf[:], "%d", len(view.agent_rows))
	count_width := ui.text_width(&small, count)
	baseline := ui.baseline_in(field.y, field.height, &small)
	status = ui.draw_text(&small, list, count, field.x + field.width - pad - count_width, baseline, theme.faint)
	if status != .Ok {return}
	if box, shown := changes_source_search_box(g, view, text); shown {
		if status = ui.field_box_draw(box, list, theme, ui.field_box_baseline(box), true, SEARCH_PLACEHOLDER);
		   status != .Ok {return}
	}
	current := changes_source_current(view)
	highlighted := source_highlighted(view)
	agents_buf: [16]u8
	all := fmt.bprintf(agents_buf[:], "%d", len(view.agents))
	status = source_row_draw(
		list, &body, &small, theme, g.source_all, ALL_AGENTS, all, theme.accent, false, false, current == 0,
		state.hover == {.Source_Row, 0, 0}, phase, s,
	)
	if status != .Ok {return}
	if g.source_list.height > 0 {
		clip, opened := ui.clip_scope_open(list, g.source_list)
		if opened {
			for item in g.source_items {
				r := item_rect(g, state, item)
				if r.y + r.height <= g.source_list.y || r.y >= g.source_list.y + g.source_list.height {continue}
				if item.agent < 0 {
					status = ui.draw_fading_text(
						&small, list, item.caption, r.x + pad, r.y + CAPTION_ABOVE * s + small.ascent, theme.faint,
						r.width - 2 * pad,
					)
				} else {
					a := &view.agents[item.agent]
					lit := state.hover == {.Source_Row, item.row, 0} || highlighted == item.row
					status = source_row_draw(
						list, &body, &small, theme, r, a.name, a.ago, source_tint(theme, item.agent), a.live,
						a.error != "", current == item.row, lit, phase, s,
					)
					spinning = spinning || a.live
				}
				if status != .Ok {break}
			}
			ui.clip_scope_close(list, clip)
			if status != .Ok {return}
		}
		if bar, shown := changes_sources_scrollbar(state, g); shown {
			over := render.rect_contains(bar.track, pointer.x, pointer.y)
			bar_state := ui.scrollbar_state(over, state.source_bar)
			if drawn, visible := changes_sources_scrollbar(state, g, bar_state); visible {
				ui.scrollbar_draw(list, theme, drawn, bar_state)
			}
		}
	}
	ui.draw_rect(list, {rect = g.source_rule, color = theme.border})
	listed := len(view.agent_rows)
	labels := CHANGES_SCOPE_LABELS
	for scope, i in CHANGES_GIT_SCOPES {
		row := listed + 1 + i
		status = source_row_draw(
			list, &body, &small, theme, g.source_scopes[i], labels[scope], "", theme.faint, false, false,
			current == row, state.hover == {.Source_Row, row, 0}, phase, s,
		)
		if status != .Ok {return}
	}
	return
}

// The right column's heading and meta line: the source's name, then for an agent its dot or spinner, its
// details, its warning and Go to pane, or for All agents its counts.
@(private = "file")
heading_draw :: proc(
	list: ^render.Draw_List,
	text: ^ui.Text,
	theme: Theme,
	g: Changes_Geometry,
	view: ^Changes_View,
	state: ^Changes_State,
	pointer: [2]f32,
	phase: f32,
) -> (
	status: render.Build_Status,
	spinning: bool,
) {
	s := g.scale
	title := ui.text_styled(text, .Title)
	small := ui.text_styled(text, .Detail)
	labels := CHANGES_SCOPE_LABELS
	name := view.scope == .Agent ? view.source_label : labels[view.scope]
	r := g.detail_title
	heading := ui.clip_bytes(name, ui.CLIP_BYTES)
	status = ui.draw_fading_text(&title, list, heading, r.x, r.y + title.ascent, theme.text, r.width)
	if status != .Ok || g.detail_meta.width <= 0 {return}
	parts := meta_parts(view, &small, g.detail_meta, s)
	agent := shown_agent(view)
	if agent >= 0 {
		live := view.agents[agent].live
		agent_mark_draw(list, parts.dot, source_tint(theme, agent), live, phase, s)
		spinning = live
	}
	baseline := ui.baseline_in(g.detail_meta.y, g.detail_meta.height, &small)
	details := parts.details
	status = ui.draw_fading_text(&small, list, parts.text, details.x, baseline, theme.muted, details.width)
	if status != .Ok {return}
	if parts.warning.width > 0 {
		ui.icon_draw(list, .Warning, parts.warning, theme.warning, ui.ICON_INDICATOR, s)
		status = ui.draw_fading_text(
			&small, list, view.agents[agent].error, parts.error.x, baseline, theme.muted, parts.error.width,
		)
		if status != .Ok {return}
	}
	if parts.go_to_pane.width > 0 {
		hover, press := changes_lit(state, {.Go_To_Pane, 0, 0})
		b := ui.Button {
			rect    = parts.go_to_pane,
			hover   = hover,
			press   = press,
			radius  = ui.RADIUS_CONTROL,
			surface = .Flat_Unfilled,
		}
		face, _, err := ui.button_draw(list, theme, b, s, pointer)
		if err != .None {return}
		width := ui.text_width(&small, GO_TO_PANE)
		status = ui.draw_text(
			&small, list, GO_TO_PANE, face.x + (face.width - width) / 2, ui.baseline_in(face.y, face.height, &small),
			theme.accent,
		)
	}
	return
}

// One turn row: its agent's dot in All agents, "Turn N", its title or file count, +A −R and when it ended
// (the spinner while it is open).
@(private = "file")
turn_row_draw :: proc(
	list: ^render.Draw_List,
	body, small: ^ui.Text,
	theme: Theme,
	row: render.Rect,
	view: ^Changes_View,
	index: int,
	phase, scale: f32,
) -> (
	status: render.Build_Status,
	spinning: bool,
) {
	s := scale
	turn := &view.turns[index]
	x := row.x + TURN_ROW_PAD * s
	right := row.x + row.width - TURN_ROW_PAD * s
	gap := TURN_GAP * s
	baseline := ui.baseline_in(row.y, row.height, body)
	small_baseline := ui.baseline_in(row.y, row.height, small)
	if view.scope == .Repository {
		dot := math.round(SOURCE_DOT * s)
		tint := turn.agent >= 0 ? source_tint(theme, turn.agent) : theme.faint
		ui.draw_rect(list, {rect = {x, row.y + (row.height - dot) / 2, dot, dot}, color = tint, radius = dot / 2})
		x += dot + gap
	}
	time := math.round(TURN_TIME_WIDTH * s)
	if turn.live {
		size := ui.ICON_INDICATOR * s
		mark := render.Rect{right - size, row.y, size, row.height}
		if status = status_glyph_draw(list, body, theme, mark, WORKING_MARK, phase, s); status != .Ok {return}
		spinning = true
	} else if turn.ago != "" {
		width := ui.text_width(small, turn.ago)
		status = ui.draw_text(small, list, turn.ago, right - width, small_baseline, theme.faint)
		if status != .Ok {return}
	}
	right -= time + gap
	left: f32
	left, status = stats_draw(list, small, theme, right, small_baseline, turn.added, turn.removed, s)
	if status != .Ok {return}
	number: [24]u8
	label := fmt.bprintf(number[:], "Turn %d", len(view.turns) - index)
	if turn.between {label = "Between"}
	status = ui.draw_fading_text(body, list, label, x, baseline, theme.muted, TURN_NUMBER_WIDTH * s)
	if status != .Ok {return}
	x += math.round(TURN_NUMBER_WIDTH * s) + gap
	title, ink := turn.title, theme.text
	files: [64]u8
	if turn.between {
		title, ink = "Changes between turns", theme.muted
	} else if title == "" {
		noun := turn.files == 1 ? "file" : "files"
		title = turn.failed ? fmt.bprintf(files[:], "%d %s · ended with an error", turn.files, noun) :
			fmt.bprintf(files[:], "%d %s", turn.files, noun)
		ink = theme.faint
	}
	room := max(0, left - gap - x)
	status = ui.draw_fading_text(body, list, ui.clip_bytes(title, ui.CLIP_BYTES), x, baseline, ink, room)
	return
}

// The turn rows under the strip, newest first: the selected run on the selection fill, the row under the
// pointer on the hover fill, scrolled with the shared scrollbar.
@(private = "file")
turn_rows_draw :: proc(
	list: ^render.Draw_List,
	text: ^ui.Text,
	theme: Theme,
	g: Changes_Geometry,
	view: ^Changes_View,
	state: ^Changes_State,
	pointer: [2]f32,
	phase: f32,
) -> (
	status: render.Build_Status,
	spinning: bool,
) {
	rows := g.turn_list
	if rows.width <= 0 || rows.height <= 0 || g.turn_row <= 0 {return .Ok, false}
	s := g.scale
	clip, opened := ui.clip_scope_open(list, rows)
	if !opened {return .Ok, false}
	body := ui.text_styled(text, .Body)
	small := ui.text_styled(text, .Detail)
	scroll := f32(state.turn_list_scroll)
	count := len(view.turns)
	first := max(0, int(scroll / g.turn_row))
	last := min(count - 1, int((scroll + rows.height) / g.turn_row))
	for i := first; i <= last; i += 1 {
		row := render.Rect{rows.x, rows.y - scroll + f32(i) * g.turn_row, rows.width, g.turn_row}
		selected := view.first >= 0 && i >= view.first && i <= view.last
		row_fill_draw(list, theme, row, selected, state.hover == {.Turn_Row, i, 0}, s)
		spun: bool
		status, spun = turn_row_draw(list, &body, &small, theme, row, view, i, phase, s)
		spinning = spinning || spun
		if status != .Ok {break}
	}
	ui.clip_scope_close(list, clip)
	if status != .Ok {return}
	if track, shown := changes_turn_list_scrollbar(state, g, view); shown {
		over := render.rect_contains(track.track, pointer.x, pointer.y)
		bar_state := ui.scrollbar_state(over, state.turn_list_bar)
		if bar, drawn := changes_turn_list_scrollbar(state, g, view, bar_state); drawn {
			ui.scrollbar_draw(list, theme, bar, bar_state)
		}
	}
	return
}

// Draws the open panel over the pane, clipped to it.
@(private)
changes_panel_draw :: proc(
	list: ^render.Draw_List,
	text: ^ui.Text,
	theme: Theme,
	g: Changes_Geometry,
	view: ^Changes_View,
	state: ^Changes_State,
	pointer: [2]f32,
	phase: f32,
) -> (
	status: render.Build_Status,
	spinning: bool,
) {
	if !state.panel_open || g.panel.width <= 0 || g.panel.height <= 0 {return .Ok, false}
	s := g.scale
	outer, opened := ui.clip_scope_open(list, g.area)
	if !opened {return .Ok, false}
	defer ui.clip_scope_close(list, outer)
	if ui.panel_draw(list, ui.popover_panel(g.panel, s), theme) != .None {return .Ok, false}
	inner, held := ui.clip_scope_open(list, g.panel, ui.RADIUS_OVERLAY * s)
	if !held {return .Ok, false}
	defer ui.clip_scope_close(list, inner)
	small := ui.text_styled(text, .Detail)
	body := ui.text_styled(text, .Body)
	spun: bool
	status, spun = sources_draw(list, text, theme, g, view, state, pointer, phase)
	spinning = spun
	if status != .Ok {return}
	status, spun = heading_draw(list, text, theme, g, view, state, pointer, phase)
	spinning = spinning || spun
	if status != .Ok {return}
	if status = hooks_draw(list, text, theme, g, state, pointer); status != .Ok {return}
	if g.worktree_caption.width > 0 {
		note := view.following ? FOLLOWING_LABEL : ""
		status = caption_draw(list, &small, theme, g.worktree_caption, WORKTREE_CAPTION, note, s)
		if status != .Ok {return}
		for chip, i in g.worktree_chips {
			status = chip_draw(
				list, &body, theme, chip, view.worktree_labels[i], i == view.worktree_current,
				{.Worktree_Chip, i, 0}, state, s, pointer,
			)
			if status != .Ok {return}
		}
	}
	if g.turns_caption.width > 0 {
		status = caption_draw(list, &small, theme, g.turns_caption, TURNS_CAPTION, TURNS_NOTE, s)
		if status != .Ok {return}
		status, spun = strip_row_draw(list, text, theme, g, view, state, pointer, phase)
		spinning = spinning || spun
		if status != .Ok {return}
		title_buf: [RANGE_TITLE_BYTES]u8
		title := changes_range_title(view, title_buf[:])
		if title != "" && g.turn_title.width > 0 {
			status = ui.draw_fading_text(
				&body, list, title, g.turn_title.x, ui.baseline_in(g.turn_title.y, g.turn_title.height, &body),
				theme.muted, g.turn_title.width,
			)
			if status != .Ok {return}
		}
		status, spun = turn_rows_draw(list, text, theme, g, view, state, pointer, phase)
		spinning = spinning || spun
	}
	return
}
