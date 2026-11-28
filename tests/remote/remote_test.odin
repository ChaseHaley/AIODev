package remote_test

import "aio:remote"
import "core:crypto/ecdh"
import "core:crypto/ecdsa"
import "core:encoding/json"
import "core:net"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import "cosmos:host"

@(test)
token_generation_and_persistence :: proc(t: ^testing.T) {
	t1, ok1 := remote.token_generate()
	defer delete(t1)
	testing.expect(t, ok1)
	testing.expect_value(t, len(t1), 43)

	t2, ok2 := remote.token_generate()
	defer delete(t2)
	testing.expect(t, ok2)
	testing.expect(t, t1 != t2)
	testing.expect(t, remote.token_match(t1, t1))
	testing.expect(t, !remote.token_match(t1, t2))
	testing.expect(t, !remote.token_match(t1, ""))
	testing.expect(t, !remote.token_match("", t1))

	tmp, tmp_err := os.temp_directory(context.temp_allocator)
	testing.expect_value(t, tmp_err, nil)
	dir, dir_err := filepath.join({tmp, "aiodev-remote-token-test"}, context.temp_allocator)
	testing.expect_value(t, dir_err, nil)
	_ = os.remove_all(dir)
	defer os.remove_all(dir)

	loaded1, ok3 := remote.token_load_or_create(dir)
	defer delete(loaded1)
	testing.expect(t, ok3)

	loaded2, ok4 := remote.token_load_or_create(dir)
	defer delete(loaded2)
	testing.expect(t, ok4)
	testing.expect_value(t, loaded1, loaded2)
}

@(test)
http_parsing_and_security_checks :: proc(t: ^testing.T) {
	raw := "POST /api/pane/7/send?scrollback=1 HTTP/1.1\r\n" +
		"Host: mypc.tail123.ts.net\r\n" +
		"Origin: https://mypc.tail123.ts.net\r\n" +
		"Cookie: other=1; aiodev_remote=secret123; z=2\r\n" +
		"X-Forwarded-Proto: https\r\n" +
		"Content-Length: 13\r\n\r\n" +
		`{"text":"hi"}`
	req, body_off, cl, ok := remote.http_parse_head(transmute([]u8)raw)
	defer remote.http_request_destroy(&req)
	testing.expect(t, ok)
	testing.expect_value(t, req.method, "POST")
	testing.expect_value(t, req.path, "/api/pane/7/send")
	testing.expect_value(t, req.query, "scrollback=1")
	testing.expect_value(t, cl, 13)
	testing.expect_value(t, raw[body_off:body_off + cl], `{"text":"hi"}`)
	testing.expect_value(t, remote.http_query_param(req.query, "scrollback"), "1")
	testing.expect_value(t, remote.http_auth_token(&req), "secret123")
	testing.expect(t, remote.http_origin_allowed(&req))
	testing.expect(t, remote.http_is_secure(&req))

	evil := "POST /api/pane/1/send HTTP/1.1\r\n" +
		"Host: 127.0.0.1:7777\r\n" +
		"Origin: https://evil.example\r\n\r\n"
	evil_req, _, _, evil_ok := remote.http_parse_head(transmute([]u8)evil)
	defer remote.http_request_destroy(&evil_req)
	testing.expect(t, evil_ok)
	testing.expect(t, !remote.http_origin_allowed(&evil_req))

	bearer := "GET /api/state HTTP/1.1\r\n" +
		"Host: 127.0.0.1:7777\r\n" +
		"Authorization: Bearer tok_abc\r\n\r\n"
	b_req, _, _, b_ok := remote.http_parse_head(transmute([]u8)bearer)
	defer remote.http_request_destroy(&b_req)
	testing.expect(t, b_ok)
	testing.expect_value(t, remote.http_auth_token(&b_req), "tok_abc")
}

