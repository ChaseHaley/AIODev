package neovim

import "base:builtin"
import "core:log"
import "core:strings"
import "core:unicode/utf8"

// Rich Markdown sync over Neovim's msgpack-RPC channel (WORK-685, D-111).
// Any non-floating Neovim window showing a markdown buffer attaches with nvim_buf_attach so AIODev
// holds an up-to-date copy of the buffer lines, cursor, mode, visual anchor, and hlsearch matches
// while Neovim remains the sole editing engine.

Markdown_Mode :: enum u8 {
	Normal,
	Insert,
	Visual,
	Visual_Line,
	Visual_Block,
	Replace,
	Operator,
}

// One hlsearch match in a Markdown buffer: 0-based line and 0-based byte columns [start, end).
Markdown_Match :: struct {
	line:  int,
	start: int,
	end:   int,
}

// One attached Markdown buffer mirrored from Neovim via nvim_buf_attach on_lines.
Markdown_Buffer :: struct {
	id:           i64,
	path:         string,
	lines:        [dynamic]string,
	text:         [dynamic]u8,
	line_offsets: [dynamic]int,
	text_dirty:   bool,
	revision:     u64,
}

// One non-floating Neovim window currently showing a Markdown buffer.
Markdown_Window :: struct {
	window:      i64,
	buffer:      i64,
	enabled:     bool,
	// 1-based line, 0-based byte column.
	cursor_line: int,
	cursor_col:  int,
	// 1-based first visible line (line('w0')).
	top_line:    int,
	visual:      bool,
	// 1-based line, 0-based byte column of the visual selection anchor ('v').
	anchor_line: int,
	anchor_col:  int,
	matches:     [dynamic]Markdown_Match,
}

// A gj/gk motion requested by a rich-Markdown buffer mapping so AIODev can step by visual rows.
Markdown_Visual_Move :: struct {
	window:    i64,
	direction: int,
	count:     int,
}

// Where zt, zz and zb (and z<CR>, z., z-) put the cursor's line in a rich-Markdown window.
Markdown_Align :: enum u8 {
	Top,
	Center,
	Bottom,
}

// A zt, zz or zb run in a rich-Markdown window, with the cursor where the command left it and the
// window's 'scrolloff', so AIODev can place that line on its rendered page.
Markdown_Align_Request :: struct {
	window:    i64,
	align:     Markdown_Align,
	// 1-based line, 0-based byte column.
	line:      int,
	column:    int,
	scrolloff: int,
}

// A cursor-anchored float (e.g. completion menu, docs, scrollbar, LSP hover) bound to a
// rich-Markdown window so AIODev shifts it to align with the proportional Markdown cursor.
Markdown_Anchored_Float :: struct {
	float_window:  i64,
	target_window: i64,
}

Markdown_State :: struct {
	buffers:         [dynamic]Markdown_Buffer,
	windows:         [dynamic]Markdown_Window,
	hidden_floats:   [dynamic]i64,
	anchored_floats: [dynamic]Markdown_Anchored_Float,
	current_win:     i64,
	mode:            Markdown_Mode,
	hlsearch:        bool,
	visual_moves:    [dynamic]Markdown_Visual_Move,
	aligns:          [dynamic]Markdown_Align_Request,
	generation:      u64,
}

@(private)
MARKDOWN_MAX_LINES :: 1 << 20
@(private)
MARKDOWN_MAX_MATCHES :: 4096

