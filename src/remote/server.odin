package remote

import "base:runtime"
import "core:encoding/json"
import "core:log"
import "core:net"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import "cosmos:host"

// Loopback HTTP/1.1 + WebSocket server (D-113). Static PWA assets and auth checks run on
// worker threads; authenticated API requests queue for the AIODev main loop via host.Waker.

MAX_WS_CLIENTS :: 8
MAX_WS_QUEUE :: 64
MAX_PENDING_REQUESTS :: 16
REQUEST_TIMEOUT_MS :: 5000
HTTP_READ_TIMEOUT_MS :: 5000

Error :: enum {
	None,
	Invalid_Port,
	Bind_Failed,
	Out_Of_Memory,
	Thread_Failed,
}

// One authenticated HTTP API request awaiting the AIODev main loop.
Api_Request :: struct {
	id:      u64,
	method:  string,
	path:    string,
	query:   string,
	body:    string,
	// Main loop fills response and signals done.
	done:    bool,
	status:  int,
	ctype:   string,
	reply:   []u8,
	cond:    sync.Cond,
	mutex:   sync.Mutex,
}

// A connected WebSocket client with its own outbound frame queue and optional watched pane id.
Ws_Client :: struct {
	active:       bool,
	id:           u64,
	socket:       net.TCP_Socket,
	watched_pane: u32,
	// Outbound text payloads pushed from the main loop; drained by a dedicated writer or poll.
	mutex:        sync.Mutex,
	queue:        [MAX_WS_QUEUE][]u8,
	head, count:  int,
	closed:       bool,
}

Server :: struct {
	allocator:     runtime.Allocator,
	wake:          host.Waker,
	port:          int,
	listener:      net.TCP_Socket,
	accept_thread: ^thread.Thread,
	stopping:      bool,
	// Folder phone uploads are saved to; empty refuses uploads. Set once at creation.
	upload_dir:    string,
	upload_seq:    u64,
	// Guarded by token_mutex so rotation applies immediately without restarting sockets.
	token_mutex:   sync.Mutex,
	token:         string,
	// Guarded by req_mutex: pending API calls waiting for app_tick to answer.
	req_mutex:     sync.Mutex,
	next_id:       u64,
	pending:       [MAX_PENDING_REQUESTS]^Api_Request,
	// Guarded by ws_mutex: connected WebSocket clients.
	ws_mutex:      sync.Mutex,
	ws_clients:    [MAX_WS_CLIENTS]Ws_Client,
	// Active client worker threads count for clean shutdown.
	active_mutex:  sync.Mutex,
	active_cond:   sync.Cond,
	active_count:  int,
}

@(private, rodata)
ASSET_INDEX_HTML := #load("web/index.html")
@(private, rodata)
ASSET_APP_CSS := #load("web/app.css")
@(private, rodata)
ASSET_APP_JS := #load("web/app.js")
@(private, rodata)
ASSET_MANIFEST := #load("web/manifest.webmanifest")
@(private, rodata)
ASSET_SW_JS := #load("web/sw.js")
@(private, rodata)
ASSET_ICON_SVG := #load("../../assets/aiodev.svg")
@(private, rodata)
ASSET_ICON_PNG := #load("../../assets/aiodev-notification.png")

// Serves on 127.0.0.1:`port`, saving uploaded images to `upload_dir` (none when empty).
@(require_results)
server_create :: proc(
	port: int,
	token: string,
	wake: host.Waker,
	upload_dir := "",
	allocator := context.allocator,
) -> (
	^Server,
	Error,
) {
	if port < 1 || port > 65535 {return nil, .Invalid_Port}
	ep := net.Endpoint{address = net.IP4_Loopback, port = port}
	listener, listen_err := net.listen_tcp(ep, backlog = 16)
	if listen_err != nil {
		log.errorf("remote: listen 127.0.0.1:%d failed: %v", port, listen_err)
		return nil, .Bind_Failed
	}
	s, alloc_err := new(Server, allocator)
	if alloc_err != nil {
		net.close(listener)
		return nil, .Out_Of_Memory
	}
	s.allocator = allocator
	s.wake = wake
	s.port = port
	s.listener = listener
	s.token = strings.clone(token, allocator)
	s.upload_dir = strings.clone(upload_dir, allocator)
	t := thread.create(accept_loop)
	if t == nil {
		net.close(listener)
		delete(s.token, allocator)
		delete(s.upload_dir, allocator)
		free(s, allocator)
		return nil, .Thread_Failed
	}
	t.data = s
	s.accept_thread = t
	thread.start(t)
	return s, .None
}

