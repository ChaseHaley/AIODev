package main

import "aio:layout"
import "cosmos:render"
import "core:fmt"
import "cosmos:ui"

// What each kind of pane content may do. A new kind fails to compile until it has an entry here, and
// its own branches in the switches over layout.Content_Kind.
Content_Policy :: struct {
	// A live runtime in app.sessions, keyed by the content id.
	owns_session:      bool,
	// Reports program status (OSC 7501) that status surfaces show: content_status.
	reports_status:    bool,
	// A shell runs behind it, which its own content menu and Reopen act on.
	shell:             bool,
	// The content menu offers it, so a pane header and Swap Pane Neovim reach it.
	menu:              bool,
	// The content menu's row for it, or empty when the profiles are its only row.
	menu_label:        string,
	// What choosing that row does.
	menu_action:       Profile_Menu_Action,
	// The row is checked, and disabled, while the pane shows the kind; one whose row opens a choice
	// instead (Markdown) stays enabled.
	menu_checked:      bool,
	// Sizes a text grid to its pane even while it has no session.
	grid:              bool,
	// One page per workspace, so the content id is always 0.
	one_per_workspace: bool,
	// May have a linked window.
	linkable:          bool,
	// Has a Links button and its own pinned links.
	documents:         bool,
	// Has a Commands button: saved commands type into it and run beside it (D-092).
	commands:          bool,
	// Shows a file, so it has Edit and Open in Default App buttons (D-094).
	file:              bool,
	// The badge a tab, float capsule or pane header shows for the content; terminals show their shell's
	// instead.
	icon:              ui.Icon,
	// What the kind is called where it has no title of its own.
	display_name:      string,
	// What app.view calls the kind.
	word:              string,
}

@(rodata)
CONTENT_POLICY := [layout.Content_Kind]Content_Policy {
	.Terminal = {
		owns_session = true, reports_status = true, shell = true, menu = true, linkable = true,
		documents = true, commands = true, display_name = "Terminal", word = "terminal",
	},
	.Settings = {one_per_workspace = true, icon = .Settings, display_name = "Settings", word = "settings"},
	.Markdown = {
		menu = true, menu_label = "Markdown file…", menu_action = .Markdown, linkable = true,
		documents = true, file = true, icon = .Markdown, display_name = "Markdown", word = "markdown",
	},
	.Changes = {linkable = true, icon = .Changes, display_name = "Agent changes", word = "changes"},
	.Web = {
		menu = true, menu_label = "Web pane", menu_action = .Web, menu_checked = true, linkable = true,
		documents = true, icon = .Globe, display_name = "Web", word = "web",
	},
	.Neovim = {
		reports_status = true, shell = true, menu = true, menu_label = "Neovim", menu_action = .Neovim,
		menu_checked = true, grid = true, linkable = true, icon = .Code, display_name = "Neovim",
		word = "neovim",
	},
}

// The title of content that does not title itself through a session.
@(require_results)
content_title :: proc(app: ^App, content: layout.Content) -> string {
	switch content.kind {
	case .Terminal:
	case .Settings:
		return CONTENT_POLICY[.Settings].display_name
	case .Markdown:
		if pane := markdown_find(app, content.id); pane != nil {return pane.title}
	case .Changes:
		return CONTENT_POLICY[.Changes].display_name
	case .Web:
		if pane := web_find(app, content.id); pane != nil {
			if pane.title != "" {return pane.title}
			if pane.host_label != "" {return pane.host_label}
			if pane.url != "" {return pane.url}
		}
		return CONTENT_POLICY[.Web].display_name
	case .Neovim:
		if pane := neovim_find(app, content.id); pane != nil {return neovim_title(pane)}
		return CONTENT_POLICY[.Neovim].display_name
	}
	return ""
}

// The title a pane shows: its session's name or reported title, else the content's own.
@(require_results)
content_pane_title :: proc(app: ^App, entry: ^Session_Entry, content: layout.Content) -> string {
	if entry != nil {return session_display_title(entry)}
	return content_title(app, content)
}

