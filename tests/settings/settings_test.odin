package settings_test

import "base:runtime"
import "core:testing"
import "core:strings"
import "core:os"
import "aio:settings"

@(test)
round_trip :: proc(t: ^testing.T) {
	text, text_error := settings.default_text()
	testing.expect_value(t, text_error, nil)
	defer delete(text)
	s, d, parse_error := settings.parse(text)
	testing.expect_value(t, parse_error, nil)
	defer settings.destroy(&s)
	defer settings.diagnostics_destroy(&d)
	baseline, baseline_error := settings.defaults()
	defer settings.destroy(&baseline)
	testing.expect_value(t, baseline_error, nil)
	expect_settings(t, s, baseline)
	testing.expect_value(t, len(d), 0)
	testing.expect_value(t, s.font.family, "Cascadia Mono")
	testing.expect_value(t, s.font.size, 12)
	testing.expect_value(t, s.interface.hover_lift, 1.5)
	testing.expect_value(t, s.interface.hover_gloss, 1.0)
	testing.expect_value(t, settings.profile_base(&s.profiles).directory, "~")
	testing.expect_value(t, s.window.columns, 120)
	testing.expect(t, s.window.tray_notification)
	testing.expect_value(t, s.colors.palette[15], settings.Color{0xf4, 0xf4, 0xf7})
	testing.expect_value(t, s.colors.selection_foreground, nil)
	for entry in settings.SCHEMA {
		testing.expect(t, strings.contains(text, entry.description))
		testing.expect(t, strings.contains(text, entry.key))
	}
	testing.expect(t, strings.contains(text, "\n\n# Custom themes"))
}

@(test)
parsing :: proc(t: ^testing.T) {
	fixture :: `  # comment

font.family = "  Mono  "
shell.command = cmd /c echo #hello
shell.directory = ~
cursor.style = underline
cursor.blink = true
theme.name = mine
theme.custom.mine.cursor = #aB12Ef
theme.custom.mine.selection_foreground = #123456
window.rows = 1
window.tray_notification = false`
	s, d, err := settings.parse(fixture)
	defer settings.destroy(&s)
	defer settings.diagnostics_destroy(&d)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, len(d), 0)
	testing.expect_value(t, s.font.family, "  Mono  ")
	testing.expect_value(t, settings.profile_base(&s.profiles).command, "cmd /c echo #hello")
	testing.expect_value(t, settings.profile_base(&s.profiles).directory, "~")
	testing.expect_value(t, s.cursor.style, settings.Cursor_Style.Underline)
	testing.expect_value(t, s.cursor.blink, true)
	testing.expect_value(t, s.colors.cursor, settings.Color{0xab, 0x12, 0xef})
	testing.expect_value(t, s.colors.selection_foreground,
		Maybe(settings.Color)(settings.Color{0x12, 0x34, 0x56}))
	testing.expect_value(t, s.window.rows, 1)
	testing.expect(t, !s.window.tray_notification)
	crlf, crlf_allocated := strings.replace_all(fixture, "\n", "\r\n")
	defer if crlf_allocated {
		delete(crlf)
	}
	testing.expect_value(t, crlf_allocated, true)
	bom, bom_error := strings.concatenate({"\xef\xbb\xbf", crlf})
	defer delete(bom)
	testing.expect_value(t, bom_error, nil)
	windows_settings, windows_diagnostics, windows_error := settings.parse(bom)
	defer settings.destroy(&windows_settings)
	defer settings.diagnostics_destroy(&windows_diagnostics)
	testing.expect_value(t, windows_error, nil)
	testing.expect_value(t, len(windows_diagnostics), 0)
	expect_settings(t, windows_settings, s)
}

