package main

import "aio:links"
import "aio:localpath"
import "aio:markdown"
import "cosmos:platform"
import "cosmos:weburl"
import "core:log"
import "core:path/filepath"
import "core:strings"

// Opening a target: one dispatch for terminal links, Markdown links, pinned documents and the
// Markdown picker. Each source turns its own spelling into a Target first; how sources differ lives
// in those constructors, not in copies of the dispatch.

// The system effects that hand a target over. start composes the real ones. An App without them,
// such as a test fixture that never installs a stub, refuses every target in every build rather than
// launching a browser or a file.
Target_Opener :: struct {
	url:     proc(uri: string) -> bool,
	file:    proc(path, approved: string) -> bool,
	// Starts a link program's command line as a window of its own, in `directory`.
	program: proc(command_line, directory: string) -> bool,
}

// nil means nothing there reads as a target, which leaves the input to its other uses. Strings
// borrow the caller's buffer for the synchronous call.
Target :: union {
	Web_Target,
	File_Target,
	Vault_Note_Target,
	Missing_Target,
}

// An allowed http(s) address.
Web_Target :: struct {
	uri: string,
}

// A local path; opening prepares it again, so a file that went away is reported then.
File_Target :: struct {
	path: string,
}

// An admitted local Markdown note; never dispatched to a system handler.
Vault_Note_Target :: struct {
	path: string,
}

// Text that reads as a local file that is not there.
Missing_Target :: struct {}

// Files a target opens in a Markdown pane instead of the system's handler, and what the Markdown
// picker offers. Explicit rendering (markdown.open, restored panes) accepts other safe files too.
@(private)
MARKDOWN_FILTER :: "*" + links.MARKDOWN_EXTENSION + ";*" + links.MARKDOWN_LONG_EXTENSION

// The extensions that name a Markdown note and an HTML page, as a target's path looks at them.
@(private, rodata)
MARKDOWN_EXTENSIONS: [2]string = {links.MARKDOWN_EXTENSION, links.MARKDOWN_LONG_EXTENSION}
@(private, rodata)
HTML_EXTENSIONS: [2]string = {".html", ".htm"}

@(private, require_results)
ends_with_extension :: proc(path: string, extensions: []string) -> bool {
	extension := filepath.ext(path)
	for candidate in extensions {
		if strings.equal_fold(extension, candidate) {return true}
	}
	return false
}

markdown_is_path :: proc(path: string) -> bool {
	return ends_with_extension(path, MARKDOWN_EXTENSIONS[:])
}

html_is_path :: proc(path: string) -> bool {
	return ends_with_extension(path, HTML_EXTENSIONS[:])
}

// Whether a file opens in a web pane rather than with the system's handler: an HTML file while
// pane.html_files is on, where web panes can run. An elevated AIODev cannot run them (WEB-8).
@(require_results)
html_opens_in_web :: proc(app: ^App, path: string) -> bool {
	return app.settings.pane.html_files && platform.webview_supported() && html_is_path(path)
}

// Where a local path opens: in a Markdown pane, in a web pane while html_opens_in_web admits it, else
// with the system's handler.
Target_Pane :: enum u8 {
	Markdown,
	Web,
	External,
}

@(require_results)
target_pane_kind :: proc(app: ^App, path: string) -> Target_Pane {
	if markdown_is_path(path) {return .Markdown}
	if html_opens_in_web(app, path) {return .Web}
	return .External
}

// The web pane address of a local HTML file, at `fragment` when it names one, in temporary memory.
@(require_results)
html_file_url :: proc(path, fragment: string) -> (string, bool) {
	url, ok := links.web_file_url_from_path(path, context.temp_allocator)
	if !ok || fragment == "" {return url, ok}
	joined, err := strings.concatenate({url, "#", fragment}, context.temp_allocator)
	return joined, err == nil
}

// A pinned document holds an allowed web address or a canonical local path, opened as a click on
// the link it came from would open it.
@(require_results)
target_from_document :: proc(document: string) -> Target {
	if document_is_web(document) {return Web_Target{document}}
	return File_Target{document}
}

// A Markdown link. A wikilink names a note in the document's vault (links.resolve_wiki); any other
// href is a web address or a URL-encoded path beside the document. A '#' fragment is link syntax in
// both, so it is split off before a local path resolves (a printed terminal path may contain '#'
// literally and keeps it) and comes back as the heading a Markdown file opens at: empty for none and
// for an Obsidian block reference '#^id', which opens the note at its top. An empty path is the
// document itself. The path borrows buffer and the heading borrows the link.
@(require_results)
target_from_link :: proc(
	link: markdown.Link,
	document_path: string,
	buffer: []u8,
) -> (
	target: Target,
	heading: string,
) {
	if !link.wiki && weburl.allowed(link.href) {return Web_Target{link.href}, ""}
	spelling := link.href
	if fragment := strings.index_byte(spelling, '#'); fragment >= 0 {
		spelling, heading = spelling[:fragment], spelling[fragment + 1:]
		if strings.has_prefix(heading, "^") {heading = ""}
	}
	path, ok := document_path, true
	switch {
	case link.wiki:
		path, ok = links.resolve_wiki(spelling, document_path, buffer)
	case spelling != "":
		path, ok = links.resolve_href(spelling, filepath.dir(document_path), localpath.local_hosts(), buffer)
	}
	if !ok {return Missing_Target{}, ""}
	return File_Target{path}, heading
}

