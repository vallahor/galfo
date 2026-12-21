-- A single tab: build, render its states, and partial renders for truncation.
local S = require("galfo.state")
local hl = require("galfo.highlights")
local icons = require("galfo.icons")

local bit = require("bit")
local band, bor, lshift = bit.band, bit.bor, bit.lshift

local nvim_strwidth = vim.api.nvim_strwidth
local strcharpart = vim.fn.strcharpart

local string_byte = string.byte
local math_max = math.max
local math_floor = math.floor
local table_concat = table.concat

local STATES = S.STATES
local HAS_HL_STACK = S.HAS_HL_STACK
local I = S.opts
local viewport = S.viewport
local tabs_cache = S.tabs_cache
local buf_index = S.buf_index
local pins = S.pins
local diag_cache = S.diag_cache
local repeated_names = S.repeated_names
local spaces = S.spaces

local HL_MASK = STATES.FOCUSED + STATES.MODIFIED + STATES.ERROR + STATES.WARN
local EMPTY_DIAGS = {}

local KIND_ICON = 1
local KIND_ICON_CUSTOM = 2
local KIND_STATIC = 3
local KIND_TEXT = 4

local compiled_comps = {}

local M = {}

local function tab_on_click(bufnr)
	if I.focus_on_click then
		return "%" .. bufnr .. "@v:lua.TabOnClick@"
	end
	return ""
end
M.on_click_str = tab_on_click

local function component_on_click(bufnr, index, text)
	return "%" .. (lshift(bufnr, 16) + index) .. "@v:lua.ComponentOnClick@" .. text .. "%X" .. tab_on_click(bufnr)
end

local function is_repeated_name(tail)
	local entry = repeated_names[tail]
	return entry and entry.count > 1 and tail ~= ""
end

local function resolve_hl(hls, state, base_highlights)
	local focused = band(state, STATES.FOCUSED) ~= 0
	local modified = band(state, STATES.MODIFIED) ~= 0
	local is_error = band(state, STATES.ERROR) ~= 0
	local is_warn = band(state, STATES.WARN) ~= 0

	if is_error or is_warn then
		local diag = hls.diagnostics and (is_error and hls.diagnostics.error or hls.diagnostics.warn)
		local variant = diag and (focused and diag.focused or diag.visible)
		if variant then
			if modified and variant.modified and variant.modified ~= "" then
				return variant.modified
			end
			if variant.default then
				return variant.default
			end
		end
	end

	local bucket = focused and (hls.focused or base_highlights.focused) or (hls.visible or base_highlights.visible)
	if not bucket then
		return ""
	end
	if modified and bucket.modified and bucket.modified ~= "" then
		return bucket.modified
	end
	return bucket.default or ""
end

-- Display widths of component texts: most are static or repeat between
-- renders, and nvim_strwidth is an API call.
---@type table<string, integer>
local width_cache = {}
local width_cache_size = 0

local function strwidth(text)
	local w = width_cache[text]
	if not w then
		w = nvim_strwidth(text)
		if width_cache_size >= 4096 then
			width_cache = {}
			width_cache_size = 0
		end
		width_cache[text] = w
		width_cache_size = width_cache_size + 1
	end
	return w
end

--- Precompile component metadata and highlight lookup tables once on setup.
function M.setup(tabs, base_highlights)
	compiled_comps = {}
	for i = 1, #tabs do
		local comp = tabs[i]
		local kind, fn, is_icon, static_width
		if comp.icon then
			kind = KIND_ICON
			fn = comp.icon
			is_icon = true
		elseif comp.icon_custom then
			kind = KIND_ICON_CUSTOM
			fn = comp.icon_custom
			is_icon = true
		elseif comp.static then
			kind = KIND_STATIC
			fn = comp.static
			is_icon = false
			static_width = strwidth(comp.static)
		elseif comp.text then
			kind = KIND_TEXT
			fn = comp.text
			is_icon = false
		end

		local hls = comp.highlights or base_highlights
		local hl_group = {}
		local hl_prefix = {}
		for f = 0, 1 do
			for m = 0, 1 do
				for e = 0, 1 do
					for w = 0, 1 do
						local key = f * STATES.FOCUSED + m * STATES.MODIFIED + e * STATES.ERROR + w * STATES.WARN
						local group = resolve_hl(hls, key, base_highlights)
						hl_group[key] = group
						hl_prefix[key] = "%#" .. group .. "#"
					end
				end
			end
		end

		compiled_comps[i] = {
			kind = kind,
			fn = fn,
			is_icon = is_icon,
			static_width = static_width,
			has_custom_hl = comp.highlights ~= nil,
			has_on_click = comp.on_click ~= nil,
			hl_group = hl_group,
			hl_prefix = hl_prefix,
		}
	end
