package syntax

import "core:strings"

@(private)
Scan :: struct {
	text:   string,
	out:    ^[dynamic]Token,
	failed: bool,
}

// Plain text is left out; an allocation failure makes every later emit a no-op.
@(private)
emit :: proc(s: ^Scan, start, end: int, kind: Token_Kind) {
	if end <= start || kind == .Plain || s.failed {return}
	if _, err := append(s.out, Token{start = u32(start), end = u32(end), kind = kind}); err != nil {
		s.failed = true
	}
}

@(private, require_results)
is_space :: proc(c: u8) -> bool {
	return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f'
}

@(private, require_results)
is_digit :: proc(c: u8) -> bool {
	return c >= '0' && c <= '9'
}

// Bytes of multi-byte UTF-8 count as letters so names in any script stay whole.
@(private, require_results)
is_alpha :: proc(c: u8) -> bool {
	return c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c == '_' || c >= 0x80
}

@(private, require_results)
is_word :: proc(c: u8) -> bool {
	return is_alpha(c) || is_digit(c)
}

@(private, require_results)
word_end :: proc(text: string, i: int, dollar: bool = false) -> int {
	j := i
	for j < len(text) && (is_word(text[j]) || dollar && text[j] == '$') {j += 1}
	return j
}

// The index of the '\n' ending the line holding `i`, or len(text).
@(private, require_results)
line_end :: proc(text: string, i: int) -> int {
	if i >= len(text) {return len(text)}
	k := strings.index_byte(text[i:], '\n')
	return len(text) if k < 0 else i + k
}

// A token ending at a line break leaves out the '\r' of a CRLF.
@(private, require_results)
trim_cr :: proc(text: string, start, end: int) -> int {
	return end - 1 if end > start && text[end - 1] == '\r' else end
}

// The end of `needle` after `from`, or len(text) when it never comes.
@(private, require_results)
find_after :: proc(text: string, from: int, needle: string) -> int {
	k := strings.index(text[from:], needle)
	return len(text) if k < 0 else from + k + len(needle)
}

// How a language family reads a literal. Text keeps neither an escaped CRLF nor the '\r' before an
// unescaped line break; a C-family literal keeps an unescaped CR, and an escaped CRLF continues it.
@(private)
Quoted_Style :: enum u8 {
	Text,
	C_Family,
}

// The end of a literal opened at `q` by its own quote, an unescaped line break ending it unless
// `multiline`.
@(private, require_results)
quoted_end :: proc(
	text: string,
	q: int,
	escape: u8,
	multiline: bool,
	style := Quoted_Style.Text,
) -> int {
	n := len(text)
	quote := text[q]
	i := q + 1
	for i < n {
		c := text[i]
		if c == escape && escape != 0 {
			i += 1
			if style == .C_Family && i + 1 < n && text[i] == '\r' && text[i + 1] == '\n' {i += 1}
			i += 1
		} else if c == quote {
			return i + 1
		} else if c == '\n' && !multiline {
			return style == .C_Family ? i : trim_cr(text, q, i)
		} else {
			i += 1
		}
	}
	return n
}

@(private)
Number_Style :: enum {
	Text,
	C_Family,
	Cpp,
}

// C-family numbers accept signed hex exponents and ASCII suffixes, including unfinished ones;
// C++ also accepts apostrophe separators. Text numbers require a digit after an exponent's sign,
// allow UTF-8 suffixes, and stop a prefixed integer before any fraction or exponent sign.
@(private, require_results)
number_end :: proc(text: string, i: int, style: Number_Style = .Text) -> int {
	n := len(text)
	j := i
	if style != .Text {
		hex := j + 1 < n && text[j] == '0' && (text[j + 1] == 'x' || text[j + 1] == 'X')
		fraction := false
		for j < n {
			c := text[j]
			next := j + 1 < n ? text[j + 1] : 0
			switch {
			case (c == 'e' || c == 'E') && !hex || (c == 'p' || c == 'P') && hex:
				j += next == '+' || next == '-' ? 2 : 1
			case is_alpha(c) && c < 0x80 || is_digit(c):
				j += 1
			case c == '.' && !fraction && is_digit(next):
				fraction = true
				j += 1
			case c == '\'' && style == .Cpp && (is_digit(next) || is_alpha(next) && next < 0x80):
				j += 1
			case:
				return j
			}
		}
		return n
	}
	if j + 1 < n && text[j] == '0' {
		switch text[j + 1] {
		case 'x', 'X', 'b', 'B', 'o', 'O':
			return word_end(text, j + 2)
		}
	}
	for j < n && (is_digit(text[j]) || text[j] == '_') {j += 1}
	if j + 1 < n && text[j] == '.' && is_digit(text[j + 1]) {
		j += 1
		for j < n && (is_digit(text[j]) || text[j] == '_') {j += 1}
	}
	if j < n && (text[j] == 'e' || text[j] == 'E') {
		k := j + 1
		if k < n && (text[k] == '+' || text[k] == '-') {k += 1}
		if k < n && is_digit(text[k]) {j = k}
	}
	return word_end(text, j)
}
