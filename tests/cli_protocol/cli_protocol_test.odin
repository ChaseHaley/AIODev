package cli_protocol_test

import "core:strings"
import "core:testing"
import "aio:cli_protocol"
import "aio:control"

@(test)
request_header_round_trip :: proc(t: ^testing.T) {
	command := []string{"pane.split", "--direction", "down"}
	for format in cli_protocol.Format {
		request_in := cli_protocol.Request{caller = "7", format = format, directory = `C:\work`, command = command}
		args := cli_protocol.request_encode(request_in)
		defer delete(args)
		testing.expect_value(t, len(args), cli_protocol.HEADER_LENGTH + len(command))
		request, ok := cli_protocol.request_decode(args)
		testing.expect(t, ok)
		testing.expect_value(t, request.caller, "7")
		testing.expect_value(t, request.format, format)
		testing.expect_value(t, request.directory, `C:\work`)
		testing.expect_value(t, len(request.command), len(command))
		testing.expect_value(t, request.command[0], "pane.split")
	}
	for bad in ([][]string{{}, {"", "text", ""}, {"", "yaml", "", "pane.list"}}) {
		_, ok := cli_protocol.request_decode(bad)
		testing.expect(t, !ok)
	}
}

@(test)
status_round_trip :: proc(t: ^testing.T) {
	for status in cli_protocol.Status {
		testing.expect_value(t, cli_protocol.response_status(cli_protocol.response(status, "x")), status)
	}
	// A reply without a status, such as a verification reply, maps ok to Ok and failure to Failed.
	testing.expect_value(t, cli_protocol.response_status(control.Response{ok = true}), cli_protocol.Status.Ok)
	testing.expect_value(t, cli_protocol.response_status(control.Response{}), cli_protocol.Status.Failed)
}

@(test)
pane_status_words :: proc(t: ^testing.T) {
	for word, status in cli_protocol.PANE_STATUS_WORDS {
		parsed, ok := cli_protocol.pane_status_parse(word)
		testing.expect(t, ok)
		testing.expect_value(t, parsed, status)
	}
	testing.expect_value(t, cli_protocol.PANE_STATUS_WORDS[.Closed], "closed")
	_, ok := cli_protocol.pane_status_parse("stopped")
	testing.expect(t, !ok)
}

@(test)
build_text_names_release_or_dev :: proc(t: ^testing.T) {
	release := cli_protocol.build_text("0.10.0", "4dc71c8", "release", context.temp_allocator)
	testing.expect_value(t, release, "0.10.0 (4dc71c8, release)")
	development := cli_protocol.build_text("", "510462e+dirty", "verify", context.temp_allocator)
	testing.expect_value(t, development, "dev (510462e+dirty, verify)")
}

@(test)
unwritten_reply_is_the_struct_it_names :: proc(t: ^testing.T) {
	reply := cli_protocol.Reply_Json {
		status = u8(cli_protocol.Status.Failed),
		error  = "not enough memory for the reply",
	}
	b := strings.builder_make(context.temp_allocator)
	testing.expect(t, cli_protocol.reply_write(&b, reply))
	testing.expect_value(t, strings.to_string(b), cli_protocol.REPLY_UNWRITTEN)
}
