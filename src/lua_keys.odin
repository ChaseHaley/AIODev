package main

import "aio:commands"
import "aio:scripting"
import "aio:settings"
import "core:fmt"

// Rebuilds the keymap from what init.lua declared, so a reload never keeps a key the new file dropped.
// The host registers the runtime commands first, so action names resolve like built-in commands. Each
// rejected declaration is one diagnostic at its own line; the declarations that remain still apply.
lua_keys_apply :: proc(app: ^App, decls: scripting.Declarations, diagnostics: ^[dynamic]settings.Diagnostic) {
	commands.keymap_clear(&app.keymap)
	lua_keys_declare(&app.registry, &app.keymap, decls, diagnostics)
}

// Validates each declaration and installs the ones that pass into keymap. `registry` is the commands a
// key may name: the live one for a load, or the built-in commands beside this file's declarations for
// settings.check_lua, which passes a scratch keymap so nothing is installed.
@(private)
lua_keys_declare :: proc(
	registry: ^commands.Registry,
	keymap: ^commands.Keymap,
	decls: scripting.Declarations,
	diagnostics: ^[dynamic]settings.Diagnostic,
) {
	for mode in decls.modes {
		declared := commands.Mode{mode.name, mode.exclusive}
		if err := commands.mode_declare(keymap, declared); err != .None {
			reason := err == .Invalid_Shortcut ? "use lowercase letters, digits, _ and -" : lua_keys_error_text(err)
			lua_keys_problem(diagnostics, mode.file, mode.line, fmt.tprintf(
				"cannot declare mode \"%s\": %s", mode.name, reason))
		}
	}
	for decl in decls.keys {
		sequence, parsed := commands.parse_sequence(decl.key)
		if !parsed {
			lua_keys_problem(diagnostics, decl.file, decl.line, fmt.tprintf("cannot parse key \"%s\"", decl.key))
			continue
		}
		target: commands.Binding_Target
		if decl.command != "" {
			id, runtime, known := lua_keys_command(registry, decls, decl.command)
			if !known {
				lua_keys_problem(diagnostics, decl.file, decl.line, fmt.tprintf(
					"unknown command \"%s\" for key \"%s\"", decl.command, decl.key))
				continue
			}
			if decl.fields != "" && !runtime {
				_, field_error := commands.parse_fields(registry, decl.command, decl.fields,
					context.temp_allocator)
				if field_error.advice != "" {
					lua_keys_problem(diagnostics, decl.file, decl.line, fmt.tprintf(
						"key \"%s\" runs %s: %s: %s", decl.key, decl.command, field_error.argument,
						field_error.advice))
					continue
				}
			}
			target = commands.Command_Target{id, decl.fields}
		} else if decl.ref != 0 {
			target = commands.Script_Target{decl.ref}
		}
		err: commands.Error
		switch decl.op {
		case .Bind:
			if target == nil {
				lua_keys_problem(diagnostics, decl.file, decl.line, fmt.tprintf("key \"%s\" has no target", decl.key))
				continue
			}
			binding := commands.Binding{sequence, target,
				commands.binding_source_text(lua_keys_file(decl.file), decl.line)}
			err = commands.keymap_bind(keymap, binding)
		case .Unbind:
			err = commands.keymap_unbind(keymap, sequence, lua_keys_unbind_target(keymap, sequence, target))
		}
		if err != .None {
			lua_keys_problem(diagnostics, decl.file, decl.line, fmt.tprintf(
				"cannot %s key \"%s\": %s", decl.op == .Bind ? "bind" : "unbind", decl.key, lua_keys_error_text(err)))
		}
	}
	conflicts := commands.keymap_conflicts(keymap, registry, context.temp_allocator)
	for conflict in conflicts {
		label: [commands.SEQUENCE_TEXT_CAP]u8
		key := commands.sequence_text(conflict.sequence, label[:])
		keymap_wins := conflict.loser_source == commands.BINDING_SOURCE_DEFAULTS
		ours := keymap_wins ? conflict.winner_source : conflict.loser_source
		file, line := commands.binding_source_file(ours)
		winner := lua_keys_target_text(registry, conflict.winner)
		loser := lua_keys_target_text(registry, conflict.loser)
		message := fmt.tprintf("key \"%s\": %s (%s) wins over %s (%s)", key, winner, conflict.winner_source,
			loser, conflict.loser_source)
		// The identity leaves out the line, so moving the binding in init.lua keeps it the same warning.
		identity := fmt.tprintf("key \"%s\": %s (%s) wins over %s (%s)", key, winner,
			keymap_wins ? file : conflict.winner_source, loser, keymap_wins ? conflict.loser_source : file)
		_ = settings.diagnostic_append(diagnostics, line, "", message, .Shortcut_Warning, identity, file)
	}
}

// Unbinding by name removes the key whatever fields its binding was given, since aio.unbind takes no
// fields; the keymap engine itself matches a command target only with the same fields.
@(private = "file", require_results)
lua_keys_unbind_target :: proc(
	keymap: ^commands.Keymap,
	sequence: commands.Key_Sequence,
	target: commands.Binding_Target,
) -> commands.Binding_Target {
	named, is_command := target.(commands.Command_Target)
	if !is_command || named.fields != "" {return target}
	for stored in keymap.bindings {
		if !commands.sequence_equal(stored.sequence, sequence) {continue}
		if existing, ok := stored.target.(commands.Command_Target); ok && existing.id == named.id {
			return stored.target
		}
		break
	}
	return target
}

// Declarations recorded without a caller frame still belong to init.lua.
@(private = "file", require_results)
lua_keys_file :: proc(file: string) -> string {
	return file != "" ? file : "init.lua"
}

// The command a key names: a registry command, or an action this same file declares, which a load
// registers before it applies keys (a check registers nothing). An action takes free-form fields.
@(private = "file", require_results)
lua_keys_command :: proc(
	registry: ^commands.Registry,
	decls: scripting.Declarations,
	name: string,
) -> (id: commands.Command_Id, runtime, known: bool) {
	if command := commands.find(registry, name); command != nil {return command.id, command.runtime, true}
	if !commands.runtime_name_valid(name) {return 0, false, false}
	for action in decls.actions {
		if action.name == name {return 0, true, true}
	}
	return 0, false, false
}

@(private = "file", require_results)
lua_keys_target_text :: proc(registry: ^commands.Registry, target: commands.Binding_Target) -> string {
	switch value in target {
	case nil:
		return "nothing"
	case commands.Command_Target:
		command := commands.find(registry, value.id)
		return command != nil ? command.name : "an unknown command"
	case commands.Script_Target:
		return "a Lua function"
	}
	return ""
}

@(private = "file", require_results)
lua_keys_error_text :: proc(err: commands.Error) -> string {
	switch err {
	case .None:
		return "no error"
	case .Duplicate_Shortcut:
		return "another key's sequence starts with it, or it starts with another's"
	case .Invalid_Shortcut:
		return "not a valid key sequence"
	case .Unknown_Command:
		return "unknown command"
	case .Out_Of_Memory:
		return "out of memory"
	case .Duplicate_Id, .Duplicate_Name, .Invalid_UTF8, .Output_Too_Small, .Invalid_Name:
		return fmt.tprintf("%v", err)
	}
	return ""
}

@(private = "file")
lua_keys_problem :: proc(
	diagnostics: ^[dynamic]settings.Diagnostic,
	file: string,
	line: int,
	message: string,
) {
	// Running out of memory for a diagnostic loses only that report; the keymap is already applied.
	_ = settings.diagnostic_append(diagnostics, line, "", message, .Invalid_Value, "", lua_keys_file(file))
}
