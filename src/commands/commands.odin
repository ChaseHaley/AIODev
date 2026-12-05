package commands

import "cosmos:input"
import "base:runtime"
import "core:reflect"
import "core:strings"
import "core:unicode/utf8"

Command_Id :: distinct u32
Shortcut_Set :: struct {
	items: []input.Shortcut,
	count: int,
}
Override :: struct {
	id:        Command_Id,
	shortcuts: []input.Shortcut,
}
Command :: struct {
	id:                  Command_Id,
	name, title:         string,
	// Registry-owned palette metadata and the script that defines a runtime command.
	category, keywords:  string,
	runtime:             bool,
	source:              string,
	shortcuts, defaults: Shortcut_Set,
	// The arguments the command accepts, and those it cannot run without.
	arguments, required: Arguments,
	// Hidden commands serve the CLI and scripts: they stay out of the palette and shortcut lists.
	hidden:              bool,
	// What help says beyond the title, empty when the title says it all; and the command's own help
	// for arguments whose shared wording does not fit it. Registration owns copies of all text.
	summary:             string,
	notes:               []Argument_Note,
}
Error :: enum {
	None,
	Duplicate_Id,
	Duplicate_Name,
	Duplicate_Shortcut,
	Invalid_UTF8,
	Out_Of_Memory,
	Output_Too_Small,
	Unknown_Command,
	Invalid_Shortcut,
	Invalid_Name,
}
Registry :: struct {
	items: [dynamic]Command,
}

create :: proc(allocator := context.allocator) -> Registry {
	registry: Registry
	registry.items.allocator = allocator
	return registry
}

destroy :: proc(registry: ^Registry) {
	for &item in registry.items {
		command_destroy(&item, registry.items.allocator)
	}
	delete(registry.items)
	registry^ = {}
}

@(private)
command_destroy :: proc(command: ^Command, allocator: runtime.Allocator) {
	for text in ([?]string{command.name, command.title, command.category, command.keywords,
		command.source, command.summary}) {
		delete(text, allocator)
	}
	for note in command.notes {
		delete(note.help.description, allocator)
		delete(note.help.default, allocator)
		delete(note.help.example, allocator)
	}
	delete(command.notes, allocator)
	delete(command.shortcuts.items, allocator)
	delete(command.defaults.items, allocator)
	command^ = {}
}

@(private)
normalized :: proc(modifiers: input.Modifiers) -> input.Modifiers {
	return modifiers & {.Control, .Shift, .Alt, .Super, .Leader, .Physical}
}

logical_key :: proc(physical: input.Key, unshifted: rune) -> input.Key {
	// Digit-row defaults follow their number positions even on layouts such as
	// AZERTY, whose unshifted row includes named punctuation (' and -).
	if physical >= .Digit_0 && physical <= .Digit_9 {return physical}
	if unshifted < ' ' || (physical > .Slash && physical != .Space) {return physical}
	if unshifted >= 'a' &&
	   unshifted <= 'z' {return input.Key(int(input.Key.A) + int(unshifted - 'a'))}
	if unshifted >= 'A' &&
	   unshifted <= 'Z' {return input.Key(int(input.Key.A) + int(unshifted - 'A'))}
	if unshifted >= '0' &&
	   unshifted <= '9' {return input.Key(int(input.Key.Digit_0) + int(unshifted - '0'))}
	switch unshifted {
	case '`':
		return .Backquote
	case '\\':
		return .Backslash
	case '[':
		return .Bracket_Left
	case ']':
		return .Bracket_Right
	case ',':
		return .Comma
	case '=':
		return .Equal
	case '-':
		return .Minus
	case '.':
		return .Period
	case '\'':
		return .Quote
	case ';':
		return .Semicolon
	case '/':
		return .Slash
	case ' ':
		return .Space
	}
	// Ghostty also falls back to the physical key when the layout character has
	// no named key identity (for example Cyrillic letters or AZERTY '&').
	return physical
}

// The modifiers a chord compares: the binding's held modifiers and Leader, without the Physical flag,
// which chooses the key identity rather than naming a held key.
@(private)
chord_modifiers :: proc(modifiers: input.Modifiers) -> input.Modifiers {
	return normalized(modifiers) - {.Physical}
}

