package views

import "cosmos:colour"
import "aio:commands"
import "cosmos:fuzzy"
import "cosmos:input"
import "cosmos:platform"
import "cosmos:render"
import "aio:settings"
import "base:runtime"
import "core:fmt"
import "core:math"
import "core:strconv"
import "core:strings"
import "cosmos:ui"

Row_Kind :: enum {
	Text,
	Integer,
	Number,
	Toggle,
	Choice,
	Color,
	Optional_Color,
	Shortcut,
	Action,
	// One row per profile, its inline editor and the add row.
	Profile,
	Process_Group,
	Profile_Add,
	// A PNG path with a Clear button and a preview: a profile's or a link program's Icon.
	Icon_File,
	// A link program's table line; its fields are ordinary rows that name it in `opener`.
	Opener,
	// A quick label's table line; its fields are ordinary rows that name it in `label`.
	Quick_Label,
	// A saved filter's table line; its fields are ordinary rows that name it in `filter`.
	Saved_Filter,
	// The Motion section: a context's header, and the field that opens the curve popover.
	Motion_Context,
	Curve,
	// The theme filmstrip, a row three page lines tall.
	Theme_Strip,
}

// What saving an action or theme row asks the page owner to do. Rows are still found, searched and
// revealed by key; the action alone says what they run.
Page_Action :: enum {
	None,
	Theme_Name,
	Theme_Rename,
	Theme_Duplicate,
	Theme_Delete,
	Theme_Export,
	Theme_Color,
	Theme_Glass,
	Opener_Add,
	Label_Add,
	Label_Reset,
	Filter_Add,
}

// Facts the profile table draws beside a row. Ordinary settings rows leave these unset.
Editor_Row_Flag :: enum {
	Default,
	Hidden,
	// The profile already has an explicit profile.order entry.
	Listed,
	// A profile found on this machine.
	Builtin,
	// A profile Settings may not delete (settings.profile_can_remove is false).
	Protected,
	// The choices come from installed themes or fonts, not the schema, so search leaves them out as the
	// palette does.
	Live_Choices,
	// A Browse button beside the field chooses a PNG with the system's file dialog.
	Browse_Icon,
}

// Strings, `choices` and `choice_labels` are owned by the editor. `choice_labels`, when present,
// is what each choice displays; the choice itself is the saved value. An empty optional color has no
// color at all. Profile rows also own `profile`, `badge`, `detail` (extra search text) and `note`
// (an inline problem), and a color board tile shows `badge` as its short label; link program rows
// own `opener`, the ID of the program they belong to.
Editor_Row :: struct {
	key, title, description, value, default_value: string,
	// Search terms that do not change the displayed title or description.
	keywords:                                      string,
	// A color row: the key other colors name it by, the key of the color it follows ("" when it holds its
	// own color) and the same for its base theme. `value` is the color it shows either way.
	ref, link, default_link:                       string,
	// A color row whose empty value is a color of its own, none, so other colors may follow it.
	clear:                                         bool,
	group:                                         int,
	kind:                                          Row_Kind,
	minimum, maximum:                              f64,
	// The rounding of a numeric row; zero rounds by kind.
	step:                                          f64,
	// A choice whose popup has a filter field, such as a font picker.
	searchable:                                    bool,
	// A choice whose value is any combination of `choices`: bit i of `choice_mask` is choices[i].
	// The page edits the bits; its owner saves their names.
	multiple:                                      bool,
	choice_mask:                                   u32,
	choices, choice_labels:                        []string,
	// The narrowest the dropdown gets, in DIPs; zero follows the field.
	choice_min_width:                              f32,
	// The dropdown carries the Show all fonts switch, which reports .Font_Filter.
	font_filter:                                   bool,
	show_all_fonts:                                bool,
	shortcut_mode:                                 Shortcut_Mode,
	action:                                        Page_Action,
	profile, badge, detail, note:                  string,
	// The profile field an inline profile row edits.
	profile_field:                                 Maybe(settings.Profile_Field),
	opener:                                        string,
	// The link program field an inline row edits.
	opener_field:                                  Maybe(settings.Opener_Field),
	// The image a profile's or link program's line and Icon row show, which its owner sets before each
	// draw; empty draws the row's own glyph or badge.
	icon_atlas:                                    render.Rect,
	flags:                                         bit_set[Editor_Row_Flag],
	process: int,
	process_field: Process_Field,
	// The quick label a table line or field row belongs to, counted from 1 in page order, and the
	// field a row edits; zero and None for every other row.
	label:         int,
	label_field:   Label_Field,
	// The saved filter a table line or field row belongs to, counted from 1 in page order, and the
	// field a row edits; zero and None for every other row.
	filter:        int,
	filter_field:  Filter_Field,
	// The id of the saved filter a table line stands for, which every edit writes back unchanged.
	filter_id:     string,
	// The Motion section part this row is, for `motion_context`. A field row is `motion_inherited`
	// when its context leaves the field to a parent or the built-in fallback.
	motion_part:      Motion_Part,
	motion_context:   settings.Motion_Context,
	motion_inherited: bool,
	// Where the description breaks at the page's width (editor_wrap.odin).
	wrap:             Description_Wrap,
}

// A command shortcut holds several comma-separated alternatives; a Single chord such as the leader
// holds one.
Shortcut_Mode :: enum {
	Alternatives,
	Single,
}

Editor_Group :: struct {
	title: string,
	// The Profiles group draws column captions on its header line.
	table: bool,
	// The page section the group belongs to, and its place among that section's groups; groups of
	// equal rank keep the order they were added in.
	section, rank: int,
}

// One page line: a group header, with its matching row count, when row is -1. Headers are never selected.
// A shortcut row a search matched carries the matched alternative and parts.
Editor_Item :: struct {
	group, row, count: int,
	// A row taller than one line lists a line per `part`, counting from 0 at its first.
	part:              int,
	shortcut:          Shortcut_Highlight,
	// The label of the choice the search matched when the row's own text did not; drawn after the title.
	value:             string,
}

// Keyboard focus as readers see it: the search field, the selected row's control, its key-position
// switch, Reset to Defaults, or nothing in particular after a click on the page itself, as a browser
// leaves the page focused. It is derived from Editor_Mode by editor_focus.
Editor_Focus :: enum {
	Search,
	Control,
	Positions,
	Reset_All,
	Page,
}

Editor_Popup :: enum {
	None,
	Choice,
	Color,
	Shortcuts,
	Curve,
}

// What the page is doing, one state at a time. Each state carries what is valid only in it, so a
// capture cannot run under a popup, a colour drag cannot outlive its picker and the profile menu
// cannot open over a list. editor_mode_set is the only writer. Reordering rows is Editor_Order.
Editor_Mode :: union #no_nil {
	Editor_Browsing,
	Editor_Editing,
	Editor_Positions,
	Editor_Reset_All,
	Editor_Page,
	Editor_Shortcut,
	Editor_Choice_Popup,
	Editor_Color_Popup,
	Editor_Curve_Popup,
	Editor_Profile_Menu,
}

// The search field has the keyboard; `selecting` while the pointer drags a selection in it.
Editor_Browsing :: struct {
	selecting: bool,
}

// The selected row's control has the keyboard.
Editor_Editing :: struct {
	drag: Editing_Drag,
}

Editing_Drag :: enum {
	None,
	// The pointer drags a selection in the value field.
	Value,
	Slider,
}

Editor_Positions :: struct {}

Editor_Reset_All :: struct {}

// Nothing on the page has the keyboard: typing goes nowhere, Tab resumes from the selected row and
// Ctrl+F returns to the search.
Editor_Page :: struct {}

// A shortcut row's field has the keyboard; `capture` records chords or lists the alternatives.
Editor_Shortcut :: struct {}

// The selected row's dropdown is open; `dropdown` keeps what it shows.
Editor_Choice_Popup :: struct {
	// The color board's source dropdown, whose options belong to the board rather than the row.
	link: bool,
}

Editor_Color_Popup :: struct {
	drag: Color_Drag,
}

Color_Drag :: enum {
	None,
	Wheel,
	Ramp,
}

// The curve popover of the selected Curve row; `drag` while the pointer holds a handle or the bounce,
// `naming` while the keyboard edits the shown curve's name.
Editor_Curve_Popup :: struct {
	drag:   Curve_Drag,
	naming: bool,
}

Editor_Profile_Menu :: struct {}

Order_Kind :: enum {
	Profiles,
	Process_Groups,
	Openers,
	Quick_Labels,
	Saved_Filters,
}

// A reorder drag, then its blocks easing into place once it ends. Nil while nothing reorders;
// profile_positions has entries only while Dragging or Settling. The order_ procs write it, and a label move
// renames its label entries (label_positions_follow).
Editor_Order :: union {
	Order_Dragging,
	Order_Settling,
}

Order_Dragging :: struct {
	block:        Order_Block,
	// The grabbed block's index among the blocks, and the insertion slot a drop saves.
	from, target: int,
	// The pointer's line offset inside the grabbed block.
	grab:         f32,
}

// The grabbed block: a profile or link program, whose owned ID a drop hands to its request, or a
// process group.
Order_Block :: union #no_nil {
	Order_Profile,
	Order_Group,
	Order_Opener,
	Order_Label,
	Order_Filter,
}

Order_Profile :: struct {
	id: string,
}

Order_Group :: struct {
	id: int,
}

Order_Opener :: struct {
	id: string,
}

Order_Label :: struct {
	id: int,
}

Order_Filter :: struct {
	id: int,
}

Order_Settling :: struct {
	kind: Order_Kind,
}

// The profile table's sub-controls, in Tab and Left/Right order.
Profile_Control :: enum {
	Radio,
	Hidden,
	Expand,
	Duplicate,
	Remove,
	More,
}

// A profile write the page owner must perform. Expansion and collapse stay inside the editor; these
// requests describe a mutation for the page owner.
Profile_Action :: enum {
	Default,
	Duplicate,
	Remove,
}

// A write the page owner performs, named by the outcome that reports it. The owner takes it with
// editor_request_take as it handles that outcome, so a request never outlives it. Strings are owned.
Editor_Request :: union {
	Profile_Request,
	Profile_Hidden_Request,
	Profile_Order_Request,
	Process_Remove_Request,
	Label_Edit,
	Filter_Edit,
	Opener_Remove_Request,
	Opener_Order_Request,
	Icon_Browse_Request,
}

Profile_Request :: struct {
	action: Profile_Action,
	id:     string,
}

Profile_Hidden_Request :: struct {
	id:     string,
	hidden: bool,
}

Profile_Order_Request :: struct {
	id:   string,
	slot: int,
}

Process_Remove_Request :: struct {
	group: int,
}

Opener_Remove_Request :: struct {
	id: string,
}

// Moves link program `id` into the gap before `slot`, counted among the programs before the move.
Opener_Order_Request :: struct {
	id:   string,
	slot: int,
}

// Choose a PNG for row `key` with the system's file dialog. `value` is the field's text when the
// button was pressed, which names the dialog's starting folder.
Icon_Browse_Request :: struct {
	key, value: string,
}

// A profile block's drawn first line while rows reorder. Like the tab strip's positions, the grabbed
// block follows the pointer and the others ease into place; entries exist from a reorder drag's start
// until every block settles.
Profile_Position :: struct {
	id:       string,
	position: ui.Motion,
	lifted:   bool,
}

// The settings text a page shows; nil is Closed. The revision_ procs below own its transitions.
// Current matches the latest revision the page received; whether it has pending work is derived by
// editor_draft. Stale keeps that work and the older text when publication cannot reach it, so a save
// checks the older text rather than overwriting a newer file.
Editor_Revision :: union {
	Editor_Current,
	Editor_Stale,
}

Editor_Current :: struct {
	source: string,
}

Editor_Stale :: struct {
	source: string,
	reason: Editor_Stale_Reason,
}

Editor_Stale_Reason :: enum {
	// The file no longer holds the page's text: an external edit, found when a save checks the file.
	Changed_Outside,
	// Adopting the revision would drop a draft: its row is gone, or its program groups changed.
	Draft_Conflict,
	// Building the replacement page failed.
	Refresh_Failed,
}

// The revision a page shows and saves against, and whether it fell behind the file.
Page_Revision_State :: struct {
	revision: Editor_Revision,
}

editor_loaded :: proc(p: ^Editor) -> bool {
	return p.revision != nil
}

// The text the page shows and saves against; empty for a closed page.
editor_source :: proc(p: ^Editor) -> string {
	switch r in p.revision {
	case Editor_Current:
		return r.source
	case Editor_Stale:
		return r.source
	}
	return ""
}

// Takes ownership of the text only after a replacement page is built.
editor_revision_open :: proc(p: ^Editor, source: string) {
	editor_revision_close(p)
	p.revision = Editor_Current{source}
}

editor_revision_close :: proc(p: ^Editor) {
	delete(editor_source(p))
	p.revision = nil
}

// Records the first revision the page missed, retaining its source and pending work. A prompt about
// the old revision ends with it.
editor_revision_stale :: proc(p: ^Editor, reason: Editor_Stale_Reason) {
	if !editor_loaded(p) {return}
	editor_theme_delete_disarm(p)
	if _, stale := p.revision.(Editor_Stale); stale {return}
	p.revision = Editor_Stale{editor_source(p), reason}
}

// Pending work in the selected field, a shortcut capture, a curve edit or the program groups.
editor_draft :: proc(p: ^Editor) -> bool {
	row := editor_row(p)
	return p.process_dirty || p.motion_curve_edited || editor_capturing(p) ||
		(row != nil && ui.field_string(&p.value) != row.value)
}

// The settings page shown in a settings tab. Only the selected row is edited; its pending value lives
// in `value` until it is saved. Profile, program group, link program, revision and theme state
// belong to those features and are nested here so the page's procedures read them as page fields.
Editor :: struct {
	using profiles:                                                    Profile_Editor_State,
	using processes:                                                   Process_Editor_State,
	using openers:                                                     Opener_Editor_State,
	using labels:                                                      Quick_Label_State,
	using filters:                                                     Saved_Filter_State,
	using motions:                                                     Motion_Editor_State,
	using page:                                                        Page_Revision_State,
	using themes:                                                      Theme_Page_State,
	strip:                                                             Theme_Strip,
	hover_clear:                                                       bool,
	// The pointer is over the Browse button of the hovered row.
	hover_browse:                                                      bool,
	// The page's run of presses, which its owner counts for the search and value fields' double clicks.
	clicks:                                                            ui.Click_Mark,
	// The shortcut field's capture, alternatives list and key-positions choice.
	capture:                                                           Shortcut_Capture,
	// A conflict chain the page shows instead of its rows, and where the page returns once it ends.
	chain:                                                             Shortcut_Chain,
	chain_view:                                                        Editor_Chain_View,
	mode:                                                              Editor_Mode,
	hover_item, hover_reset, hover_outline:                            int,
	// The page line whose cut-short description the pointer is over, which the tooltip shows whole.
	hover_description:                                                 int,
	dropdown:                                                          ui.Dropdown,
	// The options a multiple choice has on while its popup edits them.
	choice_set:                                                        u32,
	// The group last chosen in the outline stays highlighted until the page scrolls or the selection moves,
	// since the final groups can be shown without reaching the top of the page.
	jump_group, outline_scroll, outline_active:                        int,
	// The page's top-level sections, static titles in tab order; empty for a page of one section.
	// Without a search the page lists only the groups of `section`; a search lists every section.
	sections:                                                          []string,
	section, hover_section:                                            int,
	// The section a search is narrowed to, plus one; zero lists every section. Each search starts
	// at zero, and choosing the narrowed section's tab again returns to zero.
	search_scope:                                                      int,
	// Each section's matching rows under the search, whichever section it is narrowed to.
	section_matches:                                                   [EDITOR_SECTION_LIMIT]int,
	// The underline's place along the tabs, in tab slots, and whether a tab has one.
	section_underline:                                                 ui.Motion,
	underline_shown:                                                   bool,
	// The page's own scrollbar: its thumb drag and whether the pointer is over its track.
	page_drag:                                                         ui.Scroll_Drag,
	page_bar_hover:                                                    bool,
	// The scrollbar whose track the last press landed on, until the window takes it; see editor_take_track.
	track:                                                             Editor_Track,
	track_side:                                                        ui.Scroll_Side,
	rows:                                                              [dynamic]Editor_Row,
	groups:                                                            [dynamic]Editor_Group,
	items:                                                             [dynamic]Editor_Item,
	selected, scroll, visible_rows:                                    int,
	// How far into line `scroll` the page has scrolled, from 0 up to 1. The wheel and the scrollbar
	// stop partway through a line; whole-line moves (keys, jumps, reveals) leave it at 0.
	scroll_fraction:                                                   f32,
	// Where each page line starts, in lines of ROW_HEIGHT, with the page's length last: a row whose
	// description wraps is taller than one line. `wrap_key` is the list width, description type size
	// and description line height (in lines) the rows were wrapped for; `wrap_stale` asks for every
	// shown row to be checked after a rebuild.
	tops:                                                              [dynamic]f32,
	wrap_key:                                                          [3]f32,
	wrap_stale:                                                        bool,
	// Geometry is fitted explicitly before input/rendering, never learned from drawing.
	fit_layout:                                                        Editor_Layout,
	filter, value:                                                     ui.Text_Field,
	// The picker keeps hue and saturation while value is zero, where RGB alone would lose them.
	hsv:                                                               [3]f32,
	message:                                                           string,
	error:                                                             bool,
	// A write the page owner performs for profiles, program groups or link programs, and the
	// reorder that rewrites profile.order, opener.order or the process groups.
	request:                                                           Editor_Request,
	// A value typed into a field the user moved off without saving, for the page owner to save.
	kept:                                                              Editor_Kept,
	order:                                                             Editor_Order,
	profile_positions:                                                 [dynamic]Profile_Position,
	// The search field's record mode, and the pointer over its keyboard button.
	keys:                                                              Key_Search,
	keys_hover:                                                        bool,
	// A complete chord the search names that no shortcut row uses, which Enter offers to assign.
	free:                                                              Maybe(input.Shortcut),
	// The swatch board the Colors section draws instead of its rows (color_board.odin).
	board:                                                             Color_Board,
}
Editor_Outcome :: enum {
	None,
	Changed,
	Save,
	Reset,
	Reset_All,
	Profile_Action,
	Process_Save,
	Process_Remove,
	// The page owner performs the request for a quick label: remove or reorder.
	Label_Action,
	// The page owner performs the request for a saved filter: remove or reorder.
	Filter_Action,
	// The page owner performs the request for a link program: remove or reorder.
	Opener_Action,
	Font_Filter,
	// A conflict chain resolved: the owner saves editor_chain_changes as one revision.
	Shortcut_Chain,
	// The page owner lets the user pick a command for editor_free_chord.
	Assign_Shortcut,
	// The page owner shows the Colors section for the applied theme.
	Theme_Customize,
	// The page owner opens the file dialog editor_request_take names (Icon_Browse_Request).
	Browse_Icon,
}

// A field the user typed into and then left: its row's key and the typed text. Owned.
Editor_Kept :: struct {
	key, value: string,
}

// Table state a settings reload keeps: expansion and blocks still settling after a reorder, with
// the kind of block they are.
Editor_View :: struct {
	process_expanded:  int,
	label_expanded:    int,
	filter_expanded:   int,
	motion_expanded:   bit_set[settings.Motion_Context],
	expanded:          string,
	opener_expanded:   string,
	section:           int,
	order:             Order_Kind,
	profile_positions: [dynamic]Profile_Position,
	strip:             Theme_Strip_View,
}

// Wide pages put the search field and a group outline in a left column; narrow ones have no outline.
// A page with sections puts their tabs above the list.
Editor_Layout :: struct {
	page, filter, list, outline, sections:           render.Rect,
	row_height, outline_row_height, status_x, scale: f32,
	rows:                                            int,
}

// The vertical centre of the page header: the Settings title, the summary and Reset to Defaults.
@(private)
HEADER_CENTER :: 30

editor_reset_all_rect :: proc(l: Editor_Layout) -> render.Rect {
	right := max(l.filter.x + l.filter.width, l.list.x + l.list.width)
	width := min(148 * l.scale, max(0, l.page.width - 160 * l.scale))
	y := l.page.y + (HEADER_CENTER - ui.HEIGHT_STANDARD / 2) * l.scale
	return {right - width, y, width, ui.HEIGHT_STANDARD * l.scale}
}

// The parts of one setting row; zero-sized parts do not exist for its kind.
Row_Parts :: struct {
	row, reset, field, toggle, slider, swatch, positions, clear, browse: render.Rect,
	text_right:                                                         f32,
	positions_label_below:                                              bool,
}

@(private)
ROW_HEIGHT :: 52
// What one wheel row scrolls the page by: a line of text, as a Markdown pane scrolls, not a whole row.
@(private)
PAGE_WHEEL_LINE :: 20
@(private)
OUTLINE_ROW_HEIGHT :: RAIL_ROW_HEIGHT
@(private)
OUTLINE_WIDTH :: 220
@(private)
OUTLINE_MIN_PAGE :: 720
@(private)
SECTION_TAB_WIDTH :: 112
// The most sections a page can have.
EDITOR_SECTION_LIMIT :: 8

// Every string a row owns, in one place for editor_add's copies and editor_row_destroy's frees.
@(private)
row_owned_strings :: proc(row: ^Editor_Row) -> [15]^string {
	return {
		&row.key,
		&row.title,
		&row.description,
		&row.keywords,
		&row.value,
		&row.default_value,
		&row.profile,
		&row.badge,
		&row.detail,
		&row.note,
		&row.opener,
		&row.filter_id,
		&row.ref,
		&row.link,
		&row.default_link,
	}
}

editor_row_destroy :: proc(row: ^Editor_Row) {
	for text in row_owned_strings(row) {delete(text^)}
	for choice in row.choices {delete(choice)}
	delete(row.choices)
	for label in row.choice_labels {delete(label)}
	delete(row.choice_labels)
}

editor_destroy :: proc(p: ^Editor) {
	profile_editor_destroy(&p.profiles)
	opener_editor_destroy(&p.openers)
	for &row in p.rows {editor_row_destroy(&row)}
	for group in p.groups {delete(group.title)}
	delete(p.rows)
	delete(p.groups)
	delete(p.items)
	delete(p.tops)
	delete(p.filter.bytes)
	delete(p.value.bytes)
	ui.dropdown_destroy(&p.dropdown)
	delete(p.process_source)
	motion_editor_destroy(&p.motions)
	editor_revision_close(p)
	delete(p.message)
	delete(p.theme)
	editor_request_destroy(&p.request)
	editor_kept_destroy(&p.kept)
	shortcut_chain_destroy(&p.chain)
	delete(p.chain_view.key)
	if drag, dragging := p.order.(Order_Dragging); dragging {order_block_free(drag.block)}
	profile_positions_clear(&p.profile_positions)
	delete(p.profile_positions)
	theme_strip_destroy(&p.strip)
	color_board_destroy(&p.board)
	p^ = {}
}

// Copies the table state a reload must keep. The caller frees the result with editor_view_destroy
// after editor_view_restore, which moves the strings into the rebuilt page. A drag keeps the pointer
// on this page; its blocks settle on the rebuilt one.
@(require_results)
editor_view_take :: proc(p: ^Editor) -> (view: Editor_View, alloc_error: runtime.Allocator_Error) {
	view.process_expanded = p.process_expanded
	view.label_expanded = p.label_expanded
	view.filter_expanded = p.filter_expanded
	view.motion_expanded = p.motion_expanded
	view.expanded = strings.clone(p.expanded) or_return
	view.opener_expanded = strings.clone(p.opener_expanded) or_return
	view.section = p.section
	view.order, _ = order_kind(p)
	view.profile_positions, p.profile_positions = p.profile_positions, {}
	if _, settling := p.order.(Order_Settling); settling {order_settle(p, view.order)}
	theme_strip_view_take(&view.strip, &p.strip) or_return
	return
}