@(test)
diagnostics :: proc(t: ^testing.T) {
	fixture :: `unknown = 1
missing separator
font.size = 0
cursor.blink = TRUE
cursor.style = Block
theme.custom.mine.cursor = blu
window.rows = 55
window.rows = nope
font.family = "broken
font.line_height = NaN
font.family = ""
font.size = twelve
font.family = `
	s, d, err := settings.parse(fixture)
	defer settings.destroy(&s)
	defer settings.diagnostics_destroy(&d)
	testing.expect_value(t, err, nil)
	expected := []settings.Diagnostic{
		{1, "unknown", `unknown key "unknown"; expected a key from the settings schema`, .Unknown_Key, ""},
		{2, "missing separator", `expected "key = value"`, .Malformed_Line, ""},
		{3, "font.size", "0 is out of range 1..200", .Out_Of_Range, ""},
		{4, "cursor.blink", `invalid boolean "TRUE", expected true or false`, .Invalid_Value, ""},
		{5, "cursor.style", `"Block" is not one of block, bar, underline`, .Invalid_Value, ""},
		{
			6,
			"theme.custom.mine.cursor",
			`no theme color is named "blu"; expected #rrggbb or the key of a theme color such as accent`,
			.Invalid_Value,
			"",
		},
		{8, "window.rows", `duplicate key "window.rows"; last value wins`, .Duplicate_Key, ""},
		{8, "window.rows", `invalid integer "nope", expected a decimal integer`, .Invalid_Value, ""},
		{9, "font.family", "expected a closing double quote", .Invalid_Value, ""},
		{10, "font.line_height", "NaN is out of range 0.5..4", .Out_Of_Range, ""},
		{11, "font.family", `duplicate key "font.family"; last value wins`, .Duplicate_Key, ""},
		{11, "font.family", "string length is out of range 1..256 UTF-8 bytes", .Out_Of_Range, ""},
		{12, "font.size", `duplicate key "font.size"; last value wins`, .Duplicate_Key, ""},
		{12, "font.size", `invalid number "twelve", expected a number`, .Invalid_Value, ""},
		{13, "font.family", `duplicate key "font.family"; last value wins`, .Duplicate_Key, ""},
		{13, "font.family", "string length is out of range 1..256 UTF-8 bytes", .Out_Of_Range, ""},
	}
	testing.expect_value(t, len(d), len(expected))
	for actual, i in d {
		if i >= len(expected) { break }
		// Parse problems keep their line apart from the message, which is their identity.
		testing.expect_value(t, actual.identity, actual.message)
		located := actual
		located.identity = ""
		testing.expect_value(t, located, expected[i])
	}
	testing.expect_value(t, s.window.rows, 32)
	testing.expect_value(t, s.font.size, 12)
	testing.expect_value(t, s.font.family, "Cascadia Mono")
}

@(test)
duplicates_and_limits :: proc(t: ^testing.T) {
	s, d, parse_error := settings.parse(`window.rows = 1
window.rows = 32767
window.padding = 0
scrollback.lines = 0
font.size = 200
font.line_height = 4
theme.name = mine
theme.custom.mine.selection_foreground = #ffffff
theme.custom.mine.selection_foreground =
`)
	testing.expect_value(t, parse_error, nil)
	defer settings.destroy(&s)
	defer settings.diagnostics_destroy(&d)
	testing.expect_value(t, len(d), 2)
	testing.expect_value(t, s.window.rows, 32767)
	testing.expect_value(t, s.window.padding, 0)
	testing.expect_value(t, s.scrollback.lines, 0)
	testing.expect_value(t, s.font.size, 200)
	testing.expect_value(t, s.font.line_height, 4)
	testing.expect_value(t, s.colors.selection_foreground, nil)
}

