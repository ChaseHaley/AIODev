package remote

import "core:crypto"
import "core:crypto/aes"
import "core:crypto/ecdh"
import "core:crypto/ecdsa"
import "core:crypto/hkdf"
import "core:encoding/base64"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:time"

// RFC 8292 (VAPID ES256) and RFC 8291 (aes128gcm) Web Push cryptography using Odin core:crypto.

PUSH_STORE_FILE :: "remote_push.json"
VAPID_PRIV_LEN :: 32
VAPID_PUB_LEN :: 65
PUSH_AUTH_LEN :: 16
PUSH_SALT_LEN :: 16
PUSH_HEADER_LEN :: 86
// The VAPID `sub` claim: a contact for the push service. Apple's service refuses every push with
// 403 BadJwtToken when it names localhost, so it is the project's public address.
VAPID_SUBJECT :: "https://github.com/ChaseHaley/AIODev"

Push_Subscription :: struct {
	endpoint: string `json:"endpoint"`,
	p256dh:   string `json:"p256dh"`,
	auth:     string `json:"auth"`,
}

Push_Store :: struct {
	vapid_private: string              `json:"vapid_private"`,
	vapid_public:  string              `json:"vapid_public"`,
	subscriptions: [dynamic]Push_Subscription `json:"subscriptions"`,
}

push_store_destroy :: proc(s: ^Push_Store) {
	delete(s.vapid_private)
	delete(s.vapid_public)
	for sub in s.subscriptions {
		delete(sub.endpoint)
		delete(sub.p256dh)
		delete(sub.auth)
	}
	delete(s.subscriptions)
	s^ = {}
}

@(require_results)
base64url_encode :: proc(data: []u8, allocator := context.allocator) -> (string, bool) {
	encoded, err := base64.encode(data, base64.ENC_URL_TABLE, context.temp_allocator)
	if err != nil {return "", false}
	trimmed := strings.trim_right(encoded, "=")
	out, clone_err := strings.clone(trimmed, allocator)
	return out, clone_err == nil
}

@(require_results)
base64url_decode :: proc(text: string, allocator := context.allocator) -> ([]u8, bool) {
	trimmed := strings.trim_space(text)
	if trimmed == "" {return nil, false}
	rem := len(trimmed) % 4
	padded := trimmed
	if rem == 2 {
		padded = strings.concatenate({trimmed, "=="}, context.temp_allocator)
	} else if rem == 3 {
		padded = strings.concatenate({trimmed, "="}, context.temp_allocator)
	} else if rem == 1 {
		return nil, false
	}
	out, err := base64.decode(padded, base64.DEC_URL_TABLE, allocator = allocator)
	return out, err == nil
}

// Generates a new P-256 VAPID keypair and returns unpadded base64url private (32B) and public (65B).
@(require_results)
vapid_generate :: proc(allocator := context.allocator) -> (priv_b64, pub_b64: string, ok: bool) {
	key: ecdsa.Private_Key
	defer ecdsa.private_key_clear(&key)
	if !ecdsa.private_key_generate(&key, .SECP256R1) {return "", "", false}
	priv_raw: [VAPID_PRIV_LEN]u8
	pub_raw: [VAPID_PUB_LEN]u8
	defer crypto.zero_explicit(&priv_raw, len(priv_raw))
	ecdsa.private_key_bytes(&key, priv_raw[:])
	ecdsa.private_key_public_bytes(&key, pub_raw[:])
	p1, ok1 := base64url_encode(priv_raw[:], allocator)
	if !ok1 {return "", "", false}
	p2, ok2 := base64url_encode(pub_raw[:], allocator)
	if !ok2 {
		delete(p1, allocator)
		return "", "", false
	}
	return p1, p2, true
}

