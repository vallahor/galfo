-- Static bytecode global check + runtime state invariant assertions for Galfo.
local M = {}

local ALLOWED_GLOBALS = {
	vim = true,
	require = true,
	pairs = true,
	ipairs = true,
	next = true,
	type = true,
	pcall = true,
	xpcall = true,
	tostring = true,
	tonumber = true,
	setmetatable = true,
	getmetatable = true,
	rawget = true,
	rawset = true,
	select = true,
	unpack = true,
	error = true,
	assert = true,
	math = true,
	string = true,
	table = true,
	bit = true,
	os = true,
	io = true,
	print = true,
	_G = true,
	package = true,
}

--- Verify no unexpected global reads/writes exist anywhere in lua/galfo/*.lua.
function M.check_globals()
	local ok_bc, bc = pcall(require, "jit.bc")
	if not ok_bc then
		return
	end
	local files = vim.fn.glob("lua/galfo/*.lua", false, true)
	table.sort(files)
	for _, f in ipairs(files) do
		local chunk, lerr = loadfile(f)
		assert(chunk, "failed to load " .. f .. ": " .. tostring(lerr))
		local lines = {}
		bc.dump(chunk, {
			write = function(_, s)
				lines[#lines + 1] = s
			end,
			flush = function() end,
		}, true)
		local out = table.concat(lines)
		for g in out:gmatch('GGET%s+%d+%s+%d+%s+;%s+"([^"]+)"') do
			if not ALLOWED_GLOBALS[g] then
				error(f .. ": unexpected global read '" .. g .. "'")
			end
		end
		for g in out:gmatch('GSET%s+%d+%s+%d+%s+;%s+"([^"]+)"') do
			error(f .. ": unexpected global write '" .. g .. "'")
		end
	end
end

--- Assert Galfo internal invariants after an operation + render.
function M.check_state(S, render)
	local api = vim.api
	local buf_cache = S.buf_cache
	local tabs_cache = S.tabs_cache
	local buf_index = S.buf_index
	local viewport = S.viewport

	-- Force a render pass (GalfoRender must never crash).
	local rendered = render.render()
	assert(type(rendered) == "string", "render.render() must return a string")

	local n = #buf_cache
	assert(#tabs_cache == n, string.format("#tabs_cache (%d) ~= #buf_cache (%d)", #tabs_cache, n))

	local seen = {}
	local total_width = 0
	for i = 1, n do
		local buf = buf_cache[i]
		local tab = tabs_cache[i]
		assert(type(buf) == "number", "buf_cache[" .. i .. "] not number")
		assert(api.nvim_buf_is_valid(buf), "buf_cache[" .. i .. "] invalid bufnr " .. buf)
		assert(not seen[buf], "duplicate bufnr " .. buf .. " in buf_cache")
		seen[buf] = true
		assert(buf_index[buf] == i, string.format("buf_index[%d] = %s, expected %d", buf, tostring(buf_index[buf]), i))
		assert(tab and tab.buf == buf, string.format("tabs_cache[%d].buf mismatch", i))
		assert(type(tab.width) == "number" and tab.width >= 0, "invalid tab.width for buf " .. buf)
		total_width = total_width + tab.width
	end

	-- No stale entries in buf_index.
	for buf, idx in pairs(buf_index) do
		assert(seen[buf], string.format("stale buf_index[%d] = %s", buf, tostring(idx)))
	end

	assert(
		viewport.total_tabs_width == total_width,
		string.format("viewport.total_tabs_width (%d) ~= sum (%d)", viewport.total_tabs_width, total_width)
	)

	if n > 0 then
		assert(
			viewport.lo >= 1 and viewport.lo <= n,
			string.format("viewport.lo (%s) out of range 1..%d", tostring(viewport.lo), n)
		)
		assert(
			viewport.hi >= viewport.lo and viewport.hi <= n,
			string.format("viewport.hi (%s) out of range %d..%d", tostring(viewport.hi), viewport.lo, n)
		)
		assert(
			viewport.index >= 1 and viewport.index <= n,
			string.format("viewport.index (%s) out of range 1..%d", tostring(viewport.index), n)
		)
	end

	-- Verify repeated_names counts match actual entries.
	for tail, entry in pairs(S.repeated_names) do
		local c = 0
		for b in pairs(entry.bufs) do
			assert(seen[b], "stale buf " .. tostring(b) .. " in repeated_names[" .. tail .. "]")
			c = c + 1
		end
		assert(
			c == entry.count and c > 0,
			string.format("repeated_names[%s].count=%s actual=%d", tail, tostring(entry.count), c)
		)
	end

	-- Verify unnamed_bufs only tracks buffers still in buf_index.
	for b in pairs(S.unnamed_bufs) do
		assert(seen[b], "stale buf " .. tostring(b) .. " in unnamed_bufs")
	end
end

return M
