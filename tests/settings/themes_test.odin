package settings_test

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import "aio:settings"
import theme_api "cosmos:theme"
import "cosmos:testkit"

THEMES :: testkit.BUNDLED_THEMES_DIRECTORY

// Parses `source` with the theme files of `directory`, as the app parses a revision with its inputs.
@(private)
parse_themes :: proc(
	source, directory: string,
) -> (
	settings.Settings,
	[dynamic]settings.Diagnostic,
	runtime.Allocator_Error,
) {
	inputs, err := settings.inputs_read(directory, nil)
	defer settings.inputs_destroy(&inputs)
	if err != nil {return {}, {}, err}
	return settings.parse(source, inputs = &inputs)
}

// The revision a theme edit of `source` resolves against.
@(private)
theme_model :: proc(source, directory: string) -> settings.Settings {
	s, diagnostics, _ := parse_themes(source, directory)
	settings.diagnostics_destroy(&diagnostics)
	return s
}

@(private)
edit_color :: proc(source, token, value: string, directory := "") -> (string, string, string, settings.Theme_Edit_Error) {
	s := theme_model(source, directory)
	defer settings.destroy(&s)
	return settings.theme_color_edit(&s, source, token, value)
}

@(private)
edit_glass :: proc(
	source: string,
	field: theme_api.Glass_Field,
	value: string,
	directory := "",
) -> (string, string, string, settings.Theme_Edit_Error) {
	s := theme_model(source, directory)
	defer settings.destroy(&s)
	return settings.theme_glass_edit(&s, source, field, value)
}

@(private)
edit_duplicate :: proc(source: string, directory := "") -> (string, string, settings.Theme_Edit_Error) {
	s := theme_model(source, directory)
	defer settings.destroy(&s)
	return settings.theme_duplicate(&s, source)
}

@(private)
edit_rename :: proc(source, id: string, directory := "") -> (string, string, settings.Theme_Edit_Error) {
	s := theme_model(source, directory)
	defer settings.destroy(&s)
	return settings.theme_rename(&s, source, id)
}

@(private)
edit_name :: proc(source, name: string, directory := "") -> (string, string, settings.Theme_Edit_Error) {
	s := theme_model(source, directory)
	defer settings.destroy(&s)
	return settings.theme_name_edit(&s, source, name)
}

@(private)
edit_delete :: proc(source: string, directory := "") -> (string, string, settings.Theme_Edit_Error) {
	s := theme_model(source, directory)
	defer settings.destroy(&s)
	return settings.theme_delete(&s, source)
}