editor_view_destroy :: proc(view: ^Editor_View) {
	delete(view.expanded)
	delete(view.opener_expanded)
	profile_positions_clear(&view.profile_positions)
	delete(view.profile_positions)
	theme_strip_view_destroy(&view.strip)
	view^ = {}
}

// Restores a previous view into a page whose rows now exist, dropping a profile or link program
// that no longer does. A reload after a successful save must land back on the same expanded row.
editor_view_restore :: proc(p: ^Editor, view: ^Editor_View) {
	p.process_expanded = view.process_expanded
	p.label_expanded = view.label_expanded
	p.filter_expanded = view.filter_expanded
	p.motion_expanded = view.motion_expanded
	p.section = len(p.sections) > 0 ? clamp(view.section, 0, len(p.sections) - 1) : 0
	delete(p.expanded)
	p.expanded, view.expanded = view.expanded, ""
	delete(p.opener_expanded)
	p.opener_expanded, view.opener_expanded = view.opener_expanded, ""
	if drag, dragging := p.order.(Order_Dragging); dragging {order_block_free(drag.block)}
	profile_positions_clear(&p.profile_positions)
	delete(p.profile_positions)
	p.profile_positions, view.profile_positions = view.profile_positions, {}
	order_settle(p, view.order)
	theme_strip_restore(&p.strip, &view.strip)
	if p.expanded != "" && !editor_has_profile_row(p, p.expanded) {delete(p.expanded); p.expanded = ""}
	if p.opener_expanded != "" && !editor_has_opener_row(p, p.opener_expanded) {
		delete(p.opener_expanded)
		p.opener_expanded = ""
	}
	if p.label_expanded != 0 && !editor_has_label_row(p, p.label_expanded) {p.label_expanded = 0}
	if p.filter_expanded != 0 && !editor_has_filter_row(p, p.filter_expanded) {p.filter_expanded = 0}
}

// How a page meets a rebuild for a new revision.
Editor_Adoption :: enum {
	// The page that saved the revision accepts its saved field.
	Saved_Origin,
	// Another page showing the saved revision keeps its pending text and selection.
	Saved_Other,
	// The file was read again; every page keeps drafts whose rows remain.
	Reloaded,
}

Editor_Adoption_Result :: enum {
	Adopted,
	// Adopting would drop a draft, so the page stays behind the revision.
	Draft_Conflict,
	// The program drafts could not be copied, so the page stays behind the revision.
	Draft_Copy_Failed,
}

// Replaces `p` with `next`, the page rebuilt for a new revision, carrying what the user was doing:
// program drafts, the search, the selected row with its focus and any draft, and the scroll. A
// program draft whose groups changed underneath, or a field draft whose row is gone, is a semantic
// conflict; then `p` keeps its old source and drafts and is marked behind the file, so saving cannot
// silently recreate a removed profile or discard the draft. On success `next` is left empty.
editor_adopt :: proc(p, next: ^Editor, adoption: Editor_Adoption) -> Editor_Adoption_Result {
	preserve_draft := adoption != .Saved_Origin
	if p.process_dirty {
		if preserve_draft && p.process_source != next.process_source {
			editor_revision_stale(p, .Draft_Conflict)
			return .Draft_Conflict
		}
		if editor_process_copy_draft(p, next) != nil {
			editor_revision_stale(p, .Refresh_Failed)
			return .Draft_Copy_Failed
		}
	}
	next.section = len(next.sections) > 0 ? clamp(p.section, 0, len(next.sections) - 1) : 0
	ui.field_set(&next.filter, ui.field_string(&p.filter))
	editor_filter(next)
	if p.search_scope != 0 {
		next.search_scope = p.search_scope
		editor_rebuild(next)
	}
	// A conflict chain is the page's whole draft: it rides along as it is, with the view it returns to.
	chained := editor_chained(p)
	row := chained ? nil : editor_row(p)
	selected := row != nil && editor_reveal(next, Reveal_Row{row.key})
	// Program drafts already rode along above; only a draft on a selected row can be orphaned.
	draft := preserve_draft && row != nil && editor_draft(p)
	if draft && !selected {
		editor_revision_stale(p, .Draft_Conflict)
		return .Draft_Conflict
	}
	next.filter.cursor, next.filter.anchor = p.filter.cursor, p.filter.anchor
	next.fit_layout, next.visible_rows = p.fit_layout, p.visible_rows
	next.scroll = clamp(p.scroll, 0, max(0, len(next.items) - max(1, p.visible_rows)))
	if next.scroll == p.scroll {next.scroll_fraction = p.scroll_fraction}
	if selected {
		editor_carry(next, p, draft)
		color_board_carry(next, p)
	}
	if chained {
		next.chain, p.chain = p.chain, {}
		next.chain_view, p.chain_view = p.chain_view, {}
		editor_rebuild(next)
		editor_scroll_keep(next, editor_scroll_lines(p))
	}
	// A field left mid-gesture waits on the page to be saved; the rebuilt page keeps it.
	next.kept, p.kept = p.kept, {}
	editor_destroy(p)
	p^, next^ = next^, {}
	return .Adopted
}

// Moves what the user was doing into a rebuilt page that has the same setting selected. The keyboard
// focus survives, with a popup that saves as it changes: a multiple choice, or a colour picker whose
// drag saved on release. A draft also keeps its unsaved value, capture or popup, and its message.
// Pointer drags and the profile menu end with the page they belonged to.
@(private)
editor_carry :: proc(to, from: ^Editor, draft: bool) {
	row, next := editor_row(from), editor_row(to)
	to.profile_control = from.profile_control
	mode := focus_mode(editor_focus(from))
	popup := editor_popup(from)
	if popup == .Choice && row.multiple && next.multiple {
		mode = Editor_Choice_Popup{}
		to.dropdown.list = from.dropdown.list
	}
	// A picker keeps its hue and saturation even at black, where rebuilding them from RGB loses both.
	if popup == .Color && next.kind == row.kind {
		mode = Editor_Color_Popup{}
		previous_color, previous_ok, _ := colour.parse(ui.field_string(&from.value), .Permissive)
		next_color, next_ok, _ := colour.parse(ui.field_string(&to.value), .Permissive)
		if previous_ok && next_ok && previous_color == next_color {to.hsv = from.hsv}
	}
	if popup == .Curve && next.kind == .Curve {
		mode = Editor_Curve_Popup{}
		motion_popover_carry(to, from, next, draft)
	}
	// The same text keeps its caret and selection, as when another field's save rebuilt the page.
	if draft || ui.field_string(&from.value) == ui.field_string(&to.value) {
		delete(to.value.bytes)
		to.value, from.value = from.value, {}
	}
	if draft {
		shortcut_capture_carry(&to.capture, &from.capture)
		to.dropdown.list = from.dropdown.list
		to.motion_list = from.motion_list
		to.choice_set = from.choice_set
		to.hsv = from.hsv
		#partial switch _ in from.mode {
		case Editor_Choice_Popup:
			mode = Editor_Choice_Popup{}
		case Editor_Color_Popup:
			mode = Editor_Color_Popup{}
		case Editor_Shortcut:
			mode = Editor_Shortcut{}
		}
		editor_message(to, from.message, from.error)
		if from.error_key != "" {editor_error_set(to, from.error_profile, from.error_key, from.error_text)}
	}
	editor_mode_set(to, mode)
}

// How far the page is scrolled, as a page position: line `scroll` plus the part of it scrolled past.
// Lines may be taller than one (editor_wrap.odin); a position stays put when they re-wrap.
editor_scroll_lines :: proc(p: ^Editor) -> f32 {
	return f32(p.scroll) + p.scroll_fraction
}

// Keeps the page scrolled to position `lines` as far as its current lines allow.
editor_scroll_keep :: proc(p: ^Editor, lines: f32) {
	to := clamp(lines, 0, max_scroll(p))
	p.scroll = int(to)
	p.scroll_fraction = to - f32(p.scroll)
}

// The page line under `y`; it may lie past the last item.
@(private)
editor_line_at :: proc(p: ^Editor, l: Editor_Layout, y: f32) -> int {
	return int(math.floor(editor_offset_position(p, editor_scroll_offset(p) + (y - l.list.y) / l.row_height)))
}

// One past the last page line that shows, wholly or in part, in `rows` lines of page.
@(private)
editor_shown_end :: proc(p: ^Editor, rows: int) -> int {
	end := editor_offset_position(p, editor_scroll_offset(p) + f32(rows))
	return min(len(p.items), int(math.ceil(end)))
}

// The page's theme state: the active theme of its revision, and Delete Theme's two-press prompt.
// The first press arms it and shows the prompt; only the next press on the same page deletes. Any
// other page action, focus leaving, Escape, the page falling behind a revision and the page itself
// ending disarm it, so a confirmation never reaches a theme the prompt did not name.
Theme_Page_State :: struct {
	// Owned.
	theme:         string,
	delete_armed:  bool,
	// The status line still shows the prompt; any other message replaces it.
	delete_prompt: bool,
}

@(require_results)
editor_theme_set :: proc(p: ^Editor, theme: string) -> runtime.Allocator_Error {
	owned := strings.clone(theme) or_return
	delete(p.theme)
	p.theme = owned
	return nil
}

// A Delete Theme press: true when it answers the prompt, which disarms it; otherwise it arms the
// prompt for the page's theme.
editor_theme_delete_press :: proc(p: ^Editor) -> bool {
	if p.delete_armed {
		editor_theme_delete_disarm(p)
		return true
	}
	editor_message(
		p,
		fmt.tprintf("Delete theme %s and its colors? Press \"Delete\" again to confirm.", p.theme),
		true,
	)
	p.delete_armed, p.delete_prompt = true, true
	return false
}

// Also takes down the prompt, which would otherwise ask for a press that no longer deletes.
editor_theme_delete_disarm :: proc(p: ^Editor) {
	if !p.delete_armed {return}
	if p.delete_prompt {editor_message(p, "", false)}
	p.delete_armed = false
}

// Every outcome the page owner handles first ends a Delete Theme prompt, except the press that
// answers it.
editor_outcome_begin :: proc(p: ^Editor, outcome: Editor_Outcome) {
	row := editor_row(p)
	answers := (outcome == .Save || outcome == .Reset) && row != nil && row.action == .Theme_Delete
	if !answers {editor_theme_delete_disarm(p)}
}

@(private)
editor_has_profile_row :: proc(p: ^Editor, id: string) -> bool {
	for row in p.rows {
		if row.kind == .Profile && row.profile == id {return true}
	}
	return false
}

// The only writer of p.request. The editor takes ownership of the request's strings.
editor_request_set :: proc(p: ^Editor, request: Editor_Request) {
	editor_request_destroy(&p.request)
	p.request = request
}

// Hands the pending request to the page owner, who frees it with editor_request_destroy.
@(require_results)
editor_request_take :: proc(p: ^Editor) -> Editor_Request {
	request := p.request
	p.request = nil
	return request
}

editor_request_destroy :: proc(request: ^Editor_Request) {
	switch r in request^ {
	case Profile_Request:
		delete(r.id)
	case Profile_Hidden_Request:
		delete(r.id)
	case Profile_Order_Request:
		delete(r.id)
	case Process_Remove_Request:
	case Label_Edit:
	case Filter_Edit:
	case Opener_Remove_Request:
		delete(r.id)
	case Opener_Order_Request:
		delete(r.id)
	case Icon_Browse_Request:
		delete(r.key)
		delete(r.value)
	}
	request^ = nil
}

// Moving off a field keeps what was typed into it: the text goes to `kept` for the page owner to
// save, and the field shows the row's saved value until that save publishes. Rows saved through
// an action, a Motion context or the program groups' shared draft are not kept.
@(private)
editor_keep :: proc(p: ^Editor) {
	if _, editing := p.mode.(Editor_Editing); !editing {return}
	row := editor_row(p)
	if row == nil || !text_kind(row.kind) || row.action != .None || row.motion_part != .None ||
	   row.process_field != .None {return}
	value := ui.field_string(&p.value)
	if value == row.value {return}
	editor_kept_destroy(&p.kept)
	p.kept = {strings.clone(row.key), strings.clone(value)}
	ui.field_set(&p.value, row.value)
}

// Hands the kept field to the page owner, who saves it after handling the event that left it and
// frees it with editor_kept_destroy. An empty key means nothing was kept.
@(require_results)
editor_kept_take :: proc(p: ^Editor) -> Editor_Kept {
	kept := p.kept
	p.kept = {}
	return kept
}

editor_kept_destroy :: proc(kept: ^Editor_Kept) {
	delete(kept.key)
	delete(kept.value)
	kept^ = {}
}

// Gives a kept field back to the page until it can be saved, taking ownership. A field kept since
// is the newer one, so the older is dropped.
editor_kept_put :: proc(p: ^Editor, kept: ^Editor_Kept) {
	if p.kept.key == "" {
		p.kept, kept^ = kept^, {}
		return
	}
	editor_kept_destroy(kept)
}

// Whether nothing on the page is mid-gesture: no popup or profile menu is open and no pointer
// drags a field, slider, selection or row.
editor_resting :: proc(p: ^Editor) -> bool {
	if _, dragging := p.order.(Order_Dragging); dragging {return false}
	switch m in p.mode {
	case Editor_Browsing:
		return !m.selecting
	case Editor_Editing:
		return m.drag == .None
	case Editor_Positions, Editor_Reset_All, Editor_Page, Editor_Shortcut:
		return true
	case Editor_Choice_Popup, Editor_Color_Popup, Editor_Curve_Popup, Editor_Profile_Menu:
	}
	return false
}

@(private)
profile_request :: proc(p: ^Editor, action: Profile_Action, id: string) -> Editor_Outcome {
	editor_request_set(p, Profile_Request{action, strings.clone(id)})
	return .Profile_Action
}

// Marks one field row with an inline problem. The status line keeps the long form.
editor_error_set :: proc(p: ^Editor, profile, key, text: string) {
	editor_error_clear(p)
	p.error_key = strings.clone(key)
	p.error_profile = strings.clone(profile)
	p.error_text = strings.clone(text)
}

editor_error_clear :: proc(p: ^Editor) {
	delete(p.error_key)
	delete(p.error_profile)
	delete(p.error_text)
	p.error_key, p.error_profile, p.error_text = "", "", ""
}

@(require_results)
editor_add :: proc(p: ^Editor, row: Editor_Row, group: string) -> runtime.Allocator_Error {
	group_index := -1
	for g, i in p.groups {if g.title == group {group_index = i}}
	if group_index < 0 {
		title := strings.clone(group) or_return
		if _, err := append(&p.groups, Editor_Group{title = title});
		   err != nil {delete(title); return err}
		group_index = len(p.groups) - 1
	}
	source := row
	added := row
	added.choices, added.choice_labels = nil, nil
	targets := row_owned_strings(&added)
	for target in targets {target^ = ""}
	success := false
	defer if !success {editor_row_destroy(&added)}
	for text, i in row_owned_strings(&source) {targets[i]^ = strings.clone(text^) or_return}
	if len(row.choices) > 0 {
		added.choices = make([]string, len(row.choices)) or_return
		for choice, i in row.choices {added.choices[i] = strings.clone(choice) or_return}
	}
	if len(row.choice_labels) > 0 {
		assert(len(row.choice_labels) == len(row.choices))
		added.choice_labels = make([]string, len(row.choice_labels)) or_return
		for label, i in row.choice_labels {added.choice_labels[i] = strings.clone(label) or_return}
	}
	added.group = group_index
	_, err := append(&p.rows, added)
	success = err == nil
	return err
}

// Marks a group as the profile table so its header carries the column captions.
editor_group_table :: proc(p: ^Editor, group: string) {
	for &g in p.groups {
		if g.title == group {g.table = true}
	}
}

editor_message :: proc(p: ^Editor, text: string, error: bool) {
	delete(p.message)
	p.message = strings.clone(text)
	p.error = error
	p.delete_prompt = false
}

editor_row :: proc(p: ^Editor) -> ^Editor_Row {
	if p.selected < 0 || p.selected >= len(p.items) || p.items[p.selected].row < 0 {return nil}
	return &p.rows[p.items[p.selected].row]
}

// Whether a shortcut field, or a conflict chain's chip, records every key.
editor_capturing :: proc(p: ^Editor) -> bool {
	if editor_chained(p) {return shortcut_chain_recording(&p.chain)}
	_, shortcut := p.mode.(Editor_Shortcut)
	return shortcut && shortcut_capture_recording(&p.capture)
}

editor_focus :: proc(p: ^Editor) -> Editor_Focus {
	#partial switch _ in p.mode {
	case Editor_Browsing:
		return .Search
	case Editor_Positions:
		return .Positions
	case Editor_Reset_All:
		return .Reset_All
	case Editor_Page:
		return .Page
	}
	return .Control
}

editor_popup :: proc(p: ^Editor) -> Editor_Popup {
	#partial switch _ in p.mode {
	case Editor_Choice_Popup:
		return .Choice
	case Editor_Color_Popup:
		return .Color
	case Editor_Curve_Popup:
		return .Curve
	case Editor_Shortcut:
		if p.capture.state == .Alternatives {return .Shortcuts}
	}
	return .None
}

editor_editing :: proc(p: ^Editor) -> bool {return editor_focus(p) == .Control}

// Whether the keyboard is on the font search's Show All Fonts switch.
editor_choice_toggle_focused :: proc(p: ^Editor) -> bool {
	_, open := p.mode.(Editor_Choice_Popup)
	return open && p.dropdown.toggle_focus
}

// Whether the pointer holds anything on the page: a selection, a slider, a picker, a scrollbar thumb
// or a reordering block.
editor_dragging :: proc(p: ^Editor) -> bool {
	if _, reordering := p.order.(Order_Dragging); reordering || p.page_drag.active || p.strip.bar_drag.active {
		return true
	}
	switch m in p.mode {
	case Editor_Browsing:
		return m.selecting
	case Editor_Editing:
		return m.drag != .None
	case Editor_Choice_Popup:
		return ui.dropdown_dragging(&p.dropdown)
	case Editor_Color_Popup:
		return m.drag != .None
	case Editor_Curve_Popup:
		return m.drag != .None
	case Editor_Positions, Editor_Reset_All, Editor_Page, Editor_Shortcut, Editor_Profile_Menu:
	}
	return false
}

// Whether the pointer holds the page's, the theme strip's or the dropdown's scrollbar thumb.
editor_scrollbar_dragging :: proc(p: ^Editor) -> bool {
	if p.page_drag.active || p.strip.bar_drag.active {return true}
	_, open := p.mode.(Editor_Choice_Popup)
	return open && ui.dropdown_scrollbar_held(&p.dropdown)
}

// Moves the keyboard to the search field, closing whatever the selected row had open.
editor_browse :: proc(p: ^Editor) {editor_mode_set(p, Editor_Browsing{})}

// Moves the keyboard to the selected row's control.
editor_focus_row :: proc(p: ^Editor) {editor_mode_set(p, Editor_Editing{})}

// Takes the keyboard off the search and any control, keeping what was typed into a field, as a
// press on the page outside its controls does in a browser.
@(private)
editor_blur :: proc(p: ^Editor) {
	if editor_focus(p) == .Page {return}
	editor_keep(p)
	stop_editing(p)
	editor_mode_set(p, Editor_Page{})
}

// The only writer of p.mode, which is also what shows the profile menu. A capture's or the alternatives
// list's hint is cleared by the moves that dismiss them, not by every exit: saving keeps it, so a
// refused save that resumes the capture still shows it.
@(private)
editor_mode_set :: proc(p: ^Editor, next: Editor_Mode) {
	p.mode = next
	// The dropdown's switch focus, pointer hold and hover end with its list.
	if _, choice := next.(Editor_Choice_Popup); !choice {ui.dropdown_close(&p.dropdown)}
	// The capture's state means something only while its field has the keyboard.
	if _, shortcut := next.(Editor_Shortcut); !shortcut {p.capture.state = .Idle}
	// An unsaved curve edit lives only in its popover.
	if _, curve := next.(Editor_Curve_Popup); !curve {p.motion_curve_edited = false}
	// Record mode belongs to the search field. Its keys stay as typed text, which keeps the same rows.
	if _, browsing := next.(Editor_Browsing); !browsing && p.keys.state != .Off {
		key_search_leave(&p.keys, &p.filter)
		editor_rebuild(p)
	}
}

@(private)
mode_shows_hint :: proc(mode: Editor_Mode) -> bool {
	#partial switch _ in mode {
	case Editor_Shortcut:
		return true
	}
	return false
}

// The resting state with the keyboard at `focus`.
@(private)
focus_mode :: proc(focus: Editor_Focus) -> Editor_Mode {
	switch focus {
	case .Search:
		return Editor_Browsing{}
	case .Control:
		return Editor_Editing{}
	case .Positions:
		return Editor_Positions{}
	case .Reset_All:
		return Editor_Reset_All{}
	case .Page:
		return Editor_Page{}
	}
	return Editor_Browsing{}
}

@(private)
filtering :: proc(p: ^Editor) -> bool {
	return p.keys.state != .Off || strings.trim_space(ui.field_string(&p.filter)) != ""
}

// A swatch shows a translucent color as it blends over the row.
@(private)
swatch_color :: proc(value: string) -> (render.Color, bool) {
	c, ok := colour.parse_translucent(value, .Permissive)
	return colour.rgba(c.rgb, f32(c.a) / 255), ok
}

@(private)
sync_color :: proc(p: ^Editor) {
	row := editor_row(p)
	if row == nil || (row.kind != .Color && row.kind != .Optional_Color) {return}
	c, ok, _ := colour.parse(ui.field_string(&p.value), .Permissive)
	if !ok || colour.hsv_to_rgb(p.hsv[0], p.hsv[1], p.hsv[2]) == c {return}
	h, s, v := colour.rgb_to_hsv(c)
	if s == 0 || v == 0 {h = p.hsv[0]}
	if v == 0 {s = p.hsv[1]}
	p.hsv = {h, s, v}
}

// Leaves the selected row's control, discarding an unsaved value.
@(private)
stop_editing :: proc(p: ^Editor) {
	if p.error || mode_shows_hint(p.mode) {editor_message(p, "", false)}
	if p.error_text != "" {
		editor_message(p, "", false)
		editor_error_clear(p)
	}
	editor_mode_set(p, Editor_Browsing{})
	order_cancel(p)
	if row := editor_row(p); row != nil {
		ui.field_set(&p.value, row.value)
		p.choice_set = row.choice_mask
		sync_color(p)
	}
}

// Selects a page line. Whatever the previous row had open closes, keeping what was typed into its
// field; a field keeps the keyboard when the next row can take it.
editor_select :: proc(p: ^Editor, index: int) {
	if !editor_process_capture(p) {return}
	editor_keep(p)
	if p.error || mode_shows_hint(p.mode) {editor_message(p, "", false)}
	if p.error_text != "" {
		editor_message(p, "", false)
		editor_error_clear(p)
	}
	p.jump_group = -1
	p.selected = clamp(index, 0, max(0, len(p.items) - 1))
	if p.selected < len(p.items) {p.selected -= p.items[p.selected].part}
	row := editor_row(p)
	focus := editor_focus(p)
	if row == nil || row.kind == .Shortcut || focus == .Positions {focus = .Search}
	editor_mode_set(p, focus_mode(focus))
	order_cancel(p)
	if row != nil {
		ui.field_set(&p.value, row.value)
		p.choice_set = row.choice_mask
		p.hsv = {0, 0, 1}
		sync_color(p)
	}
	p.profile_control = .Radio
	color_board_follow(p)
	if color_board_shown(p) {
		color_board_reveal(p)
		return
	}
	if p.selected < p.scroll || (p.selected == p.scroll && p.scroll_fraction > 0) {
		p.scroll, p.scroll_fraction = p.selected, 0
	}
	// A row taller than a line, a theme strip or a wrapped description, comes wholly into view when
	// the page has room for it; otherwise its top shows. The page stops on a whole line, as every
	// keyboard move does, so the line at the top shows in full too.
	visible := f32(max(1, p.visible_rows))
	end := editor_item_top(p, p.selected + editor_item_span(p, p.selected))
	if end > editor_scroll_offset(p) + visible {
		first := int(math.ceil(editor_offset_position(p, end - visible) - 0.001))
		p.scroll, p.scroll_fraction = min(p.selected, first), 0
	}
}

