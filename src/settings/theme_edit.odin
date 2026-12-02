package settings

import "base:runtime"
import "core:fmt"
import "core:strings"
import "cosmos:theme"

Theme_Edit_Error :: enum {
	None,
	Allocation,
	// The edit was refused; `issue` says why.
	Invalid,
	// The active theme cannot take this edit, such as renaming a theme file.
	Unavailable,
}

// Sets one color of the active theme. Theme files are never changed: the first edit saves a custom
// theme based on the file's theme, selects it and returns its new ID in `created`. An empty value
// returns a custom theme's color to its base. `updated` and `created` are owned; `issue` is
// temporary. Every theme edit takes `s`, the revision `source` parses to with its inputs.
@(require_results)
theme_color_edit :: proc(
	s: ^Settings,
	source, token_key, value: string,
	allocator := context.allocator,
) -> (
	updated, created, issue: string,
	error: Theme_Edit_Error,
) {
	token, found := theme.token_find(token_key)
	if !found {return "", "", "", .Unavailable}
	if followed, problem := theme.value_parse(token, value, .Permissive); problem == .None && followed.linked {
		linked, target := s.active_theme.linked, s.active_theme.target
		linked += {token}
		target[token] = followed.target
		if loop := theme.loop_text(linked, &target); loop != "" {
			issue = fmt.tprintf("That would make colors follow each other in a loop: %s.", loop)
			return "", "", issue, .Invalid
		}
	}
	revision, clone_error := strings.clone(source, allocator)
	if clone_error != nil {return "", "", "", .Allocation}
	defer delete(revision, allocator)
	id := s.theme.name
	if !theme_custom(s) {
		if value == "" {
			updated, clone_error = strings.clone(source, allocator)
			if clone_error != nil {return "", "", "", .Allocation}
			return
		}
		base := theme_active_id(s)
		id = theme_id_free(s, fmt.tprintf("%s-custom", base))
		if issue, error = theme_custom_lines(s, &revision, id, base, allocator); error != .None {return}
		key := custom_theme_field_key(id, token_key)
		if issue, error = theme_edit_line(&revision, key, value, allocator); error != .None {return}
		if issue, error = theme_edit_line(&revision, "theme.name", id, allocator); error != .None {return}
		created, clone_error = strings.clone(id, allocator)
		if clone_error != nil {return "", "", "", .Allocation}
	} else {
		key := custom_theme_field_key(id, token_key)
		if value == "" {
			if error = theme_remove_lines(&revision, key, false, allocator); error != .None {return}
		} else if issue, error = theme_edit_line(&revision, key, value, allocator); error != .None {
			return
		}
	}
	updated, revision = revision, ""
	return
}

// Sets one glass field of the active theme. Theme files are never changed: the first edit saves a
// custom theme based on the file's theme, selects it and returns its new ID in `created`. An empty
// value returns a custom theme's field to its base. `updated` and `created` are owned; `issue` is
// temporary.
@(require_results)
theme_glass_edit :: proc(
	s: ^Settings,
	source: string,
	field: theme.Glass_Field,
	value: string,
	allocator := context.allocator,
) -> (
	updated, created, issue: string,
	error: Theme_Edit_Error,
) {
	revision, clone_error := strings.clone(source, allocator)
	if clone_error != nil {return "", "", "", .Allocation}
	defer delete(revision, allocator)
	id := s.theme.name
	if !theme_custom(s) {
		if value == "" {
			updated, clone_error = strings.clone(source, allocator)
			if clone_error != nil {return "", "", "", .Allocation}
			return
		}
		base := theme_active_id(s)
		id = theme_id_free(s, fmt.tprintf("%s-custom", base))
		if issue, error = theme_custom_lines(s, &revision, id, base, allocator); error != .None {return}
		key := custom_theme_field_key(id, glass_field_suffix(field))
		if issue, error = theme_edit_line(&revision, key, value, allocator); error != .None {return}
		if issue, error = theme_edit_line(&revision, "theme.name", id, allocator); error != .None {return}
		created, clone_error = strings.clone(id, allocator)
		if clone_error != nil {return "", "", "", .Allocation}
	} else {
		key := custom_theme_field_key(id, glass_field_suffix(field))
		if value == "" {
			if error = theme_remove_lines(&revision, key, false, allocator); error != .None {return}
		} else if issue, error = theme_edit_line(&revision, key, value, allocator); error != .None {
			return
		}
	}
	updated, revision = revision, ""
	return
}