@(test)
shipped_themes_resolve_after_parsing :: proc(t: ^testing.T) {
	cases := [?]struct {id: string, background, ansi_red: settings.Color, light: bool} {
		{"studio-dark", {0x12, 0x12, 0x15}, {0xff, 0x7c, 0x87}, false},
		{"studio-light", {0xff, 0xff, 0xff}, {0xc0, 0x2f, 0x3f}, true},
		{"tide-dark", {0x15, 0x1e, 0x26}, {0xf2, 0x82, 0x82}, false},
		{"tide-light", {0xf8, 0xfa, 0xfc}, {0xb5, 0x3a, 0x3a}, true},
		{"ember-dark", {0x22, 0x1d, 0x1a}, {0xef, 0x7d, 0x6f}, false},
		{"ember-light", {0xfb, 0xf8, 0xf5}, {0xb3, 0x3e, 0x2e}, true},
		{"tokyonight-night", {0x1a, 0x1b, 0x26}, {0xf7, 0x76, 0x8e}, false},
		{"tokyonight-storm", {0x24, 0x28, 0x3b}, {0xf7, 0x76, 0x8e}, false},
		{"tokyonight-moon", {0x22, 0x24, 0x36}, {0xff, 0x75, 0x7f}, false},
		{"tokyonight-day", {0xe1, 0xe2, 0xe7}, {0xf5, 0x2a, 0x65}, true},
		{"catppuccin-latte", {0xef, 0xf1, 0xf5}, {0xd2, 0x0f, 0x39}, true},
		{"catppuccin-frappe", {0x30, 0x34, 0x46}, {0xe7, 0x82, 0x84}, false},
		{"catppuccin-macchiato", {0x24, 0x27, 0x3a}, {0xed, 0x87, 0x96}, false},
		{"catppuccin-mocha", {0x1e, 0x1e, 0x2e}, {0xf3, 0x8b, 0xa8}, false},
		{"gruvbox-dark", {0x28, 0x28, 0x28}, {0xcc, 0x24, 0x1d}, false},
		{"gruvbox-light", {0xfb, 0xf1, 0xc7}, {0xcc, 0x24, 0x1d}, true},
		{"palenight", {0x29, 0x2d, 0x3e}, {0xff, 0x53, 0x70}, false},
		{"one-dark", {0x28, 0x2c, 0x34}, {0xe0, 0x6c, 0x75}, false},
		{"dracula", {0x28, 0x2a, 0x36}, {0xff, 0x55, 0x55}, false},
		{"nord", {0x2e, 0x34, 0x40}, {0xbf, 0x61, 0x6a}, false},
	}
	for fixture in cases {
		s, d, err := parse_themes(fmt.tprintf("theme.name = %s\n", fixture.id), THEMES)
		defer settings.destroy(&s)
		defer settings.diagnostics_destroy(&d)
		testing.expect_value(t, err, nil)
		testing.expect_value(t, len(d), 0)
		theme := s.active_theme
		testing.expect_value(t, s.colors.background, fixture.background)
		testing.expect_value(t, s.colors.palette[1], fixture.ansi_red)
		testing.expect_value(t, s.colors.foreground, theme.colors[.Foreground].rgb)
		testing.expect_value(t, theme.light, fixture.light)
		testing.expect_value(t, theme, testkit.bundled_theme(fixture.id))
	}
}

@(test)
the_compiled_default_survives_an_empty_themes_folder :: proc(t: ^testing.T) {
	s, d, err := settings.parse("theme.name = tide-dark\n")
	defer settings.destroy(&s)
	defer settings.diagnostics_destroy(&d)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, len(d), 1)
	testing.expect_value(t, len(s.themes), 1)
	testing.expect_value(t, s.themes[0].id, theme_api.DEFAULT_ID)
	testing.expect_value(t, s.active_theme, testkit.bundled_theme(theme_api.DEFAULT_ID))
	testing.expect_value(t, theme_api.default(), testkit.bundled_theme(theme_api.DEFAULT_ID))

	defaults, default_error := settings.defaults()
	defer settings.destroy(&defaults)
	testing.expect_value(t, default_error, nil)
	testing.expect_value(t, defaults.theme.name, theme_api.DEFAULT_ID)
	testing.expect_value(t, defaults.active_theme, theme_api.default())
}

@(test)
custom_theme_inherits_its_base_and_overrides_single_colors :: proc(t: ^testing.T) {
	s, d, err := parse_themes("theme.name = ocean\ntheme.custom.ocean.base = tide-light\n" +
		"theme.custom.ocean.tab_bar = #010203\ntheme.custom.ocean.border = #04050680\n" +
		"theme.custom.ocean.palette.15 = #070809\ntheme.custom.other.cursor = #0a0b0c\n", THEMES)
	defer settings.destroy(&s)
	defer settings.diagnostics_destroy(&d)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, len(d), 0)
	base := testkit.bundled_theme("tide-light")
	testing.expect_value(t, s.active_theme.colors[.Tab_Bar], theme_api.Color{1, 2, 3, 255})
	testing.expect_value(t, s.active_theme.colors[.Border], theme_api.Color{4, 5, 6, 0x80})
	testing.expect_value(t, s.colors.palette[15], settings.Color{7, 8, 9})
	testing.expect_value(t, s.active_theme.colors[.Cursor], base.colors[.Cursor])
	testing.expect_value(t, s.active_theme.colors[.Window], base.colors[.Window])
	testing.expect(t, s.active_theme.light)
	testing.expect(t, settings.theme_custom(&s))
	testing.expect_value(t, settings.theme_base(&s), base)
}

