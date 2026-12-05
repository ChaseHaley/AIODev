package main

import "aio:cli_protocol"
import "core:fmt"
import "cosmos:ui"
import "cosmos:host"

BUILD_INFO_TEXT :: cli_protocol.APP_NAME + " | Revision: " +
	cli_protocol.BUILD_ID + " | Build: " + cli_protocol.BUILD_KIND

// Shown as long as an error notice.
show_build_info :: proc(app: ^App) {
	key := u32(Notice_Key.Build_Info)
	duration := ERROR_NOTICE_DURATION
	ui.notices_put(&app.notices, key, .Info, BUILD_INFO_TEXT, duration, app.animations,
		host.clock_now(&app.clock),
	               stack = true)
	mark_all_dirty(app)
}

// AIODev's reply to aio version, such as `AIODev 0.10.0 (4dc71c8, release)`. The text is temporary.
@(require_results)
version_outcome :: proc() -> Outcome {
	build := cli_protocol.build_text(
		cli_protocol.BUILD_VERSION, cli_protocol.BUILD_ID, cli_protocol.BUILD_KIND, context.temp_allocator,
	)
	return {payload = Outcome_Text(fmt.tprintf("%s %s", cli_protocol.APP_NAME, build))}
}
