package main

import "aio:cli_protocol"
import "aio:commands"
import "cosmos:input"
import "aio:layout"
import "cosmos:platform"
import "aio:term"
import "aio:views"
import "core:fmt"
import "cosmos:ui"

Action :: enum u32 {
	Command_Palette,
	Copy,
	Paste,
	Select_All,
	Find,
	Clear_Scrollback,
	Scroll_Page_Up,
	Scroll_Page_Down,
	Scroll_Partial_Up,
	Scroll_Partial_Down,
	Font_Size_Increase,
	Font_Size_Decrease,
	Font_Size_Reset,
	Open_Settings,
	Reload_Settings,
	Restart_Shell,
	Hide_To_Tray,
	Quit,
	New_Tab,
	Close_Pane,
	Next_Tab,
	Previous_Tab,
	Tab_1,
	Tab_2,
	Tab_3,
	Tab_4,
	Tab_5,
	Tab_6,
	Tab_7,
	Tab_8,
	Tab_9,
	Split_Right,
	Split_Down,
	Focus_Left,
	Focus_Right,
	Focus_Up,
	Focus_Down,
	Resize_Left,
	Resize_Right,
	Resize_Up,
	Resize_Down,
	Focus_Previous,
	Focus_Next,
	Last_Tab,
	Close_Tab,
	Settings_UI,
	Split,
	Split_Left,
	Split_Up,
	Zoom_Pane,
	Fill_Window_Pane,
	Fullscreen_Pane,
	Balance_Panes,
	Swap_Left,
	Swap_Right,
	Swap_Up,
	Swap_Down,
	Swap_Previous,
	Swap_Next,
	Resize_Left_Large,
	Resize_Right_Large,
	Resize_Up_Large,
	Resize_Down_Large,
	Keep_Pane_Open,
	Change_Shortcut,
	Customize_Colors,
	Rename_Tab,
	Rename_Pane,
	Change_Pane_Shell,
	Open_Markdown,
	Edit_Markdown,
	Open_Markdown_Default_App,
	Open_Web,
	Toggle_Web_Navigator,
	Open_Neovim,
	Swap_Pane_Neovim,
	Toggle_Neovim_Markdown,
	Agent_Changes,
	Git_Gui,
	Toggle_Git_View,
	Duplicate_Tab,
	Move_Tab_Left,
	Move_Tab_Right,
	Move_Tab_Start,
	Move_Tab_End,
	Close_Other_Tabs,
	Close_Right_Tabs,
	Tab_Settings,
	New_Tab_Group,
	Add_Tab_To_Group,
	Remove_Tab_From_Group,
	Rename_Tab_Group,
	Tab_Group_Color,
	Fold_Tab_Group,
	Ungroup_Tabs,
	Close_Tab_Group,
	New_Tab_In_Group,
	Move_Tab_Group_Workspace,
	New_Workspace,
	Change_Workspace,
	Next_Workspace,
	Previous_Workspace,
	Rename_Workspace,
	New_Window,
	Delete_Workspace,
	Change_Workspace_Icon,
	Workspace_1,
	Workspace_2,
	Workspace_3,
	Workspace_4,
	Workspace_5,
	Workspace_6,
	Workspace_7,
	Workspace_8,
	Workspace_9,
	Show_Build_Info,
	Profile_1,
	Profile_2,
	Profile_3,
	Profile_4,
	Profile_5,
	Profile_6,
	Profile_7,
	Profile_8,
	Profile_9,
	Palette_Tabs,
	Palette_Panes,
	Palette_Workspaces,
	Palette_Settings,
	Palette_Commands,
	Toggle_Tabs_Rail,
	Toggle_Tabs_Orientation,
	Status_Next,
	Focus_Back,
	Focus_Forward,
	Status_Inbox,
	Status_Panel,
	Status_Dismiss_Finished,
	Status_Panel_Next,
	Status_Panel_Previous,
	Move_Pane_Workspace,
	Move_Pane_New_Workspace,
	Move_Tab_Workspace,
	Move_Tab_New_Workspace,
	Pane_List,
	Pane_Status,
	Pane_Read,
	Pane_Send,
	Pane_Focus,
	App_Commands,
	Reopen_Closed,
	Linked_Window,
	Show_Links,
	Show_Commands,
	New_Floating,
	Float_Pane,
	Minimize_Floating,
	Minimize_All_Floating,
	Tab_Context_Menu,
	Restart_Pane,
	Layout_Apply,
	Tab_List,
	Workspace_List,
	App_Version,
	Install_Agent_Hooks,
	Install_Turn_Hooks,
	Remote_Copy_Tailscale,
	Remote_Copy_Token,
	Remote_Rotate_Token,
	Update,
	Restart,
	Pane_Send_Keys,
	Pane_Process,
	App_Notify,
	Clipboard_Read,
	Clipboard_Write,
	Settings_Get,
	Settings_Set,
	Mode_Enter,
	Mode_Exit,
	Mode_Exit_All,
	App_Events,
	App_Select,
	App_Input,
	App_View,
	Float_Set_Bounds,
	Float_Raise,
	Float_Lower,
	Float_Dock,
	Float_Minimize,
	Float_Restore,
	Pane_Move,
	Pane_Resize,
	Pane_Set_Ratio,
	Settings_Check_Lua,
	Move_Left,
	Move_Right,
	Move_Up,
	Move_Down,
	Dock_Left,
	Dock_Right,
	Dock_Up,
	Dock_Down,
	Rotate_Split,
	Move_Pane_Tab_1,
	Move_Pane_Tab_2,
	Move_Pane_Tab_3,
	Move_Pane_Tab_4,
	Move_Pane_Tab_5,
	Move_Pane_Tab_6,
	Move_Pane_Tab_7,
	Move_Pane_Tab_8,
	Move_Pane_Tab_9,
	Move_Pane_New_Tab,
	Move_Pane_New_Window,
	Arrange_Panes,
	App_Lua_Types,
	Settings_Lua_Path,
	Pane_Tab_Next,
	Pane_Tab_Previous,
	Pane_Tab_Move_Left,
	Pane_Tab_Move_Right,
	Pane_Tab_1,
	Pane_Tab_2,
	Pane_Tab_3,
	Pane_Tab_4,
	Pane_Tab_5,
	Pane_Tab_6,
	Pane_Tab_7,
	Pane_Tab_8,
	Pane_Tab_9,
	Pane_Add_Tab,
	Pane_Stack_Left,
	Pane_Stack_Right,
	Pane_Stack_Up,
	Pane_Stack_Down,
	Toggle_Changes_Filters,
	Pane_Group_Pane,
	Pane_Group_Split,
	Pane_Ungroup,
	Pane_Promote_Tabs,
	Zoom_Area,
}

// Everything one command is: its name and title, default shortcuts, what it does when a linked window
// runs it, and how the CLI reaches it. Entries are positional, so none can be left out.
@(private)
Command_Descriptor :: struct {
	name, title: string,
	shortcuts:   []input.Shortcut,
	route:       Pane_Link_Route,
	spec:        Command_Spec,
}

// What a command takes beyond its descriptor's identity. The zero value is an ordinary command.
@(private)
Command_Spec :: struct {
	// The arguments a control request may give, and those it must.
	accepted, required: commands.Arguments,
	// Serves the CLI and scripts: it stays out of the palette and shortcut lists, and a key bound to it
	// runs it only when it acts on a pane (command_hidden_from_window).
	hidden:             bool,
	control:            Control_Form,
	param:              Action_Param,
	keywords:           string,
}

// How a control request reaches a command.
@(private)
Control_Form :: enum u8 {
	// The named pane is shown and focused in its window first, and the command runs there.
	Focus,
	// The command acts on the named pane where it is, without moving focus.
	Pane,
	// The command names no pane, or resolves its own.
	Unnamed,
}

// The member of a command family a command is; its field of Action_Param holds the value.
@(private)
Action_Family :: enum u8 {
	None,
	// `direction`: Focus, Swap, Split, Move and Dock toward a side.
	Toward,
	// `index`, from 0: Select Tab N and Move Pane to Tab N.
	Tab,
	// `index`, from 0: Select Workspace N.
	Workspace,
	// `index`, from 0: New Tab with the Nth visible profile.
	Profile,
	// `resize`.
	Resize,
	// `mode`: the palette domain a direct-open command shows.
	Palette,
}

@(private)
Action_Param :: struct {
	family:    Action_Family,
	direction: layout.Direction,
	index:     int,
	resize:    Resize_Step,
	mode:      views.Palette_Mode,
}

// A divider move along `axis`, by `pixels`; negative moves toward the left or the top.
@(private)
Resize_Step :: struct {
	axis:   layout.Axis,
	pixels: f32,
}

// The resize commands' steps. The large step's titles state RESIZE_LARGE_LABEL, in decimal.
@(private)
RESIZE_PIXELS :: 10
@(private)
RESIZE_LARGE_PIXELS :: 50
@(private)
RESIZE_DIGITS :: "0123456789"
#assert(RESIZE_LARGE_PIXELS >= 10 && RESIZE_LARGE_PIXELS < 100)
@(private)
RESIZE_LARGE_LABEL ::
	RESIZE_DIGITS[RESIZE_LARGE_PIXELS / 10:RESIZE_LARGE_PIXELS / 10 + 1] +
	RESIZE_DIGITS[RESIZE_LARGE_PIXELS % 10:RESIZE_LARGE_PIXELS % 10 + 1]