server_destroy :: proc(s: ^Server) {
	if s == nil {return}
	sync.atomic_store(&s.stopping, true)
	net.close(s.listener)
	// Disconnect all active WebSockets so their reader loops exit immediately.
	sync.mutex_lock(&s.ws_mutex)
	for &c in s.ws_clients {
		if !c.active {continue}
		sync.mutex_lock(&c.mutex)
		c.closed = true
		sync.mutex_unlock(&c.mutex)
		net.close(c.socket)
	}
	sync.mutex_unlock(&s.ws_mutex)
	// Wake any API requests still waiting on the main loop.
	sync.mutex_lock(&s.req_mutex)
	for &slot in s.pending {
		req := slot
		if req == nil {continue}
		slot = nil
		sync.mutex_lock(&req.mutex)
		req.status = 503
		req.ctype = "application/json"
		req.reply = transmute([]u8)strings.clone(
			`{"ok":false,"error":"shutting down"}`,
			runtime.heap_allocator(),
		)
		req.done = true
		sync.cond_signal(&req.cond)
		sync.mutex_unlock(&req.mutex)
	}
	sync.mutex_unlock(&s.req_mutex)
	if s.accept_thread != nil {
		thread.join(s.accept_thread)
		thread.destroy(s.accept_thread)
	}
	// Wait briefly for in-flight client threads to unwind.
	sync.mutex_lock(&s.active_mutex)
	for s.active_count > 0 {
		sync.cond_wait(&s.active_cond, &s.active_mutex)
	}
	sync.mutex_unlock(&s.active_mutex)
	delete(s.token, s.allocator)
	delete(s.upload_dir, s.allocator)
	free(s, s.allocator)
}

// Replaces the pairing token and drops every existing WebSocket session.
server_set_token :: proc(s: ^Server, token: string) {
	if s == nil {return}
	sync.mutex_lock(&s.token_mutex)
	delete(s.token, s.allocator)
	s.token = strings.clone(token, s.allocator)
	sync.mutex_unlock(&s.token_mutex)
	sync.mutex_lock(&s.ws_mutex)
	for &c in s.ws_clients {
		if !c.active {continue}
		sync.mutex_lock(&c.mutex)
		c.closed = true
		sync.mutex_unlock(&c.mutex)
		net.close(c.socket)
	}
	sync.mutex_unlock(&s.ws_mutex)
}

// Polls one pending API request for the main loop to answer. Returns nil when none wait.
@(require_results)
server_poll_request :: proc(s: ^Server) -> ^Api_Request {
	if s == nil {return nil}
	sync.mutex_lock(&s.req_mutex)
	defer sync.mutex_unlock(&s.req_mutex)
	for &slot in s.pending {
		if slot != nil {
			req := slot
			slot = nil
			return req
		}
	}
	return nil
}

// Completes a polled API request and wakes its waiting HTTP thread. Copies `body`.
server_respond :: proc(s: ^Server, req: ^Api_Request, status: int, content_type: string, body: []u8) {
	if s == nil || req == nil {return}
	copied := make([]u8, len(body), runtime.heap_allocator())
	copy(copied, body)
	sync.mutex_lock(&req.mutex)
	req.status = status
	req.ctype = content_type
	req.reply = copied
	req.done = true
	sync.cond_signal(&req.cond)
	sync.mutex_unlock(&req.mutex)
}