@(test)
custom_themes_stack_on_custom_bases_and_survive_cycles :: proc(t: ^testing.T) {
	s, d, err := parse_themes("theme.name = top\ntheme.custom.top.base = middle\ntheme.custom.top.cursor = #010101\n" +
		"theme.custom.middle.base = ember-light\ntheme.custom.middle.tab_bar = #020202\n" +
		"theme.custom.loop.base = loop\ntheme.custom.loop.accent = #030303\n", THEMES)
	defer settings.destroy(&s)
	defer settings.diagnostics_destroy(&d)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, len(d), 0)
	base := testkit.bundled_theme("ember-light")
	testing.expect_value(t, s.active_theme.colors[.Cursor], theme_api.Color{1, 1, 1, 255})
	testing.expect_value(t, s.active_theme.colors[.Tab_Bar], theme_api.Color{2, 2, 2, 255})
	testing.expect_value(t, s.active_theme.colors[.Window], base.colors[.Window])
	loop := theme_api.resolve(s.themes[:], theme_api.find(s.themes[:], "loop"))
	testing.expect_value(t, loop.colors[.Accent], theme_api.Color{3, 3, 3, 255})
	testing.expect_value(t, loop.colors[.Window], theme_api.default().colors[.Window])
}

@(test)
theme_validation_reports_and_falls_back :: proc(t: ^testing.T) {
	s, d, err := settings.parse(
		"theme.name = unknown\ntheme.mode = auto\npane.gap = 25\npane.corner_radius = -1\n" +
		"pane.focus_border = 9\npane.unfocused_dim = 91\n" +
		"theme.custom.Bad.cursor = #000000\n" +
		"theme.custom.mine.nope = #000000\ntheme.custom.mine.cursor = #00000080\n" +
		"theme.custom.mine.base = Studio\ntheme.custom.mine = #000000\n",
	)
	defer settings.destroy(&s)
	defer settings.diagnostics_destroy(&d)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, len(d), 10)
	testing.expect_value(t, s.theme.name, "unknown")
	testing.expect_value(t, s.active_theme, theme_api.default())
	testing.expect_value(t, s.pane, settings.Pane_Settings{4, 8, false, true, true, true, false, .Header, .Buttons, 8, true, true, 20, 5, 1, 0})
	unknown := false
	for diagnostic in d {
		if diagnostic.key == "theme.name" && strings.contains(diagnostic.message, "unknown theme") {unknown = true}
	}
	testing.expect(t, unknown)
	for fixture in ([?]string{
		"pane.gap = 0\npane.corner_radius = 0\npane.focus_border = 0\npane.unfocused_dim = 0",
		"pane.gap = 24\npane.corner_radius = 16\npane.focus_border = 8\npane.unfocused_dim = 90",
	}) {
		limits, issues, parse_error := settings.parse(fixture)
		defer settings.destroy(&limits)
		defer settings.diagnostics_destroy(&issues)
		testing.expect_value(t, parse_error, nil)
		testing.expect_value(t, len(issues), 0)
	}

	missing, missing_d, missing_error := settings.parse(
		"theme.name = mine\ntheme.custom.mine.base = gone\ntheme.custom.mine.cursor = #010203\n",
	)
	defer settings.destroy(&missing)
	defer settings.diagnostics_destroy(&missing_d)
	testing.expect_value(t, missing_error, nil)
	if testing.expect_value(t, len(missing_d), 1) {
		testing.expect(t, strings.contains(missing_d[0].message, "\"gone\""))
	}
	testing.expect_value(t, missing.active_theme.colors[.Cursor], theme_api.Color{1, 2, 3, 255})
	testing.expect_value(t, missing.active_theme.colors[.Window], theme_api.default().colors[.Window])
}

@(test)
theme_ids_follow_profile_rules :: proc(t: ^testing.T) {
	for id in ([?]string{"ocean", "studio", "studio-2", "tokyonight-day"}) {
		testing.expectf(t, theme_api.id_valid(id), "%q should be valid", id)
	}
	for id in ([?]string{"", "Ocean", "-x", "a b", "a.b"}) {
		testing.expectf(t, !theme_api.id_valid(id), "%q should be invalid", id)
	}
}

