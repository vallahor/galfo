local S = require("galfo.state")
local config_mod = require("galfo.config")
local hl = require("galfo.highlights")
local icons = require("galfo.icons")
local Tab = require("galfo.tab")
local tabline = require("galfo.tabline")
local sidebar = require("galfo.sidebar")
local render = require("galfo.render")
local actions = require("galfo.actions")
local autocmds = require("galfo.autocmds")
local STATES = S.STATES
local I = S.opts

local Galfo = {}

-- Highlight helpers
Galfo.derive_hl = hl.derive_hl
Galfo.get_hex = hl.get_hex

-- Navigation, reordering, closing and pinning
for _, name in ipairs({
	"prev_tab",
	"next_tab",
	"prev_tab_cycle",
	"next_tab_cycle",
	"move_to_begin",
	"move_to_end",
	"move_tab_left",
	"move_tab_right",
	"move_tab_left_cycle",
	"move_tab_right_cycle",
	"move_tab_begin",
	"move_tab_end",
	"close_tab",
	"close_tab_left",
	"close_tab_right",
	"close_all_tab_left",
	"close_all_tab_right",
	"close_all_tabs",
	"close_all_tabs_ignore_pinned",
	"toggle_pin",
	"focus_by_index",
}) do
	Galfo[name] = actions[name]
end

-- Sessions (loaded lazily on first use)
local session_mod
local function get_session()
	if not session_mod then
		session_mod = require("galfo.session")
	end
	return session_mod
end

function Galfo.capture_session()
	return get_session().capture_session()
end

function Galfo.restore_session(state)
	return get_session().restore_session(state)
end

function Galfo.save_session(path, name)
	return get_session().save_session(path, name)
end

function Galfo.load_session(path, name)
	return get_session().load_session(path, name)
end

Galfo.execute_buf_queue = tabline.execute_buf_queue

_G.GalfoRender = render.render
_G.ComponentOnClick = actions.on_component_click
_G.TabOnClick = actions.on_tab_click
---@param list string[]
---@return table<string, true>
local function to_set(list)
	local set = {}
	for i = 1, #list do
		set[list[i]] = true
	end
	return set
end

--- Mark which render states change with the diagnostic counts.
local function init_dynamic(dynamic)
	I.dynamic = { index = false, diagnostics = {} }
	if not dynamic then
		return
	end

	I.dynamic.index = dynamic.index or false

	local severities = { STATES.ERROR, STATES.WARN, STATES.HINT, STATES.INFO }
	local function mark_diags(flag)
		for i = 1, #severities do
			local severity = severities[i]
			I.dynamic.diagnostics[flag + severity] = true
			I.dynamic.diagnostics[flag + STATES.MODIFIED + severity] = true
		end
	end

	if dynamic.diagnostics then
		mark_diags(STATES.VISIBLE)
		mark_diags(STATES.FOCUSED)
	elseif dynamic.visible and dynamic.visible.diagnostics then
		mark_diags(STATES.VISIBLE)
	elseif dynamic.focused and dynamic.focused.diagnostics then
		mark_diags(STATES.FOCUSED)
	end
end

function Galfo.setup(opts)
	local config = config_mod.resolve(opts)
	S.config = config

	I.diag_filter = config.diagnostics.filter
	I.diag_order = config.diagnostics.order
	I.tab = {
		on_click = config.tab.on_click,
		last_icon_blend = config.last_icon_blend,
	}
	I.resolve_buf_name = config.resolve_buf_name
	I.always_show_path = config.always_show_path
	I.tabs = config.tabs
	I.base_highlights = config.base_highlights
	I.ignore = {
		buftypes = to_set(config.ignore.buftypes),
		filetypes = to_set(config.ignore.filetypes),
		bufnames = to_set(config.ignore.bufnames),
	}
	I.should_quit = to_set(config.should_quit.filetypes)
	if config.focus_on_click then
		I.focus_on_click = config.focus_on_click
	end
	I.session_dir = config.session_dir or (vim.fn.stdpath("data") .. "/galfo")
	I.on_buf_replaced = config.on_buf_replaced
	I.restoring_session = false
	I.buf_queue = {}

	config.icons.enabled = icons.setup(config.icons)
	Tab.setup(config.tabs, config.base_highlights)
	sidebar.setup(config.sidebar)
	render.setup_indicators(config.indicators)

	S.viewport.sidebar_width = sidebar.render()
	S.viewport.width = vim.o.columns

	init_dynamic(config.dynamic)
	tabline.init_bufs()
	autocmds.setup(config)

	vim.o.tabline = "%!v:lua.GalfoRender()"
	vim.o.showtabline = 2
end
return Galfo