// Number of currently connected WebSocket clients.
@(require_results)
server_ws_count :: proc(s: ^Server) -> int {
	if s == nil {return 0}
	sync.mutex_lock(&s.ws_mutex)
	defer sync.mutex_unlock(&s.ws_mutex)
	count := 0
	for &c in s.ws_clients {
		if c.active {count += 1}
	}
	return count
}

// Collects distinct pane IDs currently watched by connected WebSocket clients into `out`.
server_watched_panes :: proc(s: ^Server, out: ^[dynamic]u32) {
	if s == nil {return}
	sync.mutex_lock(&s.ws_mutex)
	defer sync.mutex_unlock(&s.ws_mutex)
	for &c in s.ws_clients {
		if !c.active || c.watched_pane == 0 {continue}
		dup := false
		for existing in out^ {
			if existing == c.watched_pane {dup = true; break}
		}
		if !dup {append(out, c.watched_pane)}
	}
}

// Broadcasts a JSON text frame to all WebSocket clients (when `pane == 0`) or only clients
// watching `pane`. Never blocks the main loop.
server_ws_broadcast :: proc(s: ^Server, text: string, pane: u32 = 0) {
	if s == nil || text == "" {return}
	frame := ws_encode_frame(.Text, transmute([]u8)text, context.temp_allocator)
	sync.mutex_lock(&s.ws_mutex)
	defer sync.mutex_unlock(&s.ws_mutex)
	for &c in s.ws_clients {
		if !c.active {continue}
		if pane != 0 && c.watched_pane != pane {continue}
		ws_client_enqueue(s, &c, frame)
	}
}

@(private)
ws_client_enqueue :: proc(s: ^Server, c: ^Ws_Client, frame: []u8) {
	_ = s
	heap := runtime.heap_allocator()
	sync.mutex_lock(&c.mutex)
	defer sync.mutex_unlock(&c.mutex)
	if c.closed {return}
	if c.count >= MAX_WS_QUEUE {
		// Slow client: drop oldest queued frame so live updates keep flowing.
		delete(c.queue[c.head], heap)
		c.queue[c.head] = nil
		c.head = (c.head + 1) % MAX_WS_QUEUE
		c.count -= 1
	}
	copied := make([]u8, len(frame), heap)
	copy(copied, frame)
	tail := (c.head + c.count) % MAX_WS_QUEUE
	c.queue[tail] = copied
	c.count += 1
}

@(private)
Client_Task :: struct {
	server: ^Server,
	socket: net.TCP_Socket,
}

@(private)
accept_loop :: proc(t: ^thread.Thread) {
	s := cast(^Server)t.data
	heap := runtime.heap_allocator()
	for !sync.atomic_load(&s.stopping) {
		client_sock, _, err := net.accept_tcp(s.listener)
		if err != nil {
			if sync.atomic_load(&s.stopping) {break}
			time.sleep(20 * time.Millisecond)
			continue
		}
		task, alloc_err := new(Client_Task, heap)
		if alloc_err != nil {
			net.close(client_sock)
			continue
		}
		task.server = s
		task.socket = client_sock
		sync.mutex_lock(&s.active_mutex)
		s.active_count += 1
		sync.mutex_unlock(&s.active_mutex)
		worker := thread.create(client_thread)
		if worker == nil {
			sync.mutex_lock(&s.active_mutex)
			s.active_count -= 1
			sync.cond_signal(&s.active_cond)
			sync.mutex_unlock(&s.active_mutex)
			net.close(client_sock)
			free(task, heap)
			continue
		}
		worker.data = task
		worker.flags += {.Self_Cleanup}
		thread.start(worker)
	}
}

