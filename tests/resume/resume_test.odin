package resume_test

import "aio:resume"
import "core:crypto/sha2"
import "core:encoding/base64"
import "core:strings"
import w "core:sys/windows"
import "core:testing"

// The spec's examples use this token and this clock.
TOKEN :: "dummy-token-replace-me"
NOW :: 1795543200

// `pairs` with the mac the spec defines for TOKEN appended, in temporary memory.
signed :: proc(pairs: string) -> string {
	ctx: sha2.Context_256
	sha2.init_256(&ctx)
	sha2.update(&ctx, transmute([]u8)pairs)
	sha2.update(&ctx, transmute([]u8)string(":" + TOKEN))
	digest: [sha2.DIGEST_SIZE_256]u8
	sha2.final(&ctx, digest[:])
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, pairs)
	strings.write_string(&b, ":mac=")
	hex := "0123456789abcdef"
	for d in digest {
		strings.write_byte(&b, hex[d >> 4])
		strings.write_byte(&b, hex[d & 15])
	}
	return strings.to_string(b)
}

// `prefix` followed by the standard base64 of `text`, in temporary memory.
encoded :: proc(prefix, text: string) -> string {
	return strings.concatenate(
		{prefix, base64.encode(transmute([]u8)text, allocator = context.temp_allocator)},
		context.temp_allocator,
	)
}

// Checks the mac with TOKEN, then parses at NOW.
verified_parse :: proc(t: ^testing.T, body: string) -> (resume.Report, resume.Outcome) {
	testing.expectf(t, resume.mac_valid(transmute([]u8)body, transmute([]u8)string(TOKEN)), "%q should verify", body)
	return resume.report_parse(body, NOW)
}

@(test)
spec_valid_reports_verify_and_parse :: proc(t: ^testing.T) {
	Example :: struct {
		body: string,
		argv: []string,
		cwd:  string,
	}
	examples := [?]Example {
		{
			"pid=74877:time=1795543200:argv=bnZpbQ==,LVM=,L2hvbWUvdXNlci8ubG9jYWwvc3RhdGUvbnZpbS9zZXNzaW9ucy84ZjJjMWQudmlt" +
			":mac=9dbb99bfb856749a87563839d7ce9062818d78cf25909db93f309e0cd3b1909b",
			{"nvim", "-S", "/home/user/.local/state/nvim/sessions/8f2c1d.vim"},
			"",
		},
		{
			"pid=74877:time=1795543200:argv=bGF6eWdpdA==:cwd=L2hvbWUvdXNlci9zcmMvcHJvamVjdA==" +
			":mac=35cb909805c380336efd3689a125acc774a9dec8422a1d21492ebec06ca758e1",
			{"lazygit"},
			"/home/user/src/project",
		},
		{
			"pid=90412:time=1795543200:argv=cmVzdW1lLXdyYXA=,c3No,ZGV2Ym94" +
			":mac=e76149d0ba54a83570ffab0583867dacdfa23928ba9d18604f0badea88b62b65",
			{"resume-wrap", "ssh", "devbox"},
			"",
		},
	}
	for example in examples {
		testing.expect(t, resume.mac_valid(transmute([]u8)example.body, transmute([]u8)string(TOKEN)))
		report, outcome := resume.report_parse(example.body, NOW)
		defer resume.command_destroy(&report.command)
		// The spec's working directory is a POSIX path, which AIODev refuses as not drive-absolute.
		if example.cwd != "" {
			testing.expect_value(t, outcome, resume.Outcome.Rejected)
			testing.expect_value(t, report.pid, 74877)
			continue
		}
		testing.expect_value(t, outcome, resume.Outcome.Accepted)
		testing.expect(t, !report.clear)
		testing.expect_value(t, report.time, NOW)
		testing.expect_value(t, len(report.command.argv), len(example.argv))
		for argument, i in example.argv {
			if i < len(report.command.argv) {testing.expect_value(t, report.command.argv[i], argument)}
		}
		testing.expect_value(t, report.command.cwd, "")
	}
	// The lazygit report with its working directory as a Windows path parses to the same command.
	windows := signed(
		encoded("pid=74877:time=1795543200:argv=bGF6eWdpdA==:cwd=", `C:\Users\user\src\project`),
	)
	report, outcome := verified_parse(t, windows)
	defer resume.command_destroy(&report.command)
	testing.expect_value(t, outcome, resume.Outcome.Accepted)
	testing.expect_value(t, report.pid, 74877)
	testing.expect_value(t, len(report.command.argv), 1)
	testing.expect_value(t, report.command.argv[0], "lazygit")
	testing.expect_value(t, report.command.cwd, `C:\Users\user\src\project`)
	clear := "pid=74877:time=1795543200:clear=1:mac=c30603369f98fef581a4098be889175b0c74f0641e49f8b25f4326cb38f97c93"
	cleared, clear_outcome := verified_parse(t, clear)
	testing.expect_value(t, clear_outcome, resume.Outcome.Accepted)
	testing.expect(t, cleared.clear && cleared.pid == 74877 && cleared.command.argv == nil)
}