@(private)
ACTIONS :: [Action]Command_Descriptor {
	.Command_Palette = {
		"app.command_palette", "Show everything palette", {{.P, {.Control, .Shift}}}, .Local, {},
	},
	.Copy = {"edit.copy", "Copy", {{.C, {.Control, .Shift}}, {.Insert, {.Control}}}, .Local, {}},
	.Paste = {"edit.paste", "Paste", {{.V, {.Control, .Shift}}, {.Insert, {.Shift}}}, .Local, {}},
	.Select_All = {"edit.select_all", "Select all", {{.A, {.Control, .Shift}}}, .Local, {}},
	.Find = {"terminal.find", "Find", {{.F, {.Control, .Shift}}}, .Local, {}},
	.Clear_Scrollback = {
		"terminal.clear_scrollback", "Clear scrollback", {{.K, {.Control, .Shift}}}, .Local, {},
	},
	.Scroll_Page_Up = {
		"terminal.scroll_page_up", "Scroll up one page", {{.Page_Up, {.Shift}}}, .Local, {},
	},
	.Scroll_Page_Down = {
		"terminal.scroll_page_down", "Scroll down one page", {{.Page_Down, {.Shift}}}, .Local, {},
	},
	.Scroll_Partial_Up = {
		"terminal.scroll_partial_up", "Scroll up configured page length", {{.Page_Up, {.Control}}},
		.Local, {},
	},
	.Scroll_Partial_Down = {
		"terminal.scroll_partial_down", "Scroll down configured page length",
		{{.Page_Down, {.Control}}}, .Local, {},
	},
	.Font_Size_Increase = {
		"view.font_size_increase", "Increase font size",
		{{.Equal, {.Control}}, {.Numpad_Add, {.Control}}}, .Local, {},
	},
	.Font_Size_Decrease = {
		"view.font_size_decrease", "Decrease font size",
		{{.Minus, {.Control}}, {.Numpad_Subtract, {.Control}}}, .Local, {},
	},
	.Font_Size_Reset = {
		"view.font_size_reset", "Reset font size",
		{{.Digit_0, {.Control}}, {.Numpad_0, {.Control}}}, .Local, {},
	},
	.Open_Settings = {"settings.open_file", "Open settings file", nil, .Local, {}},
	.Reload_Settings = {
		"settings.reload", "Reload settings", {{.Comma, {.Control, .Shift}}}, .Local, {},
	},
	.Restart_Shell = {"terminal.restart_shell", "Restart shell", nil, .Local, {}},
	.Hide_To_Tray = {"app.hide_to_tray", "Hide to tray", nil, .Host, {}},
	.Quit = {"app.quit", "Quit AIODev", {{.Q, {.Control, .Shift}}}, .Local, {}},
	.New_Tab = {
		"tab.new", "New tab", {{.T, {.Control, .Shift}}}, .Host,
		{
			accepted = {.Focus, .Directory, .Name, .Profile, .Program, .Command_File, .Tab_Name},
			control = .Pane,
		},
	},
	.Close_Pane = {"pane.close", "Close pane", nil, .Local, {control = .Pane}},
	.Next_Tab = {"tab.next", "Next tab", {{.Tab, {.Control}}}, .Host, {}},
	.Previous_Tab = {"tab.previous", "Previous tab", {{.Tab, {.Control, .Shift}}}, .Host, {}},
	.Tab_1 = {"tab.select_1", "Select tab 1", nil, .Host, {param = {family = .Tab, index = 0}}},
	.Tab_2 = {"tab.select_2", "Select tab 2", nil, .Host, {param = {family = .Tab, index = 1}}},
	.Tab_3 = {"tab.select_3", "Select tab 3", nil, .Host, {param = {family = .Tab, index = 2}}},
	.Tab_4 = {"tab.select_4", "Select tab 4", nil, .Host, {param = {family = .Tab, index = 3}}},
	.Tab_5 = {"tab.select_5", "Select tab 5", nil, .Host, {param = {family = .Tab, index = 4}}},
	.Tab_6 = {"tab.select_6", "Select tab 6", nil, .Host, {param = {family = .Tab, index = 5}}},
	.Tab_7 = {"tab.select_7", "Select tab 7", nil, .Host, {param = {family = .Tab, index = 6}}},
	.Tab_8 = {"tab.select_8", "Select tab 8", nil, .Host, {param = {family = .Tab, index = 7}}},
	.Tab_9 = {"tab.select_9", "Select tab 9", nil, .Host, {param = {family = .Tab, index = 8}}},
	.Split_Right = {
		"pane.split_right", "Split right", {{.O, {.Control, .Shift}}}, .Local,
		{param = {family = .Toward, direction = .Right}},
	},
	.Split_Down = {
		"pane.split_down", "Split down", {{.E, {.Control, .Shift}}}, .Local,
		{param = {family = .Toward, direction = .Down}},
	},
	.Focus_Left = {
		"pane.focus_left", "Focus left", {{.Arrow_Left, {.Control, .Alt}}}, .Local,
		{param = {family = .Toward, direction = .Left}},
	},
	.Focus_Right = {
		"pane.focus_right", "Focus right", {{.Arrow_Right, {.Control, .Alt}}}, .Local,
		{param = {family = .Toward, direction = .Right}},
	},
	.Focus_Up = {
		"pane.focus_up", "Focus up", {{.Arrow_Up, {.Control, .Alt}}}, .Local,
		{param = {family = .Toward, direction = .Up}},
	},
	.Focus_Down = {
		"pane.focus_down", "Focus down", {{.Arrow_Down, {.Control, .Alt}}}, .Local,
		{param = {family = .Toward, direction = .Down}},
	},
	.Resize_Left = {
		"pane.resize_left", "Resize left", {{.Arrow_Left, {.Control, .Super, .Shift}}}, .Local,
		{param = {family = .Resize, resize = {.Horizontal, -RESIZE_PIXELS}}},
	},
	.Resize_Right = {
		"pane.resize_right", "Resize right", {{.Arrow_Right, {.Control, .Super, .Shift}}}, .Local,
		{param = {family = .Resize, resize = {.Horizontal, RESIZE_PIXELS}}},
	},
	.Resize_Up = {
		"pane.resize_up", "Resize up", {{.Arrow_Up, {.Control, .Super, .Shift}}}, .Local,
		{param = {family = .Resize, resize = {.Vertical, -RESIZE_PIXELS}}},
	},
	.Resize_Down = {
		"pane.resize_down", "Resize down", {{.Arrow_Down, {.Control, .Super, .Shift}}}, .Local,
		{param = {family = .Resize, resize = {.Vertical, RESIZE_PIXELS}}},
	},
	.Focus_Previous = {
		"pane.focus_previous", "Previous pane", {{.Bracket_Left, {.Control, .Super}}}, .Local, {},
	},
	.Focus_Next = {
		"pane.focus_next", "Next pane", {{.Bracket_Right, {.Control, .Super}}}, .Local, {},
	},
	.Last_Tab = {"tab.last", "Select last tab", nil, .Host, {}},
	.Close_Tab = {"tab.close", "Close selected tabs", {{.W, {.Control, .Shift}}}, .Host, {}},
	.Settings_UI = {"settings.open", "Settings", {{.Comma, {.Control}}}, .Host, {accepted = {.Float}}},
	.Split = {
		"pane.split", "Split pane", nil, .Local,
		{
			accepted = {.Direction, .Ratio, .Focus, .Directory, .Name, .Profile, .Program, .Command_File} +
				{.Float, .Bounds, .Unit},
			control = .Pane,
		},
	},
	.Split_Left = {
		"pane.split_left", "Split left", nil, .Local, {param = {family = .Toward, direction = .Left}},
	},
	.Split_Up = {"pane.split_up", "Split up", nil, .Local, {param = {family = .Toward, direction = .Up}}},
	.Zoom_Pane = {"pane.zoom", "Zoom pane", nil, .Local, {}},
	.Fill_Window_Pane = {"pane.fill_window", "Fill window", {{.Enter, {.Control, .Shift}}}, .Local, {}},
	.Fullscreen_Pane = {"pane.fullscreen", "Fullscreen", {{.F11, {}}}, .Local, {}},
	.Balance_Panes = {"pane.balance", "Balance all splits", nil, .Local, {}},
	.Swap_Left = {
		"pane.swap_left", "Swap pane left", nil, .Local, {param = {family = .Toward, direction = .Left}},
	},
	.Swap_Right = {
		"pane.swap_right", "Swap pane right", nil, .Local,
		{param = {family = .Toward, direction = .Right}},
	},
	.Swap_Up = {"pane.swap_up", "Swap pane up", nil, .Local, {param = {family = .Toward, direction = .Up}}},
	.Swap_Down = {
		"pane.swap_down", "Swap pane down", nil, .Local, {param = {family = .Toward, direction = .Down}},
	},
	.Swap_Previous = {"pane.swap_previous", "Swap with previous pane", nil, .Local, {}},
	.Swap_Next = {"pane.swap_next", "Swap with next pane", nil, .Local, {}},
	.Resize_Left_Large = {
		"pane.resize_left_large", "Resize left by " + RESIZE_LARGE_LABEL + " pixels", nil, .Local,
		{param = {family = .Resize, resize = {.Horizontal, -RESIZE_LARGE_PIXELS}}},
	},
	.Resize_Right_Large = {
		"pane.resize_right_large", "Resize right by " + RESIZE_LARGE_LABEL + " pixels", nil, .Local,
		{param = {family = .Resize, resize = {.Horizontal, RESIZE_LARGE_PIXELS}}},
	},
	.Resize_Up_Large = {
		"pane.resize_up_large", "Resize up by " + RESIZE_LARGE_LABEL + " pixels", nil, .Local,
		{param = {family = .Resize, resize = {.Vertical, -RESIZE_LARGE_PIXELS}}},
	},
	.Resize_Down_Large = {
		"pane.resize_down_large", "Resize down by " + RESIZE_LARGE_LABEL + " pixels", nil, .Local,
		{param = {family = .Resize, resize = {.Vertical, RESIZE_LARGE_PIXELS}}},
	},
	.Keep_Pane_Open = {"pane.keep_open", "Toggle keep pane open after exit", nil, .Local, {}},
	.Change_Shortcut = {"settings.change_shortcut", "Change shortcut…", nil, .Host, {}},
	.Customize_Colors = {"settings.customize_colors", "Customize colors…", nil, .Host, {}},
	.Rename_Tab = {"tab.rename", "Rename tab…", nil, .Host, {accepted = {.Text}, control = .Pane}},
	.Rename_Pane = {"pane.rename", "Rename pane…", nil, .Local, {accepted = {.Text}, control = .Pane}},
	.Change_Pane_Shell = {"pane.change_shell", "Change pane shell…", nil, .Local, {}},
	.Open_Markdown = {
		"pane.open_markdown", "Open Markdown file…", nil, .Host,
		{accepted = {.File, .Direction, .Ratio, .Focus, .Float}, control = .Pane},
	},
	.Edit_Markdown = {"pane.edit_markdown", "Toggle Markdown editing", nil, .Local, {}},
	.Open_Markdown_Default_App = {
		"pane.open_markdown_default_app", "Open Markdown in default app", nil, .Local, {},
	},
	.Open_Web = {
		"pane.open_web", "Open web pane", nil, .Local,
		{accepted = {.Text, .Direction, .Ratio, .Focus, .Float}, control = .Pane, keywords = "browser"},
	},
	.Toggle_Web_Navigator = {
		"pane.toggle_web_navigator", "Toggle web pane URL bar", nil, .Local, {keywords = "browser"},
	},
	.Open_Neovim = {
		"pane.open_neovim", "Open Neovim", nil, .Local,
		{accepted = {.File, .Direction, .Ratio, .Focus, .Float}, control = .Pane, keywords = "nvim vim editor"},
	},
	.Swap_Pane_Neovim = {
		"pane.swap_to_neovim", "Swap pane to Neovim", {{.G, {.Control, .Shift}}}, .Local,
		{keywords = "nvim vim editor change replace"},
	},
	.Toggle_Neovim_Markdown = {
		"pane.toggle_neovim_markdown", "Toggle rich Markdown rendering", nil, .Local,
		{keywords = "nvim vim markdown preview raw"},
	},
	.Agent_Changes = {"pane.agent_changes", "Open agent changes", nil, .Local, {accepted = {.Float}}},
	.Git_Gui = {
		"pane.git", "Open Git", nil, .Local,
		{accepted = {.Float}, keywords = "git neogit status stage commit branch worktree diff"},
	},
	.Toggle_Git_View = {
		"pane.toggle_git_view", "Toggle Git view", nil, .Local,
		{keywords = "git neogit status sidebar agent changes"},
	},
	.Toggle_Changes_Filters = {
		"pane.toggle_changes_filters", "Toggle Agent changes saved filters", nil, .Local,
		{keywords = "agent changes diff filter saved all on off"},
	},
	.Duplicate_Tab = {"tab.duplicate", "Duplicate tab", nil, .Host, {}},
	.Move_Tab_Left = {"tab.move_left", "Move tab left", nil, .Host, {}},
	.Move_Tab_Right = {"tab.move_right", "Move tab right", nil, .Host, {}},
	.Move_Tab_Start = {"tab.move_start", "Move selected tabs to start", nil, .Host, {}},
	.Move_Tab_End = {"tab.move_end", "Move selected tabs to end", nil, .Host, {}},
	.Close_Other_Tabs = {"tab.close_others", "Close other tabs", nil, .Host, {}},
	.Close_Right_Tabs = {"tab.close_right", "Close tabs to the right", nil, .Host, {}},
	.Tab_Settings = {"tab.settings", "Tab settings", nil, .Host, {}},
	.New_Tab_Group = {"tab.group_new", "Add tab to new group", nil, .Host, {accepted = {.Text}}},
	.Add_Tab_To_Group = {
		"tab.group_add", "Add tab to group", nil, .Host, {accepted = {.Text}, required = {.Text}, hidden = true},
	},
	.Remove_Tab_From_Group = {"tab.group_remove", "Remove tab from group", nil, .Host, {}},
	.Rename_Tab_Group = {"tab.group_rename", "Rename tab group…", nil, .Host, {accepted = {.Text}}},
	.Tab_Group_Color = {
		"tab.group_color", "Change tab group color", nil, .Host,
		{accepted = {.Text}, required = {.Text}, hidden = true},
	},
	.Fold_Tab_Group = {"tab.group_fold", "Fold or unfold tab group", nil, .Host, {}},
	.Ungroup_Tabs = {"tab.group_ungroup", "Ungroup tabs", nil, .Host, {}},
	.Close_Tab_Group = {"tab.group_close", "Close tab group", nil, .Host, {}},
	.New_Tab_In_Group = {"tab.group_new_tab", "New tab in group", nil, .Host, {}},
	.Move_Tab_Group_Workspace = {
		"tab.group_move_workspace", "Move tab group to workspace…", nil, .Host, {accepted = {.Workspace}},
	},
	.New_Workspace = {
		"workspace.new", "New workspace", nil, .Host,
		{accepted = {.Focus, .Directory, .Name, .Profile, .Program, .Command_File}, control = .Pane},
	},
	.Change_Workspace = {"workspace.change", "Change workspace…", nil, .Host, {accepted = {.Workspace}}},
	.Next_Workspace = {"workspace.next", "Next workspace", nil, .Host, {}},
	.Previous_Workspace = {"workspace.previous", "Previous workspace", nil, .Host, {}},
	.Rename_Workspace = {
		"workspace.rename", "Rename workspace…", nil, .Host, {accepted = {.Text, .Workspace}, control = .Pane},
	},
	.New_Window = {"window.new", "New window", {{.N, {.Control, .Shift}}}, .Host, {}},
	.Delete_Workspace = {"workspace.delete", "Delete workspace…", nil, .Host, {}},
	.Change_Workspace_Icon = {"workspace.change_icon", "Change workspace icon…", nil, .Host, {}},
	.Workspace_1 = {
		"workspace.select_1", "Select workspace 1", {{.Digit_1, {.Control, .Shift}}}, .Host,
		{param = {family = .Workspace, index = 0}},
	},
	.Workspace_2 = {
		"workspace.select_2", "Select workspace 2", {{.Digit_2, {.Control, .Shift}}}, .Host,
		{param = {family = .Workspace, index = 1}},
	},
	.Workspace_3 = {
		"workspace.select_3", "Select workspace 3", {{.Digit_3, {.Control, .Shift}}}, .Host,
		{param = {family = .Workspace, index = 2}},
	},
	.Workspace_4 = {
		"workspace.select_4", "Select workspace 4", {{.Digit_4, {.Control, .Shift}}}, .Host,
		{param = {family = .Workspace, index = 3}},
	},
	.Workspace_5 = {
		"workspace.select_5", "Select workspace 5", {{.Digit_5, {.Control, .Shift}}}, .Host,
		{param = {family = .Workspace, index = 4}},
	},
	.Workspace_6 = {
		"workspace.select_6", "Select workspace 6", {{.Digit_6, {.Control, .Shift}}}, .Host,
		{param = {family = .Workspace, index = 5}},
	},
	.Workspace_7 = {
		"workspace.select_7", "Select workspace 7", {{.Digit_7, {.Control, .Shift}}}, .Host,
		{param = {family = .Workspace, index = 6}},
	},
	.Workspace_8 = {
		"workspace.select_8", "Select workspace 8", {{.Digit_8, {.Control, .Shift}}}, .Host,
		{param = {family = .Workspace, index = 7}},
	},
	.Workspace_9 = {
		"workspace.select_9", "Select workspace 9", {{.Digit_9, {.Control, .Shift}}}, .Host,
		{param = {family = .Workspace, index = 8}},
	},
	.Show_Build_Info = {"app.build_info", "Show build info", nil, .Local, {}},
	.Profile_1 = {
		"profile.open_1", "New tab with profile 1", nil, .Host, {param = {family = .Profile, index = 0}},
	},
	.Profile_2 = {
		"profile.open_2", "New tab with profile 2", nil, .Host, {param = {family = .Profile, index = 1}},
	},
	.Profile_3 = {
		"profile.open_3", "New tab with profile 3", nil, .Host, {param = {family = .Profile, index = 2}},
	},
	.Profile_4 = {
		"profile.open_4", "New tab with profile 4", nil, .Host, {param = {family = .Profile, index = 3}},
	},
	.Profile_5 = {
		"profile.open_5", "New tab with profile 5", nil, .Host, {param = {family = .Profile, index = 4}},
	},
	.Profile_6 = {
		"profile.open_6", "New tab with profile 6", nil, .Host, {param = {family = .Profile, index = 5}},
	},
	.Profile_7 = {
		"profile.open_7", "New tab with profile 7", nil, .Host, {param = {family = .Profile, index = 6}},
	},
	.Profile_8 = {
		"profile.open_8", "New tab with profile 8", nil, .Host, {param = {family = .Profile, index = 7}},
	},
	.Profile_9 = {
		"profile.open_9", "New tab with profile 9", nil, .Host, {param = {family = .Profile, index = 8}},
	},
	.Palette_Tabs = {
		"app.palette_tabs", "Show palette: tabs", nil, .Local, {param = {family = .Palette, mode = .Tabs}},
	},
	.Palette_Panes = {
		"app.palette_panes", "Show palette: panes", nil, .Local, {param = {family = .Palette, mode = .Panes}},
	},
	.Palette_Workspaces = {
		"app.palette_workspaces", "Show palette: workspaces", nil, .Local,
		{param = {family = .Palette, mode = .Workspaces}},
	},
	.Palette_Settings = {
		"app.palette_settings", "Show palette: settings", nil, .Local,
		{param = {family = .Palette, mode = .Settings}},
	},
	.Palette_Commands = {
		"app.palette_commands", "Show palette: commands", nil, .Local,
		{param = {family = .Palette, mode = .Commands}},
	},
	.Toggle_Tabs_Rail = {
		"view.tabs_rail", "Show or hide the tab rail", {{.B, {.Control, .Shift}}}, .Host, {},
	},
	.Toggle_Tabs_Orientation = {
		"view.tabs_orientation", "Switch between vertical and horizontal tabs",
		{{.L, {.Control, .Shift}}}, .Host, {},
	},
	.Status_Next = {
		"status.next", "Next program that needs you", {{.J, {.Control, .Shift}}}, .Host, {},
	},
	.Focus_Back = {
		"pane.focus_back", "Back in pane history", {{.Bracket_Left, {.Control, .Shift}}},
		.Host, {},
	},
	.Focus_Forward = {
		"pane.focus_forward", "Forward in pane history", {{.Bracket_Right, {.Control, .Shift}}},
		.Host, {},
	},
	.Status_Inbox = {
		"status.inbox", "Show the Activity inbox", {{.I, {.Control, .Shift}}}, .Host, {},
	},
	.Status_Panel = {
		"status.panel", "Show or hide the Activity panel", {{.Y, {.Control, .Shift}}}, .Host, {},
	},
	.Status_Dismiss_Finished = {
		"status.dismiss_finished", "Dismiss finished Activity items", nil, .Host, {},
	},
	.Status_Panel_Next = {
		"status.panel_next", "Next Activity item", nil, .Host, {},
	},
	.Status_Panel_Previous = {
		"status.panel_previous", "Previous Activity item", nil, .Host, {},
	},
	.Move_Pane_Workspace = {
		"pane.move_workspace", "Move pane to workspace…", nil, .Refuse, {accepted = {.Workspace}},
	},
	.Move_Pane_New_Workspace = {
		"pane.move_new_workspace", "Move pane to new workspace", nil, .Refuse, {},
	},
	.Move_Tab_Workspace = {
		"tab.move_workspace", "Move tab to workspace…", nil, .Host, {accepted = {.Workspace}},
	},
	.Move_Tab_New_Workspace = {"tab.move_new_workspace", "Move tab to new workspace", nil, .Host, {}},
	.Pane_List = {"pane.list", "List panes", nil, .Host, {hidden = true, control = .Unnamed}},
	.Pane_Status = {
		cli_protocol.PANE_STATUS_COMMAND, "Show pane status", nil, .Host, {hidden = true, control = .Unnamed},
	},
	.Pane_Read = {
		cli_protocol.PANE_READ_COMMAND, "Read pane screen", nil, .Host,
		{accepted = {.Lines, .Scrollback, .Unwrap}, hidden = true, control = .Pane},
	},
	.Pane_Send = {
		"pane.send", "Send text to pane", nil, .Host,
		{accepted = {.Text, .Enter, .Text_File}, required = {.Text}, hidden = true, control = .Pane},
	},
	.Pane_Focus = {"pane.focus", "Focus pane", nil, .Host, {hidden = true, control = .Pane}},
	.App_Commands = {
		cli_protocol.CATALOGUE_COMMAND, "List commands", nil, .Host,
		{accepted = {.Text}, hidden = true, control = .Unnamed},
	},
	.Reopen_Closed = {
		"pane.reopen_closed", "Reopen closed pane or tab", {{.R, {.Control, .Shift}}}, .Host, {},
	},
	.Linked_Window = {"pane.linked_window", "Toggle pane in linked window", nil, .Local, {}},
	.Show_Links = {"pane.links", "Show links", nil, .Local, {}},
	.Show_Commands = {"pane.commands", "Show saved commands", nil, .Local, {}},
	.New_Floating = {
		"pane.new_floating", "New shell float", {{.Backquote, {.Control, .Shift}}}, .Host,
		{},
	},
	.Float_Pane = {"pane.float", "Float or dock pane", {{.Enter, {.Control, .Alt}}}, .Refuse, {}},
	.Minimize_Floating = {
		"pane.minimize_floating", "Minimize or restore float", {{.M, {.Control, .Shift}}}, .Host,
		{control = .Pane},
	},
	.Minimize_All_Floating = {
		"pane.minimize_all_floating", "Minimize or restore all floats", nil, .Host, {},
	},
	.Tab_Context_Menu = {
		"tab.context_menu", "Show tab menu", {{.Context_Menu, {}}, {.F10, {.Shift}}}, .Host, {},
	},
	.Restart_Pane = {
		"pane.restart", "Restart stopped pane", {{.Enter, {}}, {.Numpad_Enter, {}}}, .Local, {},
	},
	.Layout_Apply = {
		"layout.apply", "Apply layout file", nil, .Host,
		{accepted = {.File, .Layout, .Focus}, required = {.File}, hidden = true, control = .Pane},
	},
	.Tab_List = {"tab.list", "List tabs", nil, .Host, {hidden = true, control = .Unnamed}},
	.Workspace_List = {"workspace.list", "List workspaces", nil, .Host, {hidden = true, control = .Unnamed}},
	.App_Version = {
		cli_protocol.VERSION_COMMAND, "Show AIODev's build", nil, .Host, {hidden = true, control = .Unnamed},
	},
	.Install_Agent_Hooks = {"app.install_agent_hooks", "Install agent session hooks", nil, .Local, {}},
	.Install_Turn_Hooks = {"app.install_turn_hooks", "Install agent turn hooks", nil, .Local, {}},
	.Remote_Copy_Tailscale = {
		"remote.copy_tailscale_command", "Copy Tailscale Serve command for Remote access", nil, .Local, {},
	},
	.Remote_Copy_Token = {
		"remote.copy_pairing_token", "Copy Remote access pairing token", nil, .Local, {},
	},
	.Remote_Rotate_Token = {
		"remote.rotate_pairing_token", "Rotate Remote access pairing token", nil, .Local, {},
	},
	.Update = {"app.update", "Update AIODev", nil, .Local, {}},
	.Restart = {"app.restart", "Restart AIODev", nil, .Local, {control = .Unnamed}},
	.Pane_Send_Keys = {
		"pane.send_keys", "Send keys to pane", nil, .Host,
		{accepted = {.Keys}, required = {.Keys}, hidden = true, control = .Pane},
	},
	.Pane_Process = {
		"pane.process", "Show pane process", nil, .Host, {hidden = true, control = .Pane},
	},
	.App_Notify = {
		"app.notify", "Show notification", nil, .Host,
		{accepted = {.Title, .Text}, required = {.Text}, hidden = true, control = .Unnamed},
	},
	.Clipboard_Read = {
		"edit.clipboard_read", "Read clipboard", nil, .Host, {hidden = true, control = .Unnamed},
	},
	.Clipboard_Write = {
		"edit.clipboard_write", "Write clipboard", nil, .Host,
		{accepted = {.Text}, required = {.Text}, hidden = true, control = .Unnamed},
	},
	.Settings_Get = {
		"settings.get", "Read setting", nil, .Host,
		{accepted = {.Name}, required = {.Name}, hidden = true, control = .Unnamed},
	},
	.Settings_Set = {
		"settings.set", "Write setting", nil, .Host,
		{accepted = {.Name, .Text}, required = {.Name, .Text}, hidden = true, control = .Unnamed},
	},
	.Mode_Enter = {
		"mode.enter", "Enter key mode", nil, .Local,
		{accepted = {.Name, .Once}, required = {.Name}},
	},
	.Mode_Exit = {"mode.exit", "Leave key mode", nil, .Local, {}},
	.Mode_Exit_All = {"mode.exit_all", "Leave all key modes", nil, .Local, {}},
	.App_Events = {
		cli_protocol.EVENTS_COMMAND, "Subscribe to application events", nil, .Host,
		{accepted = {.Text}, hidden = true, control = .Unnamed},
	},
	.App_Select = {
		"app.select", "Ask for a selection", nil, .Local,
		{accepted = {.Title, .Items, .Details}, required = {.Title, .Items}, hidden = true, control = .Unnamed},
	},
	.App_Input = {
		"app.input", "Ask for text", nil, .Local,
		{accepted = {.Title, .Text}, required = {.Title}, hidden = true, control = .Unnamed},
	},
	.App_View = {"app.view", "Show layout view", nil, .Host, {hidden = true, control = .Unnamed}},
	.Float_Set_Bounds = {
		"float.set_bounds", "Set float bounds", nil, .Host,
		{accepted = {.Bounds, .Unit, .Focus}, required = {.Bounds}, hidden = true, control = .Pane},
	},
	.Float_Raise = {
		"float.raise", "Raise float", nil, .Host, {accepted = {.Focus}, hidden = true, control = .Pane},
	},
	.Float_Lower = {
		"float.lower", "Lower float", nil, .Host, {accepted = {.Focus}, hidden = true, control = .Pane},
	},
	.Float_Dock = {
		"float.dock", "Dock float", nil, .Host, {accepted = {.Focus}, hidden = true, control = .Pane},
	},
	.Float_Minimize = {
		"float.minimize", "Minimize float", nil, .Host, {accepted = {.Focus}, hidden = true, control = .Pane},
	},
	.Float_Restore = {
		"float.restore", "Restore float", nil, .Host, {accepted = {.Focus}, hidden = true, control = .Pane},
	},
	.Pane_Move = {
		"pane.move", "Move pane beside another", nil, .Host,
		{
			accepted = {.Beside, .Direction, .Focus},
			required = {.Beside, .Direction},
			hidden = true,
			control = .Pane,
		},
	},
	.Pane_Resize = {
		"pane.resize", "Resize pane by cells", nil, .Host,
		{
			accepted = {.Direction, .Cells, .Focus},
			required = {.Direction, .Cells},
			hidden = true,
			control = .Pane,
		},
	},
	.Pane_Set_Ratio = {
		"pane.set_ratio", "Set pane share", nil, .Host,
		{accepted = {.Ratio, .Focus}, required = {.Ratio}, hidden = true, control = .Pane},
	},
	.Settings_Check_Lua = {
		"settings.check_lua", "Check init.lua", nil, .Host,
		{accepted = {.File}, hidden = true, control = .Unnamed},
	},
	.Move_Left = {
		"pane.move_left", "Move pane left", nil, .Local, {param = {family = .Toward, direction = .Left}},
	},
	.Move_Right = {
		"pane.move_right", "Move pane right", nil, .Local, {param = {family = .Toward, direction = .Right}},
	},
	.Move_Up = {"pane.move_up", "Move pane up", nil, .Local, {param = {family = .Toward, direction = .Up}}},
	.Move_Down = {
		"pane.move_down", "Move pane down", nil, .Local, {param = {family = .Toward, direction = .Down}},
	},
	.Dock_Left = {
		"pane.dock_left", "Dock pane to left edge", nil, .Local, {param = {family = .Toward, direction = .Left}},
	},
	.Dock_Right = {
		"pane.dock_right", "Dock pane to right edge", nil, .Local,
		{param = {family = .Toward, direction = .Right}},
	},
	.Dock_Up = {
		"pane.dock_up", "Dock pane to top edge", nil, .Local, {param = {family = .Toward, direction = .Up}},
	},
	.Dock_Down = {
		"pane.dock_down", "Dock pane to bottom edge", nil, .Local, {param = {family = .Toward, direction = .Down}},
	},
	.Rotate_Split = {"pane.rotate_split", "Rotate split", nil, .Local, {}},
	.Move_Pane_Tab_1 = {
		"pane.move_tab_1", "Move pane to tab 1", nil, .Local, {param = {family = .Tab, index = 0}},
	},
	.Move_Pane_Tab_2 = {
		"pane.move_tab_2", "Move pane to tab 2", nil, .Local, {param = {family = .Tab, index = 1}},
	},
	.Move_Pane_Tab_3 = {
		"pane.move_tab_3", "Move pane to tab 3", nil, .Local, {param = {family = .Tab, index = 2}},
	},
	.Move_Pane_Tab_4 = {
		"pane.move_tab_4", "Move pane to tab 4", nil, .Local, {param = {family = .Tab, index = 3}},
	},
	.Move_Pane_Tab_5 = {
		"pane.move_tab_5", "Move pane to tab 5", nil, .Local, {param = {family = .Tab, index = 4}},
	},
	.Move_Pane_Tab_6 = {
		"pane.move_tab_6", "Move pane to tab 6", nil, .Local, {param = {family = .Tab, index = 5}},
	},
	.Move_Pane_Tab_7 = {
		"pane.move_tab_7", "Move pane to tab 7", nil, .Local, {param = {family = .Tab, index = 6}},
	},
	.Move_Pane_Tab_8 = {
		"pane.move_tab_8", "Move pane to tab 8", nil, .Local, {param = {family = .Tab, index = 7}},
	},
	.Move_Pane_Tab_9 = {
		"pane.move_tab_9", "Move pane to tab 9", nil, .Local, {param = {family = .Tab, index = 8}},
	},
	.Move_Pane_New_Tab = {"pane.move_new_tab", "Move pane to new tab", nil, .Local, {}},
	.Move_Pane_New_Window = {"pane.move_new_window", "Move pane to new window", nil, .Local, {}},
	.Arrange_Panes = {"pane.arrange", "Arrange panes", nil, .Local, {}},
	.App_Lua_Types = {
		"app.lua_types", "Show Lua type definitions", nil, .Host, {hidden = true, control = .Unnamed},
	},
	.Settings_Lua_Path = {
		"settings.lua_path", "Show init.lua path", nil, .Host, {hidden = true, control = .Unnamed},
	},
	.Pane_Tab_Next = {
		"pane.tab_next", "Next tab in pane", {{.Page_Down, {.Control, .Alt}}}, .Local, {},
	},
	.Pane_Tab_Previous = {
		"pane.tab_previous", "Previous tab in pane", {{.Page_Up, {.Control, .Alt}}}, .Local, {},
	},
	.Pane_Tab_Move_Left = {
		"pane.tab_move_left", "Move tab left in pane", {{.Page_Up, {.Control, .Alt, .Shift}}}, .Local, {},
	},
	.Pane_Tab_Move_Right = {
		"pane.tab_move_right", "Move tab right in pane", {{.Page_Down, {.Control, .Alt, .Shift}}}, .Local, {},
	},
	.Pane_Tab_1 = {
		"pane.tab_select_1", "Select tab 1 in pane", nil, .Local, {param = {family = .Tab, index = 0}},
	},
	.Pane_Tab_2 = {
		"pane.tab_select_2", "Select tab 2 in pane", nil, .Local, {param = {family = .Tab, index = 1}},
	},
	.Pane_Tab_3 = {
		"pane.tab_select_3", "Select tab 3 in pane", nil, .Local, {param = {family = .Tab, index = 2}},
	},
	.Pane_Tab_4 = {
		"pane.tab_select_4", "Select tab 4 in pane", nil, .Local, {param = {family = .Tab, index = 3}},
	},
	.Pane_Tab_5 = {
		"pane.tab_select_5", "Select tab 5 in pane", nil, .Local, {param = {family = .Tab, index = 4}},
	},
	.Pane_Tab_6 = {
		"pane.tab_select_6", "Select tab 6 in pane", nil, .Local, {param = {family = .Tab, index = 5}},
	},
	.Pane_Tab_7 = {
		"pane.tab_select_7", "Select tab 7 in pane", nil, .Local, {param = {family = .Tab, index = 6}},
	},
	.Pane_Tab_8 = {
		"pane.tab_select_8", "Select tab 8 in pane", nil, .Local, {param = {family = .Tab, index = 7}},
	},
	.Pane_Tab_9 = {
		"pane.tab_select_9", "Select tab 9 in pane", nil, .Local, {param = {family = .Tab, index = 8}},
	},
	.Pane_Add_Tab = {"pane.add_tab", "Add tab to pane", nil, .Local, {}},
	.Pane_Stack_Left = {
		"pane.stack_left", "Add pane as a tab to the left", nil, .Local,
		{param = {family = .Toward, direction = .Left}},
	},
	.Pane_Stack_Right = {
		"pane.stack_right", "Add pane as a tab to the right", nil, .Local,
		{param = {family = .Toward, direction = .Right}},
	},
	.Pane_Stack_Up = {
		"pane.stack_up", "Add pane as a tab above", nil, .Local,
		{param = {family = .Toward, direction = .Up}},
	},
	.Pane_Stack_Down = {
		"pane.stack_down", "Add pane as a tab below", nil, .Local,
		{param = {family = .Toward, direction = .Down}},
	},
	.Pane_Group_Pane = {
		"pane.group_pane", "Group pane into tab area", nil, .Local, {keywords = "tab place wrap group"},
	},
	.Pane_Group_Split = {
		"pane.group_split", "Group split into tab area", nil, .Local, {keywords = "tab place wrap split group"},
	},
	.Pane_Ungroup = {
		"pane.ungroup", "Ungroup tab area", nil, .Local, {keywords = "tab place unwrap dissolve ungroup"},
	},
	.Pane_Promote_Tabs = {
		"pane.promote_tabs", "Promote tabs up", nil, .Local, {keywords = "tab place nested promote flatten"},
	},
	.Zoom_Area = {
		"pane.zoom_area", "Zoom tab area", nil, .Local, {keywords = "place group tab area zoom unzoom"},
	},
}