@(test)
file_lifecycle :: proc(t: ^testing.T) {
	directory, directory_error := os.mkdir_temp("tests/settings", "io-", context.allocator)
	testing.expect_value(t, directory_error, nil)
	if directory_error != nil { return }
	defer delete(directory)
	defer testing.expect_value(t, os.remove_all(directory), nil)
	path, path_error := strings.concatenate({directory, "/nested/settings.ini"})
	testing.expect_value(t, path_error, nil)
	if path_error != nil { return }
	defer delete(path)
	source: string
	s, d, created, migrated, migration_error, err := settings.load(
		path, extra_comments = {"keys.edit.copy = Ctrl+C"}, source_out = &source,
	)
	defer delete(source)
	defer settings.destroy(&s)
	defer settings.diagnostics_destroy(&d)
	testing.expect_value(t, err, nil)
	testing.expect(t, created)
	testing.expect_value(t, migrated, false)
	testing.expect_value(t, migration_error, settings.Save_Error.None)
	testing.expect_value(t, len(d), 0)
	if err != nil { return }
	text, text_error := settings.default_text(extra_comments = {"keys.edit.copy = Ctrl+C"})
	defer delete(text)
	testing.expect_value(t, text_error, nil)
	bytes, read_error := os.read_entire_file(path, context.allocator)
	defer delete(bytes)
	testing.expect_value(t, read_error, nil)
	testing.expect_value(t, string(bytes), text)
	testing.expect_value(t, source, text)
	loaded_source: string
	loaded, loaded_diagnostics, loaded_created, loaded_migrated, loaded_migration_error, loaded_error :=
		settings.load(path, extra_comments = {"keys.edit.copy = Ctrl+C"}, source_out = &loaded_source)
	defer delete(loaded_source)
	defer settings.destroy(&loaded)
	defer settings.diagnostics_destroy(&loaded_diagnostics)
	testing.expect_value(t, loaded_error, nil)
	testing.expect_value(t, loaded_created, false)
	testing.expect_value(t, loaded_migrated, false)
	testing.expect_value(t, loaded_migration_error, settings.Save_Error.None)
	testing.expect_value(t, len(loaded_diagnostics), 0)
	expect_settings(t, loaded, s)
	testing.expect_value(t, loaded_source, text)
	modified_text :: `font.family = Custom
font.size = invalid
`
	testing.expect_value(t, os.write_entire_file(path, modified_text), nil)
	modified_source: string
	modified, modified_diagnostics, modified_created, modified_migrated, modified_migration_error, modified_error :=
		settings.load(path, extra_comments = {"keys.edit.copy = Ctrl+C"}, source_out = &modified_source)
	defer delete(modified_source)
	defer settings.destroy(&modified)
	defer settings.diagnostics_destroy(&modified_diagnostics)
	testing.expect_value(t, modified_error, nil)
	testing.expect_value(t, modified_created, false)
	testing.expect_value(t, modified_migrated, false)
	testing.expect_value(t, modified_migration_error, settings.Save_Error.None)
	testing.expect_value(t, len(modified_diagnostics), 1)
	testing.expect_value(t, modified.font.family, "Custom")
	testing.expect_value(t, modified.font.size, 12)
	testing.expect_value(t, modified_source, modified_text)
	testing.expect(t, loaded_source == text, "the earlier source remains owned after another load")
	unread_source: string
	bad, bad_diagnostics, bad_created, bad_migrated, bad_migration_error, bad_error :=
		settings.load(directory, source_out = &unread_source)
	defer settings.destroy(&bad)
	defer settings.diagnostics_destroy(&bad_diagnostics)
	testing.expect(t, bad_error != nil)
	testing.expect_value(t, unread_source, "")
	testing.expect_value(t, bad_created, false)
	testing.expect_value(t, bad_migrated, false)
	testing.expect_value(t, bad_migration_error, settings.Save_Error.None)
	testing.expect_value(t, len(bad_diagnostics), 0)
	blocked, blocked_path_error := strings.concatenate({path, "/child/settings.ini"})
	defer delete(blocked)
	testing.expect_value(t, blocked_path_error, nil)
	failed, failed_diagnostics, failed_created, failed_migrated, failed_migration_error, failed_error := settings.load(blocked)
	defer settings.destroy(&failed)
	defer settings.diagnostics_destroy(&failed_diagnostics)
	testing.expect(t, failed_error != nil)
	testing.expect_value(t, failed_created, false)
	testing.expect_value(t, failed_migrated, false)
	testing.expect_value(t, failed_migration_error, settings.Save_Error.None)
	testing.expect_value(t, len(failed_diagnostics), 0)
}

@(test)
invalid_values :: proc(t: ^testing.T) {
	cases := []string{
		"font.family =", "shell.command = \"\"", "shell.directory = \"",
		"font.family = \xff", "font.family = a\x00b",
		"font.size = 201", "font.size = -1", "font.size = 12tail",
		"font.line_height = 0.49", "font.line_height = 4.01", "font.line_height = +Inf",
		"window.columns = 32768", "window.columns = 0", "window.rows = -1",
		"window.padding = -1", "window.padding = 1025", "scrollback.lines = 10000001",
		"window.rows = 999999999999999999999999999999999", "window.rows = 2 # comment",
		"cursor.style = unknown", "cursor.blink = 1", "terminal.copy_on_select = False",
		"colors.foreground = #gg1234", "colors.background = 0f1115",
		"colors.selection_foreground = #12345678", "cursor.blink = true # comment",
		"cursor.animation = Smear", "cursor.animation = fade", "cursor.animation_duration = 19",
		"cursor.animation_duration = 501", "cursor.animation_duration = 100ms",
		"cursor.animation_strength = -1", "cursor.animation_strength = 101",
		"cursor.animation_strength = 65.5", "cursor.animation_movement = no",
		"cursor.animation_across_panes = no",
	}
	baseline, baseline_error := settings.defaults()
	defer settings.destroy(&baseline)
	testing.expect_value(t, baseline_error, nil)
	for text in cases {
		s, d, err := settings.parse(text)
		defer settings.destroy(&s)
		defer settings.diagnostics_destroy(&d)
		testing.expect_value(t, err, nil)
		testing.expect_value(t, len(d), 1)
		expect_settings(t, s, baseline)
	}
}

