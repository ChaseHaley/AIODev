package procinfo

import "core:log"
import w "core:sys/windows"
import "core:time"

foreign import kernel32 "system:kernel32.lib"
foreign import ntdll "system:ntdll.lib"

// The exit code GetExitCodeProcess reports while a process runs.
@(private)
STILL_ACTIVE :: 259

@(private, default_calling_convention = "system")
foreign kernel32 {
	QueryFullProcessImageNameW :: proc(
		hProcess: w.HANDLE,
		dwFlags: w.DWORD,
		lpExeName: w.LPWSTR,
		lpdwSize: ^w.DWORD,
	) -> w.BOOL ---
}

@(private, default_calling_convention = "system")
foreign ntdll {
	NtGetNextProcess :: proc(
		ProcessHandle: w.HANDLE,
		DesiredAccess: w.ACCESS_MASK,
		HandleAttributes: w.ULONG,
		Flags: w.ULONG,
		NewProcessHandle: ^w.HANDLE,
	) -> w.NTSTATUS ---
}

// The processes in `roots` and every process below them, in the order process_snapshot lists them
// (the order the system created them). The snapshot gathers every thread of every process and takes
// several milliseconds; this visits only the processes this one may query, which those a pane
// starts are, reading each one's parent, and names only the ones below the roots.
@(require_results)
process_tree :: proc(roots: []u32, allocator := context.allocator) -> ([]Process_Info, Error) {
	Visited :: struct {
		id, parent: u32,
	}
	visited := make([dynamic]Visited, allocator)
	defer delete(visited)
	current: w.HANDLE
	for {
		next: w.HANDLE
		if NtGetNextProcess(current, w.PROCESS_QUERY_LIMITED_INFORMATION, 0, 0, &next) != 0 {break}
		if current != nil {close_process(current)}
		current = next
		basic: w.PROCESS_BASIC_INFORMATION
		size: u32
		if w.NtQueryInformationProcess(current, .ProcessBasicInformation, &basic, size_of(basic), &size) != 0 {
			continue
		}
		info := Visited{u32(basic.UniqueProcessId), u32(basic.InheritedFromUniqueProcessId)}
		if _, err := append(&visited, info); err != nil {close_process(current); return nil, .Out_Of_Memory}
	}
	if current != nil {close_process(current)}
	parents := make(map[u32]u32, len(visited), allocator)
	defer delete(parents)
	for p in visited {parents[p.id] = p.parent}
	list := make([dynamic]Process_Info, allocator)
	success := false
	defer if !success {
		for p in list {delete(p.executable, allocator)}
		delete(list)
	}
	for p in visited {
		if !process_below(parents, p.id, roots, len(visited)) {continue}
		process := w.OpenProcess(w.PROCESS_QUERY_LIMITED_INFORMATION, false, p.id)
		if process == nil {continue}
		buffer: [4096]u16
		length := w.DWORD(len(buffer))
		named := bool(QueryFullProcessImageNameW(process, 0, raw_data(buffer[:]), &length))
		close_process(process)
		if !named {continue}
		path := buffer[:length]
		name := path
		for c, i in path {if c == '\\' {name = path[i + 1:]}}
		executable, conversion_error := w.utf16_to_utf8(name, allocator)
		if conversion_error != nil {return nil, .Out_Of_Memory}
		if _, err := append(&list, Process_Info{p.id, p.parent, executable}); err != nil {
			delete(executable, allocator)
			return nil, .Out_Of_Memory
		}
	}
	tree, err := make([]Process_Info, len(list), allocator)
	if err != nil {return nil, .Out_Of_Memory}
	copy(tree, list[:])
	delete(list)
	success = true
	return tree, .None
}

// Whether `id` is one of `roots` or below one, following at most `limit` parents.
@(private)
process_below :: proc(parents: map[u32]u32, id: u32, roots: []u32, limit: int) -> bool {
	current := id
	for _ in 0 ..= limit {
		for root in roots {if current == root {return true}}
		parent, found := parents[current]
		if !found || parent == 0 || parent == current {return false}
		current = parent
	}
	return false
}