end

local function make_tab_state(tab, state)
	return {
		name = tab.tail,
		index = buf_index[tab.buf] or #tabs_cache + 1,
		path = tab.path,
		is_focused = band(state, STATES.FOCUSED) ~= 0,
		is_modified = band(state, STATES.MODIFIED) ~= 0,
		is_pinned = pins[tab.buf] ~= nil,
		diagnostics = diag_cache[tab.buf] or EMPTY_DIAGS,
	}
end

local function resolve_comp_hl(comp, hl_key, tab_icon)
	if comp.kind == KIND_ICON and tab_icon and not comp.has_custom_hl then
		local color = tab_icon.color
		if color and color ~= "" then
			if HAS_HL_STACK and string_byte(color, 1) ~= 35 then
				return comp.hl_prefix[hl_key] .. "%$" .. color .. "$"
			end
			return "%#" .. hl.derive_fg(comp.hl_group[hl_key], color) .. "#"
		end
	end
	return comp.hl_prefix[hl_key]
end

local display_parts = {}

---@return Rendered
local function render_state(tab, state)
	local tab_state = make_tab_state(tab, state)
	local hl_key = band(state, HL_MASK)
	local tab_icon = tab.icon
	local bufnr = tab.buf

	display_parts[1] = tab_on_click(bufnr)
	local dn = 1
	local tab_width = 0
	local prev_hl = nil

	for i = 1, #compiled_comps do
		local comp = compiled_comps[i]
		local kind = comp.kind
		local text, text_width

		if kind == KIND_STATIC then
			text = comp.fn
			text_width = comp.static_width
		elseif kind == KIND_TEXT then
			text = comp.fn(tab_state)
		elseif kind == KIND_ICON then
			if tab_icon then
				text = comp.fn(tab_icon.str, tab_state)
			end
		elseif kind == KIND_ICON_CUSTOM then
			text = comp.fn(tab_state)
		end

		if text then
			tab_width = tab_width + (text_width or strwidth(text))
			local hl_prefix = resolve_comp_hl(comp, hl_key, tab_icon)
			if hl_prefix ~= prev_hl then
				dn = dn + 1
				display_parts[dn] = hl_prefix
				prev_hl = hl_prefix
			end
			dn = dn + 1
			if comp.has_on_click then
				display_parts[dn] = component_on_click(bufnr, i, text)
			else
				display_parts[dn] = text
			end
		end
	end

	return {
		display = table_concat(display_parts, "", 1, dn),
		width = tab_width,
	}
end