// Saves the active theme under a new ID and selects it: a custom theme with all its colors and
// glass, or an empty custom theme based on a theme file.
@(require_results)
theme_duplicate :: proc(
	s: ^Settings,
	source: string,
	allocator := context.allocator,
) -> (
	updated, created: string,
	error: Theme_Edit_Error,
) {
	if len(s.themes) >= CUSTOM_THEME_LIMIT {return "", "", .Invalid}
	revision, clone_error := strings.clone(source, allocator)
	if clone_error != nil {return "", "", .Allocation}
	defer delete(revision, allocator)
	id: string
	if custom := theme.find(s.themes[:], s.theme.name); custom != nil && !custom.external {
		id = theme_id_free(s, fmt.tprintf("%s-copy", custom.id))
		if custom.name != "" {
			if _, error = theme_edit_line(
				&revision,
				custom_theme_field_key(id, "name"),
				fmt.tprintf("%s copy", custom.name),
				allocator,
			); error != .None {return}
		}
		if custom.base != "" {
			if _, error = theme_edit_line(
				&revision,
				custom_theme_field_key(id, "base"),
				custom.base,
				allocator,
			); error != .None {return}
		}
		if custom.neovim.colorscheme != "" {
			if _, error = theme_edit_line(
				&revision,
				custom_theme_field_key(id, "neovim"),
				custom.neovim.colorscheme,
				allocator,
			); error != .None {return}
		}
		for field in custom.glass_set {
			if _, error = theme_edit_line(
				&revision,
				custom_theme_field_key(id, glass_field_suffix(field)),
				glass_field_text(field, custom.glass),
				allocator,
			); error != .None {return}
		}
		tokens := theme.TOKENS
		for token in custom.overrides {
			key := custom_theme_field_key(id, tokens[token].key)
			linked := token in custom.linked
			text := theme.value_text(token, {custom.colors[token], custom.target[token], linked})
			if text == "" {continue}
			if _, error = theme_edit_line(&revision, key, text, allocator); error != .None {return}
		}
	} else {
		base := theme_active_id(s)
		id = theme_id_free(s, fmt.tprintf("%s-custom", base))
		if _, error = theme_custom_lines(s, &revision, id, base, allocator); error != .None {return}
	}
	if _, error = theme_edit_line(&revision, "theme.name", id, allocator); error != .None {return}
	created, clone_error = strings.clone(id, allocator)
	if clone_error != nil {return "", "", .Allocation}
	updated, revision = revision, ""
	return
}

// Sets the active custom theme's display name without changing its ID or editing a theme file.
@(require_results)
theme_name_edit :: proc(
	s: ^Settings,
	source, name: string,
	allocator := context.allocator,
) -> (
	updated, issue: string,
	error: Theme_Edit_Error,
) {
	if !theme_custom(s) {return "", "", .Unavailable}
	key := custom_theme_field_key(s.theme.name, "name")
	message: string
	alloc_error: runtime.Allocator_Error
	updated, message, alloc_error = edit_text(source, key, strings.trim_space(name), allocator)
	defer delete(message, allocator)
	if alloc_error != nil || message != "" {
		delete(updated, allocator)
		if alloc_error != nil {return "", "", .Allocation}
		return "", strings.clone(message, context.temp_allocator), .Invalid
	}
	return updated, "", .None
}