@(test)
websocket_rfc6455_handshake_and_framing :: proc(t: ^testing.T) {
	accept, ok := remote.ws_accept_key("dGhlIHNhbXBsZSBub25jZQ==")
	defer delete(accept)
	testing.expect(t, ok)
	testing.expect_value(t, accept, "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")

	encoded := remote.ws_encode_frame(.Text, transmute([]u8)string("hello aiodev"))
	defer delete(encoded)
	frame, consumed, status := remote.ws_decode_frame(encoded, false)
	defer delete(frame.payload)
	testing.expect_value(t, status, remote.Ws_Decode_Status.Ok)
	testing.expect_value(t, consumed, len(encoded))
	testing.expect_value(t, frame.opcode, remote.Ws_Opcode.Text)
	testing.expect_value(t, string(frame.payload), "hello aiodev")

	masked := []u8{0x81, 0x85, 0x37, 0xfa, 0x21, 0x3d, 0x7f, 0x9f, 0x4d, 0x51, 0x58}
	m_frame, m_consumed, m_status := remote.ws_decode_frame(masked, true)
	defer delete(m_frame.payload)
	testing.expect_value(t, m_status, remote.Ws_Decode_Status.Ok)
	testing.expect_value(t, m_consumed, len(masked))
	testing.expect_value(t, string(m_frame.payload), "Hello")

	_, _, bad_status := remote.ws_decode_frame(encoded, true)
	testing.expect_value(t, bad_status, remote.Ws_Decode_Status.Protocol_Error)
}

@(test)
server_auth_pairing_and_api_round_trip :: proc(t: ^testing.T) {
	port := 17891
	token := "test-token-0123456789abcdef0123456789abcdef"
	srv, err := remote.server_create(port, token, host.Waker{})
	testing.expect_value(t, err, remote.Error.None)
	if srv == nil {return}
	defer remote.server_destroy(srv)

	home_resp := http_send(port, "GET / HTTP/1.1\r\nHost: 127.0.0.1:17891\r\n\r\n")
	defer delete(home_resp)
	testing.expect(t, strings.has_prefix(home_resp, "HTTP/1.1 200 OK"))
	testing.expect(t, strings.contains(home_resp, "Pair with AIODev"))

	unauth := http_send(port, "GET /api/state HTTP/1.1\r\nHost: 127.0.0.1:17891\r\n\r\n")
	defer delete(unauth)
	testing.expect(t, strings.has_prefix(unauth, "HTTP/1.1 401 Unauthorized"))

	xorig := http_send(
		port,
		"GET /api/state HTTP/1.1\r\nHost: 127.0.0.1:17891\r\nOrigin: https://evil.test\r\n\r\n",
	)
	defer delete(xorig)
	testing.expect(t, strings.has_prefix(xorig, "HTTP/1.1 403 Forbidden"))

	pair_req := strings.concatenate({"GET /?token=", token, " HTTP/1.1\r\nHost: 127.0.0.1:17891\r\n\r\n"})
	defer delete(pair_req)
	pair_resp := http_send(port, pair_req)
	defer delete(pair_resp)
	testing.expect(t, strings.has_prefix(pair_resp, "HTTP/1.1 302 Found"))
	testing.expect(t, strings.contains(pair_resp, "Set-Cookie: aiodev_remote="))
	testing.expect(t, strings.contains(pair_resp, "HttpOnly; SameSite=Strict"))

	sock, dial_err := net.dial_tcp(net.Endpoint{address = net.IP4_Loopback, port = port})
	testing.expect_value(t, dial_err, nil)
	if dial_err != nil {return}
	defer net.close(sock)
	api_req := strings.concatenate({
		"GET /api/state HTTP/1.1\r\nHost: 127.0.0.1:17891\r\nAuthorization: Bearer ",
		token,
		"\r\n\r\n",
	})
	defer delete(api_req)
	_, _ = net.send_tcp(sock, transmute([]u8)api_req)

	polled: ^remote.Api_Request
	for _ in 0 ..< 100 {
		polled = remote.server_poll_request(srv)
		if polled != nil {break}
		time.sleep(5 * time.Millisecond)
	}
	if testing.expect(t, polled != nil) {
		testing.expect_value(t, polled.path, "/api/state")
		remote.server_respond(
			srv,
			polled,
			200,
			"application/json",
			transmute([]u8)string(`{"ok":true,"test":42}`),
		)
	}

	reply := read_all_tcp(sock)
	defer delete(reply)
	testing.expect(t, strings.has_prefix(reply, "HTTP/1.1 200 OK"))
	testing.expect(t, strings.contains(reply, `{"ok":true,"test":42}`))
}