// Builds an RFC 8292 `vapid t=<jwt>, k=<pub>` Authorization header value for `endpoint`.
@(require_results)
vapid_auth_header :: proc(
	priv_b64, pub_b64, endpoint: string,
	exp_unix: i64,
	allocator := context.allocator,
) -> (
	string,
	bool,
) {
	aud, aud_ok := endpoint_origin(endpoint)
	if !aud_ok {return "", false}
	priv_raw, dec_ok := base64url_decode(priv_b64, context.temp_allocator)
	if !dec_ok || len(priv_raw) != VAPID_PRIV_LEN {return "", false}
	key: ecdsa.Private_Key
	defer ecdsa.private_key_clear(&key)
	if !ecdsa.private_key_set_bytes(&key, .SECP256R1, priv_raw) {return "", false}

	hdr_json := `{"typ":"JWT","alg":"ES256"}`
	Vapid_Claims :: struct {
		aud: string `json:"aud"`,
		exp: i64    `json:"exp"`,
		sub: string `json:"sub"`,
	}
	claims_bytes, m_err := json.marshal(
		Vapid_Claims{aud = aud, exp = exp_unix, sub = VAPID_SUBJECT},
		{},
		context.temp_allocator,
	)
	if m_err != nil {return "", false}
	hdr_b64, ok1 := base64url_encode(transmute([]u8)hdr_json, context.temp_allocator)
	claims_b64, ok2 := base64url_encode(claims_bytes, context.temp_allocator)
	if !ok1 || !ok2 {return "", false}

	signing_input := strings.concatenate({hdr_b64, ".", claims_b64}, context.temp_allocator)
	sig: [64]u8
	if !ecdsa.sign_raw(&key, .SHA256, transmute([]u8)signing_input, sig[:]) {return "", false}
	sig_b64, ok3 := base64url_encode(sig[:], context.temp_allocator)
	if !ok3 {return "", false}

	out := fmt.aprintf("vapid t=%s.%s, k=%s", signing_input, sig_b64, pub_b64, allocator = allocator)
	return out, true
}

// Extracts "scheme://host[:port]" origin from an HTTP/HTTPS push endpoint URL.
@(require_results)
endpoint_origin :: proc(endpoint: string) -> (string, bool) {
	scheme_end := strings.index(endpoint, "://")
	if scheme_end <= 0 {return "", false}
	rest := endpoint[scheme_end + 3:]
	if rest == "" {return "", false}
	if slash := strings.index_byte(rest, '/'); slash >= 0 {
		if slash == 0 {return "", false}
		return endpoint[:scheme_end + 3 + slash], true
	}
	return endpoint, true
}

// Encrypts `plaintext` using RFC 8291 (aes128gcm) with freshly generated ephemeral key and salt.
@(require_results)
push_encrypt :: proc(
	ua_pub_b64, auth_b64: string,
	plaintext: []u8,
	allocator := context.allocator,
) -> (
	[]u8,
	bool,
) {
	ua_pub, ok1 := base64url_decode(ua_pub_b64, context.temp_allocator)
	auth_sec, ok2 := base64url_decode(auth_b64, context.temp_allocator)
	if !ok1 || !ok2 || len(ua_pub) != VAPID_PUB_LEN || len(auth_sec) != PUSH_AUTH_LEN {
		return nil, false
	}
	as_priv: ecdh.Private_Key
	defer ecdh.private_key_clear(&as_priv)
	if !ecdh.private_key_generate(&as_priv, .SECP256R1) {return nil, false}
	salt: [PUSH_SALT_LEN]u8
	crypto.rand_bytes(salt[:])
	return push_encrypt_with_params(ua_pub, auth_sec, &as_priv, salt[:], 4096, plaintext, allocator)
}

