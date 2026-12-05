package settings

import "base:runtime"
import "core:strings"

@(private)
UTF8_BOM :: "\xef\xbb\xbf"

// One physical settings line split by the file grammar. `raw` is the exact line after the
// file BOM, including its line ending, so a rewriting caller can preserve unrelated bytes.
Line :: struct {
	number: int,
	raw:    string,
	text:   string,
	key:    string,
	value:  string,
	eol:    string,
	split:  bool,
}

// Physical line format: one optional leading UTF-8 BOM, '\n' line endings, and the EOL
// convention that a caller reuses when it inserts or replaces a line.
Line_Scanner :: struct {
	rest:   string,
	number: int,
	bom:    bool,
	eol:    string,
}

line_scanner_init :: proc(text: string) -> Line_Scanner {
	return {
		rest = strings.trim_prefix(text, UTF8_BOM),
		bom = strings.has_prefix(text, UTF8_BOM),
		eol = strings.contains(text, "\r\n") ? "\r\n" : "\n",
	}
}

// Returns the next physical line without allocating. `text` is trimmed and excludes the line
// ending; `key` and `value` are the trimmed sides of the first '='.
@(require_results)
line_next :: proc(scanner: ^Line_Scanner) -> (line: Line, ok: bool) {
	if len(scanner.rest) == 0 {return {}, false}
	scanner.number += 1
	line.number = scanner.number
	end := strings.index_byte(scanner.rest, '\n')
	if end < 0 {
		line.raw = scanner.rest
		scanner.rest = ""
	} else {
		line.raw = scanner.rest[:end + 1]
		scanner.rest = scanner.rest[end + 1:]
	}
	switch {
	case strings.has_suffix(line.raw, "\r\n"):
		line.eol = "\r\n"
	case strings.has_suffix(line.raw, "\n"):
		line.eol = "\n"
	}
	line.text = strings.trim_space(line.raw[:len(line.raw) - len(line.eol)])
	if equal := strings.index_byte(line.text, '='); equal >= 0 {
		line.key = strings.trim_space(line.text[:equal])
		line.value = strings.trim_space(line.text[equal + 1:])
		line.split = true
	}
	return line, true
}

// The ID grammar profiles and themes share: lowercase ASCII letters, digits, - and _, not starting
// with - or _, and at most `max_length` bytes. Each domain declares its own limit.
id_valid :: proc(id: string, max_length: int) -> bool {
	if len(id) == 0 || len(id) > max_length {return false}
	if id[0] == '-' || id[0] == '_' {return false}
	for i in 0 ..< len(id) {
		if !id_byte_valid(id[i]) {return false}
	}
	return true
}

