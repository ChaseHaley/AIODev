package main

import "aio:layout"
import "aio:links"
import "aio:localpath"
import "core:log"
import "core:path/filepath"
import "core:strings"
import "core:unicode/utf8"
import "cosmos:weburl"
import "cosmos:ui"

// Files, folders and web pages pinned to a pane, tab, tab group or workspace, to reopen from the pane header.
// A pane's list lives with its content, so it follows the pane through every move between tabs and windows.
Document :: struct {
	// A web address, or an absolute local path.
	target: string,
	folder: bool `json:"folder,omitempty"`,
}

Document_Level :: enum {
	Pane,
	Tab,
	Group,
	Workspace,
}

Document_List :: [dynamic]Document

DOCUMENT_LEVEL_LIMIT :: 16
// Every path a link can resolve to fits, and so does any address worth pinning.
@(private)
DOCUMENT_TARGET_LIMIT :: links.TARGET_BYTES

// The lists one pane can see. A nil pane list means its content takes no pins of its own, and a nil group
// list that its tab is in no group.
Document_Scopes :: struct {
	pane, tab, group, workspace: ^Document_List,
}

Document_Row :: struct {
	document: Document,
	level:    Document_Level,
}

Document_Pin_Result :: enum {
	Pinned,
	Level_Full,
	Failed,
}

documents_destroy :: proc(list: ^Document_List) {
	for document in list {delete(document.target)}
	delete(list^)
	list^ = nil
}

@(require_results)
document_is_web :: proc(target: string) -> bool {return weburl.allowed(target)}

// Web addresses are case sensitive past the host, and local paths are not.
@(private, require_results)
document_same :: proc(a, b: string) -> bool {
	return document_is_web(a) ? a == b : strings.equal_fold(a, b)
}

@(private)
document_list_remove :: proc(list: ^Document_List, target: string) -> bool {
	for document, i in list {
		if document_same(document.target, target) {
			delete(document.target)
			ordered_remove(list, i)
			return true
		}
	}
	return false
}

@(private, require_results)
document_list_has :: proc(list: ^Document_List, target: string) -> bool {
	for document in list {if document_same(document.target, target) {return true}}
	return false
}

@(private, require_results)
document_list_append :: proc(list: ^Document_List, document: Document) -> bool {
	target, err := strings.clone(document.target)
	if err != nil {return false}
	if _, append_error := append(list, Document{target, document.folder}); append_error != nil {
		delete(target)
		log.error("storing a pinned document failed")
		return false
	}
	return true
}

// The name a row shows first, and what tells it apart from another of that name.
@(require_results)
document_label :: proc(document: Document, allocator := context.allocator) -> (name, detail: string) {
	if document_is_web(document.target) {
		rest := document.target[strings.index(document.target, "://") + 3:]
		end := strings.index_any(rest, "/?#")
		host, path := rest, ""
		if end >= 0 {host, path = rest[:end], rest[end:]}
		host = strings.trim_prefix(host, "www.")
		if path == "/" {path = ""}
		name, _ = strings.clone(host, allocator)
		detail, _ = strings.clone(path, allocator)
		return
	}
	trimmed := strings.trim_right(document.target, "\\/")
	// The folders nearest the file tell two of the same name apart; a row has no room for the rest.
	directory := filepath.dir(trimmed)
	start := len(directory)
	for _ in 0 ..< 2 {
		at := strings.last_index_any(directory[:start], "\\/")
		if at < 0 {start = 0; break}
		start = at
	}
	detail, _ = strings.clone(strings.trim_left(directory[start:], "\\/"), allocator)
	name, _ = strings.clone(filepath.base(trimmed), allocator)
	return
}

@(require_results)
document_icon :: proc(document: Document) -> ui.Icon {
	switch {
	case document_is_web(document.target):
		return .Globe
	case document.folder:
		return .Folder
	case markdown_is_path(document.target):
		return .Markdown
	}
	return .Document
}

// The lists `content` can see, wherever it is shown: a linked window's own workspace is a private
// view, so its tab, group and workspace are found through what the pane shows.
@(require_results)
document_scopes :: proc(app: ^App, content: layout.Content) -> (scopes: Document_Scopes, found: bool) {
	for workspace in app.workspaces {
		if !workspace_listed(workspace) {continue}
		for tab in workspace.tabs {
			if layout.find_content(&tab.tree, content) == layout.INVALID_NODE {continue}
			scopes = {pane = content_documents(app, content), tab = &tab.documents}
			scopes.workspace = &workspace.documents
			if group := tab_group_find(workspace, tab.group); group != nil {scopes.group = &group.documents}
			return scopes, true
		}
	}
	return {}, false
}

@(require_results)
document_scope_list :: proc(scopes: Document_Scopes, level: Document_Level) -> ^Document_List {
	switch level {
	case .Pane:
		return scopes.pane
	case .Tab:
		return scopes.tab
	case .Group:
		return scopes.group
	case .Workspace:
		return scopes.workspace
	}
	return nil
}

