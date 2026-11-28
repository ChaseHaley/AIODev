package remote

import "core:fmt"
import "core:strconv"
import "core:strings"

// Pure HTTP/1.1 parsing, cookie/query extraction, Origin/Host checks and response formatting.

MAX_HEADER_BYTES :: 16 * 1024
MAX_BODY_BYTES :: 256 * 1024
// Phone screenshots and photos; every other request stays under MAX_BODY_BYTES.
MAX_UPLOAD_BYTES :: 12 * 1024 * 1024
UPLOAD_PATH :: "/api/upload"
SESSION_COOKIE_NAME :: "aiodev_remote"

// The largest body a request may carry: an image upload, or MAX_BODY_BYTES for anything else.
@(require_results)
http_body_limit :: proc(method, path: string) -> int {
	if method == "POST" && path == UPLOAD_PATH {return MAX_UPLOAD_BYTES}
	return MAX_BODY_BYTES
}

Http_Header :: struct {
	name:  string,
	value: string,
}

Http_Request :: struct {
	method:  string,
	target:  string,
	path:    string,
	query:   string,
	headers: [dynamic]Http_Header,
	body:    string,
}

http_request_destroy :: proc(req: ^Http_Request) {
	delete(req.method)
	delete(req.target)
	delete(req.path)
	delete(req.query)
	for h in req.headers {
		delete(h.name)
		delete(h.value)
	}
	delete(req.headers)
	delete(req.body)
	req^ = {}
}

// Parses the request line and headers from raw bytes up to the "\r\n\r\n" terminator.
// Returns (req, header_end, content_length, ok). All strings in req borrow from `raw`
// until cloned by the caller (or kept on the temp allocator).
@(require_results)
http_parse_head :: proc(
	raw: []u8,
	allocator := context.allocator,
) -> (
	req: Http_Request,
	body_offset: int,
	content_length: int,
	ok: bool,
) {
	text := string(raw)
	sep := strings.index(text, "\r\n\r\n")
	if sep < 0 {return {}, 0, 0, false}
	head := text[:sep]
	first_end := strings.index(head, "\r\n")
	request_line := first_end < 0 ? head : head[:first_end]
	sp1 := strings.index_byte(request_line, ' ')
	if sp1 <= 0 {return {}, 0, 0, false}
	rest := request_line[sp1 + 1:]
	sp2 := strings.index_byte(rest, ' ')
	if sp2 <= 0 {return {}, 0, 0, false}
	method := request_line[:sp1]
	target := rest[:sp2]
	version := rest[sp2 + 1:]
	if !strings.has_prefix(version, "HTTP/1.") {return {}, 0, 0, false}

	path, query := target, ""
	if q := strings.index_byte(target, '?'); q >= 0 {
		path = target[:q]
		query = target[q + 1:]
	}
	req.method = strings.clone(method, allocator)
	req.target = strings.clone(target, allocator)
	req.path = strings.clone(path, allocator)
	req.query = strings.clone(query, allocator)
	req.headers = make([dynamic]Http_Header, allocator)

	if first_end >= 0 {
		lines := head[first_end + 2:]
		for line in strings.split_lines_iterator(&lines) {
			if line == "" {continue}
			colon := strings.index_byte(line, ':')
			if colon <= 0 {continue}
			name := strings.trim_space(line[:colon])
			val := strings.trim_space(line[colon + 1:])
			append(&req.headers, Http_Header {
				name = strings.clone(name, allocator),
				value = strings.clone(val, allocator),
			})
			if strings.equal_fold(name, "Content-Length") {
				if parsed, valid := strconv.parse_int(val, 10); valid && parsed >= 0 {
					content_length = parsed
				} else {
					http_request_destroy(&req)
					return {}, 0, 0, false
				}
			}
		}
	}
	return req, sep + 4, content_length, true
}

@(require_results)
http_header :: proc(req: ^Http_Request, name: string) -> string {
	for h in req.headers {
		if strings.equal_fold(h.name, name) {return h.value}
	}
	return ""
}

// Extracts a named cookie value from the Cookie request header.
@(require_results)
http_cookie :: proc(req: ^Http_Request, name: string) -> string {
	header := http_header(req, "Cookie")
	if header == "" {return ""}
	rest := header
	for part in strings.split_iterator(&rest, ";") {
		trimmed := strings.trim_space(part)
		eq := strings.index_byte(trimmed, '=')
		if eq <= 0 {continue}
		if strings.trim_space(trimmed[:eq]) == name {
			return strings.trim_space(trimmed[eq + 1:])
		}
	}
	return ""
}

// Extracts a query parameter value from `query` (without leading '?').
@(require_results)
http_query_param :: proc(query, key: string) -> string {
	if query == "" || key == "" {return ""}
	rest := query
	for part in strings.split_iterator(&rest, "&") {
		eq := strings.index_byte(part, '=')
		if eq < 0 {continue}
		if part[:eq] == key {return part[eq + 1:]}
	}
	return ""
}

