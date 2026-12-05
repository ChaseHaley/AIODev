package main

import "aio:settings"
import "aio:views"
import "core:fmt"
import "core:strings"
import theme_api "cosmos:theme"

// Used only when AIO_CONTROL is set.
_ :: strings

// Lists every theme on the Theme row's filmstrip in the theme selector's order, each with the colours
// it resolves to and what kind of theme it is.
@(private, require_results)
settings_theme_strip_load :: proc(p: ^views.Editor, s: ^settings.Settings) -> bool {
	ids, names := settings_theme_choices(s)
	sources := make([dynamic]views.Theme_Card_Source, 0, len(ids), context.temp_allocator)
	for id, i in ids {
		theme := theme_api.find(s.themes[:], id)
		if theme == nil {continue}
		resolved := theme_api.resolve(s.themes[:], theme)
		custom, base := settings.theme_kind_lineage(s, theme)
		detail := custom ? "Custom" : fmt.tprintf("Theme file · %s", resolved.light ? "light" : "dark")
		if base != "" {detail = fmt.tprintf("Custom · based on %s", base)}
		// Glass changes how the whole window looks, so the card says so before the theme is applied.
		if resolved.glass.on {detail = fmt.tprintf("%s · glass", detail)}
		source := views.Theme_Card_Source {
			id     = id,
			name   = names[i],
			detail = detail,
			custom = custom,
			theme  = resolved,
		}
		append(&sources, source)
	}
	found, strip_error := views.editor_theme_strip_load(p, THEME_KEY, sources[:], s.theme.name)
	return found && strip_error == nil
}

when AIO_CONTROL {
	// The strip's cards as drawn, `id@x,y,width,height` joined by `;`, with the applied and focused
	// themes, the Customize button, the scrollbar's track and thumb and whether anything still moves.
	settings_theme_strip_state :: proc(r: ^State_Report, p: ^views.Editor, page: views.Editor_Layout) {
		strip := &p.strip
		state_text(r, "settings.theme.applied", views.editor_strip_card_id(p, strip.applied))
		state_text(r, "settings.theme.focus", views.editor_strip_card_id(p, strip.focus))
		state_value(r, "settings.theme.customize_focus", strip.customize_focus)
		state_value(r, "settings.theme.moving", views.editor_strip_animating(p))
		state_valuef(r, "settings.theme.scroll", "%g", strip.scroll.value)
		head := -1
		for item, index in p.items {
			if item.row >= 0 && item.part == 0 && p.rows[item.row].kind == .Theme_Strip {head = index; break}
		}
		cards := strings.builder_make(context.temp_allocator)
		if head >= 0 && page.scale > 0 {
			for card, i in strip.cards {
				rect := views.editor_strip_card_rect(p, page, head, i)
				if i > 0 {strings.write_byte(&cards, ';')}
				fmt.sbprintf(&cards, "%s@%g,%g,%g,%g", card.id, rect.x, rect.y, rect.width, rect.height)
			}
			state_rect(r, "settings.theme.customize", views.editor_strip_customize_rect(p, page, head))
			if bar, visible := views.editor_strip_scrollbar(p, page, head); visible {
				state_rect(r, "settings.theme.scrollbar.track", bar.track)
				state_rect(r, "settings.theme.scrollbar.thumb", bar.thumb)
			}
		}
		state_text(r, "settings.theme.cards", strings.to_string(cards))
		state_value(r, "settings.theme.scrollbar.held", strip.bar_drag.active)
	}
}
