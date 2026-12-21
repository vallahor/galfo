# Galfo Fuzz Tests

Randomized fuzz runner that exercises random combinations of valid Galfo commands, buffer/window/sidebar/diagnostic/resize/session events, click handlers, and configuration variants, asserting zero crashes, zero unexpected global accesses (via LuaJIT bytecode inspection), and full internal state invariants after every step.

## Run

```sh
# Default (15 runs x 200 random steps with a fresh seed)
nvim --headless -u NONE -n --noplugin -l fuzz/run.lua

# Heavier run
nvim --headless -u NONE -n --noplugin -l fuzz/run.lua --runs 50 --steps 500

# Replay a failing seed deterministically
nvim --headless -u NONE -n --noplugin -l fuzz/run.lua --runs 1 --steps 200 --seed 12345 --verbose
```

Environment variables `GALFO_FUZZ_RUNS`, `GALFO_FUZZ_STEPS`, `GALFO_FUZZ_SEED`, and `GALFO_FUZZ_VERBOSE=1` are also supported.
