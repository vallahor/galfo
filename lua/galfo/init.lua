local config = require("galfo.config").defaults

local bit = require("bit")
local band, bor, lshift, rshift = bit.band, bit.bor, bit.lshift, bit.rshift

local api, fn, bo = vim.api, vim.fn, vim.bo

local redrawtabline = vim.cmd.redrawtabline
local diagnostic_count = vim.diagnostic.count

local string_rep = string.rep
local string_gsub = string.gsub
local string_format = string.format

local math_min = math.min
local math_max = math.max
local math_ceil = math.ceil
local math_floor = math.floor

local table_concat = table.concat
local table_insert = table.insert
local table_remove = table.remove

local strcharpart = fn.strcharpart
local win_findbuf = fn.win_findbuf
local stdpath = fn.stdpath
local json_encode = vim.json.encode
local json_decode = vim.json.decode
local mkdir = fn.mkdir

local nvim_strwidth = api.nvim_strwidth
local nvim_buf_get_name = api.nvim_buf_get_name
local nvim_create_buf = api.nvim_create_buf
local nvim_get_current_win = api.nvim_get_current_win
local nvim_win_set_buf = api.nvim_win_set_buf
local nvim_win_is_valid = api.nvim_win_is_valid
local nvim_win_get_width = api.nvim_win_get_width
local nvim_set_current_buf = api.nvim_set_current_buf
local nvim_get_current_buf = api.nvim_get_current_buf
local nvim_buf_call = api.nvim_buf_call
local nvim_buf_is_valid = api.nvim_buf_is_valid
local nvim_buf_delete = api.nvim_buf_delete
local nvim_get_hl = api.nvim_get_hl
local nvim_set_hl = api.nvim_set_hl
local nvim_list_bufs = api.nvim_list_bufs
local nvim_win_get_position = api.nvim_win_get_position
local nvim_get_option_value = api.nvim_get_option_value
local nvim_win_resize = api.nvim_win_resize

local IS_WINDOWS = fn.has("win32") == 1
local HAS_HL_STACK = fn.has("nvim-0.12") == 1

local STATES = {
	VISIBLE = lshift(1, 0),
	FOCUSED = lshift(1, 1),
	MODIFIED = lshift(1, 2),
	ERROR = lshift(1, 3),
	WARN = lshift(1, 4),
	HINT = lshift(1, 5),
	INFO = lshift(1, 6),
}

local Galfo = {}
local I = {}

---@class ViewportState
---@field updated boolean
---@field size_changed boolean
---@field tab_width_changed boolean
---@field simple_redraw boolean
---@field tab_shrink boolean
---@field partial_left_redraw boolean
---@field partial_right_redraw boolean
local viewport_state = {
	updated = true,
	size_changed = false,
	tab_width_changed = false,
	simple_redraw = false,
	tab_shrink = false,
	partial_left_redraw = false,
	partial_right_redraw = false,
}