@(test)
spec_invalid_reports_are_ignored_or_rejected :: proc(t: ^testing.T) {
	token := transmute([]u8)string(TOKEN)
	nvim := "pid=74877:time=1795543200:argv=bnZpbQ=="
	mac := signed(nvim)[len(nvim) + 1:]
	zeros := strings.repeat("0", 64, context.temp_allocator)
	// Ignored before parsing: the mac does not match, is missing, or is not the last key.
	unsigned := [?]string {
		strings.concatenate({nvim, ":mac=", zeros}, context.temp_allocator),
		nvim,
		strings.concatenate({mac, ":", nvim}, context.temp_allocator),
	}
	for body in unsigned {
		testing.expectf(t, !resume.mac_valid(transmute([]u8)body, token), "%q should not verify", body)
	}
	for pairs in ([?]string{"pid=74877:time=1000000000:argv=bnZpbQ==", "pid=74877:argv=bnZpbQ=="}) {
		_, outcome := verified_parse(t, signed(pairs))
		testing.expectf(t, outcome == .Ignored, "%q: %v", pairs, outcome)
	}
	rejected := [?]string {
		// The first element decodes to ./run.sh, a relative path.
		"pid=74877:time=1795543200:argv=Li9ydW4uc2g=",
		"pid=74877:time=1795543200:argv=bnZpbQ==:clear=1",
		// The cwd decodes to project, a relative path.
		"pid=74877:time=1795543200:argv=bnZpbQ==:cwd=cHJvamVjdA==",
		"pid=74877:time=1795543200:argv=bnZpbQ==:need=later",
	}
	for pairs in rejected {
		report, outcome := verified_parse(t, signed(pairs))
		testing.expectf(t, outcome == .Rejected, "%q: %v", pairs, outcome)
		testing.expect_value(t, report.pid, 74877)
		testing.expect_value(t, report.time, NOW)
	}
}

@(test)
time_is_checked_against_the_window :: proc(t: ^testing.T) {
	for pairs in ([?]string{"pid=1:time=1795543261:argv=bnZpbQ==", "pid=1:time=1795543139:argv=bnZpbQ==", "pid=1:time=99999999999999999999:argv=bnZpbQ==", "pid=1:time=0:argv=bnZpbQ==", "pid=1:time=:argv=bnZpbQ=="}) {
		_, outcome := verified_parse(t, signed(pairs))
		testing.expectf(t, outcome == .Ignored, "%q: %v", pairs, outcome)
	}
	// A time out of the window is ignored even in a body that would be rejected.
	_, broken := verified_parse(t, signed("pid=1:time=1795543261:argv=bnZpbQ==:argv=bnZpbQ=="))
	testing.expect_value(t, broken, resume.Outcome.Ignored)
	_, question := resume.report_parse("?", NOW)
	testing.expect_value(t, question, resume.Outcome.Ignored)
	for pairs in ([?]string{"pid=1:time=1795543260:argv=bnZpbQ==", "pid=1:time=1795543140:argv=bnZpbQ=="}) {
		report, outcome := verified_parse(t, signed(pairs))
		testing.expectf(t, outcome == .Accepted, "%q: %v", pairs, outcome)
		resume.command_destroy(&report.command)
	}
}

