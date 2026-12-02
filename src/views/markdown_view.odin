package views

import "cosmos:font"
import "aio:markdown"
import "cosmos:render"
import "aio:settings"
import "core:log"
import "core:math"
import "core:unicode/utf8"
import "cosmos:ui"

// A rendered Markdown document: every run measured and placed once per width, then drawn only where
// the viewport shows it. Positions are DIP-scaled pixels from the top left of the column.

// How a view sets its text: the markdown.* settings, with their fonts loaded. A zero family follows
// the interface font the view is fitted with, or for code the shell font.
Markdown_Style :: struct {
	family, semibold, code:     font.Family,
	// Points; zero follows the interface's body size, one step above it (D-080).
	size:                       f32,
	// Body line height as a multiple of its size; the other faces keep their leading in proportion.
	line_height:                f32,
	// H1 to H6 and code, as multiples of the body size.
	headings:                   [6]f32,
	code_size:                  f32,
	heading_weight:             settings.Heading_Weight,
	// The space between blocks while reading, in body lines.
	paragraph_spacing:          f32,
	// The reading column's widest, in DIPs; zero fills the pane.
	column:                     f32,
}

// The look of D-080, which the markdown.* defaults keep.
MARKDOWN_STYLE_DEFAULT :: Markdown_Style {
	line_height       = 1.5,
	headings          = {1.75, 1.4, 1.15, 1, 1, 1},
	code_size         = 0.9,
	heading_weight    = .Bold,
	paragraph_spacing = 0.7,
	column            = 720,
}

// The style the settings describe, with the fonts the app loaded for them.
markdown_style_from :: proc(
	s: settings.Markdown_Settings,
	family, semibold, code: font.Family,
) -> Markdown_Style {
	style := Markdown_Style {
		family            = family,
		semibold          = semibold,
		code              = code,
		size              = f32(s.font_size),
		line_height       = f32(s.line_height),
		code_size         = f32(s.code_size),
		heading_weight    = s.heading_weight,
		paragraph_spacing = f32(s.paragraph_spacing),
		column            = f32(s.text_width),
	}
	for size, level in s.heading_sizes {style.headings[level] = f32(size)}
	return style
}

// Reading text is one step above the interface's body size (D-080), unless a size is set.
@(private = "file")
MARKDOWN_BODY_RATIO :: f32(15.0 / 13)
@(private = "file")
MARKDOWN_VISUAL_DEPTH :: 6

Markdown_Face :: enum u8 {
	Body,
	Strong,
	Emphasis,
	Strong_Emphasis,
	Code,
	H1,
	H2,
	H3,
	H4,
	H5,
	H6,
	// The frontmatter's properties, a step below the body: the interface's body size by default.
	Small,
}

@(private = "file")
Face_Spec :: struct {
	ratio, leading: f32,
	style:          font.Style,
}

// A zero ratio comes from the style: headings and code. Headings take their weight from it too. The
// leadings are those of the default line height and scale with the style's.
@(private = "file", rodata)
FACE_SPECS := [Markdown_Face]Face_Spec {
	.Body            = {1, 1.5, .Regular},
	.Strong          = {1, 1.5, .Bold},
	.Emphasis        = {1, 1.5, .Italic},
	.Strong_Emphasis = {1, 1.5, .Bold_Italic},
	.Code            = {0, 1.5, .Regular},
	.H1              = {0, 1.25, .Bold},
	.H2              = {0, 1.3, .Bold},
	.H3              = {0, 1.35, .Bold},
	.H4              = {0, 1.5, .Bold},
	.H5              = {0, 1.5, .Bold},
	.H6              = {0, 1.5, .Bold},
	.Small           = {13.0 / 15, 1.45, .Regular},
}

@(private = "file")
Face_Metrics :: struct {
	family:         font.Family,
	style:          font.Style,
	size_px:        f32,
	line_height:    f32,
	// From the line's top to the baseline, with the leading shared above and below.
	baseline:       f32,
}

// What a run's text is, for the colours its element asks: the block it belongs to.
Markdown_Role :: enum u8 {
	Paragraph,
	H1,
	H2,
	H3,
	H4,
	H5,
	H6,
	Code_Block,
	Table_Header,
	Table_Cell,
	Property_Key,
	Property_Value,
	List_Marker,
}

// How a block's text is coloured: its role, and whether a quote holds it, which a paragraph or heading
// then takes its text colour from when its own is none.
@(private = "file")
Text_Context :: struct {
	role:   Markdown_Role,
	quoted: bool,
}

@(private = "file")
Run_Flag :: enum u8 {
	Strike,
	Task_Open,
	Task_Done,
	// A list item's marker, which hangs before the text.
	Marker,
	// The block of the run sits in a quote.
	Quoted,
	// The styles of the run's text that its element colours ask for.
	Strong,
	Emphasis,
	Code,
	Link,
	Wiki,
	Markup,
}

@(private = "file")
Run :: struct {
	x, width:   f32,
	start, end: i32,
	link:       i32,
	face:       Markdown_Face,
	role:       Markdown_Role,
	flags:      bit_set[Run_Flag;u16],
}

// Bands never overlap and always increase, even though the cells of a table row share one, so both
// ends of a viewport can be found by binary search.
@(private = "file")
Line :: struct {
	top, height, baseline:  f32,
	band_top, band_bottom:  f32,
	first_run, run_count:   i32,
	// The block the line belongs to, and where its text starts, which places a caret on an empty line.
	block:                  i32,
	left:                   f32,
}

// What a box is, which says which colour fills it: the fills behind blocks, each theme colour of their
// own, and the lines (bars, rules, table borders).
@(private = "file")
Box_Element :: enum u8 {
	Quote_Band,
	List_Band,
	Paragraph_Band,
	H1_Band,
	H2_Band,
	H3_Band,
	H4_Band,
	H5_Band,
	H6_Band,
	Code_Block,
	Properties,
	Table_Header_Band,
	Table_Cell_Band,
	Quote_Bar,
	Rule,
	Table_Border,
}

@(private = "file")
Box :: struct {
	rect:    render.Rect,
	element: Box_Element,
	radius:  f32,
}

@(private = "file")
Flow_Item :: struct {
	offset:  i32,
	span:    i32,
	advance: f32,
	r:       rune,
}

Markdown_View :: struct {
	runs:       [dynamic]Run,
	lines:      [dynamic]Line,
	boxes:      [dynamic]Box,
	items:      [dynamic]Flow_Item,
	faces:      [Markdown_Face]Face_Metrics,
	fonts:      ^font.System,
	// What the current layout was measured for.
	width:      f32,
	body_px:    f32,
	family:     font.Family,
	strong:     font.Family,
	mono:       font.Family,
	style:      Markdown_Style,
	revision:   u64,
	height:     f32,
	// Counts the layouts fit has made, so what is measured from the lines (the heading outline) is
	// measured again only when they move.
	layouts:    u64,
	scroll:     int,
	// How far the drawing still trails `scroll`, in pixels, while a page that animates its scroll glides
	// there; zero for a page that jumps. Scrolling and revealing work from `scroll`, drawing and the
	// pointer from markdown_scroll_shown.
	glide:      f32,
	// The selection runs from anchor to head, byte offsets into the document; they are equal when
	// nothing is selected. Only the selection procs below write them.
	anchor:     int,
	head:       int,
	scale:      f32,
	// A layout append failed during this fit; fit discards the partial layout.
	failed:     bool,
	// Each face's ASCII glyphs as found so far; see face_glyph. Reset whenever the faces change.
	ascii:      [Markdown_Face][128]Ascii_Glyph,
	// The edit caret's motion between frames.
	caret:      ui.Field_Caret,
}

