package settings_test

import "core:testing"
import "aio:settings"

@(test)
shortcut_origins_keep_last_written_source_line :: proc(t: ^testing.T) {
	s, diagnostics, err := settings.parse("# heading\ninput.leader = Ctrl+B\nkeys.tab.new = Ctrl+B\n"+
		"input.leader = Ctrl+T\nkeys.tab.new = Physical+Ctrl+Y\n")
	testing.expect_value(t, err, nil)
	defer settings.destroy(&s)
	defer settings.diagnostics_destroy(&diagnostics)
	testing.expect_value(t, settings.setting_line(&s, "input.leader"), 4)
	testing.expect_value(t, s.input.leader, "Ctrl+T")
	testing.expect_value(t, len(s.keys), 1)
	testing.expect_value(t, s.keys[0].line, 5)
	testing.expect_value(t, s.keys[0].value, "Physical+Ctrl+Y")
	testing.expect_value(t, len(diagnostics), 2)
}