@(test)
web_push_rfc8291_appendix_a_vector :: proc(t: ^testing.T) {
	// Official RFC 8291 Section 5 (Appendix A) encryption test vector.
	ua_pub, ok1 := remote.base64url_decode(
		"BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcxaOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4",
		context.temp_allocator,
	)
	as_priv_bytes, ok2 := remote.base64url_decode(
		"yfWPiYE-n46HLnH0KqZOF1fJJU3MYrct3AELtAQ-oRw",
		context.temp_allocator,
	)
	auth_secret, ok3 := remote.base64url_decode(
		"BTBZMqHH6r4Tts7J_aSIgg",
		context.temp_allocator,
	)
	salt, ok4 := remote.base64url_decode(
		"DGv6ra1nlYgDCS1FRnbzlw",
		context.temp_allocator,
	)
	expected, ok5 := remote.base64url_decode(
		"DGv6ra1nlYgDCS1FRnbzlwAAEABBBP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A_yl95bQpu6cVPTpK4Mqgkf1CXztLVBSt2Ks3oZwbuwXPXLWyouBWLVWGNWQexSgSxsj_Qulcy4a-fN",
		context.temp_allocator,
	)
	testing.expect(t, ok1 && ok2 && ok3 && ok4 && ok5)

	as_priv: ecdh.Private_Key
	defer ecdh.private_key_clear(&as_priv)
	testing.expect(t, ecdh.private_key_set_bytes(&as_priv, .SECP256R1, as_priv_bytes))

	plaintext := "When I grow up, I want to be a watermelon"
	body, enc_ok := remote.push_encrypt_with_params(
		ua_pub,
		auth_secret,
		&as_priv,
		salt,
		4096,
		transmute([]u8)plaintext,
	)
	defer delete(body)
	testing.expect(t, enc_ok)
	testing.expect_value(t, len(body), len(expected))
	if len(body) == len(expected) {
		for i in 0 ..< len(expected) {
			if body[i] != expected[i] {
				testing.expect_value(t, body[i], expected[i])
				break
			}
		}
	}
}

@(test)
vapid_es256_jwt_signs_and_verifies :: proc(t: ^testing.T) {
	priv_b64, pub_b64, ok := remote.vapid_generate()
	defer delete(priv_b64)
	defer delete(pub_b64)
	testing.expect(t, ok)

	header, h_ok := remote.vapid_auth_header(
		priv_b64,
		pub_b64,
		"https://web.push.apple.com/QBSomeEndpoint",
		1900000000,
	)
	defer delete(header)
	testing.expect(t, h_ok)
	testing.expect(t, strings.has_prefix(header, "vapid t="))

	// Parse `vapid t=<h>.<p>.<s>, k=<pub>` and cryptographically verify the ES256 signature.
	after_t := header[len("vapid t="):]
	comma := strings.index(after_t, ", k=")
	testing.expect(t, comma > 0)
	jwt := after_t[:comma]
	key_part := after_t[comma + 4:]
	testing.expect_value(t, key_part, pub_b64)

	last_dot := strings.last_index_byte(jwt, '.')
	first_dot := strings.index_byte(jwt, '.')
	testing.expect(t, first_dot > 0 && last_dot > first_dot)
	claims_raw, c_ok := remote.base64url_decode(jwt[first_dot + 1:last_dot], context.temp_allocator)
	testing.expect(t, c_ok)
	testing.expect(t, strings.contains(string(claims_raw), `"aud":"https://web.push.apple.com"`))
	testing.expect(t, strings.contains(string(claims_raw), `"exp":1900000000`))
	// Apple's push service answers 403 BadJwtToken to a subject at localhost, so no push reaches an iPhone.
	Claims :: struct {
		sub: string,
	}
	claims: Claims
	testing.expect_value(t, json.unmarshal(claims_raw, &claims, allocator = context.temp_allocator), nil)
	testing.expectf(
		t,
		(strings.has_prefix(claims.sub, "https://") || strings.has_prefix(claims.sub, "mailto:")) &&
		!strings.contains(claims.sub, "localhost"),
		"VAPID subject %q is not a contact Apple accepts",
		claims.sub,
	)
	signing_input := jwt[:last_dot]
	sig_b64 := jwt[last_dot + 1:]
	sig, sig_ok := remote.base64url_decode(sig_b64, context.temp_allocator)
	pub_raw, pub_ok := remote.base64url_decode(pub_b64, context.temp_allocator)
	testing.expect(t, sig_ok && pub_ok)

	pub_key: ecdsa.Public_Key
	testing.expect(t, ecdsa.public_key_set_bytes(&pub_key, .SECP256R1, pub_raw))
	testing.expect(t, ecdsa.verify_raw(&pub_key, .SHA256, transmute([]u8)signing_input, sig))
}