@(test)
glass_settings :: proc(t: ^testing.T) {
	baseline, baseline_error := settings.defaults()
	defer settings.destroy(&baseline)
	testing.expect_value(t, baseline_error, nil)
	testing.expect_value(t, baseline.interface.style, settings.Interface_Style.Opaque)
	testing.expect_value(t, baseline.interface.glass_accent, settings.Glass_Accent.Vibrancy)
	testing.expect_value(t, baseline.interface.backdrop_brightness, 55)
	testing.expect_value(t, baseline.interface.backdrop_softness, 100)
	testing.expect_value(t, baseline.interface.glass_frost, 35)

	fixture :: `interface.style = desktop
interface.glass_accent = aurora
interface.backdrop_brightness = 0
interface.backdrop_softness = 100
interface.glass_frost = 10`
	s, d, err := settings.parse(fixture)
	defer settings.destroy(&s)
	defer settings.diagnostics_destroy(&d)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, len(d), 0)
	testing.expect_value(t, s.interface.style, settings.Interface_Style.Desktop)
	testing.expect_value(t, s.interface.glass_accent, settings.Glass_Accent.Aurora)
	testing.expect_value(t, s.interface.backdrop_brightness, 0)
	testing.expect_value(t, s.interface.backdrop_softness, 100)
	testing.expect_value(t, s.interface.glass_frost, 10)
	for key in ([?]string{
		"interface.style",
		"interface.glass_accent",
		"interface.backdrop_brightness",
		"interface.backdrop_softness",
		"interface.glass_frost",
	}) {
		testing.expect_value(t, settings.group_title(key), "Interface")
	}

	invalid := []struct {
		text, key, message: string,
		kind:               settings.Diagnostic_Kind,
	} {
		{
			"interface.style = translucent",
			"interface.style",
			`"translucent" is not one of opaque, desktop`,
			.Invalid_Value,
		},
		{
			"interface.glass_accent = neon",
			"interface.glass_accent",
			`"neon" is not one of vibrancy, aurora`,
			.Invalid_Value,
		},
		{"interface.backdrop_brightness = 101", "interface.backdrop_brightness",
			"101 is out of range 0..100", .Out_Of_Range},
		{"interface.backdrop_brightness = -1", "interface.backdrop_brightness",
			"-1 is out of range 0..100", .Out_Of_Range},
		{"interface.backdrop_softness = 101", "interface.backdrop_softness",
			"101 is out of range 0..100", .Out_Of_Range},
		{"interface.glass_frost = 9", "interface.glass_frost", "9 is out of range 10..100",
			.Out_Of_Range},
		{"interface.glass_frost = 101", "interface.glass_frost", "101 is out of range 10..100",
			.Out_Of_Range},
	}
	for c in invalid {
		bad, bad_diagnostics, bad_error := settings.parse(c.text)
		testing.expect_value(t, bad_error, nil)
		testing.expect_value(t, bad.interface.style, settings.Interface_Style.Opaque)
		testing.expect_value(t, bad.interface.glass_accent, settings.Glass_Accent.Vibrancy)
		testing.expect_value(t, bad.interface.backdrop_brightness, 55)
		testing.expect_value(t, bad.interface.backdrop_softness, 100)
		testing.expect_value(t, bad.interface.glass_frost, 35)
		if testing.expect_value(t, len(bad_diagnostics), 1) {
			testing.expect_value(t, bad_diagnostics[0].key, c.key)
			testing.expect_value(t, bad_diagnostics[0].kind, c.kind)
			testing.expect_value(t, bad_diagnostics[0].message, c.message)
		}
		settings.destroy(&bad)
		settings.diagnostics_destroy(&bad_diagnostics)
	}
}

@(test)
ownership :: proc(t: ^testing.T) {
	input, input_error := strings.clone(`font.family = Owned
unknown = value`)
	testing.expect_value(t, input_error, nil)
	s, d, err := settings.parse(input)
	delete(input)
	defer settings.destroy(&s)
	defer settings.diagnostics_destroy(&d)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, s.font.family, "Owned")
	testing.expect_value(t, len(d), 1)
	testing.expect_value(t, d[0].key, "unknown")
	testing.expect_value(t, d[0].message, `unknown key "unknown"; expected a key from the settings schema`)
	partial := settings.Settings{}
	settings.destroy(&partial)
	settings.destroy(&partial)
}

Failure_Allocator :: struct {
	backing: runtime.Allocator,
	remaining: int,
}

@(require_results)
failure_allocate :: proc(
	user: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	state := cast(^Failure_Allocator)user
	allocating := mode == .Alloc || mode == .Alloc_Non_Zeroed ||
	              mode == .Resize || mode == .Resize_Non_Zeroed
	if size > 0 && allocating {
		if state.remaining == 0 { return nil, .Out_Of_Memory }
		state.remaining -= 1
	}
	return state.backing.procedure(
		state.backing.data, mode, size, alignment, old_memory, old_size, location,
	)
}