@(private = "file")
Ascii_Glyph :: struct {
	glyph:   font.Glyph,
	// At the face's size; zero when the face has no glyph.
	advance: f32,
	state:   enum u8 {
		Unknown,
		Found,
		Missing,
	},
}

@(private = "file")
layout_append :: proc(v: ^Markdown_View, array: ^[dynamic]$T, value: T) {
	if _, err := append(array, value); err != nil {v.failed = true}
}

// Where a view sits in its pane.
Markdown_Geometry :: struct {
	area:             render.Rect,
	left, top, width: f32,
}

markdown_view_destroy :: proc(v: ^Markdown_View) {
	delete(v.runs)
	delete(v.lines)
	delete(v.boxes)
	delete(v.items)
	v^ = {}
}

// `column` is the reading column's widest in DIPs, the markdown.text_width setting; zero fills the pane.
markdown_geometry :: proc(
	area: render.Rect,
	scale: f32,
	column := MARKDOWN_STYLE_DEFAULT.column,
) -> Markdown_Geometry {
	// Both sides keep the outline's margin, so the column stays centred.
	inset := max(ui.SPACE_6, OUTLINE_MARGIN) * scale
	room := area.width - 2 * inset
	width := max(0, column > 0 ? min(column * scale, room) : room)
	return {
		area = area,
		// Rounded up, so the outline's side keeps its whole margin.
		left = math.ceil(area.x + (area.width - width) / 2),
		top = area.y + ui.SPACE_4 * scale,
		width = width,
	}
}

// Brings the layout up to date for this document revision, width, style and set of fonts. `folded`, by
// block, marks the headings whose sections are collapsed: everything up to the next heading of the same
// level or above is left out. A change to it must come with a new revision. The style's families
// default to `t`'s and, for code, `mono`.
markdown_view_fit :: proc(
	v: ^Markdown_View,
	doc: ^markdown.Document,
	revision: u64,
	t: ^ui.Text,
	mono: font.Family,
	width, scale: f32,
	folded: []bool = nil,
	style := MARKDOWN_STYLE_DEFAULT,
) {
	body_px := math.round(t.size_px * MARKDOWN_BODY_RATIO)
	if style.size > 0 {body_px = math.round(style.size * scale * 96 / 72)}
	if v.width == width && v.body_px == body_px && v.family == t.family && v.strong == t.strong_family &&
	   v.mono == mono && v.style == style && v.revision == revision && v.scale == scale {return}
	v.width, v.body_px, v.revision, v.scale = width, body_px, revision, scale
	v.family, v.strong, v.mono, v.style = t.family, t.strong_family, mono, style
	v.layouts += 1
	v.fonts = t.fonts
	body, semibold, code := t.family, t.strong_family, mono
	if style.family != {} {body, semibold = style.family, style.semibold}
	if semibold == {} {semibold = body}
	if style.code != {} {code = style.code}
	leading := style.line_height / FACE_SPECS[.Body].leading
	for spec, face in FACE_SPECS {
		family, weight, ratio := body, spec.style, spec.ratio
		#partial switch face {
		case .Code:
			family, ratio = code, style.code_size
		case .H1 ..= .H6:
			ratio = style.headings[int(face) - int(Markdown_Face.H1)]
			switch style.heading_weight {
			case .Regular: weight = .Regular
			// A semibold family's regular face is its semibold one.
			case .Semibold: family, weight = semibold, .Regular
			case .Bold: weight = .Bold
			}
		}
		size := math.round(body_px * ratio)
		m := font.face_metrics(t.fonts, family.faces[weight], size)
		natural := m.ascent + m.descent + m.line_gap
		height := math.round(max(natural, size * spec.leading * leading))
		v.faces[face] = {
			family = family,
			style = weight,
			size_px = size,
			line_height = height,
			baseline = math.round((height - (m.ascent + m.descent)) / 2 + m.ascent),
		}
	}
	v.ascii = {}
	clear(&v.runs)
	clear(&v.lines)
	clear(&v.boxes)
	v.failed = false
	y: f32
	for i := 0; i < len(doc.blocks); {
		block := doc.blocks[i]
		heading := i
		i, y = layout_block(v, doc, i, y)
		if block.kind != .Heading || heading >= len(folded) || !folded[heading] {continue}
		for i < len(doc.blocks) && !(doc.blocks[i].kind == .Heading && doc.blocks[i].level <= block.level) {
			i += 1
		}
	}
	v.height = y
	if v.failed {
		// Nothing partial is shown or kept as current: the view is empty until a later fit succeeds.
		log.errorf("markdown: no room to lay out the document")
		clear(&v.runs)
		clear(&v.lines)
		clear(&v.boxes)
		v.height, v.width = 0, -1
	}
}

@(private = "file")
face_of :: proc(block: markdown.Block, style: markdown.Style) -> Markdown_Face {
	if block.property {return .Small}
	if block.kind == .Code || .Code in style {return .Code}
	if block.kind == .Heading {
		return Markdown_Face(int(Markdown_Face.H1) + clamp(int(block.level), 1, 6) - 1)
	}
	strong := .Strong in style || block.header
	if strong && .Emphasis in style {return .Strong_Emphasis}
	if strong {return .Strong}
	if .Emphasis in style {return .Emphasis}
	return .Body
}

@(private = "file")
rune_advance :: proc(v: ^Markdown_View, face: Markdown_Face, r: rune) -> f32 {
	if r == '\n' {return 0}
	shown, repeat := r, f32(1)
	if r == '\t' {shown, repeat = ' ', 4}
	_, _, advance := face_glyph(v, face, shown)
	return advance * repeat
}

// A face's glyph for a rune and its advance at the face's size. ASCII, nearly every rune of a
// document, comes from the view's table: looking each rune up in the font system's map was most of
// the time a layout took.
@(private = "file")
face_glyph :: proc(v: ^Markdown_View, face: Markdown_Face, r: rune) -> (font.Glyph, bool, f32) {
	m := &v.faces[face]
	if r < 0 || int(r) >= len(v.ascii[face]) {
		glyph, found := font.glyph_lookup(v.fonts, m.family, m.style, r)
		return glyph, found, found ? font.glyph_advance(v.fonts, glyph, m.size_px) : 0
	}
	known := &v.ascii[face][r]
	if known.state == .Unknown {
		glyph, found := font.glyph_lookup(v.fonts, m.family, m.style, r)
		known^ = {glyph, 0, .Missing}
		if found {known.advance, known.state = font.glyph_advance(v.fonts, glyph, m.size_px), .Found}
	}
	return known.glyph, known.state == .Found, known.advance
}

@(private = "file")
string_advance :: proc(v: ^Markdown_View, face: Markdown_Face, s: string) -> f32 {
	width: f32
	for r in s {width += rune_advance(v, face, r)}
	return width
}

@(private = "file")
breaks_after :: proc(r: rune) -> bool {
	return r == ' ' || r == '\t' || r >= 0x2E80 && r <= 0x9FFF || r >= 0xF900 && r <= 0xFAFF
}

@(private = "file")
items_collect :: proc(v: ^Markdown_View, doc: ^markdown.Document, block: markdown.Block) {
	clear(&v.items)
	for i in 0 ..< block.span_count {
		span := doc.spans[block.first_span + i]
		face := face_of(block, span.style)
		text := string(doc.text[span.start:span.end])
		for r, offset in text {
			item := Flow_Item {
				offset  = i32(span.start + offset),
				span    = i32(block.first_span + i),
				advance = rune_advance(v, face, r),
				r       = r,
			}
			layout_append(v, &v.items, item)
		}
	}
}

