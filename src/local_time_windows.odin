package main

import "core:sys/windows"
import "core:time"

// How many seconds local time is ahead of UTC at `now`, by the system's time zone and its daylight saving
// rules; 0 when Windows cannot say.
@(require_results)
local_offset_seconds :: proc(now: time.Time) -> i64 {
	utc_file: windows.FILETIME
	ticks := u64(time.to_unix_nanoseconds(now) / 100) + 116_444_736_000_000_000
	utc_file.dwLowDateTime, utc_file.dwHighDateTime = u32(ticks), u32(ticks >> 32)
	utc, local: windows.SYSTEMTIME
	if !windows.FileTimeToSystemTime(&utc_file, &utc) {return 0}
	if !windows.SystemTimeToTzSpecificLocalTime(nil, &utc, &local) {return 0}
	local_file: windows.FILETIME
	if !windows.SystemTimeToFileTime(&local, &local_file) {return 0}
	shifted := u64(local_file.dwHighDateTime) << 32 | u64(local_file.dwLowDateTime)
	// SYSTEMTIME drops what is under a millisecond, so the difference rounds to whole seconds.
	difference := i64(shifted) - i64(ticks)
	return (difference + (difference >= 0 ? 5_000_000 : -5_000_000)) / 10_000_000
}