// Deterministic RFC 8291 encryption entry point, exposed for RFC 8291 Appendix A test vectors.
@(require_results)
push_encrypt_with_params :: proc(
	ua_pub, auth_secret: []u8,
	as_priv: ^ecdh.Private_Key,
	salt: []u8,
	record_size: u32,
	plaintext: []u8,
	allocator := context.allocator,
) -> (
	[]u8,
	bool,
) {
	if len(ua_pub) != VAPID_PUB_LEN || len(auth_secret) != PUSH_AUTH_LEN ||
	   len(salt) != PUSH_SALT_LEN {
		return nil, false
	}
	peer_pub: ecdh.Public_Key
	if !ecdh.public_key_set_bytes(&peer_pub, .SECP256R1, ua_pub) {return nil, false}

	shared: [32]u8
	defer crypto.zero_explicit(&shared, len(shared))
	if !ecdh.ecdh(as_priv, &peer_pub, shared[:]) {return nil, false}

	as_pub: [VAPID_PUB_LEN]u8
	ecdh.private_key_public_bytes(as_priv, as_pub[:])

	// key_info = "WebPush: info\x00" || ua_public(65) || as_public(65)
	key_info: [14 + VAPID_PUB_LEN + VAPID_PUB_LEN]u8
	prefix := "WebPush: info\x00"
	copy(key_info[0:14], prefix)
	copy(key_info[14:14 + VAPID_PUB_LEN], ua_pub)
	copy(key_info[14 + VAPID_PUB_LEN:], as_pub[:])

	ikm: [32]u8
	defer crypto.zero_explicit(&ikm, len(ikm))
	hkdf.extract_and_expand(.SHA256, auth_secret, shared[:], key_info[:], ikm[:])

	prk: [32]u8
	defer crypto.zero_explicit(&prk, len(prk))
	hkdf.extract(.SHA256, salt, ikm[:], prk[:])

	cek: [16]u8
	nonce: [12]u8
	defer crypto.zero_explicit(&cek, len(cek))
	defer crypto.zero_explicit(&nonce, len(nonce))
	cek_info := "Content-Encoding: aes128gcm\x00"
	nonce_info := "Content-Encoding: nonce\x00"
	hkdf.expand(.SHA256, prk[:], transmute([]u8)cek_info, cek[:])
	hkdf.expand(.SHA256, prk[:], transmute([]u8)nonce_info, nonce[:])

	// Plaintext record: plaintext || 0x02 (final delimiter)
	rec_len := len(plaintext) + 1
	rec_plain := make([]u8, rec_len, context.temp_allocator)
	copy(rec_plain, plaintext)
	rec_plain[len(plaintext)] = 0x02

	out := make([]u8, PUSH_HEADER_LEN + rec_len + aes.GCM_TAG_SIZE, allocator)
	copy(out[0:16], salt)
	out[16] = u8((record_size >> 24) & 0xFF)
	out[17] = u8((record_size >> 16) & 0xFF)
	out[18] = u8((record_size >> 8) & 0xFF)
	out[19] = u8(record_size & 0xFF)
	out[20] = VAPID_PUB_LEN
	copy(out[21:21 + VAPID_PUB_LEN], as_pub[:])

	gcm: aes.Context_GCM
	aes.init_gcm(&gcm, cek[:])
	defer aes.reset_gcm(&gcm)
	ct_dst := out[PUSH_HEADER_LEN:PUSH_HEADER_LEN + rec_len]
	tag_dst := out[PUSH_HEADER_LEN + rec_len:]
	aes.seal_gcm(&gcm, ct_dst, tag_dst, nonce[:], nil, rec_plain)
	return out, true
}

@(require_results)
push_store_load_or_create :: proc(dir: string, allocator := context.allocator) -> (Push_Store, bool) {
	store: Push_Store
	store.subscriptions = make([dynamic]Push_Subscription, allocator)
	if dir != "" {
		path, jerr := filepath.join({dir, PUSH_STORE_FILE}, context.temp_allocator)
		if jerr == nil {
			if data, rerr := os.read_entire_file(path, context.temp_allocator); rerr == nil {
				Disk_Store :: struct {
					vapid_private: string              `json:"vapid_private"`,
					vapid_public:  string              `json:"vapid_public"`,
					subscriptions: []Push_Subscription `json:"subscriptions"`,
				}
				disk: Disk_Store
				if json.unmarshal(data, &disk, allocator = context.temp_allocator) == nil &&
				   disk.vapid_private != "" && disk.vapid_public != "" {
					store.vapid_private = strings.clone(disk.vapid_private, allocator)
					store.vapid_public = strings.clone(disk.vapid_public, allocator)
					for sub in disk.subscriptions {
						if sub.endpoint == "" || sub.p256dh == "" || sub.auth == "" {continue}
						append(&store.subscriptions, Push_Subscription {
							endpoint = strings.clone(sub.endpoint, allocator),
							p256dh   = strings.clone(sub.p256dh, allocator),
							auth     = strings.clone(sub.auth, allocator),
						})
					}
					return store, true
				}
			}
		}
	}
	priv, pub, ok := vapid_generate(allocator)
	if !ok {
		delete(store.subscriptions)
		return {}, false
	}
	store.vapid_private = priv
	store.vapid_public = pub
	if dir != "" {_ = push_store_save(dir, &store)}
	return store, true
}

@(require_results)
push_store_save :: proc(dir: string, store: ^Push_Store) -> bool {
	if dir == "" {return false}
	if os.mkdir_all(dir) != nil {return false}
	path, jerr := filepath.join({dir, PUSH_STORE_FILE}, context.temp_allocator)
	if jerr != nil {return false}
	Disk_Store :: struct {
		vapid_private: string              `json:"vapid_private"`,
		vapid_public:  string              `json:"vapid_public"`,
		subscriptions: []Push_Subscription `json:"subscriptions"`,
	}
	disk := Disk_Store {
		vapid_private = store.vapid_private,
		vapid_public  = store.vapid_public,
		subscriptions = store.subscriptions[:],
	}
	data, err := json.marshal(disk, {pretty = true}, context.temp_allocator)
	if err != nil {return false}
	return os.write_entire_file(path, data) == nil
}

@(require_results)
push_now_unix :: proc() -> i64 {
	return time.to_unix_seconds(time.now())
}