// Wraps `v.items` to `width` and places the lines from `y`, returning the y below them. The marker
// hangs to the left of the first line.
@(private = "file")
flow :: proc(
	v: ^Markdown_View,
	doc: ^markdown.Document,
	index: int,
	x, width, y: f32,
	ctx: Text_Context,
) -> f32 {
	y := y
	items_collect(v, doc, doc.blocks[index])
	emit :: proc(
		v: ^Markdown_View,
		doc: ^markdown.Document,
		index: int,
		from, to: int,
		x, width, y: f32,
		ctx: Text_Context,
		first: bool,
	) -> f32 {
		block := doc.blocks[index]
		visible := to
		// An editor keeps trailing spaces, so a caret after one shows where the next character goes.
		for !doc.live && visible > from && (v.items[visible - 1].r == ' ' || v.items[visible - 1].r == '\t') {
			visible -= 1
		}
		line_width: f32
		for item in v.items[from:visible] {line_width += item.advance}
		pen := x
		switch block.align {
		case .Left:
		case .Center: pen += max(0, (width - line_width) / 2)
		case .Right: pen += max(0, width - line_width)
		}
		// A header cell's bold has body metrics, so the block's own face sizes an empty line.
		fallback := face_of(block, {})
		height, baseline := v.faces[fallback].line_height, v.faces[fallback].baseline
		if from < visible {height, baseline = 0, 0}
		// Items come in runs of one span, and a span has one face.
		measured := i32(-1)
		for item in v.items[from:visible] {
			if item.span == measured {continue}
			measured = item.span
			m := &v.faces[face_of(block, doc.spans[measured].style)]
			height, baseline = max(height, m.line_height), max(baseline, m.baseline)
		}
		line := Line {
			top = y,
			height = height,
			baseline = y + baseline,
			band_top = y,
			band_bottom = y + height,
			first_run = i32(len(v.runs)),
			block = i32(index),
			left = x,
		}
		if first && block.marker_end > block.marker_start {
			text := string(doc.text[block.marker_start:block.marker_end])
			marker_width := string_advance(v, .Body, text)
			flags: bit_set[Run_Flag;u16] = {.Marker}
			if block.task != .None {
				marker_width = ui.CHECKBOX_SIZE * v.scale
				flags += block.task == .Open ? {.Task_Open} : {.Task_Done}
			}
			layout_append(
				v,
				&v.runs,
				Run {
					x = x - marker_width - ui.SPACE_2 * v.scale,
					width = marker_width,
					start = i32(block.marker_start),
					end = i32(block.marker_end),
					link = -1,
					face = .Body,
					role = .List_Marker,
					flags = flags,
				},
			)
		}
		item := from
		for item < visible {
			span := v.items[item].span
			start := item
			run_width: f32
			for item < visible && v.items[item].span == span {
				run_width += v.items[item].advance
				item += 1
			}
			end := item < len(v.items) ? int(v.items[item].offset) : int(doc.spans[span].end)
			style := doc.spans[span].style
			layout_append(
				v,
				&v.runs,
				Run {
					x = pen,
					width = run_width,
					start = v.items[start].offset,
					end = i32(end),
					link = i32(doc.spans[span].link),
					face = face_of(block, style),
					role = ctx.role,
					flags = run_flags(doc, block, doc.spans[span], ctx),
				},
			)
			pen += run_width
		}
		line.run_count = i32(len(v.runs)) - line.first_run
		layout_append(v, &v.lines, line)
		return y + height
	}
	start, pen, last_break, first := 0, f32(0), -1, true
	i := 0
	ended_on_break := false
	for i < len(v.items) {
		item := v.items[i]
		if item.r == '\n' {
			y = emit(v, doc, index, start, i, x, width, y, ctx, first)
			first, start, pen, last_break = false, i + 1, 0, -1
			i += 1
			ended_on_break = true
			continue
		}
		ended_on_break = false
		if pen + item.advance > width && i > start && item.r != ' ' {
			split := last_break > start ? last_break : i
			y = emit(v, doc, index, start, split, x, width, y, ctx, first)
			first, start, pen, last_break, i = false, split, 0, -1, split
			continue
		}
		pen += item.advance
		if breaks_after(item.r) {last_break = i + 1}
		i += 1
	}
	if start < len(v.items) || first || ended_on_break {
		y = emit(v, doc, index, start, len(v.items), x, width, y, ctx, first)
	}
	return y
}

// The styles of a span that its element colours look at. A code block's text has none but its markup.
@(private = "file")
run_flags :: proc(
	doc: ^markdown.Document,
	block: markdown.Block,
	span: markdown.Span,
	ctx: Text_Context,
) -> bit_set[Run_Flag;u16] {
	flags: bit_set[Run_Flag;u16]
	style := span.style
	if ctx.quoted {flags += {.Quoted}}
	if .Strike in style {flags += {.Strike}}
	if .Markup in style {flags += {.Markup}}
	if .Link in style {
		flags += {.Link}
		if span.link >= 0 && doc.links[span.link].wiki {flags += {.Wiki}}
	}
	if block.kind != .Code {
		if .Code in style {flags += {.Code}}
		if .Strong in style {flags += {.Strong}}
		if .Emphasis in style {flags += {.Emphasis}}
	}
	return flags
}

@(private = "file")
heading_role :: proc(level: int) -> Markdown_Role {
	return Markdown_Role(int(Markdown_Role.H1) + clamp(level, 1, 6) - 1)
}

// Starts the fills that sit under a block's text, from `top` and with no height yet: the band of a quote
// and of a list item, then the block's own. A band reaches the one above it where blocks follow each
// other with a gap, so a quote or tight list reads as one. Bands run a little past the text, into the
// column's margin, so the text keeps room; an editor's flush lines keep square, touching bands.
@(private = "file")
layout_bands :: proc(v: ^Markdown_View, doc: ^markdown.Document, index: int, x, top, gap: f32) {
	block := doc.blocks[index]
	s := v.scale
	outset, radius := ui.SPACE_2 * s, ui.RADIUS_CONTROL * s
	if doc.live {outset, radius = 0, 0}
	previous := index > 0 ? doc.blocks[index - 1] : markdown.Block{}
	right := v.width + outset
	if block.quote_depth > 0 {
		reach := previous.quote_depth > 0 ? gap : 0
		layout_append(v, &v.boxes, Box{{-outset, top - reach, right + outset, 0}, .Quote_Band, radius})
	}
	if block.list_depth > 0 {
		reach := block.tight && previous.list_depth > 0 ? gap : 0
		left := max(x - ui.SPACE_6 * s, 0) - outset
		layout_append(v, &v.boxes, Box{{left, top - reach, right - left, 0}, .List_Band, radius})
	}
	#partial switch block.kind {
	case .Paragraph:
		if doc.live && is_blank(block) {break}
		layout_append(v, &v.boxes, Box{{x - outset, top, right - x + outset, 0}, .Paragraph_Band, radius})
	case .Heading:
		element := Box_Element(int(Box_Element.H1_Band) + clamp(block.level, 1, 6) - 1)
		layout_append(v, &v.boxes, Box{{x - outset, top, right - x + outset, 0}, element, radius})
	}
}

