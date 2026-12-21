-- Randomized fuzz tester for Galfo.
-- Usage:
--   nvim --headless -u NONE -n --noplugin -l fuzz/run.lua
--   nvim --headless -u NONE -n --noplugin -l fuzz/run.lua --runs 25 --steps 300 --seed 12345

vim.o.swapfile = false
vim.opt.rtp:prepend(".")

local invariants = require("fuzz.invariants")
local ops_mod = require("fuzz.ops")

-- Parse CLI flags (--runs N, --steps N, --seed N, --verbose) and env fallbacks.
local cfg = {
	runs = tonumber(vim.env.GALFO_FUZZ_RUNS) or 15,
	steps = tonumber(vim.env.GALFO_FUZZ_STEPS) or 200,
	seed = tonumber(vim.env.GALFO_FUZZ_SEED) or nil,
	verbose = vim.env.GALFO_FUZZ_VERBOSE == "1",
}

local i = 1
while i <= #arg do
	local a = arg[i]
	if a == "--runs" and arg[i + 1] then
		cfg.runs = assert(tonumber(arg[i + 1]), "invalid --runs")
		i = i + 2
	elseif a == "--steps" and arg[i + 1] then
		cfg.steps = assert(tonumber(arg[i + 1]), "invalid --steps")
		i = i + 2
	elseif a == "--seed" and arg[i + 1] then
		cfg.seed = assert(tonumber(arg[i + 1]), "invalid --seed")
		i = i + 2
	elseif a == "--verbose" then
		cfg.verbose = true
		i = i + 1
	else
		i = i + 1
	end
end

local base_seed = cfg.seed or (os.time() * 1000 + (vim.uv.hrtime() % 100000))

--- Deterministic PRNG (xorshift32) so any seed replays identically across platforms.
local function make_rng(seed)
	local bit = require("bit")
	local state = bit.band(seed, 0x7FFFFFFF)
	if state == 0 then
		state = 0x6D2B79F5
	end
	return function(lo, hi)
		state = bit.bxor(state, bit.lshift(state, 13))
		state = bit.bxor(state, bit.rshift(state, 17))
		state = bit.bxor(state, bit.lshift(state, 5))
		local u = bit.band(state, 0x7FFFFFFF)
		if not lo then
			return u
		elseif not hi then
			return (u % lo) + 1
		else
			return lo + (u % (hi - lo + 1))
		end
	end
end

