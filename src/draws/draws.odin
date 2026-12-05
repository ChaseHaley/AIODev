package draws

import "cosmos:render"
import "core:fmt"
import "core:math"
import "core:strings"

// Draw-list evidence formatting. The control adapter owns the window and the request; this package
// owns what a report says so the filtering and text rules can be tested without a device.

// Kind suppresses one kind of instance line. All lists rects and glyphs.
Kind :: enum u8 {
	All,
	Rect,
	Glyph,
}

// The words `--kind` names, in the order help lists them; All is the default filter and has no word.
@(rodata)
KIND_WORDS := [Kind]string {
	.All   = "",
	.Rect  = "rect",
	.Glyph = "glyph",
}

// The named kinds joined for help and error text, such as "rect or glyph" or "rect|glyph".
@(require_results)
kind_names :: proc(separator: string, allocator := context.allocator) -> string {
	b, err := strings.builder_make(allocator)
	if err != nil {return ""}
	first := true
	for kind in Kind {
		if KIND_WORDS[kind] == "" {continue}
		if !first {strings.write_string(&b, separator)}
		strings.write_string(&b, KIND_WORDS[kind])
		first = false
	}
	return strings.to_string(b)
}

// The kind a `--kind` word names; All is not a word.
@(require_results)
kind_named :: proc(word: string) -> (Kind, bool) {
	if word == "" {return .All, false}
	for kind in Kind {
		if KIND_WORDS[kind] == word {return kind, true}
	}
	return .All, false
}

// Filter selects the instances a report lists. An unbounded filter prints summaries only; a bounded
// one adds the instances intersecting region.
Filter :: struct {
	bounded: bool,
	region:  render.Rect,
	kind:    Kind,
}

// format_report writes the summary lines and, when the filter is bounded, one line per intersecting
// instance. Instances follow frame_render: layers in order, and within a layer rects, then images,
// then glyphs. An instance's number is its index in that list array, which is its draw order.
format_report :: proc(out: ^strings.Builder, list: ^render.Draw_List, filter: Filter) {
	fmt.sbprintf(
		out,
		"draws layers=%d rects=%d glyphs=%d",
		len(list.layers),
		len(list.rects),
		len(list.glyphs),
	)
	write_image_count(out, len(list.images))
	for layer, number in list.layers {
		fmt.sbprintf(
			out,
			"layer %d clip=%d,%d,%d,%d rects=%d glyphs=%d",
			number,
			rounded(layer.clip.x),
			rounded(layer.clip.y),
			rounded(layer.clip.width),
			rounded(layer.clip.height),
			layer.rect_count,
			layer.glyph_count,
		)
		write_image_count(out, layer.image_count)
		if !filter.bounded {continue}
		if filter.kind != .Glyph {write_rects(out, list, layer, filter.region)}
		if filter.kind == .All {write_images(out, list, layer, filter.region)}
		if filter.kind != .Rect {write_glyphs(out, list, layer, filter.region)}
	}
}

// format_color writes a color as the #rrggbbaa text the grammar documents. Channels reach the list
// as 0..1 f32, so clamp before rounding keeps a stray value printable instead of overflowing a byte.
@(require_results)
format_color :: proc(color: render.Color) -> string {
	return format_rgba8({channel(color.r), channel(color.g), channel(color.b), channel(color.a)})
}

// format_rgba8 writes byte channels as the same #rrggbbaa text; pixel evidence reads bytes.
@(require_results)
format_rgba8 :: proc(color: [4]u8) -> string {
	return fmt.tprintf("#%02x%02x%02x%02x", color[0], color[1], color[2], color[3])
}

@(private, require_results)
channel :: proc(v: f32) -> u8 {
	return u8(math.round(clamp(v, 0, 1) * 255))
}

// rounded turns f32 geometry into the integer client pixels the report prints.
@(private, require_results)
rounded :: proc(v: f32) -> int {
	return int(math.round(v))
}

// intersects uses strict overlap, so an instance that merely touches the region edge stays outside.
@(private, require_results)
intersects :: proc(a, b: render.Rect) -> bool {
	return a.x < b.x + b.width &&
	       b.x < a.x + a.width &&
	       a.y < b.y + b.height &&
	       b.y < a.y + a.height
}

// owned_range bounds a layer's instance range to the list that exists. A cached list is appended
// whole, so this only guards a report against a layer that outlived its instances.
@(private, require_results)
owned_range :: proc(start, count, length: int) -> (first, last: int) {
	first = clamp(start, 0, length)
	return first, clamp(start + count, first, length)
}

@(private)
write_rects :: proc(
	out: ^strings.Builder,
	list: ^render.Draw_List,
	layer: render.Layer,
	region: render.Rect,
) {
	first, last := owned_range(layer.rect_start, layer.rect_count, len(list.rects))
	for i in first ..< last {
		instance := list.rects[i]
		// A ribbon's points are its data, reported with it; the ribbon shows its head end's colour.
		if instance.fill == render.RECT_FILL_RIBBON_POINT {continue}
		if !intersects(instance.rect, region) {continue}
		kind, color := "rect", instance.color
		if instance.fill & 255 == render.RECT_FILL_RIBBON {
			kind = "ribbon"
			if head := i + int(instance.fill >> 8); head < last {color = list.rects[head].color}
		}
		fmt.sbprintf(
			out,
			"%s %d %d,%d %dx%d %s radius=%g\n",
			kind,
			i,
			rounded(instance.rect.x),
			rounded(instance.rect.y),
			rounded(instance.rect.width),
			rounded(instance.rect.height),
			format_color(color),
			instance.radius,
		)
	}
}

// Ends a summary line. Images are rare, so a line only names them when there are some.
@(private)
write_image_count :: proc(out: ^strings.Builder, count: int) {
	if count > 0 {fmt.sbprintf(out, " images=%d", count)}
	strings.write_byte(out, '\n')
}

@(private)
write_images :: proc(
	out: ^strings.Builder,
	list: ^render.Draw_List,
	layer: render.Layer,
	region: render.Rect,
) {
	first, last := owned_range(layer.image_start, layer.image_count, len(list.images))
	for i in first ..< last {
		instance := list.images[i]
		if !intersects(instance.rect, region) {continue}
		fmt.sbprintf(
			out,
			"image %d %d,%d %dx%d\n",
			i,
			rounded(instance.rect.x),
			rounded(instance.rect.y),
			rounded(instance.rect.width),
			rounded(instance.rect.height),
		)
	}
}

@(private)
write_glyphs :: proc(
	out: ^strings.Builder,
	list: ^render.Draw_List,
	layer: render.Layer,
	region: render.Rect,
) {
	first, last := owned_range(layer.glyph_start, layer.glyph_count, len(list.glyphs))
	for i in first ..< last {
		instance := list.glyphs[i]
		if !intersects(instance.rect, region) {continue}
		fmt.sbprintf(
			out,
			"glyph %d %d,%d %dx%d %s flags=%d\n",
			i,
			rounded(instance.rect.x),
			rounded(instance.rect.y),
			rounded(instance.rect.width),
			rounded(instance.rect.height),
			format_color(instance.color),
			instance.flags,
		)
	}
}
