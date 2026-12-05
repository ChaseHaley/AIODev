package term_test

import "core:fmt"
import "core:strings"
import "core:testing"
import "aio:ghostty"
import "aio:localpath"
import "aio:term"

Link_Source :: struct {
	terminal: ghostty.Terminal,
	columns:  int,
	rows:     int,
}

link_source :: proc(
	t: ^testing.T,
	text: string,
	columns, rows: int,
) -> (
	Link_Source,
	bool,
) {
	source := Link_Source{columns = columns, rows = rows}
	if !testing.expect_value(
		t,
		ghostty.terminal_new(nil, &source.terminal, u16(columns), u16(rows)),
		ghostty.Result.Success,
	) {
		return {}, false
	}
	ghostty.terminal_vt_write(source.terminal, raw_data(text), uint(len(text)))
	return source, true
}

link_source_destroy :: proc(source: ^Link_Source) {
	ghostty.terminal_free(source.terminal)
	source^ = {}
}

link_map :: proc(t: ^testing.T, source: Link_Source) -> (term.Link_Map, bool) {
	m: term.Link_Map
	if !testing.expect(t, term.link_map_create(&m)) {
		return {}, false
	}
	if !testing.expect(
		t,
		term.link_map_scan_terminal(&m, source.terminal, source.columns, source.rows),
	) {
		term.link_map_destroy(&m)
		return {}, false
	}
	return m, true
}

@(test)
osc8_links_are_read_and_scheme_filtered :: proc(t: ^testing.T) {
	source, ok := link_source(
		t,
		"\x1b]8;;https://example.com/a\x1b\\LINK\x1b]8;;\x1b\\" +
		"\x1b[2;1H\x1b]8;;file://remote/C:/Windows\x1b\\BAD\x1b]8;;\x1b\\" +
		"\x1b[3;1H\x1b]8;;http://second.example\x1b\\OK\x1b]8;;\x1b\\",
		24,
		3,
	)
	if !ok {return}
	defer link_source_destroy(&source)
	m, scanned := link_map(t, source)
	if !scanned {return}
	defer term.link_map_destroy(&m)
	range, uri, found := term.link_at(&m, 0, 0)
	testing.expect(t, found)
	testing.expect_value(t, uri, "https://example.com/a")
	testing.expect_value(t, range, term.Link_Range{0, 0, 0, 3})
	_, _, beyond := term.link_at(&m, 4, 0)
	testing.expect(t, !beyond)
	_, _, refused := term.link_at(&m, 0, 1)
	testing.expect(t, !refused, "a file: OSC 8 target must stay inert")
	_, http_uri, http_found := term.link_at(&m, 0, 2)
	testing.expect(t, http_found)
	testing.expect_value(t, http_uri, "http://second.example")
	testing.expect_value(t, term.link_span_count(&m), 2)
}

@(test)
osc8_takes_precedence_over_detected_urls :: proc(t: ^testing.T) {
	source, ok := link_source(
		t,
		"\x1b]8;;https://osc.example\x1b\\https://plain.example\x1b]8;;\x1b\\",
		40,
		2,
	)
	if !ok {return}
	defer link_source_destroy(&source)
	m, scanned := link_map(t, source)
	if !scanned {return}
	defer term.link_map_destroy(&m)
	_, uri, found := term.link_at(&m, 0, 0)
	testing.expect(t, found)
	testing.expect_value(t, uri, "https://osc.example")
	testing.expect_value(t, term.link_span_count(&m), 1)

	blocked, blocked_ok := link_source(
		t,
		"\x1b]8;;file://remote/C:/x\x1b\\https://\x1b]8;;\x1b\\plain.example",
		40,
		2,
	)
	if !blocked_ok {return}
	defer link_source_destroy(&blocked)
	blocked_map, blocked_scanned := link_map(t, blocked)
	if !blocked_scanned {return}
	defer term.link_map_destroy(&blocked_map)
	testing.expect_value(t, term.link_span_count(&blocked_map), 0)
}

