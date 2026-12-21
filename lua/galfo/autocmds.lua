local S = require("galfo.state")
local Tab = require("galfo.tab")
local tabline = require("galfo.tabline")
local sidebar_mod = require("galfo.sidebar")
local hl = require("galfo.highlights")
local icons = require("galfo.icons")

local api = vim.api
local nvim_create_augroup = api.nvim_create_augroup
local nvim_create_autocmd = api.nvim_create_autocmd
local nvim_buf_is_valid = api.nvim_buf_is_valid
local nvim_buf_get_name = api.nvim_buf_get_name
local nvim_get_current_buf = api.nvim_get_current_buf
local nvim_get_current_win = api.nvim_get_current_win
local nvim_win_is_valid = api.nvim_win_is_valid
local nvim_get_option_value = api.nvim_get_option_value
local diagnostic_count = vim.diagnostic.count
local redrawtabline = vim.cmd.redrawtabline

local bufopt = S.bufopt
local STATES = S.STATES
local I = S.opts
local viewport = S.viewport
local viewport_state = S.viewport_state
local sidebar = S.sidebar
local sidebar_filetypes = S.sidebar_filetypes
local tabs_cache = S.tabs_cache
local buf_index = S.buf_index
local pins = S.pins
local diag_cache = S.diag_cache
local unnamed_bufs = S.unnamed_bufs
local M = {}

local diag_to_state = {
	[vim.diagnostic.severity.ERROR] = STATES.ERROR,
	[vim.diagnostic.severity.WARN] = STATES.WARN,
	[vim.diagnostic.severity.INFO] = STATES.INFO,
	[vim.diagnostic.severity.HINT] = STATES.HINT,
}

---@param old table<integer, integer>?
---@param new table<integer, integer>
local function same_diag_counts(old, new)
	if not old then
		return next(new) == nil
	end
	for severity = 1, 4 do
		if (old[severity] or 0) ~= (new[severity] or 0) then
			return false
		end
	end
	return true
end

local function resolve_severity(diags)
	if not diags then
		return 0
	end
	local order = I.diag_order
	for i = 1, #order do
		local diag = order[i]
		if (diags[diag] or 0) > 0 then
			return diag_to_state[diag]
		end
	end
	return 0
end

local function schedule_cleanup()
	if tabline.delete_empty_unnamed() then
		redrawtabline()
	end
end

