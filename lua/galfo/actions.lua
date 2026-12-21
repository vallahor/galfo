-- User actions: navigation, reordering, closing and pinning tabs.
local S = require("galfo.state")
local Tab = require("galfo.tab")
local tabline = require("galfo.tabline")

local bit = require("bit")
local band, rshift = bit.band, bit.rshift

local api = vim.api
local nvim_set_current_buf = api.nvim_set_current_buf
local nvim_get_current_buf = api.nvim_get_current_buf
local nvim_buf_is_valid = api.nvim_buf_is_valid
local nvim_buf_get_name = api.nvim_buf_get_name
local nvim_buf_delete = api.nvim_buf_delete
local nvim_buf_call = api.nvim_buf_call
local redrawtabline = vim.cmd.redrawtabline

local bufopt = S.bufopt
local set_bufopt = S.set_bufopt
local I = S.opts
local viewport = S.viewport
local viewport_state = S.viewport_state
local sidebar = S.sidebar
local buf_cache = S.buf_cache
local tabs_cache = S.tabs_cache
local buf_index = S.buf_index
local pins = S.pins

local current_index = tabline.current_index

local M = {}

local function focus(buf)
	nvim_set_current_buf(buf)
end

function M.prev_tab()
	if sidebar.focus then
		return
	end
	local i = current_index()
	if i > 1 then
		focus(buf_cache[i - 1])
	end
end

function M.next_tab()
	if sidebar.focus then
		return
	end
	local i = current_index()
	if i < #buf_cache then
		focus(buf_cache[i + 1])
	end
end

