package resume

import "core:crypto"
import "core:crypto/sha2"
import "core:encoding/json"
import "core:strings"
import "core:unicode/utf8"

// The Program Resume Protocol, OSC 7577 (spec rev 0.5,
// https://www.superlogical.com/rex/docs/build/program-resume): a program in a pane reports the command
// that brings it back, signed with the pane's token, and after a restart the pane runs that command.
// This package verifies and parses reports and holds the command's rules; the terminal keeps records.

TOKEN_VARIABLE :: "OSC7577_TOKEN"
OSC_NUMBER :: 7577
// 32 random bytes as unpadded base64url, the spec's alphabet [A-Za-z0-9_-] at 6 bits a character.
TOKEN_LENGTH :: 43
// The largest body, the bytes between "7577;" and the terminator, AIODev verifies. The spec's minimum
// of 2048 bytes is for the whole sequence, so every report within it fits.
BODY_LIMIT :: 8192
// The spec's minimum is 64 elements.
ARGV_LIMIT :: 256
// How far, in seconds, a report's time may be from the terminal's clock.
TIME_WINDOW :: 60
// Names the file `aio resume` reads once, deletes, then runs. A file and not the command itself,
// because an environment variable would pass on to whatever the shell's profile starts.
RESUME_VARIABLE :: "AIODEV_RESUME"

// ":mac=" and 64 hex digits end every body.
@(private)
MAC_SUFFIX :: len(":mac=") + 64

@(private, rodata)
TOKEN_ALPHABET := "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"

Token :: [TOKEN_LENGTH]u8

// A new token from the system's secure random source.
token_new :: proc() -> Token {
	random: [32]u8
	crypto.rand_bytes(random[:])
	defer crypto.zero_explicit(&random, size_of(random))
	token: Token
	out := 0
	// Each 3 bytes give 4 characters; the last 2 bytes give 3, unpadded.
	for i := 0; i < len(random); i += 3 {
		group := u32(random[i]) << 16
		if i + 1 < len(random) {group |= u32(random[i + 1]) << 8}
		if i + 2 < len(random) {group |= u32(random[i + 2])}
		for shift := 18; shift >= 0 && out < TOKEN_LENGTH; shift -= 6 {
			token[out] = TOKEN_ALPHABET[(group >> uint(shift)) & 63]
			out += 1
		}
	}
	return token
}

// Whether `body`, the whole OSC body as received, ends with ":mac=" and the lowercase hex SHA-256 of
// the bytes before it, ":" and `token`. A body longer than BODY_LIMIT is not verified.
mac_valid :: proc(body: []u8, token: []u8) -> bool {
	if len(body) > BODY_LIMIT || len(body) < MAC_SUFFIX {return false}
	signed := body[:len(body) - MAC_SUFFIX]
	if string(body[len(signed):][:len(":mac=")]) != ":mac=" {return false}
	given := body[len(body) - 64:]
	for c in given {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {return false}
	}
	ctx: sha2.Context_256
	sha2.init_256(&ctx)
	sha2.update(&ctx, signed)
	separator := [1]u8{':'}
	sha2.update(&ctx, separator[:])
	sha2.update(&ctx, token)
	digest: [sha2.DIGEST_SIZE_256]u8
	sha2.final(&ctx, digest[:])
	hex := "0123456789abcdef"
	expected: [64]u8
	for b, i in digest {
		expected[2 * i] = hex[b >> 4]
		expected[2 * i + 1] = hex[b & 15]
	}
	return crypto.compare_constant_time(expected[:], given) == 1
}

// A command as a terminal runs it: each argv element is one argument, unchanged. `cwd` is "" when the
// report named none.
Command :: struct {
	argv: []string,
	cwd:  string `json:"cwd,omitempty"`,
}

// A report after its mac and time checks. `clear` reports carry no command.
Report :: struct {
	pid:     u32,
	time:    i64,
	command: Command,
	clear:   bool,
}

// What a verified report does: Ignored leaves every record as it is; Rejected removes the records of
// report.pid, unless it is 0; Accepted brings report.command, or with clear removes the owner's record.
Outcome :: enum u8 {
	Ignored,
	Rejected,
	Accepted,
}