// Lua side of the rich Markdown bridge, executed once after ATTACH_LUA.
// Keeps buffer text in sync via nvim_buf_attach, reports per-window cursor/visual/hlsearch state,
// exposes :AioMarkdownToggle/:AioMarkdownEnable/:AioMarkdownDisable, routes gj/gk and zt/zz/zb to AIODev
// while rich rendering is active, and debounces :silent! update autosave for rich-Markdown buffers.
@(private)
MARKDOWN_LUA :: `local channel
for _, chan in ipairs(vim.api.nvim_list_chans()) do
	if chan.client and chan.client.name == 'aiodev' then channel = chan.id end
end
if not channel then return end
local rich_default = ...
if vim.g.aiodev_rich_markdown == nil then vim.g.aiodev_rich_markdown = rich_default end
local attached = {}
local timers = {}
local match_cache = {}
local report_pending = false
local function is_md_buf(buf)
	if not vim.api.nvim_buf_is_valid(buf) then return false end
	return vim.bo[buf].filetype == 'markdown' and vim.bo[buf].buftype == ''
end
local function is_rich_win(win)
	if vim.g.aiodev_rich_markdown == false then return false end
	if not vim.api.nvim_win_is_valid(win) then return false end
	local cfg = vim.api.nvim_win_get_config(win)
	if cfg and cfg.relative and cfg.relative ~= '' then return false end
	local buf = vim.api.nvim_win_get_buf(win)
	if not is_md_buf(buf) then return false end
	return vim.w[win].aiodev_markdown ~= false
end
local function flush_save(buf)
	local t = timers[buf]
	if t then pcall(t.stop, t) end
	if vim.g.aiodev_rich_markdown == false then return end
	if not is_md_buf(buf) then return end
	if not vim.bo[buf].modified or not vim.bo[buf].modifiable or vim.bo[buf].readonly then return end
	if vim.api.nvim_buf_get_name(buf) == '' then return end
	pcall(vim.api.nvim_buf_call, buf, function() vim.cmd('silent! update') end)
end
local function schedule_save(buf)
	if vim.g.aiodev_rich_markdown == false or not is_md_buf(buf) then return end
	if not vim.bo[buf].modifiable or vim.bo[buf].readonly then return end
	if vim.api.nvim_buf_get_name(buf) == '' then return end
	local t = timers[buf]
	if not t then
		t = vim.uv.new_timer()
		timers[buf] = t
	end
	if not t then return end
	t:stop()
	t:start(1000, 0, vim.schedule_wrap(function() flush_save(buf) end))
end
local function buf_matches(buf, pat)
	if pat == '' then return {} end
	local tick = vim.api.nvim_buf_get_changedtick(buf)
	local ic = vim.o.ignorecase
	local sc = vim.o.smartcase
	local cached = match_cache[buf]
	if cached and cached.tick == tick and cached.pat == pat and cached.ic == ic and cached.sc == sc then
		return cached.out
	end
	local use = pat
	if not use:find('\\[cC]') and ic and not (sc and use:find('%u')) then use = '\\c' .. use end
	local ok, re = pcall(vim.regex, use)
	local out = {}
	if ok and re then
		local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
		for i = 1, #lines do
			local line = lines[i]
			local pos = 0
			local len = #line
			while pos <= len and #out < 6000 do
				local s, e = re:match_str(line:sub(pos + 1))
				if not s then break end
				if e > s then
					out[#out + 1] = i - 1
					out[#out + 1] = pos + s
					out[#out + 1] = pos + e
				end
				pos = pos + math.max(e, s + 1, 1)
				if pos >= len then break end
			end
			if #out >= 6000 then break end
		end
	end
	match_cache[buf] = { tick = tick, pat = pat, ic = ic, sc = sc, out = out }
	return out
end
local schedule_report
local function ensure_attached(buf)
	if attached[buf] or not is_md_buf(buf) then return end
	attached[buf] = true
	pcall(function() vim.bo[buf].autoread = true end)
	local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
	vim.rpcnotify(channel, 'aiodev_md_lines', buf, vim.api.nvim_buf_get_name(buf), 0, -1, lines)
	vim.api.nvim_buf_attach(buf, false, {
		on_lines = function(_, b, _, first, last, new_last)
			if not attached[b] then return true end
			local changed = vim.api.nvim_buf_get_lines(b, first, new_last, false)
			vim.rpcnotify(channel, 'aiodev_md_lines', b, vim.api.nvim_buf_get_name(b), first, last, changed)
			schedule_report()
		end,
		on_detach = function(_, b)
			attached[b] = nil
			match_cache[b] = nil
			local t = timers[b]
			if t then
				timers[b] = nil
				pcall(t.stop, t)
				pcall(t.close, t)
			end
			vim.rpcnotify(channel, 'aiodev_md_buf_detach', b)
		end,
	})
	local function visual_step(dir)
		return function()
			if not is_rich_win(0) then return dir > 0 and 'gj' or 'gk' end
			vim.rpcnotify(channel, 'aiodev_md_visual_move', vim.api.nvim_get_current_win(), dir, vim.v.count1)
			return ''
		end
	end
	vim.keymap.set({'n', 'x'}, 'gj', visual_step(1), { buffer = buf, expr = true, silent = true })
	vim.keymap.set({'n', 'x'}, 'gk', visual_step(-1), { buffer = buf, expr = true, silent = true })
	-- Neovim scrolls its own grid, which the rendered page hides, so the page is told to follow.
	local function align(keys, where)
		return function()
			if not is_rich_win(0) then return keys end
			return keys .. "<Cmd>lua _G._aiodev_md_align('" .. where .. "')<CR>"
		end
	end
	for keys, where in pairs({
		zt = 'top', ['z<CR>'] = 'top', zz = 'center', ['z.'] = 'center', zb = 'bottom', ['z-'] = 'bottom',
	}) do
		vim.keymap.set({'n', 'x'}, keys, align(keys, where), { buffer = buf, expr = true, silent = true })
	end
end
local function report_windows()
	report_pending = false
	local curwin = vim.api.nvim_get_current_win()
	local mode = vim.api.nvim_get_mode().mode
	local hl = vim.v.hlsearch == 1
	local pat = hl and vim.fn.getreg('/') or ''
	local wins = {}
	for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
		local cfg = vim.api.nvim_win_get_config(win)
		if not (cfg and cfg.relative and cfg.relative ~= '') then
			local buf = vim.api.nvim_win_get_buf(win)
			if is_md_buf(buf) then
				ensure_attached(buf)
				local enabled = is_rich_win(win)
				local cur = vim.api.nvim_win_get_cursor(win)
				local top = vim.api.nvim_win_call(win, function() return vim.fn.line('w0') end)
				local vis = false
				local al, ac = cur[1], cur[2]
				if win == curwin and (mode == 'v' or mode == 'V' or mode == '\22') then
					vis = true
					local vp = vim.fn.getpos('v')
					al, ac = vp[2], math.max(0, vp[3] - 1)
				end
				local matches = (enabled and hl and pat ~= '') and buf_matches(buf, pat) or {}
				wins[#wins + 1] = { win, buf, enabled, cur[1], cur[2], top, vis, al, ac, matches }
			end
		end
	end
	vim.rpcnotify(channel, 'aiodev_md_state', curwin, mode, hl, wins)
end
local cursor_floats = {}
if not _G._aiodev_md_float_hooked then
	_G._aiodev_md_float_hooked = true
	local orig_open = vim.api.nvim_open_win
	vim.api.nvim_open_win = function(buf, enter, cfg)
		local w = orig_open(buf, enter, cfg)
		if w and w ~= 0 and type(cfg) == 'table' then
			if cfg.relative == 'cursor' then cursor_floats[w] = true
			elseif cfg.relative ~= nil then cursor_floats[w] = nil end
		end
		return w
	end
	local orig_cfg = vim.api.nvim_win_set_config
	vim.api.nvim_win_set_config = function(w, cfg)
		orig_cfg(w, cfg)
		if type(cfg) == 'table' and cfg.relative ~= nil then
			local id = w == 0 and vim.api.nvim_get_current_win() or w
			if cfg.relative == 'cursor' then cursor_floats[id] = true
			elseif cfg.relative ~= '' then cursor_floats[id] = nil end
		end
	end
end
local last_floats = ''
local function sync_floats()
	local wins = vim.api.nvim_tabpage_list_wins(0)
	local cfgs = {}
	for _, win in ipairs(wins) do cfgs[win] = vim.api.nvim_win_get_config(win) end
	for w, _ in pairs(cursor_floats) do
		if not cfgs[w] then cursor_floats[w] = nil end
	end
	local hidden = {}
	local hidden_set = {}
	for _, win in ipairs(wins) do
		if vim.w[win].treesitter_context or vim.w[win].treesitter_context_line_number then
			local cfg = cfgs[win]
			if cfg and cfg.relative == 'win' and cfg.win and is_rich_win(cfg.win) then
				hidden[#hidden + 1] = win
				hidden_set[win] = true
			end
		end
	end
	local curwin = vim.api.nvim_get_current_win()
	local cur_rich = is_rich_win(curwin)
	local anchor_cache = {}
	local function resolve_anchor(win, depth)
		if depth > 8 or hidden_set[win] then return false end
		local cached = anchor_cache[win]
		if cached ~= nil then return cached end
		anchor_cache[win] = false
		local cfg = cfgs[win]
		if not (cfg and cfg.relative and cfg.relative ~= '') then return false end
		local buf = vim.api.nvim_win_get_buf(win)
		local ft = vim.api.nvim_buf_is_valid(buf) and vim.bo[buf].filetype or ''
		local res = false
		if cfg.relative == 'win' and cfg.win then
			if is_rich_win(cfg.win) then
				if cursor_floats[win] or ft == 'blink-cmp-menu' or ft == 'blink-cmp-signature' then
					res = cfg.win
				end
			else
				local pcfg = cfgs[cfg.win]
				if pcfg and pcfg.relative and pcfg.relative ~= '' then
					res = resolve_anchor(cfg.win, depth + 1)
				end
			end
		elseif (ft == 'cmp_menu' or ft == 'cmp_docs') and cur_rich then
			res = curwin
		end
		anchor_cache[win] = res
		return res
	end
	local anchored = {}
	for _, win in ipairs(wins) do
		local target = resolve_anchor(win, 0)
		if target then
			anchored[#anchored + 1] = win
			anchored[#anchored + 1] = target
		end
	end
	local key = table.concat(hidden, ',') .. '|' .. table.concat(anchored, ',')
	if key ~= last_floats then
		last_floats = key
		vim.rpcnotify(channel, 'aiodev_md_floats', hidden, anchored)
	end
end
schedule_report = function()
	if report_pending then return end
	report_pending = true
	vim.schedule(function()
		report_windows()
		sync_floats()
	end)
end
local deco_ns = vim.api.nvim_create_namespace('aiodev_markdown_floats')
vim.api.nvim_set_decoration_provider(deco_ns, { on_start = function() pcall(sync_floats) end })
_G._aiodev_md_report = schedule_report
_G._aiodev_md_align = function(where)
	local win = vim.api.nvim_get_current_win()
	local cur = vim.api.nvim_win_get_cursor(win)
	vim.rpcnotify(channel, 'aiodev_md_align', win, where, cur[1], cur[2], vim.o.scrolloff)
end
_G._aiodev_md_flush_all = function()
	for buf, _ in pairs(attached) do flush_save(buf) end
end
vim.api.nvim_create_user_command('AioMarkdownToggle', function()
	vim.w.aiodev_markdown = vim.w.aiodev_markdown == false
	schedule_report()
end, {})
vim.api.nvim_create_user_command('AioMarkdownEnable', function()
	vim.w.aiodev_markdown = true
	schedule_report()
end, {})
vim.api.nvim_create_user_command('AioMarkdownDisable', function()
	vim.w.aiodev_markdown = false
	schedule_report()
end, {})
local group = vim.api.nvim_create_augroup('aiodev_markdown', { clear = true })
vim.api.nvim_create_autocmd({
	'BufEnter', 'BufWinEnter', 'FileType', 'WinEnter', 'WinNew', 'WinClosed', 'WinScrolled',
	'CursorMoved', 'CursorMovedI', 'ModeChanged', 'TextChanged', 'TextChangedI',
	'CmdlineLeave', 'BufWritePost', 'BufFilePost', 'FocusGained',
}, { group = group, callback = schedule_report })
vim.api.nvim_create_autocmd('OptionSet', {
	group = group,
	pattern = { 'filetype', 'hlsearch', 'ignorecase', 'smartcase' },
	callback = schedule_report,
})
vim.api.nvim_create_autocmd({ 'TextChanged', 'TextChangedI' }, {
	group = group,
	callback = function(ev) schedule_save(ev.buf) end,
})
vim.api.nvim_create_autocmd('InsertLeave', {
	group = group,
	callback = function(ev)
		local b = ev.buf
		vim.schedule(function() flush_save(b) end)
	end,
})
vim.api.nvim_create_autocmd('FocusGained', {
	group = group,
	callback = function() pcall(vim.cmd, 'silent! checktime') end,
})
schedule_report()`