@(test)
push_worker_delivers_over_http_and_prunes_410 :: proc(t: ^testing.T) {
	Mock_Push :: struct {
		listener: net.TCP_Socket,
		mutex:    sync.Mutex,
		received: [4096]u8,
		rec_len:  int,
		status:   int,
		done:     bool,
	}
	port := 17892
	listener, lerr := net.listen_tcp({net.IP4_Loopback, port}, backlog = 4)
	testing.expect_value(t, lerr, nil)
	if lerr != nil {return}
	defer net.close(listener)

	mock := Mock_Push{listener = listener, status = 410}
	srv_thread := thread.create(proc(th: ^thread.Thread) {
		m := cast(^Mock_Push)th.data
		sock, _, err := net.accept_tcp(m.listener)
		if err != nil {return}
		defer net.close(sock)
		_ = net.set_option(sock, .Receive_Timeout, 2 * time.Second)
		buf: [4096]u8
		n, rerr := net.recv_tcp(sock, buf[:])
		if rerr == nil && n > 0 {
			sync.mutex_lock(&m.mutex)
			m.rec_len = copy(m.received[:], buf[:n])
			m.done = true
			sync.mutex_unlock(&m.mutex)
		}
		resp := "HTTP/1.1 410 Gone\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
		_, _ = net.send_tcp(sock, transmute([]u8)resp)
	})
	srv_thread.data = &mock
	thread.start(srv_thread)
	defer {
		net.close(listener)
		thread.join(srv_thread)
		thread.destroy(srv_thread)
	}

	tmp, tmp_err := os.temp_directory(context.temp_allocator)
	testing.expect_value(t, tmp_err, nil)
	dir, _ := filepath.join({tmp, "aiodev-remote-push-test"}, context.temp_allocator)
	_ = os.remove_all(dir)
	defer os.remove_all(dir)

	pw, ok := remote.push_worker_create(dir)
	testing.expect(t, ok)
	if pw == nil {return}
	defer remote.push_worker_destroy(pw)

	// Generate valid receiver keys.
	_, ua_pub_b64, k_ok := remote.vapid_generate(context.temp_allocator)
	testing.expect(t, k_ok)
	sub := remote.Push_Subscription {
		endpoint = "http://127.0.0.1:17892/push/sub1",
		p256dh   = ua_pub_b64,
		auth     = "BTBZMqHH6r4Tts7J_aSIgg",
	}
	testing.expect(t, remote.push_worker_subscribe(pw, sub))
	remote.push_worker_send(pw, `{"title":"Claude: Blocked","body":"Needs approval","pane":1}`, true)

	for _ in 0 ..< 200 {
		sync.mutex_lock(&mock.mutex)
		done := mock.done
		sync.mutex_unlock(&mock.mutex)
		if done {break}
		time.sleep(10 * time.Millisecond)
	}
	// Give worker a moment to process 410 and prune persisted store.
	time.sleep(80 * time.Millisecond)

	sync.mutex_lock(&mock.mutex)
	got := string(mock.received[:mock.rec_len])
	sync.mutex_unlock(&mock.mutex)
	testing.expect(t, strings.has_prefix(got, "POST /push/sub1 HTTP/1.1"))
	testing.expect(t, strings.contains(got, "Content-Encoding: aes128gcm"))
	testing.expect(t, strings.contains(got, "Authorization: vapid t="))
	testing.expect(t, strings.contains(got, "Urgency: high"))

	// Reload store from disk and verify 410 subscription was pruned.
	reloaded, r_ok := remote.push_store_load_or_create(dir)
	defer remote.push_store_destroy(&reloaded)
	testing.expect(t, r_ok)
	testing.expect_value(t, len(reloaded.subscriptions), 0)
}

