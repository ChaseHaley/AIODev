package argv

import "base:runtime"
import "core:encoding/json"
import "core:strings"

// Joins arguments into one Windows command line that CommandLineToArgvW splits back unchanged. The
// first element, the program, follows the rule CommandLineToArgvW parses it by: it knows no escapes,
// and only a surrounding quote pair groups it, so it is quoted when empty or holding a space or tab.
// Each later element is quoted when empty or holding whitespace or a quote, and backslashes double
// only before a quote, which itself gains one.
@(require_results)
join :: proc(args: []string, allocator := context.allocator) -> (string, runtime.Allocator_Error) {
	if len(args) == 0 {return "", nil}
	return join_program(args[0], args[1:], allocator)
}

// Joins a program and the arguments after it, which a command line names first; join is this over an
// argument list, for a caller that already holds the program apart.
@(require_results)
join_program :: proc(
	program: string,
	args: []string,
	allocator := context.allocator,
) -> (string, runtime.Allocator_Error) {
	b, err := strings.builder_make(allocator)
	if err != nil {return "", err}
	quoted := program == "" || strings.contains_any(program, " \t")
	if quoted {strings.write_byte(&b, '"')}
	strings.write_string(&b, program)
	if quoted {strings.write_byte(&b, '"')}
	for argument in args {
		strings.write_byte(&b, ' ')
		if argument != "" && !strings.contains_any(argument, " \t\n\v\"") {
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
			// Backslashes double only before a quote, which itself gains one.
			count := c == '"' ? 2 * backslashes + 1 : backslashes
			for _ in 0 ..< count {strings.write_byte(&b, '\\')}
			strings.write_byte(&b, c)
			backslashes = 0
		}
		for _ in 0 ..< 2 * backslashes {strings.write_byte(&b, '\\')}
		strings.write_byte(&b, '"')
	}
	return strings.to_string(b), nil
}

// Splits text the way a typed command line reads: on spaces and tabs, with double quotes grouping.
// Tokens are cloned in temporary memory.
split :: proc(text: string, tokens: ^[dynamic]string) {
	b := strings.builder_make(context.temp_allocator)
	quoted, started := false, false
	for c in text {
		switch {
		case c == '"':
			quoted, started = !quoted, true
		case (c == ' ' || c == '\t') && !quoted:
			if started {append(tokens, strings.clone(strings.to_string(b), context.temp_allocator))}
			strings.builder_reset(&b)
			started = false
		case:
			strings.write_rune(&b, c)
			started = true
		}
	}
	if started {append(tokens, strings.clone(strings.to_string(b), context.temp_allocator))}
}

// Why a JSON array of strings is not a program line; `index` is the element at fault, from 0.
Problem :: enum {
	None,
	Empty,
	Not_String,
	Empty_Program,
	Nul,
}

Issue :: struct {
	problem: Problem,
	index:   int,
}

// Reads a JSON array of strings, program first, as one program line, allocated with allocator:
// every element must be a string without a NUL, the program must not be empty, and the array must
// hold at least one element. The caller has read the value as an array already.
@(require_results)
program_line :: proc(
	elements: json.Array,
	allocator := context.allocator,
) -> (line: string, issue: Issue, err: runtime.Allocator_Error) {
	if len(elements) == 0 {return "", {.Empty, 0}, nil}
	first: string
	for element, i in elements {
		text, is_string := element.(json.String)
		if !is_string {return "", {.Not_String, i}, nil}
		// A command line is a NUL-terminated string, so it cannot carry one.
		if strings.contains_rune(text, 0) {return "", {.Nul, i}, nil}
		if i == 0 {first = string(text)}
	}
	if first == "" {return "", {.Empty_Program, 0}, nil}
	args, args_error := make([]string, len(elements), allocator)
	if args_error != nil {return "", {}, args_error}
	defer delete(args, allocator)
	for element, i in elements {args[i] = string(element.(json.String))}
	joined, join_error := join(args, allocator)
	if join_error != nil {return "", {}, join_error}
	return joined, {}, nil
}
