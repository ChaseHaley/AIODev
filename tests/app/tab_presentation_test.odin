package app_test

import "core:testing"
import app "../../src"
import "cosmos:ui"

// A relayout at the same tab count leaves a moving tab's motion alone, a new tab starts at its own
// place, and adopting a workspace clears what the old one showed.
@(test)
tab_presentation_relayout_keeps_moving_positions_and_resets_on_adoption :: proc(t: ^testing.T) {
	presentation: app.Tab_Presentation
	defer app.tab_presentation_destroy(&presentation)
	app.tab_presentation_init(&presentation)
	if !testing.expect(t, app.tab_strip_resize(&presentation.tab_strip, 3)) {return}
	presentation.tab_positions[1] = ui.Motion{from = 4, value = 5, target = 6}
	if !testing.expect(t, app.tab_strip_resize(&presentation.tab_strip, 3)) {return}
	testing.expect_value(t, presentation.tab_positions[1].value, f32(5))
	testing.expect_value(t, presentation.tab_positions[1].target, f32(6))
	if !testing.expect(t, app.tab_strip_resize(&presentation.tab_strip, 4)) {return}
	// A new tab starts at its own index without disturbing the motion already under way.
	testing.expect_value(t, presentation.tab_positions[1].value, f32(5))
	testing.expect_value(t, presentation.tab_positions[3].value, f32(3))
	testing.expect_value(t, presentation.tab_positions[3].target, f32(3))
	presentation.new_tab_control.hover.value = 1
	presentation.profiles_control.press.value = 1
	app.tab_presentation_clear(&presentation)
	testing.expect_value(t, len(presentation.tab_positions), 0)
	testing.expect_value(t, len(presentation.tab_controls), 0)
	testing.expect_value(t, presentation.new_tab_control, ui.Control_Motion{})
	testing.expect_value(t, presentation.profiles_control, ui.Control_Motion{})
	if !testing.expect(t, app.tab_strip_resize(&presentation.tab_strip, 3)) {return}
	testing.expect_value(t, presentation.tab_positions[1].value, f32(1))
}