// The one match rule: a Physical binding names the pressed position, any other the layout's key.
@(private)
binding_matches :: proc(
	binding: input.Shortcut,
	physical, logical: input.Key,
	modifiers: input.Modifiers,
) -> bool {
	key := .Physical in binding.modifiers ? physical : logical
	return binding.key == key && chord_modifiers(binding.modifiers) == modifiers
}

// A prefix reserves the same named chord in both identity modes. Direct
// logical/physical bindings remain distinct and retain physical-first dispatch.
prefix_conflicts :: proc(prefix, binding: input.Shortcut) -> bool {
	same := chord_modifiers(prefix.modifiers) == chord_modifiers(binding.modifiers)
	return prefix.key == binding.key && same
}

shortcut_matches :: proc(
	binding: input.Shortcut,
	physical: input.Key,
	modifiers: input.Modifiers,
	unshifted: rune,
) -> bool {
	logical := logical_key(physical, unshifted)
	return binding_matches(binding, physical, logical, chord_modifiers(modifiers))
}

@(require_results)
find_by_key :: proc(
	registry: ^Registry,
	physical: input.Key,
	modifiers: input.Modifiers,
	unshifted: rune,
) -> ^Command {
	logical := logical_key(physical, unshifted)
	mods := chord_modifiers(modifiers)
	fallback: ^Command
	for &item in registry.items {
		for binding in active_shortcuts(&item) {
			if !binding_matches(binding, physical, logical, mods) {continue}
			if .Physical in binding.modifiers {return &item}
			if fallback == nil {fallback = &item}
		}
	}
	return fallback
}

// Whether two shortcuts are one binding: the same key and the same binding modifiers.
shortcut_equal :: proc(a, b: input.Shortcut) -> bool {
	return a.key == b.key && normalized(a.modifiers) == normalized(b.modifiers)
}

// Whether two sets bind the same shortcuts in the same order.
shortcut_set_equal :: proc(a, b: Shortcut_Set) -> bool {
	if a.count != b.count {return false}
	for i in 0 ..< a.count {
		if !shortcut_equal(a.items[i], b.items[i]) {return false}
	}
	return true
}

@(require_results)
unbind :: proc(registry: ^Registry, id: Command_Id, shortcut: input.Shortcut) -> bool {
	item := find(registry, id)
	if item == nil {return false}
	for binding, i in active_shortcuts(item) {
		if !shortcut_equal(binding, shortcut) {
			continue
		}
		for j := i;
		    j + 1 < item.shortcuts.count;
		    j += 1 {item.shortcuts.items[j] = item.shortcuts.items[j + 1]}
		item.shortcuts.count -= 1
		return true
	}
	return false
}

@(require_results)
register :: proc(registry: ^Registry, command: Command) -> Error {
	if !utf8.valid_string(command.name) || !utf8.valid_string(command.title) {
		return .Invalid_UTF8
	}
	for item in registry.items {
		if item.id == command.id {return .Duplicate_Id}
		if item.name == command.name {return .Duplicate_Name}
	}
	assert(command.shortcuts.count >= 0 && command.shortcuts.count <= len(command.shortcuts.items))
	for i in 0 ..< command.shortcuts.count {
		binding := command.shortcuts.items[i]
		if find_by_shortcut(registry, binding) != nil {return .Duplicate_Shortcut}
	}
	owned := command
	owned.name, owned.title, owned.category, owned.keywords, owned.source, owned.summary = "", "", "", "", "", ""
	owned.notes = nil
	owned.shortcuts, owned.defaults = {}, {}
	allocator := registry.items.allocator
	committed := false
	defer if !committed {command_destroy(&owned, allocator)}
	targets := [?]^string{&owned.name, &owned.title, &owned.category, &owned.keywords,
		&owned.source, &owned.summary}
	for source, i in ([?]string{command.name, command.title, command.category, command.keywords,
		command.source, command.summary}) {
		text, err := strings.clone(source, allocator)
		if err != nil {return .Out_Of_Memory}
		targets[i]^ = text
	}
	notes, notes_error := make([]Argument_Note, len(command.notes), allocator)
	if notes_error != nil {return .Out_Of_Memory}
	owned.notes = notes
	for source, i in command.notes {
		note := &owned.notes[i]
		note.argument = source.argument
		note_targets := [?]^string{&note.help.description, &note.help.default, &note.help.example}
		for text, j in ([?]string{source.help.description, source.help.default, source.help.example}) {
			cloned, err := strings.clone(text, allocator)
			if err != nil {return .Out_Of_Memory}
			note_targets[j]^ = cloned
		}
	}
	active, active_error := make([]input.Shortcut, command.shortcuts.count, allocator)
	if active_error != nil {return .Out_Of_Memory}
	owned.shortcuts = {active, len(active)}
	defaults, defaults_error := make([]input.Shortcut, command.shortcuts.count, allocator)
	if defaults_error != nil {return .Out_Of_Memory}
	owned.defaults = {defaults, len(defaults)}
	copy(active, command.shortcuts.items[:command.shortcuts.count])
	copy(defaults, active)
	_, err := append(&registry.items, owned)
	if err != nil {return .Out_Of_Memory}
	committed = true
	return .None
}