@(test)
plain_urls_join_soft_wraps_and_trim_prose :: proc(t: ^testing.T) {
	source, ok := link_source(t, "see https://example.com/abcd, done", 24, 3)
	if !ok {return}
	defer link_source_destroy(&source)
	m, scanned := link_map(t, source)
	if !scanned {return}
	defer term.link_map_destroy(&m)
	range, uri, found := term.link_at(&m, 4, 0)
	testing.expect(t, found)
	testing.expect_value(t, uri, "https://example.com/abcd")
	testing.expect_value(t, range, term.Link_Range{0, 1, 4, 3})
	_, tail_uri, tail_found := term.link_at(&m, 0, 1)
	testing.expect(t, tail_found)
	testing.expect_value(t, tail_uri, "https://example.com/abcd")
	_, _, punctuation := term.link_at(&m, 5, 1)
	testing.expect(t, !punctuation)
}

@(test)
wide_characters_stay_whole_inside_a_target :: proc(t: ^testing.T) {
	source, ok := link_source(t, "C:\\日本語\\資料.txt", 40, 2)
	if !ok {return}
	defer link_source_destroy(&source)
	m, scanned := link_map(t, source)
	if !scanned {return}
	defer term.link_map_destroy(&m)
	range, uri, found := term.link_at(&m, 5, 0)
	testing.expect(t, found)
	testing.expect_value(t, uri, "C:\\日本語\\資料.txt")
	testing.expect_value(t, range, term.Link_Range{0, 0, 0, 17})
}

@(test)
a_path_a_program_broke_at_the_edge_stays_one_target :: proc(t: ^testing.T) {
	source, ok := link_source(t, "see C:\\Users\\chale\\AppD\r\n  ata\\Local\\a.txt: done", 24, 3)
	if !ok {return}
	defer link_source_destroy(&source)
	m, scanned := link_map(t, source)
	if !scanned {return}
	defer term.link_map_destroy(&m)
	target, found := term.link_detected_at(&m, 10, 0)
	testing.expect(t, found)
	testing.expect_value(t, target.range, term.Link_Range{0, 1, 4, 16})
	testing.expect_value(t, target.uri, "C:\\Users\\chale\\AppData\\Local\\a.txt")
	_, tail_found := term.link_detected_at(&m, 5, 1)
	testing.expect(t, tail_found)
	_, _, after := term.link_at(&m, 19, 1)
	testing.expect(t, !after, "the sentence after the path is not part of it")
}

@(test)
a_word_too_long_for_a_row_joins_without_a_space :: proc(t: ^testing.T) {
	head := strings.repeat("d", 22)
	defer delete(head)
	tail := strings.repeat("e", 18)
	defer delete(tail)
	text := fmt.tprintf("C:\\%s\r\n  %s\\a.txt ok", head, tail)
	source, ok := link_source(t, text, 25, 3)
	if !ok {return}
	defer link_source_destroy(&source)
	m, scanned := link_map(t, source)
	if !scanned {return}
	defer term.link_map_destroy(&m)
	_, uri, found := term.link_at(&m, 5, 1)
	testing.expect(t, found)
	testing.expect_value(t, uri, fmt.tprintf("C:\\%s%s\\a.txt", head, tail))
}

@(test)
a_url_a_program_broke_at_the_edge_stays_one_target :: proc(t: ^testing.T) {
	source, ok := link_source(t, "see https://example.com/abc\r\n/def and more", 27, 3)
	if !ok {return}
	defer link_source_destroy(&source)
	m, scanned := link_map(t, source)
	if !scanned {return}
	defer term.link_map_destroy(&m)
	_, uri, found := term.link_at(&m, 0, 1)
	testing.expect(t, found)
	testing.expect_value(t, uri, "https://example.com/abc/def")
}

@(test)
a_url_ending_at_the_edge_does_not_swallow_the_next_line :: proc(t: ^testing.T) {
	source, ok := link_source(t, "see https://example.com/abc\r\nfor details", 27, 3)
	if !ok {return}
	defer link_source_destroy(&source)
	m, scanned := link_map(t, source)
	if !scanned {return}
	defer term.link_map_destroy(&m)
	_, uri, found := term.link_at(&m, 10, 0)
	testing.expect(t, found)
	testing.expect_value(t, uri, "https://example.com/abc")
	_, _, next := term.link_at(&m, 0, 1)
	testing.expect(t, !next)
}

