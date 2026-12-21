-- Shared mutable state. Every module reads and writes the same tables, so
-- tables here are never reassigned: clear them in place with `clear`.
local lshift = require("bit").lshift

local nvim_get_option_value = vim.api.nvim_get_option_value
local nvim_set_option_value = vim.api.nvim_set_option_value
local string_rep = string.rep
local string_gsub = string.gsub
local string_sub = string.sub
local S = {}

S.STATES = {
	VISIBLE = lshift(1, 0),
	FOCUSED = lshift(1, 1),
	MODIFIED = lshift(1, 2),
	ERROR = lshift(1, 3),
	WARN = lshift(1, 4),
	HINT = lshift(1, 5),
	INFO = lshift(1, 6),
}

S.HAS_HL_STACK = vim.fn.has("nvim-0.12") == 1
S.IS_WINDOWS = vim.fn.has("win32") == 1

--- User config merged with the defaults (set on setup).
S.config = nil
--- Options derived from the config on setup (hot-path lookups).
S.opts = {
	dynamic = { index = false, diagnostics = {} },
	buf_queue = {},
	restoring_session = false,
}

---@class ViewportState
---@field updated boolean
---@field size_changed boolean
---@field tab_width_changed boolean
---@field simple_redraw boolean
---@field tab_shrink boolean
---@field partial_left_redraw boolean
---@field partial_right_redraw boolean
S.viewport_state = {
	updated = true,
	size_changed = false,
	tab_width_changed = false,
	simple_redraw = false,
	tab_shrink = false,
	partial_left_redraw = false,
	partial_right_redraw = false,
}

---@class Viewport
S.viewport = {
	display = "",
	tab_shrink_str = "",
	width = 0,
	sidebar_width = 0,
	lo = 1,
	hi = 1,
	buf = 1,
	index = 1,
	prefix = "",
	postfix = "",
	endfix = "%#TablineFill#",
	truncate_left = "",
	truncate_right = "",
	truncate_left_width = 2,
	truncate_right_width = 2,
	indicator_first = "",
	indicator_last = "",
	indicator_first_width = 2,
	indicator_last_width = 2,
	total_tabs_width = 0,
	left_reserved = 0,
	right_reserved = 0,
}

---@class Sidebar
S.sidebar = {
	rendered_visible = "",
	rendered_focused = "",
	label = "",
	label_width = 0,
	separator = "",
	separator_width = 0,
	width = 0,
	focus = false,
	enabled = true,
	right = false,
	winnr = nil,
}

---@type table<string, boolean?>
S.sidebar_filetypes = {}

---@class Components
---@field text string
---@field text_width integer
---@field hl string
---@field on_click string?
---@field is_icon boolean

---@class Rendered
---@field components Components[]
---@field display string
---@field width integer

---@class TabIcon
---@field str string
---@field color string

---@class Tab
---@field display string
---@field tail string
---@field ext string
---@field dir string
---@field path string
---@field buf integer
---@field width integer
---@field visibility integer
---@field severity integer
---@field modified integer
---@field icon TabIcon?
---@field rendered table<integer, Rendered?>

--- Tab order: buffer numbers and their tabs share the same index.
---@type integer[]
S.buf_cache = {}
---@type Tab[]
S.tabs_cache = {}
--- bufnr -> index in buf_cache/tabs_cache.
---@type table<integer, integer?>
S.buf_index = {}

---@type table<integer, boolean?>
S.pins = {}
---@type table<integer, table<integer, integer>?>
S.diag_cache = {}
---@type table<string, {count: integer, bufs: table<integer, boolean?>}?>
S.repeated_names = {}
---@type table<integer, true?>
S.unnamed_bufs = {}
-- Buffer of the only tab in the FOCUSED state. Every focus change goes
-- through it, so a missed BufEnter cannot leave two focused tabs.
---@type integer?
S.focused_buf = nil

S.cleanup_scheduled = false
-- Tabs whose index changed and still show the old one (see tabline.mark_dirty).
---@type integer?
S.dirty_lo = nil
S.dirty_hi = 0

function S.clear(t)
	for k in pairs(t) do
		t[k] = nil
	end
end

local bufopt_opts = { buf = 0 }

--- Faster than `vim.bo[buf][name]`: no accessor tables per call.
---@param buf integer
---@param name string
function S.bufopt(buf, name)
	bufopt_opts.buf = buf
	return nvim_get_option_value(name, bufopt_opts)
end

---@param buf integer
---@param name string
---@param value any
function S.set_bufopt(buf, name, value)
	bufopt_opts.buf = buf
	nvim_set_option_value(name, value, bufopt_opts)
end

local function normalize_prefix(dir)
	if not dir or dir == "" then
		return nil
	end
	if S.IS_WINDOWS then
		dir = string_gsub(dir, "\\", "/")
	end
	if string_sub(dir, -1) ~= "/" then
		dir = dir .. "/"
	end
	return dir
end

S.home_prefix = normalize_prefix(vim.uv.os_homedir())
S.cwd_prefix = normalize_prefix(vim.uv.cwd())

function S.refresh_cwd()
	S.cwd_prefix = normalize_prefix(vim.uv.cwd())
end
---@type table<integer, string?>
local spaces_cache = {}

---@param n integer
---@return string
function S.spaces(n)
	local str = spaces_cache[n]
	if not str then
		str = string_rep(" ", n)
		spaces_cache[n] = str
	end
	return str
end

return S