editor_select_key :: proc(p: ^Editor, key: string) -> bool {
	for row, i in p.rows {
		if row.key != key {continue}
		editor_section_reach(p, p.groups[row.group].section)
		for item, index in p.items {
			if item.row == i {editor_select(p, index); return true}
		}
	}
	return false
}

// What a reveal selects: one row by key, or the first row of a section whose rows have no fixed key.
Reveal_Target :: union #no_nil {
	Reveal_Row,
	// The first profile, or Add Profile when there is none.
	Reveal_Profiles,
	// The first program group, or Add Group when there is none.
	Reveal_Program_Groups,
	// The first link program, or Add Link Program when there is none.
	Reveal_Openers,
	// The first quick label, or Add label when there is none.
	Reveal_Quick_Labels,
	// The first saved filter, or Add filter when there is none.
	Reveal_Saved_Filters,
}

Reveal_Row :: struct {
	key: string,
}

Reveal_Profiles :: struct {}

Reveal_Program_Groups :: struct {}

Reveal_Openers :: struct {}

Reveal_Quick_Labels :: struct {}

Reveal_Saved_Filters :: struct {}

// Selects a row, opening the profile, program group, link program or motion context that owns it first. A
// palette jump or a reveal must be able to land on a field the collapsed table is not showing.
editor_reveal :: proc(p: ^Editor, target: Reveal_Target) -> bool {
	key: string
	switch t in target {
	case Reveal_Row:
		key = t.key
	case Reveal_Profiles:
		for row in p.rows {
			if row.kind == .Profile {key = row.key; break}
			if row.kind == .Profile_Add && key == "" {key = row.key}
		}
	case Reveal_Program_Groups:
		key = process_key(0, ".add")
		for row in p.rows {if row.process_field == .Group {key = row.key; break}}
	case Reveal_Openers:
		for row in p.rows {
			if row.kind == .Opener {key = row.key; break}
			if row.action == .Opener_Add && key == "" {key = row.key}
		}
	case Reveal_Quick_Labels:
		key = QUICK_LABEL_ADD_KEY
		for row in p.rows {if row.kind == .Quick_Label {key = row.key; break}}
	case Reveal_Saved_Filters:
		key = SAVED_FILTER_ADD_KEY
		for row in p.rows {if row.kind == .Saved_Filter {key = row.key; break}}
	}
	for row in p.rows {
		if row.key != key {continue}
		if row.process > 0 && row.process_field != .Group {
			p.process_expanded = row.process
			editor_rebuild(p)
		}
		if row.kind != .Profile && row.profile != "" && p.expanded != row.profile {
			editor_profile_set_expanded(p, row.profile)
			editor_rebuild(p)
		}
		if row.kind != .Opener && row.opener != "" && p.opener_expanded != row.opener {
			editor_opener_set_expanded(p, row.opener)
			editor_rebuild(p)
		}
		if row.kind != .Quick_Label && row.label > 0 && p.label_expanded != row.label {
			p.label_expanded = row.label
			editor_rebuild(p)
		}
		if row.kind != .Saved_Filter && row.filter > 0 && p.filter_expanded != row.filter {
			p.filter_expanded = row.filter
			editor_rebuild(p)
		}
		if motion_reveal(p, row) {editor_rebuild(p)}
		break
	}
	return editor_select_key(p, key)
}

// How a search answers a row, best last; the page lists only the rows of the best tier any row reaches.
// A query word matches the row's own text (key, title, group, description, keywords, detail, badge, shortcut)
// as written or, for plurals such as "panes", without its final s; a recorded or typed chord its
// shortcut holds counts the same. Then a shortcut label's letters; then words the row's text lacks
// found in the labels of its schema choices, up to word starts, so "comfy" finds Activity panel view;
// then the title by word starts ("c1" in "(card 1) foo"), the title by scattered letters, and any of
// the row's text by scattered letters. Every comparison is the palette's fuzzy.classify.
@(private)
Search_Tier :: enum u8 {
	None,
	Text_Scattered,
	Title_Scattered,
	Title_Words,
	Choice,
	Shortcut_Label,
	Text,
}

// The best class `word` reaches in any of `fields`. A word found only without its final s counts as a
// substring.
@(private)
word_class :: proc(word: string, fields: []string) -> fuzzy.Class {
	best := fuzzy.Class.None
	for field in fields {
		if class := fuzzy.classify(word, field); class < best {best = class}
		if best <= .Substring {return best}
	}
	if last := len(word) - 1; len(word) > 3 && (word[last] == 's' || word[last] == 'S') {
		for field in fields {
			if fuzzy.classify(word[:last], field) <= .Substring {return .Substring}
		}
	}
	return best
}

// The loosest class among the query's words, each taking its best field.
@(private)
words_class :: proc(query: string, fields: []string) -> fuzzy.Class {
	loosest := fuzzy.Class.Exact
	rest := query
	for word in strings.fields_iterator(&rest) {
		if class := word_class(word, fields); class > loosest {loosest = class}
		if loosest == .None {break}
	}
	return loosest
}

// Whether every word the row's own text lacks starts words of one of its schema choices' labels, as the
// palette matches them, and the label the first such word found.
@(private)
choice_words_match :: proc(
	query: string,
	fields: []string,
	row: ^Editor_Row,
) -> (
	label: string,
	matched: bool,
) {
	if .Live_Choices in row.flags || len(row.choices) == 0 {return}
	rest := query
	for word in strings.fields_iterator(&rest) {
		if word_class(word, fields) <= .Substring {continue}
		best, best_label := fuzzy.Class.None, ""
		for _, i in row.choices {
			text := ui.dropdown_label({choices = row.choices, labels = row.choice_labels}, i)
			if class := fuzzy.classify(word, text); class < best {best, best_label = class, text}
		}
		if best > .Words {return "", false}
		if label == "" {label = best_label}
	}
	return label, true
}

// The row's own text a search reads. A query in the shortcut grammar leaves out shortcut values, which
// it compares by the grammar only.
@(private)
row_search_fields :: proc(p: ^Editor, row: ^Editor_Row, chord: bool) -> [8]string {
	return {
		row.key,
		row.title,
		p.groups[row.group].title,
		row.description,
		row.detail,
		row.badge,
		row.kind == .Shortcut && !chord ? row.value : "",
		row.keywords,
	}
}

// Whether a row belongs to the page in the current expansion state, before search ranks it.
@(private)
row_available :: proc(p: ^Editor, row: Editor_Row) -> bool {
	if row.motion_part in MOTION_FIELD_PARTS || row.motion_part == .Context {
		return motion_row_available(p, row)
	}
	if row.process_field != .None {
		return row.process == 0 || row.process_field == .Group || row.process == p.process_expanded
	}
	if row.opener != "" {return row.kind == .Opener || row.opener == p.opener_expanded}
	if row.label > 0 {return row.kind == .Quick_Label || row.label == p.label_expanded}
	if row.filter > 0 {return row.kind == .Saved_Filter || row.filter == p.filter_expanded}
	#partial switch row.kind {
	case .Profile, .Profile_Add:
		return true
	}
	return row.profile == "" || row.profile == p.expanded
}

// The alternative of a shortcut row that answers the search best: the recorded keys in record mode,
// otherwise the typed query. The leader's own row answers a pressed leader.
@(private)
row_shortcut_match :: proc(p: ^Editor, q: ^commands.Shortcut_Query, row: Editor_Row) -> Shortcut_Highlight {
	storage := make([]input.Shortcut, len(row.value) + 1, context.temp_allocator)
	count, err := commands.parse_shortcuts(row.value, storage)
	if err != .None {return {}}
	best: Shortcut_Highlight
	leader, has_leader := p.capture.leader.?
	for shortcut, i in storage[:count] {
		hit: commands.Shortcut_Hit
		switch {
		case p.keys.state == .Off:
			hit = commands.shortcut_query_match(q, shortcut)
		case p.keys.press.state == .Leader && row.shortcut_mode == .Single:
			if has_leader && commands.shortcut_equal(shortcut, leader) {hit = {.Exact, leader.modifiers, true}}
		case:
			hit = key_search_match(&p.keys, shortcut)
		}
		if hit.match > best.hit.match {best = {i, hit}}
	}
	return best
}

// Rebuilds the visible lines, keeping the current selection when it stays visible. A conflict chain
// shows only its own rows. Otherwise only the rows of the best Search_Tier any row reaches are listed,
// in page order. A query in the shortcut grammar compares shortcuts by the grammar only, and record
// mode lists the shortcuts the recorded keys run.
editor_rebuild :: proc(p: ^Editor) {
	if editor_chained(p) {
		p.free = nil
		editor_chain_items(p)
		return
	}
	selected := Editor_Item{group = -1, row = -1}
	if p.selected >= 0 && p.selected < len(p.items) {selected = p.items[p.selected]}
	clear(&p.items)
	p.free = nil
	query := strings.trim_space(ui.field_string(&p.filter))
	recording := p.keys.state != .Off
	shortcuts: commands.Shortcut_Query
	if !recording && query != "" {shortcuts = commands.shortcut_query(query)}
	searching := recording || query != ""
	ranks := make([]Search_Tier, len(p.rows), context.temp_allocator)
	matches := make([]Shortcut_Highlight, len(p.rows), context.temp_allocator)
	used := false
	best: Search_Tier
	for &row, i in p.rows {
		if !row_available(p, row) {continue}
		if searching && row.kind == .Shortcut {
			matches[i] = row_shortcut_match(p, &shortcuts, row)
			used ||= matches[i].hit.match == .Exact
		}
		match := matches[i].hit.match
		if recording {
			if match != .None {ranks[i] = .Text}
			best = max(best, ranks[i])
			continue
		}
		fields := row_search_fields(p, &row, shortcuts.chord)
		text := words_class(query, fields[:])
		switch {
		case text <= .Substring || match >= .Modifiers:
			ranks[i] = .Text
		case match == .Label:
			ranks[i] = .Shortcut_Label
		case shortcuts.chord:
		case:
			if _, found := choice_words_match(query, fields[:], &row); found {
				ranks[i] = .Choice
			} else if title := words_class(query, []string{row.title}); title <= .Words {
				ranks[i] = .Title_Words
			} else if title == .Scattered {
				ranks[i] = .Title_Scattered
			} else if text == .Scattered {
				ranks[i] = .Text_Scattered
			}
		}
		best = max(best, ranks[i])
	}
	chord, named := commands.shortcut_query_chord(&shortcuts)
	if recording {chord, named = commands.key_press_chord(p.keys.press)}
	if named && !used && (.Leader not_in chord.modifiers || p.capture.leader != nil) {p.free = chord}
	matched := make([dynamic]int, context.temp_allocator)
	p.section_matches = {}
	for g in editor_group_order(p) {
		section := p.groups[g].section
		shown := searching ? p.search_scope - 1 : p.section
		if !searching && len(p.sections) > 0 && section != shown {continue}
		clear(&matched)
		for row, i in p.rows {
			if row.group != g {continue}
			if best > .None && ranks[i] == best {append(&matched, i)}
		}
		if len(matched) == 0 {continue}
		if section >= 0 && section < EDITOR_SECTION_LIMIT {p.section_matches[section] += len(matched)}
		if len(p.sections) > 0 && shown >= 0 && section != shown {continue}
		append(&p.items, Editor_Item{group = g, row = -1, count = len(matched)})
		for i in matched {
			value := ""
			if best == .Choice {
				fields := row_search_fields(p, &p.rows[i], shortcuts.chord)
				value, _ = choice_words_match(query, fields[:], &p.rows[i])
			}
			append(&p.items, Editor_Item{group = g, row = i, shortcut = matches[i], value = value})
			for part in 1 ..< row_lines(p.rows[i]) {
				append(&p.items, Editor_Item{group = g, row = i, part = part})
			}
		}
	}
	p.selected = 0
	for item, index in p.items {
		if item.group == selected.group && item.row == selected.row && item.part == 0 {p.selected = index}
	}
	// Rows wrapped before keep their heights; rows new to the page are wrapped at the next fit.
	p.wrap_stale = true
	editor_tops_build(p)
}

// Group indices in page order: by section, then rank, then the order they were added in.
@(private)
editor_group_order :: proc(p: ^Editor) -> []int {
	order := make([]int, len(p.groups), context.temp_allocator)
	before :: proc(a, b: Editor_Group) -> bool {
		return a.section < b.section || (a.section == b.section && a.rank < b.rank)
	}
	for i in 0 ..< len(order) {
		j := i
		for j > 0 && before(p.groups[i], p.groups[order[j - 1]]) {
			order[j] = order[j - 1]
			j -= 1
		}
		order[j] = i
	}
	return order
}

// Lists the search's matches across every section, from the top.
editor_filter :: proc(p: ^Editor) {
	p.search_scope = 0
	editor_list_top(p)
}

@(private)
editor_list_top :: proc(p: ^Editor) {
	clear(&p.items)
	editor_rebuild(p)
	first := 0
	for item, index in p.items {if item.row >= 0 {first = index; break}}
	if board := color_board_first(p); board >= 0 && color_board_shown(p) {first = board}
	p.scroll, p.scroll_fraction, p.outline_scroll = 0, 0, 0
	editor_select(p, first)
}

// Shows one section from its top, leaving any search, as Change Shortcut and Customize Colors do.
editor_section_show :: proc(p: ^Editor, section: int) {
	if section < 0 || section >= len(p.sections) {return}
	if editor_focus(p) != .Search {editor_keep(p); stop_editing(p)}
	p.keys = {}
	ui.field_set(&p.filter, "")
	p.section = section
	editor_filter(p)
}

// Choosing a section's tab: without a search it shows the section; with one it narrows the
// matches to the section, or, chosen again, lists every section's matches again.
editor_section_choose :: proc(p: ^Editor, section: int) {
	if section < 0 || section >= len(p.sections) {return}
	if !filtering(p) {editor_section_show(p, section); return}
	if editor_focus(p) != .Search && editor_focus(p) != .Page {editor_keep(p); stop_editing(p)}
	p.search_scope = p.search_scope == section + 1 ? 0 : section + 1
	editor_list_top(p)
}

// Makes a row of `section` listable before it is selected: switches the unsearched page to it,
// or widens a search narrowed to another section.
@(private)
editor_section_reach :: proc(p: ^Editor, section: int) {
	if len(p.sections) == 0 {return}
	if filtering(p) {
		if p.search_scope == 0 || p.search_scope == section + 1 {return}
		p.search_scope = 0
	} else {
		if section == p.section {return}
		p.section = section
	}
	p.scroll, p.scroll_fraction, p.outline_scroll = 0, 0, 0
	editor_rebuild(p)
}

// Each section's matching rows under the search.
editor_section_counts :: proc(p: ^Editor) -> []int {
	return p.section_matches[:min(len(p.sections), EDITOR_SECTION_LIMIT)]
}

// Sets the one profile whose inline editor is open, "" for none; only a reload's view writes it
// otherwise. A page about to reload calls this directly, since the reload rebuilds the page.
editor_profile_set_expanded :: proc(p: ^Editor, id: string) {
	delete(p.expanded)
	p.expanded = strings.clone(id)
}

// Opens one profile's inline editor and closes any other.
editor_profile_expand :: proc(p: ^Editor, id: string) {
	if id == "" {return}
	if p.expanded != id {editor_profile_set_expanded(p, id)}
	editor_rebuild(p)
	editor_select_profile(p, id)
}

editor_profile_collapse :: proc(p: ^Editor) {
	if p.expanded == "" {return}
	id := strings.clone(p.expanded, context.temp_allocator)
	editor_profile_set_expanded(p, "")
	editor_rebuild(p)
	editor_select_profile(p, id)
}

// Profile identity is independent of the page owner's reveal-key vocabulary.
@(private)
editor_select_profile :: proc(p: ^Editor, id: string) {
	for item, index in p.items {
		if item.row < 0 {continue}
		row := &p.rows[item.row]
		if row.kind == .Profile && row.profile == id {editor_select(p, index); return}
	}
}

editor_profile_toggle :: proc(p: ^Editor, id: string) {
	if p.expanded == id {editor_profile_collapse(p)} else {editor_profile_expand(p, id)}
}

// A table's index for a page item, counting only the `kind` blocks' first rows before it.
@(private)
block_index_at :: proc(p: ^Editor, item_index: int, kind: Order_Kind) -> int {
	count := 0
	for item, index in p.items {
		if index >= item_index {break}
		if item.row >= 0 && order_head(p.rows[item.row], kind) {count += 1}
	}
	return count
}

// A reorderable block's first row and the inline editor rows under it, as page lines: a profile or
// link program with its expanded editor, or a process group with its fields.
@(private)
Profile_Block :: struct {
	start, count: int,
}

// Which blocks are reordering or still settling, if any are.
@(private)
order_kind :: proc(p: ^Editor) -> (kind: Order_Kind, ok: bool) {
	switch o in p.order {
	case Order_Dragging:
		switch _ in o.block {
		case Order_Profile:
			return .Profiles, true
		case Order_Group:
			return .Process_Groups, true
		case Order_Opener:
			return .Openers, true
		case Order_Label:
			return .Quick_Labels, true
		case Order_Filter:
			return .Saved_Filters, true
		}
	case Order_Settling:
		return o.kind, true
	}
	return
}

// Whether a reorder drag of `kind` holds the pointer.
editor_order_dragging :: proc(p: ^Editor, kind: Order_Kind) -> bool {
	_, dragging := p.order.(Order_Dragging)
	current, _ := order_kind(p)
	return dragging && current == kind
}

// The insertion slot a drop would save, or -1 without a reorder drag.
editor_order_target :: proc(p: ^Editor) -> int {
	drag, dragging := p.order.(Order_Dragging)
	return dragging ? drag.target : -1
}

// The profile a reorder drag holds, or "".
editor_order_profile :: proc(p: ^Editor) -> string {
	drag, dragging := p.order.(Order_Dragging)
	if !dragging {return ""}
	profile, _ := drag.block.(Order_Profile)
	return profile.id
}

// The link program a reorder drag holds, or "".
editor_order_opener :: proc(p: ^Editor) -> string {
	drag, dragging := p.order.(Order_Dragging)
	if !dragging {return ""}
	opener, _ := drag.block.(Order_Opener)
	return opener.id
}

@(private)
order_block_free :: proc(block: Order_Block) {
	#partial switch b in block {
	case Order_Profile:
		delete(b.id)
	case Order_Opener:
		delete(b.id)
	}
}

// Starts a reorder drag, taking ownership of a profile or link program block's ID. Blocks still
// settling from an earlier drag of the same kind keep their drawn lines.
@(private)
order_begin :: proc(p: ^Editor, block: Order_Block, from: int, grab: f32) {
	grabbed: string
	kind := Order_Kind.Profiles
	switch b in block {
	case Order_Profile:
		grabbed = b.id
	case Order_Group:
		grabbed, kind = process_key(b.id), .Process_Groups
	case Order_Opener:
		grabbed, kind = b.id, .Openers
	case Order_Label:
		grabbed, kind = label_key(b.id), .Quick_Labels
	case Order_Filter:
		grabbed, kind = filter_key(b.id), .Saved_Filters
	}
	if current, ok := order_kind(p); ok && current != kind {profile_positions_clear(&p.profile_positions)}
	if drag, dragging := p.order.(Order_Dragging); dragging {order_block_free(drag.block)}
	p.order = Order_Dragging{block, from, from, grab}
	profile_positions_begin(p, grabbed)
}

// Ends a reorder drag, if one holds the pointer; its blocks settle from where they are drawn. The
// caller owns the returned block.
@(private)
order_release :: proc(p: ^Editor) -> (drag: Order_Dragging, ok: bool) {
	drag = p.order.(Order_Dragging) or_return
	kind, _ := order_kind(p)
	order_settle(p, kind)
	return drag, true
}

// Ends a drag's hold on the blocks: they settle while any have a drawn position, else the reorder
// is over. The caller has already freed or taken the grabbed block.
@(private)
order_settle :: proc(p: ^Editor, kind: Order_Kind) {
	p.order = nil
	if len(p.profile_positions) > 0 {p.order = Order_Settling{kind}}
}

// Drops a reorder drag without saving: the grabbed block eases back to its own place.
@(private)
order_cancel :: proc(p: ^Editor) {
	if drag, ok := order_release(p); ok {order_block_free(drag.block)}
}

@(private)
order_head :: proc(row: Editor_Row, kind: Order_Kind) -> bool {
	switch kind {
	case .Profiles:
		return row.kind == .Profile
	case .Process_Groups:
		return row.process_field == .Group
	case .Openers:
		return row.kind == .Opener
	case .Quick_Labels:
		return row.kind == .Quick_Label
	case .Saved_Filters:
		return row.kind == .Saved_Filter
	}
	return false
}

// Whether `row` is one of the editor rows under the block `head` starts.
@(private)
order_member :: proc(row, head: Editor_Row, kind: Order_Kind) -> bool {
	switch kind {
	case .Profiles:
		return row.kind != .Profile && row.profile == head.profile
	case .Process_Groups:
		return row.process_field != .Group && row.process == head.process
	case .Openers:
		return row.kind != .Opener && row.opener == head.opener
	case .Quick_Labels:
		return row.kind != .Quick_Label && row.label == head.label
	case .Saved_Filters:
		return row.kind != .Saved_Filter && row.filter == head.filter
	}
	return false
}

// The identity a block's position is kept under across a settings reload.
@(private)
order_block_key :: proc(head: Editor_Row, kind: Order_Kind) -> string {
	switch kind {
	case .Profiles:
		return head.profile
	case .Process_Groups:
		return head.key
	case .Openers:
		return head.opener
	case .Quick_Labels:
		return head.key
	case .Saved_Filters:
		return head.key
	}
	return ""
}

// The reorderable blocks of the reordering kind in page order. An expanded block includes its
// editor rows.
@(private)
profile_blocks :: proc(p: ^Editor) -> []Profile_Block {
	blocks := make([dynamic]Profile_Block, context.temp_allocator)
	kind, _ := order_kind(p)
	for item, index in p.items {
		if item.row < 0 || !order_head(p.rows[item.row], kind) {continue}
		head := p.rows[item.row]
		end := index + 1
		for end < len(p.items) && p.items[end].row >= 0 {
			if !order_member(p.rows[p.items[end].row], head, kind) {break}
			end += 1
		}
		append(&blocks, Profile_Block{index, end - index})
	}
	return blocks[:]
}

@(private)
profile_block_id :: proc(p: ^Editor, block: Profile_Block) -> string {
	kind, _ := order_kind(p)
	return order_block_key(p.rows[p.items[block.start].row], kind)
}

// Where block `index` belongs: its own line, or while a reorder drag is active, its line with the
// grabbed block's lines opened at the slot the pointer is nearest.
@(private)
profile_block_line :: proc(p: ^Editor, blocks: []Profile_Block, index: int) -> int {
	drag, dragging := p.order.(Order_Dragging)
	if !dragging || drag.from >= len(blocks) {return blocks[index].start}
	slot := drag.target <= drag.from ? drag.target : drag.target - 1
	line, others := blocks[0].start, 0
	for block, i in blocks {
		if i == drag.from {continue}
		if others == slot {line += blocks[drag.from].count}
		if i == index {return line}
		line += block.count
		others += 1
	}
	return line
}