@(private)
markdown_state_destroy :: proc(c: ^Client) {
	m := &c.markdown
	for &buf in m.buffers {
		markdown_buffer_destroy(c, &buf)
	}
	delete(m.buffers)
	for &win in m.windows {
		delete(win.matches)
	}
	delete(m.windows)
	delete(m.hidden_floats)
	delete(m.anchored_floats)
	delete(m.visual_moves)
	delete(m.aligns)
	m^ = {}
}

@(private)
markdown_buffer_destroy :: proc(c: ^Client, buf: ^Markdown_Buffer) {
	delete(buf.path, c.allocator)
	for line in buf.lines {delete(line, c.allocator)}
	delete(buf.lines)
	delete(buf.text)
	delete(buf.line_offsets)
	buf^ = {}
}

markdown_buffer_find :: proc(m: ^Markdown_State, id: i64) -> ^Markdown_Buffer {
	for &buf in m.buffers {if buf.id == id {return &buf}}
	return nil
}

markdown_window_find :: proc(m: ^Markdown_State, window: i64) -> ^Markdown_Window {
	for &win in m.windows {if win.window == window {return &win}}
	return nil
}

// Whether `window` is a cell-aligned overlay float (such as nvim-treesitter-context) anchored to a
// rich-Markdown window that should be hidden while rich Markdown rendering is active.
@(require_results)
markdown_float_hidden :: proc(m: ^Markdown_State, window: i64) -> bool {
	if window == 0 {return false}
	for id in m.hidden_floats {if id == window {return true}}
	return false
}