@(test)
a_short_next_line_stays_separate :: proc(t: ^testing.T) {
	source, ok := link_source(t, "C:\\a\\b.txt\r\nC:\\c\\d.txt", 60, 3)
	if !ok {return}
	defer link_source_destroy(&source)
	m, scanned := link_map(t, source)
	if !scanned {return}
	defer term.link_map_destroy(&m)
	_, first, found := term.link_at(&m, 0, 0)
	testing.expect(t, found)
	testing.expect_value(t, first, "C:\\a\\b.txt")
	_, second, second_found := term.link_at(&m, 0, 1)
	testing.expect(t, second_found)
	testing.expect_value(t, second, "C:\\c\\d.txt")
}

@(test)
a_spaced_path_a_program_wrapped_between_words_stays_one_target :: proc(t: ^testing.T) {
	source, ok := link_source(t, "see C:\\Program Files\\Some App\r\n  notes folder\\read me.txt ok", 34, 3)
	if !ok {return}
	defer link_source_destroy(&source)
	m, scanned := link_map(t, source)
	if !scanned {return}
	defer term.link_map_destroy(&m)
	range, uri, found := term.link_at(&m, 10, 0)
	testing.expect(t, found)
	testing.expect_value(t, uri, "C:\\Program Files\\Some App notes folder\\read me.txt")
	testing.expect_value(t, range, term.Link_Range{0, 1, 4, 25})
}

@(test)
a_selection_with_spaces_is_a_target_where_it_is_drawn :: proc(t: ^testing.T) {
	source, ok := link_source(t, "open C:\\My Files\\report for review", 50, 3)
	if !ok {return}
	defer link_source_destroy(&source)
	testing.expect(t, term.link_test_select(source.terminal, 5, 0, 22, 0))
	m, scanned := link_map(t, source)
	if !scanned {return}
	defer term.link_map_destroy(&m)
	range, uri, found := term.link_at(&m, 20, 0)
	testing.expect(t, found)
	testing.expect_value(t, uri, "C:\\My Files\\report")
	testing.expect_value(t, range, term.Link_Range{0, 0, 5, 22})
	_, _, beyond := term.link_at(&m, 30, 0)
	testing.expect(t, !beyond)
}

@(test)
a_selection_across_a_hard_break_joins_its_rows :: proc(t: ^testing.T) {
	source, ok := link_source(t, "C:\\My Files\\re\r\n  port.pdf", 50, 3)
	if !ok {return}
	defer link_source_destroy(&source)
	testing.expect(t, term.link_test_select(source.terminal, 0, 0, 9, 1))
	m, scanned := link_map(t, source)
	if !scanned {return}
	defer term.link_map_destroy(&m)
	target, found := term.link_selection_at(&m, 3, 0)
	testing.expect(t, found)
	testing.expect_value(t, target.line, "C:\\My Files\\re\nport.pdf")
	testing.expect_value(t, target.range, term.Link_Range{0, 1, 0, 9})
}

@(test)
a_tall_selection_is_not_read_as_a_target :: proc(t: ^testing.T) {
	source, ok := link_source(t, "C:\\a.txt\r\n\r\n\r\n\r\n\r\n\r\n\r\n\r\n\r\nb", 50, 12)
	if !ok {return}
	defer link_source_destroy(&source)
	testing.expect(t, term.link_test_select(source.terminal, 0, 0, 0, 9))
	m, scanned := link_map(t, source)
	if !scanned {return}
	defer term.link_map_destroy(&m)
	_, found := term.link_selection_at(&m, 0, 1)
	testing.expect(t, !found)
}

@(test)
a_selection_of_prose_stays_ordinary_text :: proc(t: ^testing.T) {
	source, ok := link_source(t, "nothing to open here", 50, 3)
	if !ok {return}
	defer link_source_destroy(&source)
	testing.expect(t, term.link_test_select(source.terminal, 0, 0, 19, 0))
	m, scanned := link_map(t, source)
	if !scanned {return}
	defer term.link_map_destroy(&m)
	_, _, found := term.link_at(&m, 5, 0)
	testing.expect(t, !found)
}