// The keys this terminal implements, which a report's `need` may name.
@(private, rodata)
KNOWN_KEYS := [?]string{"pid", "time", "mac", "argv", "cwd", "clear", "need"}

@(private)
Key :: enum u8 {
	Pid,
	Time,
	Argv,
	Cwd,
	Clear,
	Need,
}

// Parses a report whose mac the caller has verified with mac_valid, at the terminal's clock `now`.
// Its time is checked before anything else, so a report out of the window is ignored whatever else it
// holds. Rejected reports carry the owning pid, 0 when none is usable, and the time; only Accepted
// ones carry a command, in `allocator`.
report_parse :: proc(
	body: string,
	now: i64,
	allocator := context.allocator,
) -> (
	report: Report,
	outcome: Outcome,
) {
	if body == "?" || len(body) < MAC_SUFFIX || body[len(body) - MAC_SUFFIX:][:len(":mac=")] != ":mac=" {
		return {}, .Ignored
	}
	pairs := body[:len(body) - MAC_SUFFIX]
	stamp, stamped := report_time(pairs)
	if !stamped || i128(stamp) - i128(now) > TIME_WINDOW || i128(now) - i128(stamp) > TIME_WINDOW {
		return {}, .Ignored
	}
	report.time = stamp
	values: [Key]string
	seen: bit_set[Key]
	// split_iterator yields no final empty piece, so a trailing separator is checked here.
	malformed := strings.has_suffix(pairs, ":")
	rest := pairs
	for pair in strings.split_iterator(&rest, ":") {
		separator := strings.index_byte(pair, '=')
		if separator < 1 || !key_valid(pair[:separator]) || !value_valid(pair[separator + 1:]) {
			malformed = true
			continue
		}
		key: Key
		switch pair[:separator] {
		case "pid":
			key = .Pid
		case "time":
			key = .Time
		case "argv":
			key = .Argv
		case "cwd":
			key = .Cwd
		case "clear":
			key = .Clear
		case "need":
			key = .Need
		case "mac":
			// mac is the last key; one before it is a repeat.
			malformed = true
			continue
		case:
			continue
		}
		if key in seen {
			malformed = true
			continue
		}
		seen += {key}
		values[key] = pair[separator + 1:]
	}
	// A pid that does not fit a Windows process id names no owner.
	if .Pid in seen {
		if pid, fits := decimal_parse(values[.Pid]); fits && pid <= u64(max(u32)) {report.pid = u32(pid)}
	}
	if malformed || report.pid == 0 || (.Argv in seen) == (.Clear in seen) {return report, .Rejected}
	if .Need in seen {
		names := values[.Need]
		if names == "" || strings.has_suffix(names, ",") {return report, .Rejected}
		for name in strings.split_iterator(&names, ",") {
			if !key_valid(name) || !known_key(name) {return report, .Rejected}
		}
	}
	if .Clear in seen {
		if values[.Clear] != "1" {return report, .Rejected}
		report.clear = true
		return report, .Accepted
	}
	command, decoded := command_parse(values[.Argv], values[.Cwd], .Cwd in seen, allocator)
	if !decoded {return report, .Rejected}
	report.command = command
	return report, .Accepted
}

// Whether `command` keeps the rules a report's command keeps: 1 to ARGV_LIMIT elements of UTF-8 text
// without control characters, the first a bare command name or a drive-absolute path, and a cwd that
// is "" or a drive-absolute path. It checks a command read back from a file.
command_valid :: proc(command: Command) -> bool {
	if len(command.argv) == 0 || len(command.argv) > ARGV_LIMIT {return false}
	if !program_valid(command.argv[0]) {return false}
	for argument in command.argv {
		if !text_valid(argument) {return false}
	}
	return command.cwd == "" || text_valid(command.cwd) && path_absolute(command.cwd)
}

