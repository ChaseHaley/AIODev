package remote

import "base:runtime"
import "core:fmt"
import "core:log"
import "core:strings"
import "core:sync"
import w "core:sys/windows"
import "core:thread"

// Asynchronous Web Push delivery worker (D-113). Keeps all outbound HTTP/TLS calls off
// AIODev's main thread and automatically prunes expired 404/410 push subscriptions.

MAX_PUSH_QUEUE :: 32
MAX_PUSH_SUBSCRIPTIONS :: 16
PUSH_HTTP_TIMEOUT_MS :: 8000

Push_Message :: struct {
	payload: string,
	urgent:  bool,
}

Push_Worker :: struct {
	allocator:  runtime.Allocator,
	data_dir:   string,
	mutex:      sync.Mutex,
	cond:       sync.Cond,
	stopping:   bool,
	store:      Push_Store,
	queue:      [MAX_PUSH_QUEUE]Push_Message,
	head, count: int,
	worker:     ^thread.Thread,
}

@(require_results)
push_worker_create :: proc(data_dir: string, allocator := context.allocator) -> (^Push_Worker, bool) {
	store, ok := push_store_load_or_create(data_dir, allocator)
	if !ok {return nil, false}
	pw, alloc_err := new(Push_Worker, allocator)
	if alloc_err != nil {
		push_store_destroy(&store)
		return nil, false
	}
	pw.allocator = allocator
	pw.data_dir = strings.clone(data_dir, allocator)
	pw.store = store
	t := thread.create(push_worker_loop)
	if t == nil {
		push_store_destroy(&pw.store)
		delete(pw.data_dir, allocator)
		free(pw, allocator)
		return nil, false
	}
	t.data = pw
	pw.worker = t
	thread.start(t)
	return pw, true
}

push_worker_destroy :: proc(pw: ^Push_Worker) {
	if pw == nil {return}
	sync.mutex_lock(&pw.mutex)
	pw.stopping = true
	sync.cond_signal(&pw.cond)
	sync.mutex_unlock(&pw.mutex)
	if pw.worker != nil {
		thread.join(pw.worker)
		thread.destroy(pw.worker)
	}
	for i in 0 ..< MAX_PUSH_QUEUE {
		delete(pw.queue[i].payload, runtime.heap_allocator())
	}
	push_store_destroy(&pw.store)
	delete(pw.data_dir, pw.allocator)
	free(pw, pw.allocator)
}

@(require_results)
push_worker_public_key :: proc(pw: ^Push_Worker, allocator := context.temp_allocator) -> string {
	if pw == nil {return ""}
	sync.mutex_lock(&pw.mutex)
	defer sync.mutex_unlock(&pw.mutex)
	return strings.clone(pw.store.vapid_public, allocator)
}

// Adds or updates a subscription by endpoint and persists to `<data-dir>/remote_push.json`.
@(require_results)
push_worker_subscribe :: proc(pw: ^Push_Worker, sub: Push_Subscription) -> bool {
	if pw == nil || sub.endpoint == "" || sub.p256dh == "" || sub.auth == "" {return false}
	// Validate base64url key lengths before accepting.
	ua_pub, ok1 := base64url_decode(sub.p256dh, context.temp_allocator)
	auth, ok2 := base64url_decode(sub.auth, context.temp_allocator)
	if !ok1 || !ok2 || len(ua_pub) != VAPID_PUB_LEN || len(auth) != PUSH_AUTH_LEN {
		return false
	}
	sync.mutex_lock(&pw.mutex)
	defer sync.mutex_unlock(&pw.mutex)
	for &existing in pw.store.subscriptions {
		if existing.endpoint == sub.endpoint {
			delete(existing.p256dh, pw.allocator)
			delete(existing.auth, pw.allocator)
			existing.p256dh = strings.clone(sub.p256dh, pw.allocator)
			existing.auth = strings.clone(sub.auth, pw.allocator)
			if pw.data_dir != "" {_ = push_store_save(pw.data_dir, &pw.store)}
			return true
		}
	}
	if len(pw.store.subscriptions) >= MAX_PUSH_SUBSCRIPTIONS {
		oldest := pw.store.subscriptions[0]
		delete(oldest.endpoint, pw.allocator)
		delete(oldest.p256dh, pw.allocator)
		delete(oldest.auth, pw.allocator)
		ordered_remove(&pw.store.subscriptions, 0)
	}
	append(&pw.store.subscriptions, Push_Subscription {
		endpoint = strings.clone(sub.endpoint, pw.allocator),
		p256dh   = strings.clone(sub.p256dh, pw.allocator),
		auth     = strings.clone(sub.auth, pw.allocator),
	})
	if pw.data_dir != "" {_ = push_store_save(pw.data_dir, &pw.store)}
	return true
}