@(private)
profile_positions_clear :: proc(positions: ^[dynamic]Profile_Position) {
	for entry in positions {delete(entry.id)}
	clear(positions)
}

@(private)
profile_position :: proc(p: ^Editor, id: string) -> ^Profile_Position {
	for &entry in p.profile_positions {if entry.id == id {return &entry}}
	return nil
}

// The position of the block the page line at `index` belongs to, and that block's first line.
@(private)
profile_line_entry :: proc(p: ^Editor, index: int) -> (entry: ^Profile_Position, start: int) {
	if len(p.profile_positions) == 0 || index < 0 || index >= len(p.items) || p.items[index].row < 0 {
		return nil, 0
	}
	row := p.rows[p.items[index].row]
	kind, _ := order_kind(p)
	start = index
	for start >= 0 && (p.items[start].row < 0 || !order_head(p.rows[p.items[start].row], kind)) {
		start -= 1
	}
	if start < 0 {return nil, 0}
	head := p.rows[p.items[start].row]
	if start != index && !order_member(row, head, kind) {return nil, 0}
	return profile_position(p, order_block_key(head, kind)), start
}

// How far from its own place, as an offset in lines, the page line at `index` is drawn while rows
// reorder. A block moves as one, by the offset of its first line.
@(private)
editor_line_shift :: proc(p: ^Editor, index: int) -> f32 {
	entry, start := profile_line_entry(p, index)
	return entry == nil ? 0 : editor_position_offset(p, entry.position.value) - editor_item_top(p, start)
}

// Whether the page line at `index` belongs to the block a reorder drag lifted, which draws on top.
@(private)
editor_line_lifted :: proc(p: ^Editor, index: int) -> bool {
	entry, _ := profile_line_entry(p, index)
	return entry != nil && entry.lifted
}

// Starts presenting every block at its drawn line, keeping blocks still settling where they are,
// and lifts the grabbed one. Call after the drag starts, which names the kind of block.
@(private)
profile_positions_begin :: proc(p: ^Editor, grabbed: string) {
	for block in profile_blocks(p) {
		id := profile_block_id(p, block)
		entry := profile_position(p, id)
		if entry == nil {
			owned, clone_error := strings.clone(id)
			if clone_error != nil {continue}
			line := f32(block.start)
			if _, append_error := append(
				&p.profile_positions,
				Profile_Position{id = owned, position = {value = line, target = line}},
			); append_error != nil {delete(owned); continue}
			entry = &p.profile_positions[len(p.profile_positions) - 1]
		}
		entry.lifted = id == grabbed
	}
}

// Moves the grabbed block with the pointer and opens its slot among the others, as the tab strip
// does. The drag's target keeps the insertion slot the drop will save.
@(private)
profile_drag_move :: proc(p: ^Editor, l: Editor_Layout, y: f32) -> bool {
	drag, dragging := &p.order.(Order_Dragging)
	if !dragging {return false}
	blocks := profile_blocks(p)
	if drag.from >= len(blocks) {return false}
	grabbed := blocks[drag.from]
	first := blocks[0].start
	last := blocks[len(blocks) - 1].start + blocks[len(blocks) - 1].count
	top := clamp(
		editor_offset_position(p, (y - l.list.y) / l.row_height + editor_scroll_offset(p) - drag.grab),
		f32(first),
		f32(last - grabbed.count),
	)
	slot, others, line := 0, 0, first
	nearest := abs(top - f32(line))
	for block, i in blocks {
		if i == drag.from {continue}
		line += block.count
		others += 1
		if distance := abs(top - f32(line)); distance < nearest {slot, nearest = others, distance}
	}
	drag.target = slot <= drag.from ? slot : slot + 1
	if entry := profile_position(p, profile_block_id(p, grabbed)); entry != nil {
		ui.motion_target(&entry.position, top, 0, .Linear, false)
	}
	return true
}

// Eases reordering blocks toward their lines; returns whether the page must redraw. Positions are
// dropped, and the reorder ends, once the drag has ended and every block has settled.
editor_profiles_animate :: proc(p: ^Editor, enabled: bool, frame: ui.Frame_Time) -> bool {
	if len(p.profile_positions) == 0 {return false}
	blocks := profile_blocks(p)
	_, dragging := p.order.(Order_Dragging)
	changed, moving := false, false
	for i := 0; i < len(p.profile_positions); {
		entry := &p.profile_positions[i]
		block := -1
		for b, index in blocks {
			if profile_block_id(p, b) == entry.id {block = index; break}
		}
		if block < 0 {
			delete(entry.id)
			ordered_remove(&p.profile_positions, i)
			changed = true
			continue
		}
		if !dragging || !entry.lifted {
			line := f32(profile_block_line(p, blocks, block))
			ui.motion_target(&entry.position, line, ui.REORDER_DURATION, .Decelerate, enabled)
		}
		changed = ui.motion_update(&entry.position, frame) || changed
		moving ||= ui.motion_active(entry.position)
		i += 1
	}
	if !dragging && !moving {
		profile_positions_clear(&p.profile_positions)
		order_settle(p, .Profiles)
	}
	return changed
}

// The page lines to draw, in paint order. Rows that are reordering may be drawn away from their own
// lines, so every block line is considered and the lifted block paints last.
@(private)
editor_drawn_lines :: proc(p: ^Editor, l: Editor_Layout) -> []int {
	first, last := p.scroll, editor_shown_end(p, l.rows)
	if len(p.profile_positions) == 0 {
		lines := make([]int, max(0, last - first), context.temp_allocator)
		for &line, i in lines {line = first + i}
		return lines
	}
	if blocks := profile_blocks(p); len(blocks) > 0 {
		first = min(first, blocks[0].start)
		last = max(last, blocks[len(blocks) - 1].start + blocks[len(blocks) - 1].count)
	}
	lines := make([dynamic]int, 0, last - first, context.temp_allocator)
	scrolled := editor_scroll_offset(p)
	for lifted in ([?]bool{false, true}) {
		for index in first ..< last {
			if editor_line_lifted(p, index) != lifted {continue}
			drawn := editor_item_top(p, index) - scrolled + editor_line_shift(p, index)
			if drawn + editor_item_lines(p, index) <= 0 || drawn >= f32(l.rows) {continue}
			append(&lines, index)
		}
	}
	return lines[:]
}

// Whether reordering rows are moving, or have settled after a drop and still need releasing.
editor_profiles_animating :: proc(p: ^Editor) -> bool {
	for entry in p.profile_positions {if ui.motion_active(entry.position) {return true}}
	_, settling := p.order.(Order_Settling)
	return settling && len(p.profile_positions) > 0
}

// The tab the section underline rests under: the shown section, the one a search is narrowed to,
// or none while a search lists every section.
@(private)
editor_underlined_section :: proc(p: ^Editor) -> int {
	if len(p.sections) == 0 {return -1}
	return filtering(p) ? p.search_scope - 1 : p.section
}

// Advances everything on the page that moves: reordering rows, the theme strip and the section
// underline, which slides between tabs as the window's tab underline does. True when the page must
// draw again.
editor_animate :: proc(p: ^Editor, enabled: bool, frame: ui.Frame_Time) -> bool {
	changed := editor_profiles_animate(p, enabled, frame)
	changed = editor_strip_animate(p, enabled, frame) || changed
	changed = color_board_animate(p, enabled, frame) || changed
	target := editor_underlined_section(p)
	if target < 0 {
		changed ||= p.underline_shown
		p.underline_shown = false
		return changed
	}
	// An underline that was hidden appears under its tab rather than sliding in from the last one.
	if !p.underline_shown {
		p.section_underline = {value = f32(target), target = f32(target)}
		p.underline_shown = true
		changed = true
	}
	ui.motion_target(&p.section_underline, f32(target), ui.REORDER_DURATION, .Decelerate, enabled)
	return ui.motion_update(&p.section_underline, frame) || changed
}

editor_animating :: proc(p: ^Editor) -> bool {
	return editor_profiles_animating(p) || ui.motion_active(p.section_underline) || editor_strip_animating(p) ||
		color_board_animating(p)
}

@(private)
profile_menu_shown :: proc(p: ^Editor) -> bool {
	_, shown := p.mode.(Editor_Profile_Menu)
	return shown
}

// Moves the selection by `delta` lines, passing over group headers in the direction of travel.
@(private)
editor_step :: proc(p: ^Editor, delta: int) {
	if len(p.items) == 0 {return}
	direction := delta < 0 ? -1 : 1
	index := clamp(p.selected + delta, 0, len(p.items) - 1)
	for index >= 0 && index < len(p.items) && (p.items[index].row < 0 || p.items[index].part > 0) {
		index += direction
	}
	if index < 0 || index >= len(p.items) {
		index = clamp(p.selected + delta, 0, len(p.items) - 1)
		for index >= 0 && index < len(p.items) && (p.items[index].row < 0 || p.items[index].part > 0) {
			index -= direction
		}
	}
	if index >= 0 && index < len(p.items) {editor_select(p, index)}
}

// The furthest page position, where the page's last line meets the bottom of the list.
@(private)
max_scroll :: proc(p: ^Editor) -> f32 {
	if color_board_shown(p) {return f32(color_board_max_scroll(p))}
	length := editor_item_top(p, len(p.items))
	return editor_offset_position(p, max(0, length - f32(max(1, p.visible_rows))))
}

// Scrolls the page, or the outline under the pointer, without moving the selection.
editor_wheel :: proc(p: ^Editor, l: Editor_Layout, x, y: f32, rows: int) {
	if profile_menu_shown(p) {ui.menu_wheel(&p.profile_menu, rows); return}
	if c, a, open := editor_dropdown(p, l); open && ui.dropdown_contains(&p.dropdown, c, a, x, y, l.scale) {
		_ = ui.dropdown_wheel(&p.dropdown, c, a, rows, l.scale)
		return
	}
	if editor_popup(p) == .Shortcuts && render.rect_contains(editor_popup_rect(p, l), x, y) {
		if row := editor_row(p); row != nil {
			shortcut_capture_wheel(&p.capture, row.value, l.page, l.scale, rows)
		}
		return
	}
	if editor_popup(p) == .Curve && render.rect_contains(editor_popup_rect(p, l), x, y) {
		editor_motion_wheel(p, rows)
		return
	}
	if render.rect_contains(l.outline, x, y) && !editor_chained(p) {
		p.outline_scroll = clamp(
			p.outline_scroll - rows,
			0,
			max(0, len(outline_entries(p)) - outline_rows(l)),
		)
		return
	}
	if editor_strip_wheel(p, l, x, y, rows) {return}
	editor_scroll_by(p, -f32(rows) * PAGE_WHEEL_LINE)
}

// Scrolls the page `dip` DIPs toward its end, or toward its start when negative, without moving the
// selection.
editor_scroll_by :: proc(p: ^Editor, dip: f32) {
	p.jump_group = -1
	editor_scroll_keep(p, editor_offset_position(p, editor_scroll_offset(p) + dip / ROW_HEIGHT))
}

// The page lines of every group header, in page order; the outline lists them.
@(private)
outline_entries :: proc(p: ^Editor) -> []int {
	entries := make([dynamic]int, context.temp_allocator)
	for item, index in p.items {if item.row < 0 {append(&entries, index)}}
	return entries[:]
}

@(private)
outline_rows :: proc(l: Editor_Layout) -> int {
	return l.outline_row_height > 0 ? int(l.outline.height / l.outline_row_height) : 0
}

// The group the page is showing: the one last chosen in the outline, otherwise the one at the top.
editor_active_group :: proc(p: ^Editor) -> int {
	if len(p.items) == 0 {return -1}
	for item in p.items {if item.row < 0 && item.group == p.jump_group {return p.jump_group}}
	if color_board_shown(p) {return color_board_group_at(p)}
	return p.items[clamp(p.scroll, 0, len(p.items) - 1)].group
}

// Scrolls the chosen outline group's header to the top of the page and selects its first setting.
editor_jump :: proc(p: ^Editor, entry: int) {
	entries := outline_entries(p)
	if entry < 0 || entry >= len(entries) {return}
	header := entries[entry]
	if editor_focus(p) != .Search {editor_keep(p); stop_editing(p)}
	top := color_board_shown(p) ? color_board_line(p, header) : header
	editor_scroll_keep(p, f32(top))
	editor_select(p, header + 1)
	editor_scroll_keep(p, f32(top))
	p.jump_group = p.items[header].group
}

@(private)
flip_toggle :: proc(p: ^Editor) -> Editor_Outcome {
	ui.field_set(&p.value, ui.field_string(&p.value) == "true" ? "false" : "true")
	return .Save
}

@(private)
choice_index :: proc(row: ^Editor_Row, value: string) -> int {
	for name, i in row.choices {if name == value {return i}}
	return 0
}

// What a single choice displays: its label, or the value itself.
@(private)
choice_label :: proc(row: ^Editor_Row, value: string) -> string {
	if len(row.choice_labels) == 0 {return value}
	for name, i in row.choices {if name == value && row.choice_labels[i] != "" {return row.choice_labels[i]}}
	return value
}

// What a choice's field shows: a multiple choice lists the labels of its options that are on.
@(private)
choice_text :: proc(p: ^Editor, row: ^Editor_Row, selected: bool, value: string) -> string {
	if row.multiple {return choice_set_label(row.choice_labels, selected ? p.choice_set : row.choice_mask)}
	return choice_label(row, value)
}

@(private)
choose :: proc(p: ^Editor, row: ^Editor_Row, index: int) -> Editor_Outcome {
	if popup, open := p.mode.(Editor_Choice_Popup); open && popup.link {
		return board_link_choose(p, row, index)
	}
	if len(row.choices) == 0 {return .None}
	next := clamp(index, 0, len(row.choices) - 1)
	if row.multiple {return choice_set_toggle(p, next)}
	editor_mode_set(p, Editor_Editing{})
	if row.choices[next] == ui.field_string(&p.value) {return .Changed}
	ui.field_set(&p.value, row.choices[next])
	return .Save
}

@(private)
open_choices :: proc(p: ^Editor, row: ^Editor_Row) {
	editor_mode_set(p, Editor_Choice_Popup{})
	ui.dropdown_open(&p.dropdown, editor_dropdown_choices(p, row))
}

@(private)
start_capture :: proc(p: ^Editor) {
	shortcut_capture_start(&p.capture)
	editor_mode_set(p, Editor_Shortcut{})
	editor_message(p, p.capture.hint, false)
}

@(private)
open_shortcuts :: proc(p: ^Editor) {
	shortcut_capture_open(&p.capture)
	editor_mode_set(p, Editor_Shortcut{})
	editor_message(p, p.capture.hint, false)
}

// What a capture outcome means for the page: a save leaves the field, Escape closes it, Tab moves to
// the Key positions switch, and a new hint shows in the header.
@(private)
shortcut_outcome :: proc(p: ^Editor, outcome: Shortcut_Capture_Outcome) -> Editor_Outcome {
	switch outcome {
	case .None:
		return .None
	case .Changed:
	case .Hinted:
		editor_message(p, p.capture.hint, p.capture.error)
	case .Save:
		editor_mode_set(p, Editor_Editing{})
		return .Save
	case .Cancel:
		stop_editing(p)
	case .Positions:
		editor_mode_set(p, Editor_Positions{})
		editor_message(p, "", false)
	}
	return .Changed
}

@(private)
text_kind :: proc(kind: Row_Kind) -> bool {
	return(
		kind == .Text ||
		kind == .Integer ||
		kind == .Number ||
		kind == .Color ||
		kind == .Optional_Color ||
		kind == .Icon_File \
	)
}

// Moves the focus ring across a table row's controls.
@(private)
profile_control_step :: proc(p: ^Editor, row: ^Editor_Row, step: int) {
	order: [5]Profile_Control
	order[0], order[1], order[2], order[3], order[4] = .Expand, .Radio, .Hidden, .Duplicate, .Remove
	count := .Protected in row.flags ? 4 : 5
	parts := editor_profile_parts(p, p.fit_layout, p.selected)
	if parts.more.width > 0 {
		order[0] = .Expand
		count = 1
		if parts.radio.width > 0 {order[count] = .Radio; count += 1}
		if parts.toggle.width > 0 {order[count] = .Hidden; count += 1}
		order[count] = .More
		count += 1
	}
	index := 0
	for control, i in order[:count] {if control == p.profile_control {index = i}}
	p.profile_control = order[(index + step + count) % count]
}

// Runs the control under the focus ring of a profile row. Radio, Hidden, Duplicate and Remove name
// a settings write the page owner performs; Expand stays inside the editor.
@(private)
profile_activate :: proc(p: ^Editor, row: ^Editor_Row) -> Editor_Outcome {
	switch p.profile_control {
	case .Radio:
		return profile_request(p, .Default, row.profile)
	case .Hidden:
		editor_request_set(p, Profile_Hidden_Request{strings.clone(row.profile), .Hidden not_in row.flags})
		return .Profile_Action
	case .Expand:
		editor_profile_toggle(p, row.profile)
		return .Changed
	case .Duplicate:
		return profile_request(p, .Duplicate, row.profile)
	case .Remove:
		return profile_request(p, .Remove, row.profile)
	case .More:
		editor_profile_menu_open(p, row, editor_profile_parts(p, p.fit_layout, p.selected))
		return .Changed
	}
	return .None
}

// Activates the selected row from the keyboard: toggles flip, lists open, fields take the keyboard.
@(private)
activate :: proc(p: ^Editor, row: ^Editor_Row) -> Editor_Outcome {
	switch row.kind {
	case .Action:
		return .Save
	case .Toggle:
		editor_mode_set(p, Editor_Editing{})
		return flip_toggle(p)
	case .Choice:
		open_choices(p, row)
	case .Shortcut:
		if row.shortcut_mode == .Alternatives {open_shortcuts(p)} else {start_capture(p)}
	case .Color, .Optional_Color:
		editor_mode_set(p, Editor_Color_Popup{})
		ui.field_select_all(&p.value)
	case .Text, .Integer, .Number, .Icon_File:
		editor_mode_set(p, Editor_Editing{})
		ui.field_select_all(&p.value)
	case .Curve:
		motion_popover_open(p, row)
	case .Process_Group, .Motion_Context:
	case .Theme_Strip:
		editor_mode_set(p, Editor_Editing{})
		editor_strip_enter(p, false)
	case .Opener, .Quick_Label, .Saved_Filter:
		// The keyboard reaches the line's controls; Delete removes and Enter opens the fields.
		editor_mode_set(p, Editor_Editing{})
	case .Profile:
		if editor_focus(p) == .Control {return profile_activate(p, row)}
		editor_profile_toggle(p, row.profile)
	case .Profile_Add:
		return .Save
	}
	return .Changed
}

// Tab and Shift+Tab walk the page as a browser walks a form: the search, then each row's control
// in page order (a shortcut row's Key positions switch after its field), then Reset to Defaults,
// and round again. Landing on a control only focuses it; Enter or Space acts on it.
@(private)
editor_tab :: proc(p: ^Editor, row: ^Editor_Row, back: bool) -> Editor_Outcome {
	focus := editor_focus(p)
	if editor_popup(p) != .None {editor_mode_set(p, Editor_Editing{})}
	if editor_strip_tab(p, row, focus, back) {return .Changed}
	if row != nil && row.kind == .Shortcut {
		if focus == .Control && !back {editor_mode_set(p, Editor_Positions{}); return .Changed}
		if focus == .Positions && back {editor_mode_set(p, Editor_Editing{}); return .Changed}
	}
	target := -1
	switch focus {
	case .Search, .Page:
		if !back && row != nil {target = p.selected}
	case .Reset_All:
		if back {target = editor_tab_row(p, len(p.items), -1)}
	case .Control, .Positions:
		target = editor_tab_row(p, p.selected, back ? -1 : 1)
	}
	if target < 0 {
		// Past the last row lies Reset to Defaults, and before the first the search.
		if focus == .Control {editor_keep(p)}
		if focus != .Search {stop_editing(p)}
		if focus == .Search || focus == .Page || (focus != .Reset_All && !back) {
			editor_mode_set(p, Editor_Reset_All{})
		} else {
			editor_mode_set(p, Editor_Browsing{})
		}
		return .Changed
	}
	if target != p.selected {
		before := p.selected
		editor_select(p, target)
		if p.selected == before {return .Changed}
	}
	next := editor_row(p)
	switch {
	case next.kind == .Shortcut && back:
		editor_mode_set(p, Editor_Positions{})
	case next.kind == .Theme_Strip:
		editor_mode_set(p, Editor_Editing{})
		editor_strip_enter(p, back)
	case next.kind == .Profile:
		editor_mode_set(p, Editor_Editing{})
		p.profile_control = .Radio
	case text_kind(next.kind):
		editor_mode_set(p, Editor_Editing{})
		ui.field_select_all(&p.value)
	case:
		editor_mode_set(p, Editor_Editing{})
	}
	return .Changed
}

// The next page line holding a row from `from` in `step`'s direction, or -1 when none is left.
@(private)
editor_tab_row :: proc(p: ^Editor, from, step: int) -> int {
	for index := from + step; index >= 0 && index < len(p.items); index += step {
		if p.items[index].row >= 0 && p.items[index].part == 0 {return index}
	}
	return -1
}

@(private)
popup_key :: proc(p: ^Editor, row: ^Editor_Row, e: input.Key_Event) -> (Editor_Outcome, bool) {
	if c, a, open := editor_dropdown(p, p.fit_layout); open {
		outcome, taken := ui.dropdown_key(&p.dropdown, c, a, e, p.fit_layout.scale)
		switch outcome {
		case .None:
			return .None, taken
		case .Changed:
			return .Changed, true
		case .Chosen:
			return choice_choose(p, row), true
		case .Closed:
			editor_mode_set(p, Editor_Editing{})
			return .Changed, true
		case .Font_Filter:
			// The page owner saves the other filter; the page it publishes lists those fonts.
			return .Font_Filter, true
		}
	}
	#partial switch e.key {
	case .Escape:
		editor_mode_set(p, Editor_Editing{})
		return .Changed, true
	case .Enter, .Numpad_Enter:
		editor_mode_set(p, Editor_Editing{})
		return .Save, true
	}
	return .None, false
}