// A copy of `command` in `allocator`; false when memory runs out.
command_clone :: proc(command: Command, allocator := context.allocator) -> (Command, bool) {
	clone: Command
	argv, argv_error := make([]string, len(command.argv), allocator)
	if argv_error != nil {return {}, false}
	clone.argv = argv
	for argument, i in command.argv {
		text, text_error := strings.clone(argument, allocator)
		if text_error != nil {
			command_destroy(&clone, allocator)
			return {}, false
		}
		clone.argv[i] = text
	}
	if command.cwd != "" {
		cwd, cwd_error := strings.clone(command.cwd, allocator)
		if cwd_error != nil {
			command_destroy(&clone, allocator)
			return {}, false
		}
		clone.cwd = cwd
	}
	return clone, true
}

command_destroy :: proc(command: ^Command, allocator := context.allocator) {
	for argument in command.argv {delete(argument, allocator)}
	delete(command.argv, allocator)
	delete(command.cwd, allocator)
	command^ = {}
}

// The Windows command line CommandLineToArgvW and the MSVC runtime split back into `argv`. The first
// element is parsed by its own rule, which knows no escapes: quoted when it holds a space or tab, and
// never holding a quote. Every later element is quoted when it is empty or holds whitespace or a quote,
// and backslashes double only before a quote, which itself gains one, or before the closing quote.
command_line :: proc(argv: []string, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	for argument, index in argv {
		if index == 0 {
			quoted := strings.contains_any(argument, " \t")
			if quoted {strings.write_byte(&b, '"')}
			strings.write_string(&b, argument)
			if quoted {strings.write_byte(&b, '"')}
			continue
		}
		strings.write_byte(&b, ' ')
		if argument != "" && !strings.contains_any(argument, " \t\n\"") {
			strings.write_string(&b, argument)
			continue
		}
		strings.write_byte(&b, '"')
		backslashes := 0
		for i in 0 ..< len(argument) {
			c := argument[i]
			if c == '\\' {
				backslashes += 1
				continue
			}
			count := c == '"' ? 2 * backslashes + 1 : backslashes
			for _ in 0 ..< count {strings.write_byte(&b, '\\')}
			strings.write_byte(&b, c)
			backslashes = 0
		}
		for _ in 0 ..< 2 * backslashes {strings.write_byte(&b, '\\')}
		strings.write_byte(&b, '"')
	}
	return strings.to_string(b)
}

// The command as the JSON object {"argv":[...],"cwd":"..."}, cwd left out when "", in `allocator`.
// False for a command command_valid refuses, which no file should hold.
command_encode :: proc(command: Command, allocator := context.allocator) -> (string, bool) {
	if !command_valid(command) {return "", false}
	data, err := json.marshal(command, {}, allocator)
	return string(data), err == nil
}

// A command read back from command_encode's JSON, in `allocator`; false for JSON in another shape or a
// command command_valid refuses.
command_decode :: proc(data: []u8, allocator := context.allocator) -> (Command, bool) {
	read: Command
	if json.unmarshal(data, &read, allocator = context.temp_allocator) != nil || !command_valid(read) {
		return {}, false
	}
	return command_clone(read, allocator)
}

// The first time pair's value, which the time check reads before the body is parsed.
@(private)
report_time :: proc(pairs: string) -> (i64, bool) {
	rest := pairs
	for pair in strings.split_iterator(&rest, ":") {
		if !strings.has_prefix(pair, "time=") {continue}
		value, fits := decimal_parse(pair[len("time="):])
		if !fits || value > u64(max(i64)) {return 0, false}
		return i64(value), true
	}
	return 0, false
}

// The value of [1-9][0-9]*; false for any other text or one too large for u64.
@(private)
decimal_parse :: proc(text: string) -> (u64, bool) {
	if text == "" || text[0] < '1' || text[0] > '9' {return 0, false}
	value: u64
	for c in transmute([]u8)text {
		if c < '0' || c > '9' || value > (max(u64) - u64(c - '0')) / 10 {return 0, false}
		value = value * 10 + u64(c - '0')
	}
	return value, true
}

@(private)
key_valid :: proc(key: string) -> bool {
	if key == "" {return false}
	for c in transmute([]u8)key {
		if c < 'a' || c > 'z' {return false}
	}
	return true
}