// Returns the rich-Markdown window that `float_window` (e.g. a completion menu, docs, scrollbar, or
// LSP hover float) is cursor-anchored to, so AIODev can shift it to align with the Markdown cursor.
@(require_results)
markdown_float_anchor :: proc(m: ^Markdown_State, float_window: i64) -> (target: i64, ok: bool) {
	if float_window == 0 {return 0, false}
	for entry in m.anchored_floats {
		if entry.float_window == float_window {return entry.target_window, true}
	}
	return 0, false
}

// Rebuilds the contiguous UTF-8 text and line_offsets table when needed and returns the text.
markdown_buffer_text :: proc(buf: ^Markdown_Buffer) -> string {
	if !buf.text_dirty {return string(buf.text[:])}
	clear(&buf.text)
	clear(&buf.line_offsets)
	total := max(0, len(buf.lines) - 1)
	for line in buf.lines {total += len(line)}
	if reserve(&buf.text, total) != nil || reserve(&buf.line_offsets, len(buf.lines)) != nil {
		return ""
	}
	for line, i in buf.lines {
		if i > 0 {_, _ = append(&buf.text, '\n')}
		_, _ = append(&buf.line_offsets, len(buf.text))
		_, _ = append(&buf.text, ..transmute([]u8)line)
	}
	buf.text_dirty = false
	return string(buf.text[:])
}

// Converts a Neovim (1-based line, 0-based byte col) position to a byte offset in markdown_buffer_text.
markdown_pos_to_offset :: proc(buf: ^Markdown_Buffer, line_1based, col_0based: int) -> int {
	text := markdown_buffer_text(buf)
	if len(buf.line_offsets) == 0 {return 0}
	idx := clamp(line_1based - 1, 0, len(buf.line_offsets) - 1)
	start := buf.line_offsets[idx]
	line_len := len(buf.lines[idx])
	return min(start + clamp(col_0based, 0, line_len), len(text))
}

// Converts a byte offset in markdown_buffer_text back to Neovim (1-based line, 0-based byte col).
markdown_offset_to_pos :: proc(buf: ^Markdown_Buffer, offset: int) -> (line_1based, col_0based: int) {
	_ = markdown_buffer_text(buf)
	if len(buf.line_offsets) == 0 {return 1, 0}
	clamped := clamp(offset, 0, len(buf.text))
	low, high := 0, len(buf.line_offsets)
	for low < high {
		mid := (low + high) / 2
		if buf.line_offsets[mid] <= clamped {low = mid + 1} else {high = mid}
	}
	idx := max(0, low - 1)
	col := clamp(clamped - buf.line_offsets[idx], 0, len(buf.lines[idx]))
	return idx + 1, col
}

// Byte range [start, end) of a 1-based line in markdown_buffer_text.
markdown_line_bounds :: proc(buf: ^Markdown_Buffer, line_1based: int) -> (start, end: int) {
	_ = markdown_buffer_text(buf)
	if len(buf.line_offsets) == 0 {return 0, 0}
	idx := clamp(line_1based - 1, 0, len(buf.line_offsets) - 1)
	start = buf.line_offsets[idx]
	end = start + len(buf.lines[idx])
	return
}

// Advances one UTF-8 rune past `col` within `line` (clamped to len(line)), for inclusive visual ends.
markdown_next_rune_col :: proc(line: string, col: int) -> int {
	if col < 0 {return 0}
	if col >= len(line) {return len(line)}
	_, width := utf8.decode_rune_in_string(line[col:])
	return min(len(line), col + max(width, 1))
}

