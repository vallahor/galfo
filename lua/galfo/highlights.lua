local nvim_get_hl = vim.api.nvim_get_hl
local nvim_set_hl = vim.api.nvim_set_hl

local string_gsub = string.gsub
local string_format = string.format

local M = {}

---@type table<string, boolean?>
local hl_cache = {}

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
	local ok, val = pcall(nvim_get_hl, 0, { name = group, link = false })
	if not ok then
		return group
	end

	local attrs = {
		fg = to_int(overrides.fg) or val.fg,
		bg = to_int(overrides.bg) or val.bg,
		sp = to_int(overrides.sp) or val.sp,
		bold = overrides.bold or val.bold,
		italic = overrides.italic or val.italic,
		underline = overrides.underline or val.underline,
		undercurl = overrides.undercurl or val.undercurl,
		strikethrough = overrides.strikethrough or val.strikethrough,
	}

	local name = "Tbl"
		.. (attrs.fg or 0)
		.. (attrs.bg or 0)
		.. (attrs.bold and "b" or "")
		.. (attrs.italic and "i" or "")
		.. (attrs.underline and "u" or "")
		.. (attrs.undercurl and "c" or "")
		.. (attrs.strikethrough and "s" or "")

	if hl_cache[name] then
		return name
	end

	nvim_set_hl(0, name, attrs)
	hl_cache[name] = true
	return name
end

---@return nil|{fg: string, bg:string}
function M.get_hex(group)
	local ok, val = pcall(nvim_get_hl, 0, { name = group, link = false })
	if not ok or not val then
		return nil
	end
	return {
		fg = M.to_hex(val.fg) or "",
		bg = M.to_hex(val.bg) or "",
	}
end

return M
