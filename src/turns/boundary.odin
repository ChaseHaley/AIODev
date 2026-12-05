package turns

// What a pane reported that can open or close its turn. Working..Cleared come from the program's status
// (OSC 7501), Prompt and Stop from harness hooks, and Ended when the pane's program exited.
Pane_Signal :: enum u8 {
	Working,
	Blocked,
	Done,
	Idle,
	Error,
	Cleared,
	Prompt,
	Stop,
	Ended,
}

// The turn a pane is in. After an End boundary `started`, `sources` and `end_state` still describe the
// turn that just closed, until the next Begin replaces them.
Pane_Turn :: struct {
	open:      bool,
	started:   i64,
	sources:   bit_set[Signal_Source],
	end_state: End_State,
}

Boundary :: enum u8 {
	None,
	Begin,
	End,
}

// Moves the pane's turn by one signal and says whether that opened or closed it. Blocked means the
// agent waits for the user inside the same turn, so it never ends one.
pane_turn_signal :: proc(p: ^Pane_Turn, signal: Pane_Signal, now: i64) -> Boundary {
	source: bit_set[Signal_Source]
	switch signal {
	case .Working, .Blocked, .Done, .Idle, .Error, .Cleared:
		source = {.Status}
	case .Prompt, .Stop:
		source = {.Hooks}
	case .Ended:
	}
	if !p.open {
		if signal != .Working && signal != .Prompt {return .None}
		p.open = true
		p.started = now
		p.sources = source
		p.end_state = .Unknown
		return .Begin
	}
	switch signal {
	case .Working, .Prompt, .Blocked:
		p.sources += source
		return .None
	case .Done, .Stop:
		p.end_state = .Done
	case .Idle:
		p.end_state = .Idle
	case .Error:
		p.end_state = .Error
	case .Cleared, .Ended:
		p.end_state = .Ended
	}
	p.sources += source
	p.open = false
	return .End
}

Status_State :: enum u8 {
	Idle,
	Working,
	Done,
	Blocked,
	Error,
}

// Whether a record with `id` may be the pane's main one: the agent itself, or a top-level record rather
// than a subagent's.
@(require_results)
main_candidate :: proc(id: string) -> bool {
	return id == "" || !contains_slash(id)
}

// Whether a record updated at `updated` displaces the best one so far. The agent's own record (an empty
// id) beats every other; otherwise the most recently updated top-level record wins, the earlier one on a
// tie.
@(require_results)
main_beats :: proc(id: string, updated: i64, best_id: string, best_updated: i64) -> bool {
	if id == "" {return best_id != ""}
	if best_id == "" {return false}
	return updated > best_updated
}

@(private)
contains_slash :: proc(s: string) -> bool {
	for i in 0 ..< len(s) {
		if s[i] == '/' {return true}
	}
	return false
}

// The signal for a change of the main status between two snapshots, or ok = false for none.
@(require_results)
status_signal :: proc(
	before: Status_State,
	had_before: bool,
	after: Status_State,
	has_after: bool,
) -> (Pane_Signal, bool) {
	if !has_after {return .Cleared, had_before}
	if had_before && before == after {return {}, false}
	switch after {
	case .Working:
		return .Working, true
	case .Blocked:
		return .Blocked, true
	case .Done:
		return .Done, true
	case .Idle:
		return .Idle, true
	case .Error:
		return .Error, true
	}
	return {}, false
}
