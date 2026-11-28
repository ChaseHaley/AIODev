package remote

import "core:crypto/hash"
import "core:encoding/base64"
import "core:fmt"
import "core:strings"

// Pure RFC 6455 WebSocket handshake and frame encoding/decoding.

WS_MAGIC_GUID :: "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
WS_MAX_FRAME_PAYLOAD :: 64 * 1024

Ws_Opcode :: enum u8 {
	Continuation = 0x0,
	Text         = 0x1,
	Binary       = 0x2,
	Close        = 0x8,
	Ping         = 0x9,
	Pong         = 0xA,
}

Ws_Frame :: struct {
	fin:     bool,
	opcode:  Ws_Opcode,
	payload: []u8,
}

// Computes the RFC 6455 Sec-WebSocket-Accept header value from Sec-WebSocket-Key.
@(require_results)
ws_accept_key :: proc(client_key: string, allocator := context.allocator) -> (string, bool) {
	combined := strings.concatenate({strings.trim_space(client_key), WS_MAGIC_GUID}, context.temp_allocator)
	digest: [20]u8
	_ = hash.hash_string_to_buffer(.Insecure_SHA1, combined, digest[:])
	encoded, err := base64.encode(digest[:], base64.ENC_TABLE, allocator)
	return encoded, err == nil
}

@(require_results)
ws_handshake_response :: proc(client_key: string, allocator := context.allocator) -> ([]u8, bool) {
	accept, ok := ws_accept_key(client_key, context.temp_allocator)
	if !ok {return nil, false}
	resp := fmt.aprintf(
		"HTTP/1.1 101 Switching Protocols\r\n" +
		"Upgrade: websocket\r\n" +
		"Connection: Upgrade\r\n" +
		"Sec-WebSocket-Accept: %s\r\n\r\n",
		accept,
		allocator = allocator,
	)
	return transmute([]u8)resp, true
}

// Encodes an unmasked server-to-client WebSocket frame (single FIN frame).
@(require_results)
ws_encode_frame :: proc(opcode: Ws_Opcode, payload: []u8, allocator := context.allocator) -> []u8 {
	n := len(payload)
	header_len := 2
	if n >= 126 && n <= 65535 {
		header_len = 4
	} else if n > 65535 {
		header_len = 10
	}
	out := make([]u8, header_len + n, allocator)
	out[0] = 0x80 | u8(opcode)
	if n < 126 {
		out[1] = u8(n)
	} else if n <= 65535 {
		out[1] = 126
		out[2] = u8((n >> 8) & 0xFF)
		out[3] = u8(n & 0xFF)
	} else {
		out[1] = 127
		u := u64(n)
		for i in 0 ..< 8 {
			out[2 + i] = u8((u >> u32(56 - i * 8)) & 0xFF)
		}
	}
	copy(out[header_len:], payload)
	return out
}

Ws_Decode_Status :: enum {
	Incomplete,
	Ok,
	Protocol_Error,
}

// Decodes one frame from `buf`. On `.Ok`, `consumed` is the total frame bytes consumed and
// `frame.payload` is freshly allocated on `allocator` (unmasked if masked).
@(require_results)
ws_decode_frame :: proc(
	buf: []u8,
	require_mask: bool,
	allocator := context.allocator,
) -> (
	frame: Ws_Frame,
	consumed: int,
	status: Ws_Decode_Status,
) {
	if len(buf) < 2 {return {}, 0, .Incomplete}
	b0, b1 := buf[0], buf[1]
	if b0 & 0x70 != 0 {return {}, 0, .Protocol_Error}
	fin := (b0 & 0x80) != 0
	opcode := Ws_Opcode(b0 & 0x0F)
	masked := (b1 & 0x80) != 0
	if require_mask && !masked {return {}, 0, .Protocol_Error}

	payload_len := u64(b1 & 0x7F)
	pos := 2
	if payload_len == 126 {
		if len(buf) < pos + 2 {return {}, 0, .Incomplete}
		payload_len = (u64(buf[pos]) << 8) | u64(buf[pos + 1])
		pos += 2
	} else if payload_len == 127 {
		if len(buf) < pos + 8 {return {}, 0, .Incomplete}
		payload_len = 0
		for i in 0 ..< 8 {
			payload_len = (payload_len << 8) | u64(buf[pos + i])
		}
		pos += 8
	}
	if payload_len > WS_MAX_FRAME_PAYLOAD {return {}, 0, .Protocol_Error}

	mask_key: [4]u8
	if masked {
		if len(buf) < pos + 4 {return {}, 0, .Incomplete}
		copy(mask_key[:], buf[pos:pos + 4])
		pos += 4
	}
	total := pos + int(payload_len)
	if len(buf) < total {return {}, 0, .Incomplete}

	payload := make([]u8, int(payload_len), allocator)
	copy(payload, buf[pos:total])
	if masked {
		for i in 0 ..< len(payload) {
			payload[i] ~= mask_key[i & 3]
		}
	}
	return Ws_Frame{fin = fin, opcode = opcode, payload = payload}, total, .Ok
}