// Computes per-line byte ranges [start, end) for Visual Block (<C-v>) mode across anchor..cursor.
markdown_visual_block_ranges :: proc(
	buf: ^Markdown_Buffer,
	anchor_line, anchor_col, cursor_line, cursor_col: int,
	out: ^[dynamic][2]int,
) {
	clear(out)
	_ = markdown_buffer_text(buf)
	if len(buf.lines) == 0 {return}
	first_line := clamp(min(anchor_line, cursor_line), 1, len(buf.lines))
	last_line := clamp(max(anchor_line, cursor_line), 1, len(buf.lines))
	// Measure visual column indices by rune count so multi-byte text aligns cleanly across lines.
	a_runes := utf8.rune_count_in_string(buf.lines[clamp(anchor_line - 1, 0, len(buf.lines) - 1)][:min(
		max(anchor_col, 0), len(buf.lines[clamp(anchor_line - 1, 0, len(buf.lines) - 1)]))])
	c_runes := utf8.rune_count_in_string(buf.lines[clamp(cursor_line - 1, 0, len(buf.lines) - 1)][:min(
		max(cursor_col, 0), len(buf.lines[clamp(cursor_line - 1, 0, len(buf.lines) - 1)]))])
	min_col, max_col := min(a_runes, c_runes), max(a_runes, c_runes)
	for line_num := first_line; line_num <= last_line; line_num += 1 {
		idx := line_num - 1
		line := buf.lines[idx]
		base := buf.line_offsets[idx]
		start_byte, end_byte := -1, -1
		rune_i := 0
		for _, byte_i in line {
			if rune_i == min_col {start_byte = byte_i}
			if rune_i == max_col {
				end_byte = markdown_next_rune_col(line, byte_i)
				break
			}
			rune_i += 1
		}
		if start_byte < 0 {continue}
		if end_byte < 0 {end_byte = len(line)}
		if end_byte > start_byte {
			_, _ = append(out, [2]int{base + start_byte, base + end_byte})
		}
	}
}

// Parses Neovim's nvim_get_mode().mode string into Markdown_Mode.
@(private)
markdown_parse_mode :: proc(raw: string) -> Markdown_Mode {
	if len(raw) == 0 {return .Normal}
	switch raw[0] {
	case 'i': return .Insert
	case 'R': return .Replace
	case 'v': return .Visual
	case 'V': return .Visual_Line
	case 0x16: return .Visual_Block
	case 'n':
		if len(raw) > 1 && raw[1] == 'o' {return .Operator}
		return .Normal
	case 's': return .Visual
	case 'S': return .Visual_Line
	case 0x13: return .Visual_Block
	}
	return .Normal
}

// Handles `aiodev_md_lines`: [buf, path, first, last, lines].
@(private)
markdown_lines_handle :: proc(c: ^Client, r: ^Msgpack_Reader) {
	params, ok := tuple_open(r)
	if !ok || params.remaining != 5 {return}
	defer _ = tuple_close(&params)
	buf_val, buf_ok := tuple_next(&params)
	path_bytes, path_ok := tuple_bytes(&params)
	first, first_ok := tuple_int(&params)
	last, last_ok := tuple_int(&params)
	lines_hdr, lines_ok := tuple_next(&params)
	if !buf_ok || buf_val.kind != .Integer || !path_ok || !first_ok || !last_ok ||
	   !lines_ok || lines_hdr.kind != .Array {
		return
	}
	buf_id := buf_val.integer
	buf := markdown_buffer_find(&c.markdown, buf_id)
	if buf == nil {
		if _, err := append(&c.markdown.buffers, Markdown_Buffer{id = buf_id}); err != nil {
			c.fault = .Out_Of_Memory
			return
		}
		buf = &c.markdown.buffers[len(c.markdown.buffers) - 1]
	}
	if string(path_bytes) != buf.path {
		string_replace(c, &buf.path, path_bytes)
		if c.fault != .None {return}
	}
	new_count := lines_hdr.count
	if new_count > MARKDOWN_MAX_LINES {
		log.warnf("neovim: ignoring oversized markdown line update (%d lines)", new_count)
		return
	}
	// Replace slice [from, to) with `new_count` lines.
	from := clamp(first, 0, len(buf.lines))
	to := last < 0 ? len(buf.lines) : clamp(last, from, len(buf.lines))
	incoming := make([dynamic]string, 0, new_count, context.temp_allocator)
	for _ in 0 ..< new_count {
		val, err := msgpack_read(r)
		if err != .None || val.kind != .String {
			for s in incoming {delete(s, c.allocator)}
			return
		}
		cloned, clone_err := strings.clone(string(val.bytes), c.allocator)
		if clone_err != nil {
			for s in incoming {delete(s, c.allocator)}
			c.fault = .Out_Of_Memory
			return
		}
		_, _ = append(&incoming, cloned)
	}
	old_len := len(buf.lines)
	final_len := old_len - (to - from) + len(incoming)
	if final_len > MARKDOWN_MAX_LINES {
		for s in incoming {delete(s, c.allocator)}
		return
	}
	for s in buf.lines[from:to] {delete(s, c.allocator)}
	delta := len(incoming) - (to - from)
	if delta > 0 {
		if builtin.resize(&buf.lines, final_len) != nil {
			for s in incoming {delete(s, c.allocator)}
			c.fault = .Out_Of_Memory
			return
		}
		copy(buf.lines[to + delta:final_len], buf.lines[to:old_len])
	} else if delta < 0 {
		copy(buf.lines[from + len(incoming):final_len], buf.lines[to:old_len])
		_ = builtin.resize(&buf.lines, final_len)
	}
	copy(buf.lines[from:from + len(incoming)], incoming[:])
	buf.text_dirty = true
	buf.revision += 1
	c.markdown.generation += 1
	c.events.markdown_changed = true
}

// Handles `aiodev_md_buf_detach`: [buf].
@(private)
markdown_detach_handle :: proc(c: ^Client, r: ^Msgpack_Reader) {
	params, ok := tuple_open(r)
	if !ok || params.remaining != 1 {return}
	defer _ = tuple_close(&params)
	buf_val, buf_ok := tuple_next(&params)
	if !buf_ok || buf_val.kind != .Integer {return}
	for &buf, i in c.markdown.buffers {
		if buf.id != buf_val.integer {continue}
		markdown_buffer_destroy(c, &buf)
		unordered_remove(&c.markdown.buffers, i)
		c.markdown.generation += 1
		c.events.markdown_changed = true
		return
	}
}

