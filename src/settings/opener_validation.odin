package settings

import "core:fmt"
import "core:slice"
import "core:strings"

// The fields of one link program, each an opener.ID.<name> key, in the order Settings shows them.
Opener_Field :: enum {
	Name,
	Command,
	// A PNG path, home-expanded and relative to the settings folder; empty uses a found icon.
	Icon,
	Offers,
	Placement,
}

@(rodata)
opener_field_names := [Opener_Field]string {
	.Name      = "name",
	.Command   = "command",
	.Icon      = "icon",
	.Offers    = "offers",
	.Placement = "placement",
}

// The file names of Opener_Link, and how Settings shows them. opener.ID.offers lists names
// separated by commas, as set_text writes them.
@(rodata)
opener_link_names := [Opener_Link]string {
	.Files   = "files",
	.Folders = "folders",
}
@(rodata)
opener_link_labels := [Opener_Link]string {
	.Files   = "Files",
	.Folders = "Folders",
}

// The names Settings offers for opener.ID.offers, bit i naming Opener_Link(i), and how it shows them.
opener_offers_choices :: proc() -> (names, labels: []string) {
	return slice.enumerated_array(&opener_link_names), slice.enumerated_array(&opener_link_labels)
}

// The file form of `offers`. Temporary.
opener_offers_text :: proc(offers: Opener_Offers) -> string {
	names, _ := opener_offers_choices()
	return set_text(names, u32(transmute(u8)offers))
}

// The file values of Opener_Placement, and how Settings shows them.
OPENER_PLACEMENT_NAME :: [Opener_Placement]string {
	.Auto          = "auto",
	.Right_Split   = "right",
	.Down_Split    = "down",
	.Float         = "float",
	.Tab           = "tab",
	.Tab_Here      = "tab-here",
	.Linked_Window = "linked",
	.Own_Window    = "window",
}
OPENER_PLACEMENT_LABEL :: [Opener_Placement]string {
	.Auto          = "Auto",
	.Right_Split   = "Right split",
	.Down_Split    = "Down split",
	.Float         = "Float",
	.Tab           = "New tab",
	.Tab_Here      = "Tab here",
	.Linked_Window = "Linked window",
	.Own_Window    = "Own window",
}

opener_field_from_name :: proc(name: string) -> (Opener_Field, bool) {
	for candidate, field in opener_field_names {
		if candidate == name {return field, true}
	}
	return {}, false
}

// "opener.ID.field". Temporary.
opener_field_key :: proc(id: string, field: Opener_Field) -> string {
	return fmt.tprintf("%s%s.%s", OPENER_PREFIX, id, opener_field_names[field])
}

// Reads comma-separated link kinds; a program offered for none is refused.
opener_offers_parse :: proc(value: string) -> (Opener_Offers, bool) {
	names, _ := opener_offers_choices()
	mask, _, ok := set_parse(names, value)
	if !ok || mask == 0 {return {}, false}
	return transmute(Opener_Offers)u8(mask), true
}

opener_placement_from_name :: proc(name: string) -> (Opener_Placement, bool) {
	for candidate, placement in OPENER_PLACEMENT_NAME {
		if candidate == name {return placement, true}
	}
	return {}, false
}

// The surface that checks a link program value: the file accepts one pair of quotes around text
// and reports lowercase diagnostics; Settings fields and edits use sentences.
Opener_Validation_Context :: enum {
	File,
	Interactive_Field,
}

Opener_Problem :: enum {
	None,
	Invalid_Text,
	Empty_Name,
	Empty_Command,
	Invalid_Offers,
	Invalid_Placement,
}

// Checks one field value. A File name, command or icon may carry one pair of double quotes, which
// `text` drops; otherwise `text` is `value`. Offers lists one or both link kinds; placement must be
// exactly one of its names. Only the icon may be empty.
opener_field_check :: proc(
	field: Opener_Field,
	value: string,
	ctx: Opener_Validation_Context,
) -> (
	text: string,
	issue: Opener_Problem,
) {
	switch field {
	case .Offers:
		if _, known := opener_offers_parse(value); !known {return "", .Invalid_Offers}
		return value, .None
	case .Placement:
		if _, known := opener_placement_from_name(value); !known {return "", .Invalid_Placement}
		return value, .None
	case .Name, .Command, .Icon:
	}
	text = value
	if ctx == .File {
		decode_issue: string
		text, decode_issue = text_value_decode(value)
		if decode_issue != "" {return "", .Invalid_Text}
	} else if !text_valid(value) {
		return "", .Invalid_Text
	}
	if field == .Icon {return text, .None}
	if strings.trim_space(text) == "" {return "", field == .Name ? .Empty_Name : .Empty_Command}
	return text, .None
}

// The message for `issue` on `ctx`'s surface; `value` is the value that was checked. Temporary.
opener_problem_text :: proc(issue: Opener_Problem, ctx: Opener_Validation_Context, value: string) -> string {
	file := ctx == .File
	switch issue {
	case .None:
	case .Invalid_Text:
		if file {
			_, decode_issue := text_value_decode(value)
			return decode_issue
		}
		return "Expected UTF-8 text without NUL bytes."
	case .Empty_Name:
		return file ? "link program name cannot be empty" : "A link program needs a name."
	case .Empty_Command:
		return file ? "link program command line cannot be empty" : "A link program needs a command line."
	case .Invalid_Offers:
		if !file {return "Choose files, folders or both."}
		return fmt.tprintf("invalid offers \"%s\", expected files, folders or \"files, folders\"", value)
	case .Invalid_Placement:
		if !file {return "Expected auto, right, down, float, tab, tab-here, linked or window."}
		return fmt.tprintf(
			"invalid placement \"%s\", expected auto, right, down, float, tab, tab-here, linked or window",
			value,
		)
	}
	return ""
}