// Renames the active custom theme, rewriting every line it owns and the selection.
@(require_results)
theme_rename :: proc(
	s: ^Settings,
	source, new_id: string,
	allocator := context.allocator,
) -> (
	updated, issue: string,
	error: Theme_Edit_Error,
) {
	if !theme_custom(s) {return "", "", .Unavailable}
	if theme.find(s.themes[:], s.theme.name).external {return "", "", .Unavailable}
	if !theme.id_valid(new_id) {
		return "", "Use lowercase letters, digits, - and _.", .Invalid
	}
	if new_id != s.theme.name && theme.find(s.themes[:], new_id) != nil {
		return "", "Another theme uses this ID.", .Invalid
	}
	old_prefix := fmt.tprintf("%s%s.", CUSTOM_THEME_PREFIX, s.theme.name)
	new_prefix := fmt.tprintf("%s%s.", CUSTOM_THEME_PREFIX, new_id)
	builder, build_error := strings.builder_make(allocator)
	if build_error != nil {return "", "", .Allocation}
	defer strings.builder_destroy(&builder)
	scanner := line_scanner_init(source)
	if scanner.bom && write_parts(&builder, UTF8_BOM) != nil {return "", "", .Allocation}
	for {
		line, ok := line_next(&scanner)
		if !ok {break}
		written: runtime.Allocator_Error
		if line.split && strings.has_prefix(line.key, old_prefix) {
			written = write_parts(
				&builder,
				new_prefix,
				line.key[len(old_prefix):],
				" = ",
				line.value,
				line.eol,
			)
		} else {
			written = write_parts(&builder, line.raw)
		}
		if written != nil {return "", "", .Allocation}
	}
	revision, clone_error := strings.clone(strings.to_string(builder), allocator)
	if clone_error != nil {return "", "", .Allocation}
	defer delete(revision, allocator)
	if issue, error = theme_edit_line(&revision, "theme.name", new_id, allocator); error != .None {return}
	updated, revision = revision, ""
	return
}

// Removes the active custom theme and selects the theme it was based on, or the default theme.
@(require_results)
theme_delete :: proc(
	s: ^Settings,
	source: string,
	allocator := context.allocator,
) -> (
	updated, selected: string,
	error: Theme_Edit_Error,
) {
	custom := theme.find(s.themes[:], s.theme.name)
	if custom == nil || custom.external {return "", "", .Unavailable}
	revision, clone_error := strings.clone(source, allocator)
	if clone_error != nil {return "", "", .Allocation}
	defer delete(revision, allocator)
	prefix := fmt.tprintf("%s%s.", CUSTOM_THEME_PREFIX, custom.id)
	if error = theme_remove_lines(&revision, prefix, true, allocator); error != .None {return}
	next := theme_delete_target(s, custom)
	if _, error = theme_edit_line(&revision, "theme.name", next, allocator); error != .None {return}
	selected, clone_error = strings.clone(next, allocator)
	if clone_error != nil {return "", "", .Allocation}
	updated, revision = revision, ""
	return
}

// Starts custom theme `id` on `base`, named after the base so the selector reads well.
@(private, require_results)
theme_custom_lines :: proc(
	s: ^Settings,
	revision: ^string,
	id, base: string,
	allocator: runtime.Allocator,
) -> (
	issue: string,
	error: Theme_Edit_Error,
) {
	name := fmt.tprintf("%s custom", theme_display_name(s, base))
	name_key := custom_theme_field_key(id, "name")
	if issue, error = theme_edit_line(revision, name_key, name, allocator); error != .None {return}
	return theme_edit_line(revision, custom_theme_field_key(id, "base"), base, allocator)
}

// The theme a new custom theme starts from: the selected theme, or the default for an unknown name.
@(private)
theme_active_id :: proc(s: ^Settings) -> string {
	return theme.find(s.themes[:], s.theme.name) != nil ? s.theme.name : theme.DEFAULT_ID
}

// The theme selected once `custom` is deleted: its base when that survives the deletion.
theme_delete_target :: proc(s: ^Settings, custom: ^theme.Layer) -> string {
	base := theme.find(s.themes[:], custom.base)
	return base != nil && base != custom ? base.id : theme.DEFAULT_ID
}

// `wanted`, or `wanted-2`, `wanted-3` and so on, whichever no theme uses yet. The result is
// temporary.
@(private)
theme_id_free :: proc(s: ^Settings, wanted: string) -> string {
	stem := wanted
	if len(stem) > theme.ID_MAX_LENGTH - 3 {stem = stem[:theme.ID_MAX_LENGTH - 3]}
	stem = strings.trim_right(stem, "-_")
	id := stem
	for number := 2; theme.find(s.themes[:], id) != nil; number += 1 {
		id = fmt.tprintf("%s-%d", stem, number)
	}
	return id
}

