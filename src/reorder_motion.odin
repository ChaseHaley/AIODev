package main

// Row reordering as the workspace picker and the document menu animate it (D-069): the row a press lifted
// follows the pointer, the rows between its slot and the one it hovers over shift one slot to open the gap
// it would drop into, and every row eases into its slot once it is let go.

@(require_results)
reorder_slot :: proc(index, from, to: int, lifted: bool) -> int {
	if !lifted {return index}
	switch {
	case from < to && index > from && index <= to: return index - 1
	case to < from && index >= to && index < from: return index + 1
	}
	return index
}

@(require_results)
reorder_follow :: proc(
	y, first_slot_top, height, grab: f32,
	first_slot, first, last: int,
) -> f32 {
	return clamp(f32(first_slot) + (y - first_slot_top) / height - grab, f32(first), f32(last))
}
