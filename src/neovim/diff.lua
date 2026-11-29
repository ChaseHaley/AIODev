-- The Neovim of an Agent changes pane's Focus mode (WORK-550). It shows one file at a time: the before
-- side in a read-only scratch window on the left, the after side on the right, both in Neovim's own diff
-- mode. The after side is the work tree's file whenever it is that file, so editing, :w, Treesitter and
-- language servers work as in any Neovim; otherwise it is a read-only snapshot. AIODev loads this once
-- per Neovim as the global aiodev_diff, then calls show for every file and every refresh, and checktime
-- when the file may have changed on disk.
local M = {}

local channel
for _, chan in ipairs(vim.api.nvim_list_chans()) do
	if chan.client and chan.client.name == 'aiodev' then channel = chan.id end
end

-- The two scratch buffers, the two windows, the path the diff names the shown file by, and the work
-- tree's file the right window shows (nil for a snapshot).
local s = {}

local function valid(win)
	return win ~= nil and vim.api.nvim_win_is_valid(win)
end

-- Lines the diff marks in a window; -1 for a file too long to count on every update.
local function changed(win)
	if not valid(win) then return 0 end
	return vim.api.nvim_win_call(win, function()
		local last = vim.fn.line('$')
		if last > 20000 then return -1 end
		local count = 0
		for line = 1, last do
			if vim.fn.diff_hlID(line, 1) ~= 0 then count = count + 1 end
		end
		return count
	end)
end

-- What the diff shows, for AIODev's harness: the right window's buffer, whether it is a snapshot, the
-- windows in diff mode, the lines marked on each side and the right buffer's 'fileformat'.
local pending = false
local function report()
	pending = false
	if not channel then return end
	local buf = valid(s.right) and vim.api.nvim_win_get_buf(s.right) or nil
	local windows = 0
	for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
		if vim.wo[win].diff then windows = windows + 1 end
	end
	vim.rpcnotify(channel, 'aiodev_diff', buf and vim.api.nvim_buf_get_name(buf) or '', s.file == nil, windows,
		changed(s.left), changed(s.right), buf and vim.bo[buf].fileformat or '')
end

local function later()
	if pending then return end
	pending = true
	vim.schedule(report)
end

-- Splits text as Neovim reads a file with 'fileformats' dos,unix: when every line ends in CRLF the lines
-- lose the CR and the format is dos, so a CRLF blob and the CRLF file it came from diff as equal.
local function split(text)
	local format = 'unix'
	if text:find('\r\n', 1, true) and not text:gsub('\r\n', ''):find('\n', 1, true) then format = 'dos' end
	local lines = vim.split(text, format == 'dos' and '\r\n' or '\n', {plain = true})
	if #lines > 1 and lines[#lines] == '' then table.remove(lines) end
	return lines, format
end

-- Treesitter colours a scratch buffer as it colours the file beside it: always beside a snapshot, and
-- beside the work tree's file only when the user's setup started Treesitter there, so both sides look
-- alike. Without a parser, or without Treesitter, the filetype's syntax colours it. A scratch buffer has
-- no language server.
local function highlight(buf, filetype, wanted)
	local lang = filetype ~= '' and (vim.treesitter.language.get_lang(filetype) or filetype) or nil
	local active = vim.treesitter.highlighter.active[buf] ~= nil
	if wanted and lang and active and vim.b[buf].aiodev_lang == lang then return end
	if active then pcall(vim.treesitter.stop, buf) end
	vim.b[buf].aiodev_lang = nil
	if wanted and lang and pcall(vim.treesitter.start, buf, lang) then vim.b[buf].aiodev_lang = lang end
end

local function scratch(buf)
	if buf and vim.api.nvim_buf_is_valid(buf) then return buf end
	buf = vim.api.nvim_create_buf(false, true)
	vim.bo[buf].bufhidden = 'hide'
	return buf
end

-- Puts text in a read-only scratch buffer named `name`, in `format` when given, with the filetype `path`
-- has and Treesitter when `treesitter`.
local function fill(buf, name, path, text, format, treesitter)
	local lines, detected = split(text)
	vim.bo[buf].readonly = false
	vim.bo[buf].modifiable = true
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
	vim.bo[buf].fileformat = format or detected
	vim.bo[buf].modified = false
	vim.bo[buf].modifiable = false
	vim.bo[buf].readonly = true
	if vim.api.nvim_buf_get_name(buf) ~= name then pcall(vim.api.nvim_buf_set_name, buf, name) end
	local filetype = vim.filetype.match({filename = path, buf = buf}) or ''
	if vim.bo[buf].filetype ~= filetype then vim.bo[buf].filetype = filetype end
	highlight(buf, filetype, treesitter)