// A runtime command's name is one unqualified word, so it cannot take a built-in's dotted name.
@(require_results)
runtime_name_valid :: proc(name: string) -> bool {
	return len(name) != 0 && strings.index_byte(name, '.') < 0
}

// Runtime names are unqualified. IDs start at `first`, the first id the caller never gives a built-in,
// and remain unchanged until the runtime catalogue is cleared.
@(require_results)
register_runtime :: proc(registry: ^Registry, command: Command, first: Command_Id) -> (Command_Id, Error) {
	if !runtime_name_valid(command.name) {return 0, .Invalid_Name}
	next := u64(first)
	for item in registry.items {
		next = max(next, u64(item.id) + 1)
	}
	if next > u64(max(u32)) {return 0, .Out_Of_Memory}
	owned := command
	owned.id = Command_Id(next)
	owned.runtime = true
	err := register(registry, owned)
	if err != .None {return 0, err}
	return owned.id, .None
}

// Clearing scripts preserves built-in commands, their IDs, and their current bindings.
unregister_runtime :: proc(registry: ^Registry) {
	kept := 0
	for &item in registry.items {
		if item.runtime {
			command_destroy(&item, registry.items.allocator)
		} else {
			registry.items[kept] = item
			kept += 1
		}
	}
	resize(&registry.items, kept)
}

find :: proc {
	find_id,
	find_name,
}

@(private, require_results)
find_id :: proc(registry: ^Registry, id: Command_Id) -> ^Command {
	for &item in registry.items {
		if item.id == id {return &item}
	}
	return nil
}

@(private, require_results)
find_name :: proc(registry: ^Registry, name: string) -> ^Command {
	for &item in registry.items {
		if item.name == name {return &item}
	}
	return nil
}

@(require_results)
find_by_shortcut :: proc(registry: ^Registry, shortcut: input.Shortcut) -> ^Command {
	for &item in registry.items {
		for binding in active_shortcuts(&item) {
			if shortcut_equal(binding, shortcut) {return &item}
		}
	}
	return nil
}

// Where a command is listed: its palette category and its group among the settings shortcuts.
Category :: struct {
	title, group: string,
}

// An explicit category wins; otherwise use the command name's namespace.
category :: proc(command: ^Command) -> Category {
	if len(command.category) > 0 {return {command.category, command.category}}
	@(static, rodata)
	categories := [?]struct {
		namespace: string,
		category:  Category,
	} {
		{"app", {"Application", "Application shortcuts"}},
		{"terminal", {"Terminal", "Terminal shortcuts"}},
		{"pane", {"Panes", "Pane shortcuts"}},
		{"tab", {"Tabs", "Tab shortcuts"}},
		{"workspace", {"Workspaces", "Workspace shortcuts"}},
		{"layout", {"Layouts", "Layout shortcuts"}},
		{"window", {"Windows", "Window shortcuts"}},
		{"settings", {"Settings", "Settings shortcuts"}},
		{"edit", {"Edit", "Edit shortcuts"}},
		{"view", {"View", "View shortcuts"}},
		{"status", {"Activity", "Activity shortcuts"}},
		{"profile", {"Profiles", "Profile shortcuts"}},
		{"mode", {"Modes", "Mode shortcuts"}},
		{"float", {"Floats", "Float shortcuts"}},
		{"remote", {"Remote access", "Remote access shortcuts"}},
	}
	dot := strings.index_byte(command.name, '.')
	namespace := dot < 0 ? command.name : command.name[:dot]
	for entry in categories {
		if entry.namespace == namespace {return entry.category}
	}
	return {"Commands", "Other shortcuts"}
}