// Takes the raw key event: capture needs the physical key, and navigation uses the layout's key.
// Enter on a recorded chord another command holds opens a conflict chain instead of saving it.
editor_key :: proc(p: ^Editor, raw: input.Key_Event) -> Editor_Outcome {
	if !raw.pressed {return .None}
	if editor_chained(p) {return editor_chain_result(p, shortcut_chain_key(&p.chain, raw))}
	if profile_menu_shown(p) {
		switch ui.menu_key(&p.profile_menu, raw) {
		case .Chosen: return editor_profile_menu_choose(p)
		// Escape closes the menu; the keyboard stays on the row's More control.
		case .Closed: editor_mode_set(p, Editor_Editing{})
		case .None, .Changed, .Submenu:
		}
		return .Changed
	}
	row := editor_row(p)
	if _, shortcut := p.mode.(Editor_Shortcut); shortcut && row != nil {
		visible := shortcut_capture_popup_rows(row.value, p.fit_layout.page, p.fit_layout.scale)
		outcome := shortcut_capture_key(&p.capture, &p.value, row.value, row.shortcut_mode, raw, visible)
		if outcome == .Save && shortcut_capture_used_by(&p.capture) != "" {
			editor_chain_open(p, row)
			return .Changed
		}
		if outcome == .Hinted || outcome == .Changed {editor_shortcut_check(p, row)}
		return shortcut_outcome(p, outcome)
	}
	// Recording takes every key, app shortcuts included; a recorded search keeps its own few.
	if p.keys.state == .Recording {
		return editor_key_search_step(p, key_search_record(&p.keys, raw, p.capture.leader))
	}
	e := raw
	e.key = commands.logical_key(raw.key, raw.unshifted)
	// Escape drops a reorder drag before anything else, and the block eases back to its place.
	if _, reordering := p.order.(Order_Dragging); reordering && e.key == .Escape {
		order_cancel(p)
		return .Changed
	}
	if row != nil && row.kind == .Profile && e.key == .Context_Menu {
		editor_profile_menu_open(p, row, editor_profile_parts(p, p.fit_layout, p.selected))
		return .Changed
	}
	focus := editor_focus(p)
	// Ctrl+F is the one key that takes the keyboard to the search, as in a browser, from any control
	// or open list.
	if e.key == .F && .Control in e.modifiers && .Alt not_in e.modifiers {
		if focus != .Search {editor_keep(p); stop_editing(p)}
		ui.field_select_all(&p.filter)
		return .Changed
	}
	if focus == .Search && key_search_toggles(raw) {return editor_key_search_toggle(p)}
	if focus == .Search && p.keys.state == .Recorded {
		if step, handled := key_search_recorded_key(&p.keys, e); handled {return editor_key_search_step(p, step)}
	}
	if focus == .Reset_All {
		if e.key == .Enter || e.key == .Numpad_Enter || e.key == .Space {return .Reset_All}
		if e.key == .Escape {editor_mode_set(p, Editor_Browsing{}); return .Changed}
		if e.key != .Tab {return .None}
	}
	if result, handled := color_board_key(p, row, e); handled {return result}
	if result, handled := editor_process_key(p, row, e); handled {return result}
	if result, handled := editor_opener_key(p, row, e); handled {return result}
	if result, handled := editor_label_key(p, row, e); handled {return result}
	if result, handled := editor_filter_key(p, row, e); handled {return result}
	if result, handled := editor_motion_key(p, row, e); handled {return result}
	if result, handled := editor_strip_key(p, row, e); handled {return result}
	if editor_popup(p) != .None && row != nil {
		if outcome, handled := popup_key(p, row, e); handled {return outcome}
	}
	control := .Control in e.modifiers && .Alt not_in e.modifiers
	// Ctrl+Page Up and Down move between sections, wrapping, as they move between a browser's tabs.
	// Under a search they step through every section's matches, then each section's alone.
	if control && (e.key == .Page_Up || e.key == .Page_Down) && len(p.sections) > 0 {
		step := e.key == .Page_Up ? -1 : 1
		if filtering(p) {
			stops := len(p.sections) + 1
			p.search_scope = (p.search_scope + step + stops) %% stops
			editor_list_top(p)
		} else {
			editor_section_show(p, (p.section + step + len(p.sections)) %% len(p.sections))
		}
		return .Changed
	}
	if .Alt in e.modifiers && (e.key == .Arrow_Up || e.key == .Arrow_Down) {
		entries := outline_entries(p)
		for header, entry in entries {
			if p.items[header].group == editor_active_group(p) {
				editor_jump(p, clamp(entry + (e.key == .Arrow_Up ? -1 : 1), 0, len(entries) - 1))
				break
			}
		}
		return .Changed
	}
	#partial switch e.key {
	case .Escape:
		// Escape leaves an expanded field first, then collapses the row from its table line.
		if row != nil &&
		   row.profile != "" &&
		   row.profile == p.expanded &&
		   (focus != .Control || row.kind == .Profile) {
			editor_profile_collapse(p)
			return .Changed
		}
		if row != nil &&
		   row.opener != "" &&
		   row.opener == p.opener_expanded &&
		   (focus != .Control || row.kind == .Opener) {
			editor_opener_toggle(p, row.opener)
			return .Changed
		}
		if row != nil &&
		   row.label > 0 &&
		   row.label == p.label_expanded &&
		   (focus != .Control || row.kind == .Quick_Label) {
			editor_label_toggle(p, row.label)
			return .Changed
		}
		if row != nil &&
		   row.filter > 0 &&
		   row.filter == p.filter_expanded &&
		   (focus != .Control || row.kind == .Saved_Filter) {
			editor_filter_toggle(p, row.filter)
			return .Changed
		}
		if focus != .Search {
			stop_editing(p)
			return .Changed
		}
		if len(p.filter.bytes) == 0 {return .None}
		ui.field_set(&p.filter, "")
		editor_filter(p)
		return .Changed
	case .Tab:
		return editor_tab(p, row, .Shift in e.modifiers)
	case .Arrow_Up:
		editor_step(p, -1); return .Changed
	case .Arrow_Down:
		editor_step(p, 1); return .Changed
	case .P, .N:
		if control {
			editor_step(p, e.key == .N ? 1 : -1)
			return .Changed
		}
	case .Page_Up:
		editor_step(p, -max(1, p.visible_rows)); return .Changed
	case .Page_Down:
		editor_step(p, max(1, p.visible_rows)); return .Changed
	case .Enter, .Numpad_Enter:
		if row == nil {return focus == .Search && p.free != nil ? .Assign_Shortcut : .None}
		if focus == .Positions {p.capture.physical = !p.capture.physical; return .Changed}
		if focus == .Control && text_kind(row.kind) {
			editor_mode_set(p, Editor_Editing{})
			return .Save
		}
		if row.kind == .Profile && focus == .Control {return profile_activate(p, row)}
		return activate(p, row)
	case .Space:
		if focus == .Positions {p.capture.physical = !p.capture.physical; return .Changed}
		if row == nil {return .None}
		if focus == .Control && row.kind == .Profile {
			return profile_activate(p, row)
		}
		// As in a browser, Space presses the focused switch, list or button.
		if focus == .Control && !text_kind(row.kind) {return activate(p, row)}
	case .Arrow_Left, .Arrow_Right:
		left := e.key == .Arrow_Left
		if row != nil && row.kind == .Profile {
			if focus == .Control {
				profile_control_step(p, row, left ? -1 : 1)
				return .Changed
			}
			if left {editor_profile_collapse(p)} else {editor_profile_expand(p, row.profile)}
			return .Changed
		}
		if focus == .Control && row != nil && row.kind == .Choice {
			return choose(p, row, choice_index(row, ui.field_string(&p.value)) + (left ? -1 : 1))
		}
	case .D:
		if control {break}
		// Row shortcuts only run from the row's own control focus. While the search has focus,
		// the same letters belong to the filter.
		if focus == .Control && row != nil && row.kind == .Profile {
			return profile_request(p, .Default, row.profile)
		}
	case .Delete, .Backspace:
		if control {break}
		if focus == .Control && row != nil && row.kind == .Profile {
			if .Protected in row.flags {return .Changed}
			return profile_request(p, .Remove, row.profile)
		}
	case .R:
		if control {return row == nil ? .None : .Reset}
	}
	switch focus {
	case .Positions, .Reset_All, .Page:
		return .None
	case .Control:
		if row != nil && text_kind(row.kind) {
			if ui.field_key(&p.value, e) == .Edited {sync_color(p)}
			return .Changed
		}
		// A focused switch, list or button keeps the keyboard; Ctrl+F reaches the search.
		return .None
	case .Search:
	}
	// The hidden text of a recorded search is not edited; typing returns through editor_text.
	if p.keys.state != .Off {return .None}
	if ui.field_key(&p.filter, e) == .Edited {editor_filter(p)}
	return .Changed
}

// Turns the search field's record mode on or off; turning it on moves the keyboard to the search.
editor_key_search_toggle :: proc(p: ^Editor) -> Editor_Outcome {
	if p.keys.state != .Off {
		key_search_leave(&p.keys, &p.filter)
	} else {
		if editor_focus(p) != .Search {editor_keep(p); stop_editing(p)}
		key_search_start(&p.keys)
	}
	editor_filter(p)
	return .Changed
}

@(private)
editor_key_search_step :: proc(p: ^Editor, step: Key_Search_Step) -> Editor_Outcome {
	switch step {
	case .None:
		return .None
	case .Changed:
	case .Leave:
		key_search_leave(&p.keys, &p.filter)
	}
	editor_filter(p)
	return .Changed
}

// Whether the page records raw keys for its search, which then come before app shortcuts.
editor_recording :: proc(p: ^Editor) -> bool {return p.keys.state == .Recording}

// The chord the empty search offers to assign, which Assign_Shortcut hands to the page owner.
editor_free_chord :: proc(p: ^Editor) -> Maybe(input.Shortcut) {return p.free}

editor_text :: proc(p: ^Editor, text: string) {
	if editor_capturing(p) || editor_chained(p) {return}
	switch p.keys.state {
	case .Off:
	case .Recording:
		return
	case .Recorded:
		// Typing over recorded keys starts a new text search.
		p.keys = {}
		ui.field_set(&p.filter, "")
	}
	#partial switch _ in p.mode {
	case Editor_Positions, Editor_Reset_All:
		return
	}
	if color_board_text(p) {return}
	row := editor_row(p)
	if curve, open := p.mode.(Editor_Curve_Popup); open && curve.naming {
		_ = ui.field_text(&p.motion_name, text)
		return
	}
	if _, open := p.mode.(Editor_Choice_Popup); open && row != nil {
		_ = ui.dropdown_text(&p.dropdown, editor_dropdown_choices(p, row), text)
		return
	}
	focus := editor_focus(p)
	if focus == .Control && row != nil && text_kind(row.kind) {
		if ui.field_text(&p.value, text) == .Edited {sync_color(p)}
		return
	}
	// Only a focused text field or the search takes typing; Ctrl+F moves to the search.
	if focus != .Search {return}
	if ui.field_text(&p.filter, text) == .Edited {
		editor_filter(p)
	}
}

// Pasted text replaces the focused field's selection up to its first line break.
editor_paste :: proc(p: ^Editor, text: string) {
	line := text
	if end := strings.index_any(text, "\r\n"); end >= 0 {line = text[:end]}
	editor_text(p, line)
}

// The selected text of the focused field, for copying.
editor_selection :: proc(p: ^Editor) -> string {
	if editor_chained(p) {return ""}
	if c, _, open := editor_dropdown(p, p.fit_layout); open && c.searchable {
		return ui.dropdown_selection(&p.dropdown, c)
	}
	switch editor_focus(p) {
	case .Search:
		// Recorded keys are drawn as keycaps; the text behind them is not on screen to copy.
		return p.keys.state != .Off ? "" : ui.field_selected_text(&p.filter)
	case .Control:
		if !editor_capturing(p) {return ui.field_selected_text(&p.value)}
	case .Positions, .Reset_All, .Page:
	}
	return ""
}

// Removes the selected text of the focused field after it was copied.
editor_cut :: proc(p: ^Editor) {
	if editor_selection(p) == "" {return}
	if c, _, open := editor_dropdown(p, p.fit_layout); open && c.searchable {
		_ = ui.dropdown_text(&p.dropdown, c, "")
		return
	}
	if editor_focus(p) == .Control {
		if row := editor_row(p); row != nil && text_kind(row.kind) {
			ui.field_text(&p.value, "")
			sync_color(p)
		}
	} else {
		ui.field_text(&p.filter, "")
		editor_filter(p)
	}
}

// Lays the page out inside a settings tab's card. A page with `sections` puts their tabs at the top
// of the list column, beside the search on a wide page and under it on a narrow one.
editor_layout :: proc(area: render.Rect, scale: f32, sections := false) -> Editor_Layout {
	s := scale
	pad := 24 * s
	bottom := area.y + area.height - pad / 2
	l := Editor_Layout {
		page       = area,
		row_height = ROW_HEIGHT * s,
		scale      = s,
	}
	if area.width < OUTLINE_MIN_PAGE * s {
		width := max(0, min(960 * s, area.width - 2 * pad))
		x := area.x + max(pad, (area.width - width) / 2)
		l.filter = {x, area.y + 52 * s, width, ui.HEIGHT_STANDARD * s}
		top := l.filter.y + l.filter.height + 12 * s
		if sections {
			l.sections = {x, top, width, ui.HEIGHT_STANDARD * s}
			top += l.sections.height + 12 * s
		}
		l.rows = max(0, int((bottom - top) / l.row_height))
		l.list = {x, top, width, f32(l.rows) * l.row_height}
		return l
	}
	// The outline and list stay together as one block, centered once the list reaches its maximum width.
	gutter := 24 * s
	width := max(0, min(960 * s, area.width - 2 * pad - OUTLINE_WIDTH * s - gutter))
	outline_x := area.x + max(pad, (area.width - OUTLINE_WIDTH * s - gutter - width) / 2)
	l.filter = {outline_x, area.y + 52 * s, OUTLINE_WIDTH * s, ui.HEIGHT_STANDARD * s}
	outline_top := l.filter.y + l.filter.height + 12 * s
	l.outline_row_height = OUTLINE_ROW_HEIGHT * s
	l.outline = {outline_x, outline_top, OUTLINE_WIDTH * s, max(0, bottom - outline_top)}
	x := outline_x + OUTLINE_WIDTH * s + gutter
	top := l.filter.y
	if sections {
		l.sections = {x, top, width, ui.HEIGHT_STANDARD * s}
		top = outline_top
	}
	l.rows = max(0, int((bottom - top) / l.row_height))
	l.list = {x, top, width, f32(l.rows) * l.row_height}
	l.status_x = x
	return l
}

// One section tab, left to right along the tab bar; they share the bar once it is too narrow.
editor_section_rect :: proc(p: ^Editor, l: Editor_Layout, section: int) -> render.Rect {
	if l.sections.width <= 0 || section < 0 || section >= len(p.sections) {return {}}
	width := min(SECTION_TAB_WIDTH * l.scale, l.sections.width / f32(len(p.sections)))
	return {l.sections.x + f32(section) * width, l.sections.y, width, l.sections.height}
}

@(private)
editor_section_at :: proc(p: ^Editor, l: Editor_Layout, x, y: f32) -> int {
	for _, i in p.sections {if render.rect_contains(editor_section_rect(p, l, i), x, y) {return i}}
	return -1
}

// The page's scrollbar, in the gutter right of the list; nothing when every line fits.
editor_page_scrollbar :: proc(p: ^Editor, l: Editor_Layout) -> (bar: ui.Scrollbar, visible: bool) {
	if editor_chained(p) {return}
	s := l.scale
	width := ui.SCROLLBAR_TRACK * s
	x := min(l.list.x + l.list.width + ui.SPACE_1 * s, l.page.x + l.page.width - width)
	area := render.Rect{x, l.list.y, width, l.list.height}
	// In pixels, so the thumb moves with a page scrolled partway through a line.
	length := color_board_shown(p) ? f32(color_board_lines(p, l)) : editor_item_top(p, len(p.items))
	extent := ui.Scroll_Extent {
		int(length * l.row_height),
		int(f32(l.rows) * l.row_height),
		int(math.round(editor_scroll_offset(p) * l.row_height)),
	}
	return ui.scrollbar_layout(area, extent, ui.scrollbar_state(p.page_bar_hover, p.page_drag), s)
}

// The settings page's scrollbars a held track press can page.
Editor_Track :: enum u8 {
	None,
	// The page's own scrollbar.
	Page,
	// The theme filmstrip's, along its bottom.
	Strip,
	// The open choice list of a row.
	Choices,
}

// The scrollbar whose track the last press landed on, which the window then holds. Reading it ends it.
editor_take_track :: proc(p: ^Editor) -> (track: Editor_Track, side: ui.Scroll_Side) {
	track, side = p.track, p.track_side
	p.track, p.track_side = .None, .None
	return
}

// Scrolls the page so the bar's offset (pixels) is at its top.
@(private)
editor_page_scroll_to :: proc(p: ^Editor, l: Editor_Layout, offset: int) {
	p.jump_group = -1
	editor_scroll_keep(p, editor_offset_position(p, f32(offset) / l.row_height))
}

// One page of a held track press toward (x, y) on the bar `track`; see scrollbar_page.
editor_page :: proc(
	p: ^Editor,
	l: Editor_Layout,
	track: Editor_Track,
	x, y: f32,
	side: ui.Scroll_Side,
) -> ui.Scroll_Page {
	switch track {
	case .None:
	case .Page:
		bar, visible := editor_page_scrollbar(p, l)
		if !visible {return .Off_Track}
		offset, result := ui.scrollbar_page(bar, x, y, side)
		if result == .Paged {editor_page_scroll_to(p, l, offset)}
		return result
	case .Strip:
		bar, visible := editor_strip_scrollbar(p, l, strip_head(p))
		if !visible {return .Off_Track}
		offset, result := ui.scrollbar_page(bar, x, y, side)
		if result == .Paged {p.strip.wheel = f32(offset) - p.strip.scroll.target}
		return result
	case .Choices:
		c, a, open := editor_dropdown(p, l)
		if !open {return .Off_Track}
		return ui.dropdown_page(&p.dropdown, c, a, x, y, l.scale, side)
	}
	return .Off_Track
}

// Applies viewport-dependent navigation state before input or drawing. Layout and draw are queries;
// neither drawing once nor drawing the selected profile row is a prerequisite for keyboard use.
// With `text`, descriptions wrap to this layout and type size; without it rows keep the heights
// they were last wrapped to.
editor_fit :: proc(p: ^Editor, l: Editor_Layout, text: ^ui.Text = nil) {
	p.fit_layout = l
	p.visible_rows = l.rows
	p.profile_menu.bounds = l.page
	editor_wrap_fit(p, l, text)
	editor_scroll_keep(p, editor_scroll_lines(p))
	entries := outline_entries(p)
	rows := outline_rows(l)
	active := editor_active_group(p)
	if active != p.outline_active {
		for header, entry in entries {
			if p.items[header].group != active {continue}
			if entry < p.outline_scroll {p.outline_scroll = entry}
			if entry >= p.outline_scroll + rows {p.outline_scroll = entry - rows + 1}
		}
		p.outline_active = active
	}
	p.outline_scroll = clamp(p.outline_scroll, 0, max(0, len(entries) - rows))
	editor_strip_fit(p, l)
	if row := editor_row(p); row != nil {
		if editor_popup(p) == .Shortcuts {
			ui.choice_list_keep_visible(&p.capture.alternatives,
				len(commands.shortcut_alternatives(row.value, context.temp_allocator)) + 1,
				shortcut_capture_popup_rows(row.value, l.page, l.scale))
		}
	}
}

// The keyboard button that closes the search field, which turns record mode on and off.
editor_keys_rect :: proc(l: Editor_Layout) -> render.Rect {
	s := l.scale
	return {
		l.filter.x + l.filter.width - (ui.SPACE_1 + ui.HEIGHT_COMPACT) * s,
		l.filter.y + (l.filter.height - ui.HEIGHT_COMPACT * s) / 2,
		ui.HEIGHT_COMPACT * s,
		ui.HEIGHT_COMPACT * s,
	}
}

// The clear button inside the search field, before the keyboard button, shown while the field has
// typed text.
editor_clear_rect :: proc(p: ^Editor, l: Editor_Layout) -> render.Rect {
	if len(p.filter.bytes) == 0 || p.keys.state != .Off {return {}}
	r := editor_keys_rect(l)
	r.x -= r.width
	return r
}

// The key that returns to the search, as a keycap at the field's right end while the keyboard is
// elsewhere on the page. Its slot is fixed so the field's text and hit area do not depend on fonts.
SEARCH_KEY_LABEL :: "Ctrl+F"
@(private) SEARCH_KEY_SLOT :: f32(56)

editor_search_key_rect :: proc(p: ^Editor, l: Editor_Layout) -> render.Rect {
	s := l.scale
	if editor_focus(p) == .Search || l.filter.width < 3 * SEARCH_KEY_SLOT * s {return {}}
	right := editor_keys_rect(l).x - ui.SPACE_1 * s
	if clear := editor_clear_rect(p, l); clear.width > 0 {right = clear.x - ui.SPACE_1 * s}
	return {right - SEARCH_KEY_SLOT * s, l.filter.y, SEARCH_KEY_SLOT * s, l.filter.height}
}

@(private)
filter_text_rect :: proc(p: ^Editor, l: Editor_Layout) -> render.Rect {
	r := l.filter
	r.width = editor_keys_rect(l).x - r.x
	if clear := editor_clear_rect(p, l); clear.width > 0 {r.width = clear.x - r.x}
	if key := editor_search_key_rect(p, l); key.width > 0 {r.width = key.x - r.x}
	return r
}

// The value field of one row. Every row kind that shows editable text shares this box.
@(private)
value_box :: proc(p: ^Editor, parts: Row_Parts, text: ^ui.Text, scale: f32) -> ui.Field_Box {
	return ui.field_box_standard(&p.value, text, parts.field, scale)
}

// The search field, narrowed to leave room for the clear button when it is shown.
@(private)
filter_box :: proc(p: ^Editor, l: Editor_Layout, text: ^ui.Text) -> ui.Field_Box {
	return ui.field_box_standard(&p.filter, text, filter_text_rect(p, l), l.scale)
}

editor_row_parts :: proc(p: ^Editor, l: Editor_Layout, index: int) -> Row_Parts {
	return row_parts_at(p, l, index, index == p.selected)
}

// The parts of the row at page line `index`, laid out as if it were selected or not. A row is as
// tall as its wrapped description; its controls stay beside its title and first description line.
@(private)
row_parts_at :: proc(p: ^Editor, l: Editor_Layout, index: int, selected: bool) -> Row_Parts {
	s := l.scale
	if parts, board := color_board_row_parts(p, l, index); board {return parts}
	top := editor_item_top(p, index) - editor_scroll_offset(p) + editor_line_shift(p, index)
	height := editor_item_lines(p, index) * l.row_height
	r := render.Rect{l.list.x, l.list.y + top * l.row_height, l.list.width, l.row_height}
	parts := Row_Parts {
		row = r,
	}
	item := p.items[index]
	cy := r.y + r.height / 2
	parts.reset = reset_slot(r, s)
	right := parts.reset.x - ui.SPACE_3 * s
	parts.text_right = right
	if item.row < 0 {return parts}
	row := p.rows[item.row]
	if row.process_field != .None {return editor_process_field_parts(&row, parts, s)}
	field := proc(right, cy, width, s: f32) -> render.Rect {return {
			right - width * s,
			cy - ui.HEIGHT_STANDARD / 2 * s,
			width * s,
			ui.HEIGHT_STANDARD * s,
		}}
	switch row.kind {
	case .Action:
		parts.field = field(right, cy, 148, s)
		parts.reset = {}
	case .Toggle:
		parts.toggle = {right - ui.SWITCH_WIDTH * s, cy - ui.SWITCH_HEIGHT / 2 * s, ui.SWITCH_WIDTH * s,
			ui.SWITCH_HEIGHT * s}
		parts.text_right = parts.toggle.x - 48 * s
	case .Choice, .Curve:
		parts.field = field(right, cy, 180, s)
	case .Integer, .Number:
		parts.field = field(right, cy, 88, s)
		parts.slider = {parts.field.x - 176 * s, cy - ui.SLIDER_THUMB / 2 * s, 160 * s, ui.SLIDER_THUMB * s}
		parts.text_right = parts.slider.x - ui.SPACE_3 * s
	case .Text:
		width := min(360, r.width / s * 0.42)
		if .Browse_Icon in row.flags {
			parts.browse = browse_slot(right, cy, s)
			parts.field = field(parts.browse.x - ui.SPACE_2 * s, cy, width - ui.HEIGHT_COMPACT - ui.SPACE_2, s)
		} else {
			parts.field = field(right, cy, width, s)
		}
	case .Icon_File:
		edge := r.x + r.width - ui.SPACE_3 * s
		parts.clear = {edge - 56 * s, cy - ui.HEIGHT_COMPACT / 2 * s, 56 * s, ui.HEIGHT_COMPACT * s}
		field_right := parts.clear.x - ui.SPACE_2 * s
		if .Browse_Icon in row.flags {
			parts.browse = browse_slot(field_right, cy, s)
			field_right = parts.browse.x - ui.SPACE_2 * s
		}
		parts.field = field(field_right, cy, min(300, r.width / s * 0.38), s)
		parts.swatch = swatch_slot(parts.field, s)
		parts.reset = {}
		parts.text_right = parts.swatch.x - ui.SPACE_3 * s
	case .Color, .Optional_Color:
		parts.field = field(right, cy, 120, s)
		parts.swatch = swatch_slot(parts.field, s)
		parts.text_right = parts.swatch.x - ui.SPACE_3 * s
	case .Shortcut:
		shortcut_parts(&parts, s, selected)
	case .Process_Group, .Motion_Context, .Profile, .Profile_Add, .Opener, .Quick_Label, .Saved_Filter,
	     .Theme_Strip:
		parts.reset = {}
	}
	// A label's field has no default of its own; Reset labels restores them all.
	if row.label_field != .None {parts.reset = {}}
	if row.filter_field != .None {parts.reset = {}}
	if parts.field.width > 0 && parts.text_right > parts.field.x {parts.text_right = parts.field.x}
	parts.text_right -= 16 * s
	if row.motion_part != .None {parts = editor_motion_parts(&row, parts)}
	parts.row.height = height
	return parts
}