// What help says about a command beyond its usage and title: a summary, and the command's own help for
// arguments whose shared wording does not fit it.
@(private)
Command_Help :: struct {
	summary: string,
	notes:   []commands.Argument_Note,
}

@(private, rodata)
COMMAND_HELP := #partial [Action]Command_Help {
	.App_Select = {
		"Opens a filtered list and returns a prompt id immediately. The prompt.closed event reports the " +
		"original 1-based index, or cancelled when dismissed. Details must have one string per item.",
		nil,
	},
	.App_Input = {
		"Opens a single-line text dialog with the optional default selected and returns a prompt id " +
		"immediately. The prompt.closed event reports text (including empty text), or cancelled.",
		nil,
	},
	.App_View = {
		"Prints one JSON document describing all windows, workspaces, tab trees, floats and panes.",
		nil,
	},
	.Float_Set_Bounds = {"Sets the named float's clamped bounds without changing focus unless --focus.", nil},
	.Float_Raise = {
		"Raises the named float above every other float without changing focus unless --focus.",
		nil,
	},
	.Float_Lower = {
		"Lowers the named float beneath every other float without changing focus unless --focus.",
		nil,
	},
	.Float_Dock = {"Returns the named float to its tiled slot without changing focus unless --focus.", nil},
	.Float_Minimize = {"Minimizes the named float; its program keeps running.", nil},
	.Float_Restore = {"Restores the named float without changing focus unless --focus.", nil},
	.Pane_Move = {
		"Moves the named pane beside another pane in the same tab without changing focus unless --focus.",
		{{.Direction, {description = "the side of --beside on which the pane is placed"}}},
	},
	.Pane_Resize = {
		"Moves the pane's nearest border along the given direction by terminal cells.",
		{{.Direction, {description = "the direction in which the border moves"}}},
	},
	.Pane_Set_Ratio = {
		"Sets the pane's share of its parent split.",
		{{.Ratio, {description = "the named pane's share of its parent split"}}},
	},
	.New_Tab = {
		"Opens a tab in the pane's workspace running the profile's shell or a program and prints the new " +
		"pane's id; focus stays where it is unless --focus.",
		nil,
	},
	.Split = {
		"Runs a shell or program in a split, or above the tab with --float, and prints its pane id; " +
		"focus stays where it is unless --focus.",
		nil,
	},
	.New_Floating = {
		"Opens a shell float from the keyboard or palette. In scripts use pane.split --float.",
		nil,
	},
	.New_Workspace = {
		"Creates a workspace in the background whose tab runs the profile's shell or a program and prints " +
		"the new pane's id; --focus shows it in the pane's window.",
		{
			{.Name, {"names the new workspace", "a generated name", "--name Agents"}},
			{.Focus, {"shows the new workspace in the pane's window", "off (it stays in the background)", ""}},
		},
	},
	.Layout_Apply = {
		"Opens a tab of named panes from a JSON layout file or --layout document and prints their ids " +
		"in tree order, then floats; nothing opens when the layout is wrong.",
		nil,
	},
	.Open_Markdown = {
		"Shows a Markdown file beside the pane and updates it when the file changes.",
		{
			{
				.Direction,
				{default = commands.DIRECTION_AUTO_HELP + ", or a float when pane.markdown_floating is on"},
			},
		},
	},
	.Edit_Markdown = {
		"Edits the focused Markdown pane's file in place, every line but the caret's shown rendered; edits " +
		"save a moment after typing stops. Run again to read it.",
		nil,
	},
	.Open_Markdown_Default_App = {
		"Opens the focused Markdown pane's file in the program Windows opens Markdown files with.",
		nil,
	},
	.Open_Web = {
		"Opens a new embedded web pane beside the pane; with an address it loads it (https is assumed when no " +
		"scheme is given), else the URL bar is ready for one.",
		{
			{
				.Text,
				{
					description = "the web address, local file URL, or absolute Windows path to open",
					default = "a blank pane",
					example = "example.com",
				},
			},
			{.Direction, {default = commands.DIRECTION_AUTO_HELP + ", or a float when pane.web_floating is on"}},
		},
	},
	.Toggle_Web_Navigator = {
		"Shows or hides the URL navigator bar below the focused web pane's header.",
		nil,
	},
	.Open_Neovim = {
		"Opens Neovim, drawn by AIODev rather than in a terminal, with your own config, in a new pane beside the " +
		"pane. Run by aio in a shell pane, it opens in that pane instead, over the shell, which shows again when " +
		"Neovim quits; --direction, --ratio or --float still open it beside the pane or floating. With a file " +
		"it edits that file; with a folder it opens and works in that folder, as nvim . does; otherwise it " +
		"starts in the pane's folder.",
		{
			{
				.File,
				{description = "the file or folder to open", default = "an empty buffer", example = "."},
			},
		},
	},
	.Swap_Pane_Neovim = {
		"Shows Neovim in the focused pane in place of what it shows, as the pane menu's Neovim does. A shell " +
		"keeps running behind it and shows again when Neovim quits; Neovim starts in the pane's folder.",
		nil,
	},
	.Toggle_Neovim_Markdown = {
		"Toggles AIODev's rich Markdown renderer on or off for the focused Neovim window, equivalent to " +
		":AioMarkdownToggle.",
		nil,
	},
	.Agent_Changes = {
		"Opens Agent changes beside the focused pane, for that pane's agent. Each run opens another pane.",
		nil,
	},
	.Git_Gui = {
		"Opens AIODev's Git view (Neogit Reborn) beside the focused pane, with staged/unstaged status, " +
		"commit, branch, worktree and stash controls paired with Neovim diffs and agent session scoping.",
		nil,
	},
	.Toggle_Git_View = {
		"Toggles the Neogit Reborn Git sidebar on or off for the focused Agent changes pane.",
		nil,
	},
	.Toggle_Changes_Filters = {
		"Turns every saved filter in the focused Agent changes pane's filter off while any is on, else every " +
		"one on, as a right press on its filter button does.",
		nil,
	},
	.Install_Turn_Hooks = {
		"Adds AIODev's turn hooks to Claude Code, Codex and Antigravity so Agent changes knows exactly when " +
			"turns start and which files agent tools edit.",
		nil,
	},
	.Pane_Send = {
		"Types text into the pane's program as a person at the keyboard would.",
		{{.Text, {description = "the text to type", example = `"git status"`}}},
	},
	.Pane_Send_Keys = {
		"Sends each chord through the pane's negotiated keyboard protocol. Invalid chords send nothing.",
		nil,
	},
	.Pane_Process = {
		"Reports the pane's current program, its executable path and directory when available, and its " +
		"ancestors from nearest parent back to the pane's shell.",
		nil,
	},
	.App_Notify = {
		"Shows an Info notice; with no visible window, also uses the notification preferences for done programs.",
		nil,
	},
	.Clipboard_Read = {"Returns the clipboard's text.", nil},
	.Clipboard_Write = {"Replaces the clipboard's text; empty text clears it.", nil},
	.Settings_Get = {
		"Returns a current schema setting in its settings.ini form, including quotes around strings.",
		{{.Name, {"the schema setting's key", "none (required)", "--name font.size"}}},
	},
	.Settings_Set = {
		"Validates, saves and applies a setting exactly as the Settings page does. String values are " +
		"given without settings.ini's surrounding quotes.",
		{{.Name, {"the schema setting's key", "none (required)", "--name font.size"}}},
	},
	.Pane_Read = {
		"Prints the pane's visible text; --scrollback adds the history above it and --unwrap joins rows the " +
		"terminal wrapped.",
		nil,
	},
	.Pane_List = {
		"Prints a header row, then a tab-separated line per pane: id, focused, workspace, tab, status, " +
		"process, title, directory, pid, tab name and grid; empty fields print as -; --json adds each " +
		"pane's rect.",
		nil,
	},
	.Pane_Status = {
		"Prints the pane's line as pane.list does, without the header; a recently closed pane reports how " +
		"it ended.",
		nil,
	},
	.Tab_List = {"Prints a header row, then a line per tab in every workspace.", nil},
	.Workspace_List = {
		"Prints a header row, then a line per workspace with its window state, tab count and focus.",
		nil,
	},
	.App_Version = {"Prints AIODev's build; aio version shows it beside aio's own.", nil},
	.App_Events = {
		"Streams application events on this control connection until it closes; aio events subscribes.",
		{{.Text, {"space-separated event names", "all events", "pane.focused pane.exited"}}},
	},
	.Settings_Check_Lua = {
		"Loads a Lua config file without running any command and prints its path, how many actions, keys " +
		"and modes it declares, and each problem as file:line: message; fails when there is a problem.",
		{{.File, {"the Lua file to check", "init.lua beside settings.ini", "init.lua"}}},
	},
	.Pane_Focus = {"Focuses the pane and brings its window forward.", nil},
	.Rename_Pane = {
		"Names the pane; without text it opens the rename box on the pane.",
		{
			{
				.Text,
				{
					"the pane's new name (an empty name returns it to its program's title)",
					"none (opens the rename box)",
					"build",
				},
			},
		},
	},
	.Rename_Tab = {
		"Names the pane's tab; without text it opens the rename box.",
		{
			{
				.Text,
				{
					"the tab's new name (an empty name returns it to its pane's title)",
					"none (opens the rename box)",
					"Build",
				},
			},
		},
	},
	.Rename_Workspace = {
		"Renames the pane's workspace, or the one --workspace names; without a name it opens the pane's " +
		"workspace's name field, so --workspace needs a name.",
		{
			{.Text, {"the workspace's new name", "none (opens the name field; required with --workspace)", "Agents"}},
			{.Workspace, {default = "the pane's workspace"}},
		},
	},
	.Change_Workspace = {"Shows the workspace --workspace names in the pane's window.", nil},
	.Move_Pane_Workspace = {"Moves the pane to the workspace --workspace names.", nil},
	.Move_Tab_Workspace = {"Moves the pane's tab to the workspace --workspace names.", nil},
	.App_Commands = {
		"Lists every command, or describes one; aio commands and aio help ask it.",
		{{.Text, {"a command to describe", "none (lists every command)", "pane.split"}}},
	},
	.Mode_Enter = {
		"Enters a declared key mode in this window; the most recently entered mode handles keys first.",
		{{.Name, {"the declared key mode", "required", "--name resize"}}},
	},
	.Mode_Exit = {"Leaves the most recently entered key mode in this window.", nil},
	.Mode_Exit_All = {"Leaves every key mode and cancels the pending key sequence in this window.", nil},
	.App_Lua_Types = {
		"Prints the aio API's LuaCATS definitions for lua-language-server: the built-in commands, events " +
		"and replies, and the actions init.lua declares; aio types writes them beside init.lua.",
		nil,
	},
	.Settings_Lua_Path = {
		"Prints the absolute path of the init.lua AIODev loads, beside settings.ini, whether or not the " +
		"file exists; aio types and aio config check ask it for the folder.",
		nil,
	},
	.Pane_Tab_Next = {
		"Shows the next pane sharing the focused pane's place as a tab, wrapping to the first; a pane alone " +
		"stays.",
		nil,
	},
	.Pane_Tab_Previous = {
		"Shows the previous pane sharing the focused pane's place as a tab, wrapping to the last; a pane " +
		"alone stays.",
		nil,
	},
	.Pane_Tab_Move_Left = {"Moves the focused pane's tab one place toward the start of its place's tabs.", nil},
	.Pane_Tab_Move_Right = {"Moves the focused pane's tab one place toward the end of its place's tabs.", nil},
	.Pane_Tab_1 = {PANE_TAB_SELECT_HELP, nil},
	.Pane_Tab_2 = {PANE_TAB_SELECT_HELP, nil},
	.Pane_Tab_3 = {PANE_TAB_SELECT_HELP, nil},
	.Pane_Tab_4 = {PANE_TAB_SELECT_HELP, nil},
	.Pane_Tab_5 = {PANE_TAB_SELECT_HELP, nil},
	.Pane_Tab_6 = {PANE_TAB_SELECT_HELP, nil},
	.Pane_Tab_7 = {PANE_TAB_SELECT_HELP, nil},
	.Pane_Tab_8 = {PANE_TAB_SELECT_HELP, nil},
	.Pane_Tab_9 = {PANE_TAB_SELECT_HELP, nil},
	.Pane_Add_Tab = {
		"Opens a shell as a new tab in the focused pane's place, after the tab it shows, in the directory " +
		"a split would start in.",
		nil,
	},
	.Pane_Stack_Left = {PANE_STACK_HELP, nil},
	.Pane_Stack_Right = {PANE_STACK_HELP, nil},
	.Pane_Stack_Up = {PANE_STACK_HELP, nil},
	.Pane_Stack_Down = {PANE_STACK_HELP, nil},
}

