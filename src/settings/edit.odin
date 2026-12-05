package settings

import "aio:atomicfile"
import "cosmos:colour"
import "base:runtime"
import "core:fmt"
import "core:log"
import "core:strings"

schema_find :: proc(key: string) -> ^Schema_Entry {
	@(static, rodata)
	schema := SCHEMA
	index := schema_index(key)
	if index < 0 {return nil}
	return &schema[index]
}

// The SCHEMA position of `key`, or -1.
schema_index :: proc(key: string) -> int {
	@(static, rodata)
	schema := SCHEMA
	for entry, i in schema {
		if entry.key == key {return i}
	}
	return -1
}

// The file line that set a schema key, or zero when the file leaves it at its default.
setting_line :: proc(s: ^Settings, key: string) -> int {
	index := schema_index(key)
	return index < 0 ? 0 : s.lines[index]
}

// Whether saving `key` must be checked against every command shortcut.
setting_affects_bindings :: proc(key: string) -> bool {
	if strings.has_prefix(key, KEY_BINDING_PREFIX) {return true}
	entry := schema_find(key)
	return entry != nil && entry.affects_bindings
}

value_text :: proc(s: ^Settings, entry: Schema_Entry) -> string {
	p := rawptr(uintptr(s) + entry.offset)
	switch entry.kind {
	case .String:
		return (cast(^string)p)^
	case .Int:
		return fmt.tprintf("%d", (cast(^int)p)^)
	case .Float:
		return fmt.tprintf("%g", (cast(^f64)p)^)
	case .Bool:
		return (cast(^bool)p)^ ? "true" : "false"
	case .Enum:
		return entry.names[(cast(^int)p)^]
	case .Set:
		return set_text(entry.names, (cast(^u32)p)^)
	}
	return ""
}

color_hex :: proc(c: Color) -> string {
	buffer: [colour.HEX_LENGTH]u8
	return fmt.tprintf("%s", colour.format(c, buffer[:]))
}

@(private)
value_line_problem :: proc(value: string) -> string {
	if strings.contains_any(value, "\r\n\x00") {return "Use a single line without NUL bytes."}
	return ""
}

// The returned message is owned by the caller, even when validation fails.
@(require_results)
edit_text :: proc(
	text, key, value: string,
	allocator := context.allocator,
) -> (
	updated, message: string,
	err: runtime.Allocator_Error,
) {
	if issue := value_line_problem(value); issue != "" {
		message, err = strings.clone(issue, allocator)
		return
	}
	encoded, encoded_error := strings.builder_make(allocator)
	if encoded_error != nil {err = encoded_error; return}
	defer strings.builder_destroy(&encoded)
	serialized := value
	if entry := schema_find(key); entry != nil {
		if err = encode_value(&encoded, entry^, value); err != nil {return}
		serialized = strings.to_string(encoded)
		_, issue, parse_error := value_parse(entry^, serialized, allocator)
		if parse_error != nil {err = parse_error; return}
		if p, ok := issue.?; ok {message = p.message; return}
	} else if field, legacy := legacy_shell_field(key); legacy {
		entry := legacy_shell_entries[field]
		if value == "" && entry.valid.minimum > 0 {
			message, err = strings.clone("Shell command and starting directory cannot be empty.", allocator)
			return
		}
		if err = encode_value(&encoded, entry, value); err != nil {return}
		serialized = strings.to_string(encoded)
	} else if strings.has_prefix(key, CUSTOM_THEME_PREFIX) {
		theme_serialized, issue := custom_theme_value(key, value, .Permissive)
		if issue != "" {
			message, err = strings.clone(issue, allocator)
			return
		}
		serialized = theme_serialized
	} else if strings.has_prefix(key, PROFILE_PREFIX) {
		profile_serialized, issue := profile_edit_text(key, value)
		if issue != "" {
			message, err = strings.clone(issue, allocator)
			return
		}
		serialized = profile_serialized
	} else if strings.has_prefix(key, OPENER_PREFIX) {
		opener_serialized, issue := opener_edit_text(key, value)
		if issue != "" {
			message, err = strings.clone(issue, allocator)
			return
		}
		serialized = opener_serialized
	} else if strings.has_prefix(key, SAVED_COMMAND_PREFIX) {
		command_serialized, issue := saved_command_edit_text(key, value)
		if issue != "" {
			message, err = strings.clone(issue, allocator)
			return
		}
		serialized = command_serialized
	} else if strings.has_prefix(key, MOTION_CURVE_PREFIX) || strings.has_prefix(key, MOTION_PRESET_PREFIX) {
		motion_serialized, issue := motion_line_value(key, value)
		if issue != "" {
			message, err = strings.clone(issue, allocator)
			return
		}
		serialized = motion_serialized
	} else if !strings.has_prefix(key, KEY_BINDING_PREFIX) {
		message, err = strings.clone("Unknown setting.", allocator)
		return
	}
	b, build_error := strings.builder_make(allocator)
	if build_error != nil {err = build_error; return}
	defer strings.builder_destroy(&b)
	scanner := line_scanner_init(text)
	if scanner.bom {
		if err = write_parts(&b, UTF8_BOM); err != nil {return}
	}
	written := false
	for {
		line, ok := line_next(&scanner)
		if !ok {break}
		if line.split && line.key == key {
			if written {continue}
			if err = write_parts(&b, key, " = ", serialized, scanner.eol); err != nil {return}
			written = true
			continue
		}
		if err = write_parts(&b, line.raw); err != nil {return}
	}
	if !written {
		if len(text) > 0 && text[len(text) - 1] != '\n' {
			if err = write_parts(&b, scanner.eol); err != nil {return}
		}
		if err = write_parts(&b, key, " = ", serialized, scanner.eol); err != nil {return}
	}
	updated, err = strings.clone(strings.to_string(b), allocator)
	return
}

// Sets one schema setting of `s` to an edited value, refusing what edit_text refuses. It changes
// running settings when there is no settings file to edit. `message`, when set, is temporary.
@(require_results)
setting_assign :: proc(
	s: ^Settings,
	entry: Schema_Entry,
	value: string,
) -> (
	message: string,
	err: runtime.Allocator_Error,
) {
	if issue := value_line_problem(value); issue != "" {return issue, nil}
	encoded := strings.builder_make(context.temp_allocator) or_return
	encode_value(&encoded, entry, value) or_return
	issue := assign(s, entry, strings.to_string(encoded)) or_return
	refused, present := issue.?
	if !present {return "", nil}
	defer delete(refused.message, s.allocator)
	return strings.clone(refused.message, context.temp_allocator)
}

// Replaces the owned `text` with its revision setting `key`. A refusal leaves `text` alone and
// returns edit_text's message, owned by `allocator`; nothing else is left to free.
@(private, require_results)
revision_edit_owned :: proc(
	text: ^string,
	key, value: string,
	allocator: runtime.Allocator,
) -> (
	message: string,
	err: runtime.Allocator_Error,
) {
	updated: string
	updated, message, err = edit_text(text^, key, value, allocator)
	if err != nil || message != "" {
		delete(updated, allocator)
		if err != nil {
			delete(message, allocator)
			message = ""
		}
		return
	}
	delete(text^, allocator)
	text^ = updated
	return
}

Save_Error :: enum {
	None,
	Conflict,
	IO,
}

@(require_results)
save :: proc(path, expected, updated: string) -> Save_Error {
	result, replace_error := atomicfile.replace(path, updated, expected)
	switch result {
	case .Replaced:
		return .None
	case .Conflict:
		return .Conflict
	case .Failed:
		log.errorf("saving settings failed: %v", replace_error)
		return .IO
	}
	return .IO
}