@(test)
legacy_theme_name_and_mode_become_one_theme_id :: proc(t: ^testing.T) {
	Case :: struct {source, expected: string}
	cases := [?]Case {
		{"theme.name = \"tide\"\ntheme.mode = light\n", "theme.name = \"tide-light\"\n"},
		{"theme.mode = light\n", "theme.name = \"studio-light\"\n"},
		{"theme.name = tokyonight-storm\ntheme.mode = dark\n", "theme.name = \"tokyonight-storm\"\n"},
		{"theme.name = tokyonight-moon\ntheme.mode = light\n", "theme.name = \"tokyonight-day\"\n"},
		{"theme.name = mine\ntheme.mode = light\n", "theme.name = mine\n"},
		{
			"# Color theme: studio, tide, ember, tokyonight-night, tokyonight-storm, tokyonight-moon, " +
			"or a custom ID.\ntheme.name = \"ember\"\n\n" +
			"# Variant of a built-in theme: dark or light. Custom themes keep their own colors.\n" +
			"theme.mode = dark\n# kept\nfont.size = 13\n",
			"# Color theme ID: a file in the themes folder, such as studio-light, or a custom theme.\n" +
			"theme.name = \"ember-dark\"\n\n# kept\nfont.size = 13\n",
		},
	}
	for c in cases {
		updated, migrated, err := settings.migrate_theme_variant_text(c.source)
		defer delete(updated)
		testing.expect_value(t, err, nil)
		testing.expect(t, migrated)
		testing.expect_value(t, updated, c.expected)
	}
	_, untouched, _ := settings.migrate_theme_variant_text("theme.name = tide\n")
	testing.expect(t, !untouched)

	s, d, err := parse_themes("theme.name = mine\ntheme.custom.mine.base = tokyonight-night-light\n", THEMES)
	defer settings.destroy(&s)
	defer settings.diagnostics_destroy(&d)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, len(d), 0)
	testing.expect_value(t, s.active_theme, testkit.bundled_theme("tokyonight-day"))
}

@(test)
themes_show_free_text_names_while_ids_stay_the_key :: proc(t: ^testing.T) {
	s, d, err := parse_themes("theme.name = mine\ntheme.custom.mine.name = \"Late Night: Ünïcode / <Mine>?\"\n" +
		"theme.custom.mine.base = tide-dark\n", THEMES)
	defer settings.destroy(&s)
	defer settings.diagnostics_destroy(&d)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, len(d), 0)
	testing.expect_value(t, settings.theme_display_name(&s, "mine"), "Late Night: Ünïcode / <Mine>?")
	testing.expect_value(t, settings.theme_display_name(&s, "tokyonight-storm"), "Tokyo Night Storm")
	testing.expect_value(t, settings.theme_display_name(&s, "nothing"), "nothing")

	updated, created, issue, edit_error := edit_color("theme.name = tide-dark\n", "accent", "#010203", THEMES)
	defer delete(updated)
	defer delete(created)
	testing.expect_value(t, edit_error, settings.Theme_Edit_Error.None)
	testing.expect_value(t, issue, "")
	testing.expect(t, strings.contains(updated, "theme.custom.tide-dark-custom.name = \"Tide Dark custom\"\n"))
	named, message, name_error := edit_name(updated, "Mine, with spaces!", THEMES)
	defer delete(named)
	testing.expect_value(t, name_error, settings.Theme_Edit_Error.None)
	testing.expect_value(t, message, "")
	copy, copy_id, copy_error := edit_duplicate(named, THEMES)
	defer delete(copy)
	defer delete(copy_id)
	testing.expect_value(t, copy_error, settings.Theme_Edit_Error.None)
	c, cd, ce := parse_themes(copy, THEMES)
	defer settings.destroy(&c)
	defer settings.diagnostics_destroy(&cd)
	testing.expect_value(t, ce, nil)
	testing.expect_value(t, len(cd), 0)
	testing.expect_value(t, settings.theme_display_name(&c, "tide-dark-custom"), "Mine, with spaces!")
	testing.expect_value(t, settings.theme_display_name(&c, copy_id), "Mine, with spaces! copy")
}

