package links

import "core:path/filepath"
import "core:strings"

// The extensions that name a Markdown note and an HTML page, as the paths AIODev opens look at them.
// A wikilink without an extension names a Markdown note.
MARKDOWN_EXTENSION :: ".md"
MARKDOWN_LONG_EXTENSION :: ".markdown"
@(rodata)
MARKDOWN_EXTENSIONS: [2]string = {MARKDOWN_EXTENSION, MARKDOWN_LONG_EXTENSION}
@(rodata)
HTML_EXTENSIONS: [2]string = {".html", ".htm"}

// Whether `path` ends with one of `extensions`, ignoring case.
@(require_results)
ends_with_extension :: proc(path: string, extensions: []string) -> bool {
	extension := filepath.ext(path)
	for candidate in extensions {
		if strings.equal_fold(extension, candidate) {return true}
	}
	return false
}