// Group headings sit at the control inset; their settings indent one SPACE_6 step further.
@(private)
ITEM_INSET :: ui.CONTROL_INSET + ui.SPACE_6

// Baselines for a title over a detail line, centred together in `row` with 2 DIPs between the
// line boxes.
stacked_baselines :: proc(row: render.Rect, first, second: ^ui.Text, scale: f32) -> (f32, f32) {
	gap := 2 * scale
	top := row.y + (row.height - first.line_height - gap - second.line_height) / 2
	return top + first.ascent, top + first.line_height + gap + second.ascent
}

// The reset button at a row's right edge, shared by Settings and the palette.
reset_slot :: proc(row: render.Rect, s: f32) -> render.Rect {
	size := ui.HEIGHT_COMPACT * s
	return {row.x + row.width - ui.SPACE_2 * s - size, row.y + (row.height - size) / 2, size, size}
}

// A colour swatch the height of a standard field, SPACE_2 before it.
@(private)
swatch_slot :: proc(field: render.Rect, s: f32) -> render.Rect {
	size := ui.HEIGHT_STANDARD * s
	return {field.x - ui.SPACE_2 * s - size, field.y + (field.height - size) / 2, size, size}
}

// A field's Browse button, a compact square whose right edge is `right`.
@(private)
browse_slot :: proc(right, cy, s: f32) -> render.Rect {
	size := ui.HEIGHT_COMPACT * s
	return {right - size, cy - size / 2, size, size}
}

// The table cells of the item at `index`. The editor's row rect is the only shared part.
editor_profile_parts :: proc(p: ^Editor, l: Editor_Layout, index: int) -> Profile_Parts {
	if index < 0 || index >= len(p.items) || p.items[index].row < 0 {return {}}
	row := &p.rows[p.items[index].row]
	return profile_row_parts(row.kind, editor_row_parts(p, l, index).row, l.scale)
}

editor_popup_rect :: proc(p: ^Editor, l: Editor_Layout) -> render.Rect {
	row := editor_row(p)
	if color_board_shown(p) {return color_board_popup_rect(p, l)}
	popup := editor_popup(p)
	if popup == .None || row == nil || p.selected < p.scroll || p.selected >= p.scroll + l.rows {
		return {}
	}
	parts := editor_row_parts(p, l, p.selected)
	s := l.scale
	if popup == .Shortcuts {return shortcut_capture_popup_rect(&p.capture, parts, l.page, row.value, s)}
	if popup == .Curve {return motion_popover_rect(parts, l.page, s)}
	if popup == .Choice {
		c, a, _ := editor_dropdown(p, l)
		return ui.dropdown_rect(&p.dropdown, c, a, s)
	}
	r := render.Rect {
		parts.field.x + parts.field.width - 292 * s,
		parts.field.y + parts.field.height + 6 * s,
		292 * s,
		color_popup_height(row) * s,
	}
	if r.y + r.height > l.page.y + l.page.height - 8 * s {r.y = parts.row.y - r.height - 4 * s}
	return r
}

@(private)
Color_Parts :: struct {
	wheel, ramp, swatch, no_color: render.Rect,
	// The preset strip of a quick label's colour row; empty for every other colour.
	presets:                       render.Rect,
}

@(private)
color_parts :: proc(popup: render.Rect, optional: bool, scale: f32) -> Color_Parts {
	s := scale
	c := Color_Parts {
		wheel = {popup.x + 12 * s, popup.y + 12 * s, 140 * s, 140 * s},
	}
	c.ramp = {popup.x + 168 * s, popup.y + 24 * s, 112 * s, 16 * s}
	c.swatch = {popup.x + 168 * s, popup.y + 60 * s, 112 * s, 40 * s}
	if optional {c.no_color = {popup.x + 12 * s, popup.y + 166 * s, 140 * s, 28 * s}}
	return c
}

@(private)
pick_color :: proc(p: ^Editor, c: Color_Parts, drag: Color_Drag, x, y: f32) {
	if drag == .Wheel {
		radius := c.wheel.width / 2
		dx, dy := x - (c.wheel.x + radius), y - (c.wheel.y + radius)
		hue := math.to_degrees(math.atan2(dy, dx))
		if hue < 0 {hue += 360}
		p.hsv[0], p.hsv[1] = hue, min(1, math.sqrt(dx * dx + dy * dy) / max(1, radius))
	} else {
		p.hsv[2] = clamp((x - c.ramp.x) / max(1, c.ramp.width), 0, 1)
	}
	// The picker chooses hue, saturation and value; a translucent color keeps its typed alpha.
	picked := colour.hsv_to_rgb(p.hsv[0], p.hsv[1], p.hsv[2])
	previous, _ := colour.parse_translucent(ui.field_string(&p.value), .Permissive)
	buffer: [colour.HEX_ALPHA_LENGTH]u8
	text := colour.format_translucent({picked.r, picked.g, picked.b, previous.a}, buffer[:])
	if previous.a == 0 {text = colour.format(picked, buffer[:])}
	ui.field_set(&p.value, text)
}

@(private)
slide :: proc(p: ^Editor, row: ^Editor_Row, slider: render.Rect, x: f32) {
	number := slider_value(row.minimum, row.maximum, (x - slider.x) / max(1, slider.width))
	ui.field_set(&p.value, number_text(row_step(row), number))
}

// A press inside the page; `extend` (Shift) grows a text selection instead of moving the caret, and
// `clicks` is the press's count in its run, so a double click selects a word and a triple the field.
editor_press :: proc(
	p: ^Editor,
	l: Editor_Layout,
	text: ^ui.Text,
	x, y: f32,
	extend: bool,
	clicks := 1,
) -> Editor_Outcome {
	s := l.scale
	p.profile_menu.bounds = l.page
	if editor_chained(p) {return editor_chain_press(p, l, text, x, y)}
	if profile_menu_shown(p) {
		hit := ui.menu_hit(&p.profile_menu, x, y, l.page.x + l.page.width, l.page.y + l.page.height, s)
		if hit >= 0 {
			ui.menu_select(&p.profile_menu, hit)
			return editor_profile_menu_choose(p)
		}
		editor_mode_set(p, Editor_Editing{})
		return .Changed
	}
	if result, handled := color_board_press(p, l, text, x, y, extend, clicks); handled {return result}
	popup := editor_popup(p)
	if popup == .None && render.rect_contains(editor_reset_all_rect(l), x, y) {
		editor_blur(p)
		editor_mode_set(p, Editor_Reset_All{})
		return .Reset_All
	}
	if popup != .None {
		r := editor_popup_rect(p, l)
		row := editor_row(p)
		if !render.rect_contains(r, x, y) || row == nil {
			if popup == .Shortcuts {editor_message(p, "", false)}
			editor_mode_set(p, Editor_Editing{})
			return .Changed
		}
		if c, a, open := editor_dropdown(p, l); open {
			outcome := ui.dropdown_press(&p.dropdown, c, a, text, x, y, extend, s)
			if side := ui.dropdown_take_track(&p.dropdown); side != .None {p.track, p.track_side = .Choices, side}
			switch outcome {
			case .None, .Closed:
				return .None
			case .Changed:
				return .Changed
			case .Chosen:
				return choice_choose(p, row)
			case .Font_Filter:
				return .Font_Filter
			}
		}
		if popup == .Shortcuts {
			return shortcut_outcome(p, shortcut_capture_press(&p.capture, &p.value, row.value, r, x, y, s))
		}
		if popup == .Curve {return editor_motion_popup_press(p, r, x, y, s)}
		c := editor_color_parts(row, r, s)
		if preset := label_preset_at(c, row, x, y); preset != "" {
			ui.field_set(&p.value, preset)
			editor_mode_set(p, Editor_Editing{})
			return .Save
		}
		drag: Color_Drag
		switch {
		case render.rect_contains(c.wheel, x, y):
			drag = .Wheel
		case render.rect_contains({c.ramp.x, c.ramp.y - 6 * s, c.ramp.width, c.ramp.height + 12 * s}, x, y):
			drag = .Ramp
		case render.rect_contains(c.no_color, x, y):
			ui.field_set(&p.value, "")
			editor_mode_set(p, Editor_Editing{})
			return .Save
		case:
			return .None
		}
		editor_mode_set(p, Editor_Color_Popup{drag})
		pick_color(p, c, drag, x, y)
		return .Changed
	}
	if section := editor_section_at(p, l, x, y); section >= 0 {
		// Narrowing a search leaves the keyboard in it, so typing goes on refining the query.
		searching := filtering(p)
		editor_section_choose(p, section)
		if !searching {editor_blur(p)}
		return .Changed
	}
	if bar, visible := editor_page_scrollbar(p, l); visible && ui.scrollbar_contains(bar, x, y) {
		side := ui.scrollbar_side(bar, y)
		offset := ui.scrollbar_press(&p.page_drag, bar, y)
		if !p.page_drag.active {p.track, p.track_side = .Page, side}
		editor_page_scroll_to(p, l, offset)
		return .Changed
	}
	if render.rect_contains(editor_keys_rect(l), x, y) {return editor_key_search_toggle(p)}
	if render.rect_contains(editor_clear_rect(p, l), x, y) {
		if editor_focus(p) != .Search {editor_keep(p); stop_editing(p)}
		ui.field_set(&p.filter, "")
		editor_filter(p)
		return .Changed
	}
	if render.rect_contains(l.filter, x, y) && p.keys.state != .Off {
		// The recorded keys hide the text, so a press there records again.
		if editor_focus(p) != .Search {editor_keep(p); stop_editing(p)}
		key_search_start(&p.keys)
		editor_filter(p)
		return .Changed
	}
	if render.rect_contains(l.filter, x, y) {
		if editor_focus(p) != .Search {editor_keep(p); stop_editing(p)}
		ui.field_pointer(&p.filter, ui.field_box_offset(filter_box(p, l, text), x), true, extend, clicks)
		editor_mode_set(p, Editor_Browsing{selecting = true})
		return .Changed
	}
	if render.rect_contains(l.outline, x, y) {
		entry := p.outline_scroll + int((y - l.outline.y) / l.outline_row_height)
		if entry < len(outline_entries(p)) {editor_jump(p, entry)}
		editor_blur(p)
		return .Changed
	}
	// As in a browser, a press anywhere else on the page takes the keyboard from the search.
	index := editor_line_at(p, l, y)
	if !render.rect_contains(l.list, x, y) || index >= len(p.items) || p.items[index].row < 0 {
		editor_blur(p)
		return .Changed
	}
	index -= p.items[index].part
	if index != p.selected {editor_select(p, index)}
	// A row is its control's label: pressing it gives the control the keyboard without acting on it.
	if focus := editor_focus(p); focus == .Search || focus == .Page {editor_mode_set(p, Editor_Editing{})}
	row := editor_row(p)
	parts := editor_row_parts(p, l, index)
	if row.process_field != .None {
		if result, handled := editor_process_press(p, row, parts, x, y, s); handled {return result}
	}
	if row.kind == .Opener {return editor_opener_press(p, row, parts, index, x, y, s)}
	if row.kind == .Quick_Label {return editor_label_press(p, row, parts, index, x, y, s)}
	if row.kind == .Saved_Filter {return editor_filter_press(p, row, parts, index, x, y, s)}
	if row.kind == .Theme_Strip {return editor_strip_press(p, l, index, x, y)}
	if row.motion_part != .None {
		if result, handled := editor_motion_press(p, row, parts, x, y); handled {return result}
	}
	if row.kind == .Profile || row.kind == .Profile_Add {
		table := profile_row_parts(row.kind, parts.row, s)
		switch {
		case row.kind == .Profile && render.rect_contains(table.more, x, y):
			editor_profile_menu_open(p, row, table)
			return .Changed
		case row.kind == .Profile && render.rect_contains(table.handle, x, y):
			if filtering(p) {return .Changed}
			grab := (y - parts.row.y) / l.row_height
			from := block_index_at(p, index, .Profiles)
			order_begin(p, Order_Profile{strings.clone(row.profile)}, from, grab)
			return .Changed
		case row.kind == .Profile && render.rect_contains(table.radio, x, y):
			editor_mode_set(p, Editor_Editing{})
			p.profile_control = .Radio
			return profile_request(p, .Default, row.profile)
		case row.kind == .Profile && render.rect_contains(table.toggle, x, y):
			editor_mode_set(p, Editor_Editing{})
			p.profile_control = .Hidden
			editor_request_set(p, Profile_Hidden_Request{strings.clone(row.profile), .Hidden not_in row.flags})
			return .Profile_Action
		case row.kind == .Profile && render.rect_contains(table.expand, x, y):
			editor_mode_set(p, Editor_Editing{})
			p.profile_control = .Expand
			editor_profile_toggle(p, row.profile)
			return .Changed
		case row.kind == .Profile && render.rect_contains(table.duplicate, x, y):
			editor_mode_set(p, Editor_Editing{})
			p.profile_control = .Duplicate
			return profile_request(p, .Duplicate, row.profile)
		case row.kind == .Profile &&
		     .Protected not_in row.flags &&
		     render.rect_contains(table.remove, x, y):
			editor_mode_set(p, Editor_Editing{})
			p.profile_control = .Remove
			return profile_request(p, .Remove, row.profile)
		case row.kind == .Profile_Add:
			return .Save
		case row.kind == .Profile:
			if .Protected in row.flags &&
			   render.rect_contains(table.remove, x, y) {
				return .Changed
			}
			editor_profile_toggle(p, row.profile)
			return .Changed
		}
		return .Changed
	}
	switch {
	case render.rect_contains(parts.reset, x, y):
		return .Reset
	case render.rect_contains(parts.clear, x, y):
		ui.field_set(&p.value, "")
		return .Save
	case render.rect_contains(parts.browse, x, y):
		editor_request_set(p, Icon_Browse_Request{strings.clone(row.key), strings.clone(ui.field_string(&p.value))})
		return .Browse_Icon
	case render.rect_contains(parts.toggle, x, y):
		editor_mode_set(p, Editor_Editing{})
		return flip_toggle(p)
	case render.rect_contains(parts.positions, x, y):
		p.capture.physical = !p.capture.physical
		editor_mode_set(p, Editor_Positions{})
		return .Changed
	case render.rect_contains(parts.swatch, x, y) && row.kind != .Icon_File:
		editor_mode_set(p, Editor_Color_Popup{})
		return .Changed
	case render.rect_contains(parts.slider, x, y) ||
	     render.rect_contains(
		     {
			     parts.slider.x - 8 * s,
			     parts.slider.y - 10 * s,
			     parts.slider.width + 16 * s,
			     parts.slider.height + 20 * s,
		     },
		     x,
		     y,
	     ) &&
		     parts.slider.width > 0:
		editor_mode_set(p, Editor_Editing{drag = .Slider})
		slide(p, row, parts.slider, x)
		return .Changed
	case render.rect_contains(parts.field, x, y):
		#partial switch row.kind {
		case .Choice:
			open_choices(p, row)
			return .Changed
		case .Shortcut:
			return activate(p, row)
		case .Action:
			return .Save
		}
		if editor_capturing(p) {stop_editing(p)}
		ui.field_pointer(&p.value, ui.field_box_offset(value_box(p, parts, text, s), x), true, extend, clicks)
		editor_mode_set(p, Editor_Editing{drag = .Value})
		return .Changed
	}
	if editor_capturing(p) {stop_editing(p)}
	return .Changed
}

// Continues a pointer drag; returns whether anything changed.
editor_drag :: proc(p: ^Editor, l: Editor_Layout, text: ^ui.Text, x, y: f32) -> bool {
	if p.strip.bar_drag.active {return editor_strip_bar_drag(p, l, x, y)}
	if p.page_drag.active {
		bar, visible := editor_page_scrollbar(p, l)
		if !visible {return false}
		p.page_bar_hover = ui.scrollbar_contains(bar, x, y)
		before := editor_scroll_lines(p)
		editor_scroll_keep(p, editor_offset_position(p, f32(ui.scrollbar_drag(p.page_drag, bar, y)) / l.row_height))
		return editor_scroll_lines(p) != before
	}
	if browsing, ok := p.mode.(Editor_Browsing); ok && browsing.selecting {
		return ui.field_pointer(&p.filter, ui.field_box_offset(filter_box(p, l, text), x), false, true) != .None
	}
	row := editor_row(p)
	if row == nil {return false}
	if drag, reordering := &p.order.(Order_Dragging); reordering {
		moved := profile_drag_move(p, l, y)
		// A drop outside the page keeps the saved order; the group eases back to its place.
		if _, group := drag.block.(Order_Group); group && !render.rect_contains(l.list, x, y) {
			drag.target = drag.from
		}
		return moved
	}
	switch m in p.mode {
	case Editor_Editing:
		switch m.drag {
		case .None:
			return false
		case .Value:
			parts := editor_row_parts(p, l, p.selected)
			box := value_box(p, parts, text, l.scale)
			return ui.field_pointer(&p.value, ui.field_box_offset(box, x), false, true) != .None
		case .Slider:
			slide(p, row, editor_row_parts(p, l, p.selected).slider, x)
			return true
		}
	case Editor_Choice_Popup:
		c, a, _ := editor_dropdown(p, l)
		return ui.dropdown_drag(&p.dropdown, c, a, text, x, y, l.scale)
	case Editor_Color_Popup:
		if m.drag == .None {return false}
		pick_color(p, editor_color_parts(row, editor_popup_rect(p, l), l.scale), m.drag, x, y)
		return true
	case Editor_Curve_Popup:
		return editor_motion_popup_drag(p, editor_popup_rect(p, l), m.drag, x, y, l.scale)
	case Editor_Browsing, Editor_Positions, Editor_Reset_All, Editor_Page, Editor_Shortcut, Editor_Profile_Menu:
	}
	return false
}

// Ends a pointer drag; a slider or colour drag saves the value it settled on. Dropping a profile
// row names its ID and insertion slot.
editor_release :: proc(p: ^Editor) -> Editor_Outcome {
	ui.field_release(&p.filter)
	ui.field_release(&p.value)
	if p.page_drag.active {
		p.page_drag = {}
		return .Changed
	}
	if p.strip.bar_drag.active {
		p.strip.bar_drag = {}
		return .Changed
	}
	if _, reordering := p.order.(Order_Dragging); reordering {return order_drop(p)}
	settled := false
	switch m in p.mode {
	case Editor_Browsing:
		if m.selecting {editor_mode_set(p, Editor_Browsing{})}
	case Editor_Editing:
		settled = m.drag == .Slider
		if m.drag != .None {editor_mode_set(p, Editor_Editing{})}
	case Editor_Choice_Popup:
		if ui.dropdown_release(&p.dropdown) {return .Changed}
	case Editor_Color_Popup:
		settled = m.drag != .None
		if settled {editor_mode_set(p, Editor_Color_Popup{})}
	case Editor_Curve_Popup:
		if m.drag == .None {break}
		editor_mode_set(p, Editor_Curve_Popup{})
		// A drag that changed the curve saves it; the popover stays open on the saved curve.
		return p.motion_curve_edited ? .Save : .Changed
	case Editor_Positions, Editor_Reset_All, Editor_Page, Editor_Shortcut, Editor_Profile_Menu:
	}
	row := editor_row(p)
	if row == nil || !settled {return .None}
	return ui.field_string(&p.value) == row.value ? .Changed : .Save
}

// Ends whatever the pointer holds without a result, for a gesture the system took away. A reorder
// drag saves nothing; its block eases back.
editor_pointer_cancel :: proc(p: ^Editor) {
	order_cancel(p)
	_ = editor_release(p)
}

// Drops a reorder drag at its target slot. A profile or link program names its new place in a
// request; a process group moves within the page's draft.
@(private)
order_drop :: proc(p: ^Editor) -> Editor_Outcome {
	drag, dropped := order_release(p)
	if !dropped {return .None}
	switch block in drag.block {
	case Order_Group:
		slot := drag.target
		if slot > drag.from {slot -= 1}
		if slot == drag.from {return .Changed}
		editor_process_move(p, block.id, slot)
		return .Process_Save
	case Order_Profile:
		if drag.target == drag.from {
			delete(block.id)
			return .Changed
		}
		editor_request_set(p, Profile_Order_Request{block.id, drag.target})
		return .Profile_Action
	case Order_Opener:
		if drag.target == drag.from {
			delete(block.id)
			return .Changed
		}
		editor_request_set(p, Opener_Order_Request{block.id, drag.target})
		return .Opener_Action
	case Order_Label:
		if drag.target == drag.from {return .Changed}
		editor_request_set(p, Label_Edit{kind = .Move, id = block.id, slot = drag.target})
		return .Label_Action
	case Order_Filter:
		if drag.target == drag.from {return .Changed}
		editor_request_set(p, Filter_Edit{kind = .Move, id = block.id, slot = drag.target})
		return .Filter_Action
	}
	return .None
}

