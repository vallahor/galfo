-- Viewport: which tabs fit in the tabline, truncation and the final string.
local S = require("galfo.state")
local Tab = require("galfo.tab")
local tabline = require("galfo.tabline")

local nvim_strwidth = vim.api.nvim_strwidth
local nvim_get_current_win = vim.api.nvim_get_current_win
local nvim_get_current_buf = vim.api.nvim_get_current_buf

local string_rep = string.rep
local math_min = math.min
local math_max = math.max
local table_concat = table.concat

local STATES = S.STATES
local viewport = S.viewport
local viewport_state = S.viewport_state
local sidebar = S.sidebar
local buf_cache = S.buf_cache
local tabs_cache = S.tabs_cache
local buf_index = S.buf_index

local M = {}

function M.setup_indicators(indicators)
	local function hl_text(ind)
		return "%#" .. ind.highlight .. "#" .. ind.text
	end
	viewport.truncate_left = hl_text(indicators.truncate_left)
	viewport.truncate_right = hl_text(indicators.truncate_right)
	viewport.truncate_left_width = nvim_strwidth(indicators.truncate_left.text)
	viewport.truncate_right_width = nvim_strwidth(indicators.truncate_right.text)

	viewport.indicator_first = hl_text(indicators.first)
	viewport.indicator_last = hl_text(indicators.last)
	viewport.indicator_first_width = nvim_strwidth(indicators.first.text)
	viewport.indicator_last_width = nvim_strwidth(indicators.last.text)
end

local function make_prefix(left_remaining, indicator)
	if viewport.lo > 1 then
		viewport.prefix = viewport.truncate_left
		if left_remaining > 0 then
			local size = left_remaining - indicator
			if size > 0 then
				viewport.prefix = viewport.prefix .. Tab.partial_left(tabs_cache[viewport.lo - 1], size)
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
				viewport.postfix = Tab.partial_right(tabs_cache[viewport.hi + 1], size) .. viewport.postfix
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