local function random_setup_opts(rng)
	local diag_choices = { false, true, { "error" }, { "error", "warn" } }
	local label_pos = { "start", "mid", "end" }
	local dyn_index = rng(2) == 1
	local dyn_diag = diag_choices[rng(#diag_choices)]
	local opts = {
		always_show_path = rng(2) == 1,
		dynamic = {
			index = dyn_index,
			diagnostics = dyn_diag,
		},
		sidebar = {
			enabled = rng(2) == 1,
			filetypes = { "NvimTree" },
			label = "Files",
			label_position = label_pos[rng(#label_pos)],
		},
	}
	-- Occasionally exercise custom tabs with index + diagnostic count components.
	if dyn_index or dyn_diag then
		opts.tabs = {
			{
				text = function(tab)
					return " " .. tostring(tab.index) .. ":"
				end,
			},
			{
				text = function(tab)
					return tab.name
				end,
			},
			{
				text = function(tab)
					local e = tab.diagnostics and tab.diagnostics[vim.diagnostic.severity.ERROR] or 0
					return e > 0 and (" E" .. e) or ""
				end,
			},
			{
				text = function(tab)
					return tab.pinned and "*" or " "
				end,
				on_click = function(bufnr)
					require("galfo").toggle_pin(bufnr)
				end,
			},
		}
	end
	return opts
end

local function reset_editor(Galfo, S, root)
	pcall(vim.cmd.cd, root)
	if #vim.api.nvim_list_wins() > 1 then
		pcall(vim.cmd, "only!")
	end
	Galfo.close_all_tabs_ignore_pinned(true)
	local scratch = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_win_set_buf(0, scratch)
	for _, b in ipairs(vim.api.nvim_list_bufs()) do
		if vim.api.nvim_buf_is_valid(b) and b ~= scratch then
			pcall(vim.api.nvim_buf_delete, b, { force = true })
		end
	end
	S.sidebar.winnr = nil
	S.sidebar.focus = false
	S.sidebar.width = 0
	vim.o.columns = 100
end

-- 1. Static bytecode global check first.
invariants.check_globals()

local Galfo = require("galfo")
local S = require("galfo.state")
local render = require("galfo.render")
local root = vim.uv.cwd()
local real_files = vim.fn.glob(root .. "/lua/galfo/*.lua", false, true)
table.sort(real_files)

local diag_ns = vim.api.nvim_create_namespace("galfo_fuzz")
local total_steps = 0
local t_start = vim.uv.hrtime()

for run_idx = 1, cfg.runs do
	local run_seed = base_seed + run_idx - 1
	local rng = make_rng(run_seed)

	-- Stub confirm() so closing modified buffers exercises Discard (2) / Cancel (3) without touching disk.
	vim.fn.confirm = function()
		return rng(2, 3)
	end

	local setup_opts = random_setup_opts(rng)
	Galfo.setup(setup_opts)
	reset_editor(Galfo, S, root)
	Galfo.setup(setup_opts)

	local ctx = {
		Galfo = Galfo,
		S = S,
		rng = rng,
		root = root,
		real_files = real_files,
		diag_ns = diag_ns,
		name_seq = 0,
		last_session = nil,
	}

	local ops = ops_mod.build(ctx)
	local total_weight = 0
	for _, op in ipairs(ops) do
		total_weight = total_weight + op.weight
	end

	local history = {}
	for step = 1, cfg.steps do
		local roll = rng(total_weight)
		local chosen = ops[#ops]
		local acc = 0
		for _, op in ipairs(ops) do
			acc = acc + op.weight
			if roll <= acc then
				chosen = op
				break
			end
		end

		local ok, desc_or_err = pcall(chosen.fn)
		if not ok then
			io.stderr:write(
				string.format(
					"\nFUZZ CRASH! run=%d/%d step=%d seed=%d op=%s\nError: %s\n",
					run_idx,
					cfg.runs,
					step,
					run_seed,
					chosen.name,
					tostring(desc_or_err)
				)
			)
			io.stderr:write("Replay: nvim --headless -u NONE -n --noplugin -l fuzz/run.lua --runs 1 --steps " .. step .. " --seed " .. run_seed .. "\n")
			io.stderr:write("Last ops:\n")
			for h = math.max(1, #history - 19), #history do
				io.stderr:write(string.format("  [%d] %s\n", h, history[h]))
			end
			io.stderr:write(string.format("  [%d] %s  <-- FAILED\n", step, chosen.name))
			os.exit(1)
		end

		history[step] = tostring(desc_or_err or chosen.name)

		local inv_ok, inv_err = pcall(invariants.check_state, S, render)
		if not inv_ok then
			io.stderr:write(
				string.format(
					"\nINVARIANT VIOLATION! run=%d/%d step=%d seed=%d after=%s\nError: %s\n",
					run_idx,
					cfg.runs,
					step,
					run_seed,
					history[step],
					tostring(inv_err)
				)
			)
			io.stderr:write("Replay: nvim --headless -u NONE -n --noplugin -l fuzz/run.lua --runs 1 --steps " .. step .. " --seed " .. run_seed .. "\n")
			io.stderr:write("Last ops:\n")
			for h = math.max(1, #history - 19), #history do
				io.stderr:write(string.format("  [%d] %s\n", h, history[h]))
			end
			os.exit(1)
		end

		total_steps = total_steps + 1
	end

	if cfg.verbose then
		io.write(string.format("run %d/%d (seed=%d): ok (%d steps)\n", run_idx, cfg.runs, run_seed, cfg.steps))
	end
end

local elapsed_ms = (vim.uv.hrtime() - t_start) / 1e6
io.write(
	string.format(
		"FUZZ_PASSED: %d runs x %d steps = %d ops (base_seed=%d, %.1f ms)\n",
		cfg.runs,
		cfg.steps,
		total_steps,
		base_seed,
		elapsed_ms
	)
)
