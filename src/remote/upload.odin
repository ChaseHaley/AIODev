package remote

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:time"

// Images a phone attaches to a prompt (WORK-691), saved under the data folder so the pane's agent
// can read them by path.

UPLOAD_DIR :: "remote-uploads"
// An agent reads an attached image when its prompt is sent. Older uploads are removed as new ones
// arrive, so the folder does not grow without bound.
UPLOAD_KEEP :: 7 * 24 * time.Hour

@(private)
UPLOAD_PREFIX :: "aiodev-"

Upload_Error :: enum u8 {
	None,
	Not_Image,
	Write_Failed,
}

// The extension of a PNG, JPEG, GIF or WebP image, read from its signature; "" for anything else.
@(require_results)
image_extension :: proc(data: []u8) -> string {
	s := string(data)
	switch {
	case strings.has_prefix(s, "\x89PNG\r\n\x1a\n"):
		return "png"
	case strings.has_prefix(s, "\xff\xd8\xff"):
		return "jpg"
	case strings.has_prefix(s, "GIF87a") || strings.has_prefix(s, "GIF89a"):
		return "gif"
	case len(s) >= 12 && s[:4] == "RIFF" && s[8:12] == "WEBP":
		return "webp"
	}
	return ""
}

// Saves an image as `<dir>/aiodev-<UTC yyyymmdd-hhmmss>-<seq>.<ext>`, after removing uploads older
// than UPLOAD_KEEP, and returns the saved file's path.
@(require_results)
upload_save :: proc(
	dir: string,
	data: []u8,
	seq: u64,
	now: time.Time,
	allocator := context.allocator,
) -> (
	path: string,
	err: Upload_Error,
) {
	ext := image_extension(data)
	if ext == "" {return "", .Not_Image}
	if os.mkdir_all(dir) != nil {return "", .Write_Failed}
	upload_prune(dir, now)
	year, month, day := time.date(now)
	hour, minute, second := time.clock_from_time(now)
	name := fmt.tprintf(
		"%s%04d%02d%02d-%02d%02d%02d-%d.%s",
		UPLOAD_PREFIX,
		year,
		int(month),
		day,
		hour,
		minute,
		second,
		seq,
		ext,
	)
	full, join_err := filepath.join({dir, name}, allocator)
	if join_err != nil {return "", .Write_Failed}
	if os.write_entire_file(full, data) != nil {
		delete(full, allocator)
		return "", .Write_Failed
	}
	return full, .None
}

// Removes the uploads in `dir` last written before `now - UPLOAD_KEEP`; other files stay.
upload_prune :: proc(dir: string, now: time.Time) {
	files, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if err != nil {return}
	cutoff := time.time_add(now, -UPLOAD_KEEP)
	for file in files {
		if file.type != .Regular || !strings.has_prefix(file.name, UPLOAD_PREFIX) {continue}
		if time.diff(file.modification_time, cutoff) > 0 {_ = os.remove(file.fullpath)}
	}
}