@(test)
allocation_failures :: proc(t: ^testing.T) {
	for limit in 0..<64 {
		state := Failure_Allocator{context.allocator, limit}
		allocator := runtime.Allocator{failure_allocate, &state}
		s, d, err := settings.parse(`font.family = Replacement
unknown = x
window.rows = 0
window.rows = 4
shell.command = Replacement
keys.edit.copy = Ctrl+C
keys.edit.copy = Ctrl+Insert`, allocator)
		settings.destroy(&s)
		settings.diagnostics_destroy(&d)
		testing.expect(t, err == nil || err == .Out_Of_Memory)
		state.remaining = limit
		generated, generated_error := settings.default_text(allocator, {"keys.edit.copy = Ctrl+C"})
		delete(generated, allocator)
		testing.expect(t, generated_error == nil || generated_error == .Out_Of_Memory)
	}
	text, text_error := settings.default_text(runtime.nil_allocator())
	testing.expect_value(t, text, "")
	testing.expect_value(t, text_error, runtime.Allocator_Error.Out_Of_Memory)
}

expect_settings :: proc(t: ^testing.T, actual, expected: settings.Settings) {
	testing.expect_value(t, actual.font, expected.font)
	testing.expect_value(t, actual.shell, expected.shell)
	testing.expect_value(t, actual.window, expected.window)
	testing.expect_value(t, actual.scrollback, expected.scrollback)
	testing.expect_value(t, actual.terminal, expected.terminal)
	testing.expect_value(t, actual.cursor, expected.cursor)
	testing.expect_value(t, actual.colors, expected.colors)
	testing.expect_value(t, len(actual.keys), len(expected.keys))
	for binding, i in actual.keys {
		if i < len(expected.keys) { testing.expect_value(t, binding, expected.keys[i]) }
	}
}
@(test)
key_bindings :: proc(t: ^testing.T) {
	fixture, clone_error := strings.clone("keys.edit.copy = Ctrl+Shift+C, Ctrl+Insert\r\n" +
		"keys.unknown.command = not a chord\r\nkeys.edit.copy =\r\nkeys. = Ctrl+A\r\n")
	if !testing.expect_value(t, clone_error, nil) { return }
	s, diagnostics, err := settings.parse(fixture)
	delete(fixture)
	defer settings.destroy(&s)
	defer settings.diagnostics_destroy(&diagnostics)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, len(s.keys), 3)
	testing.expect_value(t, s.keys[0], settings.Key_Binding{"edit.copy", "", 3})
	testing.expect_value(t, s.keys[1], settings.Key_Binding{"unknown.command", "not a chord", 2})
	testing.expect_value(t, s.keys[2], settings.Key_Binding{"", "Ctrl+A", 4})
	testing.expect_value(t, len(diagnostics), 1)
	testing.expect_value(t, diagnostics[0].kind, settings.Diagnostic_Kind.Duplicate_Key)
	testing.expect_value(t, diagnostics[0].line, 3)
	testing.expect_value(t, diagnostics[0].key, "keys.edit.copy")
	testing.expect_value(t, settings.diagnostic_append(&diagnostics, 2,
		"keys.unknown.command", "unknown command name"), nil)
	testing.expect_value(t, diagnostics[1].message, "unknown command name")
	text, text_error := settings.default_text(extra_comments = {"keys.edit.copy = Ctrl+Shift+C, Ctrl+Insert"})
	defer delete(text)
	testing.expect_value(t, text_error, nil)
	testing.expect(t, strings.has_suffix(text, "# keys.edit.copy = Ctrl+Shift+C, Ctrl+Insert\n"))
	parsed, parsed_diagnostics, parsed_error := settings.parse(text)
	defer settings.destroy(&parsed)
	defer settings.diagnostics_destroy(&parsed_diagnostics)
	testing.expect_value(t, parsed_error, nil)
	testing.expect_value(t, len(parsed.keys), 0)
	testing.expect_value(t, len(parsed_diagnostics), 0)
}

@(test)
tab_orientation_defaults_to_horizontal_and_accepts_vertical :: proc(t: ^testing.T) {
	defaults, default_error := settings.defaults()
	if !testing.expect_value(t, default_error, nil) {return}
	defer settings.destroy(&defaults)
	testing.expect_value(t, defaults.tabs.orientation, settings.Tabs_Orientation.Horizontal)

	s, diagnostics, parse_error := settings.parse("tabs.orientation = vertical\n")
	if !testing.expect_value(t, parse_error, nil) {return}
	defer settings.destroy(&s)
	defer settings.diagnostics_destroy(&diagnostics)
	testing.expect_value(t, s.tabs.orientation, settings.Tabs_Orientation.Vertical)
	testing.expect_value(t, len(diagnostics), 0)

	invalid, invalid_diagnostics, invalid_error := settings.parse(
		"pane.gap = 6\ntabs.orientation = diagonal\n",
	)
	if !testing.expect_value(t, invalid_error, nil) {return}
	defer settings.destroy(&invalid)
	defer settings.diagnostics_destroy(&invalid_diagnostics)
	testing.expect_value(t, invalid.tabs.orientation, settings.Tabs_Orientation.Horizontal)
	if !testing.expect_value(t, len(invalid_diagnostics), 1) {return}
	testing.expect_value(t, invalid_diagnostics[0].line, 2)
	testing.expect_value(t, invalid_diagnostics[0].key, "tabs.orientation")
}