@(test)
theme_name_edits_own_custom_theme_admission_and_line_layout :: proc(t: ^testing.T) {
	source := "# keep\r\ntheme.name = mine\r\ntheme.custom.mine.name = \"Old\"\r\n" +
		"theme.custom.mine.base = tide-dark\r\n"
	updated, issue, error := edit_name(source, "  My theme  ", THEMES)
	defer delete(updated)
	testing.expect_value(t, error, settings.Theme_Edit_Error.None)
	testing.expect_value(t, issue, "")
	testing.expect_value(t, updated, "# keep\r\ntheme.name = mine\r\n" +
		"theme.custom.mine.name = \"My theme\"\r\ntheme.custom.mine.base = tide-dark\r\n")
	refused, problem, invalid := edit_name(source, "one\ntwo", THEMES)
	defer delete(refused)
	testing.expect_value(t, invalid, settings.Theme_Edit_Error.Invalid)
	testing.expect_value(t, problem, "Use a single line without NUL bytes.")
	for file_source in ([?]string{"", "theme.name = tide-dark\n", "theme.name = missing\n"}) {
		unchanged, reason, unavailable := edit_name(file_source, "New name", THEMES)
		defer delete(unchanged)
		testing.expect_value(t, unavailable, settings.Theme_Edit_Error.Unavailable)
		testing.expect_value(t, unchanged, "")
		testing.expect_value(t, reason, "")
	}
}

// WORK-497: the cursor is one colour in every surface, the accent unless a theme sets its own, and the
// text under a block cursor is the text on accent unless it sets its own.
@(test)
the_cursor_follows_the_accent_unless_the_theme_sets_one :: proc(t: ^testing.T) {
	for file in testkit.BUNDLED_THEMES {
		theme, ok := testkit.bundled_theme_file(file)
		if !ok {continue}
		testing.expect_value(t, theme_api.cursor(theme), theme.colors[.Accent].rgb)
		testing.expect_value(t, theme_api.cursor_text(theme), theme.colors[.Accent_Text].rgb)
		terminal := settings.theme_terminal(theme)
		testing.expect_value(t, terminal.cursor, theme.colors[.Accent].rgb)
		testing.expect_value(t, terminal.cursor_text, theme.colors[.Accent_Text].rgb)
	}
	theme := testkit.bundled_theme(theme_api.DEFAULT_ID)
	theme.colors[.Cursor] = {0x12, 0x34, 0x56, 255}
	theme.colors[.Cursor_Text] = {0x65, 0x43, 0x21, 255}
	testing.expect_value(t, theme_api.cursor(theme), settings.Color{0x12, 0x34, 0x56})
	testing.expect_value(t, theme_api.cursor_text(theme), settings.Color{0x65, 0x43, 0x21})
	testing.expect_value(t, settings.theme_terminal(theme).cursor, settings.Color{0x12, 0x34, 0x56})
	// An empty colour is how a theme file says "follow the accent".
	cleared, parsed := theme_api.color_parse(.Cursor, "", .Strict)
	testing.expect(t, parsed)
	testing.expect_value(t, cleared.a, u8(0))
	text := theme_api.color_text(.Cursor, cleared)
	testing.expect_value(t, text, "")
}

@(test)
the_blink_interval_has_a_default_and_a_range :: proc(t: ^testing.T) {
	entry := settings.schema_find("cursor.blink_interval")
	if !testing.expect(t, entry != nil) {return}
	testing.expect_value(t, entry.default_value, "530")
	testing.expect_value(t, entry.valid, settings.Range{200, 2000})
	defaults, err := settings.defaults()
	defer settings.destroy(&defaults)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, defaults.cursor.blink_interval, 530)
	for text in ([?]string{"cursor.blink_interval = 199", "cursor.blink_interval = 2001", "cursor.blink_interval = 5s"}) {
		s, d, parse_error := settings.parse(text)
		defer settings.destroy(&s)
		defer settings.diagnostics_destroy(&d)
		testing.expect_value(t, parse_error, nil)
		testing.expect_value(t, len(d), 1)
		testing.expect_value(t, s.cursor.blink_interval, 530)
	}
	s, d, parse_error := settings.parse("cursor.blink_interval = 250\n")
	defer settings.destroy(&s)
	defer settings.diagnostics_destroy(&d)
	testing.expect_value(t, parse_error, nil)
	testing.expect_value(t, len(d), 0)
	testing.expect_value(t, s.cursor.blink_interval, 250)
}

