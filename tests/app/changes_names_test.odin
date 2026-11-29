package app_test

import "core:testing"
import app "../../src"

@(test)
changes_title_clean_leaves_plain_text :: proc(t: ^testing.T) {
	testing.expect_value(t, app.changes_title_clean("**Fix** the `parser`\nand more"), "Fix the parser")
	testing.expect_value(t, app.changes_title_clean("Read [the notes](https://example.com/a) first"), "Read the notes first")
	testing.expect_value(t, app.changes_title_clean("Open file:///C:/Users/me/src/main.odin now"), "Open main.odin now")
	testing.expect_value(t, app.changes_title_clean("See [main](file:///C:/x/main.odin)"), "See main")
	testing.expect_value(t, app.changes_title_clean("(file:///C:/x/y/app.lua)"), "(app.lua)")
	testing.expect_value(t, app.changes_title_clean("  __Bold__   words\there  "), "Bold words here")
	testing.expect_value(t, app.changes_title_clean("\r\nsecond line"), "")
	testing.expect_value(t, app.changes_title_clean("[not a link] [x](y"), "[not a link] [x](y")
}

@(test)
changes_title_error_names_api_errors_and_usage_limits :: proc(t: ^testing.T) {
	limited := `429 {"type":"error","error":{"type":"rate_limit_error","message":"slow down"}}`
	testing.expect_value(t, app.changes_title_error(limited), "Rate limited (429)")
	overloaded := `529 {"type":"error","error":{"type":"overloaded_error"}}`
	testing.expect_value(t, app.changes_title_error(overloaded), "API error 529")
	testing.expect_value(t, app.changes_title_error("Your USAGE LIMIT HAS BEEN REACHED"), "Usage limit reached")
	testing.expect_value(
		t, app.changes_title_error("Claude usage limit has been reached; resets at 5pm"), "Usage limit reached",
	)
	// A status and a brace are not enough: the body must say it is an error.
	testing.expect_value(t, app.changes_title_error(`200 {"type":"message"}`), "")
	testing.expect_value(t, app.changes_title_error("429 is the status for rate_limit_error"), "")
	testing.expect_value(t, app.changes_title_error("Fix the parser"), "")
}

@(test)
changes_worktree_name_drops_the_repository_prefix :: proc(t: ^testing.T) {
	main := "C:/Users/me/Projects/AIODev"
	testing.expect_value(t, app.changes_worktree_name("C:/Users/me/Projects/AIODev-pane-area-tabs", main), "pane-area-tabs")
	testing.expect_value(t, app.changes_worktree_name("C:/Users/me/Projects/aiodev-wt/", main), "wt")
	testing.expect_value(t, app.changes_worktree_name("C:/Users/me/Projects/other-tree", main), "other-tree")
	testing.expect_value(t, app.changes_worktree_name("C:/Users/me/Projects/AIODev-", main), "AIODev-")
	testing.expect_value(t, app.changes_worktree_name("C:/w/feature", ""), "feature")
}

@(test)
changes_agent_names_fall_back_in_order_and_tell_agents_apart :: proc(t: ^testing.T) {
	files := []string{"parser.odin", "lexer.odin", "token.odin"}
	testing.expect_value(t, app.changes_agent_base_name("Fix it", "Pane", "claude", "wt", files), "Fix it")
	testing.expect_value(t, app.changes_agent_base_name("", "Pane title", "claude", "wt", files), "Pane title")
	// A pane titled with only the program's name does not name the agent.
	testing.expect_value(t, app.changes_agent_base_name("", "Claude", "claude", "wt", files), "wt")
	testing.expect_value(t, app.changes_agent_base_name("", "", "omp", "", files), "parser.odin, lexer.odin")
	testing.expect_value(t, app.changes_agent_base_name("", "", "omp", "", files[:1]), "parser.odin")
	testing.expect_value(t, app.changes_agent_base_name("", "", "omp", "", nil), "omp")
	testing.expect_value(t, app.changes_agent_base_name("", "", "", "", nil), "Agent")

	names := []string{"wt", "wt", "solo", "wt"}
	most := [][app.TURN_AGENT_FILES]string {
		{"shared.odin", "a.odin", ""},
		{"shared.odin", "b.odin", ""},
		{"shared.odin", "", ""},
		{"shared.odin", "a.odin", ""},
	}
	app.changes_agent_names_settle(names, most)
	// The second has a file the others lack; the first and the last share theirs, so they keep the name.
	testing.expect_value(t, names[0], "wt")
	testing.expect_value(t, names[1], "wt \u00b7 b.odin")
	testing.expect_value(t, names[2], "solo")
	testing.expect_value(t, names[3], "wt")
	pair := []string{"wt", "wt"}
	split := [][app.TURN_AGENT_FILES]string{{"shared.odin", "a.odin", ""}, {"shared.odin", "b.odin", ""}}
	app.changes_agent_names_settle(pair, split)
	testing.expect_value(t, pair[0], "wt \u00b7 a.odin")
	testing.expect_value(t, pair[1], "wt \u00b7 b.odin")
}

// Sunday 2026-11-29 00:30 at UTC−5, and times before it in that zone.
@(private = "file")
NOW :: i64(1795930200000)
@(private = "file")
EST :: i64(-5 * 3600)

@(test)
changes_ago_and_groups_follow_local_days :: proc(t: ^testing.T) {
	buf: [16]u8
	Case :: struct {
		at:      i64,
		ago:     string,
		rank:    int,
		caption: string,
	}
	cases := []Case {
		{NOW - 20_000, "now", 2, "Today"},
		{1795929000000, "20m", 2, "Today"},
		// 40 minutes ago, but before local midnight.
		{1795927800000, "40m", 3, "Yesterday"},
		{1795845600000, "23h", 3, "Yesterday"},
		{1795838400000, "Fri", 4, "Friday"},
		{1795453200000, "Mon", 8, "Monday"},
		// Seven local days back is older, and dated.
		{1795409940000, "Nov 22", 9, "Last week and older"},
	}
	for c in cases {
		testing.expect_value(t, app.changes_ago(c.at, NOW, EST, buf[:]), c.ago)
		rank, caption := app.changes_agent_group(false, false, c.at, NOW, EST)
		testing.expect_value(t, rank, c.rank)
		testing.expect_value(t, caption, c.caption)
	}
	// In UTC the same instant 40 minutes ago is still today.
	rank, caption := app.changes_agent_group(false, false, 1795927800000, NOW, 0)
	testing.expect_value(t, rank, 2)
	testing.expect_value(t, caption, "Today")
	// Working comes first, then open panes, whenever they last worked.
	rank, caption = app.changes_agent_group(true, true, 1795409940000, NOW, EST)
	testing.expect_value(t, rank, 0)
	testing.expect_value(t, caption, "Working")
	rank, caption = app.changes_agent_group(false, true, 1795409940000, NOW, EST)
	testing.expect_value(t, rank, 1)
	testing.expect_value(t, caption, "Open panes")
	// A time a little ahead of the clock is now.
	testing.expect_value(t, app.changes_ago(NOW + 5_000, NOW, EST, buf[:]), "now")
}