@(test)
retired_vertical_scope_is_ignored_and_absent_from_the_schema :: proc(t: ^testing.T) {
	for source in ([?]string{
		"tabs.vertical_scope = all\n",
		"tabs.vertical_scope = workspace\n",
		"tabs.vertical_scope = panes\n",
	}) {
		s, diagnostics, parse_error := settings.parse(source)
		if !testing.expect_value(t, parse_error, nil) {return}
		testing.expect_value(t, len(diagnostics), 0)
		testing.expect_value(t, s.tabs.orientation, settings.Tabs_Orientation.Horizontal)
		settings.destroy(&s)
		settings.diagnostics_destroy(&diagnostics)
	}
	for entry in settings.SCHEMA {testing.expect(t, entry.key != "tabs.vertical_scope")}
}

// Pane headers are always shown (WORK-456); a settings file that still hides them loads without a
// complaint, and the lines after the retired key still apply.
@(test)
retired_show_headers_is_ignored_and_absent_from_the_schema :: proc(t: ^testing.T) {
	for source in ([?]string{
		"pane.show_headers = false\npane.gap = 7\n",
		"pane.show_headers = true\npane.gap = 7\n",
		"pane.show_headers = maybe\npane.gap = 7\n",
	}) {
		s, diagnostics, parse_error := settings.parse(source)
		if !testing.expect_value(t, parse_error, nil) {return}
		testing.expect_value(t, len(diagnostics), 0)
		testing.expect_value(t, s.pane.gap, 7)
		settings.destroy(&s)
		settings.diagnostics_destroy(&diagnostics)
	}
	for entry in settings.SCHEMA {testing.expect(t, entry.key != "pane.show_headers")}
}

@(test)
activity_panel_view_defaults_to_comfy_and_refuses_unknown_values :: proc(t: ^testing.T) {
	s, d, err := settings.parse("")
	defer settings.destroy(&s)
	defer settings.diagnostics_destroy(&d)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, s.status.panel_view, settings.Status_Panel_View.Comfy)
	dense, dense_issues, dense_err := settings.parse("status.panel_view = dense\n")
	defer settings.destroy(&dense)
	defer settings.diagnostics_destroy(&dense_issues)
	testing.expect_value(t, dense_err, nil)
	testing.expect_value(t, len(dense_issues), 0)
	testing.expect_value(t, dense.status.panel_view, settings.Status_Panel_View.Dense)
	bad, issues, bad_err := settings.parse("status.panel_view = roomy\n")
	defer settings.destroy(&bad)
	defer settings.diagnostics_destroy(&issues)
	testing.expect_value(t, bad_err, nil)
	testing.expect_value(t, len(issues), 1)
	testing.expect_value(t, bad.status.panel_view, settings.Status_Panel_View.Comfy)
}

// WORK-406, WORK-412: rows default to pane titles with the message and workspace, grouped by status;
// an unknown value keeps the default.
@(test)
activity_rows_default_to_pane_titles_grouped_by_status :: proc(t: ^testing.T) {
	s, d, err := settings.parse("")
	defer settings.destroy(&s)
	defer settings.diagnostics_destroy(&d)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, s.status.group_by, settings.Status_Group.Status)
	testing.expect_value(t, s.status.row_name, settings.Status_Row_Name.Pane)
	testing.expect_value(t, s.status.row_terms, settings.Status_Row_Terms{.Message, .Workspace})
	text := "status.group_by = workspace\nstatus.row_name = folder\nstatus.row_terms = tab, program\n"
	set, set_issues, set_err := settings.parse(text)
	defer settings.destroy(&set)
	defer settings.diagnostics_destroy(&set_issues)
	testing.expect_value(t, set_err, nil)
	testing.expect_value(t, len(set_issues), 0)
	testing.expect_value(t, set.status.group_by, settings.Status_Group.Workspace)
	testing.expect_value(t, set.status.row_name, settings.Status_Row_Name.Folder)
	testing.expect_value(t, set.status.row_terms, settings.Status_Row_Terms{.Program, .Tab})
	bad, issues, bad_err := settings.parse("status.group_by = app\nstatus.row_terms = message, colour\n")
	defer settings.destroy(&bad)
	defer settings.diagnostics_destroy(&issues)
	testing.expect_value(t, bad_err, nil)
	testing.expect_value(t, len(issues), 2)
	testing.expect_value(t, bad.status.group_by, settings.Status_Group.Status)
	testing.expect_value(t, bad.status.row_terms, settings.Status_Row_Terms{.Message, .Workspace})
}