// The space reading puts above `block`, which follows `previous`.
@(private = "file")
reading_gap :: proc(v: ^Markdown_View, block, previous: markdown.Block) -> f32 {
	line := v.faces[.Body].line_height
	if block.kind == .Heading {return math.round(line * (block.level <= 2 ? 1.5 : 1.15))}
	if previous.kind == .Heading {return math.round(line * 0.4)}
	if block.tight {return math.round(2 * v.scale)}
	return math.round(line * v.style.paragraph_spacing)
}

// An edit view's empty line between blocks; see blank_height.
@(private = "file")
is_blank :: proc(block: markdown.Block) -> bool {
	return block.kind == .Paragraph && block.span_count == 0 && block.marker_end == block.marker_start &&
		block.list_depth == 0 && !block.spacer
}

@(private = "file")
gap_before :: proc(v: ^Markdown_View, doc: ^markdown.Document, index: int) -> f32 {
	if index == 0 {return 0}
	block, previous := doc.blocks[index], doc.blocks[index - 1]
	// An editor's empty lines show the gap themselves, and a line after a hard break or inside a code block
	// follows its block as the file's own lines do.
	if doc.live && (is_blank(block) || is_blank(previous) || block.joined) {return 0}
	return reading_gap(v, block, previous)
}

// The height of an empty line of the edit view. The first of a run of them between two blocks takes the
// gap reading puts between those, so the blocks sit where reading puts them; reading folds the rest of the
// run away, but each of those is a line to stand on, so it takes a body line. At the start or end of the
// text there is no gap to show, so it takes a line too. Never less than a few pixels, so there is always a
// row to click and to move the caret onto.
@(private = "file")
blank_height :: proc(v: ^Markdown_View, doc: ^markdown.Document, index: int) -> f32 {
	line := v.faces[.Body].line_height
	if index == 0 || is_blank(doc.blocks[index - 1]) {return line}
	next := index + 1
	for next < len(doc.blocks) && is_blank(doc.blocks[next]) {next += 1}
	if next >= len(doc.blocks) {return line}
	return max(reading_gap(v, doc.blocks[next], doc.blocks[index - 1]), math.round(4 * v.scale))
}

@(private = "file")
layout_block :: proc(
	v: ^Markdown_View,
	doc: ^markdown.Document,
	index: int,
	y: f32,
) -> (next: int, below: f32) {
	block := doc.blocks[index]
	s := v.scale
	gap := gap_before(v, doc, index)
	y := y
	y += gap
	quote_step, list_step := ui.SPACE_4 * s, ui.SPACE_6 * s
	quotes := min(block.quote_depth, MARKDOWN_VISUAL_DEPTH)
	x := f32(quotes) * quote_step + f32(min(block.list_depth, MARKDOWN_VISUAL_DEPTH)) * list_step
	x = min(x, v.width / 2)
	width := v.width - x
	ctx := Text_Context {
		role   = .Paragraph,
		quoted = quotes > 0,
	}
	if block.kind == .Heading {ctx.role = heading_role(block.level)}
	top := y
	next = index + 1
	// The fills behind the block take its height once the block is laid out.
	bands := len(v.boxes)
	if block.kind != .Rule && block.kind != .Table_Cell {layout_bands(v, doc, index, x, top, gap)}
	band_count := len(v.boxes) - bands
	switch block.kind {
	case .Paragraph, .Heading:
		if doc.live && is_blank(block) {
			height := blank_height(v, doc, index)
			line := Line{top = y, height = height, baseline = y, band_top = y, band_bottom = y + height}
			line.first_run, line.block, line.left = i32(len(v.runs)), i32(index), x
			layout_append(v, &v.lines, line)
			y += height
		} else {
			y = flow(v, doc, index, x, width, y, ctx)
		}
	case .Code:
		// An editor's code lines are blocks of their own, so each draws a flush band of the box; its fence
		// lines show as the padding above and below.
		pad := ui.SPACE_3 * s
		inset, radius := pad, ui.RADIUS_CONTROL * s
		if doc.live {inset, radius = 0, 0}
		if block.spacer {
			layout_append(v, &v.boxes, Box{{x, y, width, pad}, .Code_Block, 0})
			y += pad
			break
		}
		box := len(v.boxes)
		layout_append(v, &v.boxes, Box{{x, y, width, 0}, .Code_Block, radius})
		y = flow(v, doc, index, x + pad, max(width - 2 * pad, 1), y + inset, {role = .Code_Block}) + inset
		if box < len(v.boxes) {v.boxes[box].rect.height = y - top}
	case .Rule:
		height := max(1, math.round(s))
		room := height
		rule := y + math.round((room - height) / 2)
		layout_append(v, &v.boxes, Box{{x, rule, width, height}, .Rule, 0})
		if doc.live {
			// A line with no text, so a click on it still finds its block.
			line := Line{top = y, height = room, baseline = y, band_top = y, band_bottom = y + room}
			line.first_run, line.block, line.left = i32(len(v.runs)), i32(index), x
			layout_append(v, &v.lines, line)
		}
		y += room
	case .Table_Cell:
		next, y = layout_table(v, doc, index, x, width, y)
	}
	for &box in v.boxes[bands:bands + band_count] {box.rect.height = y - box.rect.y}
	for depth in 0 ..< quotes {
		bar := ui.SPACE_4 * s * f32(depth)
		joined := index > 0 && doc.blocks[index - 1].quote_depth > depth
		reach := joined ? gap : 0
		rect := render.Rect{bar, top - reach, math.round(2 * s), y - top + reach}
		layout_append(v, &v.boxes, Box{rect, .Quote_Bar, 0})
	}
	return next, y
}

@(private = "file")
layout_table :: proc(
	v: ^Markdown_View,
	doc: ^markdown.Document,
	index: int,
	x, width, y: f32,
) -> (next: int, below: f32) {
	s := v.scale
	table := doc.blocks[index].table
	columns := doc.tables[table].columns
	// Frontmatter reads as a quiet block of key and value rows, without rules between them.
	properties := doc.tables[table].properties
	end := index
	for end < len(doc.blocks) && doc.blocks[end].kind == .Table_Cell && doc.blocks[end].table == table {end += 1}
	natural := make([]f32, columns, context.temp_allocator)
	minimum := make([]f32, columns, context.temp_allocator)
	sizes := make([]f32, columns, context.temp_allocator)
	for block in doc.blocks[index:end] {
		items_collect(v, doc, block)
		line, word: f32
		for item in v.items {
			if item.r == '\n' {line, word = 0, 0; continue}
			line += item.advance
			word = breaks_after(item.r) ? 0 : word + item.advance
			natural[block.column] = max(natural[block.column], line)
			minimum[block.column] = max(minimum[block.column], word)
		}
	}
	pad := ui.SPACE_2 * s
	room := max(width - f32(columns) * 2 * pad, f32(columns))
	total, least: f32
	for i in 0 ..< columns {
		minimum[i] = min(natural[i], minimum[i])
		total, least = total + natural[i], least + minimum[i]
	}
	// When even whole words do not fit, only the longest ones give way, so a short column stays whole.
	limit := max(f32)
	if least > room {
		low, high := f32(1), room
		for _ in 0 ..< 16 {
			limit = (low + high) / 2
			used: f32
			for word in minimum {used += min(word, limit)}
			if used > room {high = limit} else {low = limit}
		}
		limit = low
	}
	for i in 0 ..< columns {
		switch {
		case total <= room:
			sizes[i] = natural[i]
		case least > room:
			sizes[i] = min(minimum[i], limit)
		case:
			sizes[i] = minimum[i] + (room - least) * (natural[i] - minimum[i]) / max(total - least, 1)
		}
		sizes[i] = max(sizes[i], 1)
	}
	table_width: f32
	for size in sizes {table_width += size + 2 * pad}
	y := y
	i := index
	rule := max(1, math.round(s))
	row_pad := pad
	background := len(v.boxes)
	if properties {
		row_pad = math.round(3 * s)
		layout_append(v, &v.boxes, Box{{x, y, width, 0}, .Properties, ui.RADIUS_CONTROL * s})
		y += row_pad
	}
	for i < end {
		row := doc.blocks[i].row
		first_line := len(v.lines)
		row_top := y
		bottom := y + row_pad
		cell_x := x
		column := 0
		header := doc.blocks[i].header
		for i < end && doc.blocks[i].row == row {
			block := doc.blocks[i]
			for column < block.column {cell_x += sizes[column] + 2 * pad; column += 1}
			ctx := Text_Context {
				role = header ? .Table_Header : .Table_Cell,
			}
			if properties {ctx.role = block.column == 0 ? .Property_Key : .Property_Value}
			bottom = max(bottom, flow(v, doc, i, cell_x + pad, sizes[column], row_top + row_pad / 2, ctx))
			i += 1
		}
		y = bottom + row_pad / 2
		for &line in v.lines[first_line:] {line.band_top, line.band_bottom = row_top, y}
		if !properties {
			element := header ? Box_Element.Table_Header_Band : Box_Element.Table_Cell_Band
			layout_append(v, &v.boxes, Box{{x, row_top, table_width, y - row_top}, element, 0})
		}
		if properties {continue}
		layout_append(v, &v.boxes, Box{{x, y, table_width, rule}, .Table_Border, 0})
		y += rule
	}
	if properties {
		y += row_pad
		if background < len(v.boxes) {v.boxes[background].rect.height = y - v.boxes[background].rect.y}
	}
	return end, y
}

