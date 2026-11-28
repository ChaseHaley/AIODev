package neovim

import "base:runtime"
import "core:strings"
import "core:sync"
import w "core:sys/windows"
import "core:thread"
import "core:time"
import "cosmos:host"

// The connection to a Neovim server by its named pipe, which a UI reattaches to after `:restart`
// (WORK-687). A reader thread gathers what the server sends, as spawn's stream readers do, and wakes
// the host; writes are synchronous. The handle is overlapped, because a synchronous handle would hold
// every write behind the read the thread has waiting.
@(private)
Pipe :: struct {
	allocator: runtime.Allocator,
	wake: host.Waker,
	handle, server, read_event, write_event: w.HANDLE,
	reader: ^thread.Thread,
	mutex: sync.Mutex,
	incoming, delivered: [dynamic]u8,
	// The server stopped sending; code is its exit code, 0 while it still runs.
	done, failed: bool,
	code: int,
	stopping: bool,
}

@(private)
Pipe_Output :: struct {
	bytes: []u8,
	closed: bool,
	code: int,
}

// How long a busy pipe is waited for, and how long the reader waits for the server to exit once the
// pipe closes, so its exit code is known.
@(private)
PIPE_CONNECT_WAIT :: 2000
@(private)
PIPE_EXIT_WAIT :: 1000

@(private = "file")
SECURITY_IDENTIFICATION :: 0x00010000

foreign import kernel32 "system:kernel32.lib"

@(private = "file", default_calling_convention = "system")
foreign kernel32 {
	GetNamedPipeServerProcessId :: proc(pipe: w.HANDLE, id: ^w.ULONG) -> w.BOOL ---
}

@(private = "file")
handle_close :: proc(handle: ^w.HANDLE) {
	if handle^ != nil && handle^ != w.INVALID_HANDLE_VALUE {w.CloseHandle(handle^)}
	handle^ = nil
}

// Only `\\.\pipe\` addresses: on Windows, Neovim's v:servername is always one.
@(private, require_results)
pipe_connect :: proc(address: string, wake: host.Waker, allocator: runtime.Allocator) -> (^Pipe, Error) {
	if !strings.has_prefix(address, `\\.\pipe\`) || strings.contains(address, "\x00") {return nil, .Start_Failed}
	name := w.utf8_to_wstring(address, context.temp_allocator)
	if name == nil {return nil, .Out_Of_Memory}
	p, allocation_error := new(Pipe, allocator)
	if allocation_error != nil {return nil, .Out_Of_Memory}
	p.allocator, p.wake = allocator, wake
	success := false
	defer if !success {pipe_destroy(p)}
	began := time.tick_now()
	for {
		p.handle = w.CreateFileW(name, w.GENERIC_READ | w.GENERIC_WRITE, 0, nil, w.OPEN_EXISTING,
			w.FILE_FLAG_OVERLAPPED | w.SECURITY_SQOS_PRESENT | SECURITY_IDENTIFICATION, nil)
		if p.handle != w.INVALID_HANDLE_VALUE {break}
		p.handle = nil
		waited := time.duration_milliseconds(time.tick_since(began))
		if w.GetLastError() != w.ERROR_PIPE_BUSY || waited >= PIPE_CONNECT_WAIT {return nil, .Start_Failed}
		_ = w.WaitNamedPipeW(name, w.DWORD(PIPE_CONNECT_WAIT - waited))
	}
	id: w.ULONG
	if bool(GetNamedPipeServerProcessId(p.handle, &id)) {
		p.server = w.OpenProcess(w.SYNCHRONIZE | w.PROCESS_QUERY_LIMITED_INFORMATION, false, id)
	}
	p.read_event = w.CreateEventW(nil, true, false, nil)
	p.write_event = w.CreateEventW(nil, true, false, nil)
	if p.read_event == nil || p.write_event == nil {return nil, .Start_Failed}
	p.incoming, allocation_error = make([dynamic]u8, 0, 4096, allocator)
	if allocation_error != nil {return nil, .Out_Of_Memory}
	p.delivered, allocation_error = make([dynamic]u8, 0, 4096, allocator)
	if allocation_error != nil {return nil, .Out_Of_Memory}
	p.reader = thread.create(pipe_reader)
	if p.reader == nil {return nil, .Out_Of_Memory}
	p.reader.data = p
	thread.start(p.reader)
	success = true
	return p, .None
}

@(private = "file")
pipe_reader :: proc(t: ^thread.Thread) {
	p := (^Pipe)(t.data)
	buffer: [4096]u8
	for {
		overlapped := w.OVERLAPPED{hEvent = p.read_event}
		count: w.DWORD
		ok := bool(w.ReadFile(p.handle, &buffer[0], len(buffer), &count, &overlapped))
		if !ok && w.GetLastError() == w.ERROR_IO_PENDING {
			ok = bool(w.GetOverlappedResult(p.handle, &overlapped, &count, true))
		}
		if !ok || count == 0 {break}
		sync.mutex_lock(&p.mutex)
		_, append_error := append(&p.incoming, ..buffer[:count])
		if append_error != nil {p.failed = true}
		sync.mutex_unlock(&p.mutex)
		host.wake(p.wake)
		if append_error != nil {break}
	}
	code := 0
	if !sync.atomic_load(&p.stopping) && p.server != nil &&
	   w.WaitForSingleObject(p.server, PIPE_EXIT_WAIT) == w.WAIT_OBJECT_0 {
		exit: w.DWORD
		if bool(w.GetExitCodeProcess(p.server, &exit)) {code = int(exit)}
	}
	sync.mutex_lock(&p.mutex)
	p.done, p.code = true, p.failed ? -1 : code
	sync.mutex_unlock(&p.mutex)
	host.wake(p.wake)
}

// The bytes borrow storage until the next poll or destroy; closed comes after the last of them.
@(private, require_results)
pipe_poll :: proc(p: ^Pipe) -> Pipe_Output {
	sync.mutex_lock(&p.mutex)
	defer sync.mutex_unlock(&p.mutex)
	clear(&p.delivered)
	p.incoming, p.delivered = p.delivered, p.incoming
	return {bytes = p.delivered[:], closed = p.done, code = p.code}
}

@(private, require_results)
pipe_write :: proc(p: ^Pipe, data: []u8) -> Error {
	offset := 0
	for offset < len(data) {
		overlapped := w.OVERLAPPED{hEvent = p.write_event}
		count: w.DWORD
		request := w.DWORD(min(len(data) - offset, int(max(w.DWORD))))
		ok := bool(w.WriteFile(p.handle, &data[offset], request, &count, &overlapped))
		if !ok && w.GetLastError() == w.ERROR_IO_PENDING {
			ok = bool(w.GetOverlappedResult(p.handle, &overlapped, &count, true))
		}
		if !ok || count == 0 {return .Closed}
		offset += int(count)
	}
	return .None
}

// Accepts nil and a partly connected pipe.
@(private)
pipe_destroy :: proc(p: ^Pipe) {
	if p == nil {return}
	sync.atomic_store(&p.stopping, true)
	if p.reader != nil {
		// A cancel can land before the reader's next read begins, so it is repeated until the reader ends.
		for !thread.is_done(p.reader) {
			if p.handle != nil {_ = w.CancelIoEx(p.handle, nil)}
			time.sleep(time.Millisecond)
		}
		thread.join(p.reader)
		thread.destroy(p.reader)
	}
	handle_close(&p.handle)
	handle_close(&p.server)
	handle_close(&p.read_event)
	handle_close(&p.write_event)
	delete(p.incoming)
	delete(p.delivered)
	free(p, p.allocator)
}