local function setup_buffers(group)
	-- Queue on BufAdd as well as BufWinEnter. Some pickers (for example fff)
	-- bulk-open files with bufadd() and never display every added buffer in a
	-- window. Defer filtering so the creator can finish setting 'buflisted',
	-- 'buftype', and 'filetype' before `config.ignore` is evaluated.
	nvim_create_autocmd({ "BufAdd", "BufWinEnter" }, {
		group = group,
		callback = function(ev)
			local buf = ev.buf
			if not nvim_buf_is_valid(buf) then
				return
			end
			local is_win_enter = ev.event == "BufWinEnter"
			local listed

			if not buf_index[buf] then
				listed = bufopt(buf, "buflisted")
				if not is_win_enter or listed then
					if I.restoring_session and listed then
						tabline.insert(buf)
					else
						local queue = I.buf_queue
						queue[#queue + 1] = buf
						if #queue == 1 then
							vim.schedule(tabline.execute_buf_queue)
						end
					end
				end
			end

			if is_win_enter and not S.cleanup_scheduled and (next(unnamed_bufs) ~= nil or #I.buf_queue > 0) then
				if listed == nil then
					listed = bufopt(buf, "buflisted")
				end
				if listed and bufopt(buf, "buftype") == "" and nvim_buf_get_name(buf) ~= "" then
					S.cleanup_scheduled = true
					if #I.buf_queue == 0 then
						vim.schedule(schedule_cleanup)
					end
				end
			end
		end,
	})

	nvim_create_autocmd("BufEnter", {
		group = group,
		callback = function(ev)
			local buf = ev.buf
			if buf == S.focused_buf and not sidebar.focus then
				viewport.buf = buf
				return
			end
			if S.focused_buf ~= buf and tabline.unfocus() then
				viewport_state.tab_width_changed = true
			end
			viewport.buf = buf

			if sidebar.enabled and not buf_index[buf] and sidebar_filetypes[bufopt(buf, "filetype")] then
				sidebar.winnr = ev.win or nvim_get_current_win()
			else
				sidebar.focus = false
			end

			viewport_state.updated = true
		end,
	})

	-- A wiped buffer is gone, even when pinned: drop its tab.
	nvim_create_autocmd("BufWipeout", {
		group = group,
		callback = function(ev)
			if not buf_index[ev.buf] then
				return
			end
			pins[ev.buf] = nil
			tabline.remove(ev.buf)
		end,
	})

	nvim_create_autocmd("BufDelete", {
		group = group,
		callback = function(ev)
			if not buf_index[ev.buf] or pins[ev.buf] then
				return
			end
			tabline.remove(ev.buf)
		end,
	})

	nvim_create_autocmd("BufFilePost", {
		group = group,
		callback = function(ev)
			tabline.rename(ev.buf)
		end,
	})

	nvim_create_autocmd("DirChanged", {
		group = group,
		callback = S.refresh_cwd,
	})

	nvim_create_autocmd("ColorScheme", {
		group = group,
		callback = function()
			hl.clear_cache()
			icons.clear_cache()
			if not S.HAS_HL_STACK and #tabs_cache > 0 then
				tabline.mark_dirty(1, #tabs_cache)
				viewport_state.updated = true
				redrawtabline()
			end
		end,
	})
end

local function setup_modified(group)
	local modified_opts = { buf = 0 }

	local function on_modified_changed(ev)
		local bufnr = ev.buf ~= 0 and ev.buf or nvim_get_current_buf()
		local index = buf_index[bufnr]
		if not index then
			return
		end

		local tab = tabs_cache[index]

		-- Typing in Insert mode can only set 'modified'; undo goes through TextChanged.
		if ev.event == "TextChangedI" and tab.modified ~= 0 then
			return
		end

		modified_opts.buf = bufnr
		local modified = nvim_get_option_value("modified", modified_opts) and STATES.MODIFIED or 0
		if tab.modified == modified then
			return
		end

		tab.modified = modified
		Tab.rerender(tab)
		tabline.redraw_tab(index, Tab.set_display(tab))
	end

	if vim.fn.exists("##BufModifiedSet") == 1 then
		nvim_create_autocmd("BufModifiedSet", { group = group, callback = on_modified_changed })
	else
		-- Nvim 0.13 removed BufModifiedSet. OptionSet does not fire for every
		-- 'modified' change, so the text and write events cover the rest.
		nvim_create_autocmd("OptionSet", { group = group, pattern = "modified", callback = on_modified_changed })
		nvim_create_autocmd(
			{ "TextChanged", "TextChangedI", "BufWritePost", "BufReadPost" },
			{ group = group, callback = on_modified_changed }
		)
	end
end

local function setup_diagnostics(group)
	nvim_create_autocmd("DiagnosticChanged", {
		group = group,
		callback = function(ev)
			local index = buf_index[ev.buf]
			if not index then
				return
			end

			local old_counts = diag_cache[ev.buf]
			local new_counts = diagnostic_count(ev.buf, I.diag_filter)
			diag_cache[ev.buf] = new_counts

			local tab = tabs_cache[index]
			local new_severity = resolve_severity(new_counts)
			local severity_changed = tab.severity ~= new_severity
			-- Dynamic components show the counts, so they need a new render
			-- even when the severity stays the same.
			local dynamic = I.dynamic.diagnostics
			local counts_changed = next(dynamic) ~= nil and not same_diag_counts(old_counts, new_counts)

			if counts_changed then
				-- Invalidate without reading: reading would render the state only to drop it.
				Tab.invalidate_states(tab, dynamic)
			end

			if not (severity_changed or counts_changed) then
				return
			end

			tab.severity = new_severity

			-- Off-screen tabs defer display recomputation until scrolled into view.
			if index < viewport.lo - 1 or index > viewport.hi + 1 then
				tab.stale = true
				return
			end

			local width_changed = Tab.set_display(tab)

			if tabline.redraw_tab(index, width_changed) then
				return
			end
			if viewport.lo - 1 == index and viewport.left_reserved > 0 then
				viewport_state.partial_left_redraw = true
			elseif viewport.hi + 1 == index and viewport.right_reserved > 0 then
				viewport_state.partial_right_redraw = true
			else
				return
			end
			viewport_state.updated = true
			redrawtabline()
		end,
	})
end

local function setup_resize(group, sidebar_enabled)
	local function sync_size()
		local sidebar_width = sidebar_mod.render()
		local columns = vim.o.columns
		if sidebar_width ~= viewport.sidebar_width or columns ~= viewport.width then
			viewport.sidebar_width = sidebar_width
			viewport.width = columns
			viewport_state.size_changed = true
		end
	end

	nvim_create_autocmd("VimResized", {
		group = group,
		callback = sync_size,
	})

	if sidebar_enabled then
		nvim_create_autocmd("WinResized", {
			group = group,
			callback = function()
				local winnr = sidebar.winnr
				if not winnr then
					return
				end
				if nvim_win_is_valid(winnr) then
					local ev = vim.v.event
					local wins = ev and ev.windows
					if wins then
						local hit = false
						for i = 1, #wins do
							if wins[i] == winnr then
								hit = true
								break
							end
						end
						if not hit then
							return
						end
					end
				end
				sync_size()
			end,
		})
	end
end

function M.setup(config)
	local group = nvim_create_augroup("Galfo", { clear = true })
	setup_buffers(group)
	if not config.no_modified then
		setup_modified(group)
	end
	if not config.no_diagnostic then
		setup_diagnostics(group)
	end
	setup_resize(group, config.sidebar.enabled)
end

return M