@(private, require_results)
theme_edit_line :: proc(
	text: ^string,
	key, value: string,
	allocator: runtime.Allocator,
) -> (
	issue: string,
	error: Theme_Edit_Error,
) {
	message, alloc_error := revision_edit_owned(text, key, value, allocator)
	defer delete(message, allocator)
	if alloc_error != nil {return "", .Allocation}
	if message != "" {return strings.clone(message, context.temp_allocator), .Invalid}
	return
}

// Drops every line whose key is `key`, or starts with it when `prefix` is set.
@(private, require_results)
theme_remove_lines :: proc(
	text: ^string,
	key: string,
	prefix: bool,
	allocator: runtime.Allocator,
) -> Theme_Edit_Error {
	builder, build_error := strings.builder_make(allocator)
	if build_error != nil {return .Allocation}
	defer strings.builder_destroy(&builder)
	scanner := line_scanner_init(text^)
	if scanner.bom && write_parts(&builder, UTF8_BOM) != nil {return .Allocation}
	for {
		line, ok := line_next(&scanner)
		if !ok {break}
		if line.split && (prefix ? strings.has_prefix(line.key, key) : line.key == key) {continue}
		if write_parts(&builder, line.raw) != nil {return .Allocation}
	}
	updated, clone_error := strings.clone(strings.to_string(builder), allocator)
	if clone_error != nil {return .Allocation}
	delete(text^, allocator)
	text^ = updated
	return .None
}

@(private)
LEGACY_COLOR_PREFIX :: "colors."

@(private)
LEGACY_COLOR_COMMENTS :: [?]string {
	"# Default foreground color.",
	"# Default background color.",
	"# Shell foreground; empty follows the theme.",
	"# Shell background; empty follows the theme.",
	"# Cursor color.",
	"# Text under the block cursor.",
	"# Selection background color.",
	"# Selection foreground; empty preserves the cell color.",
	"# Text color of search matches.",
	"# Background of search matches.",
	"# Background of the selected search match.",
}

// Settings files from before custom themes override single terminal colors with colors.* lines.
// Those lines move into a custom theme based on the selected theme, so the colors a
// person chose survive; empty lines, which followed the theme, are dropped with the comment that
// the default file wrote above each one.
@(require_results)
migrate_theme_text :: proc(
	text: string,
	allocator := context.allocator,
) -> (
	updated: string,
	migrated: bool,
	err: runtime.Allocator_Error,
) {
	Legacy :: struct {
		token: theme.Token,
		value: string,
	}
	colors: [len(theme.Token)]Legacy
	count := 0
	found := false
	scanner := line_scanner_init(text)
	for {
		line, ok := line_next(&scanner)
		if !ok {break}
		if !line.split || !strings.has_prefix(line.key, LEGACY_COLOR_PREFIX) {continue}
		token, known := theme.token_find(line.key[len(LEGACY_COLOR_PREFIX):])
		if !known || !theme.token_terminal(token) {continue}
		found = true
		if line.value == "" {continue}
		if _, valid := theme.color_parse(token, line.value, .Strict); !valid {continue}
		duplicate := false
		for &c in colors[:count] {
			if c.token == token {c.value, duplicate = line.value, true}
		}
		if !duplicate {
			colors[count] = {token, line.value}
			count += 1
		}
	}
	if !found {return "", false, nil}

	builder := strings.builder_make(allocator) or_return
	defer strings.builder_destroy(&builder)
	rescanner := line_scanner_init(text)
	if rescanner.bom {write_parts(&builder, UTF8_BOM) or_return}
	held: string
	for {
		line, ok := line_next(&rescanner)
		if !ok {break}
		legacy := false
		if line.split && strings.has_prefix(line.key, LEGACY_COLOR_PREFIX) {
			token, known := theme.token_find(line.key[len(LEGACY_COLOR_PREFIX):])
			legacy = known && theme.token_terminal(token)
		}
		if legacy {
			if held != "" && !legacy_color_comment(strings.trim_space(held)) {
				write_parts(&builder, held) or_return
			}
			held = ""
			continue
		}
		if held != "" {write_parts(&builder, held) or_return}
		held = ""
		if strings.has_prefix(line.text, "#") {
			held = line.raw
			continue
		}
		write_parts(&builder, line.raw) or_return
	}
	if held != "" {write_parts(&builder, held) or_return}
	revision := strings.clone(strings.to_string(builder), allocator) or_return
	defer delete(revision, allocator)
	if count > 0 {
		s, diagnostics, parse_error := parse(revision, allocator)
		if parse_error != nil {return "", false, parse_error}
		diagnostics_destroy(&diagnostics)
		defer destroy(&s)
		// Theme files are not loaded here, so the selected name is taken as it stands.
		base := s.theme.name
		id := theme_id_free(&s, fmt.tprintf("%s-custom", base))
		lines := make([dynamic][2]string, 0, count + 2, context.temp_allocator)
		append(&lines, [2]string{custom_theme_field_key(id, "base"), base})
		tokens := theme.TOKENS
		for c in colors[:count] {
			key := custom_theme_field_key(id, tokens[c.token].key)
			append(&lines, [2]string{key, c.value})
		}
		append(&lines, [2]string{"theme.name", id})
		for pair in lines {
			if _, error := theme_edit_line(&revision, pair[0], pair[1], allocator); error != .None {
				return "", false, .Out_Of_Memory
			}
		}
	}
	updated, revision = revision, ""
	return updated, true, nil
}