function M.prev_tab_cycle()
	if sidebar.focus or #buf_cache == 0 then
		return
	end
	focus(buf_cache[((current_index() - 2) % #buf_cache) + 1])
end

function M.next_tab_cycle()
	if sidebar.focus or #buf_cache == 0 then
		return
	end
	focus(buf_cache[(current_index() % #buf_cache) + 1])
end

function M.move_to_begin()
	if sidebar.focus or #buf_cache == 0 then
		return
	end
	focus(buf_cache[1])
end

function M.move_to_end()
	if sidebar.focus or #buf_cache == 0 then
		return
	end
	focus(buf_cache[#buf_cache])
end

function M.focus_by_index(index)
	local buf = buf_cache[index]
	if buf then
		focus(buf)
	end
end

local function swap(i, j)
	buf_cache[i], buf_cache[j] = buf_cache[j], buf_cache[i]
	tabs_cache[i], tabs_cache[j] = tabs_cache[j], tabs_cache[i]
	buf_index[buf_cache[i]] = i
	buf_index[buf_cache[j]] = j

	if I.dynamic.index then
		Tab.rerender(tabs_cache[i])
		Tab.rerender(tabs_cache[j])

		local tab_i_changed = Tab.set_display(tabs_cache[i])
		local tab_j_changed = Tab.set_display(tabs_cache[j])

		if tab_i_changed or tab_j_changed then
			viewport_state.tab_width_changed = true
		else
			viewport_state.simple_redraw = true
		end
	end

	viewport.index = j
	viewport_state.updated = true
	redrawtabline()
end

--- Move the current tab to `to` (the shifted tabs rerender on the next render).
local function move_current(to)
	tabline.move(current_index(), to)
	viewport.index = to
	viewport_state.tab_width_changed = true
	viewport_state.updated = true
	redrawtabline()
end

function M.move_tab_begin()
	if sidebar.focus then
		return
	end
	if current_index() > 1 then
		move_current(1)
	end
end

function M.move_tab_end()
	if sidebar.focus then
		return
	end
	if current_index() < #buf_cache then
		move_current(#buf_cache)
	end
end

function M.move_tab_left()
	if sidebar.focus then
		return
	end
	local i = current_index()
	if i > 1 then
		swap(i, i - 1)
	end
end

function M.move_tab_right()
	if sidebar.focus then
		return
	end
	local i = current_index()
	if i < #buf_cache then
		swap(i, i + 1)
	end
end

function M.move_tab_left_cycle()
	if sidebar.focus then
		return
	end
	local i = current_index()
	if i > 1 then
		swap(i, i - 1)
	else
		M.move_tab_end()
	end
end

function M.move_tab_right_cycle()
	if sidebar.focus then
		return
	end
	local i = current_index()
	if i < #buf_cache then
		swap(i, i + 1)
	else
		M.move_tab_begin()
	end
end

--- Confirm saving/discarding a modified buffer. Returns true if closing should proceed.
local function confirm_close(bufnr, force)
	if force or not bufopt(bufnr, "modified") then
		return true
	end
	local choice = vim.fn.confirm("Unsaved changes:", "&Save\n&Discard\n&Cancel", 1)
	if choice == 1 then
		local ok, err = pcall(nvim_buf_call, bufnr, function()
			vim.cmd.write()
		end)
		if not ok then
			-- Keep the buffer: closing it now would drop the unsaved changes.
			local msg = tostring(err)
			vim.notify(msg:match("E%d+:[^\n]*") or msg, vim.log.levels.ERROR)
			return false
		end
		return true
	elseif choice == 2 then
		return true
	end
	return false
end

local function delete_buf(bufnr)
	if not nvim_buf_is_valid(bufnr) then
		return
	end
	if I.should_quit[bufopt(bufnr, "filetype")] then
		vim.cmd.q()
	else
		nvim_buf_delete(bufnr, { force = true })
	end
end

function M.close_tab(bufnr, force)
	bufnr = bufnr == 0 and nvim_get_current_buf() or bufnr
	if not buf_index[bufnr] or pins[bufnr] then
		return
	end
	if not confirm_close(bufnr, force) then
		return
	end

	tabline.remove(bufnr, true)
	delete_buf(bufnr)
end

local function close_many(candidates, force)
	local to_close = {}
	for i = 1, #candidates do
		local bufnr = candidates[i]
		if buf_index[bufnr] and not pins[bufnr] and confirm_close(bufnr, force) then
			to_close[#to_close + 1] = bufnr
		end
	end
	if #to_close == 0 then
		return
	end
	tabline.remove_many(to_close, true)
	for i = 1, #to_close do
		delete_buf(to_close[i])
	end
end

function M.close_tab_left(force)
	local index = buf_index[nvim_get_current_buf()]
	if index then
		M.close_tab(buf_cache[index - 1], force)
	end
end

function M.close_tab_right(force)
	local index = buf_index[nvim_get_current_buf()]
	if index then
		M.close_tab(buf_cache[index + 1], force)
	end
end

function M.close_all_tab_left(force)
	local index = buf_index[nvim_get_current_buf()]
	if not index or index <= 1 then
		return
	end
	local candidates = {}
	for i = 1, index - 1 do
		candidates[#candidates + 1] = buf_cache[i]
	end
	close_many(candidates, force)
end

function M.close_all_tab_right(force)
	local index = buf_index[nvim_get_current_buf()]
	if not index or index >= #buf_cache then
		return
	end
	local candidates = {}
	for i = index + 1, #buf_cache do
		candidates[#candidates + 1] = buf_cache[i]
	end
	close_many(candidates, force)
end

function M.close_all_tabs(force)
	local candidates = {}
	for i = 1, #buf_cache do
		candidates[i] = buf_cache[i]
	end
	close_many(candidates, force)
end

function M.close_all_tabs_ignore_pinned(force)
	S.clear(pins)
	M.close_all_tabs(force)
end

function M.toggle_pin(bufnr)
	bufnr = bufnr == 0 and nvim_get_current_buf() or bufnr
	local index = buf_index[bufnr]
	if not index then
		return
	end

	pins[bufnr] = not pins[bufnr] and true or nil

	-- If not do this when pinning the first Scratch buffer
	-- the next buffer open, opens in that tab.
	-- Better than spread the logic across autocmds.
	if nvim_buf_get_name(bufnr) == "" then
		if pins[bufnr] then
			set_bufopt(bufnr, "modified", true)
		elseif api.nvim_buf_line_count(bufnr) == 1 and api.nvim_buf_get_lines(bufnr, 0, 1, false)[1] == "" then
			-- Unpinned and still empty: drop the 'modified' flag set by the pin.
			set_bufopt(bufnr, "modified", false)
		end
	end

	local tab = tabs_cache[index]
	Tab.rerender(tab)
	tabline.redraw_tab(index, Tab.set_display(tab))
end

-- Click handlers, called from the tabline through `v:lua`.

function M.on_component_click(id, clicks, button, mods)
	local bufnr = rshift(id, 16)
	if not buf_index[bufnr] then
		return
	end
	local comp = I.tabs[band(id, 0xFFFF)]
	local handler = comp and comp.on_click
	if handler then
		handler(bufnr, clicks, button, mods)
	end
end

function M.on_tab_click(bufnr, clicks, button, mods)
	local handler = buf_index[bufnr] and I.tab.on_click
	if not handler then
		return
	end
	handler({
		bufnr = bufnr,
		focus = function()
			nvim_set_current_buf(bufnr)
		end,
		close = function(force)
			M.close_tab(bufnr, force)
		end,
		toggle_pin = function()
			M.toggle_pin(bufnr)
		end,
	}, clicks, button, mods)
end

return M
