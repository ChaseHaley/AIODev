package main

import "core:fmt"
import "core:strings"
import "core:time"

// Text for display that more than one feature shows: how long ago something was, and the last
// folder of a directory.

// A duration in the shortest unit that keeps it readable: "42s", "7m", "3h", "2d".
@(private)
status_age :: proc(at, now: time.Time) -> string {
	seconds := int(time.duration_seconds(time.diff(at, now)))
	switch {
	case seconds < 60:
		return fmt.tprintf("%ds", max(0, seconds))
	case seconds < 3600:
		return fmt.tprintf("%dm", seconds / 60)
	case seconds < 86400:
		return fmt.tprintf("%dh", seconds / 3600)
	}
	return fmt.tprintf("%dd", seconds / 86400)
}

// The last folder of a directory, or "" for none; a bare root such as "/" stays whole.
@(private, require_results)
folder_name :: proc(directory: string) -> string {
	path := strings.trim_right(directory, `\/`)
	if index := strings.last_index_any(path, `\/`); index >= 0 {return path[index + 1:]}
	return path != "" ? path : directory
}
