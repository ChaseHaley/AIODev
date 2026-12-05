package agent

import "aio:localpath"
import "aio:turns"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"

// Installing hooks. Claude Code's settings.json and Codex's hooks.json share the shape
// {"hooks": {"<Event>": [{"matcher": ..., "hooks": [{"type": "command", "command": ...}]}]}}.
// Antigravity's hooks.json names each hook, {"<name>": {"<Event>": [...]}}, and AIODev's is AGY_HOOK_NAME;
// a tool event there takes such groups, but any other event takes its handlers directly,
// [{"type": "command", "command": ...}], because agy refuses a group on them. The new group or handler
// is spliced into the user's text, so the rest of the file keeps its formatting and member order.

Hooks_Layout :: enum u8 {
	// {"hooks": {"<Event>": [group]}}: Claude Code and Codex.
	Grouped,
	// {AGY_HOOK_NAME: {"<Event>": [group or handler]}}: Antigravity.
	Named,
}

// The name of AIODev's hook in Antigravity's hooks.json.
AGY_HOOK_NAME :: "aiodev"

// A turn hook AIODev installs: the settings event it runs on, the matcher of its tool group ("" for
// none) and the word after `turn-hook <harness>`.
Turn_Hook :: struct {
	event, matcher: string,
	word:           turns.Hook_Kind,
}

// Where AIODev installs a harness's hooks, and how its shell runs a quoted program.
Harness_Hooks :: struct {
	// The variable that moves the settings folder, else the folder in the user's home.
	variable, folder: string,
	file:             string,
	layout:           Hooks_Layout,
	// The event its session hook takes: agy has no SessionStart.
	session_event:    string,
	// Codex runs hooks in PowerShell, which needs the call operator before a quoted program.
	call_operator:    bool,
	// The word its hooks pass `aio turn-hook`; None when AIODev installs no hooks for it.
	hook:             turns.Hook_Harness,
}

HARNESS_HOOKS :: [Harness]Harness_Hooks {
	.None   = {},
	.Claude = {
		variable = "CLAUDE_CONFIG_DIR",
		folder = ".claude",
		file = "settings.json",
		layout = .Grouped,
		session_event = "SessionStart",
		hook = .Claude,
	},
	.Codex = {
		variable = "CODEX_HOME",
		folder = ".codex",
		file = "hooks.json",
		layout = .Grouped,
		session_event = "SessionStart",
		call_operator = true,
		hook = .Codex,
	},
	.Omp = {},
	// Antigravity shares hooks.json with its app and IDE, and no variable moves it.
	.Agy = {
		folder = ".gemini/config",
		file = "hooks.json",
		layout = .Named,
		session_event = "PreInvocation",
		hook = .Agy,
	},
}

TURN_HOOK_COUNT :: 5
#assert(TURN_HOOK_COUNT == len(turns.Hook_Kind))

// The words the installers write are the words `turn-hook` accepts, and a harness is hooked exactly
// when it has a hooks file to install them in.
#assert(HARNESS_NAMES[.Claude] == turns.HOOK_CLAUDE_WORD)
#assert(HARNESS_NAMES[.Codex] == turns.HOOK_CODEX_WORD)
#assert(HARNESS_NAMES[.Agy] == turns.HOOK_AGY_WORD)
#assert((HARNESS_HOOKS[.None].hook != .None) == (HARNESS_HOOKS[.None].file != ""))
#assert((HARNESS_HOOKS[.Omp].hook != .None) == (HARNESS_HOOKS[.Omp].file != ""))
#assert((HARNESS_HOOKS[.Claude].hook != .None) == (HARNESS_HOOKS[.Claude].file != ""))
#assert((HARNESS_HOOKS[.Codex].hook != .None) == (HARNESS_HOOKS[.Codex].file != ""))
#assert((HARNESS_HOOKS[.Agy].hook != .None) == (HARNESS_HOOKS[.Agy].file != ""))

// The turn hooks of each harness, in the order they are installed.
TURN_HOOKS :: [Harness][TURN_HOOK_COUNT]Turn_Hook {
	.None = {},
	.Claude = {
		{"UserPromptSubmit", "", .Prompt},
		{"Stop", "", .Stop},
		{"PreToolUse", "Edit|Write|MultiEdit|NotebookEdit", .Edit},
		{"PreToolUse", CLAUDE_SHELL_MATCHER, .Tool_Start},
		{"PostToolUse", CLAUDE_SHELL_MATCHER, .Tool_End},
	},
	.Codex = {
		{"UserPromptSubmit", "", .Prompt},
		{"Stop", "", .Stop},
		{"PreToolUse", "apply_patch", .Edit},
		{"PreToolUse", CODEX_SHELL_MATCHER, .Tool_Start},
		{"PostToolUse", CODEX_SHELL_MATCHER, .Tool_End},
	},
	.Omp = {},
	.Agy = {
		{"PreInvocation", "", .Prompt},
		{"Stop", "", .Stop},
		{"PreToolUse", AGY_EDIT_MATCHER, .Edit},
		{"PreToolUse", AGY_SHELL_MATCHER, .Tool_Start},
		{"PostToolUse", AGY_SHELL_MATCHER, .Tool_End},
	},
}