@(private)
KEY_LABELS :: #partial [input.Key]string {
	.Unidentified           = "Unknown",
	.Backquote              = "`",
	.Backslash              = "\\",
	.Bracket_Left           = "[",
	.Bracket_Right          = "]",
	.Comma                  = ",",
	.Digit_0                = "0",
	.Digit_1                = "1",
	.Digit_2                = "2",
	.Digit_3                = "3",
	.Digit_4                = "4",
	.Digit_5                = "5",
	.Digit_6                = "6",
	.Digit_7                = "7",
	.Digit_8                = "8",
	.Digit_9                = "9",
	.Equal                  = "=",
	.Intl_Backslash         = "Intl Backslash",
	.Intl_Ro                = "Ro",
	.Intl_Yen               = "Yen",
	.Minus                  = "-",
	.Period                 = ".",
	.Quote                  = "'",
	.Semicolon              = ";",
	.Slash                  = "/",
	.Alt_Left               = "Left Alt",
	.Alt_Right              = "Right Alt",
	.Caps_Lock              = "Caps Lock",
	.Context_Menu           = "Menu",
	.Control_Left           = "Left Ctrl",
	.Control_Right          = "Right Ctrl",
	.Meta_Left              = "Left " + SUPER_LABEL,
	.Meta_Right             = "Right " + SUPER_LABEL,
	.Shift_Left             = "Left Shift",
	.Shift_Right            = "Right Shift",
	.Kana_Mode              = "Kana",
	.Non_Convert            = "NonConvert",
	.Page_Down              = "PageDown",
	.Page_Up                = "PageUp",
	.Arrow_Down             = "Down",
	.Arrow_Left             = "Left",
	.Arrow_Right            = "Right",
	.Arrow_Up               = "Up",
	.Num_Lock               = "Num Lock",
	.Numpad_0               = "Num 0",
	.Numpad_1               = "Num 1",
	.Numpad_2               = "Num 2",
	.Numpad_3               = "Num 3",
	.Numpad_4               = "Num 4",
	.Numpad_5               = "Num 5",
	.Numpad_6               = "Num 6",
	.Numpad_7               = "Num 7",
	.Numpad_8               = "Num 8",
	.Numpad_9               = "Num 9",
	.Numpad_Add             = "Num+",
	.Numpad_Backspace       = "Num Backspace",
	.Numpad_Clear           = "Num Clear",
	.Numpad_Clear_Entry     = "Num Clear Entry",
	.Numpad_Comma           = "Num ,",
	.Numpad_Decimal         = "Num .",
	.Numpad_Divide          = "Num/",
	.Numpad_Enter           = "Num Enter",
	.Numpad_Equal           = "Num=",
	.Numpad_Memory_Add      = "Num Memory+",
	.Numpad_Memory_Clear    = "Num Memory Clear",
	.Numpad_Memory_Recall   = "Num Memory Recall",
	.Numpad_Memory_Store    = "Num Memory Store",
	.Numpad_Memory_Subtract = "Num Memory-",
	.Numpad_Multiply        = "Num*",
	.Numpad_Paren_Left      = "Num (",
	.Numpad_Paren_Right     = "Num )",
	.Numpad_Subtract        = "Num-",
	.Numpad_Separator       = "Num Separator",
	.Numpad_Up              = "Num Up",
	.Numpad_Down            = "Num Down",
	.Numpad_Right           = "Num Right",
	.Numpad_Left            = "Num Left",
	.Numpad_Begin           = "Num Begin",
	.Numpad_Home            = "Num Home",
	.Numpad_End             = "Num End",
	.Numpad_Insert          = "Num Insert",
	.Numpad_Delete          = "Num Delete",
	.Numpad_Page_Up         = "Num PageUp",
	.Numpad_Page_Down       = "Num PageDown",
	.Escape                 = "Esc",
	.Fn_Lock                = "Fn Lock",
	.Print_Screen           = "PrtSc",
	.Scroll_Lock            = "Scroll Lock",
	.Browser_Back           = "Browser Back",
	.Browser_Favorites      = "Browser Favorites",
	.Browser_Forward        = "Browser Forward",
	.Browser_Home           = "Browser Home",
	.Browser_Refresh        = "Browser Refresh",
	.Browser_Search         = "Browser Search",
	.Browser_Stop           = "Browser Stop",
	.Launch_App_1           = "Launch App 1",
	.Launch_App_2           = "Launch App 2",
	.Launch_Mail            = "Mail",
	.Media_Play_Pause       = "Play/Pause",
	.Media_Select           = "Select Media",
	.Media_Stop             = "Stop Media",
	.Media_Track_Next       = "Next Track",
	.Media_Track_Previous   = "Previous Track",
	.Audio_Volume_Down      = "Volume Down",
	.Audio_Volume_Mute      = "Mute",
	.Audio_Volume_Up        = "Volume Up",
	.Wake_Up                = "Wake",
}

