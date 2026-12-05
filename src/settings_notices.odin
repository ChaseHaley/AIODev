package main

import "aio:settings"
import "core:fmt"
import "core:log"
import "core:os"
import "cosmos:ui"
import "cosmos:host"

// What the settings notice last reported, so an unchanged revision stays quiet, and whether the format
// migration was announced this run. App embeds it; reading and applying settings are its only writers.
Settings_Notice_State :: struct {
	settings_diagnostics:       [dynamic]settings.Diagnostic,
	settings_read_error:        os.Error,
	settings_migration_noticed: bool,
}

settings_notice_state_destroy :: proc(s: ^Settings_Notice_State) {
	settings.diagnostics_destroy(&s.settings_diagnostics)
}

// Keeps a revision's problems for the next change test, taking the caller's array over.
show_settings_diagnostics :: proc(
	app: ^App,
	diagnostics: ^[dynamic]settings.Diagnostic,
	read_error: os.Error,
) {
	changed :=
		read_error != app.settings_read_error ||
		!settings.diagnostics_equal(app.settings_diagnostics[:], diagnostics[:])
	warnings_only := true
	for d in diagnostics {
		if d.kind != .Shortcut_Warning {warnings_only = false}
		if d.file != "" {
			location := d.line > 0 ? fmt.tprintf("%s:%d", d.file, d.line) : d.file
			if d.kind == .Shortcut_Warning {
				log.warnf("%s: %s", location, d.message)
			} else {
				log.errorf("%s: %s", location, d.message)
			}
		} else if d.kind == .Shortcut_Warning {
			log.warnf("Settings %s:%d, %s: %s", app.settings_path, d.line, d.key, d.message)
		} else {
			log.errorf("Settings %s:%d, %s: %s", app.settings_path, d.line, d.key, d.message)
		}
	}
	settings.diagnostics_take(&app.settings_diagnostics, diagnostics)
	app.settings_read_error = read_error
	if !changed {return}
	if read_error == nil && len(app.settings_diagnostics) == 0 {
		ui.notices_clear(&app.notices, u32(Notice_Key.Settings), app.animations)
		return
	}
	kind: ui.Notice_Kind = .Warning
	text :=
		"The leader key and a shortcut overlap; only one is active. " +
		"Review \"Leader key\" and shortcut assignments in Settings."
	if read_error != nil {
		kind = .Error
		text = "Could not read settings. Using defaults. Check the settings file's location and permissions."
	} else if !warnings_only {
		kind = .Error
		text = "Some settings could not be applied. Open Settings to review them; check the log for details."
	}
	key := u32(Notice_Key.Settings)
	ui.notices_put(&app.notices, key, kind, text, ERROR_NOTICE_DURATION, app.animations,
		host.clock_now(&app.clock))
}