// The scrollable height, including the space above and below the column.
markdown_total :: proc(v: ^Markdown_View) -> int {
	return int(math.ceil(v.height)) + int(2 * ui.SPACE_4 * v.scale)
}

markdown_scroll_by :: proc(v: ^Markdown_View, delta, visible: int) -> bool {
	before := v.scroll
	v.scroll = clamp(v.scroll + delta, 0, max(0, markdown_total(v) - visible))
	return v.scroll != before
}

// Where the page is drawn scrolled to: `scroll` plus what of a glide is left, in whole pixels.
markdown_scroll_shown :: proc(v: ^Markdown_View) -> f32 {
	return math.round(f32(v.scroll) + v.glide)
}

// One line of reading text, the unit keys and the wheel scroll by.
markdown_line :: proc(v: ^Markdown_View) -> int {
	return max(1, int(v.faces[.Body].line_height))
}

// The first line whose band reaches below `y`.
@(private = "file")
line_at :: proc(v: ^Markdown_View, y: f32) -> int {
	low, high := 0, len(v.lines)
	for low < high {
		mid := (low + high) / 2
		if v.lines[mid].band_bottom <= y {low = mid + 1} else {high = mid}
	}
	return low
}

@(private = "file")
local_point :: proc(v: ^Markdown_View, g: Markdown_Geometry, x, y: f32) -> (lx, ly: f32) {
	return x - g.left, y - g.top + markdown_scroll_shown(v)
}

// The line nearest a point: within the band holding it, the one the point is closest to.
@(private = "file")
nearest_line :: proc(v: ^Markdown_View, lx, ly: f32) -> int {
	if len(v.lines) == 0 {return -1}
	first := min(line_at(v, ly), len(v.lines) - 1)
	band := v.lines[first].band_top
	best, score := first, max(f32)
	for i := first; i < len(v.lines) && v.lines[i].band_top == band; i += 1 {
		line := v.lines[i]
		dy := ly < line.top ? line.top - ly : max(0, ly - line.top - line.height)
		dx: f32
		if line.run_count > 0 {
			left := v.runs[line.first_run].x
			last := v.runs[line.first_run + line.run_count - 1]
			dx = lx < left ? left - lx : max(0, lx - last.x - last.width)
		}
		if distance := dy * 1000 + dx; distance < score {best, score = i, distance}
	}
	return best
}

// The text offset under a point, for placing a selection end.
markdown_offset_at :: proc(
	v: ^Markdown_View,
	doc: ^markdown.Document,
	g: Markdown_Geometry,
	x, y: f32,
) -> int {
	lx, ly := local_point(v, g, x, y)
	return offset_at_local(v, doc, lx, ly)
}

@(private = "file")
offset_at_local :: proc(v: ^Markdown_View, doc: ^markdown.Document, lx, ly: f32) -> int {
	index := nearest_line(v, lx, ly)
	if index < 0 {return 0}
	line := v.lines[index]
	if ly < line.top && index == 0 {return 0}
	// An editor's empty line is a place of its own, not the start of the next.
	if doc.live && line.run_count == 0 {return doc.blocks[line.block].marker_start}
	offset := len(doc.text)
	if index + 1 < len(v.lines) && v.lines[index + 1].run_count > 0 {
		offset = int(v.runs[v.lines[index + 1].first_run].start)
	}
	for i in 0 ..< line.run_count {
		run := v.runs[line.first_run + i]
		if lx < run.x {return int(run.start)}
		if lx >= run.x + run.width {offset = int(run.end); continue}
		pen := run.x
		text := string(doc.text[run.start:run.end])
		for r, at in text {
			advance := rune_advance(v, run.face, r)
			if lx < pen + advance / 2 {return int(run.start) + at}
			pen += advance
		}
		return int(run.end)
	}
	return offset
}

// The link index under a point, or -1.
markdown_link_at :: proc(v: ^Markdown_View, g: Markdown_Geometry, x, y: f32) -> int {
	lx, ly := local_point(v, g, x, y)
	for index := line_at(v, ly); index < len(v.lines) && v.lines[index].band_top <= ly; index += 1 {
		line := v.lines[index]
		if ly < line.top || ly >= line.top + line.height {continue}
		for i in 0 ..< line.run_count {
			run := v.runs[line.first_run + i]
			if lx >= run.x && lx < run.x + run.width {return int(run.link)}
		}
	}
	return -1
}

// Where a heading's fold chevron stands, left of the line, in the view's own coordinates.
@(private = "file")
fold_box :: proc(v: ^Markdown_View, line: Line) -> render.Rect {
	size := (ui.ICON_INDICATOR + ui.SPACE_1) * v.scale
	return {line.left - size - ui.SPACE_1 * v.scale, line.top + (line.height - size) / 2, size, size}
}

// Whether line `index` starts its block, so a heading's chevron goes beside it.
@(private = "file")
block_starts :: proc(v: ^Markdown_View, index: int) -> bool {
	return index == 0 || v.lines[index - 1].block != v.lines[index].block
}

// The heading whose line is under a point, or -1, and whether the point is on its fold chevron.
markdown_fold_at :: proc(
	v: ^Markdown_View,
	doc: ^markdown.Document,
	g: Markdown_Geometry,
	x, y: f32,
) -> (
	heading: int,
	on_chevron: bool,
) {
	lx, ly := local_point(v, g, x, y)
	index := line_at(v, ly)
	if index >= len(v.lines) || ly < v.lines[index].top || ly >= v.lines[index].top + v.lines[index].height {
		return -1, false
	}
	block := int(v.lines[index].block)
	if doc.blocks[block].kind != .Heading {return -1, false}
	for !block_starts(v, index) {index -= 1}
	box := fold_box(v, v.lines[index])
	slack := ui.SPACE_1 * v.scale
	on_chevron = lx >= box.x - slack && lx < box.x + box.width + slack && ly >= v.lines[index].top &&
		ly < v.lines[index].top + v.lines[index].height
	return block, on_chevron
}