// Each binding modifier's word, in the order labels write them; parsing accepts them in any order.
@(private, rodata)
modifier_words := [?]struct {
	modifier: input.Modifier,
	word:     string,
} {
	{.Leader, "Leader"},
	{.Physical, "Physical"},
	{.Control, "Ctrl"},
	{.Shift, "Shift"},
	{.Alt, "Alt"},
	{.Super, SUPER_LABEL},
}

@(require_results)
shortcut_label :: proc(shortcut: input.Shortcut, out: []u8) -> (string, Error) {
	@(static, rodata)
	key_labels := KEY_LABELS
	key, known := reflect.enum_name_from_value(shortcut.key)
	if !known {
		key = "Unknown"
	} else if label := key_labels[shortcut.key]; label != "" {
		key = label
	}
	length := 0
	for entry in modifier_words {
		if entry.modifier not_in shortcut.modifiers {continue}
		if len(out) - length < len(entry.word) + 1 {return "", .Output_Too_Small}
		length += copy(out[length:], entry.word)
		length += copy(out[length:], "+")
	}
	if len(out) - length < len(key) {return "", .Output_Too_Small}
	length += copy(out[length:], key)
	return string(out[:length]), .None
}

// Every label fits: six modifier prefixes plus the longest key label stay well under this.
SHORTCUT_TEXT_CAP :: 128

// The separator between a set's labels and between a field's alternatives.
SHORTCUT_SEPARATOR :: ", "

// input.Shortcut text is total: out holds SHORTCUT_TEXT_CAP bytes, a label always fits them, so a short
// write is a programmer error and callers consume text without a failure branch of their own.
@(require_results)
shortcut_text :: proc(shortcut: input.Shortcut, out: []u8) -> string {
	label, err := shortcut_label(shortcut, out)
	assert(err == .None)
	return label
}

// The label of the command's first active shortcut, the one menus and hints show, written to out
// (SHORTCUT_TEXT_CAP bytes); empty when the command is unknown or unbound.
@(require_results)
active_shortcut_text :: proc(command: ^Command, out: []u8) -> string {
	if command == nil || command.shortcuts.count == 0 {return ""}
	return shortcut_text(command.shortcuts.items[0], out)
}

// The stored text of alternatives: each trimmed, empty ones dropped, joined by SHORTCUT_SEPARATOR.
// Allocation failure yields the empty text.
@(require_results)
shortcut_alternatives_text :: proc(alternatives: []string, allocator := context.allocator) -> string {
	builder, builder_error := strings.builder_make(allocator)
	if builder_error != nil {return ""}
	defer strings.builder_destroy(&builder)
	first := true
	for alternative in alternatives {
		text := strings.trim_space(alternative)
		if text == "" {continue}
		if !first {strings.write_string(&builder, SHORTCUT_SEPARATOR)}
		strings.write_string(&builder, text)
		first = false
	}
	text, clone_error := strings.clone(strings.to_string(builder), allocator)
	if clone_error != nil {return ""}
	return text
}

