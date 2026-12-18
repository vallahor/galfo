-- A single tab: build, render its states, and partial renders for truncation.
local S = require("galfo.state")
local hl = require("galfo.highlights")
local icons = require("galfo.icons")

local bit = require("bit")
local band, bor, lshift = bit.band, bit.bor, bit.lshift

local nvim_strwidth = vim.api.nvim_strwidth
local strcharpart = vim.fn.strcharpart

local string_rep = string.rep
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
local click_tab_handlers = S.click_tab_handlers
local click_components_handlers = S.click_components_handlers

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

local function resolve_hl(hls, state)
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

	local bucket = focused and (hls.focused or I.base_highlights.focused) or (hls.visible or I.base_highlights.visible)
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

---@return Rendered
local function render_state(tab, state)
	local tab_state = {
		name = tab.tail,
		index = buf_index[tab.buf] or #tabs_cache + 1,
		path = tab.path,
		is_focused = band(state, STATES.FOCUSED) ~= 0,
		is_modified = band(state, STATES.MODIFIED) ~= 0,
		is_pinned = pins[tab.buf] ~= nil,
		diagnostics = diag_cache[tab.buf] or {},
	}

	-- register in the handlers the `tab.on_click` with the current buf
	click_tab_handlers[tab.buf] = I.tab.on_click

	-- init the tab with `tab.on_click`
	local display = { tab_on_click(tab.buf) }
	local tab_width = 0
	local components = {}
	local comps = I.tabs

	for i = 1, #comps do
		local comp = comps[i]
		local group = resolve_hl(comp.highlights or I.base_highlights, state)
		local hl_prefix

		local text
		if comp.icon and tab.icon then
			local color = tab.icon.color
			if not comp.highlights and color and color ~= "" then
				if HAS_HL_STACK and string_byte(color, 1) ~= 35 then
					hl_prefix = "%#" .. group .. "#%$" .. color .. "$"
				else
					group = hl.derive_hl(group, { fg = color })
				end
			end
			text = comp.icon(tab.icon.str, tab_state)
			comp.is_icon = true
		elseif comp.icon_custom then
			text = comp.icon_custom(tab_state)
			comp.is_icon = true
		elseif comp.static then
			text = comp.static
		elseif comp.text then
			text = comp.text(tab_state)
		end

		if text then
			hl_prefix = hl_prefix or ("%#" .. group .. "#")
			local text_width = strwidth(text)
			tab_width = tab_width + text_width

			local component = {
				text = text,
				text_width = text_width,
				hl = hl_prefix,
				is_icon = comp.is_icon or false,
			}
			if comp.on_click then
				local on_click_str = component_on_click(tab.buf, i, text)
				local handlers = click_components_handlers[tab.buf]
				if not handlers then
					handlers = {}
					click_components_handlers[tab.buf] = handlers
				end
				handlers[i] = comp.on_click
				component.on_click = on_click_str
				display[#display + 1] = hl_prefix .. on_click_str
			else
				display[#display + 1] = hl_prefix .. text
			end
			components[#components + 1] = component
		end
	end

	return {
		components = components,
		display = table_concat(display),
		width = tab_width,
	}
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
	local components = tab.rendered[bor(state, tab.modified + tab.severity)].components
	local parts = {}
	local w = 0

	for i = #components, 1, -1 do
		local component = components[i]
		if w + component.text_width + (component.is_icon and 1 or 0) > width then
			local remaining = width - w
			if remaining > 0 then
				local part = strcharpart(component.text, component.text_width - remaining)
				parts[#parts + 1] = component.hl
					.. (component.on_click and component_on_click(tab.buf, i, part) or part)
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
	local components = tab.rendered[STATES.VISIBLE + tab.modified + tab.severity].components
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
						.. (component.on_click and component_on_click(tab.buf, i, part) or part)
				end
				w = w + remaining
			end
			break
		end
		w = w + component.text_width
		parts[#parts + 1] = component.hl .. (component.on_click or component.text)
	end
	parts[#parts + 1] = string_rep(" ", math_max(0, width - w))
	return table_concat(parts)
end

return M
