local nvim_get_hl = vim.api.nvim_get_hl
local nvim_set_hl = vim.api.nvim_set_hl

local string_gsub = string.gsub
local string_format = string.format

local M = {}

---@type table<string, boolean?>
local hl_cache = {}
---@type table<string, table|false?>
local base_cache = {}
---@type table<string, table<string, string>?>
local fg_cache = {}

local get_hl_opts = { name = "", link = false }

local function get_base_hl(group)
	local val = base_cache[group]
	if val == nil then
		get_hl_opts.name = group
		local ok, res = pcall(nvim_get_hl, 0, get_hl_opts)
		val = (ok and res) or false
		base_cache[group] = val
	end
	return val or nil
end

function M.clear_cache()
	hl_cache = {}
	base_cache = {}
	fg_cache = {}
end

local function to_int(color)
	if type(color) == "string" then
		return tonumber(string_gsub(color, "^#", ""), 16)
	end
	return color
end

---@param color integer?
---@return string?
function M.to_hex(color)
	return color and string_format("#%06x", color) or nil
end

---@return string group a new highlight group derived from `group`
function M.derive_hl(group, overrides)
	local val = get_base_hl(group)
	if not val then
		return group
	end

	local fg = to_int(overrides.fg) or val.fg
	local bg = to_int(overrides.bg) or val.bg
	local bold = overrides.bold or val.bold
	local italic = overrides.italic or val.italic
	local underline = overrides.underline or val.underline
	local undercurl = overrides.undercurl or val.undercurl
	local strikethrough = overrides.strikethrough or val.strikethrough

	local name = "Tbl"
		.. (fg or 0)
		.. (bg or 0)
		.. (bold and "b" or "")
		.. (italic and "i" or "")
		.. (underline and "u" or "")
		.. (undercurl and "c" or "")
		.. (strikethrough and "s" or "")

	if hl_cache[name] then
		return name
	end

	nvim_set_hl(0, name, {
		fg = fg,
		bg = bg,
		sp = to_int(overrides.sp) or val.sp,
		bold = bold,
		italic = italic,
		underline = underline,
		undercurl = undercurl,
		strikethrough = strikethrough,
	})
	hl_cache[name] = true
	return name
end

local fg_override = { fg = nil }

--- Fast path for deriving a group with only a foreground color override.
---@param group string
---@param fg string|integer
---@return string
function M.derive_fg(group, fg)
	local by_fg = fg_cache[group]
	if by_fg then
		local cached = by_fg[fg]
		if cached then
			return cached
		end
	else
		by_fg = {}
		fg_cache[group] = by_fg
	end

	fg_override.fg = fg
	local name = M.derive_hl(group, fg_override)
	by_fg[fg] = name
	return name
end

---@return nil|{fg: string, bg:string}
function M.get_hex(group)
	local val = get_base_hl(group)
	if not val then
		return nil
	end
	return {
		fg = M.to_hex(val.fg) or "",
		bg = M.to_hex(val.bg) or "",
	}
end

return M