// The stored text of a set: its labels in order, joined by SHORTCUT_SEPARATOR.
@(require_results)
shortcut_set_text :: proc(set: Shortcut_Set, allocator := context.allocator) -> string {
	labels := make([]string, set.count, context.temp_allocator)
	buffer: [SHORTCUT_TEXT_CAP]u8
	for shortcut, i in set.items[:set.count] {
		label := shortcut_text(shortcut, buffer[:])
		labels[i], _ = strings.clone(label, context.temp_allocator)
	}
	return shortcut_alternatives_text(labels, allocator)
}

active_shortcuts :: proc(command: ^Command) -> []input.Shortcut {
	return command.shortcuts.items[:command.shortcuts.count]
}

@(require_results)
set_shortcuts :: proc(registry: ^Registry, id: Command_Id, shortcuts: []input.Shortcut) -> Error {
	command := find(registry, id)
	if command == nil {return .Unknown_Command}
	for shortcut in shortcuts {
		if other := find_by_shortcut(registry, shortcut); other != nil && other.id != id {
			return .Duplicate_Shortcut
		}
	}
	items := command.shortcuts.items
	if len(shortcuts) > len(items) {
		err: runtime.Allocator_Error
		items, err = make([]input.Shortcut, len(shortcuts), registry.items.allocator)
		if err != nil {return .Out_Of_Memory}
	}
	bindings := Shortcut_Set{items, len(shortcuts)}
	for shortcut, i in shortcuts {
		bindings.items[i] = {shortcut.key, normalized(shortcut.modifiers)}
	}
	if raw_data(items) != raw_data(command.shortcuts.items) {
		delete(command.shortcuts.items, registry.items.allocator)
	}
	command.shortcuts = bindings
	return .None
}

// Overrides replace defaults; an override that cannot apply falls back to its command's defaults, or
// leaves the command unbound when those are taken too.
@(require_results)
rebind :: proc(registry: ^Registry, overrides: []Override, errors: []Error) -> Error {
	assert(len(errors) >= len(overrides))
	for &command in registry.items {command.shortcuts.count = 0}
	for &command in registry.items {
		overridden := false
		for override in overrides {
			if override.id == command.id {
				overridden = true
				break
			}
		}
		if !overridden {
			if err := set_shortcuts(registry, command.id, command.defaults.items);
			   err != .None {return err}
		}
	}
	for override, i in overrides {
		errors[i] = set_shortcuts(registry, override.id, override.shortcuts)
		command := find(registry, override.id)
		if errors[i] == .None || command == nil {continue}
		defaults := command.defaults.items[:command.defaults.count]
		if set_shortcuts(registry, command.id, defaults) != .None {
			command.shortcuts.count = 0
		}
	}
	return .None
}

// The binding modifier a word names, such as Ctrl; case does not matter.
@(private, require_results)
modifier_named :: proc(word: string) -> (input.Modifier, bool) {
	for entry in modifier_words {
		if strings.equal_fold(word, entry.word) {return entry.modifier, true}
	}
	return {}, false
}

// Bare modifiers joined by `+`, such as `Ctrl+Shift`: each part names one modifier, once.
@(require_results)
parse_modifiers :: proc(text: string) -> (input.Modifiers, bool) {
	modifiers: input.Modifiers
	rest := text
	for {
		plus := strings.index_byte(rest, '+')
		part := plus < 0 ? rest : rest[:plus]
		modifier, named := modifier_named(strings.trim_space(part))
		if !named || modifier in modifiers {return {}, false}
		modifiers += {modifier}
		if plus < 0 {return modifiers, true}
		rest = rest[plus + 1:]
	}
}