// Handles `aiodev_md_state`: [curwin, mode, hlsearch, windows].
// Each window entry is [win, buf, enabled, cursor_line, cursor_col, top_line, vis, al, ac, matches].
@(private)
markdown_state_handle :: proc(c: ^Client, r: ^Msgpack_Reader) {
	params, ok := tuple_open(r)
	if !ok || params.remaining != 4 {return}
	defer _ = tuple_close(&params)
	curwin_val, curwin_ok := tuple_next(&params)
	mode_bytes, mode_ok := tuple_bytes(&params)
	hl_val, hl_ok := tuple_next(&params)
	wins_hdr, wins_ok := tuple_next(&params)
	if !curwin_ok || curwin_val.kind != .Integer || !mode_ok || !hl_ok || hl_val.kind != .Boolean ||
	   !wins_ok || wins_hdr.kind != .Array {
		return
	}
	m := &c.markdown
	m.current_win = curwin_val.integer
	m.mode = markdown_parse_mode(string(mode_bytes))
	m.hlsearch = hl_val.boolean
	// Reuse existing window dynamic match slices by truncating the window list carefully.
	for &w in m.windows {delete(w.matches)}
	clear(&m.windows)
	for _ in 0 ..< wins_hdr.count {
		entry, entry_ok := tuple_open(r)
		if !entry_ok {return}
		if entry.remaining < 10 {
			_ = tuple_close(&entry)
			continue
		}
		win_val, win_ok := tuple_next(&entry)
		buf_val, buf_ok := tuple_next(&entry)
		en_val, en_ok := tuple_next(&entry)
		cl, cl_ok := tuple_int(&entry)
		cc, cc_ok := tuple_int(&entry)
		top, top_ok := tuple_int(&entry)
		vis_val, vis_ok := tuple_next(&entry)
		al, al_ok := tuple_int(&entry)
		ac, ac_ok := tuple_int(&entry)
		matches_hdr, matches_ok := tuple_next(&entry)
		if !win_ok || win_val.kind != .Integer || !buf_ok || buf_val.kind != .Integer ||
		   !en_ok || en_val.kind != .Boolean || !cl_ok || !cc_ok || !top_ok ||
		   !vis_ok || vis_val.kind != .Boolean || !al_ok || !ac_ok ||
		   !matches_ok || matches_hdr.kind != .Array {
			_ = tuple_close(&entry)
			continue
		}
		mw := Markdown_Window {
			window      = win_val.integer,
			buffer      = buf_val.integer,
			enabled     = en_val.boolean,
			cursor_line = max(cl, 1),
			cursor_col  = max(cc, 0),
			top_line    = max(top, 1),
			visual      = vis_val.boolean,
			anchor_line = max(al, 1),
			anchor_col  = max(ac, 0),
		}
		triples := min(matches_hdr.count / 3, MARKDOWN_MAX_MATCHES)
		if triples > 0 {
			_ = reserve(&mw.matches, triples)
		}
		read_count := 0
		for read_count + 3 <= matches_hdr.count {
			l_val, l_err := msgpack_read(r)
			s_val, s_err := msgpack_read(r)
			e_val, e_err := msgpack_read(r)
			read_count += 3
			if l_err != .None || s_err != .None || e_err != .None {
				delete(mw.matches)
				return
			}
			if len(mw.matches) < MARKDOWN_MAX_MATCHES &&
			   l_val.kind == .Integer && s_val.kind == .Integer && e_val.kind == .Integer {
				_, _ = append(&mw.matches, Markdown_Match {
					line  = int(l_val.integer),
					start = int(s_val.integer),
					end   = int(e_val.integer),
				})
			}
		}
		for read_count < matches_hdr.count {
			if msgpack_skip(r) != .None {
				delete(mw.matches)
				return
			}
			read_count += 1
		}
		_ = tuple_close(&entry)
		if _, err := append(&m.windows, mw); err != nil {
			delete(mw.matches)
			c.fault = .Out_Of_Memory
			return
		}
	}
	m.generation += 1
	c.events.markdown_changed = true
}

// Handles `aiodev_md_visual_move`: [win, direction, count].
@(private)
markdown_visual_move_handle :: proc(c: ^Client, r: ^Msgpack_Reader) {
	params, ok := tuple_open(r)
	if !ok || params.remaining != 3 {return}
	defer _ = tuple_close(&params)
	win_val, win_ok := tuple_next(&params)
	dir, dir_ok := tuple_int(&params)
	count, count_ok := tuple_int(&params)
	if !win_ok || win_val.kind != .Integer || !dir_ok || !count_ok {return}
	_, _ = append(&c.markdown.visual_moves, Markdown_Visual_Move {
		window    = win_val.integer,
		direction = dir < 0 ? -1 : 1,
		count     = max(count, 1),
	})
	c.events.markdown_move = true
}

// Handles `aiodev_md_align`: [win, "top" | "center" | "bottom", line, column, scrolloff].
@(private)
markdown_align_handle :: proc(c: ^Client, r: ^Msgpack_Reader) {
	params, ok := tuple_open(r)
	if !ok || params.remaining != 5 {return}
	defer _ = tuple_close(&params)
	win_val, win_ok := tuple_next(&params)
	where_bytes, where_ok := tuple_bytes(&params)
	line, line_ok := tuple_int(&params)
	column, column_ok := tuple_int(&params)
	scrolloff, scrolloff_ok := tuple_int(&params)
	if !win_ok || win_val.kind != .Integer || !where_ok || !line_ok || !column_ok || !scrolloff_ok {return}
	align: Markdown_Align
	switch string(where_bytes) {
	case "top":
		align = .Top
	case "center":
		align = .Center
	case "bottom":
		align = .Bottom
	case:
		return
	}
	request := Markdown_Align_Request {
		window    = win_val.integer,
		align     = align,
		line      = max(line, 1),
		column    = max(column, 0),
		scrolloff = max(scrolloff, 0),
	}
	if _, err := append(&c.markdown.aligns, request); err != nil {
		c.fault = .Out_Of_Memory
		return
	}
	c.events.markdown_align = true
}

