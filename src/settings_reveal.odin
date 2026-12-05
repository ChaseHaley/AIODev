package main

import "aio:settings"
import "aio:views"
import "core:strings"
import "cosmos:ui"

// How a reveal sets the settings search before it selects its row.
Reveal_Search :: enum {
	// Show every row, so a jump never inherits a search that hides the target.
	Clear,
	// Show only the caller's query, such as the shortcut key prefix.
	Scope,
	// Keep the current search, including across a reload.
	Preserve,
}

// Whether a reveal moves keyboard focus into the selected row, for a jump that wants typing next.
Reveal_Focus :: enum {
	None,
	Control,
}

// Parts of the page a command or the palette jumps to by name rather than by row. A section with
// an area shows that page section from its top; one with a palette key is listed in the palette's
// settings.
Settings_Section :: enum {
	None,
	Profiles,
	Link_Programs,
	Shortcuts,
	Colors,
}

Settings_Section_Info :: struct {
	title, palette_key: string,
	area:               Maybe(Settings_Area),
}

@(rodata)
SETTINGS_SECTIONS := [Settings_Section]Settings_Section_Info {
	.None          = {},
	.Profiles      = {
		title       = settings.GROUP_TITLE_PROFILES,
		palette_key = "profiles",
	},
	.Link_Programs = {
		title       = settings.GROUP_TITLE_LINK_PROGRAMS,
		palette_key = "link_programs",
	},
	.Shortcuts     = {area = .Shortcuts},
	.Colors        = {area = .Colors},
}

// The key prefix of the active theme's color rows.
SETTINGS_COLOR_PREFIX :: "colors."

// One settings row or section to show. Callers name their target and the policy; the reveal owns
// the order.
Settings_Reveal :: struct {
	key:         string,
	section:     Settings_Section,
	query:       string,
	search:      Reveal_Search,
	focus:       Reveal_Focus,
	message:     string,
	// Keep the page scrolled where it was, as a save on the page does.
	keep_scroll: bool,
}

// Shows the settings tab, creating and loading it when the app has none, then reveals its row.
settings_reveal :: proc(app: ^App, w: ^Window, reveal: Settings_Reveal) {
	shown := editor_open(app, w)
	if shown == nil || !settings_active(shown) {return}
	settings_reveal_page(&shown.editor, reveal)
}

// The order is the invariant: the search is settled before the filter rebuilds the page, and the
// target is selected after it, since a rebuild would otherwise select the first row.
settings_reveal_page :: proc(p: ^views.Editor, reveal: Settings_Reveal) {
	// Going to another setting leaves a conflict chain, dropping what it did not save.
	views.editor_chain_close(p)
	scroll := views.editor_scroll_lines(p)
	query, search := reveal.query, reveal.search
	if search == .Clear {
		query = ""
	} else if search == .Preserve {
		query = strings.clone(ui.field_string(&p.filter), context.temp_allocator)
	}
	ui.field_set(&p.filter, query)
	views.editor_filter(p)
	if area, shown := SETTINGS_SECTIONS[reveal.section].area.?; shown {
		views.editor_section_show(p, int(area))
	}
	target := settings_reveal_target(reveal)
	selected := target != nil && views.editor_reveal(p, target.?)
	if reveal.focus == .Control && selected {
		// Shortcut rows capture chords instead of typing, so they keep focus in the search.
		if row := views.editor_row(p); row != nil && row.kind != .Shortcut {views.editor_focus_row(p)}
	}
	if reveal.keep_scroll {views.editor_scroll_keep(p, scroll)}
	if reveal.message != "" {views.editor_message(p, reveal.message, false)}
}

// The row a reveal selects: a section's own target, the program groups editor, or the named row.
// Motion keys name rows of their own, so they reveal like any other row.
@(private)
settings_reveal_target :: proc(reveal: Settings_Reveal) -> Maybe(views.Reveal_Target) {
	section := reveal.section
	for info, candidate in SETTINGS_SECTIONS {
		if info.palette_key != "" && info.palette_key == reveal.key {section = candidate}
	}
	if section == .Profiles {return views.Reveal_Profiles{}}
	if section == .Link_Programs {return views.Reveal_Openers{}}
	if reveal.key == "" {return nil}
	if reveal.key == settings.PADDING_GROUPS_KEY {return views.Reveal_Program_Groups{}}
	if reveal.key == settings.QUICK_LABELS_KEY {return views.Reveal_Quick_Labels{}}
	if reveal.key == settings.SAVED_FILTERS_KEY {return views.Reveal_Saved_Filters{}}
	return views.Reveal_Row{reveal.key}
}