@(require_results)
process_snapshot :: proc(allocator := context.allocator) -> ([]Process_Info, Error) {
	handle := w.CreateToolhelp32Snapshot(w.TH32CS_SNAPPROCESS, 0)
	if handle == w.INVALID_HANDLE_VALUE {
		log.errorf("CreateToolhelp32Snapshot failed: %v", w.GetLastError())
		return nil, .Read
	}
	defer if !bool(w.CloseHandle(handle)) {log.errorf("CloseHandle failed: %v", w.GetLastError())}
	list := make([dynamic]Process_Info, allocator)
	success := false
	defer if !success {
		for p in list {delete(p.executable, allocator)}
		delete(list)
	}
	entry := w.PROCESSENTRY32W {
		dwSize = size_of(w.PROCESSENTRY32W),
	}
	if !bool(w.Process32FirstW(handle, &entry)) {
		log.errorf("Process32FirstW failed: %v", w.GetLastError())
		return nil, .Read
	}
	for {
		length := 0
		for length < len(entry.szExeFile) && entry.szExeFile[length] != 0 {length += 1}
		name, conversion_error := w.utf16_to_utf8(entry.szExeFile[:length], allocator)
		if conversion_error != nil {return nil, .Out_Of_Memory}
		_, err := append(&list, Process_Info{entry.th32ProcessID, entry.th32ParentProcessID, name})
		if err != nil {delete(name, allocator); return nil, .Out_Of_Memory}
		if !bool(w.Process32NextW(handle, &entry)) {
			if w.GetLastError() != w.ERROR_NO_MORE_FILES {
				log.errorf("Process32NextW failed: %v", w.GetLastError())
				return nil, .Read
			}
			break
		}
	}
	snapshot, err := make([]Process_Info, len(list), allocator)
	if err != nil {return nil, .Out_Of_Memory}
	copy(snapshot, list[:])
	delete(list)
	success = true
	return snapshot, .None
}

process_snapshot_destroy :: proc(snapshot: []Process_Info, allocator := context.allocator) {
	for p in snapshot {delete(p.executable, allocator)}
	delete(snapshot, allocator)
}

// The full image path of a process the snapshot named as root's child or descendant. Snapshot
// parent IDs are never cleared, so a process created before root may name root's reused ID
// without being its descendant; those, exited processes and denied access return no path.
@(require_results)
process_image :: proc(id, root: u32, allocator := context.allocator) -> (string, bool) {
	process, opened := open_descendant(id, root)
	if !opened {return "", false}
	defer close_process(process)
	buffer: [4096]u16
	length := w.DWORD(len(buffer))
	if !bool(QueryFullProcessImageNameW(process, 0, raw_data(buffer[:]), &length)) {return "", false}
	path, err := w.utf16_to_utf8(buffer[:length], allocator)
	return path, err == nil
}

// The command line arguments of root's child or descendant, under the same guard as process_image.
// The caller deletes each argument and the slice.
@(require_results)
process_arguments :: proc(id, root: u32, allocator := context.allocator) -> ([]string, bool) {
	process, opened := open_descendant(id, root)
	if !opened {return nil, false}
	defer close_process(process)
	// ProcessCommandLineInformation: a UNICODE_STRING followed by its characters. Needs Windows 8.1.
	COMMAND_LINE_CLASS :: w.PROCESS_INFO_CLASS(60)
	STATUS_INFO_LENGTH_MISMATCH :: 0xC0000004
	size: u32
	status := w.NtQueryInformationProcess(process, COMMAND_LINE_CLASS, nil, 0, &size)
	if status != STATUS_INFO_LENGTH_MISMATCH || size < size_of(w.UNICODE_STRING) || size > 1 << 17 {
		return nil, false
	}
	// The query refuses a misaligned buffer, and temporary memory hands out bytes at any address.
	buffer := make([]u64, (size + 7) / 8, context.temp_allocator)
	if w.NtQueryInformationProcess(process, COMMAND_LINE_CLASS, raw_data(buffer), size, &size) != 0 {
		return nil, false
	}
	line := (^w.UNICODE_STRING)(raw_data(buffer))
	wide := make([]u16, int(line.Length / 2) + 1, context.temp_allocator)
	copy(wide, line.Buffer[:line.Length / 2])
	count: i32
	argv := w.CommandLineToArgvW(w.wstring(raw_data(wide)), &count)
	if argv == nil {return nil, false}
	defer w.LocalFree(argv)
	arguments := make([]string, int(count), allocator)
	for i in 0 ..< int(count) {
		value, err := w.wstring_to_utf8(argv[i], -1, allocator)
		if err != nil {
			for a in arguments[:i] {delete(a, allocator)}
			delete(arguments, allocator)
			return nil, false
		}
		arguments[i] = value
	}
	return arguments, true
}