target_open :: proc(app: ^App, w: ^Window, target: Target, heading := "") {
	switch t in target {
	case Web_Target:
		if app.settings.pane.web_links && platform.webview_supported() && w != nil {
			if web_open_focused(app, w, t.uri) {return}
		}
		if !target_open_url(app, t.uri) {notify(app, .Error, "Could not open the link.")}
	case File_Target:
		target_open_file(app, w, t.path, heading)
	case Vault_Note_Target:
		markdown_open_focused(app, w, t.path, "")
	case Missing_Target:
		target_unavailable(app)
	}
}

// Opens a Markdown link from the page at `path`: a web address or another file opens as a terminal link's
// target does. A heading in this same document comes back for the page to scroll to.
@(require_results)
target_open_link :: proc(
	app: ^App,
	w: ^Window,
	link: markdown.Link,
	path: string,
	buffer: []u8,
) -> (
	heading: string,
	same_document: bool,
) {
	target, link_heading := target_from_link(link, path, buffer)
	if file, local := target.(File_Target); local && path != "" && document_same(file.path, path) {
		return link_heading, true
	}
	target_open(app, w, target, link_heading)
	return "", false
}

target_unavailable :: proc(app: ^App) {
	notify(app, .Error, "That local file is not available.")
}

// The file at `path` prepared for opening, or a notice that it is not available.
@(private, require_results)
target_prepare :: proc(app: ^App, path: string) -> (localpath.Open_File, bool) {
	file, ok := localpath.prepare_open(path)
	if !ok {target_unavailable(app)}
	return file, ok
}

// The active file a confirmation asks before opening.
Pending_File :: struct {
	file: localpath.Open_File,
}

// A Markdown file opens in a pane, scrolled to `heading` when it names one, and an HTML file that
// html_opens_in_web admits in a web pane, at `heading`; any other file goes to the system, after a
// confirmation when its type is active.
@(private)
target_open_file :: proc(app: ^App, w: ^Window, path, heading: string) {
	file, ok := target_prepare(app, path)
	if !ok {return}
	if !file.confirm {
		switch target_pane_kind(app, file.target) {
		case .Markdown:
			markdown_open_focused(app, w, file.target, heading)
			localpath.open_file_destroy(&file)
			return
		case .Web:
			// As with a web link, a page that cannot be placed goes to the system instead.
			url, converted := html_file_url(file.target, heading)
			if converted && web_open_focused(app, w, url) {
				localpath.open_file_destroy(&file)
				return
			}
		case .External:
		}
	}
	target_open_prepared(app, w, &file)
}

// Hands a prepared file to the system instead of a pane, after the confirmation its type asks for.
// Takes the file.
@(private)
target_open_prepared :: proc(app: ^App, w: ^Window, file: ^localpath.Open_File) {
	if file.confirm {
		if !gesture_cancel(app, w) {localpath.open_file_destroy(file); return}
		confirmation_ask(app, w, Pending_File{file^}, extended = true, focus = .Cancel)
		return
	}
	defer localpath.open_file_destroy(file)
	if !target_open_approved(app, file.path, "") {notify(app, .Error, "Could not open the file.")}
}

pending_file_text :: proc(pending: Pending_File) -> Confirmation_Text {
	return {
		title = "Open this file?",
		body = filepath.base(pending.file.target),
		note = pending.file.target,
		label = "Open",
	}
}

@(private)
pending_file_finish :: proc(app: ^App, pending: Pending_File, accept: bool) {
	if accept && !target_open_approved(app, pending.file.path, pending.file.target) {
		notify(app, .Error, "Could not open the file.")
	}
}

pending_file_destroy :: proc(pending: ^Pending_File) {
	localpath.open_file_destroy(&pending.file)
}

@(private, require_results)
target_open_url :: proc(app: ^App, uri: string) -> bool {
	if app.opener.url == nil {
		log.error("a web target was opened without a composed opener")
		return false
	}
	if !app.opener.url(uri) {
		log.errorf("opening the web target failed: %s", uri)
		return false
	}
	return true
}

// Hands a file to the system instead of a pane, after the same preparation and confirmation.
target_open_external :: proc(app: ^App, w: ^Window, path: string) {
	file, ok := target_prepare(app, path)
	if !ok {return}
	target_open_prepared(app, w, &file)
}

// approved is the confirmed target, or empty when no confirmation was shown.
@(private, require_results)
target_open_approved :: proc(app: ^App, path, approved: string) -> bool {
	if app.opener.file == nil {
		log.warn("a file target was opened without a composed opener")
		return false
	}
	return app.opener.file(path, approved)
}