@(test)
custom_theme_glass_keys_parse_and_inherit_their_base :: proc(t: ^testing.T) {
	base, base_d, base_error := parse_themes("theme.name = studio-glass\n", THEMES)
	defer settings.destroy(&base)
	defer settings.diagnostics_destroy(&base_d)
	testing.expect_value(t, base_error, nil)
	testing.expect_value(t, len(base_d), 0)
	glass := base.active_theme.glass
	testing.expect(t, glass.on)

	inherited, inherited_d, inherited_error := parse_themes(
		"theme.name = mine\ntheme.custom.mine.base = studio-glass\n",
		THEMES,
	)
	defer settings.destroy(&inherited)
	defer settings.diagnostics_destroy(&inherited_d)
	testing.expect_value(t, inherited_error, nil)
	testing.expect_value(t, len(inherited_d), 0)
	testing.expect_value(t, inherited.active_theme.glass, glass)
	layer := theme_api.find(inherited.themes[:], "mine")
	if !testing.expect(t, layer != nil) {return}
	unset: bit_set[theme_api.Glass_Field]
	testing.expect_value(t, layer.glass_set, unset)

	s, d, err := parse_themes("theme.name = mine\n" +
		"theme.custom.mine.base = studio-glass\n" +
		"theme.custom.mine.glass = true\n" +
		"theme.custom.mine.glass_brightness = 70\n" +
		"theme.custom.mine.glass_softness = 25\n" +
		"theme.custom.mine.glass_frost = 90\n", THEMES)
	defer settings.destroy(&s)
	defer settings.diagnostics_destroy(&d)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, len(d), 0)
	layer = theme_api.find(s.themes[:], "mine")
	if !testing.expect(t, layer != nil) {return}
	fields := bit_set[theme_api.Glass_Field]{.On, .Brightness, .Softness, .Frost}
	testing.expect_value(t, layer.glass_set, fields)
	testing.expect(t, layer.glass.on)
	testing.expect_value(t, layer.glass.brightness, 70)
	testing.expect_value(t, layer.glass.softness, 25)
	testing.expect_value(t, layer.glass.frost, 90)
	testing.expect_value(t, s.active_theme.glass,
		theme_api.Glass{on = true, brightness = 70, softness = 25, frost = 90})

	off, off_d, off_error := parse_themes(
		"theme.name = mine\ntheme.custom.mine.base = studio-glass\ntheme.custom.mine.glass = false\n",
		THEMES,
	)
	defer settings.destroy(&off)
	defer settings.diagnostics_destroy(&off_d)
	testing.expect_value(t, off_error, nil)
	testing.expect_value(t, len(off_d), 0)
	testing.expect(t, !off.active_theme.glass.on)
}