// Handles `aiodev_md_floats`: [[hidden_win, ...], [float_win, target_win, ...]].
@(private)
markdown_floats_handle :: proc(c: ^Client, r: ^Msgpack_Reader) {
	params, ok := tuple_open(r)
	if !ok || params.remaining != 2 {return}
	defer _ = tuple_close(&params)
	hidden_hdr, hidden_ok := tuple_next(&params)
	if !hidden_ok || hidden_hdr.kind != .Array {return}
	clear(&c.markdown.hidden_floats)
	for _ in 0 ..< hidden_hdr.count {
		val, err := msgpack_read(r)
		if err != .None {return}
		if val.kind == .Integer {_, _ = append(&c.markdown.hidden_floats, val.integer)}
	}
	anchored_hdr, anchored_ok := tuple_next(&params)
	if !anchored_ok || anchored_hdr.kind != .Array {return}
	clear(&c.markdown.anchored_floats)
	read_count := 0
	for read_count + 2 <= anchored_hdr.count {
		fw, f_err := msgpack_read(r)
		tw, t_err := msgpack_read(r)
		read_count += 2
		if f_err != .None || t_err != .None {return}
		if fw.kind == .Integer && tw.kind == .Integer {
			_, _ = append(&c.markdown.anchored_floats, Markdown_Anchored_Float{fw.integer, tw.integer})
		}
	}
	for read_count < anchored_hdr.count {
		if msgpack_skip(r) != .None {return}
		read_count += 1
	}
	c.markdown.generation += 1
	c.events.markdown_changed = true
}

// --- Outgoing RPC helpers for Markdown windows ---

@(require_results)
markdown_set_global :: proc(c: ^Client, enabled: bool) -> Error {
	prepare(c)
	context.allocator = c.allocator
	c.rich_markdown = enabled
	code :: `vim.g.aiodev_rich_markdown = ...
if _G._aiodev_md_report then _G._aiodev_md_report() end`
	notification_begin(c, "nvim_exec_lua", 2)
	msgpack_write_str(&c.sent, code)
	msgpack_write_array(&c.sent, 1)
	msgpack_write_bool(&c.sent, enabled)
	return transmit(c)
}

@(require_results)
markdown_toggle_current :: proc(c: ^Client) -> Error {
	prepare(c)
	context.allocator = c.allocator
	code :: `vim.w.aiodev_markdown = vim.w.aiodev_markdown == false
if _G._aiodev_md_report then _G._aiodev_md_report() end`
	notification_begin(c, "nvim_exec_lua", 2)
	msgpack_write_str(&c.sent, code)
	msgpack_write_array(&c.sent, 0)
	return transmit(c)
}

// Moves Neovim's cursor in `window` to (line, col) and leaves Visual mode if active.
@(require_results)
markdown_set_cursor :: proc(c: ^Client, window: i64, line, col: int, keep_mode := false) -> Error {
	prepare(c)
	context.allocator = c.allocator
	code :: `local win, line, col, keep = ...
if not vim.api.nvim_win_is_valid(win) then return end
if vim.api.nvim_get_current_win() ~= win then vim.api.nvim_set_current_win(win) end
local mode = vim.api.nvim_get_mode().mode
if not keep and (mode == 'v' or mode == 'V' or mode == '\22') then
	vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes('<Esc>', true, false, true), 'nx', false)
end
local buf = vim.api.nvim_win_get_buf(win)
local max_line = math.max(1, vim.api.nvim_buf_line_count(buf))
local l = math.max(1, math.min(line, max_line))
local text = vim.api.nvim_buf_get_lines(buf, l - 1, l, false)[1] or ''
local max_col = mode:sub(1, 1) == 'i' and #text or math.max(0, #text - 1)
local c_pos = math.max(0, math.min(col, max_col))
vim.api.nvim_win_set_cursor(win, { l, c_pos })
if _G._aiodev_md_report then _G._aiodev_md_report() end`
	notification_begin(c, "nvim_exec_lua", 2)
	msgpack_write_str(&c.sent, code)
	msgpack_write_array(&c.sent, 4)
	msgpack_write_int(&c.sent, window)
	msgpack_write_int(&c.sent, i64(line))
	msgpack_write_int(&c.sent, i64(col))
	msgpack_write_bool(&c.sent, keep_mode)
	return transmit(c)
}

