package argv_test

import "aio:argv"
import "core:testing"
import w "core:sys/windows"

@(test)
join_round_trips_through_windows_quoting :: proc(t: ^testing.T) {
	Case :: struct {
		args: []string,
		line: string,
	}
	cases := [?]Case{
		{{"claude"}, "claude"},
		{{"git", "commit", "-m", "two words"}, `git commit -m "two words"`},
		{{""}, `""`},
		{{"tool.exe", `say "hi"`}, `tool.exe "say \"hi\""`},
		{{"tool.exe", `C:\path with space\`}, `tool.exe "C:\path with space\\"`},
		{{"tool.exe", `a\\"b`}, `tool.exe "a\\\\\"b"`},
		{{"tool.exe", `plain\path`}, `tool.exe plain\path`},
		{{"tool.exe", "tab\there"}, "tool.exe \"tab\there\""},
		{{`C:\Program Files\tool.exe`, "-x"}, `"C:\Program Files\tool.exe" -x`},
	}
	for item in cases {
		line, err := argv.join(item.args, context.temp_allocator)
		testing.expect_value(t, err, nil)
		testing.expect_value(t, line, item.line)
	}
}

@(test)
joined_lines_split_back_into_argv :: proc(t: ^testing.T) {
	cases := [?][]string {
		{"nvim", "-S", `C:\state\a.vim`},
		{`C:\Program Files\Tool\tool.exe`, "", "a b", `say "hi"`, `trailing\`, `trailing\\`, `a\\"b`, `\\server\x`},
		{"x", `"`, `\"`, `\`, "tab\there", "new\nline", `a\b c\`, "é ü"},
	}
	for args in cases {
		line, join_error := argv.join(args, context.temp_allocator)
		testing.expect_value(t, join_error, nil)
		count: i32
		split := w.CommandLineToArgvW(w.utf8_to_wstring(line, context.temp_allocator), &count)
		testing.expectf(t, split != nil && int(count) == len(args), "%q split into %d", line, count)
		if split == nil {continue}
		defer w.LocalFree(split)
		for i in 0 ..< min(int(count), len(args)) {
			back, _ := w.wstring_to_utf8(split[i], -1, context.temp_allocator)
			testing.expectf(t, back == args[i], "%q: element %d is %q, not %q", line, i, back, args[i])
		}
	}
}

@(test)
typed_lines_split_on_spaces_and_tabs_with_quotes :: proc(t: ^testing.T) {
	tokens := make([dynamic]string, 0, 8, context.temp_allocator)
	argv.split("one \"two words\"\t\"x y\"z \"\"", &tokens)
	testing.expect_value(t, len(tokens), 4)
	testing.expect_value(t, tokens[0], "one")
	testing.expect_value(t, tokens[1], "two words")
	testing.expect_value(t, tokens[2], "x yz")
	testing.expect_value(t, tokens[3], "")
}