@(test)
hard_line_break_ends_a_target :: proc(t: ^testing.T) {
	source, ok := link_source(t, "https://example.com/very\r\nlong", 40, 2)
	if !ok {return}
	defer link_source_destroy(&source)
	m, scanned := link_map(t, source)
	if !scanned {return}
	defer term.link_map_destroy(&m)
	_, uri, found := term.link_at(&m, 0, 0)
	testing.expect(t, found)
	testing.expect_value(t, uri, "https://example.com/very")
	_, _, continuation := term.link_at(&m, 0, 1)
	testing.expect(t, !continuation, "a hard break splits one URL into two texts")
}

@(test)
osc8_link_wraps_as_one_range :: proc(t: ^testing.T) {
	text :=
		"\x1b]8;;https://example.com/wrap\x1b\\" +
		"xxxxxxxxxxxxxxxxxxxx" +
		"\x1b]8;;\x1b\\"
	source, ok := link_source(t, text, 12, 3)
	if !ok {return}
	defer link_source_destroy(&source)
	m, scanned := link_map(t, source)
	if !scanned {return}
	defer term.link_map_destroy(&m)
	range, uri, found := term.link_at(&m, 0, 0)
	testing.expect(t, found)
	testing.expect_value(t, uri, "https://example.com/wrap")
	testing.expect_value(t, range, term.Link_Range{0, 1, 0, 7})
	_, tail_uri, tail_found := term.link_at(&m, 7, 1)
	testing.expect(t, tail_found)
	testing.expect_value(t, tail_uri, "https://example.com/wrap")
	testing.expect_value(t, term.link_span_count(&m), 1)
}

@(test)
osc8_link_across_a_hard_break_keeps_both_segments :: proc(t: ^testing.T) {
	text :=
		"\x1b]8;;https://example.com/two\x1b\\" +
		"AAAA\r\nBBBB" +
		"\x1b]8;;\x1b\\"
	source, ok := link_source(t, text, 20, 3)
	if !ok {return}
	defer link_source_destroy(&source)
	m, scanned := link_map(t, source)
	if !scanned {return}
	defer term.link_map_destroy(&m)
	range, uri, found := term.link_at(&m, 0, 0)
	testing.expect(t, found)
	testing.expect_value(t, uri, "https://example.com/two")
	testing.expect_value(t, range, term.Link_Range{0, 0, 0, 3})
	_, tail_uri, tail_found := term.link_at(&m, 0, 1)
	testing.expect(t, tail_found)
	testing.expect_value(t, tail_uri, "https://example.com/two")
	testing.expect_value(t, term.link_span_count(&m), 2)
}

@(test)
a_url_starting_above_the_viewport_is_clickable_where_drawn :: proc(t: ^testing.T) {
	text := "https://example.com/" + "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
	source, ok := link_source(t, text, 20, 3)
	if !ok {return}
	defer link_source_destroy(&source)
	m, scanned := link_map(t, source)
	if !scanned {return}
	defer term.link_map_destroy(&m)
	_, uri, found := term.link_at(&m, 0, 0)
	testing.expect(t, found, "the visible tail of a URL above the viewport is still a target")
	testing.expect_value(t, uri, text)
}

