-- Sessions: tabs, pins, cursor and the window split layout as JSON.
local S = require("galfo.state")
local tabline = require("galfo.tabline")
local actions = require("galfo.actions")

local api = vim.api
local fn = vim.fn
local nvim_get_current_win = api.nvim_get_current_win
local nvim_buf_get_name = api.nvim_buf_get_name
local nvim_win_set_buf = api.nvim_win_set_buf
local nvim_win_get_buf = api.nvim_win_get_buf
local nvim_win_resize = api.nvim_win_resize

local math_min = math.min

local bufopt = S.bufopt
local set_bufopt = S.set_bufopt
local I = S.opts
local viewport = S.viewport
local viewport_state = S.viewport_state
local sidebar_filetypes = S.sidebar_filetypes
local buf_cache = S.buf_cache
local buf_index = S.buf_index
local pins = S.pins

local M = {}

local function save_layout()
	local cur_win = nvim_get_current_win()
	local win_bufs = {}
	local wins = api.nvim_list_wins()
	for i = 1, #wins do
		local win = wins[i]
		local buf = nvim_win_get_buf(win)
		local path = nvim_buf_get_name(buf)
		if bufopt(buf, "buftype") == "" and path ~= "" and not sidebar_filetypes[bufopt(buf, "filetype")] then
			win_bufs[win] = {
				path = path,
				cursor = api.nvim_win_get_cursor(win),
				width = api.nvim_win_get_width(win),
				height = api.nvim_win_get_height(win),
				focus = win == cur_win or nil,
			}
		end
	end

	local function serialize(node)
		if node[1] == "leaf" then
			local data = win_bufs[node[2]]
			if not data then
				return nil
			end
			return {
				type = "leaf",
				path = data.path,
				cursor = data.cursor,
				width = data.width,
				height = data.height,
				focus = data.focus,
			}
		end
		local children = {}
		for i = 1, #node[2] do
			local serialized = serialize(node[2][i])
			if serialized then
				children[#children + 1] = serialized
			end
		end
		if #children == 0 then
			return nil
		end
		return { type = node[1], children = children }
	end

	return {
		tree = serialize(fn.winlayout()),
		sizes = fn.winrestcmd(),
	}
end

-- Drop leaves whose file is gone and collapse containers left with one child,
-- so a deleted file does not leave a window showing a duplicate buffer.
local function prune_layout(node, bufs_by_path)
	if node.type == "leaf" then
		return bufs_by_path[node.path] and node or nil
	end
	local children = {}
	for i = 1, #node.children do
		local child = prune_layout(node.children[i], bufs_by_path)
		if child then
			children[#children + 1] = child
		end
	end
	if #children == 0 then
		return nil
	elseif #children == 1 then
		return children[1]
	end
	return { type = node.type, children = children }
end

local function count_leaves(node)
	if node.type == "leaf" then
		return 1
	end
	local n = 0
	for i = 1, #node.children do
		n = n + count_leaves(node.children[i])
	end
	return n
end

local function is_file_win(win)
	return api.nvim_win_get_config(win).relative == ""
		and not sidebar_filetypes[bufopt(nvim_win_get_buf(win), "filetype")]
end

--- Keep sidebars and one file window; close the rest.
---@return integer base
local function reset_windows()
	local base
	local cur = nvim_get_current_win()
	local wins = api.nvim_list_wins()
	if is_file_win(cur) then
		base = cur
	else
		for i = 1, #wins do
			if is_file_win(wins[i]) then
				base = wins[i]
				break
			end
		end
	end
	if not base then
		vim.cmd("botright vnew")
		base = nvim_get_current_win()
	end
	for i = 1, #wins do
		local win = wins[i]
		if win ~= base and (is_file_win(win) or api.nvim_win_get_config(win).relative ~= "") then
			pcall(api.nvim_win_close, win, true)
		end
	end
	api.nvim_set_current_win(base)
	return base
end

local function resize(win, node)
	if nvim_win_resize then
		pcall(nvim_win_resize, win, node.width, node.height or -1)
	else
		pcall(api.nvim_win_set_width, win, node.width)
		pcall(api.nvim_win_set_height, win, node.height)
	end
end

---@return integer? focus_win window of the leaf that had focus when saved
local function restore_layout(layout, bufs_by_path)
	local base = reset_windows()

	local tree = layout.tree and prune_layout(layout.tree, bufs_by_path)
	local leaves = {}
	local focus_win

	-- Split all siblings off the container's window first, then build each
	-- child in its own window. Explicit modifiers ignore 'splitright' and
	-- 'splitbelow'.
	local function build(node, win)
		if node.type == "leaf" then
			local buf = bufs_by_path[node.path]
			nvim_win_set_buf(win, buf)
			if node.cursor then
				local row = math_min(node.cursor[1], api.nvim_buf_line_count(buf))
				pcall(api.nvim_win_set_cursor, win, { row, node.cursor[2] })
			end
			leaves[#leaves + 1] = { win, node }
			if node.focus then
				focus_win = win
			end
			return
		end
		local split = node.type == "row" and "rightbelow vsplit" or "belowright split"
		local child_wins = { win }
		for i = 2, #node.children do
			api.nvim_set_current_win(child_wins[i - 1])
			vim.cmd(split)
			child_wins[i] = nvim_get_current_win()
		end
		for i = 1, #node.children do
			build(node.children[i], child_wins[i])
		end
	end

	-- tree is nil when the session was saved without a file window.
	if tree then
		build(tree, base)
	end

	if #leaves > 0 and not leaves[1][2].width then
		-- Sessions saved before per-window sizes: only valid with the same windows.
		if #leaves == count_leaves(layout.tree) then
			pcall(vim.cmd, layout.sizes)
		end
	else
		-- Twice: a resize can be undone by the next window's resize.
		for _ = 1, 2 do
			for i = 1, #leaves do
				local node = leaves[i][2]
				if node.width then
					resize(leaves[i][1], node)
				end
			end
		end
	end

	return focus_win
end

local function session_json_path(path, name)
	local dir = path or I.session_dir

	if name then
		return dir .. "/" .. name .. ".json"
	end

	local cwd = vim.uv.cwd() or fn.getcwd()
	local sanitized = string.gsub(cwd, S.IS_WINDOWS and "[/\\:]" or "/", "%%")
	return dir .. "/" .. sanitized .. ".json"
end

function M.capture_session()
	local pins_by_path = {}
	local tabs = {}
	for i = 1, #buf_cache do
		local buf = buf_cache[i]
		local name = nvim_buf_get_name(buf)
		-- Unnamed buffers have no file to restore.
		if name ~= "" then
			tabs[#tabs + 1] = name
			if pins[buf] then
				pins_by_path[name] = true
			end
		end
	end

	return {
		lo = viewport.lo,
		hi = viewport.hi,
		index = buf_index[viewport.buf] or viewport.index,
		pins = pins_by_path,
		layout = save_layout(),
		tabs = tabs,
		cwd = vim.uv.cwd(),
		cursor = api.nvim_win_get_cursor(nvim_get_current_win()),
	}
end

function M.restore_session(state)
	if not state then
		return
	end
	I.restoring_session = true

	-- :cd fires DirChanged; vim.uv.chdir only changes the process directory.
	pcall(vim.cmd.cd, state.cwd)

	S.clear(pins)
	actions.close_all_tabs(false)

	viewport.lo = state.lo
	viewport.hi = state.hi
	viewport.index = state.index

	local missing = {}
	local bufs = {}
	local bufs_by_path = {}
	local target_buf = nil

	for i = 1, #state.tabs do
		local path = state.tabs[i]
		if vim.uv.fs_stat(path) then
			local buf = fn.bufadd(path)
			set_bufopt(buf, "buflisted", true)
			pins[buf] = state.pins[path] or nil
			bufs[#bufs + 1] = buf
			bufs_by_path[path] = buf
			if i == state.index then
				target_buf = buf
			end
		else
			missing[#missing + 1] = path
		end
	end

	if not target_buf then
		target_buf = bufs[math_min(state.index, #bufs)]
	end

	tabline.init_bufs(bufs)
	local focus_win = restore_layout(state.layout, bufs_by_path)

	if focus_win and nvim_win_get_buf(focus_win) == target_buf then
		api.nvim_set_current_win(focus_win)
	else
		local wins = api.nvim_list_wins()
		for i = 1, #wins do
			local win = wins[i]
			if nvim_win_get_buf(win) == target_buf then
				api.nvim_set_current_win(win)
				pcall(api.nvim_win_set_cursor, win, state.cursor)
				break
			end
		end
	end

	api.nvim_exec_autocmds("BufEnter", { buffer = target_buf })
	viewport_state.tab_width_changed = true

	I.restoring_session = false
	I.buf_queue = {}
	-- close_all_tabs may have left an empty [No Name] buffer behind.
	tabline.delete_empty_unnamed()

	return missing
end

function M.save_session(path, name)
	fn.mkdir(path or I.session_dir, "p")

	local state = M.capture_session()
	local f = io.open(session_json_path(path, name), "w")
	if f then
		f:write(vim.json.encode(state))
		f:close()
	end
end

function M.load_session(path, name)
	local file = session_json_path(path, name)
	local f = io.open(file, "r")
	if not f then
		return
	end
	local content = f:read("*a")
	f:close()
	local ok, state = pcall(vim.json.decode, content)
	if not ok or type(state) ~= "table" then
		vim.notify("galfo: invalid session file " .. file, vim.log.levels.ERROR)
		return
	end
	return M.restore_session(state)
end

return M
