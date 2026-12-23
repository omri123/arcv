# case-fuzz

Differential fuzzing of the two ways `circt-verilog` lowers `unique` and
`unique0` case statements: independent conditionals (the default) and the
priority chain (`--unique-case-parallel=0`).

- `gen.py <seed> [--ff] [--full-case]` prints one random module. Its body
  mixes `unique`, `unique0`, `priority` and plain `case`/`casez`/`casex`
  statements, nested in each other and in `if`/`else`; whole, slice and field
  assignments; reads of the assigned variables inside and after the
  statements; function calls; default assignments in front for some variables
  and, for the others, often a statement that assigns them on every path
  without one. Items are mostly disjoint constants; some overlap, repeat, or
  contain X bits (Z bits with `--z-items`). In about a third of the statements the items are
  written as constant expressions that are not literals: concatenations
  (`{1'b0, 1'b?}`), `localparam`s, `localparam` opcodes concatenated with
  wildcard bits (`{P3, 2'b?1}`), slices of wider `localparam`s (`P5[6:4]`) and
  elements of `localparam` tables (`P2[1]`), keeping their X, Z and wildcard
  bits.
- A combinational body reads a variable only after a statement that assigns
  all of it on every path (a default assignment in front, or a statement that
  assigns it in every branch). A read before the block's own write makes the
  `always_comb` a latch whose value depends on the simulator's scheduling
  (IEEE 1800-2017 9.2.2.2.1; Verilator warns `ALWCOMBORDER` and returns either
  the old or the new value), so such modules cannot be compared with Verilator.
  `--latch-reads` restores the looser reads for runs without `--verilator`.
- Case items have no Z bits unless `--z-items` is given: Verilator rejects
  them (`Unsupported tristate construct`).
- `run.py` compiles every module with both lowerings, simulates both with
  `arcilator --run` over the same 128 inputs (clocked for `--ff`), and with
  `--verilator` also runs Verilator on them.

```sh
arcv/tools/case-fuzz/run.py --bin build/bin --verilator "$(which verilator)" \
    --seeds 0:1000 -j 8 --work /tmp/case-fuzz
arcv/tools/case-fuzz/run.py --bin build/bin --ff --seeds 0:500 -j 8
```

The run fails if a module builds with the priority chain and not with the
parallel lowering (`REGRESSION-BUILD`) or if the two compute different values
(`REGRESSION-VALUE`). Modules on which both lowerings agree with each other but
not with Verilator are listed as `REFERENCE`; they point at something else in
`circt-verilog` or `arcilator`. Modules that build but that Verilator rejects
are listed as `UNCOMPARED` and counted in the summary.

Not every generated module builds: a body without default assignments is often
a latch or a combinational loop, which `arcilator` rejects with either
lowering. Those modules only count if one lowering accepts them. Tool
invocations are limited to `--timeout` seconds.