@(test)
a_url_running_below_the_viewport_keeps_its_full_target :: proc(t: ^testing.T) {
	text := strings.builder_make()
	defer strings.builder_destroy(&text)
	for line in 0 ..< 8 {
		fmt.sbprintf(&text, "line%d\r\n", line)
	}
	fmt.sbprint(&text, "https://example.com/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
	fmt.sbprint(&text, "\r\ntail")
	source, ok := link_source(t, strings.to_string(text), 20, 3)
	if !ok {return}
	defer link_source_destroy(&source)
	up := ghostty.Terminal_Scroll_Viewport{tag = .Delta, value = {delta = -3}}
	testing.expect_value(t, ghostty.terminal_scroll_viewport(source.terminal, up), ghostty.Result.Success)
	m, scanned := link_map(t, source)
	if !scanned {return}
	defer term.link_map_destroy(&m)
	_, uri, found := term.link_at(&m, 0, 2)
	testing.expect(t, found, "the visible start of a URL continuing below is a target")
	testing.expect_value(t, uri, "https://example.com/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
}

@(test)
an_overlong_line_does_not_hide_other_links :: proc(t: ^testing.T) {
	text := strings.builder_make()
	defer strings.builder_destroy(&text)
	chunk := strings.repeat("a", 1000)
	defer delete(chunk)
	for _ in 0 ..< 70 {
		strings.write_string(&text, chunk)
	}
	strings.write_string(&text, "\r\nhttps://example.com/ok")
	source, ok := link_source(t, strings.to_string(text), 200, 4)
	if !ok {return}
	defer link_source_destroy(&source)
	m, scanned := link_map(t, source)
	if !scanned {return}
	defer term.link_map_destroy(&m)
	_, uri, found := term.link_at(&m, 0, 3)
	testing.expect(t, found, "a separate line stays a target beside an overlong one")
	testing.expect_value(t, uri, "https://example.com/ok")
}

@(test)
hover_hit_testing_follows_scrollback :: proc(t: ^testing.T) {
	text := strings.builder_make()
	defer strings.builder_destroy(&text)
	for line in 0 ..< 12 {
		if line == 8 {
			fmt.sbprintf(&text, "https://example.com/tail")
		} else {
			fmt.sbprintf(&text, "line%d", line)
		}
		if line != 11 {
			fmt.sbprint(&text, "\r\n")
		}
	}
	source, ok := link_source(t, strings.to_string(text), 40, 6)
	if !ok {return}
	defer link_source_destroy(&source)
	up := ghostty.Terminal_Scroll_Viewport{tag = .Delta, value = {delta = -3}}
	testing.expect_value(t, ghostty.terminal_scroll_viewport(source.terminal, up), ghostty.Result.Success)
	m, scanned := link_map(t, source)
	if !scanned {return}
	defer term.link_map_destroy(&m)
	_, uri, found := term.link_at(&m, 0, 5)
	testing.expect(t, found, "the URL row moved to viewport row 5 after scrolling")
	testing.expect_value(t, uri, "https://example.com/tail")
	_, _, other := term.link_at(&m, 0, 4)
	testing.expect(t, !other)
}

@(test)
reported_local_cwd_enables_relative_file_links :: proc(t: ^testing.T) {
	hosts := localpath.local_hosts()
	testing.expect(t, len(hosts) > 0, "this machine reports its own name")
	machine := len(hosts) > 0 ? fmt.tprintf("file://%s/C:/repo", hosts[0]) : "file://localhost/C:/repo"
	for cwd in ([?]string{"file://localhost/C:/repo", "file://remote/C:/repo", "C:\\repo", "", machine}) {
		text := fmt.tprintf("\x1b]7;%s\x07src/main.odin:12:4", cwd)
		source, ok := link_source(t, text, 50, 2)
		if !ok {continue}
		defer link_source_destroy(&source)
		m, scanned := link_map(t, source)
		if !scanned {continue}
		defer term.link_map_destroy(&m)
		_, uri, found := term.link_at(&m, 1, 0)
		testing.expect_value(t, found, cwd != "file://remote/C:/repo" && cwd != "")
		if found {testing.expect_value(t, uri, "src/main.odin:12:4")}
	}
}

@(test)
conemu_cwd_report_enables_relative_file_links :: proc(t: ^testing.T) {
	source, ok := link_source(t, "\x1b]9;9;C:\\repo\x07src/main.odin", 50, 2)
	if !ok {return}
	defer link_source_destroy(&source)
	m, scanned := link_map(t, source)
	if !scanned {return}
	defer term.link_map_destroy(&m)
	_, uri, found := term.link_at(&m, 1, 0)
	testing.expect(t, found)
	testing.expect_value(t, uri, "src/main.odin")
}

