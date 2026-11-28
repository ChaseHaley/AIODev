package remote

import "core:crypto"
import "core:encoding/base64"
import "core:encoding/json"
import "core:os"
import "core:path/filepath"
import "core:strings"

// Pairing token persistence and constant-time validation for the loopback remote server (D-113).
// Tokens are 256 bits of cryptographic entropy encoded as 43 unpadded base64url characters.

TOKEN_BYTES :: 32
TOKEN_FILE :: "remote.json"

@(private)
Token_Store :: struct {
	token: string `json:"token"`,
}

@(require_results)
token_generate :: proc(allocator := context.allocator) -> (string, bool) {
	raw: [TOKEN_BYTES]u8
	crypto.rand_bytes(raw[:])
	defer crypto.zero_explicit(&raw, len(raw))
	encoded, err := base64.encode(raw[:], base64.ENC_URL_TABLE, context.temp_allocator)
	if err != nil {return "", false}
	trimmed := strings.trim_right(encoded, "=")
	out, clone_err := strings.clone(trimmed, allocator)
	if clone_err != nil {return "", false}
	return out, true
}

// Compares candidate against expected in constant time; empty tokens never match.
@(require_results)
token_match :: proc(expected, candidate: string) -> bool {
	if expected == "" || candidate == "" {return false}
	return crypto.compare_constant_time(transmute([]u8)expected, transmute([]u8)candidate) == 1
}

// Loads an existing pairing token from `<dir>/remote.json`, or creates and saves a new one.
// When `dir` is empty, generates an in-memory token without writing to disk.
@(require_results)
token_load_or_create :: proc(dir: string, allocator := context.allocator) -> (string, bool) {
	if dir != "" {
		path, join_err := filepath.join({dir, TOKEN_FILE}, context.temp_allocator)
		if join_err == nil {
			if data, read_err := os.read_entire_file(path, context.temp_allocator); read_err == nil {
				store: Token_Store
				if json.unmarshal(data, &store, allocator = context.temp_allocator) == nil &&
				   len(store.token) >= 32 {
					out, clone_err := strings.clone(store.token, allocator)
					if clone_err == nil {return out, true}
				}
			}
		}
	}
	token, ok := token_generate(allocator)
	if !ok {return "", false}
	if dir != "" {
		_ = token_save(dir, token)
	}
	return token, true
}

@(require_results)
token_save :: proc(dir, token: string) -> bool {
	if dir == "" || token == "" {return false}
	if mk_err := os.mkdir_all(dir); mk_err != nil {return false}
	path, join_err := filepath.join({dir, TOKEN_FILE}, context.temp_allocator)
	if join_err != nil {return false}
	store := Token_Store{token = token}
	data, err := json.marshal(store, {pretty = true}, context.temp_allocator)
	if err != nil {return false}
	return os.write_entire_file(path, data) == nil
}
