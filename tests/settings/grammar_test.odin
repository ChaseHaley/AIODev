package settings_test

import "core:fmt"
import "core:strings"
import "core:testing"
import "aio:settings"

@(test)
grammar_reads_comments_empty_values_and_quoted_strings :: proc(t: ^testing.T) {
	text := "# font.size = 10\ntheme.custom.mine.selection_foreground =\nfont.family = \"  Mono  \"\n"
	parsed, diagnostics, parse_error := settings.parse(text)
	defer settings.destroy(&parsed)
	defer settings.diagnostics_destroy(&diagnostics)
	testing.expect_value(t, parse_error, nil)
	testing.expect_value(t, len(diagnostics), 0)
	testing.expect_value(t, parsed.font.size, 12)
	testing.expect_value(t, parsed.font.family, "  Mono  ")
	testing.expect_value(t, parsed.colors.selection_foreground, nil)
}

@(test)
value_encoder_covers_every_schema_kind :: proc(t: ^testing.T) {
	Cases :: struct {
		key, value, expected: string,
	}
	cases := [?]Cases{
		{"font.family", "  Mono  ", "\"  Mono  \""},
		{"font.family", "", "\"\""},
		{"pane.gap", "5", "5"},
		{"font.size", "12.5", "12.5"},
		{"cursor.blink", "true", "true"},
		{"theme.name", "tide-dark", "\"tide-dark\""},
		{"tabs.orientation", "vertical", "vertical"},
	}
	for c in cases {
		entry := settings.schema_find(c.key)
		if !testing.expect(t, entry != nil) {continue}
		b, build_error := strings.builder_make()
		if !testing.expect_value(t, build_error, nil) {continue}
		encode_error := settings.encode_value(&b, entry^, c.value)
		testing.expect_value(t, encode_error, nil)
		testing.expect_value(t, strings.to_string(b), c.expected)
		strings.builder_destroy(&b)
	}
}

@(test)
default_text_quotes_string_values :: proc(t: ^testing.T) {
	text, text_error := settings.default_text()
	defer delete(text)
	testing.expect_value(t, text_error, nil)
	testing.expect(t, strings.contains(text, "font.family = \"Cascadia Mono\"\n"))
	testing.expect(t, strings.contains(text, "profile.default.command = \"pwsh.exe -NoLogo\"\n"))
}

@(test)
encoded_defaults_parse_without_diagnostics :: proc(t: ^testing.T) {
	for entry in settings.SCHEMA {
		b, build_error := strings.builder_make()
		if !testing.expect_value(t, build_error, nil) {return}
		encode_error := settings.encode_value(&b, entry, entry.default_value)
		testing.expect_value(t, encode_error, nil)
		text := fmt.tprintf("%s = %s\n", entry.key, strings.to_string(b))
		strings.builder_destroy(&b)
		parsed, diagnostics, parse_error := settings.parse(text)
		testing.expectf(t, parse_error == nil, "%s: %v", entry.key, parse_error)
		testing.expectf(t, len(diagnostics) == 0, "%s wrote a diagnostic", entry.key)
		settings.destroy(&parsed)
		settings.diagnostics_destroy(&diagnostics)
	}
}

@(test)
grammar_reports_duplicate_positions_and_callers_keep_policies :: proc(t: ^testing.T) {
	text := "font.size = 10\nfont.size = 12\n"
	parsed, diagnostics, parse_error := settings.parse(text)
	defer settings.destroy(&parsed)
	defer settings.diagnostics_destroy(&diagnostics)
	testing.expect_value(t, parse_error, nil)
	testing.expect_value(t, len(diagnostics), 1)
	if len(diagnostics) == 1 {
		testing.expect_value(t, diagnostics[0].line, 2)
		testing.expect_value(t, diagnostics[0].key, "font.size")
		testing.expect_value(t, diagnostics[0].kind, settings.Diagnostic_Kind.Duplicate_Key)
		testing.expect_value(
			t,
			diagnostics[0].message,
			`duplicate key "font.size"; last value wins`,
		)
	}
	testing.expect_value(t, parsed.font.size, 12)

	updated, message, edit_error := settings.edit_text(text, "font.size", "14")
	defer delete(updated)
	defer delete(message)
	testing.expect_value(t, edit_error, nil)
	testing.expect_value(t, message, "")
	testing.expect_value(t, updated, "font.size = 14\n")
}
