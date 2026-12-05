package syntax_test

import "aio:syntax"
import "core:testing"

@(test)
lexer_scanner_preserves_family_literal_boundaries :: proc(t: ^testing.T) {
	cases := [?]struct {
		lexer:    syntax.Lexer,
		language: syntax.Language,
		text:     string,
		want:     syntax.Token,
	}{
		{syntax.lex_c_family, .C, "\"a\r\nnext", {0, 3, .String}},
		{syntax.lex_json, .Json, "\"a\r\nnext", {0, 2, .String}},
		{syntax.lex_python, .Python, "\"a\r\nnext", {0, 2, .String}},
		{syntax.lex_c_family, .C, "\"a\\\r\nb", {0, 6, .String}},
		{syntax.lex_json, .Json, "\"a\\\r\nb", {0, 3, .String}},
		{syntax.lex_python, .Python, "\"a\\\r\nb", {0, 3, .String}},
		{syntax.lex_c_family, .C, "0x1p+2", {0, 6, .Number}},
		{syntax.lex_json, .Json, "0x1p+2", {0, 4, .Number}},
		{syntax.lex_python, .Python, "0x1p+2", {0, 4, .Number}},
		{syntax.lex_c_family, .C, "0x1.2", {0, 5, .Number}},
		{syntax.lex_python, .Python, "0x1.2", {0, 3, .Number}},
		{syntax.lex_c_family, .C, "1e+", {0, 3, .Number}},
		{syntax.lex_python, .Python, "1e+", {0, 2, .Number}},
		{syntax.lex_c_family, .C, "1é", {0, 1, .Number}},
		{syntax.lex_python, .Python, "1é", {0, 3, .Number}},
		{syntax.lex_c_family, .Cpp, "1'000", {0, 5, .Number}},
		{syntax.lex_c_family, .C, "1'000", {0, 1, .Number}},
		{syntax.lex_python, .Python, "1'000", {0, 1, .Number}},
	}
	tokens := make([dynamic]syntax.Token)
	defer delete(tokens)
	for test in cases {
		clear(&tokens)
		if !testing.expect(t, test.lexer(test.language, test.text, &tokens)) {continue}
		if !testing.expectf(t, len(tokens) > 0, "%v: no token in %q", test.language, test.text) {continue}
		testing.expect_value(t, tokens[0], test.want)
	}
}