@(private)
TEST_PNG :: "\x89PNG\r\n\x1a\n" + "not really pixels"

@(test)
upload_limits_and_image_signatures :: proc(t: ^testing.T) {
	testing.expect_value(t, remote.http_body_limit("POST", remote.UPLOAD_PATH), remote.MAX_UPLOAD_BYTES)
	testing.expect_value(t, remote.http_body_limit("POST", "/api/pane/1/send"), remote.MAX_BODY_BYTES)
	testing.expect_value(t, remote.http_body_limit("GET", remote.UPLOAD_PATH), remote.MAX_BODY_BYTES)

	testing.expect_value(t, remote.image_extension(transmute([]u8)string(TEST_PNG)), "png")
	testing.expect_value(t, remote.image_extension([]u8{0xff, 0xd8, 0xff, 0xe0, 0, 0x10}), "jpg")
	testing.expect_value(t, remote.image_extension(transmute([]u8)string("GIF89a....")), "gif")
	testing.expect_value(t, remote.image_extension(transmute([]u8)string("RIFF\x10\x00\x00\x00WEBPVP8 ")), "webp")
	testing.expect_value(t, remote.image_extension(transmute([]u8)string("RIFF\x10\x00\x00\x00WAVEfmt ")), "")
	testing.expect_value(t, remote.image_extension(transmute([]u8)string("<svg></svg>")), "")
	testing.expect_value(t, remote.image_extension(nil), "")
}

@(test)
upload_save_names_files_and_prunes_old_uploads :: proc(t: ^testing.T) {
	tmp, tmp_err := os.temp_directory(context.temp_allocator)
	testing.expect_value(t, tmp_err, nil)
	dir, _ := filepath.join({tmp, "aiodev-remote-upload-save-test"}, context.temp_allocator)
	_ = os.remove_all(dir)
	defer os.remove_all(dir)

	png := transmute([]u8)string(TEST_PNG)
	now := time.now()
	first, first_err := remote.upload_save(dir, png, 1, now, context.temp_allocator)
	testing.expect_value(t, first_err, remote.Upload_Error.None)
	testing.expect_value(t, filepath.dir(first), dir)
	testing.expect(t, strings.has_prefix(filepath.base(first), "aiodev-"))
	testing.expect(t, strings.has_suffix(first, "-1.png"))
	saved, read_err := os.read_entire_file(first, context.temp_allocator)
	testing.expect_value(t, read_err, nil)
	testing.expect_value(t, string(saved), TEST_PNG)

	_, text_err := remote.upload_save(dir, transmute([]u8)string("plain text"), 2, now, context.temp_allocator)
	testing.expect_value(t, text_err, remote.Upload_Error.Not_Image)

	// Another program's file in the folder is never removed.
	notes, _ := filepath.join({dir, "notes.txt"}, context.temp_allocator)
	testing.expect_value(t, os.write_entire_file(notes, "keep"), nil)
	later := time.time_add(now, remote.UPLOAD_KEEP + time.Hour)
	second, second_err := remote.upload_save(dir, png, 3, later, context.temp_allocator)
	testing.expect_value(t, second_err, remote.Upload_Error.None)
	testing.expect(t, !os.exists(first))
	testing.expect(t, os.exists(second))
	testing.expect(t, os.exists(notes))
}