@(private)
client_thread :: proc(t: ^thread.Thread) {
	heap := runtime.heap_allocator()
	task := cast(^Client_Task)t.data
	s := task.server
	sock := task.socket
	free(task, heap)
	defer {
		net.close(sock)
		sync.mutex_lock(&s.active_mutex)
		s.active_count -= 1
		sync.cond_signal(&s.active_cond)
		sync.mutex_unlock(&s.active_mutex)
		free_all(context.temp_allocator)
	}
	_ = net.set_option(sock, .Receive_Timeout, time.Duration(HTTP_READ_TIMEOUT_MS) * time.Millisecond)
	_ = net.set_option(sock, .Send_Timeout, time.Duration(HTTP_READ_TIMEOUT_MS) * time.Millisecond)
	_ = net.set_option(sock, .TCP_Nodelay, true)

	buf := make([dynamic]u8, 0, 4096, heap)
	defer delete(buf)
	chunk: [4096]u8
	req: Http_Request
	defer http_request_destroy(&req)
	body_offset, content_length := 0, 0
	parsed := false

	for !sync.atomic_load(&s.stopping) {
		n, err := net.recv_tcp(sock, chunk[:])
		if err != nil || n <= 0 {return}
		append(&buf, ..chunk[:n])
		if !parsed {
			if len(buf) > MAX_HEADER_BYTES {
				send_error(sock, 413, "headers too large")
				return
			}
			r, off, cl, ok := http_parse_head(buf[:], heap)
			if ok {
				req, body_offset, content_length, parsed = r, off, cl, true
				if content_length > http_body_limit(req.method, req.path) {
					send_error(sock, 413, "body too large")
					return
				}
				// Reading a large upload waits until the request shows it may send one.
				if content_length > MAX_BODY_BYTES {
					if !http_origin_allowed(&req) {
						send_error(sock, 403, "origin not allowed")
						return
					}
					if !server_token_check(s, http_auth_token(&req)) {
						send_json_error(sock, 401, "unauthorized")
						return
					}
					reserve(&buf, body_offset + content_length)
				}
			} else if strings.contains(string(buf[:]), "\r\n\r\n") {
				send_error(sock, 400, "malformed request")
				return
			}
		}
		if parsed && len(buf) >= body_offset + content_length {
			break
		}
	}
	if !parsed {return}
	if content_length > 0 {
		req.body = strings.clone(string(buf[body_offset:body_offset + content_length]), heap)
	}
	handle_http_request(s, sock, &req)
}

@(private)
server_token_check :: proc(s: ^Server, candidate: string) -> bool {
	sync.mutex_lock(&s.token_mutex)
	defer sync.mutex_unlock(&s.token_mutex)
	return token_match(s.token, candidate)
}