// The word its hooks pass `aio turn-hook`; "" when AIODev installs no hooks for it.
@(require_results)
harness_hook_word :: proc(harness: Harness) -> string {
	hooks := HARNESS_HOOKS
	return turns.HOOK_HARNESS_NAMES[hooks[harness].hook]
}

// The words a turn hook runs: `turn-hook <harness> <word>`, in temporary memory.
@(require_results)
turn_hook_words :: proc(harness: Harness, word: turns.Hook_Kind) -> string {
	words := turns.HOOK_KIND_NAMES
	return fmt.tprintf("turn-hook %s %s", harness_hook_word(harness), words[word])
}

@(require_results)
turn_hook_command :: proc(
	harness: Harness,
	word: turns.Hook_Kind,
	program: string,
	allocator := context.allocator,
) -> string {
	hooks := HARNESS_HOOKS
	call := hooks[harness].call_operator ? "& " : ""
	return fmt.aprintf(`%s"%s" %s`, call, program, turn_hook_words(harness, word), allocator = allocator)
}

harness_hooked :: proc(harness: Harness) -> bool {
	hooks := HARNESS_HOOKS
	return hooks[harness].hook != .None
}

// The folder of a harness's settings file: the variable that moves it, else the row's folder in the
// user's home; in temporary memory, empty when unknown.
@(require_results)
harness_hooks_directory :: proc(harness: Harness) -> string {
	hooks := HARNESS_HOOKS
	if custom := os.get_env(hooks[harness].variable, context.temp_allocator); custom != "" {return custom}
	home := localpath.home_directory(context.temp_allocator)
	if home == "" {return ""}
	path, _ := filepath.join({home, hooks[harness].folder}, context.temp_allocator)
	return path
}

@(require_results)
harness_hooks_file :: proc(harness: Harness) -> (directory, file: string, layout: Hooks_Layout) {
	hooks := HARNESS_HOOKS
	return harness_hooks_directory(harness), hooks[harness].file, hooks[harness].layout
}

@(require_results)
session_hook_command :: proc(harness: Harness, program: string, allocator := context.allocator) -> string {
	hooks, names := HARNESS_HOOKS, HARNESS_NAMES
	call := hooks[harness].call_operator ? "& " : ""
	return fmt.aprintf(`%s"%s" agent-session %s`, call, program, names[harness], allocator = allocator)
}

Hook_Install :: enum u8 {
	Added,
	// A hook already runs the command.
	Present,
	// The text is not JSON of that shape, so it is left alone.
	Invalid,
}

UTF8_BOM :: "\xef\xbb\xbf"

// Adds a group, or for an untargeted event of the Named layout a handler, running `command` to the
// `event` hooks of a settings file's text, unless a hook of that event already runs it. A non-empty
// `matcher` is written on the group. Empty text stands for a file that does not exist yet. The new text
// is in `allocator`.
hooks_install :: proc(
	text: string,
	layout: Hooks_Layout,
	event, matcher, command: string,
	timeout_seconds: int,
	allocator := context.allocator,
) -> (
	string,
	Hook_Install,
) {
	bom := strings.has_prefix(text, UTF8_BOM)
	body := bom ? text[len(UTF8_BOM):] : text
	if strings.trim_space(body) == "" {body = "{}"}
	container := layout == .Named ? AGY_HOOK_NAME : "hooks"
	present, valid := hooks_present(body, container, event, command)
	if !valid {return "", .Invalid}
	if present {return "", .Present}
	command_json, command_error := json.marshal(command, {}, context.temp_allocator)
	if command_error != nil {return "", .Invalid}
	event_json, event_error := json.marshal(event, {}, context.temp_allocator)
	if event_error != nil {return "", .Invalid}
	container_json, container_error := json.marshal(container, {}, context.temp_allocator)
	if container_error != nil {return "", .Invalid}
	matcher_part := ""
	if matcher != "" {
		matcher_json, matcher_error := json.marshal(matcher, {}, context.temp_allocator)
		if matcher_error != nil {return "", .Invalid}
		matcher_part = strings.concatenate(
			{`"matcher":`, string(matcher_json), `,`},
			context.temp_allocator,
		)
	}
	digits: [20]u8
	timeout := strconv.write_int(digits[:], i64(timeout_seconds), 10)
	// Built by concatenation: fmt reads braces as its own syntax.
	entry := strings.concatenate(
		{`{"type":"command","command":`, string(command_json), `,"timeout":`, timeout, `}`},
		context.temp_allocator,
	)
	if layout == .Grouped || matcher != "" {
		entry = strings.concatenate({`{`, matcher_part, `"hooks":[`, entry, `]}`}, context.temp_allocator)
	}
	root := skip_space(body, 0)
	at: int
	insertion: string
	if hooks, has_hooks := member_value(body, root, container); !has_hooks {
		member := strings.concatenate(
			{string(container_json), `:{`, string(event_json), `:[`, entry, `]}`},
			context.temp_allocator,
		)
		at, insertion = container_insert(body, root, member)
	} else if entries, has_event := member_value(body, hooks, event); !has_event {
		member := strings.concatenate({string(event_json), `:[`, entry, `]`}, context.temp_allocator)
		at, insertion = container_insert(body, hooks, member)
	} else {
		at, insertion = container_insert(body, entries, entry)
	}
	result := strings.concatenate({bom ? UTF8_BOM : "", body[:at], insertion, body[at:]}, allocator)
	if _, parse_error := json.parse_string(
		result[bom ? len(UTF8_BOM) : 0:],
		.JSON,
		allocator = context.temp_allocator,
	); parse_error != .None {
		delete(result, allocator)
		return "", .Invalid
	}
	return result, .Added
}