@(test)
server_accepts_image_uploads_within_limits :: proc(t: ^testing.T) {
	port := 17893
	token := "upload-token-0123456789abcdef0123456789abcdef"
	tmp, tmp_err := os.temp_directory(context.temp_allocator)
	testing.expect_value(t, tmp_err, nil)
	dir, _ := filepath.join({tmp, "aiodev-remote-upload-server-test"}, context.temp_allocator)
	_ = os.remove_all(dir)
	defer os.remove_all(dir)
	srv, err := remote.server_create(port, token, host.Waker{}, dir)
	testing.expect_value(t, err, remote.Error.None)
	if srv == nil {return}
	defer remote.server_destroy(srv)

	png_upload := strings.concatenate(
		{upload_head(remote.UPLOAD_PATH, token, len(TEST_PNG)), TEST_PNG},
		context.temp_allocator,
	)
	ok_resp := http_send(port, png_upload)
	defer delete(ok_resp)
	testing.expect(t, strings.has_prefix(ok_resp, "HTTP/1.1 200 OK"))
	Reply :: struct {
		ok:   bool,
		path: string,
	}
	reply: Reply
	body_at := strings.index(ok_resp, "\r\n\r\n")
	if testing.expect(t, body_at > 0) {
		testing.expect_value(
			t,
			json.unmarshal_string(ok_resp[body_at + 4:], &reply, allocator = context.temp_allocator),
			nil,
		)
	}
	testing.expect(t, reply.ok)
	testing.expect_value(t, filepath.dir(reply.path), dir)
	saved, read_err := os.read_entire_file(reply.path, context.temp_allocator)
	testing.expect_value(t, read_err, nil)
	testing.expect_value(t, string(saved), TEST_PNG)

	text_upload := strings.concatenate({upload_head(remote.UPLOAD_PATH, token, 5), "hello"}, context.temp_allocator)
	text_resp := http_send(port, text_upload)
	defer delete(text_resp)
	testing.expect(t, strings.has_prefix(text_resp, "HTTP/1.1 415 Unsupported Media Type"))

	// Large bodies are refused from their headers alone, before any of the body arrives.
	big := remote.MAX_BODY_BYTES + 1
	unauth := http_send(port, upload_head(remote.UPLOAD_PATH, "", big))
	defer delete(unauth)
	testing.expect(t, strings.has_prefix(unauth, "HTTP/1.1 401 Unauthorized"))
	too_big := http_send(port, upload_head(remote.UPLOAD_PATH, token, remote.MAX_UPLOAD_BYTES + 1))
	defer delete(too_big)
	testing.expect(t, strings.has_prefix(too_big, "HTTP/1.1 413 Payload Too Large"))
	not_upload := http_send(port, upload_head("/api/pane/1/send", token, big))
	defer delete(not_upload)
	testing.expect(t, strings.has_prefix(not_upload, "HTTP/1.1 413 Payload Too Large"))
}

// The head of a POST to the upload test server, with a Bearer token unless `token` is empty.
@(private)
upload_head :: proc(path, token: string, length: int) -> string {
	auth := ""
	if token != "" {
		auth = strings.concatenate({"Authorization: Bearer ", token, "\r\n"}, context.temp_allocator)
	}
	digits: [24]u8
	return strings.concatenate(
		{
			"POST ",
			path,
			" HTTP/1.1\r\nHost: 127.0.0.1:17893\r\n",
			auth,
			"Content-Length: ",
			strconv.write_int(digits[:], i64(length), 10),
			"\r\n\r\n",
		},
		context.temp_allocator,
	)
}