@(private)
handle_http_request :: proc(s: ^Server, sock: net.TCP_Socket, req: ^Http_Request) {
	if !http_origin_allowed(req) {
		send_error(sock, 403, "origin not allowed")
		return
	}

	// One-tap pairing link: GET /?token=<token> sets the HttpOnly session cookie and redirects to /.
	if req.method == "GET" && req.path == "/" {
		if qtok := http_query_param(req.query, "token"); qtok != "" {
			if server_token_check(s, qtok) {
				cookie := http_session_cookie_header(qtok, http_is_secure(req), context.temp_allocator)
				extra := strings.concatenate({cookie, "Location: /\r\n"}, context.temp_allocator)
				resp := http_format_response(
					{status = 302, content_type = "text/plain", extra_header = extra},
					context.temp_allocator,
				)
				_, _ = net.send_tcp(sock, resp)
				return
			}
		}
	}

	// Token sign-in endpoint for the PWA lock screen: POST /api/pair {"token":"..."}
	if req.method == "POST" && req.path == "/api/pair" {
		handle_pair(s, sock, req)
		return
	}

	// Public static PWA assets (contain zero private workspace data; needed for Home Screen install).
	if req.method == "GET" {
		if asset, ctype, found := static_asset(req.path); found {
			cache := "Cache-Control: no-cache\r\n"
			resp := http_format_response(
				{status = 200, content_type = ctype, body = asset, extra_header = cache},
				context.temp_allocator,
			)
			_, _ = net.send_tcp(sock, resp)
			return
		}
	}

	// Everything else (/ws and /api/*) requires a valid pairing token cookie or Bearer header.
	if !server_token_check(s, http_auth_token(req)) {
		send_json_error(sock, 401, "unauthorized")
		return
	}

	if req.path == "/ws" && http_is_websocket_upgrade(req) {
		handle_websocket(s, sock, req)
		return
	}

	if req.method == "POST" && req.path == UPLOAD_PATH {
		handle_upload(s, sock, req)
		return
	}

	if !strings.has_prefix(req.path, "/api/") {
		send_error(sock, 404, "not found")
		return
	}

	// Hand authenticated /api/* request to the AIODev main loop and wait for reply.
	api_req := Api_Request {
		method = req.method,
		path   = req.path,
		query  = req.query,
		body   = req.body,
	}
	queued := false
	sync.mutex_lock(&s.req_mutex)
	for &slot in s.pending {
		if slot == nil {
			s.next_id += 1
			api_req.id = s.next_id
			slot = &api_req
			queued = true
			break
		}
	}
	sync.mutex_unlock(&s.req_mutex)
	if !queued {
		send_json_error(sock, 503, "server busy")
		return
	}
	host.wake(s.wake)

	sync.mutex_lock(&api_req.mutex)
	timed_out := false
	if !api_req.done {
		if !sync.cond_wait_with_timeout(
			&api_req.cond,
			&api_req.mutex,
			time.Duration(REQUEST_TIMEOUT_MS) * time.Millisecond,
		) && !api_req.done {
			timed_out = true
		}
	}
	sync.mutex_unlock(&api_req.mutex)

	if timed_out {
		// Remove from pending slot if the main loop never picked it up.
		sync.mutex_lock(&s.req_mutex)
		for &slot in s.pending {
			if slot == &api_req {slot = nil; break}
		}
		sync.mutex_unlock(&s.req_mutex)
		send_json_error(sock, 504, "request timed out")
		return
	}
	defer delete(api_req.reply, runtime.heap_allocator())
	resp := http_format_response(
		{
			status = api_req.status,
			content_type = api_req.ctype,
			body = api_req.reply,
			extra_header = "Cache-Control: no-store\r\n",
		},
		context.temp_allocator,
	)
	_, _ = net.send_tcp(sock, resp)
}

@(private)
handle_pair :: proc(s: ^Server, sock: net.TCP_Socket, req: ^Http_Request) {
	// Extract `"token":"..."` without pulling full JSON overhead on unauthenticated requests.
	tok := extract_json_string(req.body, "token")
	if !server_token_check(s, tok) {
		send_json_error(sock, 401, "invalid pairing token")
		return
	}
	cookie := http_session_cookie_header(tok, http_is_secure(req), context.temp_allocator)
	resp := http_format_response(
		{
			status = 200,
			content_type = "application/json",
			body = transmute([]u8)string(`{"ok":true}`),
			extra_header = cookie,
		},
		context.temp_allocator,
	)
	_, _ = net.send_tcp(sock, resp)
}

// Saves an uploaded image on this worker thread, off the main loop, and replies with its path.
@(private)
handle_upload :: proc(s: ^Server, sock: net.TCP_Socket, req: ^Http_Request) {
	if s.upload_dir == "" {
		send_json_error(sock, 503, "uploads are unavailable")
		return
	}
	seq := sync.atomic_add(&s.upload_seq, 1) + 1
	body := transmute([]u8)req.body
	path, err := upload_save(s.upload_dir, body, seq, time.now(), context.temp_allocator)
	switch err {
	case .None:
	case .Not_Image:
		send_json_error(sock, 415, "only PNG, JPEG, GIF and WebP images can be attached")
		return
	case .Write_Failed:
		log.errorf("remote: saving an upload in %s failed", s.upload_dir)
		send_json_error(sock, 500, "could not save the image")
		return
	}
	Upload_Reply :: struct {
		ok:   bool   `json:"ok"`,
		path: string `json:"path"`,
	}
	reply, marshal_err := json.marshal(Upload_Reply{ok = true, path = path}, {}, context.temp_allocator)
	if marshal_err != nil {
		send_json_error(sock, 500, "could not save the image")
		return
	}
	resp := http_format_response(
		{
			status = 200,
			content_type = "application/json",
			body = reply,
			extra_header = "Cache-Control: no-store\r\n",
		},
		context.temp_allocator,
	)
	_, _ = net.send_tcp(sock, resp)
}