// Extracts the pairing token from either the HttpOnly cookie or Authorization: Bearer header.
@(require_results)
http_auth_token :: proc(req: ^Http_Request) -> string {
	if cookie := http_cookie(req, SESSION_COOKIE_NAME); cookie != "" {
		return cookie
	}
	auth := http_header(req, "Authorization")
	if len(auth) > 7 && strings.equal_fold(auth[:7], "Bearer ") {
		return strings.trim_space(auth[7:])
	}
	return ""
}

// Verifies that an Origin header, when present, matches the Host header's host[:port].
// Blocks cross-site POSTs and Cross-Site WebSocket Hijacking (CSWSH) from other websites.
@(require_results)
http_origin_allowed :: proc(req: ^Http_Request) -> bool {
	origin := http_header(req, "Origin")
	if origin == "" {return true}
	host := http_header(req, "Host")
	if host == "" {return false}
	origin_host := origin_extract_host(origin)
	if origin_host == "" {return false}
	if strings.equal_fold(origin_host, host) {return true}
	// Tailscale Serve terminates TLS on 443 and forwards Host as the ts.net hostname;
	// strip default :443 / :80 from Origin when matching against bare Host.
	if strings.has_suffix(origin_host, ":443") &&
	   strings.equal_fold(origin_host[:len(origin_host) - 4], host) {
		return true
	}
	if strings.has_suffix(origin_host, ":80") &&
	   strings.equal_fold(origin_host[:len(origin_host) - 3], host) {
		return true
	}
	return false
}

@(private, require_results)
origin_extract_host :: proc(origin: string) -> string {
	scheme_end := strings.index(origin, "://")
	if scheme_end < 0 {return ""}
	after := origin[scheme_end + 3:]
	if slash := strings.index_byte(after, '/'); slash >= 0 {
		after = after[:slash]
	}
	return after
}

// Whether this request came through an HTTPS reverse proxy (e.g. tailscale serve).
@(require_results)
http_is_secure :: proc(req: ^Http_Request) -> bool {
	proto := http_header(req, "X-Forwarded-Proto")
	return strings.equal_fold(proto, "https")
}

@(require_results)
http_is_websocket_upgrade :: proc(req: ^Http_Request) -> bool {
	if req.method != "GET" {return false}
	upgrade := http_header(req, "Upgrade")
	key := http_header(req, "Sec-WebSocket-Key")
	return strings.equal_fold(upgrade, "websocket") && key != ""
}

Http_Response :: struct {
	status:       int,
	content_type: string,
	body:         []u8,
	extra_header: string,
}

@(require_results)
http_status_reason :: proc(status: int) -> string {
	switch status {
	case 101:
		return "Switching Protocols"
	case 200:
		return "OK"
	case 204:
		return "No Content"
	case 302:
		return "Found"
	case 400:
		return "Bad Request"
	case 401:
		return "Unauthorized"
	case 403:
		return "Forbidden"
	case 404:
		return "Not Found"
	case 405:
		return "Method Not Allowed"
	case 413:
		return "Payload Too Large"
	case 415:
		return "Unsupported Media Type"
	case 500:
		return "Internal Server Error"
	case 503:
		return "Service Unavailable"
	case 504:
		return "Gateway Timeout"
	}
	return "Error"
}

@(require_results)
http_format_response :: proc(resp: Http_Response, allocator := context.allocator) -> []u8 {
	b := strings.builder_make(0, 256 + len(resp.body), allocator)
	ct := resp.content_type != "" ? resp.content_type : "application/octet-stream"
	fmt.sbprintf(&b, "HTTP/1.1 %d %s\r\n", resp.status, http_status_reason(resp.status))
	fmt.sbprintf(&b, "Content-Type: %s\r\n", ct)
	fmt.sbprintf(&b, "Content-Length: %d\r\n", len(resp.body))
	strings.write_string(&b, "Connection: close\r\n")
	strings.write_string(&b, "X-Content-Type-Options: nosniff\r\n")
	if resp.extra_header != "" {
		strings.write_string(&b, resp.extra_header)
	}
	strings.write_string(&b, "\r\n")
	strings.write_bytes(&b, resp.body)
	return b.buf[:]
}

@(require_results)
http_session_cookie_header :: proc(token: string, secure: bool, allocator := context.allocator) -> string {
	if secure {
		return fmt.aprintf(
			"Set-Cookie: %s=%s; Path=/; HttpOnly; SameSite=Strict; Secure; Max-Age=31536000\r\n",
			SESSION_COOKIE_NAME,
			token,
			allocator = allocator,
		)
	}
	return fmt.aprintf(
		"Set-Cookie: %s=%s; Path=/; HttpOnly; SameSite=Strict; Max-Age=31536000\r\n",
		SESSION_COOKIE_NAME,
		token,
		allocator = allocator,
	)
}