@(test)
reports_are_parsed_strictly :: proc(t: ^testing.T) {
	head := "pid=74877:time=1795543200"
	rejected := [?]string {
		// A repeated key, a malformed pair, a value outside the key's set and a mac before the last.
		"argv=bnZpbQ==:argv=bnZpbQ==",
		strings.concatenate({encoded("argv=bnZpbQ==:cwd=", `C:\a`), encoded(":cwd=", `C:\b`)}, context.temp_allocator),
		"argv=bnZpbQ==:",
		"argv=bnZpbQ==:Key=1",
		"argv=bnZpbQ==:=1",
		"argv=bnZp*bQ==",
		"argv=bnZpbQ==:mac=0000000000000000000000000000000000000000000000000000000000000000",
		// Padding that is present must be correct, and base64 must decode.
		"argv=bnZpbQ=",
		"argv=bnZpbQ===",
		"argv=bnZ=pbQ==",
		"argv=bnZpb",
		"argv=bnZp-Q",
		// argv= with no value, an empty first element, too many elements, and clear other than 1.
		"argv=",
		",bnZpbQ==",
		"clear=0",
		"",
		// A control character, invalid UTF-8 and a C1 control in an element.
		encoded("argv=bnZpbQ==,", "a\nb"),
		encoded("argv=bnZpbQ==,", "a\x7fb"),
		encoded("argv=bnZpbQ==,", "a\u0085b"),
		"argv=bnZpbQ==,/w==",
		// argv[0] that is UNC, a device path, relative, drive-relative or an option.
		encoded("argv=", `\\server\share\x.exe`),
		encoded("argv=", `//server/share/x.exe`),
		encoded("argv=", `\\?\C:\x.exe`),
		encoded("argv=", `\\.\C:\x.exe`),
		encoded("argv=", `bin\nvim`),
		encoded("argv=", `C:nvim`),
		encoded("argv=", `\nvim`),
		encoded("argv=", `-nvim`),
		encoded("argv=", `..`),
		encoded("argv=", `nv"im`),
		// A cwd that is UNC, empty or relative.
		encoded("argv=bnZpbQ==:cwd=", `\\server\share`),
		"argv=bnZpbQ==:cwd=",
		encoded("argv=bnZpbQ==:cwd=", `C:`),
		// need naming an unknown key or nothing.
		"argv=bnZpbQ==:need=argv,later",
		"argv=bnZpbQ==:need=argv,",
		"argv=bnZpbQ==:need=",
	}
	for tail in rejected {
		pairs := tail == "" ? head : strings.concatenate({head, ":", tail}, context.temp_allocator)
		report, outcome := verified_parse(t, signed(pairs))
		testing.expectf(t, outcome == .Rejected, "%q: %v", pairs, outcome)
		testing.expectf(t, report.pid == 74877, "%q: pid %d", pairs, report.pid)
	}
	many := strings.repeat(",bnZpbQ==", resume.ARGV_LIMIT, context.temp_allocator)
	_, too_many := verified_parse(t, signed(strings.concatenate({head, ":argv=bnZpbQ==", many}, context.temp_allocator)))
	testing.expect_value(t, too_many, resume.Outcome.Rejected)
	full, limit := verified_parse(t, signed(strings.concatenate({head, ":argv=bnZpbQ==", many[len(",bnZpbQ=="):]}, context.temp_allocator)))
	testing.expect_value(t, limit, resume.Outcome.Accepted)
	testing.expect_value(t, len(full.command.argv), resume.ARGV_LIMIT)
	resume.command_destroy(&full.command)
	// A pid too large for a Windows process id, or not a pid, leaves no owner.
	for pid in ([?]string{"pid=4294967296", "pid=0", "pid=07", "pid=x", "pid=99999999999999999999999"}) {
		report, outcome := verified_parse(t, signed(strings.concatenate({pid, ":time=1795543200:argv=bnZpbQ=="}, context.temp_allocator)))
		testing.expectf(t, outcome == .Rejected && report.pid == 0, "%q: %v %d", pid, outcome, report.pid)
	}
	_, missing := verified_parse(t, signed("time=1795543200:argv=bnZpbQ=="))
	testing.expect_value(t, missing, resume.Outcome.Rejected)
	// Unknown keys are ignored, padding is optional, an empty later element is an empty argument and
	// need may name implemented keys.
	accepted := strings.concatenate(
		{head, ":later=x.y:argv=bnZpbQ,,", encoded("", "C:\\Program Files\\é"), encoded(":need=argv,cwd:cwd=", "D:/work")},
		context.temp_allocator,
	)
	report, outcome := verified_parse(t, signed(accepted))
	defer resume.command_destroy(&report.command)
	testing.expect_value(t, outcome, resume.Outcome.Accepted)
	testing.expect_value(t, report.pid, 74877)
	if len(report.command.argv) == 3 {
		testing.expect_value(t, report.command.argv[0], "nvim")
		testing.expect_value(t, report.command.argv[1], "")
		testing.expect_value(t, report.command.argv[2], "C:\\Program Files\\é")
	} else {
		testing.fail_now(t, "expected three arguments")
	}
	testing.expect_value(t, report.command.cwd, "D:/work")
	largest, largest_outcome := verified_parse(t, signed(encoded("pid=4294967295:time=1795543200:argv=", `C:/tools/nvim.exe`)))
	defer resume.command_destroy(&largest.command)
	testing.expect_value(t, largest_outcome, resume.Outcome.Accepted)
	testing.expect_value(t, largest.pid, max(u32))
	testing.expect_value(t, largest.command.argv[0], `C:/tools/nvim.exe`)
}