@(private)
handle_websocket :: proc(s: ^Server, sock: net.TCP_Socket, req: ^Http_Request) {
	key := http_header(req, "Sec-WebSocket-Key")
	handshake, ok := ws_handshake_response(key, context.temp_allocator)
	if !ok {
		send_error(sock, 400, "invalid websocket key")
		return
	}

	slot_idx := -1
	sync.mutex_lock(&s.ws_mutex)
	for &c, i in s.ws_clients {
		if !c.active {
			c.active = true
			c.socket = sock
			c.watched_pane = 0
			c.head, c.count = 0, 0
			c.closed = false
			slot_idx = i
			break
		}
	}
	sync.mutex_unlock(&s.ws_mutex)
	if slot_idx < 0 {
		send_json_error(sock, 503, "too many websocket clients")
		return
	}

	if _, err := net.send_tcp(sock, handshake); err != nil {
		ws_client_release(s, slot_idx)
		return
	}

	// Short receive timeout lets one thread interleave inbound frames and outbound broadcasts cleanly.
	_ = net.set_option(sock, .Receive_Timeout, 50 * time.Millisecond)
	client := &s.ws_clients[slot_idx]
	in_buf := make([dynamic]u8, 0, 1024, runtime.heap_allocator())
	defer delete(in_buf)
	defer ws_client_release(s, slot_idx)
	chunk: [1024]u8

	for !sync.atomic_load(&s.stopping) {
		if !ws_client_flush(s, client) {break}
		n, err := net.recv_tcp(sock, chunk[:])
		if err != nil {
			if err == .Timeout || err == .Would_Block {continue}
			break
		}
		if n <= 0 {break}
		append(&in_buf, ..chunk[:n])
		for len(in_buf) > 0 {
			frame, consumed, status := ws_decode_frame(in_buf[:], true, context.temp_allocator)
			if status == .Incomplete {break}
			if status == .Protocol_Error {return}
			copy(in_buf[:], in_buf[consumed:])
			resize(&in_buf, len(in_buf) - consumed)
			#partial switch frame.opcode {
			case .Close:
				close_frame := ws_encode_frame(.Close, nil, context.temp_allocator)
				_, _ = net.send_tcp(sock, close_frame)
				return
			case .Ping:
				pong := ws_encode_frame(.Pong, frame.payload, context.temp_allocator)
				_, _ = net.send_tcp(sock, pong)
			case .Text:
				ws_handle_client_message(s, client, string(frame.payload))
			}
		}
		free_all(context.temp_allocator)
	}
}

@(private)
ws_handle_client_message :: proc(s: ^Server, client: ^Ws_Client, msg: string) {
	// Clients send {"type":"watch","pane":12} or {"type":"unwatch"}.
	kind := extract_json_string(msg, "type")
	if kind == "watch" {
		pane := extract_json_u32(msg, "pane")
		sync.mutex_lock(&s.ws_mutex)
		client.watched_pane = pane
		sync.mutex_unlock(&s.ws_mutex)
		host.wake(s.wake)
	} else if kind == "unwatch" {
		sync.mutex_lock(&s.ws_mutex)
		client.watched_pane = 0
		sync.mutex_unlock(&s.ws_mutex)
	}
}