local function compute_left_remain_from_end(width)
	viewport.right_reserved = 0
	local indicator_left = viewport.truncate_left_width
	local indicators = indicator_left + viewport.indicator_last_width
	local lo, left_remaining = get_viewport_lo(#tabs_cache, width - indicators)
	return lo, left_remaining + indicator_left
end

local function compute_right_remain_from_start(width)
	viewport.left_reserved = 0
	local indicator_right = viewport.truncate_right_width
	local indicators = viewport.indicator_first_width + indicator_right
	local hi, right_remaining = get_viewport_hi(1, width - indicators)
	return hi, right_remaining + indicator_right
end

local function gen_prefix_postfix(left_remaining, right_remaining)
	local indicator_size = compute_left_indicator() + compute_right_indicator()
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
			else
				make_prefix(left_remaining, 0)
			end
			return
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

--- Follow the current buffer and focus its tab.
local function sync_focus()
	if sidebar.winnr and nvim_get_current_win() == sidebar.winnr then
		sidebar.focus = true
		viewport.buf = -1
		return
	end
	-- The current buffer can change without BufEnter (noautocmd, or a
	-- switch inside another autocmd callback), so follow it here.
	local cur = nvim_get_current_buf()
	local cur_index = buf_index[cur]
	viewport.buf = cur
	if cur_index then
		viewport.index = cur_index
	elseif tabline.unfocus() then
		-- Not a tab (help, quickfix, ignored...): no tab is focused and the
		-- last index only anchors the viewport.
		viewport_state.tab_width_changed = true
	end
end

--- Fit the focused tab alone when it is wider than the tabline.
local function shrink_current(current_tab, width)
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

	local focused = buf_cache[viewport.index] == viewport.buf and STATES.FOCUSED or STATES.VISIBLE
	viewport.tab_shrink_str = Tab.partial_left(current_tab, available, focused)
end

local function layout(current_tab, width)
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

	local indicators
	if viewport.lo == 1 then
		indicators = viewport.indicator_first_width + viewport.truncate_right_width
	elseif viewport.hi == #tabs_cache then
		indicators = viewport.truncate_left_width + viewport.indicator_last_width
	else
		indicators = viewport.truncate_left_width + viewport.truncate_right_width
	end

	viewport_state.tab_shrink = current_tab.width > width - indicators
	if viewport_state.tab_shrink then
		shrink_current(current_tab, width)
	end
end

--- Padding that pushes a right sidebar label to the edge.
local function right_sidebar_pad(width, filled)
	if viewport_state.tab_shrink then
		return ""
	end
	local indicators
	if viewport.total_tabs_width > width then
		if viewport.lo == 1 then
			indicators = viewport.indicator_first_width + compute_right_indicator()
		elseif viewport.hi == #tabs_cache then
			indicators = compute_left_indicator() + viewport.indicator_last_width
		else
			indicators = compute_left_indicator() + compute_right_indicator()
		end
	else
		indicators = viewport.indicator_first_width
	end
	return S.spaces(math_max(0, width - viewport.left_reserved - viewport.right_reserved - filled - indicators))
end

---@return boolean width_changed
local function refresh_stale_range(lo, hi)
	local changed = false
	for i = math_max(lo, 1), math_min(hi, #tabs_cache) do
		local tab = tabs_cache[i]
		if tab.stale and Tab.set_display(tab) then
			changed = true
		end
	end
	return changed
end
-- Reused between renders to avoid a new table per redraw.
local parts = {}

---@return string
function M.render()
	if
		not viewport_state.updated
		and not viewport_state.simple_redraw
		and not viewport_state.size_changed
		and not viewport_state.tab_width_changed
	then
		return viewport.display
	end

	sync_focus()
	if tabline.flush_dirty() then
		viewport_state.tab_width_changed = true
	end

	local n_tabs = #tabs_cache
	if n_tabs == 0 then
		viewport_state.updated = false
		viewport_state.size_changed = false
		viewport_state.tab_width_changed = false
		viewport_state.simple_redraw = false
		viewport.display = viewport.endfix
		return viewport.display
	end
	if not viewport.index or viewport.index > n_tabs then
		viewport.index = math_min(viewport.index or 1, n_tabs)
	end
	local current_tab = tabs_cache[viewport.index]
	if current_tab.stale and Tab.set_display(current_tab) then
		viewport_state.tab_width_changed = true
	end

	if not sidebar.focus and buf_index[viewport.buf] and current_tab.visibility ~= STATES.FOCUSED then
		if S.focused_buf ~= current_tab.buf and tabline.unfocus() then
			viewport_state.tab_width_changed = true
		end
		current_tab.visibility = STATES.FOCUSED
		S.focused_buf = current_tab.buf
		if Tab.set_display(current_tab) then
			viewport_state.tab_width_changed = true
		end
	end

	local width = viewport.width - viewport.sidebar_width

	if viewport_state.simple_redraw and not viewport_state.updated and not viewport_state.tab_shrink then
		viewport_state.simple_redraw = false
	else
		layout(current_tab, width)
		-- Stale tabs keep their old width until refreshed: refresh the ones on
		-- screen and the neighbors that bound the viewport, and lay out again
		-- while a width changes.
		for _ = 1, 16 do
			if not refresh_stale_range(viewport.lo - 1, viewport.hi + 1) then
				break
			end
			viewport_state.tab_width_changed = true
			layout(current_tab, width)
		end
	end

	local sidebar_str = ""
	if viewport.sidebar_width > 0 then
		sidebar_str = sidebar.focus and sidebar.rendered_focused or sidebar.rendered_visible
	end

	local n = 0
	if not sidebar.right then
		n = n + 1
		parts[n] = sidebar_str
	end
	n = n + 1
	parts[n] = viewport.prefix

	local filled = 0
	if viewport_state.tab_shrink then
		n = n + 1
		parts[n] = viewport.tab_shrink_str
	else
		for i = viewport.lo, viewport.hi do
			local tab = tabs_cache[i]
			n = n + 1
			parts[n] = tab.display
			filled = filled + tab.width
		end
	end

	parts[n + 1] = "%X"
	parts[n + 2] = viewport.postfix
	parts[n + 3] = viewport.endfix
	n = n + 3

	if sidebar.right then
		parts[n + 1] = right_sidebar_pad(width, filled)
		parts[n + 2] = sidebar_str
		n = n + 2
	end

	viewport_state.updated = false
	viewport_state.size_changed = false
	viewport_state.tab_width_changed = false
	viewport_state.simple_redraw = false
	viewport.display = table_concat(parts, "", 1, n)
	return viewport.display
end

return M
