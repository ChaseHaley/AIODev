package main

import "aio:draws"
import "cosmos:pixels"
import "aio:verify_protocol"
import "core:fmt"
import "core:strings"

_ :: verify_protocol
_ :: draws
_ :: pixels
_ :: fmt
_ :: strings

// Draw-list evidence: report the selected window's last built frame in draw order.

when AIO_CONTROL {
	@(require_results)
	draws_read :: proc(
		app: ^App,
		out: ^strings.Builder,
		request: verify_protocol.Draws,
	) -> verify_protocol.Error {
		w := verify_window(app)
		if w == nil {return verify_protocol.explain(out, "window hidden; run tray open")}
		filter := draws.Filter{kind = request.kind}
		if request.region.kind == .Pixels {
			requested := request.region
			// The integer region is checked as pixel evidence checks it, then handed over as floats.
			if !pixels.rect_within(
				int(w.width),
				int(w.height),
				{requested.x, requested.y, requested.width, requested.height},
			) {
				return verify_protocol.explain(
					out,
					fmt.tprintf(
						"region %d,%d,%d,%d is outside the window client area %dx%d",
						request.region.x,
						request.region.y,
						request.region.width,
						request.region.height,
						w.width,
						w.height,
					),
				)
			}
			filter.bounded = true
			filter.region = {f32(requested.x), f32(requested.y), f32(requested.width), f32(requested.height)}
		}
		draws.format_report(out, &w.list, filter)
		return .None
	}
}