@(private)
ws_client_flush :: proc(s: ^Server, c: ^Ws_Client) -> bool {
	for {
		frame: []u8
		sync.mutex_lock(&c.mutex)
		if c.closed {
			sync.mutex_unlock(&c.mutex)
			return false
		}
		if c.count == 0 {
			sync.mutex_unlock(&c.mutex)
			return true
		}
		frame = c.queue[c.head]
		c.queue[c.head] = nil
		c.head = (c.head + 1) % MAX_WS_QUEUE
		c.count -= 1
		sync.mutex_unlock(&c.mutex)
		defer delete(frame, runtime.heap_allocator())
		if _, err := net.send_tcp(c.socket, frame); err != nil {
			return false
		}
	}
}

@(private)
ws_client_release :: proc(s: ^Server, idx: int) {
	sync.mutex_lock(&s.ws_mutex)
	c := &s.ws_clients[idx]
	sync.mutex_lock(&c.mutex)
	for i in 0 ..< MAX_WS_QUEUE {
		if c.queue[i] != nil {
			delete(c.queue[i], runtime.heap_allocator())
			c.queue[i] = nil
		}
	}
	c.head, c.count = 0, 0
	c.closed = true
	sync.mutex_unlock(&c.mutex)
	c.active = false
	c.watched_pane = 0
	sync.mutex_unlock(&s.ws_mutex)
}

@(private, require_results)
static_asset :: proc(path: string) -> ([]u8, string, bool) {
	switch path {
	case "/", "/index.html":
		return ASSET_INDEX_HTML, "text/html; charset=utf-8", true
	case "/app.css":
		return ASSET_APP_CSS, "text/css; charset=utf-8", true
	case "/app.js":
		return ASSET_APP_JS, "application/javascript; charset=utf-8", true
	case "/manifest.webmanifest":
		return ASSET_MANIFEST, "application/manifest+json; charset=utf-8", true
	case "/sw.js":
		return ASSET_SW_JS, "application/javascript; charset=utf-8", true
	case "/icon.svg":
		return ASSET_ICON_SVG, "image/svg+xml", true
	case "/icon.png":
		return ASSET_ICON_PNG, "image/png", true
	}
	return nil, "", false
}

@(private)
send_error :: proc(sock: net.TCP_Socket, status: int, msg: string) {
	resp := http_format_response(
		{status = status, content_type = "text/plain; charset=utf-8", body = transmute([]u8)msg},
		context.temp_allocator,
	)
	_, _ = net.send_tcp(sock, resp)
}

@(private)
send_json_error :: proc(sock: net.TCP_Socket, status: int, msg: string) {
	body := strings.concatenate({`{"ok":false,"error":"`, msg, `"}`}, context.temp_allocator)
	resp := http_format_response(
		{status = status, content_type = "application/json", body = transmute([]u8)body},
		context.temp_allocator,
	)
	_, _ = net.send_tcp(sock, resp)
}

@(private, require_results)
extract_json_string :: proc(body, key: string) -> string {
	needle := strings.concatenate({`"`, key, `"`}, context.temp_allocator)
	at := strings.index(body, needle)
	if at < 0 {return ""}
	rest := strings.trim_space(body[at + len(needle):])
	if !strings.has_prefix(rest, ":") {return ""}
	rest = strings.trim_space(rest[1:])
	if !strings.has_prefix(rest, `"`) {return ""}
	rest = rest[1:]
	end := strings.index_byte(rest, '"')
	if end < 0 {return ""}
	return rest[:end]
}

@(private, require_results)
extract_json_u32 :: proc(body, key: string) -> u32 {
	needle := strings.concatenate({`"`, key, `"`}, context.temp_allocator)
	at := strings.index(body, needle)
	if at < 0 {return 0}
	rest := strings.trim_space(body[at + len(needle):])
	if !strings.has_prefix(rest, ":") {return 0}
	rest = strings.trim_space(rest[1:])
	val: u32
	for c in transmute([]u8)rest {
		if c < '0' || c > '9' {break}
		val = val * 10 + u32(c - '0')
	}
	return val
}