@(private)
PANE_TAB_SELECT_HELP ::
	"Shows the tab at that position, from 1, among the panes sharing the focused pane's place."

@(private)
PANE_STACK_HELP ::
	"Moves the focused pane into the place Focus finds that way in this window, as its last tab, and " +
	"keeps focus on it."

// The layout command's own help: its file description takes the limits its parser enforces.
@(private, require_results)
layout_apply_notes :: proc() -> []commands.Argument_Note {
	notes := make([]commands.Argument_Note, 2, context.temp_allocator)
	notes[0] = {
		.File,
		{
			fmt.tprintf(
				"the JSON layout: tab, cwd and either columns or a root split tree, plus optional floats; " +
				"panes take name, command (an argument array), cwd and profile; at most %s and %d panes; " +
				"a relative path is from aio's working directory",
				commands.limit_text(commands.LAYOUT_FILE_SIZE_MAX),
				commands.LAYOUT_PANES_MAX,
			),
			"none (give a file or --layout)",
			"review.json",
		},
	}
	notes[1] = {.Focus, {description = "shows the new tab and focuses its first pane"}}
	return notes
}

@(private, require_results)
action_help :: proc(action: Action) -> Command_Help {
	help := COMMAND_HELP[action]
	if action == .Layout_Apply {help.notes = layout_apply_notes()}
	return help
}