@(test)
dock_size_settings_default_to_the_previous_sizes_and_clamp :: proc(t: ^testing.T) {
	s, d, err := settings.parse("")
	defer settings.destroy(&s)
	defer settings.diagnostics_destroy(&d)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, s.tabs.rail_width, 208)
	testing.expect_value(t, s.status.panel_width, 300)
	testing.expect_value(t, s.status.panel_height, 45)
	bad, issues, bad_err := settings.parse(
		"tabs.rail_width = 100\nstatus.panel_width = 900\nstatus.panel_height = 95\n",
	)
	defer settings.destroy(&bad)
	defer settings.diagnostics_destroy(&issues)
	testing.expect_value(t, bad_err, nil)
	testing.expect_value(t, len(issues), 3)
	testing.expect_value(t, bad.tabs.rail_width, 208)
	testing.expect_value(t, bad.status.panel_width, 300)
	testing.expect_value(t, bad.status.panel_height, 45)
}

@(test)
cursor_animation_starts_off_and_accepts_its_bounds :: proc(t: ^testing.T) {
	defaults, default_error := settings.defaults()
	if !testing.expect_value(t, default_error, nil) {return}
	defer settings.destroy(&defaults)
	testing.expect_value(t, defaults.cursor.animation, settings.Cursor_Animation.Off)
	testing.expect(t, defaults.cursor.animation_across_panes)
	cases := [?]struct {
		source:             string,
		animation:          settings.Cursor_Animation,
		duration, strength: int,
		movement, across_panes: bool,
	} {
		{"cursor.animation = smooth\ncursor.animation_duration = 20\ncursor.animation_strength = 0\n",
			.Smooth, 20, 0, true, true},
		{"cursor.animation = smear\ncursor.animation_duration = 500\ncursor.animation_strength = 100\n" +
			"cursor.animation_movement = false\ncursor.animation_across_panes = false\n",
			.Smear, 500, 100, false, false},
		{"cursor.animation = trail\ncursor.animation_movement = false\ncursor.animation_strength = 0\n",
			.Trail, defaults.cursor.animation_duration, 0, false, true},
	}
	for c in cases {
		s, d, err := settings.parse(c.source)
		defer settings.destroy(&s)
		defer settings.diagnostics_destroy(&d)
		testing.expect_value(t, err, nil)
		testing.expect_value(t, len(d), 0)
		testing.expect_value(t, s.cursor.animation, c.animation)
		testing.expect_value(t, s.cursor.animation_duration, c.duration)
		testing.expect_value(t, s.cursor.animation_strength, c.strength)
		testing.expect_value(t, s.cursor.animation_movement, c.movement)
		testing.expect_value(t, s.cursor.animation_across_panes, c.across_panes)
		testing.expect_value(t, s.cursor.style, defaults.cursor.style)
	}
}

// Markdown style defaults are D-080's look: follow the GUI and shell fonts, at its sizes and spacing.
@(test)
markdown_style_defaults_keep_the_original_look_and_clamp :: proc(t: ^testing.T) {
	defaults, default_error := settings.defaults()
	if !testing.expect_value(t, default_error, nil) {return}
	defer settings.destroy(&defaults)
	m := defaults.markdown
	testing.expect_value(t, m.font_family, "")
	testing.expect_value(t, m.code_font_family, "")
	testing.expect_value(t, m.font_size, 0)
	testing.expect_value(t, m.line_height, 1.5)
	testing.expect_value(t, m.heading_sizes, [6]f64{1.75, 1.4, 1.15, 1, 1, 1})
	testing.expect_value(t, m.heading_weight, settings.Heading_Weight.Bold)
	testing.expect_value(t, m.paragraph_spacing, 0.7)
	testing.expect_value(t, m.code_size, 0.9)
	testing.expect_value(t, m.text_width, 720)
	testing.expect_value(t, settings.group_title("markdown.h1_size"), "Markdown")

	s, d, err := settings.parse(
		"markdown.font_family = Georgia\nmarkdown.code_font_family = Consolas\nmarkdown.font_size = 12\n" +
		"markdown.line_height = 1.8\nmarkdown.h1_size = 2.5\nmarkdown.h6_size = 0.85\n" +
		"markdown.heading_weight = semibold\nmarkdown.paragraph_spacing = 1.2\nmarkdown.code_size = 1\n" +
		"markdown.text_width = 0\n",
	)
	defer settings.destroy(&s)
	defer settings.diagnostics_destroy(&d)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, len(d), 0)
	testing.expect_value(t, s.markdown.font_family, "Georgia")
	testing.expect_value(t, s.markdown.code_font_family, "Consolas")
	testing.expect_value(t, s.markdown.font_size, 12)
	testing.expect_value(t, s.markdown.line_height, 1.8)
	testing.expect_value(t, s.markdown.heading_sizes, [6]f64{2.5, 1.4, 1.15, 1, 1, 0.85})
	testing.expect_value(t, s.markdown.heading_weight, settings.Heading_Weight.Semibold)
	testing.expect_value(t, s.markdown.paragraph_spacing, 1.2)
	testing.expect_value(t, s.markdown.code_size, 1)
	testing.expect_value(t, s.markdown.text_width, 0)
	h6 := settings.schema_find("markdown.h6_size")
	if testing.expect(t, h6 != nil) {testing.expect_value(t, settings.value_text(&s, h6^), "0.85")}

	bad, issues, bad_err := settings.parse(
		"markdown.h2_size = 9\nmarkdown.line_height = 0.5\nmarkdown.heading_weight = heavy\n" +
		"markdown.text_width = -5\n",
	)
	defer settings.destroy(&bad)
	defer settings.diagnostics_destroy(&issues)
	testing.expect_value(t, bad_err, nil)
	testing.expect_value(t, len(issues), 4)
	testing.expect_value(t, bad.markdown, defaults.markdown)
}