@(require_results)
parse_shortcut :: proc(text: string) -> (input.Shortcut, bool) {
	rest := strings.trim_space(text)
	modifiers: input.Modifiers
	for {
		plus := strings.index_byte(rest, '+')
		if plus < 0 {break}
		modifier, named := modifier_named(strings.trim_space(rest[:plus]))
		if !named {break}
		if modifier in modifiers {return {}, false}
		modifiers += {modifier}
		rest = strings.trim_space(rest[plus + 1:])
	}
	buffer: [SHORTCUT_TEXT_CAP]u8
	for key in input.Key {
		label, err := shortcut_label({key, {}}, buffer[:])
		if err != .None {return {}, false}
		if strings.equal_fold(rest, label) {return {key, modifiers}, true}
	}
	return {}, false
}

// One alternative ends at the first comma boundary that parses, not necessarily the first comma:
// the comma itself can be the key. `last` distinguishes a final comma key from a trailing separator.
@(private)
shortcut_alternative_take :: proc(text: string) -> (
	part, rest: string, shortcut: input.Shortcut, found, last: bool,
) {
	for end in 1 ..= len(text) {
		if end < len(text) && text[end] != ',' {continue}
		chord, ok := parse_shortcut(text[:end])
		if !ok {continue}
		if end == len(text) {return strings.trim_space(text[:end]), "", chord, true, true}
		return strings.trim_space(text[:end]), strings.trim_space(text[end + 1:]), chord, true, false
	}
	return
}

@(require_results)
parse_shortcuts :: proc(text: string, out: []input.Shortcut) -> (int, Error) {
	rest := strings.trim_space(text)
	count := 0
	for rest != "" {
		_, next, shortcut, found, last := shortcut_alternative_take(rest)
		if !found {return 0, .Invalid_Shortcut}
		if count == len(out) {return 0, .Output_Too_Small}
		out[count] = shortcut
		count += 1
		if last {return count, .None}
		rest = next
		if rest == "" {return 0, .Invalid_Shortcut}
	}
	return count, .None
}

// An allocation-free cursor over borrowed, trimmed source labels. It uses the same complete-value
// parse/fallback decision as the owned canonical labels, so malformed values still display as typed.
Shortcut_Alternatives :: struct {
	rest: string,
	parsed, remaining: bool,
}

shortcut_alternatives_begin :: proc(text: string) -> Shortcut_Alternatives {
	trimmed := strings.trim_space(text)
	cursor := Shortcut_Alternatives{rest = trimmed, parsed = true, remaining = trimmed != ""}
	rest := trimmed
	for rest != "" {
		_, next, _, found, last := shortcut_alternative_take(rest)
		if !found || (!last && next == "") {cursor.parsed = false; break}
		if last {break}
		rest = next
	}
	return cursor
}

@(require_results)
shortcut_alternatives_next :: proc(cursor: ^Shortcut_Alternatives) -> (part: string, ok: bool) {
	if !cursor.remaining {return}
	if cursor.parsed {
		taken, rest, _, _, last := shortcut_alternative_take(cursor.rest)
		cursor.rest, cursor.remaining = rest, !last
		return taken, true
	}
	end := strings.index_byte(cursor.rest, ',')
	if end < 0 {
		cursor.remaining = false
		return strings.trim_space(cursor.rest), true
	}
	part = strings.trim_space(cursor.rest[:end])
	cursor.rest = cursor.rest[end + 1:]
	return part, true
}

// The alternatives of a stored value, as display-ready labels: the canonical label of each parsed
// shortcut, or, when the value does not parse, its comma-separated parts as typed, trimmed, so the
// settings editor still shows what the field holds.
@(require_results)
shortcut_alternatives :: proc(text: string, allocator := context.allocator) -> []string {
	if strings.trim_space(text) == "" {return nil}
	storage := make([]input.Shortcut, len(text) + 1, context.temp_allocator)
	count, err := parse_shortcuts(text, storage)
	if err != .None {
		parts, _ := strings.split(text, ",", allocator)
		for &part in parts {part = strings.trim_space(part)}
		return parts
	}
	labels := make([]string, count, allocator)
	buffer: [SHORTCUT_TEXT_CAP]u8
	for shortcut, i in storage[:count] {
		label := shortcut_text(shortcut, buffer[:])
		labels[i], _ = strings.clone(label, allocator)
	}
	return labels
}