@(require_results)
register_actions :: proc(registry: ^commands.Registry) -> commands.Error {
	@(static, rodata)
	descriptors := ACTIONS
	for descriptor, action in descriptors {
		help := action_help(action)
		command := commands.Command {
			id        = commands.Command_Id(action),
			name      = descriptor.name,
			title     = descriptor.title,
			shortcuts = {descriptor.shortcuts, len(descriptor.shortcuts)},
			arguments = descriptor.spec.accepted,
			required  = descriptor.spec.required,
			hidden    = descriptor.spec.hidden,
			keywords  = descriptor.spec.keywords,
			summary   = help.summary,
			notes     = help.notes,
		}
		if err := commands.register(registry, command); err != .None {return err}
	}
	return .None
}

@(require_results)
profile_action :: proc(index: int) -> (Action, bool) {
	@(static, rodata)
	descriptors := ACTIONS
	for descriptor, action in descriptors {
		param := descriptor.spec.param
		if param.family == .Profile && param.index == index {return action, true}
	}
	return {}, false
}

// The label of the first shortcut that runs `action` now, written to out (SHORTCUT_TEXT_CAP bytes);
// empty when none does. Menus and hints show this rather than a default that rebinding can change.
@(require_results)
action_shortcut_text :: proc(app: ^App, action: Action, out: []u8) -> string {
	return commands.active_shortcut_text(commands.find(&app.registry, commands.Command_Id(action)), out)
}

