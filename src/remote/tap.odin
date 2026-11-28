package remote

// Taps on terminal rows from the phone, for programs that do not report the mouse (WORK-691). In a
// list drawn with a pointer, such as `❯ 1. Yes`, a tap moves the selection to the tapped item, or
// chooses the item when it is already selected. Anything else is left alone.

// One viewport row of the terminal.
Tap_Row :: struct {
	// One entry per column: the cell's text, "" or " " when blank.
	cells:     []string,
	// The visible terminal cursor is on this row.
	cursor:    bool,
	// Most of the row's text is drawn inverse or on a background colour.
	highlight: bool,
}

Tap_Action :: enum u8 {
	None,
	Move,
	Select,
}

Tap_Plan :: struct {
	action: Tap_Action,
	// Items to move the selection by; negative moves up.
	steps:  int,
}

@(private, rodata)
TAP_POINTERS := [?]string{"❯", "›", "▸", "▶", "►"}
@(private, rodata)
TAP_RADIO_ON := [?]string{"●", "◉"}
@(private, rodata)
TAP_RADIO_OFF := [?]string{"○", "◯"}
// Side frames a list may be drawn in; they read as blanks.
@(private, rodata)
TAP_FRAMES := [?]string{"│", "┃", "║"}

// What a tap on viewport row `tapped` does. The selected item is the one row led by a pointer or a
// filled radio mark, or failing that the one highlighted row. Its list is the run of rows around it
// that lead no further left than its pointer; an item starts where the selected item's text does,
// or at an empty radio mark, and the rows below an item until the next belong to it. A tap outside
// that list, a list holding the cursor (the program's own input line) and a lone `●` (a bullet,
// not a radio list) plan nothing.
@(require_results)
tap_plan :: proc(rows: []Tap_Row, tapped: int) -> Tap_Plan {
	if tapped < 0 || tapped >= len(rows) {return {}}
	selected := -1
	for row, i in rows {
		if row.cursor {continue}
		lead := tap_lead(row)
		if lead < 0 || !tap_marks_selection(row.cells[lead]) {continue}
		if selected >= 0 {return {}}
		selected = i
	}
	if selected < 0 {
		for row, i in rows {
			if !row.highlight || row.cursor {continue}
			if selected >= 0 {return {}}
			selected = i
		}
		if selected < 0 {return {}}
	}
	marker := tap_lead(rows[selected])
	glyph := rows[selected].cells[marker]
	text := tap_marks_selection(glyph) ? tap_lead(rows[selected], marker + 1) : marker
	first, last := selected, selected
	for first > 0 && tap_lead(rows[first - 1]) >= marker {first -= 1}
	for last < len(rows) - 1 && tap_lead(rows[last + 1]) >= marker {last += 1}
	if tapped < first || tapped > last {return {}}
	list := rows[first:last + 1]
	unselected := false
	for row in list {
		if row.cursor {return {}}
		if tap_radio_off(row, marker) {unselected = true}
	}
	if tap_one_of(glyph, TAP_RADIO_ON[:]) && !unselected {return {}}
	items, selected_item, tapped_item := 0, -1, -1
	for row, i in list {
		at := first + i
		lead := tap_lead(row)
		if at == selected || (text >= 0 && lead == text) || tap_radio_off(row, marker) {items += 1}
		if at == selected {selected_item = items - 1}
		if at == tapped {tapped_item = items - 1}
	}
	if tapped_item < 0 {return {}}
	steps := tapped_item - selected_item
	if steps == 0 {return {action = .Select}}
	return {action = .Move, steps = steps}
}

@(private, require_results)
tap_marks_selection :: proc(glyph: string) -> bool {
	return tap_one_of(glyph, TAP_POINTERS[:]) || tap_one_of(glyph, TAP_RADIO_ON[:])
}

@(private, require_results)
tap_radio_off :: proc(row: Tap_Row, marker: int) -> bool {
	return tap_lead(row) == marker && tap_one_of(row.cells[marker], TAP_RADIO_OFF[:])
}

// The first column from `from` that holds text, skipping blanks and side frames; -1 when none does.
@(private, require_results)
tap_lead :: proc(row: Tap_Row, from := 0) -> int {
	for col in max(from, 0) ..< len(row.cells) {
		cell := row.cells[col]
		if cell == "" || cell == " " || tap_one_of(cell, TAP_FRAMES[:]) {continue}
		return col
	}
	return -1
}

@(private, require_results)
tap_one_of :: proc(glyph: string, set: []string) -> bool {
	for s in set {
		if glyph == s {return true}
	}
	return false
}