---@class Viewport
---@field display string
---@field width integer
---@field lo integer
---@field hi integer
---@field buf integer
---@field index integer
---@field truncate_left string
---@field truncate_right string
---@field truncate_left_width integer
---@field truncate_right_width integer
---@field indicator_first string
---@field indicator_last string
---@field indicator_first_width integer
---@field indicator_last_width integer
---@field prefix string
---@field postfix string
---@field viewport.left_reserved integer
---@field viewport.right_reserved integer
---@field endfix string
---@field total_tabs_width integer
local viewport = {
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
---@field enabled boolean
---@field rendered_visible string
---@field rendered_focused string
---@field label string
---@field label_width integer
---@field separator_wdith integer
---@field separator string
---@field width integer
---@field focus boolean
---@field winnr integer?
local sidebar = {
	rendered_visible = "",
	rendered_focused = "",
	label = "",
	label_width = 0,
	separator = "",
	separator_width = 0,
	width = 0,
	focus = false,
	enabled = true,
	winnr = nil,
}

local sidebar_filetypes = {}

---@type {[integer]: integer}
local buf_cache = {}

---@type {[integer]: integer?}
local buf_index = {}

---@type {[integer]: table<integer, integer>?}
local diag_cache = {}

---@type table<string, boolean?>
local hl_cache = {}

---@class Components
---@field text string
---@field text_width integer
---@field hl string
---@field on_click string?
---@field is_icon boolean
---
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
---@field path string
---@field buf integer
---@field width integer
---@field visibility integer
---@field severity integer
---@field modified integer
---@field icon TabIcon?
---@field rendered table<integer, Rendered?>

---@type {[integer]: Tab}
local tabs_cache = {}

---@type {[integer]: boolean?}
local tabs_pin_cache = {}

---@type {[string]: {count: integer, icon: string, color: string}?}
local icons_ext_cache = {}

---@type {[string]: {count: integer, bufs: table<integer, boolean?>}?}
local tabs_repeated_names_buf_cache = {}

local function init_dynamic(dynamic)
	if not dynamic then
		return
	end

	I.dynamic.index = dynamic.index or false

	local severity_states = { STATES.ERROR, STATES.WARN, STATES.HINT, STATES.INFO }

	local function mark_diags(flag)
		for i = 1, #severity_states do
			local severity = severity_states[i]
			I.dynamic.diagnostics[flag + severity] = true
			I.dynamic.diagnostics[flag + STATES.MODIFIED + severity] = true
		end
	end

	if dynamic.diagnostics then
		mark_diags(STATES.VISIBLE)
		mark_diags(STATES.FOCUSED)
		return
	end

	if dynamic.visible and dynamic.visible.diagnostics then
		mark_diags(STATES.VISIBLE)
	elseif dynamic.focused and dynamic.focused.diagnostics then
		mark_diags(STATES.FOCUSED)
	end
end

local function to_int(color)
	if type(color) == "string" then
		return tonumber(string_gsub(color, "^#", ""), 16)
	end
	return color
end

Galfo.derive_hl = function(group, overrides)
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
Galfo.get_hex = function(group)
	local ok, val = pcall(nvim_get_hl, 0, { name = group, link = false })
	if not ok or not val then
		return nil
	end
	return {
		fg = val.fg and string_format("#%06x", val.fg) or "",
		bg = val.bg and string_format("#%06x", val.bg) or "",
	}
end

---@type table<integer, table<integer, function>?>
local click_components_handlers = {}

---@type table<integer, function?>
local click_tab_handlers = {}

local function tab_on_click(bufnr)
	if I.focus_on_click then
		return "%" .. bufnr .. "@v:lua.TabOnClick@"
	end
	return ""
end

local function component_on_click(bufnr, index, text)
	return "%" .. (lshift(bufnr, 16) + index) .. "@v:lua.ComponentOnClick@" .. text .. "%X" .. tab_on_click(bufnr)
end

local function update_buf_cache()
	buf_index = {}
	viewport.total_tabs_width = 0
	for i = 1, #buf_cache do
		buf_index[buf_cache[i]] = i
		viewport.total_tabs_width = viewport.total_tabs_width + tabs_cache[i].width
	end
	viewport_state.updated = true
end

local function resolve_buf_repeated_names(tail)
	return tabs_repeated_names_buf_cache[tail] and tabs_repeated_names_buf_cache[tail].count > 1 and tail ~= ""
end

local get_icon_fn = {
	["mini.icons"] = function(ext)
		local icon, hl = I.icons.provider.get("extension", ext)
		if HAS_HL_STACK then
			return icon, hl
		end
		local color = nvim_get_hl(0, { name = hl, link = false })
		return icon, color.fg and string_format("#%06x", color.fg) or nil
	end,
	["nvim-web-devicons"] = function(ext)
		if HAS_HL_STACK and I.icons.provider.get_icon then
			return I.icons.provider.get_icon(nil, ext, { default = true })
		end
		return I.icons.provider.get_icon_color(nil, ext, { default = true })
	end,
}

local function icon_cache_insert(ext)
	if icons_ext_cache[ext] then
		icons_ext_cache[ext].count = icons_ext_cache[ext].count + 1
		return icons_ext_cache[ext].icon, icons_ext_cache[ext].color
	end
	local icon, color = I.get_icon(ext)
	icons_ext_cache[ext] = { icon = icon, color = color, count = 1 }
	return icon, color
end

local function icon_cache_remove(ext)
	if not icons_ext_cache[ext] then
		return
	end
	icons_ext_cache[ext].count = icons_ext_cache[ext].count - 1
	if icons_ext_cache[ext].count == 0 then
		icons_ext_cache[ext] = nil
	end
end

local function make_tab_icon(ext)
	if not config.icons.enabled then
		return nil
	end
	local icon, color = icon_cache_insert(ext)
	if icon == "" then
		icon_cache_remove(ext)
		return nil
	end
	return {
		str = icon,
		color = color,
	}
end

local diag_to_state = {
	[vim.diagnostic.severity.ERROR] = STATES.ERROR,
	[vim.diagnostic.severity.WARN] = STATES.WARN,
	[vim.diagnostic.severity.INFO] = STATES.INFO,
	[vim.diagnostic.severity.HINT] = STATES.HINT,
}

---@param old table<integer, integer>?
---@param new table<integer, integer>
local function same_diag_counts(old, new)
	if not old then
		return next(new) == nil
	end
	for severity = 1, 4 do
		if (old[severity] or 0) ~= (new[severity] or 0) then
			return false
		end
	end
	return true
end

local function resolve_severity(diags)
	if not diags then
		return 0
	end
	for i = 1, #I.diag_order do
		local diag = I.diag_order[i]
		if (diags[diag] or 0) > 0 then
			return diag_to_state[diag]
		end
	end
	return 0
end

local function resolve_hl(hl, state)
	local focused = band(state, STATES.FOCUSED) ~= 0
	local modified = band(state, STATES.MODIFIED) ~= 0
	local is_error = band(state, STATES.ERROR) ~= 0
	local is_warn = band(state, STATES.WARN) ~= 0

	if is_error or is_warn then
		local diag = hl.diagnostics and (is_error and hl.diagnostics.error or hl.diagnostics.warn)
		local variant = diag and (focused and diag.focused or diag.visible)
		if variant then
			if modified and variant.modified then
				return variant.modified
			end
			if variant.default then
				return variant.default
			end
		end
	end

	local focused_hl = (hl.focused or I.base_highlights.focused)
	local visible_hl = (hl.visible or I.base_highlights.visible)
	local bucket = focused and focused_hl or visible_hl
	if not bucket then
		return ""
	end
	if modified and bucket.modified then
		return bucket.modified
	end
	return bucket.default or ""
end

local function tab_update_path(tab)
	tab.path = resolve_buf_repeated_names(tab.tail) and tab.dir or ""
end

local function tab_resolve_state(tab, state)
	local tab_state = {
		name = tab.tail,
		index = buf_index[tab.buf] or #tabs_cache + 1,
		path = tab.path,
		is_focused = band(state, STATES.FOCUSED) ~= 0,
		is_modified = band(state, STATES.MODIFIED) ~= 0,
		is_pinned = tabs_pin_cache[tab.buf] ~= nil,
		diagnostics = diag_cache[tab.buf] or {},
	}

	-- register in the handlers the `tab.on_click` with the current buf
	click_tab_handlers[tab.buf] = I.tab.on_click

	-- init the tab with `tab.on_click`
	local display = { tab_on_click(tab.buf) }

	local tab_width = 0
	local components = {}

	for i = 1, #I.tabs do
		local comp = I.tabs[i]
		local hl = comp.highlights and resolve_hl(comp.highlights, state) or resolve_hl(I.base_highlights, state)
		local hl_prefix

		local text
		if comp.icon and tab.icon then
			if not comp.highlights and tab.icon.color and tab.icon.color ~= "" then
				if HAS_HL_STACK and tab.icon.color:byte(1) ~= 35 then
					hl_prefix = "%#" .. hl .. "#%$" .. tab.icon.color .. "$"
				else
					hl = Galfo.derive_hl(hl, { fg = tab.icon.color })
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

		if not text then
			goto continue
		end

		hl_prefix = hl_prefix or ("%#" .. hl .. "#")

		local text_width = nvim_strwidth(text)
		tab_width = tab_width + text_width

		if comp.on_click then
			local on_click_str = component_on_click(tab.buf, i, text)
			click_components_handlers[tab.buf] = click_components_handlers[tab.buf] or {}
			click_components_handlers[tab.buf][i] = comp.on_click
			display[#display + 1] = hl_prefix .. on_click_str
			components[#components + 1] = {
				text = text,
				text_width = text_width,
				hl = hl_prefix,
				is_icon = comp.is_icon or false,
				on_click = on_click_str,
			}
			goto continue
		end

		if text then
			display[#display + 1] = hl_prefix .. text
			components[#components + 1] = {
				text = text,
				text_width = text_width,
				hl = hl_prefix,
				is_icon = comp.is_icon or false,
			}
		end

		::continue::
	end

	return {
		components = components,
		display = table_concat(display),
		width = tab_width,
	}
end

local function tab_update(tab)
	local flags = tab.modified + tab.severity
	local _ = tab.rendered[STATES.VISIBLE + flags]
	local _ = tab.rendered[STATES.FOCUSED + flags]
end

local function tab_rerender(tab)
	tab.rendered = setmetatable({}, getmetatable(tab.rendered))
	tab_update(tab)
end

local function tab_set_new_display(tab)
	local old_width = tab.width
	local flags = tab.visibility + tab.modified + tab.severity
	local rendered = tab.rendered[flags]
	---@cast rendered Rendered

	tab.display = rendered.display
	tab.width = rendered.width
	viewport.total_tabs_width = viewport.total_tabs_width + tab.width - old_width
	return tab.width ~= old_width
end

---@param tab Tab
local function tab_partial_left(tab, width, state)
	state = state or STATES.VISIBLE
	---@type Components[]
	local components = tab.rendered[bor(state, tab.modified + tab.severity)].components
	---@type string[]
	local partial_left = {}
	---@type integer
	local w = 0
	local total = #components

	for i = total, 1, -1 do
		---@type Components?
		local component = components[i]
		---@cast component Components
		if w + component.text_width + (component.is_icon and 1 or 0) > width then
			local remaining = width - w
			---@cast remaining integer
			if remaining > 0 then
				local part = strcharpart(component.text, component.text_width - remaining)
				partial_left[#partial_left + 1] = component.hl
					.. (component.on_click and component_on_click(tab.buf, i, part) or part)
			end
			break
		end
		w = w + component.text_width
		partial_left[#partial_left + 1] = component.hl .. (component.on_click or component.text)
	end

	local n = #partial_left
	for i = 1, math_floor(n / 2) do
		partial_left[i], partial_left[n - i + 1] = partial_left[n - i + 1], partial_left[i]
	end

	return tab_on_click(tab.buf) .. table_concat(partial_left)
end

local function tab_partial_right(tab, width)
	---@type Components[]
	local components = tab.rendered[STATES.VISIBLE + tab.modified + tab.severity].components
	---@type string[]
	local partial_right = { tab_on_click(tab.buf) }
	---@type integer
	local w = 0
	for i = 1, #components do
		---@type Components
		local component = components[i]
		if w + component.text_width + (component.is_icon and 1 or 0) > width then
			local remaining = width - w
			---@cast remaining integer
			if remaining > 0 then
				if component.is_icon and remaining == 1 and not I.tab.last_icon_blend then
					-- If not substitute the icon with one space, it blends with the next
					-- icon/indicator or got cut in half.
					partial_right[#partial_right + 1] = " "
				else
					local text = component.text
					local part = strcharpart(text, 0, remaining, 1)
					partial_right[#partial_right + 1] = component.hl
						.. (component.on_click and component_on_click(tab.buf, i, part) or part)
				end
				w = w + remaining
			end
			break
		end
		w = w + component.text_width
		partial_right[#partial_right + 1] = component.hl .. (component.on_click or component.text)
	end
	local pad = string_rep(" ", math_max(0, width - w))
	partial_right[#partial_right + 1] = pad
	return table_concat(partial_right)
end

---@param buf integer
---@param dir string
---@param tail string
---@param ext string
---@return Tab
local function build_tab(buf, dir, tail, ext)
	local tab = {
		display = "",
		tail = tail,
		ext = ext,
		dir = dir,
		path = (I.always_show_path and dir) or resolve_buf_repeated_names(tail) and dir or "",
		icon = make_tab_icon(ext),
		buf = buf,
		width = 0,
		visibility = STATES.VISIBLE,
		modified = 0,
		severity = 0,
		rendered = {},
	}

	tab.rendered = setmetatable({}, {
		__index = function(t, state)
			local result = tab_resolve_state(tab, state)
			rawset(t, state, result)
			return result
		end,
	})

	return tab
end

local function refresh_tab(index)
	---@type Tab?
	local tab = tabs_cache[index]
	if not tab then
		return
	end
	tab_update_path(tab)
	tab_rerender(tab)
	tab_set_new_display(tab)
end

local function repeated_names_remove(buf, tail)
	if not tabs_repeated_names_buf_cache[tail] then
		return
	end
	tabs_repeated_names_buf_cache[tail].bufs[buf] = nil
	tabs_repeated_names_buf_cache[tail].count = tabs_repeated_names_buf_cache[tail].count - 1
	if tabs_repeated_names_buf_cache[tail].count == 0 then
		tabs_repeated_names_buf_cache[tail] = nil
	else
		for b, _ in pairs(tabs_repeated_names_buf_cache[tail].bufs) do
			if b ~= buf then
				refresh_tab(buf_index[b])
			end
		end
	end
end

local function repeated_names_insert(buf, tail)
	tabs_repeated_names_buf_cache[tail] = tabs_repeated_names_buf_cache[tail] or { count = 0, bufs = {} }
	if not tabs_repeated_names_buf_cache[tail].bufs[buf] then
		tabs_repeated_names_buf_cache[tail].bufs[buf] = true
		tabs_repeated_names_buf_cache[tail].count = tabs_repeated_names_buf_cache[tail].count + 1
		if tabs_repeated_names_buf_cache[tail].count > 1 then
			for b, _ in pairs(tabs_repeated_names_buf_cache[tail].bufs) do
				if b ~= buf then
					refresh_tab(buf_index[b])
				end
			end
		end
	end
end

local function resolve_update_tab(buf)
	local index = buf_index[buf]
	if not index then
		return
	end
	local old_tab = tabs_cache[index]
	if old_tab.icon then
		icon_cache_remove(old_tab.ext)
	end
	local tail = old_tab.tail
	local dir, new_tail, ext = I.resolve_buf_name(buf)
	if not I.always_show_path and tail ~= new_tail then
		repeated_names_remove(buf, tail)
		repeated_names_insert(buf, new_tail)
	end
	local tab = build_tab(buf, dir, new_tail, ext)
	tab_update(tab)
	tab_set_new_display(tab)
	tabs_cache[index] = tab
	update_buf_cache()
end

local function insert_buf_into_tabline(buf)
	local dir, tail, ext = I.resolve_buf_name(buf)
	if not I.always_show_path then
		repeated_names_insert(buf, tail)
	end
	local tab = build_tab(buf, dir, tail, ext)
	tab_update(tab)
	tab_set_new_display(tab)
	table_insert(buf_cache, buf)
	table_insert(tabs_cache, tab)
	viewport_state.tab_width_changed = true
	update_buf_cache()
end

local function init_bufs(bufs)
	bufs = bufs or nvim_list_bufs()
	for i = 1, #bufs do
		local buf = bufs[i]
		if bo[buf].buflisted and nvim_buf_is_valid(buf) and not buf_index[buf] then
			insert_buf_into_tabline(buf)
		end
	end

	local current_buf = nvim_get_current_buf()
	if buf_index[current_buf] then
		viewport.buf = current_buf
	end
end

---@param replace_windows boolean? move windows showing bufnr to a neighbor tab
local function remove_buf_from_tabline(bufnr, replace_windows)
	local index = buf_index[bufnr]
	if not index then
		return
	end

	---@type Tab
	local tab = tabs_cache[index]
	if tab.icon then
		icon_cache_remove(tab.ext)
	end
	repeated_names_remove(bufnr, tab.tail)

	table_remove(tabs_cache, index)
	table_remove(buf_cache, index)

	buf_index[bufnr] = nil
	diag_cache[bufnr] = nil
	tabs_pin_cache[bufnr] = nil
	click_tab_handlers[bufnr] = nil
	click_components_handlers[bufnr] = nil

	viewport_state.tab_width_changed = true

	if index == viewport.lo - 1 then
		viewport.lo = math_max(1, viewport.lo - 1)
		viewport.left_reserved = 0
	end

	-- Only close_tab moves the windows. On BufDelete Vim already handled them;
	-- switching a window or creating a buffer there cancels Vim's reuse of an
	-- empty [No Name] buffer on :edit and leaves orphan [No Name] buffers.
	local wins = replace_windows and win_findbuf(bufnr) or {}
	if #wins > 0 then
		---@type integer
		local replacement = buf_cache[index] or buf_cache[index - 1]
		if not replacement then
			local bufs = nvim_list_bufs()
			for i = 1, #bufs do
				local buf = bufs[i]
				if buf ~= bufnr and bo[buf].buflisted and nvim_buf_is_valid(buf) and nvim_buf_get_name(buf) == "" then
					replacement = buf
					break
				end
			end
			if not replacement then
				replacement = nvim_create_buf(true, false)
			end
		end

		local cur_win = nvim_get_current_win()
		for i = 1, #wins do
			local win = wins[i]
			nvim_win_set_buf(win, replacement)
			I.on_buf_replaced(cur_win, win)
		end
	end
	update_buf_cache()

	if I.dynamic.index then
		for i = index, #tabs_cache do
			tab_rerender(tabs_cache[i])
			tab_set_new_display(tabs_cache[i])
		end
	end
end

-- Buffer of the only tab in the FOCUSED state. Every focus change goes
-- through it, so a missed BufEnter cannot leave two focused tabs.
---@type integer?
local focused_buf = nil

---@return boolean width_changed
local function unfocus_tab()
	local index = focused_buf and buf_index[focused_buf]
	focused_buf = nil
	if not index then
		return false
	end
	local tab = tabs_cache[index]
	if tab.visibility == STATES.VISIBLE then
		return false
	end
	tab.visibility = STATES.VISIBLE
	return tab_set_new_display(tab)
end

--- @return integer
local function get_current_index()
	return buf_index[viewport.buf] or math_min(viewport.index or 1, #buf_cache)
end

---@type table<integer, string?>
local spaces_cache = {}

local function make_spaces(n)
	local str = spaces_cache[n]
	if not str then
		str = string_rep(" ", n)
		spaces_cache[n] = str
	end
	return str
end

local function sidebar_label_start(pad)
	local pad_left = math_ceil(0)
	local pad_right = math_floor(pad)
	return pad_left, pad_right
end

local function sidebar_label_mid(pad)
	local pad_left = math_ceil(pad / 2)
	local pad_right = math_floor(pad / 2)
	return pad_left, pad_right
end

local function sidebar_label_end(pad)
	local pad_left = math_ceil(pad)
	local pad_right = math_floor(0)
	return pad_left, pad_right
end

---@return integer
local function render_sidebar()
	if not sidebar.enabled or not sidebar.winnr or not nvim_win_is_valid(sidebar.winnr) then
		return 0
	end
	local sidebar_width = nvim_win_get_width(sidebar.winnr)
	if sidebar_width ~= sidebar.width then
		sidebar.width = sidebar_width
		local total_pad = math_max(0, sidebar_width - sidebar.label_width)
		local pad_left, pad_right = I.sidebar_label_position(total_pad)
		local spaces_left = make_spaces(pad_left)
		local spaces_right = make_spaces(pad_right)
		local label = spaces_left .. sidebar.label .. spaces_right
		local label_width = sidebar.label_width + pad_left + pad_right

		if label_width > sidebar_width then
			label = strcharpart(label, 0, sidebar_width)
		end

		sidebar.right = nvim_win_get_position(sidebar.winnr)[2] ~= 0

		if sidebar.right then
			sidebar.rendered_focused = "%#"
				.. config.sidebar.highlights.sep
				.. "#"
				.. sidebar.separator
				.. "%#"
				.. config.sidebar.highlights.label.focused
				.. "#"
				.. label
			sidebar.rendered_visible = "%#"
				.. config.sidebar.highlights.sep
				.. "#"
				.. sidebar.separator
				.. "%#"
				.. config.sidebar.highlights.label.visible
				.. "#"
				.. label
		else
			sidebar.rendered_focused = "%#"
				.. config.sidebar.highlights.label.focused
				.. "#"
				.. label
				.. "%#"
				.. config.sidebar.highlights.sep
				.. "#"
				.. sidebar.separator
			sidebar.rendered_visible = "%#"
				.. config.sidebar.highlights.label.visible
				.. "#"
				.. label
				.. "%#"
				.. config.sidebar.highlights.sep
				.. "#"
				.. sidebar.separator
		end
	end
	return sidebar_width + sidebar.separator_width
end

local function make_prefix(left_remaining, indicator)
	if viewport.lo > 1 then
		viewport.prefix = viewport.truncate_left
		if left_remaining > 0 then
			local size = left_remaining - indicator
			if size > 0 then
				viewport.prefix = viewport.prefix .. tab_partial_left(tabs_cache[viewport.lo - 1], size)
			end
		end
		viewport.left_reserved = left_remaining
	else
		viewport.prefix = viewport.indicator_first
		viewport.left_reserved = 0
	end
end

local function make_postfix(right_remaining, indicator)
	if viewport.hi < #tabs_cache then
		viewport.postfix = viewport.truncate_right
		if right_remaining > 0 then
			local size = right_remaining - indicator
			if size > 0 then
				viewport.postfix = tab_partial_right(tabs_cache[viewport.hi + 1], size) .. viewport.postfix
			elseif size < 0 then
				viewport.postfix = "%#TablineFill#" .. string_rep("-", right_remaining) .. viewport.postfix
			end
		end
		viewport.right_reserved = right_remaining
	else
		viewport.postfix = viewport.indicator_last
		viewport.right_reserved = 0
	end
end

local function get_viewport_hi(index, width)
	local w = tabs_cache[index].width
	local hi = index
	for pos = hi + 1, #tabs_cache do
		local tab_width = tabs_cache[pos].width
		if w + tab_width > width then
			break
		end
		w = w + tab_width
		hi = pos
	end
	return hi, width - w
end

local function get_viewport_lo(index, width)
	local w = tabs_cache[index].width
	local lo = index
	for pos = lo - 1, 1, -1 do
		local tab_width = tabs_cache[pos].width
		if w + tab_width > width then
			break
		end
		w = w + tab_width
		lo = pos
	end
	return lo, width - w
end

local function compute_left_indicator()
	return viewport.lo > 1 and viewport.truncate_left_width or 0
end

local function compute_right_indicator()
	return viewport.hi < #tabs_cache and viewport.truncate_right_width or 0
end

local function compute_both_indicators()
	return compute_left_indicator() + compute_right_indicator()
end

local function compute_left_remain_from_end(width)
	viewport.right_reserved = 0
	local indicator_left = viewport.truncate_left_width
	local indicator_right = viewport.indicator_last_width
	local indicators = indicator_left + indicator_right
	local lo, left_remaining = get_viewport_lo(#tabs_cache, width - indicators)
	return lo, left_remaining + indicator_left
end

local function compute_right_remain_from_start(width)
	viewport.left_reserved = 0
	local indicator_left = viewport.indicator_first_width
	local indicator_right = viewport.truncate_right_width
	local indicators = indicator_left + indicator_right
	local hi, right_remaining = get_viewport_hi(1, width - indicators)
	return hi, right_remaining + indicator_right
end

local function gen_prefix_postfix(left_remaining, right_remaining)
	local indicator_size = compute_both_indicators()

	make_prefix(left_remaining, indicator_size)
	make_postfix(right_remaining, indicator_size)
end

local function handle_index_before(width)
	local left_remaining = 0
	local right_remaining = 0
	viewport.lo = viewport.index
	if viewport.lo == 1 then
		viewport.hi, right_remaining = compute_right_remain_from_start(width)
	else
		local indicator = viewport.truncate_left_width + viewport.truncate_right_width
		viewport.hi, right_remaining = get_viewport_hi(viewport.lo, width - indicator)
		if viewport.hi == #tabs_cache then
			viewport.lo, left_remaining = compute_left_remain_from_end(width)
			right_remaining = 0
		else
			right_remaining = right_remaining + indicator
		end
	end
	viewport.left_reserved = 0

	gen_prefix_postfix(left_remaining, right_remaining)
end

local function handle_index_after(width)
	local left_remaining = 0
	local right_remaining = 0
	viewport.hi = viewport.index
	if viewport.hi == #tabs_cache then
		viewport.lo, left_remaining = compute_left_remain_from_end(width)
	else
		local indicator = viewport.truncate_left_width + viewport.truncate_right_width
		viewport.lo, left_remaining = get_viewport_lo(viewport.hi, width - indicator)
		if viewport.lo == 1 then
			viewport.hi, right_remaining = compute_right_remain_from_start(width)
			left_remaining = 0
		else
			left_remaining = left_remaining + indicator
		end
	end
	viewport.right_reserved = 0

	gen_prefix_postfix(left_remaining, right_remaining)
end

local function handle_size_change(width)
	viewport_state.size_changed = false
	local left_remaining = 0
	local right_remaining = 0

	if viewport.lo == 1 then
		viewport.hi, right_remaining = compute_right_remain_from_start(width)
		if viewport.index > viewport.hi then
			handle_index_after(width)
			return
		end
	elseif viewport.hi == #tabs_cache then
		viewport.lo, left_remaining = compute_left_remain_from_end(width)
		if viewport.index < viewport.lo then
			handle_index_before(width)
			return
		end
	else
		local indicators = viewport.truncate_left_width + viewport.truncate_right_width
		local reserved = viewport.right_reserved > 0 and viewport.right_reserved or indicators
		viewport.hi = math_min(viewport.hi, #tabs_cache)
		viewport.lo, left_remaining = get_viewport_lo(viewport.hi, width - reserved)
		if viewport.lo == 1 then
			viewport.hi, right_remaining = compute_right_remain_from_start(width)
		elseif viewport.index < viewport.lo then
			handle_index_before(width)
			return
		else
			make_prefix(left_remaining, 0)
			make_postfix(viewport.right_reserved, indicators)
			return
		end
	end

	gen_prefix_postfix(left_remaining, right_remaining)
end

local function handle_tab_width_change(width)
	local left_remaining = 0
	local right_remaining = 0
	viewport_state.tab_width_changed = false

	if viewport.lo == 1 then
		viewport.hi, right_remaining = compute_right_remain_from_start(width)
		if viewport.index > viewport.hi then
			handle_index_after(width)
			return
		end
	elseif viewport.hi == #tabs_cache then
		viewport.lo, left_remaining = compute_left_remain_from_end(width)
		if viewport.index < viewport.lo then
			handle_index_before(width)
			return
		end
	else
		local indicators = viewport.truncate_left_width + viewport.truncate_right_width
		if viewport.index == viewport.hi and viewport.right_reserved == 0 then
			viewport.lo, left_remaining = get_viewport_lo(viewport.hi, width - indicators)
			if viewport.lo == 1 then
				viewport.hi, right_remaining = compute_right_remain_from_start(width)
				gen_prefix_postfix(0, right_remaining)
				return
			else
				make_prefix(left_remaining, 0)
				return
			end
		end
		local reserved = viewport.left_reserved > 0 and viewport.left_reserved or indicators
		local extra = viewport.left_reserved > 0 and indicators or 0
		viewport.hi, right_remaining = get_viewport_hi(viewport.lo, width - reserved - extra)
		if viewport.hi == #tabs_cache then
			viewport.lo, left_remaining = compute_left_remain_from_end(width)
			right_remaining = 0
		elseif viewport.index > viewport.hi then
			handle_index_after(width)
			return
		else
			make_prefix(viewport.left_reserved, 0)
			make_postfix(right_remaining, 0)
			return
		end
	end

	gen_prefix_postfix(left_remaining, right_remaining)
end

---@param width integer
local function calc_truncated_tabs(width)
	if viewport.index > viewport.hi then
		handle_index_after(width)
	elseif viewport.index < viewport.lo then
		handle_index_before(width)
	elseif viewport_state.size_changed then
		handle_size_change(width)
	elseif viewport_state.tab_width_changed then
		handle_tab_width_change(width)
	else
		if viewport_state.partial_left_redraw then
			make_prefix(viewport.left_reserved, 0)
			viewport_state.partial_left_redraw = false
		end
		if viewport_state.partial_right_redraw then
			make_postfix(viewport.right_reserved, 0)
			viewport_state.partial_right_redraw = false
		end
	end
end

function I.GalfoRender()
	if
		viewport_state.updated
		or viewport_state.simple_redraw
		or viewport_state.size_changed
		or viewport_state.tab_width_changed
	then
		if sidebar.winnr and nvim_get_current_win() == sidebar.winnr then
			sidebar.focus = true
			viewport.buf = -1
		else
			-- The current buffer can change without BufEnter (noautocmd, or a
			-- switch inside another autocmd callback), so follow it here.
			local cur = nvim_get_current_buf()
			local cur_index = buf_index[cur]
			if cur_index then
				viewport.buf = cur
				viewport.index = cur_index
			else
				-- Not a tab (help, quickfix, ignored...): no tab is focused and the
				-- last index only anchors the viewport.
				viewport.buf = cur
				if unfocus_tab() then
					viewport_state.tab_width_changed = true
				end
			end
		end

		local n_tabs = #tabs_cache
		if n_tabs == 0 then
			viewport.display = viewport.endfix
			return viewport.display
		end
		if not viewport.index or viewport.index > n_tabs then
			viewport.index = math_min(viewport.index or 1, n_tabs)
		end
		local current_tab = tabs_cache[viewport.index]

		if not sidebar.focus and buf_index[viewport.buf] and current_tab.visibility ~= STATES.FOCUSED then
			if focused_buf ~= current_tab.buf and unfocus_tab() then
				viewport_state.tab_width_changed = true
			end
			current_tab.visibility = STATES.FOCUSED
			focused_buf = current_tab.buf
			if tab_set_new_display(current_tab) then
				viewport_state.tab_width_changed = true
			end
		end

		local width = viewport.width - viewport.sidebar_width

		if viewport_state.simple_redraw and not viewport_state.updated and not viewport_state.tab_shrink then
			viewport_state.simple_redraw = false
		else
			if viewport.total_tabs_width > width then
				calc_truncated_tabs(width)
			else
				viewport.lo = 1
				viewport.hi = #tabs_cache
				viewport.prefix = viewport.indicator_first
				viewport.postfix = ""
				viewport.left_reserved = 0
				viewport.right_reserved = 0
			end

			local indicators = 0
			if viewport.lo == 1 then
				indicators = viewport.indicator_first_width + viewport.truncate_right_width
			elseif viewport.hi == #tabs_cache then
				indicators = viewport.truncate_left_width + viewport.indicator_last_width
			else
				indicators = viewport.truncate_left_width + viewport.truncate_right_width
			end

			viewport_state.tab_shrink = current_tab.width > width - indicators

			if viewport_state.tab_shrink then
				local available = width
				viewport.lo = viewport.index
				viewport.hi = viewport.index
				if viewport.hi == #tabs_cache then
					viewport.prefix = viewport.truncate_left
					viewport.postfix = viewport.indicator_last
					available = available - viewport.truncate_left_width - viewport.indicator_last_width
				elseif viewport.lo == 1 then
					viewport.prefix = viewport.indicator_first
					viewport.postfix = viewport.truncate_right
					available = available - viewport.indicator_first_width - viewport.truncate_right_width
				else
					viewport.prefix = viewport.truncate_left
					viewport.postfix = viewport.truncate_right
					available = available - viewport.truncate_left_width - viewport.truncate_right_width
				end

				local buf = buf_cache[viewport.index]
				local focused = buf == viewport.buf and STATES.FOCUSED or STATES.VISIBLE
				viewport.tab_shrink_str = tab_partial_left(current_tab, available, focused)
			end
		end

		local sidebar_str = ""
		if viewport.sidebar_width > 0 then
			sidebar_str = sidebar.focus and sidebar.rendered_focused or sidebar.rendered_visible
		end

		local tabs = {}
		if not sidebar.right then
			tabs[#tabs + 1] = sidebar_str
		end
		tabs[#tabs + 1] = viewport.prefix

		local filled_spaces = 0
		if viewport_state.tab_shrink then
			tabs[#tabs + 1] = viewport.tab_shrink_str
		else
			for i = viewport.lo, viewport.hi do
				---@type Tab
				local tab = tabs_cache[i]
				tabs[#tabs + 1] = tab.display
				filled_spaces = filled_spaces + tab.width
			end
		end

		tabs[#tabs + 1] = "%X"
		tabs[#tabs + 1] = viewport.postfix
		tabs[#tabs + 1] = viewport.endfix

		if sidebar.right then
			local pad = ""
			if not viewport_state.tab_shrink then
				local indicators = 0
				if viewport.total_tabs_width > width then
					if viewport.lo == 1 then
						indicators = viewport.indicator_first_width + compute_right_indicator()
					elseif viewport.hi == #tabs_cache then
						indicators = compute_left_indicator() + viewport.indicator_last_width
					else
						indicators = compute_both_indicators()
					end
				else
					indicators = viewport.indicator_first_width
				end
				local remaining =
					math_max(0, width - viewport.left_reserved - viewport.right_reserved - filled_spaces - indicators)
				pad = make_spaces(remaining)
			end

			tabs[#tabs + 1] = pad .. sidebar_str
		end

		viewport_state.updated = false
		viewport_state.size_changed = false
		viewport_state.tab_width_changed = false
		viewport_state.simple_redraw = false
		viewport.display = table_concat(tabs)
	end
	return viewport.display
end

function Galfo.prev_tab()
	if sidebar.focus then
		return
	end

	local i = get_current_index()
	if i > 1 then
		nvim_set_current_buf(buf_cache[i - 1])
	end
end

function Galfo.next_tab()
	if sidebar.focus then
		return
	end

	local i = get_current_index()
	if i < #buf_cache then
		nvim_set_current_buf(buf_cache[i + 1])
	end
end

function Galfo.prev_tab_cycle()
	if sidebar.focus or #buf_cache == 0 then
		return
	end

	local n = #tabs_cache
	local i = ((get_current_index() - 2) % n) + 1
	nvim_set_current_buf(buf_cache[i])
end

function Galfo.next_tab_cycle()
	if sidebar.focus or #buf_cache == 0 then
		return
	end

	local n = #tabs_cache
	local i = (get_current_index() % n) + 1
	nvim_set_current_buf(buf_cache[i])
end

function Galfo.move_to_begin()
	if sidebar.focus or #buf_cache == 0 then
		return
	end

	local buf = buf_cache[1]
	nvim_set_current_buf(buf)
end

function Galfo.move_to_end()
	if sidebar.focus or #buf_cache == 0 then
		return
	end

	local buf = buf_cache[#buf_cache]
	nvim_set_current_buf(buf)
end

local function swap(i, j)
	buf_cache[i], buf_cache[j] = buf_cache[j], buf_cache[i]
	tabs_cache[i], tabs_cache[j] = tabs_cache[j], tabs_cache[i]
	buf_index[buf_cache[i]] = i
	buf_index[buf_cache[j]] = j

	if I.dynamic.index then
		tab_rerender(tabs_cache[i])
		tab_rerender(tabs_cache[j])

		local tab_i_changed = tab_set_new_display(tabs_cache[i])
		local tab_j_changed = tab_set_new_display(tabs_cache[j])

		if tab_i_changed or tab_j_changed then
			viewport_state.tab_width_changed = true
		else
			viewport_state.simple_redraw = true
		end
	end

	viewport.index = j
	viewport_state.updated = true
	redrawtabline()
end

function Galfo.move_tab_left()
	if sidebar.focus then
		return
	end

	local i = get_current_index()
	if i > 1 then
		swap(i, i - 1)
	end
end

function Galfo.move_tab_right()
	if sidebar.focus then
		return
	end

	local i = get_current_index()
	if i < #buf_cache then
		swap(i, i + 1)
	end
end

function Galfo.move_tab_left_cycle()
	if sidebar.focus then
		return
	end

	local i = get_current_index()
	if i > 1 then
		swap(i, i - 1)
	else
		Galfo.move_tab_end()
	end
end

function Galfo.move_tab_right_cycle()
	if sidebar.focus then
		return
	end

	local i = get_current_index()
	if i < #buf_cache then
		swap(i, i + 1)
	else
		Galfo.move_tab_begin()
	end
end

function Galfo.move_tab_begin()
	if sidebar.focus then
		return
	end

	local i = get_current_index()
	if i > 1 then
		local b = table_remove(buf_cache, i)
		table_insert(buf_cache, 1, b)
		local t = table_remove(tabs_cache, i)
		table_insert(tabs_cache, 1, t)
		update_buf_cache()

		if I.dynamic.index then
			for index = i, 1, -1 do
				tab_rerender(tabs_cache[index])
				tab_set_new_display(tabs_cache[index])
			end
			viewport_state.tab_width_changed = true
		end

		redrawtabline()
	end
end

function Galfo.move_tab_end()
	if sidebar.focus then
		return
	end

	local i = get_current_index()
	if i < #buf_cache then
		local b = table_remove(buf_cache, i)
		buf_cache[#buf_cache + 1] = b
		local t = table_remove(tabs_cache, i)
		tabs_cache[#tabs_cache + 1] = t
		update_buf_cache()

		if I.dynamic.index then
			for index = i, #tabs_cache do
				tab_rerender(tabs_cache[index])
				tab_set_new_display(tabs_cache[index])
			end
			viewport_state.tab_width_changed = true
		end

		redrawtabline()
	end
end

function Galfo.close_tab(bufnr, force)
	bufnr = bufnr == 0 and nvim_get_current_buf() or bufnr
	local index = buf_index[bufnr]
	if not index or tabs_pin_cache[bufnr] then
		return
	end

	if not force and bo[bufnr].modified then
		local choice = fn.confirm("Unsaved changes:", "&Save\n&Discard\n&Cancel", 1)
		if choice == 1 then
			local ok, err = pcall(nvim_buf_call, bufnr, function()
				vim.cmd.write()
			end)
			if not ok then
				-- Keep the buffer: closing it now would drop the unsaved changes.
				local msg = tostring(err)
				vim.notify(msg:match("E%d+:[^\n]*") or msg, vim.log.levels.ERROR)
				return
			end
			Galfo.close_tab(bufnr, true)
		elseif choice == 2 then
			Galfo.close_tab(bufnr, true)
		end
		return
	end

	remove_buf_from_tabline(bufnr, true)

	if I.should_quit[bo[bufnr].filetype] then
		vim.cmd.q()
	elseif nvim_buf_is_valid(bufnr) then
		nvim_buf_delete(bufnr, { force = true })
	end
end

function Galfo.close_tab_left(force)
	local index = buf_index[nvim_get_current_buf()]
	if not index then
		return
	end
	local bufnr = buf_cache[index - 1]

	Galfo.close_tab(bufnr, force)
end

function Galfo.close_tab_right(force)
	local index = buf_index[nvim_get_current_buf()]
	if not index then
		return
	end
	local bufnr = buf_cache[index + 1]

	Galfo.close_tab(bufnr, force)
end

function Galfo.close_all_tab_left(force)
	local index = buf_index[nvim_get_current_buf()]
	if not index then
		return
	end
	for i = index - 1, 1, -1 do
		Galfo.close_tab(buf_cache[i], force)
	end
end

function Galfo.close_all_tab_right(force)
	local index = buf_index[nvim_get_current_buf()]
	if not index then
		return
	end
	for i = #buf_cache, index + 1, -1 do
		Galfo.close_tab(buf_cache[i], force)

		viewport_state.tab_width_changed = true
	end
end

function Galfo.close_all_tabs(force)
	for i = #buf_cache, 1, -1 do
		Galfo.close_tab(buf_cache[i], force)
	end
end

function Galfo.close_all_tabs_ignore_pinned(force)
	tabs_pin_cache = {}
	for i = #buf_cache, 1, -1 do
		Galfo.close_tab(buf_cache[i], force)
	end
end

function Galfo.toggle_pin(bufnr)
	bufnr = bufnr == 0 and nvim_get_current_buf() or bufnr
	local index = buf_index[bufnr]
	if not index then
		return
	end

	tabs_pin_cache[bufnr] = not tabs_pin_cache[bufnr] and true or nil

	-- If not do this when pinning the first Scratch buffer
	-- the next buffer open, opens in that tab.
	-- Better than spread the logic across autocmds.
	if nvim_buf_get_name(bufnr) == "" then
		if tabs_pin_cache[bufnr] then
			bo[bufnr].modified = true
		elseif api.nvim_buf_line_count(bufnr) == 1 and api.nvim_buf_get_lines(bufnr, 0, 1, false)[1] == "" then
			-- Unpinned and still empty: drop the 'modified' flag set by the pin.
			bo[bufnr].modified = false
		end
	end

	local tab = tabs_cache[index]
	tab_rerender(tab)
	local width_changed = tab_set_new_display(tab)

	if viewport.lo <= index and index <= viewport.hi then
		if width_changed then
			viewport_state.tab_width_changed = true
		else
			viewport_state.simple_redraw = true
		end
		redrawtabline()
	end
end

function Galfo.focus_by_index(index)
	local buf = buf_cache[index]
	if buf == nil then
		return
	end

	nvim_set_current_buf(buf_cache[index])
end

local cleanup_scheduled = false

-- Delete [No Name] buffers that are empty, hidden and not pinned. Runs after a
-- file is shown, so an empty scratch buffer does not stay as an extra tab.
-- A buffer with text stays, even when Vim does not reuse it.
local function delete_empty_unnamed()
	if not cleanup_scheduled then
		return false
	end
	cleanup_scheduled = false
	local deleted = false
	for i = #buf_cache, 1, -1 do
		local buf = buf_cache[i]
		if
			buf
			and not tabs_pin_cache[buf]
			and nvim_buf_is_valid(buf)
			and nvim_buf_get_name(buf) == ""
			and bo[buf].buftype == ""
			and #win_findbuf(buf) == 0
		then
			local lines = api.nvim_buf_line_count(buf)
			if lines == 0 or (lines == 1 and api.nvim_buf_get_lines(buf, 0, 1, false)[1] == "") then
				nvim_buf_delete(buf, { force = true })
				deleted = true
			end
		end
	end
	return deleted
end

function Galfo.execute_buf_queue()
	if #I.buf_queue == 0 then
		return
	end
	local queue = I.buf_queue
	I.buf_queue = {}
	-- Drop hidden empty [No Name] tabs before inserting the new file and
	-- redrawing, so the tabline replaces [No Name] in place without a flicker.
	if cleanup_scheduled then
		delete_empty_unnamed()
	end
	for i = 1, #queue do
		---@type integer
		local buf = queue[i]
		if
			not nvim_buf_is_valid(buf)
			or not bo[buf].buflisted
			or buf_index[buf]
			or I.ignore.buftypes[bo[buf].buftype]
			or I.ignore.filetypes[bo[buf].filetype]
			or I.ignore.bufnames[nvim_buf_get_name(buf)]
		then
			goto continue
		end
		insert_buf_into_tabline(buf)
		::continue::
	end
	redrawtabline()
end

local function setup_autocmds()
	-- Queue on BufAdd as well as BufWinEnter. Some pickers (for example fff)
	-- bulk-open files with bufadd() and never display every added buffer in a
	-- window. Defer filtering so the creator can finish setting 'buflisted',
	-- 'buftype', and 'filetype' before `config.ignore` is evaluated.
	api.nvim_create_autocmd({ "BufAdd", "BufWinEnter" }, {
		callback = function(ev)
			local buf = ev.buf
			if not nvim_buf_is_valid(buf) or buf_index[buf] then
				return
			end
			if ev.event ~= "BufAdd" and not bo[buf].buflisted then
				return
			end
			if I.restoring_session and bo[buf].buflisted then
				insert_buf_into_tabline(buf)
			else
				I.buf_queue[#I.buf_queue + 1] = buf
				if #I.buf_queue == 1 then
					vim.schedule(Galfo.execute_buf_queue)
				end
			end
		end,
	})

	api.nvim_create_autocmd("BufWinEnter", {
		callback = function(ev)
			if
				cleanup_scheduled
				or not bo[ev.buf].buflisted
				or bo[ev.buf].buftype ~= ""
				or nvim_buf_get_name(ev.buf) == ""
			then
				return
			end
			cleanup_scheduled = true
			if #I.buf_queue == 0 then
				vim.schedule(function()
					if delete_empty_unnamed() then
						redrawtabline()
					end
				end)
			end
		end,
	})

	api.nvim_create_autocmd({ "BufEnter" }, {
		callback = function(ev)
			local buf = ev.buf
			if focused_buf ~= buf and unfocus_tab() then
				viewport_state.tab_width_changed = true
			end
			viewport.buf = buf

			if sidebar.enabled and sidebar_filetypes[bo[buf].filetype] then
				sidebar.winnr = ev.win or nvim_get_current_win()
			else
				sidebar.focus = false
			end

			viewport_state.updated = true
		end,
	})

	-- A wiped buffer is gone, even when pinned: drop its tab.
	api.nvim_create_autocmd("BufWipeout", {
		callback = function(ev)
			if not buf_index[ev.buf] then
				return
			end
			tabs_pin_cache[ev.buf] = nil
			remove_buf_from_tabline(ev.buf)
		end,
	})

	api.nvim_create_autocmd("BufDelete", {
		callback = function(ev)
			local bufnr = ev.buf
			local index = buf_index[bufnr]
			if not index or tabs_pin_cache[bufnr] then
				return
			end

			remove_buf_from_tabline(bufnr)
		end,
	})

	if not config.no_modified then
		local modified_opts = { buf = 0 }

		local function on_modified_changed(ev)
			local bufnr = ev.buf ~= 0 and ev.buf or nvim_get_current_buf()
			local index = buf_index[bufnr]
			if not index then
				return
			end

			---@type Tab
			local tab = tabs_cache[index]

			-- Typing in Insert mode can only set 'modified'; undo goes through TextChanged.
			if ev.event == "TextChangedI" and tab.modified ~= 0 then
				return
			end

			modified_opts.buf = bufnr
			local modified = nvim_get_option_value("modified", modified_opts) and STATES.MODIFIED or 0

			if tab.modified == modified then
				return
			end

			tab.modified = modified

			tab_rerender(tab)
			local width_changed = tab_set_new_display(tab)

			if viewport.lo <= index and index <= viewport.hi then
				if width_changed then
					viewport_state.tab_width_changed = true
				else
					viewport_state.simple_redraw = true
				end
				redrawtabline()
			end
		end

		if fn.exists("##BufModifiedSet") == 1 then
			api.nvim_create_autocmd("BufModifiedSet", { callback = on_modified_changed })
		else
			-- Nvim 0.13 removed BufModifiedSet. OptionSet does not fire for every
			-- 'modified' change, so the text and write events cover the rest.
			api.nvim_create_autocmd("OptionSet", { pattern = "modified", callback = on_modified_changed })
			api.nvim_create_autocmd(
				{ "TextChanged", "TextChangedI", "BufWritePost", "BufReadPost" },
				{ callback = on_modified_changed }
			)
		end
	end

	if not config.no_diagnostic then
		api.nvim_create_autocmd("DiagnosticChanged", {
			callback = function(ev)
				local index = buf_index[ev.buf]
				if not index then
					return
				end

				local old_counts = diag_cache[ev.buf]
				local new_counts = diagnostic_count(ev.buf, I.diag_filter)
				diag_cache[ev.buf] = new_counts

				---@type Tab
				local tab = tabs_cache[index]
				local new_severity = resolve_severity(new_counts)
				local severity_changed = tab.severity ~= new_severity
				-- Dynamic components show the counts, so they need a new render
				-- even when the severity stays the same.
				local counts_changed = next(I.dynamic.diagnostics) ~= nil
					and not same_diag_counts(old_counts, new_counts)

				if counts_changed then
					-- Plain assignment: reading tab.rendered[state] would render the
					-- state through __index only to drop it.
					for state in pairs(I.dynamic.diagnostics) do
						tab.rendered[state] = nil
					end
				end

				if severity_changed or counts_changed then
					tab.severity = new_severity
					tab_update(tab)
					local width_changed = tab_set_new_display(tab)

					if viewport.lo <= index and index <= viewport.hi then
						if width_changed then
							viewport_state.tab_width_changed = true
						else
							viewport_state.simple_redraw = true
						end
						redrawtabline()
					elseif viewport.lo - 1 == index and viewport.left_reserved > 0 then
						viewport_state.partial_left_redraw = true
						viewport_state.updated = true
						redrawtabline()
					elseif viewport.hi + 1 == index and viewport.right_reserved > 0 then
						viewport_state.partial_right_redraw = true
						viewport_state.updated = true
						redrawtabline()
					end
				end
			end,
		})
	end

	api.nvim_create_autocmd({ "VimResized", "WinResized" }, {
		callback = function()
			viewport.sidebar_width = render_sidebar()
			viewport.width = vim.o.columns
			viewport_state.size_changed = true
		end,
	})

	api.nvim_create_autocmd("BufFilePost", {
		callback = function(ev)
			resolve_update_tab(ev.buf)
		end,
	})
end

_G.GalfoRender = I.GalfoRender
vim.opt.tabline = "%!v:lua.GalfoRender()"
vim.opt.showtabline = 2

_G.ComponentOnClick = function(id, clicks, button, mods)
	local bufnr = rshift(id, 16)
	local comp_index = band(id, 0xFFFF)
	local fn_handler = click_components_handlers[bufnr] and click_components_handlers[bufnr][comp_index]
	if fn_handler then
		fn_handler(bufnr, clicks, button, mods)
	end
end

_G.TabOnClick = function(bufnr, clicks, button, mods)
	local tab = {
		bufnr = bufnr,
		focus = function()
			nvim_set_current_buf(bufnr)
		end,
		close = function(force)
			Galfo.close_tab(bufnr, force)
		end,
		toggle_pin = function()
			Galfo.toggle_pin(bufnr)
		end,
	}

	local tab_fn_handler = click_tab_handlers[bufnr]
	if tab_fn_handler then
		tab_fn_handler(tab, clicks, button, mods)
	end
end

local function save_layout()
	local cur_win = nvim_get_current_win()
	local win_bufs = {}
	local wins = api.nvim_list_wins()
	for i = 1, #wins do
		local win = wins[i]
		local buf = api.nvim_win_get_buf(win)
		local ft = bo[buf].filetype
		local bt = bo[buf].buftype
		local path = nvim_buf_get_name(buf)
		if bt == "" and path ~= "" and not sidebar_filetypes[ft] then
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
			local child = node[2][i]
			local serialized = serialize(child)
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

---@return integer? focus_win window of the leaf that had focus when saved
local function restore_layout(layout, bufs_by_path)
	-- Keep sidebars and one file window; close the rest.
	local base
	local cur = nvim_get_current_win()
	local wins = api.nvim_list_wins()
	local function is_file_win(win)
		return api.nvim_win_get_config(win).relative == ""
			and not sidebar_filetypes[bo[api.nvim_win_get_buf(win)].filetype]
	end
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
		local function count(node)
			if node.type == "leaf" then
				return 1
			end
			local n = 0
			for i = 1, #node.children do
				n = n + count(node.children[i])
			end
			return n
		end
		if #leaves == count(layout.tree) then
			pcall(vim.cmd, layout.sizes)
		end
	else
		for _ = 1, 2 do
			for i = 1, #leaves do
				local win, node = leaves[i][1], leaves[i][2]
				if node.width then
					if nvim_win_resize then
						pcall(nvim_win_resize, win, node.width, node.height or -1)
					else
						pcall(api.nvim_win_set_width, win, node.width)
						pcall(api.nvim_win_set_height, win, node.height)
					end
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
	local sanitized = string_gsub(cwd, IS_WINDOWS and "[/\\:]" or "/", "%%")
	return dir .. "/" .. sanitized .. ".json"
end

function Galfo.capture_session()
	local pins = {}
	local tabs = {}
	for i = 1, #buf_cache do
		local buf = buf_cache[i]
		local name = nvim_buf_get_name(buf)
		-- Unnamed buffers have no file to restore.
		if name ~= "" then
			tabs[#tabs + 1] = name
			if tabs_pin_cache[buf] then
				pins[name] = true
			end
		end
	end

	return {
		lo = viewport.lo,
		hi = viewport.hi,
		index = buf_index[viewport.buf] or viewport.index,
		pins = pins,
		layout = save_layout(),
		tabs = tabs,
		cwd = vim.uv.cwd(),
		cursor = api.nvim_win_get_cursor(nvim_get_current_win()),
	}
end

function Galfo.restore_session(state)
	if not state then
		return
	end
	I.restoring_session = true

	-- :cd fires DirChanged; vim.uv.chdir only changes the process directory.
	pcall(vim.cmd.cd, state.cwd)

	tabs_pin_cache = {}
	Galfo.close_all_tabs(false)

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
			fn.bufload(buf)
			bo[buf].buflisted = true
			tabs_pin_cache[buf] = state.pins[path] or nil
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

	init_bufs(bufs)
	local focus_win = restore_layout(state.layout, bufs_by_path)

	if focus_win and api.nvim_win_get_buf(focus_win) == target_buf then
		api.nvim_set_current_win(focus_win)
	else
		local wins = api.nvim_list_wins()
		for i = 1, #wins do
			local win = wins[i]
			if api.nvim_win_get_buf(win) == target_buf then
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
	delete_empty_unnamed()

	return missing
end

function Galfo.save_session(path, name)
	local dir = path or I.session_dir
	mkdir(dir, "p")

	local state = Galfo.capture_session()
	local f = io.open(session_json_path(path, name), "w")
	if f then
		f:write(json_encode(state))
		f:close()
	end
end

function Galfo.load_session(path, name)
	local f = io.open(session_json_path(path, name), "r")
	if not f then
		return
	end
	local content = f:read("*a")
	f:close()
	local ok, state = pcall(json_decode, content)
	if not ok or type(state) ~= "table" then
		vim.notify("galfo: invalid session file " .. session_json_path(path, name), vim.log.levels.ERROR)
		return
	end
	return Galfo.restore_session(state)
end

function Galfo.setup(opts)
	config = vim.tbl_deep_extend("force", vim.deepcopy(config), opts or {})

	I.diag_filter = config.diagnostics.filter
	I.diag_order = config.diagnostics.order
	I.tab = {}
	I.tab.on_click = config.tab.on_click

	I.tab.last_icon_blend = config.last_icon_blend

	I.resolve_buf_name = config.resolve_buf_name
	I.always_show_path = config.always_show_path

	I.tabs = config.tabs
	I.base_highlights = config.base_highlights

	I.ignore = { buftypes = {}, filetypes = {}, bufnames = {} }

	for _, buftype in ipairs(config.ignore.buftypes) do
		I.ignore.buftypes[buftype] = true
	end

	for _, filetype in ipairs(config.ignore.filetypes) do
		I.ignore.filetypes[filetype] = true
	end

	for _, bufname in ipairs(config.ignore.bufnames) do
		I.ignore.bufnames[bufname] = true
	end

	I.should_quit = {}
	for _, filetype in ipairs(config.should_quit.filetypes) do
		I.should_quit[filetype] = true
	end

	if config.icons.enabled then
		I.icons = {}

		local provider = config.icons.provider
		local ok, mod = pcall(require, provider)
		if ok then
			I.icons.provider = mod
			I.get_icon = get_icon_fn[provider]
		else
			local fallback = provider == "mini.icons" and "nvim-web-devicons" or "mini.icons"
			local ok2, mod2 = pcall(require, fallback)
			if ok2 then
				I.icons.provider = mod2
				I.get_icon = get_icon_fn[fallback]
			else
				config.icons.enabled = false
				I.get_icon = function()
					return "", ""
				end
			end
		end
	end

	sidebar.separator = config.sidebar.separator
	sidebar.separator_width = nvim_strwidth(config.sidebar.separator)

	sidebar.enabled = config.sidebar.enabled

	for _, ft in ipairs(config.sidebar.filetypes) do
		sidebar_filetypes[ft] = true
	end

	if config.sidebar.label_position == "start" then
		I.sidebar_label_position = sidebar_label_start
	elseif config.sidebar.label_position == "mid" then
		I.sidebar_label_position = sidebar_label_mid
	elseif config.sidebar.label_position == "end" then
		I.sidebar_label_position = sidebar_label_end
	else
		I.sidebar_label_position = sidebar_label_mid
	end

	sidebar.label = config.sidebar.label
	sidebar.label_width = nvim_strwidth(sidebar.label)

	if config.focus_on_click then
		I.focus_on_click = config.focus_on_click
	end

	viewport.truncate_left = "%#"
		.. config.indicators.truncate_left.highlight
		.. "#"
		.. config.indicators.truncate_left.text
	viewport.truncate_right = "%#"
		.. config.indicators.truncate_right.highlight
		.. "#"
		.. config.indicators.truncate_right.text

	viewport.truncate_left_width = nvim_strwidth(config.indicators.truncate_left.text)
	viewport.truncate_right_width = nvim_strwidth(config.indicators.truncate_right.text)

	viewport.indicator_first = "%#" .. config.indicators.first.highlight .. "#" .. config.indicators.first.text
	viewport.indicator_last = "%#" .. config.indicators.last.highlight .. "#" .. config.indicators.last.text

	viewport.indicator_first_width = nvim_strwidth(config.indicators.first.text)
	viewport.indicator_last_width = nvim_strwidth(config.indicators.last.text)

	viewport.sidebar_width = render_sidebar()
	viewport.width = vim.o.columns

	I.restoring_session = false
	I.buf_queue = {}

	I.session_dir = config.session_dir or (stdpath("data") .. "/galfo")

	I.dynamic = {
		diagnostics = {},
	}

	I.on_buf_replaced = config.on_buf_replaced

	init_dynamic(config.dynamic)
	init_bufs()
	setup_autocmds()
end

return Galfo