shortcut_action :: proc(app: ^App, e: input.Key_Event) -> (Action, bool) {
	if command := commands.find_by_key(&app.registry, e.key, e.modifiers, e.unshifted);
	   command != nil {
		return action_builtin(command.id)
	}
	return {}, false
}

// The first runtime command id; every id below it is the built-in Action of that index.
RUNTIME_COMMAND_FIRST :: commands.Command_Id(len(Action))

// Built-in ids are the descriptor indices; runtime ids must never index the Action tables.
@(require_results)
action_builtin :: proc(id: commands.Command_Id) -> (Action, bool) {
	if id >= RUNTIME_COMMAND_FIRST {return {}, false}
	return Action(id), true
}

Command_Origin :: enum u8 {
	Key, Palette, Menu, Button, Cli, Script, Config,
}

// The wire spelling of each origin, as `--origin` takes it.
COMMAND_ORIGIN_WORDS :: [Command_Origin]string {
	.Key     = "key",
	.Palette = "palette",
	.Menu    = "menu",
	.Button  = "button",
	.Cli     = "cli",
	.Script  = "script",
	.Config  = "config",
}

// A window's own keys, palette, menus and buttons act on its focus. Tab commands act on `tab`, or the
// selected tab when none is named; a tab menu names the tab it opened on.
Window_Context :: struct {
	window: ^Window,
	tab:    Maybe(int),
	origin: Command_Origin,
}

// A control request names its pane in the invocation; empty means `caller`, the pane the request came
// from (D-046). Pipe requests carry origin .Cli unless they name another.
Control_Request :: struct {
	caller: u32,
	origin: Command_Origin,
}

Command_Context :: union #no_nil {
	Window_Context,
	Control_Request,
}

run_action :: proc(app: ^App, w: ^Window, action: Action, origin := Command_Origin.Key) {
	run_window_command(app, w, commands.Command_Id(action), origin)
}

@(private)
run_window_command :: proc(app: ^App, w: ^Window, id: commands.Command_Id, origin: Command_Origin) {
	invocation := commands.invocation(id, focus = true)
	_ = command_execute(app, Window_Context{window = w, origin = origin}, invocation)
}

// The window that runs a command w was asked to run, or nil when it must not run: a held drag that
// cannot be cancelled keeps it, and a linked window passes tab and workspace commands to the window
// showing its tab and refuses ones that would take its pane out of that tab.
@(private)
command_window :: proc(app: ^App, w: ^Window, action: Action) -> ^Window {
	@(static, rodata)
	descriptors := ACTIONS
	if drag_held(w) && !gesture_cancel(app, w) {return nil}
	if window_linked(w) {
		switch descriptors[action].route {
		case .Local:
			pane_link_reconcile(app, w)
		case .Host:
			host := pane_link_acting_window(app, w)
			return host != w ? command_window(app, host, action) : nil
		case .Refuse:
			notify(app, .Info, "Return this pane to its tab first.")
			return nil
		}
	}
	w.dirty = true
	return w
}

// The page scrolling commands for the panes that have no session: whole pages (negative toward the top)
// of the focused Markdown document or Agent changes diff, so every pane that scrolls answers the
// terminal's page keys.
@(private = "file")
pane_scroll_pages :: proc(app: ^App, w: ^Window, pages: f64) {
	if markdown_focused(app, w) != nil {
		markdown_page(app, w, pages)
	} else if pane := changes_focused(app, w); pane != nil {
		if shown, found := changes_pane_rect(w, pane.id); found {changes_page(app, w, pane, shown, pages)}
	}
}

// Availability is command policy; each surface decides how an unavailable action is presented, and a key
// bound to one goes on to the focused pane. Copy needs something to copy: the find query's keyboard, or a
// selection in the focused terminal or document. Restart Stopped Pane needs a focused session that is not
// running, and leaves Enter to a find bar that has the keyboard.
action_available :: proc(app: ^App, w: ^Window, action: Action) -> bool {
	#partial switch action {
	case .Copy:
		if ui.find_has_keyboard(&w.find) {return true}
		content, entry, focused := focused_content_session(app, w)
		if !focused {return false}
		switch content.kind {
		case .Terminal:
			return entry != nil && term.has_selection(entry.session)
		case .Markdown:
			return markdown_selected(app, w) != ""
		case .Settings, .Changes, .Web, .Neovim:
			return false
		}
		return false
	case .Restart_Pane:
		if ui.find_has_keyboard(&w.find) {return false}
		content, entry, focused := focused_content_session(app, w)
		if !focused {return false}
		switch content.kind {
		case .Terminal:
			return entry != nil && entry.status != .Running
		case .Settings, .Markdown, .Changes, .Web, .Neovim:
			return false
		}
		return false
	case .Edit_Markdown, .Open_Markdown_Default_App:
		return markdown_focused(app, w) != nil
	case .Toggle_Changes_Filters:
		pane := changes_focused(app, w)
		return pane != nil && len(pane.filter_tokens) > 0
	case .Toggle_Git_View:
		return changes_focused(app, w) != nil
	case .Open_Neovim, .Swap_Pane_Neovim, .Toggle_Neovim_Markdown:
		return neovim_installed(app)
	}
	return true
}

@(require_results)
command_available :: proc(app: ^App, w: ^Window, id: commands.Command_Id) -> bool {
	action, builtin := action_builtin(id)
	return !builtin || w == nil || action_available(app, w, action)
}