@(test)
custom_theme_glass_keys_report_bad_values :: proc(t: ^testing.T) {
	cases := []struct {
		text, key, message: string,
		kind:               settings.Diagnostic_Kind,
	} {
		{
			"theme.custom.mine.glass = yes",
			"theme.custom.mine.glass",
			`invalid boolean "yes", expected true or false`,
			.Invalid_Value,
		},
		{
			"theme.custom.mine.glass = TRUE",
			"theme.custom.mine.glass",
			`invalid boolean "TRUE", expected true or false`,
			.Invalid_Value,
		},
		{
			"theme.custom.mine.glass_brightness = nope",
			"theme.custom.mine.glass_brightness",
			`invalid integer "nope", expected a decimal integer`,
			.Invalid_Value,
		},
		{
			"theme.custom.mine.glass_brightness = 101",
			"theme.custom.mine.glass_brightness",
			"101 is out of range 0..100",
			.Out_Of_Range,
		},
		{
			"theme.custom.mine.glass_brightness = -1",
			"theme.custom.mine.glass_brightness",
			"-1 is out of range 0..100",
			.Out_Of_Range,
		},
		{
			"theme.custom.mine.glass_softness = 101",
			"theme.custom.mine.glass_softness",
			"101 is out of range 0..100",
			.Out_Of_Range,
		},
		{
			"theme.custom.mine.glass_frost = 9",
			"theme.custom.mine.glass_frost",
			"9 is out of range 10..100",
			.Out_Of_Range,
		},
		{
			"theme.custom.mine.glass_frost = 101",
			"theme.custom.mine.glass_frost",
			"101 is out of range 10..100",
			.Out_Of_Range,
		},
	}
	for c in cases {
		text := fmt.tprintf("theme.name = mine\ntheme.custom.mine.base = studio-glass\n%s", c.text)
		s, d, err := parse_themes(text, THEMES)
		testing.expect_value(t, err, nil)
		if testing.expect_value(t, len(d), 1) {
			testing.expect_value(t, d[0].key, c.key)
			testing.expect_value(t, d[0].kind, c.kind)
			testing.expect_value(t, d[0].message, c.message)
		}
		layer := theme_api.find(s.themes[:], "mine")
		if testing.expect(t, layer != nil) {
			unset: bit_set[theme_api.Glass_Field]
			testing.expect_value(t, layer.glass_set, unset)
		}
		testing.expect(t, s.active_theme.glass.on, "a bad value leaves the base's glass")
		settings.destroy(&s)
		settings.diagnostics_destroy(&d)
	}
}

@(test)
theme_glass_edit_saves_a_custom_theme_and_clears_fields :: proc(t: ^testing.T) {
	source := "# keep\r\ntheme.name = tide-dark\r\nfont.size = 14\r\n"
	updated, created, issue, err := edit_glass(source, .On, "true", THEMES)
	defer delete(updated)
	defer delete(created)
	testing.expect_value(t, err, settings.Theme_Edit_Error.None)
	testing.expect_value(t, issue, "")
	testing.expect_value(t, created, "tide-dark-custom")
	testing.expect(t, strings.has_prefix(updated, "# keep\r\n"))
	testing.expect(t, strings.contains(updated, "theme.custom.tide-dark-custom.base = tide-dark\r\n"))
	testing.expect(t, strings.contains(updated, "theme.custom.tide-dark-custom.glass = true\r\n"))
	s, d, parse_error := parse_themes(updated, THEMES)
	defer settings.destroy(&s)
	defer settings.diagnostics_destroy(&d)
	testing.expect_value(t, parse_error, nil)
	testing.expect_value(t, len(d), 0)
	testing.expect_value(t, s.theme.name, "tide-dark-custom")
	testing.expect_value(t, s.font.size, 14)
	testing.expect(t, s.active_theme.glass.on)

	leveled, leveled_created, leveled_issue, leveled_error := edit_glass(updated, .Frost, "90")
	defer delete(leveled)
	defer delete(leveled_created)
	testing.expect_value(t, leveled_error, settings.Theme_Edit_Error.None)
	testing.expect_value(t, leveled_issue, "")
	testing.expect_value(t, leveled_created, "")
	testing.expect(t, strings.contains(leveled, "theme.custom.tide-dark-custom.glass_frost = 90\r\n"))
	l, ld, le := parse_themes(leveled, THEMES)
	defer settings.destroy(&l)
	defer settings.diagnostics_destroy(&ld)
	testing.expect_value(t, le, nil)
	testing.expect_value(t, len(ld), 0)
	testing.expect_value(t, l.active_theme.glass.frost, 90)

	cleared, none, clear_issue, clear_error := edit_glass(leveled, .Frost, "")
	defer delete(cleared)
	defer delete(none)
	testing.expect_value(t, clear_error, settings.Theme_Edit_Error.None)
	testing.expect_value(t, clear_issue, "")
	testing.expect_value(t, none, "")
	testing.expect(t, !strings.contains(cleared, "glass_frost"))
	testing.expect(t, strings.contains(cleared, "theme.custom.tide-dark-custom.base = tide-dark"))
	c, cd, ce := parse_themes(cleared, THEMES)
	defer settings.destroy(&c)
	defer settings.diagnostics_destroy(&cd)
	testing.expect_value(t, ce, nil)
	testing.expect_value(t, len(cd), 0)
	testing.expect_value(t, c.active_theme.glass.frost, theme_api.GLASS_FROST_DEFAULT)

	unchanged, none_created, _, unchanged_error := edit_glass(source, .On, "")
	defer delete(unchanged)
	defer delete(none_created)
	testing.expect_value(t, unchanged_error, settings.Theme_Edit_Error.None)
	testing.expect_value(t, unchanged, source)

	for refusal in ([?]struct {
		field: theme_api.Glass_Field,
		value: string,
	} {
		{.On, "yes"},
		{.Brightness, "101"},
		{.Brightness, "-1"},
		{.Softness, "nope"},
		{.Frost, "9"},
	}) {
		refused, refused_created, refused_issue, refused_error := edit_glass(
			source,
			refusal.field,
			refusal.value,
			THEMES,
		)
		testing.expect_value(t, refused_error, settings.Theme_Edit_Error.Invalid)
		testing.expect(t, refused_issue != "")
		testing.expect_value(t, refused, "")
		testing.expect_value(t, refused_created, "")
		delete(refused)
		delete(refused_created)
	}
}

