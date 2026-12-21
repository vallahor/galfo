-- The ordered list of tabs: insert, remove, rename and focus bookkeeping.
local S = require("galfo.state")
local Tab = require("galfo.tab")
local icons = require("galfo.icons")

local api = vim.api
local nvim_buf_get_name = api.nvim_buf_get_name
local nvim_buf_is_valid = api.nvim_buf_is_valid
local nvim_buf_delete = api.nvim_buf_delete
local nvim_buf_line_count = api.nvim_buf_line_count
local nvim_buf_get_lines = api.nvim_buf_get_lines
local nvim_create_buf = api.nvim_create_buf
local nvim_get_current_buf = api.nvim_get_current_buf
local nvim_get_current_win = api.nvim_get_current_win
local nvim_list_bufs = api.nvim_list_bufs
local nvim_list_wins = api.nvim_list_wins
local nvim_win_get_buf = api.nvim_win_get_buf
local nvim_win_set_buf = api.nvim_win_set_buf
local win_findbuf = vim.fn.win_findbuf
local redrawtabline = vim.cmd.redrawtabline

local math_min = math.min
local math_max = math.max
local table_insert = table.insert
local table_remove = table.remove

local bufopt = S.bufopt
local STATES = S.STATES
local I = S.opts
local viewport = S.viewport
local viewport_state = S.viewport_state
local buf_cache = S.buf_cache
local tabs_cache = S.tabs_cache
local buf_index = S.buf_index
local pins = S.pins
local diag_cache = S.diag_cache
local repeated_names = S.repeated_names
local unnamed_bufs = S.unnamed_bufs
local M = {}

--- Update the bufnr -> index map for the positions `from`..`to` (default: to
--- the end). Removed buffers clear their own entry. The total width is kept
--- up to date by `Tab.set_display` and by `remove`/`rename`.
local function reindex(from, to)
	for i = from, to or #buf_cache do
		buf_index[buf_cache[i]] = i
	end
	viewport_state.updated = true
end

--- Rerender the tabs `lo`..`hi` on the next render (their index changed).
--- Pending ranges merge, and the next render clamps them to the tab count.
local function mark_dirty(lo, hi)
	if lo > hi then
		return
	end
	S.dirty_lo = S.dirty_lo and math_min(S.dirty_lo, lo) or lo
	S.dirty_hi = math_max(S.dirty_hi, hi)
end
M.mark_dirty = mark_dirty

--- Refresh every stale tab (off screen when the dirty range was flushed).
local refresh_scheduled = false
local function refresh_stale()
	refresh_scheduled = false
	local changed = false
	for i = 1, #tabs_cache do
		local tab = tabs_cache[i]
		if tab.stale and Tab.set_display(tab) then
			changed = true
		end
	end
	if changed then
		viewport_state.tab_width_changed = true
		redrawtabline()
	end
end