// Whether the text is a settings object of the hooks shape, and whether one of the hooks of `event` in
// its `container` member already runs `command`, as the handler of a group or a handler of its own.
@(private)
hooks_present :: proc(body, container, event, command: string) -> (present, valid: bool) {
	// Strict JSON, as every harness reads it; the splice does not step over comments.
	value, parse_error := json.parse_string(body, .JSON, allocator = context.temp_allocator)
	if parse_error != .None {return false, false}
	root, is_object := value.(json.Object)
	if !is_object {return false, false}
	hooks_value, has_hooks := root[container]
	if !has_hooks {return false, true}
	hooks, hooks_object := hooks_value.(json.Object)
	if !hooks_object {return false, false}
	event_value, has_event := hooks[event]
	if !has_event {return false, true}
	entries, is_array := event_value.(json.Array)
	if !is_array {return false, false}
	for entry_value in entries {
		entry, entry_object := entry_value.(json.Object)
		if !entry_object {continue}
		if handler_runs(entry, command) {return true, true}
		handlers, handlers_array := entry["hooks"].(json.Array)
		if !handlers_array {continue}
		for handler_value in handlers {
			handler, handler_object := handler_value.(json.Object)
			if handler_object && handler_runs(handler, command) {return true, true}
		}
	}
	return false, true
}

@(private)
handler_runs :: proc(handler: json.Object, command: string) -> bool {
	text, is_string := handler["command"].(json.String)
	return is_string && string(text) == command
}

@(private)
container_insert :: proc(body: string, open: int, insertion: string) -> (int, string) {
	next := skip_space(body, open + 1)
	if next < len(body) && (body[next] == '}' || body[next] == ']') {return open + 1, insertion}
	return open + 1, strings.concatenate({insertion, ","}, context.temp_allocator)
}

// The start of the value of `key` in the object opening at `open`. The text has already parsed, so
// the scan assumes well-formed JSON; keys are compared as written.
@(private)
member_value :: proc(body: string, open: int, key: string) -> (int, bool) {
	i := skip_space(body, open + 1)
	for i < len(body) && body[i] == '"' {
		key_end := string_end(body, i)
		name := body[i + 1:key_end - 1]
		i = skip_space(body, key_end)
		i = skip_space(body, i + 1)
		if name == key {return i, true}
		i = skip_space(body, value_end(body, i))
		if i < len(body) && body[i] == ',' {i = skip_space(body, i + 1)}
	}
	return 0, false
}

@(private)
value_end :: proc(body: string, i: int) -> int {
	if i >= len(body) {return i}
	switch body[i] {
	case '"':
		return string_end(body, i)
	case '{', '[':
		depth := 0
		for j := i; j < len(body); j += 1 {
			switch body[j] {
			case '"':
				j = string_end(body, j) - 1
			case '{', '[':
				depth += 1
			case '}', ']':
				depth -= 1
				if depth == 0 {return j + 1}
			}
		}
		return len(body)
	}
	j := i
	for j < len(body) && strings.index_byte(",}] \t\r\n", body[j]) < 0 {j += 1}
	return j
}

@(private)
string_end :: proc(body: string, i: int) -> int {
	for j := i + 1; j < len(body); j += 1 {
		switch body[j] {
		case '\\':
			j += 1
		case '"':
			return j + 1
		}
	}
	return len(body)
}

@(private)
skip_space :: proc(body: string, i: int) -> int {
	j := i
	for j < len(body) && strings.index_byte(" \t\r\n", body[j]) >= 0 {j += 1}
	return j
}
