package app_test

import app "../../src"
import "aio:commands"
import "core:strings"
import "core:testing"

// The runtime spells these command names out in Lua, so nothing in the registry ties them to it.
@(private = "file")
LUA_RUNTIME_TEXT :: #load("../../src/scripting/runtime.lua", string)

// Every command runtime.lua names by a literal is registered: view, notify, the clipboard, settings,
// layout.apply and the prompts. A rename in actions.odin compiles and only fails when Lua runs it.
@(test)
lua_runtime_command_names_are_registered :: proc(t: ^testing.T) {
	state: app.App
	state.registry = commands.create()
	defer commands.destroy(&state.registry)
	if !testing.expect_value(t, app.register_actions(&state.registry), commands.Error.None) {return}
	// aio.run('name', ...) and field('name', ...) are the two ways the runtime runs a command; the
	// namespace lookup and aio.invoke build their names, so they have no literal to check.
	for marker in ([?]string{"aio.run('", "field('"}) {
		rest := LUA_RUNTIME_TEXT
		for {
			at := strings.index(rest, marker)
			if at < 0 {break}
			rest = rest[at + len(marker):]
			end := strings.index(rest, "'")
			if end < 0 {break}
			name := rest[:end]
			testing.expectf(
				t,
				commands.find(&state.registry, name) != nil,
				"runtime.lua runs %q, which is not a registered command",
				name,
			)
		}
	}
}