push_worker_unsubscribe :: proc(pw: ^Push_Worker, endpoint: string) {
	if pw == nil || endpoint == "" {return}
	sync.mutex_lock(&pw.mutex)
	defer sync.mutex_unlock(&pw.mutex)
	for i := len(pw.store.subscriptions) - 1; i >= 0; i -= 1 {
		if pw.store.subscriptions[i].endpoint != endpoint {continue}
		sub := pw.store.subscriptions[i]
		delete(sub.endpoint, pw.allocator)
		delete(sub.p256dh, pw.allocator)
		delete(sub.auth, pw.allocator)
		ordered_remove(&pw.store.subscriptions, i)
	}
	if pw.data_dir != "" {_ = push_store_save(pw.data_dir, &pw.store)}
}

// Enqueues a JSON payload for asynchronous delivery to all subscribed devices.
push_worker_send :: proc(pw: ^Push_Worker, payload: string, urgent: bool) {
	if pw == nil || payload == "" {return}
	sync.mutex_lock(&pw.mutex)
	defer sync.mutex_unlock(&pw.mutex)
	if len(pw.store.subscriptions) == 0 {return}
	if pw.count >= MAX_PUSH_QUEUE {
		delete(pw.queue[pw.head].payload, runtime.heap_allocator())
		pw.queue[pw.head] = {}
		pw.head = (pw.head + 1) % MAX_PUSH_QUEUE
		pw.count -= 1
	}
	tail := (pw.head + pw.count) % MAX_PUSH_QUEUE
	pw.queue[tail] = {
		payload = strings.clone(payload, runtime.heap_allocator()),
		urgent  = urgent,
	}
	pw.count += 1
	sync.cond_signal(&pw.cond)
}

@(private)
push_worker_loop :: proc(t: ^thread.Thread) {
	pw := cast(^Push_Worker)t.data
	for {
		msg: Push_Message
		priv, pub: string
		subs: [dynamic]Push_Subscription

		sync.mutex_lock(&pw.mutex)
		for pw.count == 0 && !pw.stopping {
			sync.cond_wait(&pw.cond, &pw.mutex)
		}
		if pw.stopping {
			sync.mutex_unlock(&pw.mutex)
			return
		}
		msg = pw.queue[pw.head]
		pw.queue[pw.head] = {}
		pw.head = (pw.head + 1) % MAX_PUSH_QUEUE
		pw.count -= 1
		priv = strings.clone(pw.store.vapid_private, context.temp_allocator)
		pub = strings.clone(pw.store.vapid_public, context.temp_allocator)
		subs = make([dynamic]Push_Subscription, 0, len(pw.store.subscriptions), context.temp_allocator)
		for sub in pw.store.subscriptions {
			append(&subs, Push_Subscription {
				endpoint = strings.clone(sub.endpoint, context.temp_allocator),
				p256dh   = strings.clone(sub.p256dh, context.temp_allocator),
				auth     = strings.clone(sub.auth, context.temp_allocator),
			})
		}
		sync.mutex_unlock(&pw.mutex)

		for sub in subs {
			status := push_deliver_one(priv, pub, sub, transmute([]u8)msg.payload, msg.urgent)
			switch {
			case status == 404 || status == 410:
				log.infof("remote: pruning expired push subscription (%d)", status)
				push_worker_unsubscribe(pw, sub.endpoint)
			case status < 200 || status >= 300:
				// The endpoint itself is a capability URL; its origin names the push service.
				origin, _ := endpoint_origin(sub.endpoint)
				log.errorf("remote: Web Push to %s failed with HTTP status %d (0: not sent)", origin, status)
			}
		}
		delete(msg.payload, runtime.heap_allocator())
		free_all(context.temp_allocator)
	}
}