// What a pane's badge shows: an icon, or with none a keycap of the glyph or the image at atlas.
Content_Badge :: struct {
	icon:  ui.Icon,
	glyph: string,
	atlas: render.Rect,
}

// A session's program icon or shell badge `size` pixels square, else a web page's favicon once it has
// one, else the kind's icon: the badge the tab strip shows, so pane headers, the rail and float capsules
// show the same one.
@(require_results)
content_badge :: proc(
	app: ^App,
	entry: ^Session_Entry,
	content: layout.Content,
	size: f32,
) -> (
	badge: Content_Badge,
	result: render.Build_Status,
) {
	policy := CONTENT_POLICY[content.kind]
	if policy.owns_session {
		badge.glyph, badge.atlas, result = pane_icon(app, entry, size)
		return
	}
	badge.icon = policy.icon
	switch content.kind {
	case .Terminal, .Settings, .Markdown, .Changes:
	case .Web:
		if pane := web_find(app, content.id); pane != nil {
			badge.atlas, result = web_favicon_atlas(app, &pane.favicon)
			if badge.atlas.width > 0 {badge.icon = .None}
		}
	case .Neovim:
		atlas: render.Rect
		atlas, result = neovim_badge_atlas(app, size)
		if atlas.width > 0 {badge.icon, badge.atlas = .None, atlas}
	}
	return
}

// Where content lives, shown after its title. Sessions report their own directory.
@(require_results)
content_directory :: proc(app: ^App, content: layout.Content) -> string {
	switch content.kind {
	case .Terminal, .Settings:
	case .Markdown:
		if pane := markdown_find(app, content.id); pane != nil {return pane.directory}
	case .Changes:
		if pane := changes_find(app, content.id); pane != nil {return pane.directory}
	case .Web:
		if pane := web_find(app, content.id); pane != nil && pane.title != "" {return pane.host_label}
	case .Neovim:
		if pane := neovim_find(app, content.id); pane != nil {return neovim_directory(pane)}
	}
	return ""
}

pane_owns_session :: proc(kind: layout.Content_Kind) -> bool {
	return CONTENT_POLICY[kind].owns_session
}

pane_has_shell :: proc(kind: layout.Content_Kind) -> bool {
	return CONTENT_POLICY[kind].shell
}

content_reports_status :: proc(kind: layout.Content_Kind) -> bool {
	return CONTENT_POLICY[kind].reports_status
}

// The program status content reports: a Terminal pane's session, `session`, which the caller found; a
// Neovim pane's own status entry (WORK-548); nil for content that reports none.
@(require_results)
content_status :: proc(app: ^App, content: layout.Content, session: ^Session_Entry) -> ^Session_Entry {
	switch content.kind {
	case .Terminal:
		return session
	case .Settings, .Markdown, .Changes, .Web:
	case .Neovim:
		if app == nil {return nil}
		if pane := neovim_find(app, content.id); pane != nil {return &pane.status}
	}
	return nil
}

// The content's own pinned documents, or nil for a kind without them or content no longer running.
@(require_results)
content_documents :: proc(app: ^App, content: layout.Content) -> ^Document_List {
	switch content.kind {
	case .Terminal:
		if entry := session_find(app, content.id); entry != nil {return &entry.documents}
	case .Markdown:
		if pane := markdown_find(app, content.id); pane != nil {return &pane.documents}
	case .Web:
		if pane := web_find(app, content.id); pane != nil {return &pane.documents}
	case .Settings:
	case .Changes:
	case .Neovim:
	}
	return nil
}

// Why a kind offers no links, or empty for one that does.
@(require_results)
content_documents_notice :: proc(kind: layout.Content_Kind) -> string {
	policy := CONTENT_POLICY[kind]
	if policy.documents {return ""}
	return fmt.tprintf("%s has no links of its own.", policy.display_name)
}
