package remote

import w "core:sys/windows"

// Minimal WinHTTP bindings for async RFC 8291 Web Push delivery (standard Windows SDK).

foreign import winhttp "system:winhttp.lib"

@(private)
HINTERNET :: distinct rawptr

@(private)
WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY :: u32(4)
@(private)
WINHTTP_FLAG_SECURE :: u32(0x00800000)
@(private)
WINHTTP_ADDREQ_FLAG_ADD :: u32(0x20000000)
@(private)
WINHTTP_ADDREQ_FLAG_REPLACE :: u32(0x80000000)
@(private)
WINHTTP_QUERY_STATUS_CODE :: u32(19)
@(private)
WINHTTP_QUERY_FLAG_NUMBER :: u32(0x20000000)

@(private)
URL_COMPONENTS :: struct {
	dwStructSize:      u32,
	lpszScheme:        w.LPWSTR,
	dwSchemeLength:    u32,
	nScheme:           i32,
	lpszHostName:      w.LPWSTR,
	dwHostNameLength:  u32,
	nPort:             u16,
	lpszUserName:      w.LPWSTR,
	dwUserNameLength:  u32,
	lpszPassword:      w.LPWSTR,
	dwPasswordLength:  u32,
	lpszUrlPath:       w.LPWSTR,
	dwUrlPathLength:   u32,
	lpszExtraInfo:     w.LPWSTR,
	dwExtraInfoLength: u32,
}

@(private)
INTERNET_SCHEME_HTTPS :: i32(2)

@(private)
@(default_calling_convention = "system")
foreign winhttp {
	WinHttpOpen :: proc(
		pszAgentW: w.LPCWSTR,
		dwAccessType: u32,
		pszProxyW: w.LPCWSTR,
		pszProxyBypassW: w.LPCWSTR,
		dwFlags: u32,
	) -> HINTERNET ---

	WinHttpCloseHandle :: proc(hInternet: HINTERNET) -> w.BOOL ---

	WinHttpCrackUrl :: proc(
		pwszUrl: w.LPCWSTR,
		dwUrlLength: u32,
		dwFlags: u32,
		lpUrlComponents: ^URL_COMPONENTS,
	) -> w.BOOL ---

	WinHttpConnect :: proc(
		hSession: HINTERNET,
		pswzServerName: w.LPCWSTR,
		nServerPort: u16,
		dwReserved: u32,
	) -> HINTERNET ---

	WinHttpOpenRequest :: proc(
		hConnect: HINTERNET,
		pwszVerb: w.LPCWSTR,
		pwszObjectName: w.LPCWSTR,
		pwszVersion: w.LPCWSTR,
		pwszReferrer: w.LPCWSTR,
		ppwszAcceptTypes: ^w.LPCWSTR,
		dwFlags: u32,
	) -> HINTERNET ---

	WinHttpSetTimeouts :: proc(
		hInternet: HINTERNET,
		nResolveTimeout: i32,
		nConnectTimeout: i32,
		nSendTimeout: i32,
		nReceiveTimeout: i32,
	) -> w.BOOL ---

	WinHttpAddRequestHeaders :: proc(
		hRequest: HINTERNET,
		lpszHeaders: w.LPCWSTR,
		dwHeadersLength: u32,
		dwModifiers: u32,
	) -> w.BOOL ---

	WinHttpSendRequest :: proc(
		hRequest: HINTERNET,
		lpszHeaders: w.LPCWSTR,
		dwHeadersLength: u32,
		lpOptional: rawptr,
		dwOptionalLength: u32,
		dwTotalLength: u32,
		dwContext: uintptr,
	) -> w.BOOL ---

	WinHttpReceiveResponse :: proc(hRequest: HINTERNET, lpReserved: rawptr) -> w.BOOL ---

	WinHttpQueryHeaders :: proc(
		hRequest: HINTERNET,
		dwInfoLevel: u32,
		pwszName: w.LPCWSTR,
		lpBuffer: rawptr,
		lpdwBufferLength: ^u32,
		lpdwIndex: ^u32,
	) -> w.BOOL ---
}