// The current directory of root or its descendant, under the same guard as process_image, read
// from the process's parameters the way WezTerm does. PowerShell's Set-Location does not change
// it; a shell reports that directory through OSC 7 instead. WoW64 processes return no directory.
@(require_results)
process_directory :: proc(id, root: u32, allocator := context.allocator) -> (string, bool) {
	process, opened := open_descendant(id, root, w.PROCESS_QUERY_INFORMATION | w.PROCESS_VM_READ)
	if !opened {return "", false}
	defer close_process(process)
	machine, native: w.USHORT
	if !bool(w.IsWow64Process2(process, &machine, &native)) || machine != 0 {return "", false}
	basic: w.PROCESS_BASIC_INFORMATION
	size: u32
	status := w.NtQueryInformationProcess(process, .ProcessBasicInformation, &basic, size_of(basic), &size)
	if status != 0 || basic.PebBaseAddress == nil {return "", false}
	// PEB.ProcessParameters and RTL_USER_PROCESS_PARAMETERS.CurrentDirectory.DosPath on 64-bit Windows.
	when size_of(uintptr) != 8 {return "", false}
	PARAMETERS_OFFSET :: 0x20
	DIRECTORY_OFFSET :: 0x38
	parameters: uintptr
	peb := uintptr(basic.PebBaseAddress)
	if !read_memory(process, peb + PARAMETERS_OFFSET, &parameters, size_of(parameters)) || parameters == 0 {
		return "", false
	}
	path: w.UNICODE_STRING
	if !read_memory(process, parameters + DIRECTORY_OFFSET, &path, size_of(path)) ||
	   path.Length == 0 || path.Length % 2 != 0 || path.Buffer == nil {
		return "", false
	}
	wide := make([]u16, int(path.Length / 2), context.temp_allocator)
	if !read_memory(process, uintptr(path.Buffer), raw_data(wide), int(path.Length)) {return "", false}
	// DosPath keeps a trailing separator; a drive root keeps its own.
	length := len(wide)
	if length > 3 && wide[length - 1] == '\\' {length -= 1}
	directory, err := w.utf16_to_utf8(wide[:length], allocator)
	return directory, err == nil
}

@(private, require_results)
read_memory :: proc(process: w.HANDLE, address: uintptr, buffer: rawptr, size: int) -> bool {
	read: w.SIZE_T
	ok := w.ReadProcessMemory(process, rawptr(address), buffer, w.SIZE_T(size), &read)
	return bool(ok) && int(read) == size
}

// When a descendant of `root` started.
@(require_results)
process_started :: proc(id, root: u32) -> (time.Time, bool) {
	process, opened := open_descendant(id, root)
	if !opened {return {}, false}
	defer close_process(process)
	return process_created(process)
}

// When a running descendant of `root` started; false once it has exited, even while someone still
// holds a handle to it.
@(require_results)
process_alive :: proc(id, root: u32) -> (time.Time, bool) {
	process, opened := open_descendant(id, root)
	if !opened {return {}, false}
	defer close_process(process)
	code: w.DWORD
	if !bool(w.GetExitCodeProcess(process, &code)) || code != STILL_ACTIVE {return {}, false}
	return process_created(process)
}

@(private, require_results)
process_created :: proc(process: w.HANDLE) -> (time.Time, bool) {
	created, unused: w.FILETIME
	if !bool(w.GetProcessTimes(process, &created, &unused, &unused, &unused)) {
		log.errorf("GetProcessTimes failed: %v", w.GetLastError())
		return {}, false
	}
	// FILETIME counts 100 ns intervals from 1601; Unix time starts 11,644,473,600 seconds later.
	return time.unix(0, (i64(filetime(created)) - 116_444_736_000_000_000) * 100), true
}

// Whether this process runs with an administrator's full token. A token that cannot be read counts
// as elevated, so a caller guarding against elevation fails closed.
@(require_results)
process_elevated :: proc() -> bool {
	token: w.HANDLE
	if !bool(w.OpenProcessToken(w.GetCurrentProcess(), w.TOKEN_QUERY, &token)) {
		log.errorf("OpenProcessToken failed: %v", w.GetLastError())
		return true
	}
	defer close_process(token)
	elevated, size: w.DWORD
	if !bool(w.GetTokenInformation(token, .TokenElevation, &elevated, size_of(elevated), &size)) {
		log.errorf("GetTokenInformation failed: %v", w.GetLastError())
		return true
	}
	return elevated != 0
}

@(private, require_results)
open_descendant :: proc(
	id, root: u32,
	access: u32 = w.PROCESS_QUERY_LIMITED_INFORMATION,
) -> (w.HANDLE, bool) {
	process := w.OpenProcess(access, false, id)
	if process == nil {return nil, false}
	shell := w.OpenProcess(w.PROCESS_QUERY_LIMITED_INFORMATION, false, root)
	if shell == nil {close_process(process); return nil, false}
	defer close_process(shell)
	created, shell_created, unused: w.FILETIME
	if !bool(w.GetProcessTimes(process, &created, &unused, &unused, &unused)) ||
	   !bool(w.GetProcessTimes(shell, &shell_created, &unused, &unused, &unused)) {
		log.errorf("GetProcessTimes failed: %v", w.GetLastError())
		close_process(process)
		return nil, false
	}
	if filetime(created) < filetime(shell_created) {close_process(process); return nil, false}
	return process, true
}

@(private)
filetime :: proc(time: w.FILETIME) -> u64 {
	return u64(time.dwHighDateTime) << 32 | u64(time.dwLowDateTime)
}

@(private)
close_process :: proc(process: w.HANDLE) {
	if !bool(w.CloseHandle(process)) {log.errorf("CloseHandle failed: %v", w.GetLastError())}
}
