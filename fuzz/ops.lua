-- Weighted pool of valid Galfo + Neovim commands for fuzzing.
local bit = require("bit")
local api = vim.api

local M = {}

local function pick(rng, list)
	if #list == 0 then
		return nil
	end
	return list[rng(#list)]
end

local function pick_buf(rng, S)
	if #S.buf_cache == 0 then
		return 0
	end
	return S.buf_cache[rng(#S.buf_cache)]
end

local function make_name(ctx)
	ctx.name_seq = ctx.name_seq + 1
	local kind = ctx.rng(6)
	local k = ctx.name_seq
	local vdir = ctx.root .. "/__galfo_fuzz_virtual__"
	if kind == 1 then
		-- Repeated basename to stress repeated_names.
		return vdir .. "/pkg_" .. ctx.rng(8) .. "/init.lua"
	elseif kind == 2 then
		return vdir .. "/src/mod_" .. k .. "/file_" .. k .. ".lua"
	elseif kind == 3 then
		return vdir .. "/a/b/c/deep_" .. k .. ".ts"
	elseif kind == 4 then
		return (vim.uv.os_homedir() or "/tmp") .. "/__galfo_fuzz_virtual__/file_" .. k .. ".txt"
	elseif kind == 5 then
		return vdir .. "/unicode_ação_" .. k .. "/日本語_" .. k .. ".lua"
	else
		return vdir .. "/noext/file_" .. k
	end
end

local function count_normal_wins()
	local n = 0
	for _, w in ipairs(api.nvim_list_wins()) do
		if api.nvim_win_get_config(w).relative == "" then
			n = n + 1
		end
	end
	return n
end

local function flush_scheduled(S)
	-- Drain vim.schedule callbacks (e.g. delete_empty_unnamed) only when unnamed bufs exist.
	if next(S.unnamed_bufs) ~= nil then
		vim.wait(1, function()
			return false
		end, 1)
	end
end

--- Build the weighted list of fuzz operations bound to the current run context.
function M.build(ctx)
	local Galfo = ctx.Galfo
	local S = ctx.S
	local rng = ctx.rng
	local ns = ctx.diag_ns

	return {
		-- Buffer lifecycle
		{
			name = "open_named_buf",
			weight = 14,
			fn = function()
				if #S.buf_cache >= 40 then
					return "open_named_buf(skip:cap)"
				end
				local name = make_name(ctx)
				local b = api.nvim_create_buf(true, false)
				pcall(api.nvim_buf_set_name, b, name)
				api.nvim_set_current_buf(b)
				flush_scheduled(S)
				return "open_named_buf(" .. vim.fn.fnamemodify(name, ":t") .. ")"
			end,
		},
		{
			name = "open_real_file",
			weight = 6,
			fn = function()
				if #ctx.real_files == 0 or #S.buf_cache >= 40 then
					return "open_real_file(skip)"
				end
				local path = pick(rng, ctx.real_files)
				local b = vim.fn.bufadd(path)
				vim.bo[b].buflisted = true
				api.nvim_set_current_buf(b)
				flush_scheduled(S)
				return "open_real_file(" .. vim.fn.fnamemodify(path, ":t") .. ")"
			end,
		},
		{
			name = "open_unnamed_buf",
			weight = 6,
			fn = function()
				if #S.buf_cache >= 40 then
					return "open_unnamed_buf(skip)"
				end
				vim.cmd("enew")
				flush_scheduled(S)
				return "open_unnamed_buf"
			end,
		},
		{
			name = "open_unlisted_or_ignored",
			weight = 5,
			fn = function()
				local b = api.nvim_create_buf(false, true)
				if rng(2) == 1 then
					vim.bo[b].filetype = "qf"
				end
				api.nvim_set_current_buf(b)
				flush_scheduled(S)
				return "open_unlisted_or_ignored"
			end,
		},
		{
			name = "rename_buf",
			weight = 6,
			fn = function()
				local b = pick_buf(rng, S)
				if b == 0 or not api.nvim_buf_is_valid(b) then
					return "rename_buf(skip)"
				end
				local new_name = rng(5) == 1 and "" or make_name(ctx)
				if pcall(api.nvim_buf_set_name, b, new_name) then
					pcall(api.nvim_exec_autocmds, "BufFilePost", { buffer = b })
				end
				flush_scheduled(S)
				return "rename_buf(" .. b .. ")"
			end,
		},
		{
			name = "toggle_modified",
			weight = 6,
			fn = function()
				local b = pick_buf(rng, S)
				if b == 0 or not api.nvim_buf_is_valid(b) or not api.nvim_buf_is_loaded(b) then
					return "toggle_modified(skip)"
				end
				vim.bo[b].modified = not vim.bo[b].modified
				return "toggle_modified(" .. b .. ")"
			end,
		},
		{
			name = "external_bdelete",
			weight = 5,
			fn = function()
				local b = pick_buf(rng, S)
				if b == 0 or not api.nvim_buf_is_valid(b) then
					return "external_bdelete(skip)"
				end
				pcall(api.nvim_buf_delete, b, { force = true })
				flush_scheduled(S)
				return "external_bdelete(" .. b .. ")"
			end,
		},

		-- Navigation
		{
			name = "prev_tab",
			weight = 8,
			fn = function()
				Galfo.prev_tab()
				return "prev_tab"
			end,
		},
		{
			name = "next_tab",
			weight = 8,
			fn = function()
				Galfo.next_tab()
				return "next_tab"
			end,
		},
		{
			name = "prev_tab_cycle",
			weight = 6,
			fn = function()
				Galfo.prev_tab_cycle()
				return "prev_tab_cycle"
			end,
		},
		{
			name = "next_tab_cycle",
			weight = 6,
			fn = function()
				Galfo.next_tab_cycle()
				return "next_tab_cycle"
			end,
		},
		{
			name = "move_to_begin",
			weight = 4,
			fn = function()
				Galfo.move_to_begin()
				return "move_to_begin"
			end,
		},
		{
			name = "move_to_end",
			weight = 4,
			fn = function()
				Galfo.move_to_end()
				return "move_to_end"
			end,
		},
		{
			name = "focus_by_index",
			weight = 6,
			fn = function()
				local idx = rng(math.max(1, #S.buf_cache + 2))
				Galfo.focus_by_index(idx)
				return "focus_by_index(" .. idx .. ")"
			end,
		},

		-- Reordering / swap
		{
			name = "move_tab_left",
			weight = 8,
			fn = function()
				Galfo.move_tab_left()
				return "move_tab_left"
			end,
		},
		{
			name = "move_tab_right",
			weight = 8,
			fn = function()
				Galfo.move_tab_right()
				return "move_tab_right"
			end,
		},
		{
			name = "move_tab_left_cycle",
			weight = 6,
			fn = function()
				Galfo.move_tab_left_cycle()
				return "move_tab_left_cycle"
			end,
		},
		{
			name = "move_tab_right_cycle",
			weight = 6,
			fn = function()
				Galfo.move_tab_right_cycle()
				return "move_tab_right_cycle"
			end,
		},
		{
			name = "move_tab_begin",
			weight = 5,
			fn = function()
				Galfo.move_tab_begin()
				return "move_tab_begin"
			end,
		},
		{
			name = "move_tab_end",
			weight = 5,
			fn = function()
				Galfo.move_tab_end()
				return "move_tab_end"
			end,
		},

		-- Pinning & Closing (confirm() is stubbed to Discard/Cancel in run.lua)
		{
			name = "toggle_pin",
			weight = 8,
			fn = function()
				local target = rng(2) == 1 and 0 or pick_buf(rng, S)
				Galfo.toggle_pin(target)
				return "toggle_pin(" .. target .. ")"
			end,
		},
		{
			name = "close_tab",
			weight = 8,
			fn = function()
				local target = rng(2) == 1 and 0 or pick_buf(rng, S)
				local force = rng(2) == 1
				Galfo.close_tab(target, force)
				flush_scheduled(S)
				return "close_tab(" .. target .. "," .. tostring(force) .. ")"
			end,
		},
		{
			name = "close_tab_left",
			weight = 4,
			fn = function()
				Galfo.close_tab_left(rng(2) == 1)
				flush_scheduled(S)
				return "close_tab_left"
			end,
		},
		{
			name = "close_tab_right",
			weight = 4,
			fn = function()
				Galfo.close_tab_right(rng(2) == 1)
				flush_scheduled(S)
				return "close_tab_right"
			end,
		},
		{
			name = "close_all_tab_left",
			weight = 3,
			fn = function()
				Galfo.close_all_tab_left(rng(2) == 1)
				flush_scheduled(S)
				return "close_all_tab_left"
			end,
		},
		{
			name = "close_all_tab_right",
			weight = 3,
			fn = function()
				Galfo.close_all_tab_right(rng(2) == 1)
				flush_scheduled(S)
				return "close_all_tab_right"
			end,
		},
		{
			name = "close_all_tabs",
			weight = 2,
			fn = function()
				Galfo.close_all_tabs(rng(2) == 1)
				flush_scheduled(S)
				return "close_all_tabs"
			end,
		},
		{
			name = "close_all_tabs_ignore_pinned",
			weight = 1,
			fn = function()
				Galfo.close_all_tabs_ignore_pinned(true)
				flush_scheduled(S)
				return "close_all_tabs_ignore_pinned"
			end,
		},

		-- Click handlers
		{
			name = "click_tab",
			weight = 5,
			fn = function()
				local b = rng(5) == 1 and 99999 or pick_buf(rng, S)
				local btn = pick(rng, { "l", "r", "m" })
				_G.TabOnClick(b, 1, btn, "")
				flush_scheduled(S)
				return "TabOnClick(" .. b .. "," .. btn .. ")"
			end,
		},
		{
			name = "click_component",
			weight = 4,
			fn = function()
				local b = pick_buf(rng, S)
				local comp_idx = rng(math.max(1, #(S.opts.tabs or {}) + 1))
				local id = bit.bor(bit.lshift(b, 16), comp_idx)
				_G.ComponentOnClick(id, 1, "l", "")
				flush_scheduled(S)
				return "ComponentOnClick(" .. b .. "," .. comp_idx .. ")"
			end,
		},

		-- Windows, splits, sidebar & resize
		{
			name = "win_split_or_cycle",
			weight = 6,
			fn = function()
				local nwins = count_normal_wins()
				local action = rng(4)
				if action == 1 and nwins < 4 then
					pcall(vim.cmd, "vsplit")
					return "vsplit"
				elseif action == 2 and nwins < 4 then
					pcall(vim.cmd, "split")
					return "split"
				elseif action == 3 and nwins > 1 then
					pcall(vim.cmd, "wincmd w")
					return "wincmd_w"
				elseif nwins > 1 then
					pcall(vim.cmd, "close")
					return "win_close"
				end
				return "win_noop"
			end,
		},
		{
			name = "toggle_sidebar",
			weight = 5,
			fn = function()
				if S.sidebar.winnr and api.nvim_win_is_valid(S.sidebar.winnr) then
					if count_normal_wins() > 1 then
						pcall(api.nvim_win_close, S.sidebar.winnr, true)
						return "sidebar_close"
					end
					return "sidebar_keep_last"
				end
				if count_normal_wins() >= 4 then
					return "sidebar_skip_max_wins"
				end
				local side = rng(2) == 1 and "topleft vsplit" or "botright vsplit"
				pcall(vim.cmd, side)
				local w = api.nvim_get_current_win()
				local b = api.nvim_create_buf(false, true)
				api.nvim_win_set_buf(w, b)
				vim.bo[b].filetype = "NvimTree"
				pcall(api.nvim_win_set_width, w, rng(10, 35))
				pcall(api.nvim_exec_autocmds, "BufWinEnter", { buffer = b })
				return "sidebar_open(" .. side .. ")"
			end,
		},
		{
			name = "resize_columns",
			weight = 7,
			fn = function()
				local cols = pick(rng, { 18, 30, 50, 80, 120, 160 })
				vim.o.columns = cols
				pcall(api.nvim_exec_autocmds, "VimResized", {})
				return "resize_columns(" .. cols .. ")"
			end,
		},

		-- Diagnostics, ColorScheme, DirChanged, Queue
		{
			name = "set_diagnostics",
			weight = 8,
			fn = function()
				local b = pick_buf(rng, S)
				if b == 0 or not api.nvim_buf_is_valid(b) then
					return "set_diagnostics(skip)"
				end
				local count = rng(0, 3)
				local items = {}
				for i = 1, count do
					items[i] = { lnum = 0, col = 0, message = "d" .. i, severity = rng(1, 4) }
				end
				vim.diagnostic.set(ns, b, items)
				return "set_diagnostics(" .. b .. ",n=" .. count .. ")"
			end,
		},
		{
			name = "colorscheme_and_hl",
			weight = 3,
			fn = function()
				pcall(api.nvim_exec_autocmds, "ColorScheme", {})
				Galfo.derive_hl("TabLine", "#ff5555", nil)
				Galfo.get_hex("TabLine", "fg")
				return "colorscheme_and_hl"
			end,
		},
		{
			name = "dir_changed",
			weight = 2,
			fn = function()
				local target = rng(2) == 1 and ctx.root or (ctx.root .. "/lua")
				pcall(vim.cmd.cd, target)
				return "cd(" .. (target == ctx.root and "root" or "lua") .. ")"
			end,
		},
		{
			name = "execute_buf_queue",
			weight = 2,
			fn = function()
				Galfo.execute_buf_queue()
				return "execute_buf_queue"
			end,
		},

		-- Sessions
		{
			name = "session_capture",
			weight = 3,
			fn = function()
				ctx.last_session = Galfo.capture_session()
				return "capture_session"
			end,
		},
		{
			name = "session_restore",
			weight = 2,
			fn = function()
				if not ctx.last_session then
					return "restore_session(skip)"
				end
				-- Only restore when at least 1 real file is in tabs so restore exercises real files.
				Galfo.restore_session(ctx.last_session)
				flush_scheduled(S)
				return "restore_session"
			end,
		},
	}
end

return M