@(test)
macs_need_the_token_and_the_whole_body :: proc(t: ^testing.T) {
	body := signed("pid=1:time=1795543200:argv=bnZpbQ==")
	testing.expect(t, resume.mac_valid(transmute([]u8)body, transmute([]u8)string(TOKEN)))
	testing.expect(t, !resume.mac_valid(transmute([]u8)body, transmute([]u8)string("dummy-token-replace-mf")))
	testing.expect(t, !resume.mac_valid(transmute([]u8)body[1:], transmute([]u8)string(TOKEN)))
	upper := strings.to_upper(body, context.temp_allocator)
	testing.expect(t, !resume.mac_valid(transmute([]u8)upper, transmute([]u8)string(TOKEN)))
	long := signed(strings.concatenate({"pid=1:time=1795543200:argv=bnZpbQ==:pad=", strings.repeat("a", resume.BODY_LIMIT, context.temp_allocator)}, context.temp_allocator))
	testing.expect(t, !resume.mac_valid(transmute([]u8)long, transmute([]u8)string(TOKEN)))
	fits := signed(strings.concatenate({"pid=1:time=1795543200:argv=bnZpbQ==:pad=", strings.repeat("a", resume.BODY_LIMIT - 110, context.temp_allocator)}, context.temp_allocator))
	testing.expect(t, len(fits) <= resume.BODY_LIMIT)
	testing.expect(t, resume.mac_valid(transmute([]u8)fits, transmute([]u8)string(TOKEN)))
}

@(test)
tokens_are_random_base64url :: proc(t: ^testing.T) {
	first := resume.token_new()
	second := resume.token_new()
	testing.expect(t, first != second)
	for c in first {
		valid := c >= 'A' && c <= 'Z' || c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-' || c == '_'
		testing.expectf(t, valid, "%q is outside the token alphabet", c)
	}
	testing.expect_value(t, len(first), 43)
}

@(test)
command_lines_split_back_into_argv :: proc(t: ^testing.T) {
	cases := [?][]string {
		{"nvim", "-S", `C:\state\a.vim`},
		{`C:\Program Files\Tool\tool.exe`, "", "a b", `say "hi"`, `trailing\`, `trailing\\`, `a\\"b`, `\\server\x`},
		{"x", `"`, `\"`, `\`, "tab\there", "new\nline", `a\b c\`, "é ü"},
	}
	for argv in cases {
		line := resume.command_line(argv)
		defer delete(line)
		count: i32
		split := w.CommandLineToArgvW(w.utf8_to_wstring(line, context.temp_allocator), &count)
		testing.expectf(t, split != nil && int(count) == len(argv), "%q split into %d", line, count)
		if split == nil {continue}
		defer w.LocalFree(split)
		for i in 0 ..< min(int(count), len(argv)) {
			back, _ := w.wstring_to_utf8(split[i], -1, context.temp_allocator)
			testing.expectf(t, back == argv[i], "%q: element %d is %q, not %q", line, i, back, argv[i])
		}
	}
	plain := resume.command_line({"nvim", "-S", "x"})
	defer delete(plain)
	testing.expect_value(t, plain, "nvim -S x")
}

@(test)
commands_round_trip_through_json :: proc(t: ^testing.T) {
	argv := [?]string{`C:\tools\nvim.exe`, "", `a "b"`, "é"}
	commands := [?]resume.Command{{argv = argv[:], cwd = `D:\work dir`}, {argv = argv[:1]}}
	for command in commands {
		text, encoded_ok := resume.command_encode(command)
		defer delete(text)
		testing.expect(t, encoded_ok)
		testing.expect_value(t, strings.contains(text, `"cwd"`), command.cwd != "")
		decoded, decoded_ok := resume.command_decode(transmute([]u8)text)
		defer resume.command_destroy(&decoded)
		testing.expect(t, decoded_ok)
		testing.expect_value(t, len(decoded.argv), len(command.argv))
		for argument, i in command.argv {
			if i < len(decoded.argv) {testing.expect_value(t, decoded.argv[i], argument)}
		}
		testing.expect_value(t, decoded.cwd, command.cwd)
	}
	refused := [?]string {
		`{"argv":[]}`,
		`{"cwd":"C:\\"}`,
		`{"argv":["bin\\nvim"]}`,
		`{"argv":["\\\\server\\share\\x.exe"]}`,
		`{"argv":["nvim","a\nb"]}`,
		`{"argv":["nvim"],"cwd":"work"}`,
		`{"argv":["nvim"],"cwd":"\\\\server\\share"}`,
		`{"argv":[1]}`,
		`not json`,
	}
	for text in refused {
		_, ok := resume.command_decode(transmute([]u8)text, context.temp_allocator)
		testing.expectf(t, !ok, "%s should be refused", text)
	}
	relative := [1]string{"./run.sh"}
	_, encodes := resume.command_encode({argv = relative[:]}, context.temp_allocator)
	testing.expect(t, !encodes)
	testing.expect(t, !resume.command_valid({}))
	testing.expect(t, resume.command_valid({argv = argv[:]}))
}