// The headings whose sections are collapsed, by block, and the one whose chevron the pointer shows.
Markdown_Folds :: struct {
	folded: []bool,
	hover:  int,
}

// The file offset of the task mark whose checkbox is under a point, or markdown.NO_SOURCE.
markdown_task_at :: proc(
	v: ^Markdown_View,
	doc: ^markdown.Document,
	g: Markdown_Geometry,
	x, y: f32,
) -> int {
	lx, ly := local_point(v, g, x, y)
	// A little room around the box, which is smaller than a fingertip of pointer error.
	slack := ui.SPACE_1 * v.scale
	for index := line_at(v, ly); index < len(v.lines) && v.lines[index].band_top <= ly; index += 1 {
		line := v.lines[index]
		if ly < line.top || ly >= line.top + line.height {continue}
		for i in 0 ..< line.run_count {
			run := v.runs[line.first_run + i]
			if run.flags & {.Task_Open, .Task_Done} == {} {continue}
			if lx >= run.x - slack && lx < run.x + run.width + slack {return doc.blocks[line.block].task_source}
		}
	}
	return markdown.NO_SOURCE
}

// Where a caret at text offset `offset` stands, in the view's own coordinates, and the index of its
// line. At a wrap the caret starts the next line; on an empty line it stands where text would start.
markdown_caret_at :: proc(
	v: ^Markdown_View,
	doc: ^markdown.Document,
	offset: int,
) -> (
	rect: render.Rect,
	line_index: int,
	found: bool,
) {
	width := max(1, math.round(1.5 * v.scale))
	for line, index in v.lines {
		text_runs := 0
		for i in 0 ..< line.run_count {
			run := v.runs[line.first_run + i]
			if .Marker in run.flags {continue}
			text_runs += 1
			if offset < int(run.start) || offset > int(run.end) {continue}
			x := run.x + string_advance(v, run.face, string(doc.text[run.start:offset]))
			rect, line_index, found = {x, line.top, width, line.height}, index, true
			if offset < int(run.end) {return}
		}
		block := doc.blocks[line.block]
		content := block.marker_end > block.marker_start ? block.marker_end + 1 : block.marker_end
		if text_runs == 0 && offset == content && !found {
			// An empty line of the edit view may be a gap shorter or taller than text: the caret keeps the
			// height of text, centred in it.
			body := v.faces[.Body].line_height
			top, height := line.top, line.height
			if doc.live && height != body {top, height = top + (height - body) / 2, body}
			return {line.left, top, width, height}, index, true
		}
	}
	return
}

// The top and height of line `index`, whole: of a gap that holds the caret, the gap itself rather than
// the caret's own height.
markdown_line_band :: proc(v: ^Markdown_View, index: int) -> (top, height: f32) {
	line := v.lines[index]
	return line.top, line.height
}

// The cell a caret at text offset `offset` occupies, in the view's own coordinates: the character under
// it, or a space at the end of a line, one line tall. See markdown_caret_at.
markdown_caret_cell :: proc(
	v: ^Markdown_View,
	doc: ^markdown.Document,
	offset: int,
) -> (
	cell: render.Rect,
	found: bool,
) {
	rect, index, ok := markdown_caret_at(v, doc, offset)
	if !ok {return}
	line := v.lines[index]
	cell = rect
	for i in 0 ..< line.run_count {
		run := v.runs[line.first_run + i]
		if .Marker in run.flags {continue}
		if offset >= int(run.start) && offset < int(run.end) {
			r, _ := utf8.decode_rune_in_string(string(doc.text[offset:run.end]))
			cell.width = max(rect.width, rune_advance(v, run.face, r))
			return cell, true
		}
	}
	// At the end of a line there is no character: a space of the line's last face stands in for it.
	if line.run_count > 0 {
		last := v.runs[line.first_run + line.run_count - 1]
		cell.width = max(rect.width, rune_advance(v, last.face, ' '))
	}
	return cell, true
}

// The text offsets where the row holding offset `offset` starts and where its caret stops, for Home and
// End on a soft-wrapped line. A row that wraps hands its end to the next row's start, so its caret
// stops before the last character, as it does in a text area. False when the offset shows on no row.
markdown_row_edges :: proc(
	v: ^Markdown_View,
	doc: ^markdown.Document,
	offset: int,
) -> (
	start, end: int,
	found: bool,
) {
	_, index, shown := markdown_caret_at(v, doc, offset)
	if !shown {return}
	line := v.lines[index]
	start, end = -1, -1
	for i in 0 ..< line.run_count {
		run := v.runs[line.first_run + i]
		if .Marker in run.flags {continue}
		if start < 0 {start = int(run.start)}
		end = int(run.end)
	}
	if start < 0 {return}
	next := index + 1
	if next < len(v.lines) && v.lines[next].block == line.block && v.lines[next].run_count > 0 &&
	   int(v.runs[v.lines[next].first_run].start) == end && end > start {
		_, size := utf8.decode_last_rune_in_string(string(doc.text[start:end]))
		end -= size
	}
	return start, end, true
}

// The text offset nearest a point in the view's own coordinates, as markdown_caret_at gives them, for
// moving a caret up and down lines.
markdown_offset_near :: proc(v: ^Markdown_View, doc: ^markdown.Document, lx, ly: f32) -> int {
	return offset_at_local(v, doc, lx, ly)
}

// Scrolls just enough to show a rect in the view's own coordinates, as a caret that moves does.
markdown_scroll_to_show :: proc(v: ^Markdown_View, rect: render.Rect, visible: int) -> bool {
	inset := ui.SPACE_4 * v.scale
	top, bottom := int(rect.y + inset), int(math.ceil(rect.y + rect.height + inset))
	if top < v.scroll {return markdown_scroll_by(v, top - v.scroll, visible)}
	if bottom > v.scroll + visible {return markdown_scroll_by(v, bottom - v.scroll - visible, visible)}
	return false
}

markdown_selection :: proc(v: ^Markdown_View) -> (from, to: int) {
	return min(v.anchor, v.head), max(v.anchor, v.head)
}

markdown_selected_text :: proc(v: ^Markdown_View, doc: ^markdown.Document) -> string {
	from, to := markdown_selection(v)
	to = min(to, len(doc.text))
	if from >= to {return ""}
	return string(doc.text[from:to])
}

markdown_selection_clear :: proc(v: ^Markdown_View) {
	v.anchor, v.head = 0, 0
}

// A press at `offset` starts a new selection unless `extend` keeps the anchor; a drag extends.
markdown_select_at :: proc(v: ^Markdown_View, offset: int, extend: bool) {
	if !extend {v.anchor = offset}
	v.head = offset
}

markdown_select_all :: proc(v: ^Markdown_View, doc: ^markdown.Document) {
	v.anchor, v.head = 0, len(doc.text)
}

// The top and bottom of the lines showing text from `start` to `end`, in the view's own coordinates.
@(private = "file")
range_band :: proc(v: ^Markdown_View, start, end: int) -> (top, bottom: f32, found: bool) {
	top, bottom = max(f32), min(f32)
	scan: for line in v.lines {
		for i in 0 ..< line.run_count {
			run := v.runs[line.first_run + i]
			if int(run.start) >= end {break scan}
			if int(run.end) <= start {continue}
			top, bottom = min(top, line.top), max(bottom, line.top + line.height)
		}
	}
	return top, bottom, top <= bottom
}

