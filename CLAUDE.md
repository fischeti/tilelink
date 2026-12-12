# tilelink

TileLink (TL-UL, TL-UH) RTL with struct ports, built and tested with astli and Verilator. Read
`README.md` for how link configs work and `docs/verification.md` for the current state of the
verification before changing either.

## Commands

- `just lint`: format check, lint, and a check of every test point. Run it before finishing.
- `just test [filter]`: build and run the test points, e.g. `just test xbar`.
- `just fmt`: format everything. Don't align code by hand.
- `just syn [filter]`: synthesize onto ASAP7 and print area and timing; see `docs/synthesis.md`.
- `just formal [filter]`: the proofs in `formal/` but the `slow` ones, with OSS CAD Suite's `sby`;
  `just formal-all [filter]` runs them all. See `docs/verification.md`.
- Read exit codes directly (`cmd > log; echo $?`). A pipe into `tail` hides a failure.
- A new or changed testbench may loop without advancing time, which `MaxCycles` does not catch.
  Run it under a time and memory limit first.

## Link configs

- `Cfg` is the link on a module's subordinate port. Anything else is its own parameter.
- A module whose manager link differs has a `localparam MstCfg`, and `tl_pkg` has a matching
  `tl_<module>_cfg(cfg, ...)` for the parent. Both must give the same value. An AXI link is a
  `tl_axi_pkg::axi_cfg_t`, and its config function is in `tl_axi_pkg`.
- The contract fields (`MaxSize`, `Atomics`, `AtomicSize`, `Hints`) never change types or behaviour. Use them
  only for static assertions and to leave logic out.
- A module with nothing to do on its link is wires (`gen_wires`), not an elaboration error.
- Don't store what follows from other fields. Add a function, like `tl_level` or `tl_has_bursts`.

## Adding or changing a module

1. `rtl/tl_<name>.sv`, one module per file, ports `slv_req_i`, `slv_rsp_o`, `mst_req_o`,
   `mst_rsp_i`, types from `` `TL_REQ_T(Cfg) `` and `` `TL_RSP_T(Cfg) ``.
2. The config function in `rtl/tl_pkg.sv`, if the manager link differs.
3. `checks/bind/tl_<name>_bind.sv`: a `tl_assert` on every port, the manager port with `MstCfg`.
4. `test/tb/tb_tl_<name>.sv`.
5. `syn/rtl/syn_tl_<name>.sv` and a `[top.syn_tl_<name>]` table in `syn/astli.toml`.
6. A row in `docs/modules.md` and in the testbench table of `docs/verification.md`. A module that
   changes a link also goes in the tables of `README.md`.

## RTL style

- `assign` for plain wiring; `always_comb` only where there is real procedural logic.
- Copy a whole struct where both sides have the same widths. Where a field's width differs, use
  `` `TL_SET_A `` or `` `TL_SET_D `` and set that field after it.
- Parameter checks are `` `CHL_STATIC_ASSERT(name, cond, msg) ``, never a hand-written generate
  `$error`.
- Lint findings are fixed by rewriting the code. Ask before adding a waiver.
- A comment that starts with the word "Verilator" is read as a pragma.

## Testbenches

- The testbench decides pass/fail: plain `assert (...) else $error(...)`, `$finish` at the end,
  clock, reset and timeout from `chl_tb_clk_rst`. No plusargs, no log grepping.
- Mark it `(* astli_test *)`. Configurations are `(* astli_sweep *)` parameters in the body.
- All phases run in one simulation. Error phases need `tl_assert` with `Fatal = 0`, and a bus
  reset between them. Never raise `+verilator+error+limit`: the run then exits 0.
- No fixed seeds. The seed comes from the test point's name or `--seed`.
- Show that a new check can fail: break the DUT, see the test fail, restore it, and add a line to
  the list in `docs/verification.md`.
- `checks/` and `vip/` are exported features (`assert` is `checks/` without the binds). They
  must not depend on each other. `test/` is the workspace member `tilelink-test`, which takes
  tilelink with both, as a dependent does.

## Prose

Comments and docs are short and plain. A header says what the module does in a few lines. No
design history, no "why not X". `docs/verification.md` is the current state, not a changelog.

## Git

Commit straight to `main` with conventional commit messages, as in `git log`. Push only when
asked. CI (`.github/workflows/ci.yml`) runs `just lint`, `just test` and the pre-commit hooks.

- release-please turns the subjects of `feat:` and `fix:` commits into `CHANGELOG.md` entries, so
  write them for a user of the modules: what changed for them, not how.
- Mark a commit breaking (`feat!:` or a `BREAKING CHANGE:` footer) only when it changes a released
  module's ports, parameters, defaults or behaviour.
- Never edit `CHANGELOG.md` or `.release-please-manifest.json` by hand; release-please writes them
  in its release pull request.
- Every new file starts with the copyright and SPDX header, as the others do. `reuse lint` checks.