// Whether `c` may appear in an ID; the first byte also excludes - and _.
id_byte_valid :: proc(c: u8) -> bool {
	return (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_' || c == '-'
}

// Writes the on-disk form of a schema value. Strings are quoted; the other kinds pass their value
// text through.
@(require_results)
encode_value :: proc(
	b: ^strings.Builder,
	entry: Schema_Entry,
	value: string,
) -> runtime.Allocator_Error {
	switch entry.kind {
	case .String:
		return write_parts(b, "\"", value, "\"")
	case .Int, .Float, .Bool, .Enum, .Set:
		return write_parts(b, value)
	}
	return nil
}

@(private, require_results)
write_parts :: proc(b: ^strings.Builder, parts: ..string) -> runtime.Allocator_Error {
	for part in parts {
		if strings.write_string(b, part) != len(part) {return .Out_Of_Memory}
	}
	return nil
}

// Rebuilds a settings text line by line. The comment directly above the line being decided is held
// back so a migration can drop it with its line or write it with a replacement.
Line_Rewrite :: struct {
	builder: strings.Builder,
	scanner: Line_Scanner,
	held:    string,
}

// Starts a rewrite of `text`, writing its BOM first.
@(require_results)
line_rewrite_init :: proc(
	text: string,
	allocator: runtime.Allocator,
) -> (
	rewrite: Line_Rewrite,
	err: runtime.Allocator_Error,
) {
	builder, build_error := strings.builder_make(allocator)
	if build_error != nil {return {}, build_error}
	rewrite.builder = builder
	rewrite.scanner = line_scanner_init(text)
	if rewrite.scanner.bom {
		if err = write_parts(&rewrite.builder, UTF8_BOM); err != nil {
			strings.builder_destroy(&rewrite.builder)
			return {}, err
		}
	}
	return
}

line_rewrite_destroy :: proc(rewrite: ^Line_Rewrite) {
	strings.builder_destroy(&rewrite.builder)
}

@(require_results)
line_rewrite_next :: proc(rewrite: ^Line_Rewrite) -> (Line, bool) {
	return line_next(&rewrite.scanner)
}

// The line ending the text uses, for a line this rewrite inserts.
@(require_results)
line_rewrite_eol :: proc(rewrite: ^Line_Rewrite) -> string {
	return rewrite.scanner.eol
}

// The comment held above the line being decided, trimmed; empty when none is held.
@(require_results)
line_rewrite_held :: proc(rewrite: ^Line_Rewrite) -> string {
	return strings.trim_space(rewrite.held)
}

// Writes the comment held above the line being decided.
@(require_results)
line_rewrite_flush :: proc(rewrite: ^Line_Rewrite) -> runtime.Allocator_Error {
	if rewrite.held == "" {return nil}
	held := rewrite.held
	rewrite.held = ""
	return write_parts(&rewrite.builder, held)
}

// Writes a kept line after the comment held above it.
@(require_results)
line_rewrite_keep :: proc(rewrite: ^Line_Rewrite, line: Line) -> runtime.Allocator_Error {
	if err := line_rewrite_flush(rewrite); err != nil {return err}
	return write_parts(&rewrite.builder, line.raw)
}

// Holds `line`, a comment, until the next line decides whether it stays.
@(require_results)
line_rewrite_hold :: proc(rewrite: ^Line_Rewrite, line: Line) -> runtime.Allocator_Error {
	if err := line_rewrite_flush(rewrite); err != nil {return err}
	rewrite.held = line.raw
	return nil
}

// Drops the line being decided, with the comment held above it too unless `keep_comment`.
@(require_results)
line_rewrite_drop :: proc(
	rewrite: ^Line_Rewrite,
	keep_comment: bool,
) -> runtime.Allocator_Error {
	if keep_comment {return line_rewrite_flush(rewrite)}
	rewrite.held = ""
	return nil
}

// Writes `comment` in place of the comment held above the line a replacement stands in for.
@(require_results)
line_rewrite_replacement_comment :: proc(
	rewrite: ^Line_Rewrite,
	comment, eol: string,
) -> runtime.Allocator_Error {
	if rewrite.held == "" {return nil}
	rewrite.held = ""
	return write_parts(&rewrite.builder, "# ", comment, eol)
}

// Writes a replacement line for the one being decided.
@(require_results)
line_rewrite_write :: proc(rewrite: ^Line_Rewrite, parts: ..string) -> runtime.Allocator_Error {
	rewrite.held = ""
	return write_parts(&rewrite.builder, ..parts)
}

// Writes a last held comment and returns the rebuilt text.
@(require_results)
line_rewrite_finish :: proc(
	rewrite: ^Line_Rewrite,
	allocator: runtime.Allocator,
) -> (
	string,
	runtime.Allocator_Error,
) {
	if err := line_rewrite_flush(rewrite); err != nil {return "", err}
	return strings.clone(strings.to_string(rewrite.builder), allocator)
}

// Removes the lines whose key is `key`, or starts with it when `prefix`, keeping every other byte.
@(require_results)
remove_lines_text :: proc(
	text, key: string,
	prefix: bool,
	allocator: runtime.Allocator,
) -> (
	updated: string,
	err: runtime.Allocator_Error,
) {
	rewrite, init_error := line_rewrite_init(text, allocator)
	if init_error != nil {return "", init_error}
	defer line_rewrite_destroy(&rewrite)
	for {
		line, ok := line_rewrite_next(&rewrite)
		if !ok {break}
		if line.split && (prefix ? strings.has_prefix(line.key, key) : line.key == key) {
			line_rewrite_drop(&rewrite, false) or_return
			continue
		}
		line_rewrite_keep(&rewrite, line) or_return
	}
	return line_rewrite_finish(&rewrite, allocator)
}