// Encrypts and POSTs one RFC 8291 Web Push message via WinHTTP. Returns HTTP status or 0 on error.
@(require_results)
push_deliver_one :: proc(
	vapid_priv, vapid_pub: string,
	sub: Push_Subscription,
	plaintext: []u8,
	urgent: bool,
) -> int {
	body, enc_ok := push_encrypt(sub.p256dh, sub.auth, plaintext, context.temp_allocator)
	if !enc_ok {return 0}
	auth_hdr, auth_ok := vapid_auth_header(
		vapid_priv,
		vapid_pub,
		sub.endpoint,
		push_now_unix() + 43200,
		context.temp_allocator,
	)
	if !auth_ok {return 0}

	url_w := w.utf8_to_wstring(sub.endpoint, context.temp_allocator)
	host_buf: [256]u16
	path_buf: [2048]u16
	extra_buf: [1024]u16
	comps := URL_COMPONENTS {
		dwStructSize      = size_of(URL_COMPONENTS),
		lpszHostName      = raw_data(host_buf[:]),
		dwHostNameLength  = u32(len(host_buf)),
		lpszUrlPath       = raw_data(path_buf[:]),
		dwUrlPathLength   = u32(len(path_buf)),
		lpszExtraInfo     = raw_data(extra_buf[:]),
		dwExtraInfoLength = u32(len(extra_buf)),
	}
	if !bool(WinHttpCrackUrl(url_w, 0, 0, &comps)) {return 0}

	agent := w.utf8_to_wstring("AIODev/1.0", context.temp_allocator)
	session := WinHttpOpen(agent, WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, nil, nil, 0)
	if session == nil {return 0}
	defer WinHttpCloseHandle(session)
	_ = WinHttpSetTimeouts(
		session,
		PUSH_HTTP_TIMEOUT_MS,
		PUSH_HTTP_TIMEOUT_MS,
		PUSH_HTTP_TIMEOUT_MS,
		PUSH_HTTP_TIMEOUT_MS,
	)

	conn := WinHttpConnect(session, w.LPCWSTR(comps.lpszHostName), comps.nPort, 0)
	if conn == nil {return 0}
	defer WinHttpCloseHandle(conn)

	path_utf8 := w.wstring_to_utf8(
		make([]u8, 4096, context.temp_allocator),
		w.LPCWSTR(comps.lpszUrlPath),
	)
	extra_utf8 := w.wstring_to_utf8(
		make([]u8, 2048, context.temp_allocator),
		w.LPCWSTR(comps.lpszExtraInfo),
	)
	full_path := path_utf8
	if extra_utf8 != "" {
		full_path = strings.concatenate({path_utf8, extra_utf8}, context.temp_allocator)
	}
	if full_path == "" {full_path = "/"}

	verb := w.utf8_to_wstring("POST", context.temp_allocator)
	obj := w.utf8_to_wstring(full_path, context.temp_allocator)
	flags := comps.nScheme == INTERNET_SCHEME_HTTPS ? WINHTTP_FLAG_SECURE : u32(0)
	req := WinHttpOpenRequest(conn, verb, obj, nil, nil, nil, flags)
	if req == nil {return 0}
	defer WinHttpCloseHandle(req)

	urgency := urgent ? "high" : "normal"
	headers_str := fmt.tprintf(
		"Authorization: %s\r\n" +
		"Content-Encoding: aes128gcm\r\n" +
		"Content-Type: application/octet-stream\r\n" +
		"TTL: 3600\r\n" +
		"Urgency: %s\r\n",
		auth_hdr,
		urgency,
	)
	headers_w := w.utf8_to_wstring(headers_str, context.temp_allocator)
	if !bool(WinHttpAddRequestHeaders(
		req,
		headers_w,
		max(u32),
		WINHTTP_ADDREQ_FLAG_ADD | WINHTTP_ADDREQ_FLAG_REPLACE,
	)) {
		return 0
	}

	if !bool(WinHttpSendRequest(
		req,
		nil,
		0,
		raw_data(body),
		u32(len(body)),
		u32(len(body)),
		0,
	)) {
		return 0
	}
	if !bool(WinHttpReceiveResponse(req, nil)) {return 0}

	status_code: u32
	status_size := u32(size_of(status_code))
	if !bool(WinHttpQueryHeaders(
		req,
		WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
		nil,
		&status_code,
		&status_size,
		nil,
	)) {
		return 0
	}
	return int(status_code)
}