// Every document the pane can see, by level and then in each level's own order, which pinning appends
// to and dragging changes. A document pinned at several levels shows at its narrowest. The rows borrow
// from the lists.
@(require_results)
documents_visible :: proc(scopes: Document_Scopes, allocator := context.temp_allocator) -> []Document_Row {
	rows := make([dynamic]Document_Row, 0, len(Document_Level) * DOCUMENT_LEVEL_LIMIT, allocator)
	for level in Document_Level {
		list := document_scope_list(scopes, level)
		if list == nil {continue}
		next: for document in list {
			for row in rows {if document_same(row.document.target, document.target) {continue next}}
			append(&rows, Document_Row{document, level})
		}
	}
	return rows[:]
}

// Moves `target` within `level` to where `onto` stands: after it when moving down, before it when moving
// up, so a row dropped on another's slot takes it. Documents hidden at a narrower level keep their places
// relative to the rest.
@(require_results)
document_reorder :: proc(scopes: Document_Scopes, level: Document_Level, target, onto: string) -> bool {
	list := document_scope_list(scopes, level)
	if list == nil {return false}
	from, to := -1, -1
	for document, i in list {
		if document_same(document.target, target) {from = i}
		if document_same(document.target, onto) {to = i}
	}
	if from < 0 || to < 0 || from == to {return false}
	moved := list[from]
	if from < to {
		copy(list[from:to], list[from + 1:to + 1])
	} else {
		copy(list[to + 1:from + 1], list[to:from])
	}
	list[to] = moved
	return true
}

// Pins `document` at `level`. One the pane can already see moves there instead of appearing twice, and one
// already at `level` keeps its place there. A full level changes nothing.
@(require_results)
document_pin :: proc(
	scopes: Document_Scopes,
	level: Document_Level,
	document: Document,
) -> Document_Pin_Result {
	destination := document_scope_list(scopes, level)
	if destination == nil {return .Failed}
	present := document_list_has(destination, document.target)
	if !present && len(destination) >= DOCUMENT_LEVEL_LIMIT {return .Level_Full}
	// The caller's document may borrow from a list about to give it up, so the stored copy and the
	// destination's room exist before any list changes.
	target, err := strings.clone(document.target)
	if err != nil {return .Failed}
	if !present && reserve(destination, len(destination) + 1) != nil {
		delete(target)
		log.error("storing a pinned document failed")
		return .Failed
	}
	for other in Document_Level {
		if present && other == level {continue}
		if list := document_scope_list(scopes, other); list != nil {_ = document_list_remove(list, target)}
	}
	if present {
		delete(target)
		return .Pinned
	}
	append(destination, Document{target, document.folder})
	return .Pinned
}

document_remove :: proc(scopes: Document_Scopes, level: Document_Level, target: string) -> bool {
	list := document_scope_list(scopes, level)
	return list != nil && document_list_remove(list, target)
}

@(private, require_results)
document_valid :: proc(target: string) -> bool {
	if target == "" || len(target) > DOCUMENT_TARGET_LIMIT || !utf8.valid_string(target) {return false}
	return document_is_web(target) || localpath.local_absolute(target)
}

// Takes what a saved layout holds. A hand-edited or damaged entry never reaches an opener.
documents_restore :: proc(list: ^Document_List, saved: []Document) {
	for document in saved {
		if len(list) >= DOCUMENT_LEVEL_LIMIT {
			log.warn("ignoring saved documents past the level limit")
			return
		}
		if !document_valid(document.target) {
			log.warn("ignoring a saved document with an unusable target")
			continue
		}
		if !document_list_has(list, document.target) {_ = document_list_append(list, document)}
	}
}

@(require_results)
documents_copy :: proc(list: ^Document_List, from: []Document) -> bool {
	for document in from {
		if !document_list_append(list, document) {return false}
	}
	return true
}

// Gives `list` copies of the documents of `from` it lacks, after its own, as a tab takes its group's
// when the group goes and the tab stays. A full list takes no more.
documents_hand_down :: proc(list: ^Document_List, from: []Document) {
	own := len(list)
	merged: [DOCUMENT_LEVEL_LIMIT]Document
	joined, truncated := documents_handed_down(list[:], from, &merged)
	if !documents_copy(list, joined[min(own, len(joined)):]) {return}
	if truncated {log.warn("a tab's pinned links are full, so it took only some of its group's")}
}

// `own`, then the documents of `from` it lacks, as far as one level holds: what documents_hand_down
// would leave, changing neither. `truncated` reports that a document of `from` did not fit. The result
// borrows `own`, `from` and `buffer`, which holds a level.
@(require_results)
documents_handed_down :: proc(
	own, from: []Document,
	buffer: ^[DOCUMENT_LEVEL_LIMIT]Document,
) -> (
	joined: []Document,
	truncated: bool,
) {
	kept := min(len(own), DOCUMENT_LEVEL_LIMIT)
	copy(buffer[:kept], own)
	next: for document in from {
		for held in buffer[:kept] {if document_same(held.target, document.target) {continue next}}
		if kept >= DOCUMENT_LEVEL_LIMIT {
			truncated = true
			break
		}
		buffer[kept] = document
		kept += 1
	}
	return buffer[:kept], truncated
}