// Scrolls a range of the text into view as a terminal does a match: left alone when it already shows,
// otherwise with its first line at the middle. `visible` is the viewport's height.
markdown_reveal :: proc(v: ^Markdown_View, start, end, visible: int) -> bool {
	top, bottom, found := range_band(v, start, end)
	if !found {return false}
	inset := ui.SPACE_4 * v.scale
	first, last := int(top + inset), int(math.ceil(bottom + inset))
	if first >= v.scroll && last <= v.scroll + visible {return false}
	return markdown_scroll_by(v, first - visible / 2 - v.scroll, visible)
}

// Scrolls the lines showing text from `start` to `end` to a place in a viewport `visible` high, as Neovim's
// zt, zz and zb place the cursor's line: `place` 0 puts them at the top, 1 at the bottom and 0.5 in the
// middle, with the page's own margin and `margin` more between them and the edge, as 'scrolloff' keeps
// lines there. Lines that hold no text, or that are taller than the viewport, give way to `caret`, in the
// view's own coordinates, so the caret still shows.
markdown_scroll_align :: proc(
	v: ^Markdown_View,
	start, end: int,
	caret: render.Rect,
	place: f32,
	margin, visible: int,
) -> bool {
	inset := ui.SPACE_4 * v.scale
	pad := int(inset)
	top, bottom, found := range_band(v, start, end)
	if !found || int(math.ceil(bottom - top)) + 2 * pad > visible {top, bottom = caret.y, caret.y + caret.height}
	first, last := int(top + inset), int(math.ceil(bottom + inset))
	// As Neovim does, a margin too large for the window leaves the lines in its middle.
	room := clamp(margin, 0, max(0, (visible - (last - first) - 2 * pad) / 2))
	above := first - pad - room
	below := last + pad + room - visible
	target := int(math.round(f32(above) + place * f32(below - above)))
	return markdown_scroll_by(v, target - v.scroll, visible)
}

// The top of the first line showing `offset` or text after it, in the view's own coordinates.
markdown_offset_top :: proc(v: ^Markdown_View, offset: int) -> (top: f32, found: bool) {
	for line in v.lines {
		for i in 0 ..< line.run_count {
			if int(v.runs[line.first_run + i].end) > offset {return line.top, true}
		}
	}
	return 0, false
}

// Scrolls the line showing `offset` to the top of a viewport `visible` high, with the page's own
// margin above it, as a jump to a heading does.
markdown_scroll_to_offset :: proc(v: ^Markdown_View, offset, visible: int) -> bool {
	top, found := markdown_offset_top(v, offset)
	return found && markdown_scroll_by(v, int(top) - v.scroll, visible)
}

// Find's matches, in the colours a terminal gives its own.
Markdown_Find :: struct {
	matches:                                      []markdown.Match,
	selected:                                     int,
	foreground, background, selected_background: render.Color,
}

// The first match that ends after `offset`.
@(private = "file")
match_after :: proc(matches: []markdown.Match, offset: int) -> int {
	low, high := 0, len(matches)
	for low < high {
		middle := (low + high) / 2
		if matches[middle].end <= offset {low = middle + 1} else {high = middle}
	}
	return low
}

@(private = "file")
draw_matches :: proc(
	v: ^Markdown_View,
	doc: ^markdown.Document,
	list: ^render.Draw_List,
	find: Markdown_Find,
	run: Run,
	x, top, height: f32,
) {
	for i := match_after(find.matches, int(run.start));
	    i < len(find.matches) && find.matches[i].start < int(run.end);
	    i += 1 {
		start, stop := max(find.matches[i].start, int(run.start)), min(find.matches[i].end, int(run.end))
		left := string_advance(v, run.face, string(doc.text[run.start:start]))
		middle := string_advance(v, run.face, string(doc.text[start:stop]))
		color := i == find.selected ? find.selected_background : find.background
		ui.draw_rect(list, {rect = {x + left, top, middle, height}, color = color})
	}
}

// Text in a match takes find's colour, except where the selection covers it, as in a terminal; selected
// text takes `selected_ink` when the theme sets one.
@(private = "file")
draw_run :: proc(
	v: ^Markdown_View,
	doc: ^markdown.Document,
	text: ^ui.Text,
	list: ^render.Draw_List,
	run: Run,
	x, baseline: f32,
	color: render.Color,
	find: Markdown_Find,
	selected_from, selected_to: int,
	selected_ink: Maybe(render.Color),
	block_selection: []markdown.Match = nil,
) -> render.Build_Status {
	m := &v.faces[run.face]
	shown := text^
	shown.size_px = m.size_px
	pen := x
	next := match_after(find.matches, int(run.start))
	next_block := match_after(block_selection, int(run.start))
	for r, at in string(doc.text[run.start:run.end]) {
		advance := rune_advance(v, run.face, r)
		if r != ' ' && r != '\t' && r != '\n' {
			if g, found, _ := face_glyph(v, run.face, r); found {
				offset := int(run.start) + at
				for next < len(find.matches) && find.matches[next].end <= offset {next += 1}
				matched := next < len(find.matches) && find.matches[next].start <= offset
				for next_block < len(block_selection) && block_selection[next_block].end <= offset {
					next_block += 1
				}
				in_block := next_block < len(block_selection) && block_selection[next_block].start <= offset
				in_selection := in_block || (offset >= selected_from && offset < selected_to)
				ink := matched && !in_selection ? find.foreground : color
				if selected, recolour := selected_ink.?; recolour && in_selection {ink = selected}
				if result := ui.draw_glyph(&shown, list, g, pen, baseline, ink); result != .Ok {return result}
			}
		}
		pen += advance
	}
	return .Ok
}

// The colour a run's text takes: the first of its styles that sets one, markup first, then its block's
// own colour, then the quote it sits in, then the paragraph's.
@(private = "file")
run_text_color :: proc(c: ^Markdown_Colors, run: Run) -> render.Color {
	flags := run.flags
	if .Marker in flags && c.list.text.a > 0 {return c.list.text}
	if .Markup in flags && c.markup.text.a > 0 {return c.markup.text}
	if .Link in flags {
		if pair := .Wiki in flags ? c.wikilink : c.link; pair.text.a > 0 {return pair.text}
	}
	if .Code in flags && c.inline_code.text.a > 0 {return c.inline_code.text}
	if .Strong in flags && c.strong.text.a > 0 {return c.strong.text}
	if .Emphasis in flags && c.emphasis.text.a > 0 {return c.emphasis.text}
	if .Strike in flags && c.strike.text.a > 0 {return c.strike.text}
	own: render.Color
	switch run.role {
	case .Paragraph, .List_Marker:
	case .H1, .H2, .H3, .H4, .H5, .H6:
		own = c.headings[int(run.role) - int(Markdown_Role.H1)].text
	case .Code_Block:
		own = c.code_block.text
	case .Table_Header:
		own = c.table_header.text
	case .Table_Cell:
		own = c.table_cell.text
	case .Property_Key:
		own = c.property_key.text
	case .Property_Value:
		own = c.properties.text
	}
	if own.a > 0 {return own}
	if .Quoted in flags && c.quote.text.a > 0 {return c.quote.text}
	if c.paragraph.text.a > 0 {return c.paragraph.text}
	return c.fallback
}