@(private)
legacy_color_comment :: proc(text: string) -> bool {
	if strings.has_prefix(text, "# ANSI palette color ") {return true}
	for comment in LEGACY_COLOR_COMMENTS {
		if text == comment {return true}
	}
	return false
}

@(private)
LEGACY_THEME_NAME_COMMENT ::
	"# Color theme: studio, tide, ember, tokyonight-night, tokyonight-storm, " +
	"tokyonight-moon, or a custom ID."
@(private)
LEGACY_THEME_MODE_COMMENT ::
	"# Variant of a built-in theme: dark or light. Custom themes keep their own colors."

// Settings files from before theme files select a built-in with theme.name and theme.mode. The pair
// becomes the one theme file ID, such as studio-light, and the retired mode line goes with the
// comment the default file wrote above it.
@(require_results)
migrate_theme_variant_text :: proc(
	text: string,
	allocator := context.allocator,
) -> (
	updated: string,
	migrated: bool,
	err: runtime.Allocator_Error,
) {
	name, mode := "studio", "dark"
	has_mode := false
	scanner := line_scanner_init(text)
	for {
		line, ok := line_next(&scanner)
		if !ok {break}
		if !line.split {continue}
		value := strings.trim(line.value, "\"")
		if line.key == "theme.name" {name = value}
		if line.key == "theme.mode" {mode, has_mode = value, true}
	}
	if !has_mode {return "", false, nil}

	builder := strings.builder_make(allocator) or_return
	defer strings.builder_destroy(&builder)
	rescanner := line_scanner_init(text)
	if rescanner.bom {write_parts(&builder, UTF8_BOM) or_return}
	held: string
	for {
		line, ok := line_next(&rescanner)
		if !ok {break}
		if line.split && line.key == "theme.mode" {
			if held != "" && strings.trim_space(held) != LEGACY_THEME_MODE_COMMENT {
				write_parts(&builder, held) or_return
			}
			held = ""
			continue
		}
		if held != "" {write_parts(&builder, held) or_return}
		held = ""
		if line.text == LEGACY_THEME_NAME_COMMENT {
			write_parts(&builder, "# ", schema_find("theme.name").description, line.eol) or_return
		} else if strings.has_prefix(line.text, "#") {
			held = line.raw
		} else {
			write_parts(&builder, line.raw) or_return
		}
	}
	if held != "" {write_parts(&builder, held) or_return}
	revision := strings.clone(strings.to_string(builder), allocator) or_return
	if id, legacy := theme.legacy_id(name, mode); legacy {
		if _, error := theme_edit_line(&revision, "theme.name", id, allocator); error != .None {
			delete(revision, allocator)
			return "", false, .Out_Of_Memory
		}
	}
	return revision, true, nil
}