// Hover state for row highlights and reset buttons; returns whether the page must redraw. `text`
// measures a conflict chain's chips.
editor_hover :: proc(p: ^Editor, l: Editor_Layout, x, y: f32, text: ^ui.Text = nil) -> bool {
	if editor_chained(p) {return editor_chain_hover(p, l, text, x, y)}
	if profile_menu_shown(p) {
		hit := ui.menu_hit(&p.profile_menu, x, y, l.page.x + l.page.width, l.page.y + l.page.height, l.scale)
		if hit < 0 || hit == ui.menu_selected(&p.profile_menu) {return false}
		ui.menu_select(&p.profile_menu, hit)
		return true
	}
	// An open dropdown highlights the option under the pointer, like the menus.
	bar_changed := false
	popup_open := editor_popup(p)
	// The board's picker is part of the page, not a popup over it.
	board_changed := color_board_hover(p, l, x, y)
	if color_board_shown(p) && popup_open == .Color {popup_open = .None}
	if popup_open != .None {
		if c, a, open := editor_dropdown(p, l); open {
			bar_changed = ui.dropdown_hover(&p.dropdown, c, a, x, y, l.scale)
		}
		row := editor_row(p)
		if row != nil && popup_open == .Shortcuts &&
		   shortcut_capture_hover(&p.capture, editor_popup_rect(p, l), l.page, row.value, x, y, l.scale) {
			return true
		}
		if row != nil && popup_open == .Curve &&
		   editor_motion_popup_hover(p, editor_popup_rect(p, l), x, y, l.scale) {
			return true
		}
	}
	item, reset, outline, description := -1, -1, -1, -1
	browse := false
	filter_default := false
	profile_item, profile_control := -1, Profile_Control.Radio
	strip_item := -1
	if popup_open == .None && !editor_order_dragging(p, .Profiles) && !color_board_shown(p) &&
	   render.rect_contains(l.list, x, y) {
		index := editor_line_at(p, l, y)
		if index < len(p.items) && p.items[index].row >= 0 {
			index -= p.items[index].part
			if p.rows[p.items[index].row].kind == .Theme_Strip {strip_item = index}
			item = index
			parts := editor_row_parts(p, l, index)
			if render.rect_contains(parts.reset, x, y) {reset = index}
			if text != nil {
				box, cut := editor_description_box(p, l, index, text)
				if cut && render.rect_contains(box, x, y) {description = index}
			}
			browse = render.rect_contains(parts.browse, x, y)
			row := &p.rows[p.items[index].row]
			if row.kind == .Saved_Filter {
				filter_default = render.rect_contains(filter_default_rect(parts.row, l.scale), x, y)
			}
			if row.kind == .Profile {
				table := profile_row_parts(row.kind, parts.row, l.scale)
				profile_item = index
				switch {
				case render.rect_contains(table.more, x, y):
					profile_control = .More
				case render.rect_contains(table.radio, x, y):
					profile_control = .Radio
				case render.rect_contains(table.toggle, x, y):
					profile_control = .Hidden
				case render.rect_contains(table.expand, x, y):
					profile_control = .Expand
				case render.rect_contains(table.duplicate, x, y):
					profile_control = .Duplicate
				case .Protected not_in row.flags &&
				     render.rect_contains(table.remove, x, y):
					profile_control = .Remove
				case:
					profile_item = -1
				}
			}
		}
	}
	if popup_open == .None && render.rect_contains(l.outline, x, y) {
		entry := p.outline_scroll + int((y - l.outline.y) / l.outline_row_height)
		if entry < len(outline_entries(p)) {outline = entry}
	}
	clear := render.rect_contains(editor_clear_rect(p, l), x, y)
	keys := render.rect_contains(editor_keys_rect(l), x, y)
	section := popup_open == .None ? editor_section_at(p, l, x, y) : -1
	page_bar, page_bar_visible := editor_page_scrollbar(p, l)
	over_page_bar := popup_open == .None && page_bar_visible && ui.scrollbar_contains(page_bar, x, y)
	strip_changed := editor_strip_hover(p, l, strip_item, x, y)
	if item == p.hover_item &&
	   description == p.hover_description &&
	   reset == p.hover_reset &&
	   outline == p.hover_outline &&
	   clear == p.hover_clear &&
	   browse == p.hover_browse &&
	   keys == p.keys_hover &&
	   section == p.hover_section &&
	   over_page_bar == p.page_bar_hover &&
	   profile_item == p.hover_profile_item &&
	   filter_default == p.filter_default_hover &&
	   profile_control == p.hover_profile_control {
		return bar_changed || strip_changed || board_changed
	}
	p.hover_item, p.hover_reset, p.hover_outline, p.hover_clear = item, reset, outline, clear
	p.hover_description = description
	p.hover_browse = browse
	p.keys_hover = keys
	p.hover_section, p.page_bar_hover = section, over_page_bar
	p.hover_profile_item, p.hover_profile_control = profile_item, profile_control
	p.filter_default_hover = filter_default
	return true
}

// Drops every hover; reports whether one was shown.
editor_hover_clear :: proc(p: ^Editor) -> (changed: bool) {
	changed =
		p.hover_item >= 0 || p.hover_reset >= 0 || p.hover_outline >= 0 || p.hover_clear || p.hover_browse ||
		p.hover_profile_item >= 0 || p.filter_default_hover || p.dropdown.bar_hover || p.keys_hover ||
		p.hover_section >= 0 ||
		p.page_bar_hover
	p.hover_item, p.hover_reset, p.hover_outline, p.hover_clear = -1, -1, -1, false
	p.hover_description = -1
	p.hover_browse = false
	p.keys_hover = false
	p.dropdown.bar_hover = false
	p.hover_section, p.page_bar_hover = -1, false
	p.hover_profile_item, p.hover_profile_control = -1, .Radio
	p.filter_default_hover = false
	changed = shortcut_chain_hover(&p.chain, {}) || changed
	changed = editor_strip_hover_clear(p) || changed
	changed = board_hover_set(p, {}) || changed
	return
}

// Whether the pointer is over `rect`, a control drawn in `row`, while the page hover is on that row.
// The hover leaves rows under a popup, a drag or the color board, so neither do their controls; a
// hovered row carries the pointer light, so the window repaints as the pointer crosses the control.
@(private)
editor_row_control_hovered :: proc(p: ^Editor, row: ^Editor_Row, rect: render.Rect, pointer: [2]f32) -> bool {
	if p.hover_item < 0 || p.hover_item >= len(p.items) {return false}
	item := p.items[p.hover_item]
	return item.row >= 0 && &p.rows[item.row] == row && render.rect_contains(rect, pointer.x, pointer.y)
}

// Whether the pointer is over editable text, which shows a text cursor.
editor_over_text :: proc(p: ^Editor, l: Editor_Layout, x, y: f32) -> bool {
	if profile_menu_shown(p) || editor_chained(p) {return false}
	if color_board_shown(p) && !board_link_open(p) && render.rect_contains(l.list, x, y) {
		return color_board_over_text(p, l, x, y)
	}
	if render.rect_contains(editor_popup_rect(p, l), x, y) {return false}
	if render.rect_contains(filter_text_rect(p, l), x, y) {return true}
	if !render.rect_contains(l.list, x, y) {return false}
	index := editor_line_at(p, l, y)
	if index >= len(p.items) || p.items[index].row < 0 {return false}
	kind := p.rows[p.items[index].row].kind
	return text_kind(kind) && render.rect_contains(editor_row_parts(p, l, index).field, x, y)
}

// The pointer for the page: text over editable text, a hand over anything a click changes. `text`
// measures a conflict chain's chips.
editor_pointer :: proc(
	p: ^Editor,
	l: Editor_Layout,
	x, y: f32,
	text: ^ui.Text = nil,
) -> platform.Cursor_Shape {
	if editor_chained(p) {return editor_chain_pointer(p, l, text, x, y) ? .Hand : .Arrow}
	if profile_menu_shown(p) {return .Hand}
	if shape, board := color_board_pointer(p, l, x, y); board {return shape}
	s := l.scale
	if popup := editor_popup_rect(p, l); render.rect_contains(popup, x, y) {
		row := editor_row(p)
		if row == nil {return .Arrow}
		if c, a, open := editor_dropdown(p, l); open {return ui.dropdown_pointer(&p.dropdown, c, a, x, y, s)}
		option := int((y - popup.y - 4 * s) / (ui.CHOICE_HEIGHT * s))
		#partial switch editor_popup(p) {
		case .Shortcuts:
			count := len(commands.shortcut_alternatives(row.value, context.temp_allocator))
			if option >= 0 && option + p.capture.alternatives.scroll <= count {return .Hand}
		case .Curve:
			target, _ := motion_popup_hit(p, popup, x, y, s)
			if target == .Name {return .Text}
			if target != .None {return .Hand}
		case .Color:
			c := editor_color_parts(row, popup, s)
			ramp := render.Rect{c.ramp.x, c.ramp.y - 6 * s, c.ramp.width, c.ramp.height + 12 * s}
			if render.rect_contains(c.wheel, x, y) ||
			   render.rect_contains(ramp, x, y) || label_preset_at(c, row, x, y) != "" ||
			   render.rect_contains(c.no_color, x, y) {
				return .Hand
			}
		}
		return .Arrow
	}
	if render.rect_contains(editor_reset_all_rect(l), x, y) {return .Hand}
	if render.rect_contains(editor_clear_rect(p, l), x, y) {return .Hand}
	if render.rect_contains(editor_keys_rect(l), x, y) {return .Hand}
	if editor_section_at(p, l, x, y) >= 0 {return .Hand}
	if render.rect_contains(filter_text_rect(p, l), x, y) {return .Text}
	if render.rect_contains(l.outline, x, y) {
		entry := p.outline_scroll + int((y - l.outline.y) / l.outline_row_height)
		return entry < len(outline_entries(p)) ? .Hand : .Arrow
	}
	if !render.rect_contains(l.list, x, y) {return .Arrow}
	index := editor_line_at(p, l, y)
	if index >= len(p.items) || p.items[index].row < 0 {return .Arrow}
	index -= p.items[index].part
	row := &p.rows[p.items[index].row]
	if row.kind == .Theme_Strip {return editor_strip_pointer(p, l, index, x, y) ? .Hand : .Arrow}
	parts := editor_row_parts(p, l, index)
	if row.process_field == .Group {
		cells := editor_block_parts(parts.row, s)
		if render.rect_contains(cells.handle, x, y) {return editor_process_orderable(p) ? .Resize_All : .Arrow}
		return .Hand
	}
	if row.kind == .Quick_Label {
		cells := editor_block_parts(parts.row, s)
		if render.rect_contains(cells.handle, x, y) {return filtering(p) ? .Arrow : .Resize_All}
		return .Hand
	}
	if row.kind == .Saved_Filter {
		cells := editor_block_parts(parts.row, s)
		if render.rect_contains(cells.handle, x, y) {return filtering(p) ? .Arrow : .Resize_All}
		return .Hand
	}
	if row.kind == .Opener {
		cells := editor_block_parts(parts.row, s)
		if render.rect_contains(cells.handle, x, y) {return filtering(p) ? .Arrow : .Resize_All}
		return .Hand
	}
	#partial switch row.kind {
	case .Profile, .Profile_Add:
		return .Hand
	}
	slider := render.Rect {
		parts.slider.x - 8 * s,
		parts.slider.y - 10 * s,
		parts.slider.width + 16 * s,
		parts.slider.height + 20 * s,
	}
	switch {
	case render.rect_contains(parts.reset, x, y),
	     render.rect_contains(parts.clear, x, y),
	     render.rect_contains(parts.browse, x, y),
	     render.rect_contains(parts.toggle, x, y),
	     render.rect_contains(parts.positions, x, y),
	     render.rect_contains(parts.swatch, x, y) && row.kind != .Icon_File,
	     parts.slider.width > 0 && render.rect_contains(slider, x, y):
		return .Hand
	case render.rect_contains(parts.field, x, y):
		#partial switch row.kind {
		case .Choice, .Curve, .Shortcut, .Action:
			return .Hand
		}
		return .Text
	}
	return .Arrow
}

@(private)
row_preview :: proc(row: ^Editor_Row, value: string) -> string {
	#partial switch row.kind {
	case .Optional_Color:
		if value == "" {return "None"}
	}
	return value
}

// The square text badge a pane header and the profile table use for a shell.
@(private)
profile_badge_draw :: proc(
	list: ^render.Draw_List,
	text: ^ui.Text,
	badge: string,
	rect: render.Rect,
	theme: Theme,
	scale: f32,
	muted: bool,
) {
	if rect.width <= 0 {return}
	ui.draw_rect(list, {rect = rect, color = theme.surface, radius = ui.RADIUS_CONTROL * scale})
	ui.draw_rect(list, {rect = rect, color = theme.border, radius = ui.RADIUS_CONTROL * scale, stroke = scale})
	small := ui.text_styled(text, .Detail)
	width := min(rect.width - 4 * scale, ui.text_width(&small, badge))
	ui.draw_text(
		&small,
		list,
		badge,
		rect.x + (rect.width - width) / 2,
		rect.y + (rect.height - small.line_height) / 2 + small.ascent,
		muted ? theme.muted : theme.text,
		width,
	)
}

// A 22px radio dot with a pointer and keyboard focus state. Under the pointer it rises on the shared
// button surface, a disc 4 DIPs wider than the dot's cell; `on_tint` is the row's selection tint.
@(private)
profile_radio_draw :: proc(
	list: ^render.Draw_List,
	rect: render.Rect,
	on, focused, hovered, on_tint: bool,
	theme: Theme,
	scale: f32,
	pointer: [2]f32,
) -> render.Error {
	if rect.width <= 0 {return .None}
	b := ui.Button {
		rect    = {rect.x - 4 * scale, rect.y - 4 * scale, rect.width + 8 * scale, rect.height + 8 * scale},
		hover   = hovered ? 1 : 0,
		radius  = rect.width / scale / 2 + 4,
		on_tint = on_tint,
	}
	face, _, err := ui.button_draw(list, theme, b, scale, pointer)
	dot := render.Rect {
		face.x + face.width / 2 - 8 * scale,
		face.y + face.height / 2 - 8 * scale,
		16 * scale,
		16 * scale,
	}
	ui.draw_rect(list, {rect = dot, color = on ? theme.accent : theme.border, radius = ui.pill_radius(dot)})
	ui.draw_rect(list, {rect = dot, color = theme.border, radius = ui.pill_radius(dot), stroke = scale})
	if on {
		inner := render.Rect{dot.x + 4 * scale, dot.y + 4 * scale, 8 * scale, 8 * scale}
		ui.draw_rect(list, {rect = inner, color = theme.accent_text, radius = ui.pill_radius(inner)})
	}
	if focused {ui.focus_ring_draw(list, dot, theme, scale)}
	return err
}

// A small icon button inside a table row, on the shared button surface. `focused` is the keyboard's
// place among the row's controls; `on_tint` is the row's selection tint under the button.
@(private)
table_button_draw :: proc(
	list: ^render.Draw_List,
	rect: render.Rect,
	icon: ui.Icon,
	size: f32,
	theme: Theme,
	scale: f32,
	focused, hovered, on_tint: bool,
	pointer: [2]f32,
) -> render.Error {
	if rect.width <= 0 {return .None}
	b := ui.Button {
		rect     = rect,
		hover    = hovered ? 1 : 0,
		radius   = ui.RADIUS_CONTROL,
		selected = focused,
		on_tint  = on_tint,
	}
	face, ink, err := ui.button_draw(list, theme, b, scale, pointer)
	if focused {ui.focus_ring_draw(list, face, theme, scale)}
	ui.icon_draw(list, icon, face, ink, size, scale)
	return err
}

@(private)
profile_row_draw :: proc(
	p: ^Editor,
	row: ^Editor_Row,
	parts: Row_Parts,
	index: int,
	selected: bool,
	list: ^render.Draw_List,
	text: ^ui.Text,
	theme: Theme,
	scale: f32,
	pointer: [2]f32,
) -> render.Build_Status {
	table := profile_row_parts(.Profile, parts.row, scale)
	small := ui.text_styled(text, .Detail)
	cy := parts.row.y + parts.row.height / 2
	focused := selected && editor_editing(p)
	hovered := index == p.hover_profile_item
	strong := (selected || index == p.hover_item) && !(.Hidden in row.flags)
	grip_ink := selected || index == p.hover_item ? theme.muted : theme.faint
	ui.icon_draw(list, .Grip, table.handle, grip_ink, ui.ICON_BUTTON, scale)
	badge_size := ui.HEIGHT_COMPACT * scale
	badge := render.Rect {table.icon.x, cy - badge_size / 2, badge_size, badge_size}
	if table.icon.width > 0 {
		// A profile whose Icon PNG loaded shows it on its badge, as its Icon row does.
		label := row.icon_atlas.width > 0 ? "" : row.badge
		profile_badge_draw(list, text, label, badge, theme, scale, .Hidden in row.flags)
		if row.icon_atlas.width > 0 {
			side := ui.ICON_BUTTON * scale
			image := render.Rect{badge.x + (badge.width - side) / 2, badge.y + (badge.height - side) / 2, side, side}
			if result := ui.badge_draw(list, text, theme, image, "", scale, row.icon_atlas); result != .Ok {
				return result
			}
		}
	}
	name_color := strong ? theme.text : theme.muted
	if .Hidden in row.flags {name_color = theme.muted}
	name_baseline, note_baseline := stacked_baselines(parts.row, text, &small, scale)
	auto_detected := .Builtin in row.flags
	if row.note == "" && !auto_detected {name_baseline = cy - text.line_height / 2 + text.ascent}
	if result := ui.draw_text(
		text,
		list,
		row.title,
		table.name.x,
		name_baseline,
		name_color,
		max(1, table.name.width),
	); result != .Ok {return result}
	if row.note != "" || auto_detected {
		note := row.note != "" ? row.note : "Auto-detected"
		if result := ui.draw_text(
			&small,
			list,
			note,
			table.name.x,
			note_baseline,
			row.note != "" ? theme.error : theme.muted,
			max(1, table.name.width),
		); result != .Ok {return result}
	}
	if result := ui.draw_fading_text(
		&small,
		list,
		row.description,
		table.command.x,
		cy - small.line_height / 2 + small.ascent,
		theme.muted,
		max(1, table.command.width),
	); result != .Ok {return result}
	if table.directory.width > 0 {
		if result := ui.draw_fading_text(
			&small,
			list,
			row.value,
			table.directory.x,
			cy - small.line_height / 2 + small.ascent,
			theme.faint,
			max(1, table.directory.width),
		); result != .Ok {return result}
	}
	radio_focused := focused && p.profile_control == .Radio
	radio_hovered := hovered && p.hover_profile_control == .Radio
	if err := profile_radio_draw(list, table.radio, .Default in row.flags, radio_focused, radio_hovered,
		selected, theme, scale, pointer); err != .None {return .Ok}
	eye: ui.Icon = .Hidden in row.flags ? .Eye_Off : .Eye
	eye_hovered := hovered && p.hover_profile_control == .Hidden
	if err := table_button_draw(list, table.toggle, eye, ui.ICON_BUTTON, theme, scale,
		focused && p.profile_control == .Hidden, eye_hovered, selected, pointer); err != .None {return .Ok}
	if table.expand.width > 0 {
		controls := [?]struct {
			rect: render.Rect,
			icon: ui.Icon,
			size: f32,
			kind: Profile_Control,
		} {
			{table.expand, p.expanded == row.profile ? .Chevron_Down : .Chevron_Right, ui.ICON_INDICATOR, .Expand},
			{table.duplicate, .Copy, ui.ICON_BUTTON, .Duplicate},
			{table.remove, .Trash, ui.ICON_BUTTON, .Remove},
			{table.more, .More_Vertical, ui.ICON_BUTTON, .More},
		}
		for control in controls {
			if control.rect.width <= 0 {continue}
			if control.kind == .Remove && .Protected in row.flags {continue}
			control_hovered := hovered && p.hover_profile_control == control.kind
			if err := table_button_draw(list, control.rect, control.icon, control.size, theme, scale,
				focused && p.profile_control == control.kind, control_hovered, selected, pointer);
			   err != .None {return .Ok}
		}
	}
	if p.error_profile != "" && p.error_profile == row.profile {
		ui.draw_rect(list,
			{rect = parts.row, color = theme.error, radius = ui.RADIUS_CONTROL * scale, stroke = scale})
	}
	return .Ok
}

@(private)
profile_add_draw :: proc(
	row: ^Editor_Row,
	row_rect: render.Rect,
	selected: bool,
	list: ^render.Draw_List,
	text: ^ui.Text,
	theme: Theme,
	scale: f32,
) -> render.Build_Status {
	label := text^
	icon := render.Rect {
		row_rect.x + ui.SPACE_3 * scale,
		row_rect.y + (row_rect.height - ui.ICON_BUTTON * scale) / 2,
		ui.ICON_BUTTON * scale,
		ui.ICON_BUTTON * scale,
	}
	ui.icon_draw(list, .Add, icon, theme.muted, ui.ICON_INDICATOR, scale)
	color := selected ? theme.text : theme.muted
	return ui.draw_text(
		&label,
		list,
		row.title,
		icon.x + icon.width + 8 * scale,
		row_rect.y + (row_rect.height - label.line_height) / 2 + label.ascent,
		color,
		max(1, row_rect.width - 60 * scale),
	)
}

// Draws a control's resting value, or for the selected row its pending value and focus. A shortcut a
// search matched shows the matched alternative with its matched keys lit.
@(private)
control_draw :: proc(
	p: ^Editor,
	row: ^Editor_Row,
	parts: Row_Parts,
	selected: bool,
	list: ^render.Draw_List,
	text: ^ui.Text,
	theme: Theme,
	page: render.Rect,
	pointer: [2]f32,
	scale: f32,
	match: Shortcut_Highlight = {},
) -> render.Build_Status {
	value := selected ? ui.field_string(&p.value) : row.value
	focused := selected && editor_editing(p)
	input_text := ui.text_styled(text, .Body)
	baseline :=
		parts.field.y + (parts.field.height - input_text.line_height) / 2 + input_text.ascent
	switch row.kind {
	case .Action:
		return ui.text_button_draw(list, text, theme, parts.field, value, focused, scale, {})
	case .Toggle:
		on := value == "true"
		if row.profile != "" {
			// The eye is the same square icon button as the profile line's, centred in the switch's cell.
			size := ui.HEIGHT_COMPACT * scale
			cell := parts.toggle
			eye := render.Rect{cell.x + (cell.width - size) / 2, cell.y + (cell.height - size) / 2, size, size}
			hovered := editor_row_control_hovered(p, row, cell, pointer)
			_ = table_button_draw(list, eye, on ? .Eye : .Eye_Off, ui.ICON_BUTTON, theme, scale, focused, hovered,
				selected, pointer)
			return .Ok
		}
		ui.switch_draw(list, parts.toggle, on, focused, theme, scale)
		label := on ? "On" : "Off"
		return ui.draw_text(
			text,
			list,
			label,
			parts.toggle.x - 12 * scale - ui.text_width(text, label),
			parts.toggle.y + (parts.toggle.height - text.line_height) / 2 + text.ascent,
			theme.muted,
		)
	case .Curve:
		return motion_curve_field_draw(p, row, parts, selected, list, text, theme, scale)
	case .Choice:
		label := choice_text(p, row, selected, value)
		return ui.dropdown_field_draw(list, text, theme, parts.field, label, focused, scale)
	case .Integer, .Number:
		number, ok := strconv.parse_f64(value)
		if !ok {number, _ = strconv.parse_f64(row.value)}
		slider_draw(list, parts.slider, slider_fraction(row.minimum, row.maximum, number), theme, scale)
	case .Color, .Optional_Color:
		if c, ok := row_swatch_color(theme, row, value); ok {
			ui.draw_rect(list, {rect = parts.swatch, color = c, radius = ui.RADIUS_CONTROL * scale})
		}
		ui.draw_rect(
			list,
			{rect = parts.swatch, color = theme.border, radius = ui.RADIUS_CONTROL * scale, stroke = scale},
		)
		if selected && editor_popup(p) == .Color {ui.focus_ring_draw(list, parts.swatch, theme, scale)}
	case .Shortcut:
		capturing := selected && editor_capturing(p)
		clash := capturing && shortcut_capture_used_by(&p.capture) != ""
		positions: [commands.SHORTCUT_TEXT_CAP]int
		summary := shortcut_summary(value)
		if value == row.value && !capturing {summary = shortcut_summary_match(value, match, positions[:])}
		return shortcut_field_draw(list, text, theme, parts, summary, {
			capturing = capturing, focused = focused, clash = clash,
			positions_focused = selected && editor_focus(p) == .Positions, physical = p.capture.physical,
			empty_label = row.shortcut_mode == .Alternatives ? "Add shortcut" : "None",
		}, page, scale)
	case .Text:
	case .Icon_File:
		profile_badge_draw(list, text, row.icon_atlas.width > 0 ? "" : row.badge, parts.swatch, theme, scale, false)
		if row.icon_atlas.width > 0 {
			side := ui.ICON_BUTTON * scale
			slot := parts.swatch
			image := render.Rect{slot.x + (slot.width - side) / 2, slot.y + (slot.height - side) / 2, side, side}
			if result := ui.badge_draw(list, text, theme, image, "", scale, row.icon_atlas); result != .Ok {
				return result
			}
		}
	case .Process_Group, .Motion_Context, .Profile, .Profile_Add, .Opener, .Quick_Label, .Saved_Filter,
	     .Theme_Strip:
		return .Ok
	}
	if selected {
		placeholder := row.kind == .Optional_Color ? "None" : "Empty"
		box := value_box(p, parts, text, scale)
		ui.box_draw(list, parts.field, theme, focused, scale)
		if r := ui.field_box_draw(box, list, theme, ui.field_box_baseline(box), focused, placeholder);
		   r != .Ok {
			return r
		}
		return .Ok
	}
	ui.box_draw(list, parts.field, theme, false, scale)
	shown := row_preview(row, value)
	color := row.value == "" ? theme.muted : theme.text
	return ui.draw_text(
		&input_text,
		list,
		shown,
		parts.field.x + ui.CONTROL_INSET * scale,
		baseline,
		color,
		max(1, parts.field.width - 2 * ui.CONTROL_INSET * scale),
	)
}