// Runs one command for every interface, so it behaves the same from each (WORK-038). A window context
// acts on that window's focus and reports failures as notices; its outcome carries nothing. A control
// request names its pane, which the command's Control_Form decides how to reach.
@(require_results)
command_execute :: proc(app: ^App, ctx: Command_Context, invocation: commands.Invocation) -> Outcome {
	@(static, rodata)
	descriptors := ACTIONS
	invocation := invocation
	// The Action enum decides what is built in; only runtime commands live solely in the registry.
	action, builtin := action_builtin(invocation.id)
	if !builtin {
		command := commands.find(&app.registry, invocation.id)
		if command == nil {return outcome_failure(.Usage, "unknown command; use aio commands")}
		if app.runtime_runner == nil {
			return outcome_failure(.Failed, fmt.tprintf("no script defines %s", command.name))
		}
		return app.runtime_runner(app, ctx, invocation)
	}
	w: ^Window
	tab: Maybe(int)
	// The pane a control request names, for commands that act on it where it is.
	target: Maybe(Pane_Target)
	named_workspace: ^Workspace
	switch c in ctx {
	case Window_Context:
		w = command_window(app, c.window, action)
		if w == nil {return {}}
		if descriptors[action].spec.hidden {return command_hidden_from_window(app, w, c.origin, invocation, action)}
		if w == c.window {tab = c.tab}
	case Control_Request:
		if commands.find(&app.registry, invocation.id) == nil {
			return outcome_failure(.Usage, "unknown command; use aio commands")
		}
		// Resolved before any pane takes focus, so a missing or ambiguous workspace changes nothing.
		if .Workspace in invocation.given {
			failure: Outcome
			named_workspace, failure = workspace_target_resolve(app, invocation.workspace)
			if named_workspace == nil {return failure}
		}
		switch descriptors[action].spec.control {
		case .Focus:
			named, failure := pane_target_resolve(app, invocation.pane, c.caller)
			if failure.status != .Ok {return failure}
			w, failure = control_focus(app, named, action)
			if w == nil {return failure}
		case .Pane:
			named, failure := pane_target_resolve(app, invocation.pane, c.caller)
			if failure.status != .Ok {return failure}
			target = named
		case .Unnamed:
		}
	}
	if failure := invocation_files_read(&invocation); failure.status != .Ok {return failure}
	param := descriptors[action].spec.param
	entry: ^Session_Entry
	tab_index := -1
	if w != nil {
		entry = focused_session(app, w)
		if w.workspace != nil {tab_index = tab.? or_else w.workspace.selected}
	}
	switch action {
	case .Mode_Enter, .Mode_Exit, .Mode_Exit_All:
		return key_mode_command(app, w, action, invocation)
	case .App_Commands:
		return command_catalogue(app, invocation.text)
	case .App_Version:
		return version_outcome()
	case .App_Events:
		return outcome_failure(.Usage, "app.events requires a streaming control connection; use aio events")
	case .App_Select:
		return script_prompt_select(app, ctx, invocation)
	case .App_Input:
		return script_prompt_input(app, ctx, invocation)
	case .Settings_Check_Lua:
		return lua_check(app, invocation.file)
	case .Pane_List:
		return {payload = Outcome_Panes(pane_reports(app, nil))}
	case .Tab_List:
		return {payload = Outcome_Tabs(tab_reports(app))}
	case .Workspace_List:
		return {payload = Outcome_Workspaces(workspace_reports(app))}
	case .Pane_Status:
		return control_pane_status(app, ctx.(Control_Request), invocation)
	case .Pane_Read:
		named := target.?
		return pane_read(named.pane.session, invocation)
	case .Pane_Send:
		named := target.?
		return pane_send(named.pane.session, invocation.text, invocation.enter)
	case .Pane_Send_Keys:
		named := target.?
		return control_pane_send_keys(named.pane.session, invocation.keys)
	case .Pane_Process:
		named := target.?
		return control_pane_process(app, named.pane.session)
	case .App_Notify:
		control_app_notify(app, invocation.title, invocation.text)
		return {}
	case .Clipboard_Read:
		text, ok := platform.clipboard_get_text(&app.platform, context.temp_allocator)
		if !ok {return outcome_failure(.Failed, "could not read the clipboard")}
		return {payload = Outcome_Text(text)}
	case .Clipboard_Write:
		if !clipboard_write(app, invocation.text) {
			return outcome_failure(.Failed, "could not write the clipboard")
		}
		return {}
	case .Settings_Get, .Settings_Set:
		return control_settings_value(app, invocation, action == .Settings_Set)
	case .Pane_Focus:
		return control_pane_focus(app, target.?)
	case .Close_Pane:
		if t, named := target.?; named {
			pane_close_at(app, t.workspace, t.pane.tab, t.pane.node)
			return {}
		}
		pane_close(app, w)
	case .New_Tab:
		if t, named := target.?; named {
			return control_tab_new(app, window_for_workspace(app, t.workspace), t.workspace, invocation)
		}
		tab_new(app, w)
	case .Split:
		if t, named := target.?; named {
			return control_split(app, window_for_workspace(app, t.workspace), t, invocation)
		}
		if .Float in invocation.given {floating_new(app, pane_link_acting_window(app, w)); break}
		pane_split(app, w, commands.given_direction(invocation), invocation.ratio, invocation.focus)
	case .Open_Markdown:
		if t, named := target.?; named {
			return control_markdown_open(app, window_for_workspace(app, t.workspace), t, invocation)
		}
		markdown_open_picker(app, w)
	case .Edit_Markdown:
		markdown_edit_toggle(app, w)
	case .Open_Markdown_Default_App:
		markdown_open_external(app, w)
	case .Open_Web:
		if t, named := target.?; named {
			return control_web_open(app, window_for_workspace(app, t.workspace), t, invocation)
		}
		web_open_blank(app, w)
	case .Toggle_Web_Navigator:
		web_toggle_navigator(app, w)
	case .Open_Neovim:
		if !neovim_installed(app) {return outcome_failure(.Failed, NEOVIM_MISSING)}
		if t, named := target.?; named {
			request, _ := ctx.(Control_Request)
			return control_neovim_open(app, window_for_workspace(app, t.workspace), t, invocation, request.caller)
		}
		neovim_open_focused(app, w)
	case .Swap_Pane_Neovim:
		if !neovim_installed(app) {return outcome_failure(.Failed, NEOVIM_MISSING)}
		content, shown := window_focused_content(w)
		if !shown || content.kind == .Neovim || !pane_content_menu_available(content.kind) {return {}}
		directory := neovim_focused_directory(app, w)
		pane_content_menu_choose(app, w, Profile_Menu_Swap_Pane{content}, .Neovim, directory)
	case .Toggle_Neovim_Markdown:
		if !neovim_installed(app) {return outcome_failure(.Failed, NEOVIM_MISSING)}
		neovim_markdown_toggle_command(app, w)
	case .Agent_Changes:
		changes_open(app, w, .Float in invocation.given ? .Float : .Split_Auto)
	case .Git_Gui:
		changes_git_open(app, w, .Float in invocation.given ? .Float : .Split_Auto)
	case .Toggle_Git_View:
		pane := changes_focused(app, w)
		if pane == nil {return outcome_failure(.Failed, "the focused pane is not Agent changes")}
		changes_git_toggle(app, w, pane)
	case .Toggle_Changes_Filters:
		pane := changes_focused(app, w)
		if pane == nil {return outcome_failure(.Failed, "the focused pane is not Agent changes")}
		if !changes_filter_toggle_all(app, w, pane) {
			return outcome_failure(.Failed, "the filter has no saved filters to turn on or off")
		}
	case .New_Floating:
		floating_new(app, w)
	case .Layout_Apply:
		t := target.?
		return control_layout_apply(app, window_for_workspace(app, t.workspace), t.workspace, invocation)
	case .App_View:
		return control_view(app)
	case .App_Lua_Types:
		return {payload = Outcome_Text(lua_types_text(app, true, context.temp_allocator))}
	case .Settings_Lua_Path:
		return lua_path(app)
	case .Float_Set_Bounds, .Float_Raise, .Float_Lower, .Float_Dock, .Float_Minimize, .Float_Restore:
		return control_float_change(app, target.?, invocation, action)
	case .Pane_Move, .Pane_Resize, .Pane_Set_Ratio:
		return control_pane_layout_change(app, target.?, invocation, action)
	case .Rename_Pane:
		if t, named := target.?; named {
			if .Text in invocation.given {return control_rename(app, t, invocation.text)}
			failure: Outcome
			w, failure = control_focus(app, t, action)
			if w == nil {return failure}
		}
		if pane := focused_session(app, w); pane != nil {rename_open(app, w, Rename_Pane_Target{pane.id})}
	case .Minimize_Floating:
		if t, named := target.?; named {
			shown, failure := control_show(app, t)
			if shown == nil {return failure}
			// Naming a minimized float restores it, as focusing it does.
			if floating, ok := layout.float_of(window_tree(shown), t.pane.node); ok && floating.minimized {
				pane_focus(app, shown, t.pane.node)
				layout_state_touch(app)
				return {}
			}
			w, failure = control_focus(app, t, action)
			if w == nil {return failure}
		}
		floating_minimize_toggle(app, w)
	case .Linked_Window:
		if tree := window_tree(w); layout.is_floating(tree, tree.focus) {
			notify(app, .Info, "Dock the float before moving its pane to a linked window.")
			return {}
		}
		pane_link_toggle(app, w)
	case .Float_Pane:
		floating_toggle(app, w)
	case .Minimize_All_Floating:
		floating_minimize_all_toggle(app, w)
	case .Show_Links:
		document_menu_open_focused(app, w)
	case .Show_Commands:
		command_menu_open_focused(app, w)
	case .Show_Build_Info:
		show_build_info(app)
	case .Install_Agent_Hooks:
		agent_hooks_install(app)
	case .Install_Turn_Hooks:
		agent_turn_hooks_install(app)
		changes_hooks_refresh(app)
	case .Remote_Copy_Tailscale:
		remote_copy_tailscale_command(app)
	case .Remote_Copy_Token:
		remote_copy_pairing_token(app)
	case .Remote_Rotate_Token:
		remote_rotate_pairing_token(app)
	case .Update:
		app_update_start(app)
	case .Command_Palette:
		if palette_active(app, w) {
			palette_close(app, w)
			return {}
		}
		palette_open(app, w)
	case .Palette_Tabs, .Palette_Panes, .Palette_Workspaces, .Palette_Settings, .Palette_Commands:
		if palette_active(app, w) {
			views.palette_set_mode(&app.palette, &app.registry, param.mode)
			return {}
		}
		palette_open_mode(app, w, param.mode)
	case .Copy:
		if ui.find_has_keyboard(&w.find) {
			clipboard_copy(app, ui.field_selected_text(&w.find.query))
			break
		}
		content, focused := window_focused_content(w)
		if !focused {break}
		switch content.kind {
		case .Terminal:
			if entry != nil {copy_selection(app, entry, true)}
		case .Markdown:
			markdown_copy(app, w)
		case .Settings, .Changes, .Web, .Neovim:
		}
	case .Paste:
		if ui.find_has_keyboard(&w.find) {
			find_paste(app, w)
			break
		}
		content, focused := window_focused_content(w)
		if !focused {break}
		switch content.kind {
		case .Terminal:
			if entry != nil {paste_clipboard(app, w, entry)}
		case .Neovim:
			neovim_paste(app, w)
		case .Settings, .Markdown, .Changes, .Web:
		}
	case .Select_All:
		content, focused := window_focused_content(w)
		if !focused {break}
		switch content.kind {
		case .Terminal:
			if entry != nil {term.select_all(entry.session)}
		case .Markdown:
			markdown_select_all(app, w)
		case .Settings, .Changes, .Web, .Neovim:
		}
	case .Find:
		find := find_target(app, w)
		if find == nil {return {}}
		leader_cancel(w)
		pane_header_cancel(w)
		find_toggle(app, w, find)
	case .Clear_Scrollback:
		content, focused := window_focused_content(w)
		if !focused {break}
		switch content.kind {
		case .Terminal:
			if entry != nil {term.clear_scrollback(entry.session)}
		case .Settings, .Markdown, .Changes, .Web, .Neovim:
		}
	case .Scroll_Page_Up, .Scroll_Page_Down:
		content, focused := window_focused_content(w)
		if !focused {break}
		up := action == .Scroll_Page_Up
		switch content.kind {
		case .Terminal:
			if entry != nil {
				page := max(1, int(term.geometry(entry.session).rows) - 1)
				term.scroll_viewport(entry.session, up ? -page : page)
			}
		case .Markdown, .Changes:
			pane_scroll_pages(app, w, up ? -1 : 1)
		case .Settings, .Web, .Neovim:
		}
	case .Scroll_Partial_Up, .Scroll_Partial_Down:
		content, focused := window_focused_content(w)
		if !focused {break}
		down := action == .Scroll_Partial_Down
		switch content.kind {
		case .Terminal:
			if entry != nil {
				rows := f64(term.geometry(entry.session).rows) * app.settings.terminal.scroll_page_length
				page := max(1, int(rows + 0.5))
				term.scroll_viewport(entry.session, down ? page : -page)
			}
		case .Markdown, .Changes:
			length := app.settings.terminal.scroll_page_length
			pane_scroll_pages(app, w, down ? length : -length)
		case .Settings, .Web, .Neovim:
		}
	// A focused web pane zooms its page instead, as a browser would.
	case .Font_Size_Increase:
		if w != nil && web_zoom_focused(app, w, 1) {break}
		set_font_points(app, app.font_points + 1)
	case .Font_Size_Decrease:
		if w != nil && web_zoom_focused(app, w, -1) {break}
		set_font_points(app, app.font_points - 1)
	case .Font_Size_Reset:
		if w != nil && web_zoom_focused(app, w, 0) {break}
		set_font_points(app, f32(app.settings.font.size))
	case .Open_Settings:
		if !platform.open_path(app.settings_path) {
			notify(app, .Error, fmt.tprintf("Could not open %s.", app.settings_path))
		}
	case .Settings_UI:
		pane_header_cancel(w)
		shown := editor_open(app, w, .Float in invocation.given)
		if shown == nil && .Float in invocation.given {
			return outcome_failure(.Failed, "could not open Settings in a float")
		}
	case .Change_Shortcut:
		settings_reveal(app, w, {section = .Shortcuts})
	case .Reload_Settings:
		reload_settings(app)
	case .Customize_Colors:
		settings_reveal(app, w, {section = .Colors})
	case .Rename_Tab:
		if t, named := target.?; named {
			if .Text in invocation.given {
				if !tab_name_set(app, t.workspace, t.workspace.tabs[t.pane.tab], invocation.text) {
					return outcome_failure(.Failed, "could not rename the tab")
				}
				return {}
			}
			failure: Outcome
			w, failure = control_focus(app, t, action)
			if w == nil {return failure}
			tab_index = w.workspace.selected
		}
		if tab_index >= 0 && tab_index < len(w.workspace.tabs) {
			rename_open(app, w, Rename_Tab_Target{w.workspace.id, w.workspace.tabs[tab_index].id})
		}
	case .Change_Pane_Shell:
		// A Neovim pane can have its shell behind it, which the menu's profile of that shell shows again.
		focus := window_tree(w).focus
		for pane in w.panes {
			if pane.node != focus || !pane_has_shell(pane.content.kind) {
				continue
			}
			profile_menu_open_pane(app, w, pane)
			break
		}
	case .Duplicate_Tab:
		tab_duplicate(app, w, tab_index)
	case .Move_Pane_Workspace, .Move_Tab_Workspace:
		whole_tab := action == .Move_Tab_Workspace
		if named_workspace != nil {
			return control_workspace_move(app, w, whole_tab, tab_index, named_workspace)
		}
		workspace_move_open(app, w, whole_tab, tab_index)
	case .Move_Pane_New_Workspace, .Move_Tab_New_Workspace:
		workspace_move_new(app, w, action == .Move_Tab_New_Workspace, tab_index)
	case .Move_Tab_Left, .Move_Tab_Right:
		tab_move_step(app, w, tab_index, action == .Move_Tab_Right ? 1 : -1)
	case .Move_Tab_Start, .Move_Tab_End:
		tab_move_marked(app, w, action == .Move_Tab_End)
	case .Close_Other_Tabs, .Close_Right_Tabs:
		tab_close_subset(app, w, action == .Close_Right_Tabs, tab_index)
	case .Close_Tab:
		tab_close_request(app, w, tab_index)
	case .New_Tab_Group, .Add_Tab_To_Group, .Remove_Tab_From_Group, .Rename_Tab_Group, .Tab_Group_Color,
	     .Fold_Tab_Group, .Ungroup_Tabs, .Close_Tab_Group, .New_Tab_In_Group, .Move_Tab_Group_Workspace:
		return tab_group_command(app, w, action, tab_index, invocation, named_workspace)
	case .Tab_Settings:
		settings_reveal(app, w, {key = "interface.confirm", search = .Clear})
	case .Restart_Shell:
		if entry != nil {
			session_restart(app, entry)
		}
	case .Restart_Pane:
		if entry != nil && action_available(app, w, .Restart_Pane) {session_restart(app, entry)}
	case .Tab_Context_Menu:
		tab_menu_open_at(app, w, tab_index)
	case .Hide_To_Tray:
		hide_to_tray(app, w)
	case .Quit:
		app_quit_request(app, false)
	case .Restart:
		app_quit_request(app, true)
	case .Profile_1, .Profile_2, .Profile_3, .Profile_4, .Profile_5, .Profile_6, .Profile_7, .Profile_8,
	     .Profile_9:
		tab_new_profile(app, w, param.index)
	case .New_Workspace:
		if t, named := target.?; named {
			return control_workspace_new(app, window_for_workspace(app, t.workspace), invocation)
		}
		workspace_new(app, w, false)
	case .Change_Workspace:
		if named_workspace != nil {
			if workspace_select(app, w, named_workspace) {return {}}
			return outcome_failure(.Failed, "could not show the workspace")
		}
		workspace_picker_open(app, w)
	case .Next_Workspace:
		workspace_select_step(app, w, 1)
	case .Previous_Workspace:
		workspace_select_step(app, w, -1)
	case .Rename_Workspace:
		if t, named := target.?; named {
			if .Text in invocation.given {
				subject := named_workspace != nil ? named_workspace : t.workspace
				return control_workspace_rename(app, subject, invocation.text)
			}
			if named_workspace != nil {return outcome_failure(.Usage, "supply the workspace's new name")}
			failure: Outcome
			w, failure = control_focus(app, t, action)
			if w == nil {return failure}
		}
		workspace_name_begin(app, w)
	case .Delete_Workspace:
		workspace_delete_request(app, w, w.workspace)
	case .Change_Workspace_Icon:
		workspace_icon_open(app, w)
	case .Workspace_1, .Workspace_2, .Workspace_3, .Workspace_4, .Workspace_5, .Workspace_6,
	     .Workspace_7, .Workspace_8, .Workspace_9:
		workspace_select_index(app, w, param.index)
	case .New_Window:
		workspace_new(app, w, true)
	case .Reopen_Closed:
		closed_reopen(app, w)
	case .Next_Tab:
		tab_show(app, w, tab_shown_step(w.workspace, w.workspace.selected, 1))
	case .Previous_Tab:
		tab_show(app, w, tab_shown_step(w.workspace, w.workspace.selected, -1))
	case .Tab_1, .Tab_2, .Tab_3, .Tab_4, .Tab_5, .Tab_6, .Tab_7, .Tab_8, .Tab_9:
		if param.index < len(w.workspace.tabs) {tab_show(app, w, param.index)}
	case .Pane_Tab_Next, .Pane_Tab_Previous:
		_ = pane_tab_step(app, w, action == .Pane_Tab_Next ? 1 : -1)
	case .Pane_Tab_Move_Left, .Pane_Tab_Move_Right:
		_ = pane_tab_move(app, w, action == .Pane_Tab_Move_Right ? 1 : -1)
	case .Pane_Tab_1, .Pane_Tab_2, .Pane_Tab_3, .Pane_Tab_4, .Pane_Tab_5, .Pane_Tab_6, .Pane_Tab_7, .Pane_Tab_8,
	     .Pane_Tab_9:
		_ = pane_tab_select(app, w, param.index)
	case .Pane_Add_Tab:
		_ = pane_tab_add_shell(app, w, window_tree(w).focus)
	case .Pane_Stack_Left, .Pane_Stack_Right, .Pane_Stack_Up, .Pane_Stack_Down:
		_ = pane_tab_join_toward(app, w, param.direction)
	case .Pane_Group_Pane:
		_ = pane_group_pane(app, w, window_tree(w).focus)
	case .Pane_Group_Split:
		if split := layout.parent_split(window_tree(w), window_tree(w).focus); split != layout.INVALID_NODE {
			_ = pane_group_split(app, w, split)
		}
	case .Pane_Ungroup:
		tree := window_tree(w)
		if root := layout.stack_root(tree, tree.focus); layout.is_place(tree, root) {
			_ = pane_place_ungroup(app, w, root)
		}
	case .Pane_Promote_Tabs:
		tree := window_tree(w)
		if root := layout.stack_root(tree, tree.focus); layout.is_place(tree, root) {
			_ = pane_place_promote(app, w, root)
		}
	case .Last_Tab:
		if len(w.workspace.tabs) > 0 {tab_show(app, w, len(w.workspace.tabs) - 1)}
	case .Focus_Previous, .Focus_Next:
		step := action == .Focus_Next ? 1 : -1
		pane_focus(app, w, layout.focus_cycle(pane_action_rects(app, w), pane_action_focus(w), step))
	case .Split_Right, .Split_Down, .Split_Left, .Split_Up:
		pane_split(app, w, param.direction)
	case .Zoom_Pane:
		pane_zoom_press(app, w)
	case .Zoom_Area:
		pane_zoom_area(app, w)
	case .Fill_Window_Pane:
		pane_view_toggle(app, w, .Toggle_Fill)
	case .Fullscreen_Pane:
		pane_view_toggle(app, w, .Toggle_Screen)
	case .Balance_Panes:
		layout.balance(window_tree(w))
		pane_motion_arm(w, .Resize)
		window_relayout(app, w)
	case .Keep_Pane_Open:
		pane_keep_open(app, w)
	case .Swap_Left, .Swap_Right, .Swap_Up, .Swap_Down:
		pane_swap_toward(app, w, param.direction)
	case .Swap_Previous, .Swap_Next:
		tree := window_tree(w)
		other := layout.focus_cycle(pane_action_rects(app, w), tree.focus, action == .Swap_Next ? 1 : -1)
		pane_swap(app, w, other)
	case .Focus_Left, .Focus_Right, .Focus_Up, .Focus_Down:
		pane_focus_toward(app, w, param.direction)
	case .Move_Left, .Move_Right, .Move_Up, .Move_Down:
		_ = pane_move_toward(app, w, param.direction)
	case .Dock_Left, .Dock_Right, .Dock_Up, .Dock_Down:
		_ = pane_dock(app, w, param.direction)
	case .Rotate_Split:
		pane_rotate_split(app, w)
	case .Move_Pane_Tab_1, .Move_Pane_Tab_2, .Move_Pane_Tab_3, .Move_Pane_Tab_4, .Move_Pane_Tab_5,
	     .Move_Pane_Tab_6, .Move_Pane_Tab_7, .Move_Pane_Tab_8, .Move_Pane_Tab_9:
		_ = pane_move_to_tab(app, w, param.index)
	case .Move_Pane_New_Tab:
		_ = pane_move_to_new_tab(app, w)
	case .Move_Pane_New_Window:
		_ = pane_move_to_new_window(app, w, selected_tab(w.workspace), window_tree(w).focus)
	case .Arrange_Panes:
		arrange_open(app, w)
	case .Resize_Left, .Resize_Right, .Resize_Up, .Resize_Down, .Resize_Left_Large, .Resize_Right_Large,
	     .Resize_Up_Large, .Resize_Down_Large:
		step := param.resize
		tree := window_tree(w)
		if layout.resize_pixels(tree, tree.focus, step.axis, step.pixels, w.dividers[:]) {
			pane_motion_arm(w, .Resize)
			window_relayout(app, w)
		}
	case .Toggle_Tabs_Rail:
		// Only the vertical tabs have a rail.
		if !w.tabs_horizontal {rail_toggle(app, w)}
	case .Toggle_Tabs_Orientation:
		toggle_tab_orientation(app)
	case .Status_Next:
		status_next_attention(app, w)
	case .Focus_Back:
		focus_jump(app, w, -1)
	case .Focus_Forward:
		focus_jump(app, w, 1)
	case .Status_Inbox:
		status_inbox_toggle(app, w)
	case .Status_Panel:
		panel := app.settings.status.panel ? "false" : "true"
		// The panel slides in or out and the panes ease into the space, when the change applies at once.
		pane_motion_arm(w, .Chrome)
		settings_save_value(app, "status.panel", panel, "Could not save the setting.")
	case .Status_Dismiss_Finished:
		status_dismiss_finished(app, w)
	case .Status_Panel_Next:
		status_panel_step(app, w, 1)
	case .Status_Panel_Previous:
		status_panel_step(app, w, -1)
	}
	return {}
}