// The fill behind a run's text, if its styles set one: the first that does, in the order of its text.
@(private = "file")
run_background :: proc(c: ^Markdown_Colors, run: Run) -> (fill: render.Color, filled: bool) {
	flags := run.flags
	if .Markup in flags && c.markup.background.a > 0 {return c.markup.background, true}
	if .Link in flags {
		if pair := .Wiki in flags ? c.wikilink : c.link; pair.background.a > 0 {return pair.background, true}
	}
	if .Code in flags && c.inline_code.background.a > 0 {return c.inline_code.background, true}
	if .Strong in flags && c.strong.background.a > 0 {return c.strong.background, true}
	if .Emphasis in flags && c.emphasis.background.a > 0 {return c.emphasis.background, true}
	if .Strike in flags && c.strike.background.a > 0 {return c.strike.background, true}
	return
}

// Draws what the viewport shows, clipped to the pane's content.
markdown_draw :: proc(
	v: ^Markdown_View,
	doc: ^markdown.Document,
	g: Markdown_Geometry,
	list: ^render.Draw_List,
	text: ^ui.Text,
	theme: Theme,
	find: Markdown_Find = {},
	hover_link := -1,
	// The edit caret's text offset, or -1 for none.
	caret := -1,
	folds: Markdown_Folds = {hover = -1},
	// Optional sorted non-overlapping selection ranges (for Neovim Visual Block mode).
	block_selection: []markdown.Match = nil,
) -> render.Build_Status {
	if render.push_layer(list, g.area, 0) != .None {return .Ok}
	origin_y := g.top - markdown_scroll_shown(v)
	visible_top := g.area.y - origin_y
	visible_bottom := visible_top + g.area.height
	// One copy of the element colours per draw, so the per-run lookups take a pointer to it.
	element_colors := theme.markdown
	c := &element_colors
	fills := [Box_Element]render.Color {
		.Quote_Band        = c.quote.background,
		.List_Band         = c.list.background,
		.Paragraph_Band    = c.paragraph.background,
		.H1_Band           = c.headings[0].background,
		.H2_Band           = c.headings[1].background,
		.H3_Band           = c.headings[2].background,
		.H4_Band           = c.headings[3].background,
		.H5_Band           = c.headings[4].background,
		.H6_Band           = c.headings[5].background,
		.Code_Block        = c.code_block.background,
		.Properties        = c.properties.background,
		.Table_Header_Band = c.table_header.background,
		.Table_Cell_Band   = c.table_cell.background,
		.Quote_Bar         = c.quote_bar,
		.Rule              = c.rule,
		.Table_Border      = c.table_border,
	}
	for box in v.boxes {
		if box.rect.y >= visible_bottom || box.rect.y + box.rect.height <= visible_top {continue}
		color := fills[box.element]
		if color.a <= 0 {continue}
		rect := box.rect
		rect.x, rect.y = rect.x + g.left, rect.y + origin_y
		ui.draw_rect(list, {rect = rect, color = color, radius = box.radius})
	}
	from, to := markdown_selection(v)
	for index := line_at(v, visible_top);
	    index < len(v.lines) && v.lines[index].band_top < visible_bottom;
	    index += 1 {
		line := v.lines[index]
		baseline := line.baseline + origin_y
		block := int(line.block)
		if doc.blocks[block].kind == .Heading && block_starts(v, index) {
			folded := block < len(folds.folded) && folds.folded[block]
			if folded || folds.hover == block {
				box := fold_box(v, line)
				box.x, box.y = box.x + g.left, box.y + origin_y
				ui.icon_draw(list, folded ? .Chevron_Right : .Chevron_Down, box, theme.muted, ui.ICON_INDICATOR, v.scale)
			}
		}
		// A run's fill goes under every run of its line, which its padding would otherwise cover.
		for i in 0 ..< line.run_count {
			run := v.runs[line.first_run + i]
			if run.flags & {.Task_Open, .Task_Done, .Marker} != {} {continue}
			fill, filled := run_background(c, run)
			if !filled {continue}
			pad := 3 * v.scale
			rect := render.Rect {
				run.x + g.left - pad,
				line.top + origin_y + v.scale,
				run.width + 2 * pad,
				line.height - 2 * v.scale,
			}
			ui.draw_rect(list, {rect = rect, color = fill, radius = ui.RADIUS_CONTROL * v.scale})
		}
		for i in 0 ..< line.run_count {
			run := v.runs[line.first_run + i]
			x := run.x + g.left
			if run.flags & {.Task_Open, .Task_Done} != {} {
				box := ui.checkbox_rect(x, line.top + origin_y, line.height, v.scale)
				done := .Task_Done in run.flags
				ui.checkbox_paint(list, box, done, done ? c.task_done : c.task_open, c.task_check, v.scale)
				continue
			}
			draw_matches(v, doc, list, find, run, x, line.top + origin_y, line.height)
			if len(block_selection) > 0 {
				for bi := match_after(block_selection, int(run.start));
				    bi < len(block_selection) && block_selection[bi].start < int(run.end);
				    bi += 1 {
					start := max(block_selection[bi].start, int(run.start))
					stop := min(block_selection[bi].end, int(run.end))
					left := string_advance(v, run.face, string(doc.text[run.start:start]))
					middle := string_advance(v, run.face, string(doc.text[start:stop]))
					rect := render.Rect{x + left, line.top + origin_y, middle, line.height}
					ui.draw_rect(list, {rect = rect, color = theme.text_selection})
				}
			} else if from < to && int(run.end) > from && int(run.start) < to {
				start, stop := max(from, int(run.start)), min(to, int(run.end))
				left := string_advance(v, run.face, string(doc.text[run.start:start]))
				middle := string_advance(v, run.face, string(doc.text[start:stop]))
				rect := render.Rect{x + left, line.top + origin_y, middle, line.height}
				ui.draw_rect(list, {rect = rect, color = theme.text_selection})
			}
			color := run_text_color(c, run)
			result := draw_run(
				v, doc, text, list, run, x, baseline, color, find, from, to, theme.text_selection_text,
				block_selection,
			)
			if result != .Ok {return result}
			thickness := max(1, math.round(v.scale))
			if run.link >= 0 && int(run.link) == hover_link {
				rect := render.Rect{x, baseline + math.round(2 * v.scale), run.width, thickness}
				ui.draw_rect(list, {rect = rect, color = color})
			}
			if .Strike in run.flags {
				middle := math.round(baseline - v.faces[run.face].size_px * 0.3)
				ui.draw_rect(list, {rect = {x, middle, run.width, thickness}, color = color})
			}
		}
	}
	if caret >= 0 {
		if cell, found := markdown_caret_cell(v, doc, caret); found {
			cell.x, cell.y = cell.x + g.left, cell.y + origin_y
			head, drawn := ui.field_caret_pose(&v.caret, text.carets, {g.left, origin_y}, cell, theme)
			if drawn {
				ui.field_caret_body(&v.caret, list, theme)
				if ui.caret_shown(text.carets, v.caret.motion.active) {
					scope, block := ui.field_caret_head(list, &v.caret, theme, head)
					if block {
						defer ui.clip_scope_close(list, scope)
						// The block covers the text under it, which draws again over it in the cursor
						// text colour.
						for index := line_at(v, head.y - origin_y);
						    index < len(v.lines) && v.lines[index].top + origin_y < head.y + head.height;
						    index += 1 {
							line := v.lines[index]
							if line.top + origin_y + line.height <= head.y {continue}
							for i in 0 ..< line.run_count {
								run := v.runs[line.first_run + i]
								if run.flags & {.Task_Open, .Task_Done} != {} {continue}
								result := draw_run(
									v, doc, text, list, run, run.x + g.left, line.baseline + origin_y,
									theme.caret_text, {}, 0, 0, nil,
								)
								if result != .Ok {return result}
							}
						}
					}
				}
			}
		}
	}
	return .Ok
}