// Selects anchor..head in Neovim Visual mode (characterwise or linewise) inside `window`.
@(require_results)
markdown_select_range :: proc(
	c: ^Client,
	window: i64,
	anchor_line, anchor_col, head_line, head_col: int,
	linewise := false,
) -> Error {
	prepare(c)
	context.allocator = c.allocator
	code :: `local win, al, ac, hl, hc, linewise = ...
if not vim.api.nvim_win_is_valid(win) then return end
if vim.api.nvim_get_current_win() ~= win then vim.api.nvim_set_current_win(win) end
local buf = vim.api.nvim_win_get_buf(win)
local max_line = math.max(1, vim.api.nvim_buf_line_count(buf))
local function clamp_pos(l, col)
	l = math.max(1, math.min(l, max_line))
	local text = vim.api.nvim_buf_get_lines(buf, l - 1, l, false)[1] or ''
	return l, math.max(0, math.min(col, math.max(0, #text - 1)))
end
al, ac = clamp_pos(al, ac)
hl, hc = clamp_pos(hl, hc)
local mode = vim.api.nvim_get_mode().mode
local target = linewise and 'V' or 'v'
if mode ~= target then
	if mode == 'v' or mode == 'V' or mode == '\22' or mode:sub(1, 1) == 'i' then
		vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes('<Esc>', true, false, true), 'nx', false)
	end
	vim.api.nvim_win_set_cursor(win, { al, ac })
	vim.api.nvim_feedkeys(target, 'nx', false)
end
vim.api.nvim_win_set_cursor(win, { hl, hc })
if _G._aiodev_md_report then _G._aiodev_md_report() end`
	notification_begin(c, "nvim_exec_lua", 2)
	msgpack_write_str(&c.sent, code)
	msgpack_write_array(&c.sent, 6)
	msgpack_write_int(&c.sent, window)
	msgpack_write_int(&c.sent, i64(anchor_line))
	msgpack_write_int(&c.sent, i64(anchor_col))
	msgpack_write_int(&c.sent, i64(head_line))
	msgpack_write_int(&c.sent, i64(head_col))
	msgpack_write_bool(&c.sent, linewise)
	return transmit(c)
}

// Double-click: places cursor at (line, col) and selects the inner word (`viw`) in Visual mode.
@(require_results)
markdown_select_word :: proc(c: ^Client, window: i64, line, col: int) -> Error {
	prepare(c)
	context.allocator = c.allocator
	code :: `local win, line, col = ...
if not vim.api.nvim_win_is_valid(win) then return end
if vim.api.nvim_get_current_win() ~= win then vim.api.nvim_set_current_win(win) end
local mode = vim.api.nvim_get_mode().mode
if mode ~= 'n' then
	vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes('<Esc>', true, false, true), 'nx', false)
end
local buf = vim.api.nvim_win_get_buf(win)
local l = math.max(1, math.min(line, math.max(1, vim.api.nvim_buf_line_count(buf))))
local text = vim.api.nvim_buf_get_lines(buf, l - 1, l, false)[1] or ''
local cp = math.max(0, math.min(col, math.max(0, #text - 1)))
vim.api.nvim_win_set_cursor(win, { l, cp })
vim.api.nvim_feedkeys('viw', 'nx', false)
if _G._aiodev_md_report then _G._aiodev_md_report() end`
	notification_begin(c, "nvim_exec_lua", 2)
	msgpack_write_str(&c.sent, code)
	msgpack_write_array(&c.sent, 3)
	msgpack_write_int(&c.sent, window)
	msgpack_write_int(&c.sent, i64(line))
	msgpack_write_int(&c.sent, i64(col))
	return transmit(c)
}

// Triple-click: places cursor on `line` and selects the whole line (`V`) in Visual Line mode.
@(require_results)
markdown_select_line :: proc(c: ^Client, window: i64, line: int) -> Error {
	prepare(c)
	context.allocator = c.allocator
	code :: `local win, line = ...
if not vim.api.nvim_win_is_valid(win) then return end
if vim.api.nvim_get_current_win() ~= win then vim.api.nvim_set_current_win(win) end
local mode = vim.api.nvim_get_mode().mode
if mode ~= 'n' then
	vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes('<Esc>', true, false, true), 'nx', false)
end
local buf = vim.api.nvim_win_get_buf(win)
local l = math.max(1, math.min(line, math.max(1, vim.api.nvim_buf_line_count(buf))))
vim.api.nvim_win_set_cursor(win, { l, 0 })
vim.api.nvim_feedkeys('V', 'nx', false)
if _G._aiodev_md_report then _G._aiodev_md_report() end`
	notification_begin(c, "nvim_exec_lua", 2)
	msgpack_write_str(&c.sent, code)
	msgpack_write_array(&c.sent, 2)
	msgpack_write_int(&c.sent, window)
	msgpack_write_int(&c.sent, i64(line))
	return transmit(c)
}

// Toggles a Markdown checkbox byte via nvim_buf_set_text so it integrates with Neovim's undo tree.
@(require_results)
markdown_toggle_task :: proc(c: ^Client, buffer: i64, line0, col0: int, replacement: u8) -> Error {
	prepare(c)
	context.allocator = c.allocator
	code :: `local buf, line, col, ch = ...
if not vim.api.nvim_buf_is_valid(buf) or not vim.bo[buf].modifiable then return end
local row = vim.api.nvim_buf_get_lines(buf, line, line + 1, false)[1]
if not row or col < 0 or col >= #row then return end
vim.api.nvim_buf_set_text(buf, line, col, line, col + 1, { ch })
vim.api.nvim_buf_call(buf, function() vim.cmd('silent! update') end)
if _G._aiodev_md_report then _G._aiodev_md_report() end`
	notification_begin(c, "nvim_exec_lua", 2)
	msgpack_write_str(&c.sent, code)
	msgpack_write_array(&c.sent, 4)
	msgpack_write_int(&c.sent, buffer)
	msgpack_write_int(&c.sent, i64(line0))
	msgpack_write_int(&c.sent, i64(col0))
	mark := [1]u8{replacement}
	msgpack_write_str(&c.sent, string(mark[:]))
	return transmit(c)
}

// Flushes any pending debounced autosaves on attached rich-Markdown buffers.
@(require_results)
markdown_flush_autosave :: proc(c: ^Client) -> Error {
	prepare(c)
	context.allocator = c.allocator
	code :: `if _G._aiodev_md_flush_all then _G._aiodev_md_flush_all() end`
	notification_begin(c, "nvim_exec_lua", 2)
	msgpack_write_str(&c.sent, code)
	msgpack_write_array(&c.sent, 0)
	return transmit(c)
}
