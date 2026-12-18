-- Label over sidebar windows (file explorers, outlines).
local S = require("galfo.state")

local api = vim.api
local nvim_win_is_valid = api.nvim_win_is_valid
local nvim_win_get_width = api.nvim_win_get_width
local nvim_win_get_position = api.nvim_win_get_position
local nvim_strwidth = api.nvim_strwidth
local strcharpart = vim.fn.strcharpart

local math_max = math.max
local math_ceil = math.ceil
local math_floor = math.floor

local sidebar = S.sidebar
local spaces = S.spaces

local M = {}

---@type table<string, fun(pad: integer): integer, integer>
local label_positions = {
	start = function(pad)
		return 0, math_floor(pad)
	end,
	mid = function(pad)
		return math_ceil(pad / 2), math_floor(pad / 2)
	end,
	["end"] = function(pad)
		return math_ceil(pad), 0
	end,
}

local label_position = label_positions.mid
local hl_sep, hl_focused, hl_visible = "", "", ""

function M.setup(opts)
	sidebar.enabled = opts.enabled
	sidebar.separator = opts.separator
	sidebar.separator_width = nvim_strwidth(opts.separator)
	sidebar.label = opts.label
	sidebar.label_width = nvim_strwidth(opts.label)
	for _, ft in ipairs(opts.filetypes) do
		S.sidebar_filetypes[ft] = true
	end
	label_position = label_positions[opts.label_position] or label_positions.mid
	hl_sep = opts.highlights.sep
	hl_focused = opts.highlights.label.focused
	hl_visible = opts.highlights.label.visible
end

---@return integer width columns taken by the sidebar label (0 when hidden)
function M.render()
	if not sidebar.enabled or not sidebar.winnr or not nvim_win_is_valid(sidebar.winnr) then
		return 0
	end
	local sidebar_width = nvim_win_get_width(sidebar.winnr)
	if sidebar_width ~= sidebar.width then
		sidebar.width = sidebar_width
		local pad_left, pad_right = label_position(math_max(0, sidebar_width - sidebar.label_width))
		local label = spaces(pad_left) .. sidebar.label .. spaces(pad_right)

		if sidebar.label_width + pad_left + pad_right > sidebar_width then
			label = strcharpart(label, 0, sidebar_width)
		end

		sidebar.right = nvim_win_get_position(sidebar.winnr)[2] ~= 0

		local sep = "%#" .. hl_sep .. "#" .. sidebar.separator
		local focused = "%#" .. hl_focused .. "#" .. label
		local visible = "%#" .. hl_visible .. "#" .. label
		if sidebar.right then
			sidebar.rendered_focused = sep .. focused
			sidebar.rendered_visible = sep .. visible
		else
			sidebar.rendered_focused = focused .. sep
			sidebar.rendered_visible = visible .. sep
		end
	end
	return sidebar_width + sidebar.separator_width
end

return M
