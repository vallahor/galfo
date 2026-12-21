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

---@type table<string, TabIcon|false?>
local cache = {}
local cache_size = 0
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

function M.clear_cache()
	cache = {}
	cache_size = 0
end

function M.release(_ext) end

---@return TabIcon?
function M.acquire(ext)
	if not enabled then
		return nil
	end
	local entry = cache[ext]
	if entry ~= nil then
		return entry or nil
	end
	local icon, color = get_icon(ext)
	if cache_size >= 512 then
		cache = {}
		cache_size = 0
	end
	if not icon or icon == "" then
		cache[ext] = false
		cache_size = cache_size + 1
		return nil
	end
	entry = { str = icon, color = color }
	cache[ext] = entry
	cache_size = cache_size + 1
	return entry
end

return M