// HTML files have their own switch, apart from pane.web_links, and the web pane search alias finds it.
@(test)
html_files_open_in_a_web_pane_by_default_and_parse_apart_from_web_links :: proc(t: ^testing.T) {
	defaults, err := settings.defaults()
	testing.expect_value(t, err, nil)
	defer settings.destroy(&defaults)
	testing.expect(t, defaults.pane.html_files)
	entry := settings.schema_find("pane.html_files")
	if testing.expect(t, entry != nil) {
		testing.expect_value(t, entry.title, "Open HTML files in a web pane")
		testing.expect(t, strings.contains(entry.keywords, "browser"))
		testing.expect_value(t, settings.group_title(entry.key), "Panes")
	}

	off, issues, parse_err := settings.parse("pane.html_files = false\n")
	defer settings.destroy(&off)
	defer settings.diagnostics_destroy(&issues)
	testing.expect_value(t, parse_err, nil)
	testing.expect_value(t, len(issues), 0)
	testing.expect(t, !off.pane.html_files)
	testing.expect(t, off.pane.web_links)
}

@(test)
markdown_editor_and_neovim_rich_markdown_settings_default_and_validate :: proc(t: ^testing.T) {
	defaults, err := settings.defaults()
	testing.expect_value(t, err, nil)
	defer settings.destroy(&defaults)
	testing.expect_value(t, defaults.markdown.editor, settings.Markdown_Editor.Neovim)
	testing.expect(t, defaults.neovim.rich_markdown)

	s, issues, parse_err := settings.parse("markdown.editor = builtin\nneovim.rich_markdown = false\n")
	defer settings.destroy(&s)
	defer settings.diagnostics_destroy(&issues)
	testing.expect_value(t, parse_err, nil)
	testing.expect_value(t, len(issues), 0)
	testing.expect_value(t, s.markdown.editor, settings.Markdown_Editor.Builtin)
	testing.expect(t, !s.neovim.rich_markdown)

	bad, bad_issues, bad_err := settings.parse("markdown.editor = emacs\n")
	defer settings.destroy(&bad)
	defer settings.diagnostics_destroy(&bad_issues)
	testing.expect_value(t, bad_err, nil)
	testing.expect_value(t, len(bad_issues), 1)
	testing.expect_value(t, bad.markdown.editor, settings.Markdown_Editor.Neovim)
}

@(test)
remote_access_settings_default_and_validate :: proc(t: ^testing.T) {
	defaults, err := settings.defaults()
	testing.expect_value(t, err, nil)
	defer settings.destroy(&defaults)
	testing.expect(t, !defaults.remote.enabled)
	testing.expect_value(t, defaults.remote.port, 7777)
	testing.expect(t, !defaults.remote.push_when_focused)
	testing.expect_value(t, settings.group_title("remote.enabled"), "Remote access")

	s, issues, parse_err := settings.parse(
		"remote.enabled = true\nremote.port = 8443\nremote.push_when_focused = true\n",
	)
	defer settings.destroy(&s)
	defer settings.diagnostics_destroy(&issues)
	testing.expect_value(t, parse_err, nil)
	testing.expect_value(t, len(issues), 0)
	testing.expect(t, s.remote.enabled)
	testing.expect_value(t, s.remote.port, 8443)
	testing.expect(t, s.remote.push_when_focused)

	bad, bad_issues, bad_err := settings.parse("remote.port = 80\n")
	defer settings.destroy(&bad)
	defer settings.diagnostics_destroy(&bad_issues)
	testing.expect_value(t, bad_err, nil)
	testing.expect_value(t, len(bad_issues), 1)
	testing.expect_value(t, bad.remote.port, 7777)
}
