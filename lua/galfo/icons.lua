-- File icons by extension, shared and ref-counted between tabs.
local S = require("galfo.state")
local hl = require("galfo.highlights")

local nvim_get_hl = vim.api.nvim_get_hl
local HAS_HL_STACK = S.HAS_HL_STACK

local M = {}

local enabled = false
local provider
---@type fun(ext: string): string, string?
local get_icon

---@type {[string]: {count: integer, icon: string, color: string}?}
local cache = {}

local getters = {
	["mini.icons"] = function(ext)
		local icon, group = provider.get("extension", ext)
		if HAS_HL_STACK then
			return icon, group
		end
		local color = nvim_get_hl(0, { name = group, link = false })
		return icon, hl.to_hex(color.fg)
	end,
	["nvim-web-devicons"] = function(ext)
		if HAS_HL_STACK and provider.get_icon then
			return provider.get_icon(nil, ext, { default = true })
		end
		return provider.get_icon_color(nil, ext, { default = true })
	end,
}

--- Load the configured provider, or the other one as a fallback.
---@return boolean enabled
function M.setup(opts)
	enabled = opts.enabled and true or false
	if not enabled then
		return false
	end
	local name = opts.provider
	local ok, mod = pcall(require, name)
	if not ok then
		name = name == "mini.icons" and "nvim-web-devicons" or "mini.icons"
		ok, mod = pcall(require, name)
	end
	if ok and getters[name] then
		provider = mod
		get_icon = getters[name]
	else
		enabled = false
	end
	return enabled
end

local function release(ext)
	local entry = cache[ext]
	if not entry then
		return
	end
	entry.count = entry.count - 1
	if entry.count == 0 then
		cache[ext] = nil
	end
end
M.release = release

---@return TabIcon?
function M.acquire(ext)
	if not enabled then
		return nil
	end
	local entry = cache[ext]
	if entry then
		entry.count = entry.count + 1
	else
		local icon, color = get_icon(ext)
		entry = { icon = icon, color = color, count = 1 }
		cache[ext] = entry
	end
	if entry.icon == "" then
		release(ext)
		return nil
	end
	return { str = entry.icon, color = entry.color }
end

return M