@(private)
popup_draw :: proc(
	p: ^Editor,
	l: Editor_Layout,
	list: ^render.Draw_List,
	text: ^ui.Text,
	theme: Theme,
	pointer: [2]f32 = {},
) -> render.Build_Status {
	r := editor_popup_rect(p, l)
	row := editor_row(p)
	if r.width == 0 || row == nil {return .Ok}
	s := l.scale
	if editor_popup(p) == .Shortcuts {
		return shortcut_capture_popup_draw(&p.capture, list, text, theme, r, l.page, row.value, pointer, s)
	}
	if c, a, open := editor_dropdown(p, l); open {
		return ui.dropdown_draw(&p.dropdown, c, a, list, text, theme, pointer, s)
	}
	if render.push_layer(list, l.page) != .None {return .Ok}
	frame := ui.popover_panel(r, s)
	if ui.panel_draw(list, frame, theme) != .None {return .Ok}
	if editor_popup(p) == .Curve {return editor_motion_popup_draw(p, l, r, list, text, theme, pointer)}
	c := editor_color_parts(row, r, s)
	if row.label_field == .Color {
		// A preset name is not a hex the markers can be read from, so they follow its resolved colour here,
		// where the theme is known. Dragging from there stores a hex.
		if _, is_hex, _ := colour.parse(strings.trim_space(ui.field_string(&p.value)), .Permissive); !is_hex {
			resolved := quick_label_color(theme, strings.trim_space(ui.field_string(&p.value)))
			p.hsv[0], p.hsv[1], p.hsv[2] = colour.rgb_to_hsv(colour.Value{
				u8(clamp(resolved.r, 0, 1) * 255 + 0.5),
				u8(clamp(resolved.g, 0, 1) * 255 + 0.5),
				u8(clamp(resolved.b, 0, 1) * 255 + 0.5),
			})
		}
	}
	swatch := ui.field_string(&p.value)
	if row.label_field == .Color {swatch = quick_label_hex(theme, swatch)}
	color_picker_draw(list, theme, c, p.hsv, swatch, s)
	if row.label_field == .Color {label_presets_draw(list, theme, c.presets, ui.field_string(&p.value), s)}
	small := ui.text_styled(text, .Detail)
	if result := ui.draw_text(
		&small,
		list,
		"Enter saves, Esc closes",
		c.swatch.x,
		c.swatch.y + c.swatch.height + 22 * s,
		theme.muted,
		c.swatch.width,
	); result != .Ok {return result}
	if c.no_color.width == 0 {return .Ok}
	ui.box_draw(list, c.no_color, theme, false, s)
	return ui.draw_text(
		text,
		list,
		"No color",
		c.no_color.x + ui.CONTROL_INSET * s,
		c.no_color.y + (c.no_color.height - text.line_height) / 2 + text.ascent,
		theme.text,
		c.no_color.width - 2 * ui.CONTROL_INSET * s,
	)
}

// The picker's hue wheel, brightness ramp and swatch, with its markers at `hsv` and the swatch
// showing `value`. The colour popup and the Colors board share it.
@(private)
color_picker_draw :: proc(
	list: ^render.Draw_List,
	theme: Theme,
	c: Color_Parts,
	hsv: [3]f32,
	value: string,
	s: f32,
) {
	wheel := c.wheel
	ui.draw_rect(
		list,
		{
			rect = wheel,
			color = {hsv[2], 0, 0, 1},
			radius = wheel.width / 2,
			fill = render.RECT_FILL_HUE_WHEEL,
		},
	)
	ui.draw_rect(list, {rect = wheel, color = theme.border, radius = wheel.width / 2, stroke = s})
	angle := math.to_radians(hsv[0])
	reach := wheel.width / 2 * hsv[1]
	mx := wheel.x + wheel.width / 2 + math.cos(angle) * reach
	my := wheel.y + wheel.height / 2 + math.sin(angle) * reach
	ui.draw_rect(
		list,
		{
			rect = {mx - 7 * s, my - 7 * s, 14 * s, 14 * s},
			color = {0, 0, 0, 0.6},
			radius = ui.pill_radius({0, 0, 14 * s, 14 * s}),
			stroke = s,
		},
	)
	ui.draw_rect(
		list,
		{
			rect = {mx - 6 * s, my - 6 * s, 12 * s, 12 * s},
			color = {1, 1, 1, 1},
			radius = ui.RADIUS_CONTROL * s,
			stroke = 2 * s,
		},
	)
	full := colour.rgba(colour.hsv_to_rgb(hsv[0], hsv[1], 1))
	ui.draw_rect(
		list,
		{rect = c.ramp, color = full, radius = ui.RADIUS_CONTROL * s, fill = render.RECT_FILL_VALUE_RAMP},
	)
	ui.draw_rect(list, {rect = c.ramp, color = theme.border, radius = ui.RADIUS_CONTROL * s, stroke = s})
	marker := c.ramp.x + c.ramp.width * hsv[2]
	ui.draw_rect(
		list,
		{
			rect = {marker - 3 * s, c.ramp.y - 3 * s, 6 * s, c.ramp.height + 6 * s},
			color = {1, 1, 1, 1},
			radius = ui.pill_radius({0, 0, 6 * s, c.ramp.height + 6 * s}),
			stroke = 2 * s,
		},
	)
	if color, ok := swatch_color(value); ok {
		ui.draw_rect(list, {rect = c.swatch, color = color, radius = ui.RADIUS_CONTROL * s})
	}
	ui.draw_rect(list, {rect = c.swatch, color = theme.border, radius = ui.RADIUS_CONTROL * s, stroke = s})
}

@(private)
filter_draw :: proc(
	p: ^Editor,
	l: Editor_Layout,
	list: ^render.Draw_List,
	text: ^ui.Text,
	theme: Theme,
	focused: bool,
	pointer: [2]f32 = {},
) -> render.Build_Status {
	s := l.scale
	box := filter_box(p, l, text)
	ui.box_draw(list, l.filter, theme, focused, s)
	if p.keys.state != .Off {
		area := filter_text_rect(p, l)
		area.x += ui.CONTROL_INSET * s
		area.width = max(0, area.width - ui.CONTROL_INSET * s)
		if result := key_search_draw(&p.keys, list, text, theme, area, s); result != .Ok {return result}
	} else {
		placeholder :=
			l.outline.width > 0 ? "Search settings" : "Search settings, groups and shortcuts"
		if result := ui.field_box_draw(box, list, theme, ui.field_box_baseline(box), focused, placeholder);
		   result != .Ok {
			return result
		}
	}
	if render.push_layer(list, l.page) != .None {return .Ok}
	if key_search_button_draw(list, theme, editor_keys_rect(l), p.keys.state != .Off, s, pointer) != .None {
		return .Ok
	}
	if key := editor_search_key_rect(p, l); key.width > 0 {
		keycap := ui.text_styled(text, .Detail)
		x := key.x + key.width - ui.keycap_width(&keycap, SEARCH_KEY_LABEL, s)
		if result := ui.keycap_draw(list, &keycap, theme, SEARCH_KEY_LABEL, x, key.y, key.height, s, key.width);
		   result != .Ok {return result}
	}
	clear := editor_clear_rect(p, l)
	if clear.width == 0 {return .Ok}
	b := ui.Button {
		rect   = clear,
		hover  = p.hover_clear ? 1 : 0,
		radius = ui.RADIUS_CONTROL,
	}
	face, ink, err := ui.button_draw(list, theme, b, s, pointer)
	if err != .None {return .Ok}
	ui.icon_draw(list, .Close, face, ink, ui.ICON_INDICATOR, s)
	return .Ok
}

@(private)
outline_draw :: proc(
	p: ^Editor,
	l: Editor_Layout,
	list: ^render.Draw_List,
	text: ^ui.Text,
	theme: Theme,
	pointer: [2]f32 = {},
) -> render.Build_Status {
	if l.outline.width == 0 {return .Ok}
	s := l.scale
	entries := outline_entries(p)
	rows := outline_rows(l)
	active := editor_active_group(p)
	if render.push_layer(list, l.outline) != .None {return .Ok}
	small := ui.text_styled(text, .Detail)
	for entry in p.outline_scroll ..< min(len(entries), p.outline_scroll + rows) {
		item := p.items[entries[entry]]
		r := render.Rect {
			l.outline.x,
			l.outline.y + f32(entry - p.outline_scroll) * l.outline_row_height,
			l.outline.width,
			l.outline_row_height,
		}
		baseline := r.y + (r.height - text.line_height) / 2 + text.ascent
		label := fmt.tprintf("%d", item.count)
		label_width := ui.text_width(&small, label)
		if result := ui.navigation_row_draw(list, text, theme, r,
			{title = p.groups[item.group].title, selected = item.group == active,
			 hovered = entry == p.hover_outline, trailing = label_width + ui.CONTROL_INSET * s}, s, pointer);
		   result != .Ok {return result}
		if result := ui.draw_text(
			&small,
			list,
			label,
			r.x + r.width - ui.CONTROL_INSET * s - label_width,
			baseline,
			theme.faint,
		); result != .Ok {return result}
	}
	return .Ok
}

// The section tabs, underlined as the palette's scope tabs are. While a search lists every section
// none is selected, and each names how many of its rows match.
@(private)
sections_draw :: proc(
	p: ^Editor,
	l: Editor_Layout,
	list: ^render.Draw_List,
	text: ^ui.Text,
	theme: Theme,
) -> render.Build_Status {
	if l.sections.width <= 0 || len(p.sections) == 0 {return .Ok}
	s := l.scale
	if render.push_layer(list, l.sections) != .None {return .Ok}
	ui.draw_rect(list, {
		rect = {l.sections.x, l.sections.y + l.sections.height - s, l.sections.width, s},
		color = theme.border,
	})
	// One underline slides between tabs; before the page first animates it rests under its tab.
	if underlined := editor_underlined_section(p); underlined >= 0 {
		position := p.underline_shown ? p.section_underline.value : f32(underlined)
		width := editor_section_rect(p, l, 0).width
		inset := min(ui.CONTROL_INSET * s, width / 2)
		line_height := min(2 * s, l.sections.height)
		bottom := l.sections.y + l.sections.height
		line := render.Rect{l.sections.x + position * width + inset, bottom - line_height,
			max(0, width - 2 * inset), line_height}
		ui.draw_rect(list, {rect = line, color = theme.accent, radius = ui.pill_radius(line)})
	}
	searching := filtering(p)
	counts := editor_section_counts(p)
	label_text := ui.text_styled(text, .Body)
	small := ui.text_styled(text, .Detail)
	for title, i in p.sections {
		tab := editor_section_rect(p, l, i)
		inset := min(ui.CONTROL_INSET * s, tab.width / 2)
		selected := searching ? i + 1 == p.search_scope : i == p.section
		if i == p.hover_section {
			hover := render.Rect{tab.x, tab.y + ui.SPACE_1 * s, tab.width, max(0, tab.height - 2 * ui.SPACE_1 * s)}
			ui.draw_rect(list, {rect = hover, color = theme.hover, radius = ui.RADIUS_CONTROL * s})
		}
		room := max(0, tab.width - 2 * inset)
		if room <= 0 {continue}
		count := searching ? fmt.tprintf("%d", counts[i]) : ""
		count_width := count == "" ? 0 : ui.text_width(&small, count) + ui.SPACE_2 * s
		width := min(ui.text_width(&label_text, title) + count_width, room)
		x := tab.x + (tab.width - width) / 2
		baseline := tab.y + (tab.height - label_text.line_height) / 2 + label_text.ascent
		ink := selected || i == p.hover_section ? theme.text : theme.muted
		if searching && counts[i] == 0 {ink = theme.faint}
		if result := ui.draw_text(&label_text, list, title, x, baseline, ink, max(1, room - count_width));
		   result != .Ok {return result}
		if count == "" {continue}
		if result := ui.draw_text(&small, list, count, x + width - ui.text_width(&small, count), baseline,
			theme.faint); result != .Ok {return result}
	}
	return .Ok
}

editor_draw :: proc(
	p: ^Editor,
	l: Editor_Layout,
	list: ^render.Draw_List,
	text: ^ui.Text,
	theme: Theme,
	focused: bool,
	pointer: [2]f32 = {},
) -> render.Build_Status {
	s := l.scale
	if render.push_layer(list, l.page) != .None {return .Ok}
	strong := ui.text_styled(text, .Strong)
	small := ui.text_styled(text, .Detail)
	heading := ui.text_styled(text, .Display)
	x := l.filter.x
	// The summary shares the title's baseline.
	header_baseline := l.page.y + HEADER_CENTER * s - heading.line_height / 2 + heading.ascent
	if r := ui.draw_text(&heading, list, "Settings", x, header_baseline, theme.text); r != .Ok {return r}
	if editor_chained(p) {return editor_chain_draw(p, l, list, text, theme, pointer)}
	status := p.message
	matches := 0
	for item in p.items {matches += item.count}
	if status == "" {
		switch p.keys.state {
		case .Off:
			status = fmt.tprintf(
				"%d settings and shortcuts · Alt+↑/↓ groups%s · Esc clears search · Alt+K searches by keys",
				matches,
				len(p.sections) > 0 ? " · Ctrl+PgUp/PgDn sections" : "",
			)
		case .Recording:
			status = "Recording keys · Backspace clears · Esc or Alt+K searches by text"
		case .Recorded:
			noun := matches == 1 ? "shortcut" : "shortcuts"
			status = fmt.tprintf("%d %s · Backspace records again · Esc searches by text", matches, noun)
		}
	}
	status_x := x + ui.text_width(&heading, "Settings") + 16 * s
	status_right := l.filter.x + l.filter.width
	if l.outline.width > 0 {status_x, status_right = l.status_x, l.list.x + l.list.width}
	status_right = min(status_right, editor_reset_all_rect(l).x - 12 * s)
	if r := ui.draw_text(
		&small,
		list,
		status,
		status_x,
		header_baseline,
		p.error ? theme.error : theme.muted,
		max(1, status_right - status_x),
	); r != .Ok {return r}
	reset := editor_reset_all_rect(l)
	reset_focused := focused && editor_focus(p) == .Reset_All
	if r := ui.text_button_draw(list, text, theme, reset, "Reset to defaults", reset_focused, s, pointer);
	   r != .Ok {return r}
	if r := filter_draw(p, l, list, text, theme, focused && editor_focus(p) == .Search, pointer);
	   r != .Ok {return r}
	if r := outline_draw(p, l, list, text, theme, pointer); r != .Ok {return r}
	if r := sections_draw(p, l, list, text, theme); r != .Ok {return r}
	if color_board_shown(p) {return color_board_draw(p, l, list, text, theme, pointer)}
	if len(p.items) == 0 && filtering(p) {
		if render.push_layer(list, l.page) != .None {return .Ok}
		empty := "No matching settings or shortcuts"
		if chord, free := p.free.?; free {
			buffer: [commands.SHORTCUT_TEXT_CAP]u8
			label := commands.shortcut_text(chord, buffer[:])
			empty = fmt.tprintf("No command uses %s. Enter to assign.", label)
		} else if p.keys.state != .Off {
			empty = p.keys.press.state == .Chord ? KEY_SEARCH_NO_MATCH : KEY_SEARCH_EMPTY_HINT
		}
		return ui.draw_text(
			text,
			list,
			empty,
			l.list.x + ITEM_INSET * s,
			l.list.y + (l.row_height - text.line_height) / 2 + text.ascent,
			theme.muted,
			max(1, l.list.width - 2 * ITEM_INSET * s),
		)
	}
	if render.push_layer(list, l.list) != .None {return .Ok}
	for line in editor_drawn_lines(p, l) {
		index := line
		item := p.items[index]
		// A row taller than a line draws once: from its first line, or from the top of the list when
		// that line is scrolled away.
		if item.part > 0 {
			if index != p.scroll {continue}
			index -= item.part
			item = p.items[index]
		}
		if item.row >= 0 && p.rows[item.row].kind == .Theme_Strip {
			if result := editor_strip_draw(p, l, index, list, text, theme, focused, pointer); result != .Ok {
				return result
			}
			continue
		}
		parts := editor_row_parts(p, l, index)
		r := parts.row
		selected := index == p.selected
		if selected {
			ui.draw_rect(list, {rect = r, color = theme.selection, radius = ui.RADIUS_CONTROL * s})
			if p.error && item.row >= 0 && p.rows[item.row].kind == .Shortcut {
				ui.draw_rect(list, {rect = r, color = theme.error, radius = ui.RADIUS_CONTROL * s, stroke = 2 * s})
			}
		} else if index == p.hover_item {
			ui.draw_rect(list, {rect = r, color = theme.hover, radius = ui.RADIUS_CONTROL * s})
		}
		if index == p.hover_item {
			// A row is a reading surface: it takes the pointer light but never the lift. A
			// selected row keeps its tint and any error ring, so it takes no hairline.
			if result := ui.hover_rim_draw(list, theme, r, ui.RADIUS_CONTROL * s, 1, s, pointer, !selected);
			   result != .None {return .Ok}
		}
		if item.row < 0 {
			baseline := r.y + r.height - ui.SPACE_3 * s
			inset := ui.CONTROL_INSET * s
			if index > 0 {
				ui.draw_rect(list,
					{rect = {r.x + inset, r.y + ui.SPACE_2 * s, r.width - 2 * inset, s}, color = theme.border})
			}
			if result := ui.draw_text(
				&strong,
				list,
				p.groups[item.group].title,
				r.x + inset,
				baseline,
				theme.text,
				max(1, r.width * 0.7),
			); result != .Ok {return result}
			label := fmt.tprintf("%d", item.count)
			if result := ui.draw_text(
				&small,
				list,
				label,
				r.x + r.width - inset - ui.text_width(&small, label),
				baseline,
				theme.faint,
			); result != .Ok {return result}
			continue
		}
		row := &p.rows[item.row]
		if row.process_field != .None {
			if result := editor_process_draw(p, row, parts, selected, list, text, theme, pointer, s);
			   result != .Ok {return result}
			continue
		}
		if row.kind == .Opener {
			if result := editor_opener_draw(p, row, parts, selected, list, text, theme, pointer, s);
			   result != .Ok {return result}
			continue
		}
		if row.kind == .Quick_Label {
			if result := editor_label_draw(p, row, parts, selected, list, text, theme, pointer, s);
			   result != .Ok {return result}
			continue
		}
		if row.kind == .Saved_Filter {
			if result := editor_filter_draw(p, row, parts, selected, list, text, theme, pointer, s);
			   result != .Ok {return result}
			continue
		}
		if row.motion_part != .None {
			if result := editor_motion_draw(p, item.row, parts, selected, index == p.hover_reset, list, text,
				theme, l.list, pointer, s); result != .Ok {return result}
			continue
		}
		if row.kind == .Profile {
			if result := profile_row_draw(p, row, parts, index, selected, list, text, theme, s, pointer);
			   result != .Ok {
				return result
			}
			continue
		}
		if row.kind == .Profile_Add {
			if result := profile_add_draw(row, r, selected, list, text, theme, s);
			   result != .Ok {
				return result
			}
			continue
		}
		// A profile's or link program's fields sit one step in from its line, as Motion's do.
		text_x := row_text_x(row, r, s)
		if row.profile != "" || row.opener != "" || row.label > 0 || row.filter > 0 {
			// Expanded editors carry an accent rail so they read as part of the row above.
			rail := render.Rect{r.x + 2 * s, r.y + ui.SPACE_2 * s, 3 * s, r.height - 2 * ui.SPACE_2 * s}
			ui.draw_rect(list, {rect = rail, color = theme.accent, radius = ui.pill_radius(rail)})
		}
		text_width_limit := max(1, parts.text_right - text_x)
		band := row_band(r, s)
		baseline, detail_baseline := stacked_baselines(band, text, &small, s)
		if row.description == "" {baseline = band.y + (band.height - text.line_height) / 2 + text.ascent}
		if result := ui.draw_text(
			text,
			list,
			row.title,
			text_x,
			baseline,
			theme.text,
			text_width_limit,
		); result != .Ok {return result}
		if item.value != "" {
			hint_x := text_x + min(ui.text_width(text, row.title), text_width_limit) + ui.SPACE_2 * s
			if result := choice_hint_draw(text, list, theme, item.value, nil, hint_x, baseline,
				text_x + text_width_limit - hint_x); result != .Ok {return result}
		}
		note := row.note
		note_error := note != ""
		if p.error_key == row.key && p.error_text != "" {
			note, note_error = p.error_text, true
		}
		if note_error {
			if result := ui.draw_text(
				&small,
				list,
				note,
				text_x,
				detail_baseline,
				theme.error,
				text_width_limit,
			); result != .Ok {return result}
		} else if result := description_draw(&small, list, row, text_x, detail_baseline, text_width_limit,
			   theme.muted); result != .Ok {return result}
		if result := control_draw(p, row, parts, selected, list, text, theme, l.list, pointer, s,
			   item.shortcut);
		   result != .Ok {
			return result
		}
		if parts.browse.width > 0 {
			hovered := editor_row_control_hovered(p, row, parts.browse, pointer)
			if table_button_draw(list, parts.browse, .Folder, ui.ICON_BUTTON, theme, s, false, hovered, selected,
				   pointer) != .None {return .Ok}
		}
		if row.kind == .Icon_File {
			ui.box_draw(list, parts.clear, theme, false, s)
			label := "Clear"
			if result := ui.draw_text(
				text,
				list,
				label,
				parts.clear.x + (parts.clear.width - ui.text_width(text, label)) / 2,
				parts.clear.y + (parts.clear.height - text.line_height) / 2 + text.ascent,
				theme.muted,
			); result != .Ok {return result}
		}
		if p.error_key == row.key {
			ui.draw_rect(list, {rect = r, color = theme.error, radius = ui.RADIUS_CONTROL * s, stroke = s})
		}
		if render.push_layer(list, l.list) != .None {return .Ok}
		if row.kind == .Action {continue}
		modified := row.value != row.default_value || row.link != row.default_link
		if reset_button_draw(list, theme, parts.reset, modified, index == p.hover_reset, selected, pointer, s) !=
		   .None {return .Ok}
	}
	if bar, visible := editor_page_scrollbar(p, l); visible {
		ui.scrollbar_draw(list, theme, bar, ui.scrollbar_state(p.page_bar_hover, p.page_drag))
	}
	// The line under a recording field is drawn over the next row's top margin, after every row.
	if row := editor_row(p); row != nil && row.kind == .Shortcut && editor_capturing(p) &&
	   p.selected >= p.scroll && p.selected < p.scroll + l.rows {
		field := editor_row_parts(p, l, p.selected).field
		line := shortcut_capture_used_by(&p.capture)
		if result := used_by_draw(list, text, theme, line, field.x + field.width, field.y + field.height);
		   result != .Ok {return result}
	}
	if profile_menu_shown(p) {
		return ui.menu_draw(&p.profile_menu, list, text, theme,
		                 l.page.x + l.page.width, l.page.y + l.page.height, s, pointer)
	}
	return popup_draw(p, l, list, text, theme, pointer)
}