--- Mark the pending dirty range stale. The render refreshes the tabs on
--- screen right away and the rest is refreshed once on the next tick, so a
--- burst of moves/closes rerenders the off-screen tabs only once.
---@return boolean marked
function M.flush_dirty()
	local lo = S.dirty_lo
	if not lo then
		return false
	end
	local hi = math_min(S.dirty_hi, #tabs_cache)
	S.dirty_lo = nil
	S.dirty_hi = 0
	for i = lo, hi do
		Tab.mark_stale(tabs_cache[i])
	end
	if lo <= hi and not refresh_scheduled then
		refresh_scheduled = true
		vim.schedule(refresh_stale)
	end
	return lo <= hi
end

local function refresh_others(entry, buf)
	for b in pairs(entry.bufs) do
		if b ~= buf then
			Tab.refresh(buf_index[b])
		end
	end
end

local function repeated_names_remove(buf, tail)
	local entry = repeated_names[tail]
	if not entry then
		return
	end
	entry.bufs[buf] = nil
	entry.count = entry.count - 1
	if entry.count == 0 then
		repeated_names[tail] = nil
	elseif entry.count == 1 then
		refresh_others(entry, buf)
	end
end

local function repeated_names_insert(buf, tail)
	local entry = repeated_names[tail]
	if not entry then
		entry = { count = 0, bufs = {} }
		repeated_names[tail] = entry
	end
	if not entry.bufs[buf] then
		entry.bufs[buf] = true
		entry.count = entry.count + 1
		if entry.count == 2 then
			refresh_others(entry, buf)
		end
	end
end

--- Rebuild the tab of `buf` after its name changed.
function M.rename(buf)
	local index = buf_index[buf]
	if not index then
		return
	end
	local old_tab = tabs_cache[index]
	if old_tab.icon then
		icons.release(old_tab.ext)
	end
	local tail = old_tab.tail
	local dir, new_tail, ext = I.resolve_buf_name(buf)
	unnamed_bufs[buf] = nvim_buf_get_name(buf) == "" or nil
	if not I.always_show_path and tail ~= new_tail then
		repeated_names_remove(buf, tail)
		repeated_names_insert(buf, new_tail)
	end
	viewport.total_tabs_width = viewport.total_tabs_width - old_tab.width
	local tab = Tab.build(buf, dir, new_tail, ext)
	Tab.set_display(tab)
	tabs_cache[index] = tab
	viewport_state.updated = true
end

function M.insert(buf)
	local dir, tail, ext = I.resolve_buf_name(buf)
	unnamed_bufs[buf] = nvim_buf_get_name(buf) == "" or nil
	if not I.always_show_path then
		repeated_names_insert(buf, tail)
	end
	local tab = Tab.build(buf, dir, tail, ext)
	Tab.set_display(tab)
	buf_cache[#buf_cache + 1] = buf
	tabs_cache[#tabs_cache + 1] = tab
	viewport_state.tab_width_changed = true
	reindex(#buf_cache)
end

function M.init_bufs(bufs)
	bufs = bufs or nvim_list_bufs()
	for i = 1, #bufs do
		local buf = bufs[i]
		if bufopt(buf, "buflisted") and nvim_buf_is_valid(buf) and not buf_index[buf] then
			M.insert(buf)
		end
	end

	local current_buf = nvim_get_current_buf()
	if buf_index[current_buf] then
		viewport.buf = current_buf
	end
end

--- Move the tab at `from` to `to`, shifting the tabs in between.
function M.move(from, to)
	table_insert(buf_cache, to, table_remove(buf_cache, from))
	table_insert(tabs_cache, to, table_remove(tabs_cache, from))
	local lo, hi = math_min(from, to), math_max(from, to)
	reindex(lo, hi)
	if I.dynamic.index then
		mark_dirty(lo, hi)
	end
end

---@param replace_windows boolean? move windows showing bufnr to a neighbor tab
function M.remove(bufnr, replace_windows)
	local index = buf_index[bufnr]
	if not index then
		return
	end

	local tab = tabs_cache[index]
	if tab.icon then
		icons.release(tab.ext)
	end
	repeated_names_remove(bufnr, tab.tail)

	table_remove(tabs_cache, index)
	table_remove(buf_cache, index)
	viewport.total_tabs_width = viewport.total_tabs_width - tab.width

	buf_index[bufnr] = nil
	diag_cache[bufnr] = nil
	pins[bufnr] = nil
	unnamed_bufs[bufnr] = nil
	if S.focused_buf == bufnr then
		S.focused_buf = nil
	end
	reindex(index)

	viewport_state.tab_width_changed = true

	if index == viewport.lo - 1 then
		viewport.lo = math_max(1, viewport.lo - 1)
		viewport.left_reserved = 0
	end

	-- Only close_tab moves the windows. On BufDelete Vim already handled them;
	-- switching a window or creating a buffer there cancels Vim's reuse of an
	-- empty [No Name] buffer on :edit and leaves orphan [No Name] buffers.
	local wins = replace_windows and win_findbuf(bufnr) or {}
	if #wins > 0 then
		---@type integer
		local replacement = buf_cache[index] or buf_cache[index - 1]
		if not replacement then
			local bufs = nvim_list_bufs()
			for i = 1, #bufs do
				local buf = bufs[i]
				if
					buf ~= bufnr
					and bufopt(buf, "buflisted")
					and nvim_buf_is_valid(buf)
					and nvim_buf_get_name(buf) == ""
				then
					replacement = buf
					break
				end
			end
			if not replacement then
				replacement = nvim_create_buf(true, false)
			end
		end

		local cur_win = nvim_get_current_win()
		for i = 1, #wins do
			local win = wins[i]
			nvim_win_set_buf(win, replacement)
			I.on_buf_replaced(cur_win, win)
		end
	end

	if I.dynamic.index then
		mark_dirty(index, #tabs_cache)
	end
end

--- Batch-remove buffers in O(N), with a single reindex and window replacement pass.
---@param bufs integer[]
---@param replace_windows boolean? move windows showing removed bufs to a surviving tab
function M.remove_many(bufs, replace_windows)
	local to_remove = {}
	local count = 0
	local min_index = #buf_cache + 1
	local removed_before_lo = 0

	for i = 1, #bufs do
		local bufnr = bufs[i]
		local index = buf_index[bufnr]
		if index and not to_remove[bufnr] then
			to_remove[bufnr] = true
			count = count + 1
			if index < min_index then
				min_index = index
			end
			if index < viewport.lo then
				removed_before_lo = removed_before_lo + 1
			end
		end
	end
	if count == 0 then
		return
	end

	local affected_tails = {}
	for bufnr in pairs(to_remove) do
		local index = buf_index[bufnr]
		local tab = tabs_cache[index]
		if tab.icon then
			icons.release(tab.ext)
		end
		local entry = repeated_names[tab.tail]
		if entry and entry.bufs[bufnr] then
			entry.bufs[bufnr] = nil
			entry.count = entry.count - 1
			if entry.count == 0 then
				repeated_names[tab.tail] = nil
				affected_tails[tab.tail] = nil
			elseif entry.count == 1 then
				affected_tails[tab.tail] = entry
			end
		end
		viewport.total_tabs_width = viewport.total_tabs_width - tab.width
		buf_index[bufnr] = nil
		diag_cache[bufnr] = nil
		pins[bufnr] = nil
		unnamed_bufs[bufnr] = nil
	end
	if S.focused_buf and to_remove[S.focused_buf] then
		S.focused_buf = nil
	end

	local n = #buf_cache
	local write = min_index
	for read = min_index, n do
		local b = buf_cache[read]
		if not to_remove[b] then
			buf_cache[write] = b
			tabs_cache[write] = tabs_cache[read]
			buf_index[b] = write
			write = write + 1
		end
	end
	for i = write, n do
		buf_cache[i] = nil
		tabs_cache[i] = nil
	end

	for _, entry in pairs(affected_tails) do
		if entry.count == 1 then
			for b in pairs(entry.bufs) do
				Tab.refresh(buf_index[b])
			end
		end
	end

	viewport_state.tab_width_changed = true
	viewport_state.updated = true

	if removed_before_lo > 0 then
		viewport.lo = math_max(1, viewport.lo - removed_before_lo)
		viewport.left_reserved = 0
	end

	if replace_windows then
		local wins_to_replace = {}
		local all_wins = nvim_list_wins()
		for i = 1, #all_wins do
			local win = all_wins[i]
			if to_remove[nvim_win_get_buf(win)] then
				wins_to_replace[#wins_to_replace + 1] = win
			end
		end
		if #wins_to_replace > 0 then
			local replacement = buf_cache[min_index] or buf_cache[min_index - 1]
			if not replacement then
				local all_bufs = nvim_list_bufs()
				for i = 1, #all_bufs do
					local buf = all_bufs[i]
					if
						not to_remove[buf]
						and bufopt(buf, "buflisted")
						and nvim_buf_is_valid(buf)
						and nvim_buf_get_name(buf) == ""
					then
						replacement = buf
						break
					end
				end
				if not replacement then
					replacement = nvim_create_buf(true, false)
				end
			end

			local cur_win = nvim_get_current_win()
			for i = 1, #wins_to_replace do
				local win = wins_to_replace[i]
				nvim_win_set_buf(win, replacement)
				I.on_buf_replaced(cur_win, win)
			end
		end
	end

	if I.dynamic.index then
		mark_dirty(min_index, #tabs_cache)
	end
end

---@return boolean width_changed
function M.unfocus()
	local index = S.focused_buf and buf_index[S.focused_buf]
	S.focused_buf = nil
	if not index then
		return false
	end
	local tab = tabs_cache[index]
	if not tab or tab.visibility == STATES.VISIBLE then
		return false
	end
	tab.visibility = STATES.VISIBLE
	return Tab.set_display(tab)
end

---@return integer
function M.current_index()
	return buf_index[viewport.buf] or math_min(viewport.index or 1, #buf_cache)
end

--- Mark a visible tab for redraw after its render changed.
function M.redraw_tab(index, width_changed)
	if viewport.lo <= index and index <= viewport.hi then
		if width_changed then
			viewport_state.tab_width_changed = true
		else
			viewport_state.simple_redraw = true
		end
		redrawtabline()
		return true
	end
	return false
end

local function is_empty(buf)
	local lines = nvim_buf_line_count(buf)
	return lines == 0 or (lines == 1 and nvim_buf_get_lines(buf, 0, 1, false)[1] == "")
end
M.is_empty = is_empty

-- Delete [No Name] buffers that are empty, hidden and not pinned. Runs after a
-- file is shown, so an empty scratch buffer does not stay as an extra tab.
-- A buffer with text stays, even when Vim does not reuse it.
function M.delete_empty_unnamed()
	if not S.cleanup_scheduled then
		return false
	end
	S.cleanup_scheduled = false
	if next(unnamed_bufs) == nil then
		return false
	end
	local deleted = false
	for buf in pairs(unnamed_bufs) do
		if not nvim_buf_is_valid(buf) or nvim_buf_get_name(buf) ~= "" then
			unnamed_bufs[buf] = nil
		elseif
			not pins[buf]
			and bufopt(buf, "buftype") == ""
			and #win_findbuf(buf) == 0
			and is_empty(buf)
		then
			unnamed_bufs[buf] = nil
			nvim_buf_delete(buf, { force = true })
			deleted = true
		end
	end
	return deleted
end

function M.execute_buf_queue()
	local queue = I.buf_queue
	if #queue == 0 then
		return
	end
	I.buf_queue = {}
	local cleanup = S.cleanup_scheduled
	-- Drop hidden empty [No Name] tabs before inserting the new file and
	-- redrawing, so the tabline replaces [No Name] in place without a flicker.
	M.delete_empty_unnamed()
	local ignore = I.ignore
	for i = 1, #queue do
		local buf = queue[i]
		if
			nvim_buf_is_valid(buf)
			and not buf_index[buf]
			and bufopt(buf, "buflisted")
			and not ignore.buftypes[bufopt(buf, "buftype")]
			and not ignore.filetypes[bufopt(buf, "filetype")]
			and not ignore.bufnames[nvim_buf_get_name(buf)]
		then
			M.insert(buf)
		end
	end
	if cleanup and next(unnamed_bufs) ~= nil then
		S.cleanup_scheduled = true
		M.delete_empty_unnamed()
	end
	redrawtabline()
end

return M