--- Build per-component breakdown lazily (only needed for truncated edge tabs).
---@return Components[]
local function build_components(tab, state)
	local tab_state = make_tab_state(tab, state)
	local hl_key = band(state, HL_MASK)
	local tab_icon = tab.icon
	local bufnr = tab.buf
	local components = {}

	for i = 1, #compiled_comps do
		local comp = compiled_comps[i]
		local kind = comp.kind
		local text, text_width

		if kind == KIND_STATIC then
			text = comp.fn
			text_width = comp.static_width
		elseif kind == KIND_TEXT then
			text = comp.fn(tab_state)
		elseif kind == KIND_ICON then
			if tab_icon then
				text = comp.fn(tab_icon.str, tab_state)
			end
		elseif kind == KIND_ICON_CUSTOM then
			text = comp.fn(tab_state)
		end

		if text then
			local component = {
				text = text,
				text_width = text_width or strwidth(text),
				hl = resolve_comp_hl(comp, hl_key, tab_icon),
				is_icon = comp.is_icon,
			}
			if comp.has_on_click then
				component.on_click = component_on_click(bufnr, i, text)
				component.comp_idx = i
			end
			components[#components + 1] = component
		end
	end

	return components
end

---@return Components[]
local function get_components(tab, state)
	local rendered = tab.rendered[state]
	local components = rendered.components
	if not components then
		components = build_components(tab, state)
		rendered.components = components
	end
	return components
end

local rendered_mt = {
	__index = function(t, state)
		local result = render_state(rawget(t, "tab"), state)
		rawset(t, state, result)
		return result
	end,
}

local function new_rendered(tab)
	-- The `tab` key never collides with the integer state keys.
	return setmetatable({ tab = tab }, rendered_mt)
end

---@param buf integer
---@param dir string
---@param tail string
---@param ext string
---@return Tab
function M.build(buf, dir, tail, ext)
	local tab = {
		display = "",
		tail = tail,
		ext = ext,
		dir = dir,
		path = (I.always_show_path and dir) or is_repeated_name(tail) and dir or "",
		icon = icons.acquire(ext),
		buf = buf,
		width = 0,
		visibility = STATES.VISIBLE,
		modified = 0,
		severity = 0,
	}
	tab.rendered = new_rendered(tab)
	return tab
end

-- States are rendered lazily through `rendered_mt` when first read, so a tab
-- that is never focused never renders its focused state.

--- Drop every cached render.
function M.rerender(tab)
	tab.rendered = new_rendered(tab)
end

--- Drop every cached render but keep the current display and width until
--- `set_display` runs (the render loop refreshes stale tabs on screen).
function M.mark_stale(tab)
	tab.rendered = new_rendered(tab)
	tab.stale = true
end

--- Drop the cached renders of the given states (keys of `states`).
function M.invalidate_states(tab, states)
	local rendered = tab.rendered
	for state in pairs(states) do
		rendered[state] = nil
	end
end

---@return boolean width_changed
function M.set_display(tab)
	local old_width = tab.width
	local rendered = tab.rendered[tab.visibility + tab.modified + tab.severity]
	---@cast rendered Rendered

	tab.stale = nil
	tab.display = rendered.display
	tab.width = rendered.width
	viewport.total_tabs_width = viewport.total_tabs_width + tab.width - old_width
	return tab.width ~= old_width
end

--- Recompute the path prefix and the render of the tab at `index`.
function M.refresh(index)
	local tab = tabs_cache[index]
	if not tab then
		return
	end
	tab.path = is_repeated_name(tab.tail) and tab.dir or ""
	M.rerender(tab)
	M.set_display(tab)
end

---@param tab Tab
---@return string tail of the tab that fits in `width`
function M.partial_left(tab, width, state)
	state = state or STATES.VISIBLE
	local components = get_components(tab, bor(state, tab.modified + tab.severity))
	local parts = {}
	local w = 0

	for i = #components, 1, -1 do
		local component = components[i]
		if w + component.text_width + (component.is_icon and 1 or 0) > width then
			local remaining = width - w
			if remaining > 0 then
				local part = strcharpart(component.text, component.text_width - remaining)
				parts[#parts + 1] = component.hl
					.. (component.on_click and component_on_click(tab.buf, component.comp_idx, part) or part)
			end
			break
		end
		w = w + component.text_width
		parts[#parts + 1] = component.hl .. (component.on_click or component.text)
	end

	local n = #parts
	for i = 1, math_floor(n / 2) do
		parts[i], parts[n - i + 1] = parts[n - i + 1], parts[i]
	end

	return tab_on_click(tab.buf) .. table_concat(parts)
end

---@param tab Tab
---@return string head of the tab that fits in `width`, padded to it
function M.partial_right(tab, width)
	local components = get_components(tab, STATES.VISIBLE + tab.modified + tab.severity)
	local parts = { tab_on_click(tab.buf) }
	local w = 0
	for i = 1, #components do
		local component = components[i]
		if w + component.text_width + (component.is_icon and 1 or 0) > width then
			local remaining = width - w
			if remaining > 0 then
				if component.is_icon and remaining == 1 and not I.tab.last_icon_blend then
					-- If not substitute the icon with one space, it blends with the next
					-- icon/indicator or got cut in half.
					parts[#parts + 1] = " "
				else
					local part = strcharpart(component.text, 0, remaining, 1)
					parts[#parts + 1] = component.hl
						.. (component.on_click and component_on_click(tab.buf, component.comp_idx, part) or part)
				end
				w = w + remaining
			end
			break
		end
		w = w + component.text_width
		parts[#parts + 1] = component.hl .. (component.on_click or component.text)
	end
	parts[#parts + 1] = spaces(math_max(0, width - w))
	return table_concat(parts)
end

return M
