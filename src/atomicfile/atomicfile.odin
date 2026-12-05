// Replaces a file whole, for readers that must never see half of it and for the Windows rename
// refusal described below.
package atomicfile

import "core:io"
import "core:log"
import "core:os"
import "core:strings"
import "core:time"

// A virus scanner or indexer can hold a file open for a moment after reading it, and Windows then
// refuses to read or rename it as Permission_Denied, which a truly unwritable file also reports. A
// replacement waits that out briefly.
@(private)
REPLACE_ATTEMPTS :: 20
@(private)
REPLACE_WAIT :: 10 * time.Millisecond

Replace_Result :: enum u8 {
	Replaced,
	// With `expected` set, the file no longer held it.
	Conflict,
	Failed,
}

// Writes `text` to a temporary file beside `path`, then renames it over `path`, so a reader never
// sees half a file. With `expected` set, the file must still hold exactly that text before every
// attempt and the replacement reports Conflict instead of overwriting an edit made meanwhile. The
// returned error belongs to Failed. The temporary file is gone either way.
@(require_results)
replace :: proc(path, text: string, expected: Maybe(string) = nil) -> (Replace_Result, os.Error) {
	file, create_error := os.create_temp_file(os.dir(path), ".aiodev-*")
	if create_error != nil {return .Failed, create_error}
	name := strings.clone(os.name(file), context.temp_allocator)
	// The caller reports the failure; a leftover temporary file is not worth replacing it.
	defer os.remove(name)
	written, write_error := os.write(file, transmute([]u8)text)
	sync_error := os.sync(file)
	close_error := os.close(file)
	if write_error != nil || sync_error != nil || close_error != nil {
		return .Failed, write_error != nil ? write_error : sync_error != nil ? sync_error : close_error
	}
	if written != len(text) {return .Failed, io.Error.Short_Write}
	for attempt in 1 ..= REPLACE_ATTEMPTS {
		if current, present := expected.?; present {
			read, read_error := os.read_entire_file(path, context.temp_allocator)
			if read_error != nil {
				if read_error == io.Error.Permission_Denied && attempt < REPLACE_ATTEMPTS {
					time.sleep(REPLACE_WAIT)
					continue
				}
				return .Failed, read_error
			}
			if string(read) != current {return .Conflict, nil}
		}
		rename_error := os.rename(name, path)
		if rename_error == nil {return .Replaced, nil}
		if rename_error != io.Error.Permission_Denied || attempt == REPLACE_ATTEMPTS {
			return .Failed, rename_error
		}
		time.sleep(REPLACE_WAIT)
	}
	return .Failed, io.Error.Unknown
}

// `replace`, reporting a failure only in the log: the callers are saves on a path nothing else
// reports, where losing the file costs state the app rebuilds anyway.
@(require_results)
replace_logged :: proc(path, text: string) -> bool {
	if _, err := replace(path, text); err != nil {
		log.errorf("replacing %s failed: %v", path, err)
		return false
	}
	return true
}