end

-- A normal window of the current tab page to build the diff in: the right window while it is there.
local function home()
	if valid(s.right) and vim.api.nvim_win_get_tabpage(s.right) == vim.api.nvim_get_current_tabpage() then
		return s.right
	end
	for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
		if vim.api.nvim_win_get_config(win).relative == '' then return win end
	end
	return vim.api.nvim_get_current_win()
end

-- The after side as the right window's buffer: the work tree's file, loaded as Neovim loads any file so
-- the user's filetype, Treesitter and language server setup apply, or the snapshot scratch buffer.
local function after_buffer(path, file, after)
	if file then
		local buf = vim.fn.bufadd(file)
		vim.bo[buf].buflisted = true
		vim.fn.bufload(buf)
		return buf
	end
	s.after = scratch(s.after)
	fill(s.after, 'aiodev://after/' .. path, path, after, nil, true)
	return s.after
end

-- Lays the tab page out again: the before window left of the after window, both in diff mode, with the
-- cursor in the after window at `line`.
local function arrange(buf, line)
	vim.api.nvim_set_current_win(home())
	vim.cmd('silent! diffoff!')
	vim.cmd('silent! only!')
	local right = vim.api.nvim_get_current_win()
	vim.cmd('silent hide buffer ' .. buf)
	vim.cmd('silent leftabove vertical split')
	local left = vim.api.nvim_get_current_win()
	vim.cmd('silent hide buffer ' .. s.before)
	vim.cmd('diffthis')
	vim.api.nvim_set_current_win(right)
	vim.cmd('diffthis')
	s.left, s.right = left, right
	if line > 0 then
		vim.api.nvim_win_set_cursor(right, {math.min(line, vim.api.nvim_buf_line_count(buf)), 0})
		vim.cmd('normal! zz')
	end
end

-- Shows `path` (as the diff names it): `before` is the before side's text, nil to keep the one shown;
-- `file` the work tree's file the after side is, else nil and `after` the snapshot's text; `line` the after
-- side's first changed line, or 0 to refresh the file shown without moving the windows or the cursor. A
-- refresh refills the scratch buffers and reloads the file only while it has no unsaved changes, so the
-- user's edits are never dropped.
function M.show(path, before, file, after, line)
	-- A nil argument of nvim_exec_lua arrives as vim.NIL.
	if before == vim.NIL then before = nil end
	if file == vim.NIL then file = nil end
	local same = s.path == path and s.file == file
	s.before = scratch(s.before)
	local buf = after_buffer(path, file, after)
	if file and same then M.checktime() end
	local format = vim.bo[buf].fileformat
	if before then
		local treesitter = file == nil or vim.treesitter.highlighter.active[buf] ~= nil
		fill(s.before, 'aiodev://before/' .. path, path, before, format, treesitter)
	elseif vim.bo[s.before].fileformat ~= format then
		vim.bo[s.before].modifiable = true
		vim.bo[s.before].fileformat = format
		vim.bo[s.before].modified = false
		vim.bo[s.before].modifiable = false
	end
	s.path, s.file = path, file
	if line > 0 or not same then
		arrange(buf, line)
	else
		for _, win in ipairs({s.left, s.right}) do
			if valid(win) and vim.wo[win].diff then
				vim.api.nvim_win_call(win, function() vim.cmd('diffupdate') end)
				break
			end
		end
	end
	later()
end

-- Reloads the work tree's file the after side is when it changed on disk and has no unsaved changes; a
-- changed buffer keeps the user's edits, and Neovim warns when it is written.
function M.checktime()
	if not s.file then return end
	local buf = vim.fn.bufnr(s.file)
	if buf < 1 or vim.bo[buf].modified or not vim.uv.fs_stat(s.file) then return end
	vim.cmd('silent! checktime ' .. buf)
end

vim.o.showtabline = 0
vim.o.swapfile = false
vim.o.autoread = true
local options = 'internal,filler,closeoff,indent-heuristic,algorithm:histogram,linematch:40'
if not pcall(function() vim.o.diffopt = options .. ',inline:char' end) then vim.o.diffopt = options end
local group = vim.api.nvim_create_augroup('aiodev_diff', {clear = true})
-- Another Neovim may have the file open; the diff edits it without asking about that one's swap file.
vim.api.nvim_create_autocmd('SwapExists', {group = group, callback = function() vim.v.swapchoice = 'e' end})
vim.api.nvim_create_autocmd({'DiffUpdated', 'BufWritePost', 'FileChangedShellPost', 'WinClosed'}, {
	group = group,
	callback = later,
})

_G.aiodev_diff = M