@(private)
value_valid :: proc(value: string) -> bool {
	for c in transmute([]u8)value {
		switch c {
		case 'A' ..= 'Z', 'a' ..= 'z', '0' ..= '9', '_', '.', ',', '+', '/', '=', '-':
		case:
			return false
		}
	}
	return true
}

@(private)
known_key :: proc(name: string) -> bool {
	for known in KNOWN_KEYS {
		if known == name {return true}
	}
	return false
}

// Decodes a report's argv and cwd values into a command in `allocator`; false when either breaks the
// command's rules.
@(private)
command_parse :: proc(
	argv_value, cwd_value: string,
	has_cwd: bool,
	allocator := context.allocator,
) -> (
	Command,
	bool,
) {
	count := strings.count(argv_value, ",") + 1
	if argv_value == "" || count > ARGV_LIMIT {return {}, false}
	command: Command
	argv, argv_error := make([]string, count, allocator)
	if argv_error != nil {return {}, false}
	command.argv = argv
	rest := argv_value
	index := 0
	for element in strings.split_iterator(&rest, ",") {
		text, decoded := base64_text(element, allocator)
		command.argv[index] = text
		index += 1
		if !decoded {
			command_destroy(&command, allocator)
			return {}, false
		}
	}
	if has_cwd {
		cwd, decoded := base64_text(cwd_value, allocator)
		command.cwd = cwd
		if !decoded || cwd == "" {
			command_destroy(&command, allocator)
			return {}, false
		}
	}
	if !command_valid(command) {
		command_destroy(&command, allocator)
		return {}, false
	}
	return command, true
}

// Standard base64 of UTF-8 text without control characters, padding optional but correct when
// present, decoded into `allocator`. On failure the text returned is still the caller's to free.
@(private)
base64_text :: proc(encoded: string, allocator := context.allocator) -> (string, bool) {
	data := encoded
	padding := 0
	for padding < 2 && len(data) > 0 && data[len(data) - 1] == '=' {
		data = data[:len(data) - 1]
		padding += 1
	}
	remainder := len(data) % 4
	if remainder == 1 || padding > 0 && (remainder == 0 || padding != 4 - remainder) {return "", false}
	decoded, decode_error := make([]u8, len(data) * 3 / 4, allocator)
	if decode_error != nil {return "", false}
	group: u32
	bits := 0
	out := 0
	for c in transmute([]u8)data {
		value: u32
		switch c {
		case 'A' ..= 'Z':
			value = u32(c - 'A')
		case 'a' ..= 'z':
			value = u32(c - 'a') + 26
		case '0' ..= '9':
			value = u32(c - '0') + 52
		case '+':
			value = 62
		case '/':
			value = 63
		case:
			return string(decoded), false
		}
		group = group << 6 | value
		bits += 6
		if bits >= 8 {
			bits -= 8
			decoded[out] = u8(group >> uint(bits))
			out += 1
		}
	}
	text := string(decoded)
	return text, text_valid(text)
}

// UTF-8 text without the C0 and C1 control characters or DEL.
@(private)
text_valid :: proc(text: string) -> bool {
	if !utf8.valid_string(text) {return false}
	for r in text {
		if r < 0x20 || r >= 0x7f && r <= 0x9f {return false}
	}
	return true
}

// argv[0]: a bare command name, looked up on PATH, or a drive-absolute path. AIODev runs only local
// programs, so UNC and device paths are refused with relative ones.
@(private)
program_valid :: proc(program: string) -> bool {
	if path_absolute(program) {return true}
	if program == "" || program == "." || program == ".." || program[0] == '-' {return false}
	return !strings.contains_any(program, "\\/:\"")
}

// `X:\...` or `X:/...`. A quote cannot be part of a Windows path, and the command line's first
// element could not carry it.
@(private)
path_absolute :: proc(path: string) -> bool {
	if len(path) < 3 || path[1] != ':' || path[2] != '\\' && path[2] != '/' {return false}
	drive := path[0]
	return (drive >= 'A' && drive <= 'Z' || drive >= 'a' && drive <= 'z') && !strings.contains_rune(path, '"')
}