@(test)
copies_renames_and_deletions_carry_glass_keys :: proc(t: ^testing.T) {
	source := "theme.name = mine\ntheme.custom.mine.base = studio-glass\n" +
		"theme.custom.mine.glass = true\ntheme.custom.mine.glass_brightness = 20\n" +
		"theme.custom.mine.glass_softness = 40\ntheme.custom.mine.glass_frost = 60\n"
	copy, created, copy_error := edit_duplicate(source, THEMES)
	defer delete(copy)
	defer delete(created)
	testing.expect_value(t, copy_error, settings.Theme_Edit_Error.None)
	testing.expect_value(t, created, "mine-copy")
	testing.expect(t, strings.contains(copy, "theme.custom.mine-copy.glass = true\n"))
	testing.expect(t, strings.contains(copy, "theme.custom.mine-copy.glass_brightness = 20\n"))
	testing.expect(t, strings.contains(copy, "theme.custom.mine-copy.glass_softness = 40\n"))
	testing.expect(t, strings.contains(copy, "theme.custom.mine-copy.glass_frost = 60\n"))
	c, cd, ce := parse_themes(copy, THEMES)
	defer settings.destroy(&c)
	defer settings.diagnostics_destroy(&cd)
	testing.expect_value(t, ce, nil)
	testing.expect_value(t, len(cd), 0)
	testing.expect_value(t, c.theme.name, "mine-copy")
	testing.expect_value(t, c.active_theme.glass,
		theme_api.Glass{on = true, brightness = 20, softness = 40, frost = 60})

	renamed, rename_issue, rename_error := edit_rename(source, "night", THEMES)
	defer delete(renamed)
	testing.expect_value(t, rename_error, settings.Theme_Edit_Error.None)
	testing.expect_value(t, rename_issue, "")
	testing.expect(t, strings.contains(renamed, "theme.custom.night.glass = true\n"))
	testing.expect(t, strings.contains(renamed, "theme.custom.night.glass_frost = 60\n"))
	testing.expect(t, !strings.contains(renamed, "theme.custom.mine.glass"))
	r, rd, re := parse_themes(renamed, THEMES)
	defer settings.destroy(&r)
	defer settings.diagnostics_destroy(&rd)
	testing.expect_value(t, re, nil)
	testing.expect_value(t, len(rd), 0)
	testing.expect_value(t, r.active_theme.glass,
		theme_api.Glass{on = true, brightness = 20, softness = 40, frost = 60})

	deleted, selected, delete_error := edit_delete(source, THEMES)
	defer delete(deleted)
	defer delete(selected)
	testing.expect_value(t, delete_error, settings.Theme_Edit_Error.None)
	testing.expect_value(t, selected, "studio-glass")
	testing.expect(t, !strings.contains(deleted, "theme.custom.mine."))
}