@(test)
tap_plan_moves_and_selects_list_items :: proc(t: ^testing.T) {
	Case :: struct {
		name:   string,
		lines:  []string,
		cursor: int,
		tapped: int,
		want:   remote.Tap_Plan,
	}
	prompt := []string {
		" Do you want to proceed?",
		" ❯ 1. Yes",
		"   2. Yes, and don't ask again",
		"   3. No",
		"",
		" Esc",
	}
	two_line := []string{"❯ 1. alpha", "     2h ago", "  2. beta", "     3h ago", "  3. gamma"}
	radio := []string{"● 1. Allow once", "○ 2. Allow always", "○ 3. Deny"}
	framed := []string{"╭──────╮", "│ ❯ a  │", "│   b  │", "╰──────╯"}
	cases := []Case {
		{"tap below the selection moves down", prompt, -1, 3, {action = .Move, steps = 2}},
		{"tap the selection chooses it", prompt, -1, 1, {action = .Select}},
		{"tap the question does nothing", prompt, -1, 0, {}},
		{"tap past a blank row does nothing", prompt, -1, 5, {}},
		{"continuation rows belong to their item", two_line, -1, 3, {action = .Move, steps = 1}},
		{"tap two items down", two_line, -1, 4, {action = .Move, steps = 2}},
		{"tap the selected item's second row", two_line, -1, 1, {action = .Select}},
		{"radio lists move", radio, -1, 2, {action = .Move, steps = 2}},
		{"a lone bullet is not a list", []string{"● Bash(ls)", "  ⎿ done"}, -1, 1, {}},
		{"framed lists move", framed, -1, 2, {action = .Move, steps = 1}},
		{"the frame's edge does nothing", framed, -1, 3, {}},
		{"a list holding the cursor is an input line", []string{"❯ ls", "a.txt", "❯ "}, 2, 1, {}},
		{"two pointers are ambiguous", []string{"❯ a", "❯ b"}, -1, 1, {}},
		{"moving up", []string{"  1. a", "  2. b", "› 3. c"}, -1, 0, {action = .Move, steps = -2}},
		{"no pointer, no plan", []string{"hello", "world"}, -1, 1, {}},
	}
	for c in cases {
		got := remote.tap_plan(tap_rows(c.lines, c.cursor), c.tapped)
		testing.expectf(t, got == c.want, "%s: got %v, want %v", c.name, got, c.want)
	}

	highlighted := tap_rows([]string{"  alpha", "  beta", "  gamma"}, -1)
	highlighted[0].highlight = true
	testing.expect_value(t, remote.tap_plan(highlighted, 2), remote.Tap_Plan{action = .Move, steps = 2})
	highlighted[1].highlight = true
	testing.expect_value(t, remote.tap_plan(highlighted, 2), remote.Tap_Plan{})
}

// Rows of one cell per code point, with the cursor on row `cursor` (-1 for none).
@(private)
tap_rows :: proc(lines: []string, cursor: int) -> []remote.Tap_Row {
	rows := make([]remote.Tap_Row, len(lines), context.temp_allocator)
	for line, i in lines {
		cells := make([dynamic]string, context.temp_allocator)
		for _, at in line {
			size := 1
			for at + size < len(line) && line[at + size] & 0xC0 == 0x80 {size += 1}
			append(&cells, line[at:at + size])
		}
		rows[i] = {cells = cells[:], cursor = i == cursor}
	}
	return rows
}

@(private)
http_send :: proc(port: int, payload: string) -> string {
	sock, err := net.dial_tcp(net.Endpoint{address = net.IP4_Loopback, port = port})
	if err != nil {return ""}
	defer net.close(sock)
	_, _ = net.send_tcp(sock, transmute([]u8)payload)
	return read_all_tcp(sock)
}

@(private)
read_all_tcp :: proc(sock: net.TCP_Socket) -> string {
	_ = net.set_option(sock, .Receive_Timeout, 2 * time.Second)
	out := make([dynamic]u8)
	buf: [2048]u8
	for {
		n, err := net.recv_tcp(sock, buf[:])
		if err != nil || n <= 0 {break}
		append(&out, ..buf[:n])
	}
	return string(out[:])
}