// A key or an init.lua binding reaches a hidden command with its fields. One that acts on a pane runs on
// w's focused pane, as a control request from that pane would, and a failure shows as a notice; the
// rest serve the CLI and scripts only, so the key does nothing.
@(private, require_results)
command_hidden_from_window :: proc(
	app: ^App,
	w: ^Window,
	origin: Command_Origin,
	invocation: commands.Invocation,
	action: Action,
) -> Outcome {
	@(static, rodata)
	descriptors := ACTIONS
	control := descriptors[action].spec.control
	if control != .Pane && control != .Focus {return {}}
	entry := focused_session(app, w)
	if entry == nil {return {}}
	outcome := command_execute(app, Control_Request{caller = entry.id, origin = origin}, invocation)
	if outcome.status != .Ok {notify(app, .Info, outcome.message)}
	return {}
}

// The panes sharing the focused pane's arrangement, placed as its split places them whatever view shows:
// its floating group, or the tiled panes.
@(private)
pane_action_rects :: proc(app: ^App, w: ^Window) -> []layout.Pane_Rect {
	tree := window_tree(w)
	if !layout.is_floating(tree, tree.focus) {return pane_tiled_action_rects(app, w)}
	rects := make([dynamic]layout.Pane_Rect, context.temp_allocator)
	g := window_geometry(app, w, w.pane_fill)
	layout.float_group_place(tree, tree.focus, g.floating, g.gap, g.header, &rects, g.stack)
	return rects[:]
}

@(private)
pane_tiled_action_rects :: proc(app: ^App, w: ^Window) -> []layout.Pane_Rect {
	if pane_view_shows(w) == .None {return window_tiled_rects(w)}
	tree := window_tree(w)
	rects := make([dynamic]layout.Pane_Rect, context.temp_allocator)
	g := window_geometry(app, w, w.pane_fill)
	layout.compute(tree, g.tiled, g.gap, &rects, g.stack)
	return rects[:]
}

@(private)
pane_action_focus :: proc(w: ^Window) -> layout.Node_Id {
	tree := window_tree(w)
	return layout.is_floating(tree, tree.focus) ? tree.focus : layout.focus_tiled(tree)
}
