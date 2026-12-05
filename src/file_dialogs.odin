package main

import "cosmos:input"
import "aio:layout"
import "cosmos:platform"

// A file dialog the app is waiting on, the window it was opened from, and what its answer is for. The app
// holds one or none per purpose; the tick acts on a finished dialog's answer and closes it.
File_Dialog :: struct {
	pick:   ^platform.File_Pick,
	window: input.Window_Id,
	// Markdown: the content menu the picker came from, when one did.
	menu:    Maybe(Profile_Menu_Mode),
	// Document: the pane whose document scope the chosen path is added to.
	content: layout.Content,
	// Icon: the owned key of the Settings row the chosen PNG goes to.
	key:     string,
}

// Open Markdown File, Add File/Add Folder with the pane it is choosing for, and a Settings icon.
File_Dialog_Purpose :: enum u8 {
	Markdown,
	Document,
	Icon,
}

File_Dialogs :: struct {
	open: [File_Dialog_Purpose]Maybe(File_Dialog),
}

@(require_results)
file_dialog_shown :: proc(app: ^App, purpose: File_Dialog_Purpose) -> bool {
	return app.dialogs.open[purpose] != nil
}

// Acts on each dialog that has finished: Markdown first, then the document pick, then the icon.
file_dialogs_tick :: proc(app: ^App) {
	for purpose in File_Dialog_Purpose {file_dialog_tick(app, purpose)}
}

file_dialogs_destroy :: proc(app: ^App) {
	for purpose in File_Dialog_Purpose {file_dialog_close(app, purpose)}
}

// A dialog's answer is for the window it was opened from, so closing that window closes the dialog
// unanswered instead of leaving it on screen without its owner.
file_dialogs_window_closed :: proc(app: ^App, id: input.Window_Id) {
	for purpose in File_Dialog_Purpose {
		dialog, open := app.dialogs.open[purpose].?
		if open && dialog.window == id {file_dialog_close(app, purpose)}
	}
}

// Opens what the dialog chose once it closes.
@(private = "file")
file_dialog_tick :: proc(app: ^App, purpose: File_Dialog_Purpose) {
	dialog, open := app.dialogs.open[purpose].?
	if !open {return}
	paths, finished := platform.file_pick_finished(dialog.pick)
	if !finished {return}
	path := len(paths) > 0 ? paths[0] : ""
	if w := window_find(app, dialog.window); w != nil && path != "" {
		switch purpose {
		case .Markdown:
			if mode, menu := dialog.menu.?; menu {
				pane_content_menu_choose(app, w, mode, .Markdown, path)
			} else {
				target_open(app, w, File_Target{path})
			}
		case .Document:
			document_pick_chosen(app, w, dialog.content, path)
		case .Icon:
			editor_icon_chosen(app, w, dialog.key, path)
		}
	}
	file_dialog_close(app, purpose)
}

@(private = "file")
file_dialog_close :: proc(app: ^App, purpose: File_Dialog_Purpose) {
	if dialog, open := app.dialogs.open[purpose].?; open {
		platform.file_pick_destroy(dialog.pick)
		delete(dialog.key)
	}
	app.dialogs.open[purpose] = nil
}
