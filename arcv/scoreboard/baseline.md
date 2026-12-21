# Scoreboard

- arcilator: LLVM version 24.0.0git; Optimized build with assertions.; CIRCT a0b2febf0
- circt-verilog: LLVM version 24.0.0git; Optimized build with assertions.; CIRCT a0b2febf0; slang version 11.0.385+44dc55f99
- verilator: Verilator 5.054 2026-11-01 rev v5.054
- sv-tests: 422e7fbba6c62a91334ca7558b18a4bbb8e93ff5
- per-step timeout: 60.0 s

## sv-tests

831 hand-written test files; 92 need the UVM library and are not run; 71 are expected to be rejected. The rest (should-pass), per LRM chapter:

| LRM chapter | tests | Verilator elaborates | circt-verilog lowers | arcilator compiles |
|---|---:|---:|---:|---:|
| 5 lexical conventions | 45 | 44 | 44 | 43 |
| 6 data types | 71 | 68 | 57 | 56 |
| 7 aggregate data types | 102 | 100 | 73 | 36 |
| 8 classes | 44 | 44 | 30 | 10 |
| 9 processes | 45 | 41 | 25 | 18 |
| 10 assignments | 9 | 9 | 7 | 7 |
| 11 operators and expressions | 85 | 81 | 79 | 59 |
| 12 procedural statements | 27 | 22 | 21 | 18 |
| 13 tasks and functions | 13 | 13 | 12 | 8 |
| 14 clocking blocks | 4 | 4 | 4 | 4 |
| 15 interprocess communication | 5 | 5 | 3 | 1 |
| 16 assertions | 23 | 20 | 19 | 3 |
| 18 constrained random | 56 | 56 | 6 | 6 |
| 20 utility system tasks | 47 | 46 | 37 | 22 |
| 21 I/O system tasks | 29 | 29 | 15 | 4 |
| 22 compiler directives | 56 | 24 | 55 | 53 |
| 23 modules and hierarchy | 3 | 3 | 3 | 3 |
| 24 programs | 1 | 1 | 1 | 1 |
| 25 interfaces | 1 | 1 | 1 | 1 |
| 26 packages | 2 | 2 | 2 | 2 |
| **total** | 668 | 613 (92%) | 494 (74%) | 355 (53%) |

Simulation tests (should-pass tests of type `simulation`). A run **passes** if it exits with code 0 and every `:assert:` line it prints is true (the criterion of sv-tests); it is **unchecked** if it exits with code 0 without printing any `:assert:` line, and has a **wrong result** if it exits with code 0 and an `:assert:` is false:

|  | tests |
|---|---:|
| simulation tests | 257 |
| Verilator: passes (all asserts true) | 194 |
| Verilator: runs, unchecked (no assert) | 56 |
| Verilator: wrong result (false assert) | 1 |
| circt-verilog lowers | 181 |
| arcilator compiles | 97 |
| arcilator: passes (all asserts true) | 76 |
| arcilator: runs, unchecked (no assert) | 18 |
| arcilator: wrong result (false assert) | 2 |

Wrong results:

- `chapter-11/11.3.5--expr_short_circuit.sv` (arcilator): assert failed: (False)
- `chapter-11/11.4.14.3--unpack_stream_pad-sim.sv` (arcilator): assert failed: (0 == 1)
- `chapter-11/11.4.5--equality-op.sv` (Verilator): assert failed: (0 == 1)

Should-fail tests: 71. A tool **rejects** a test if it reports an error; stopping at an unsupported construct or crashing is counted separately:

|  | Verilator | circt-verilog |
|---|---:|---:|
| rejects | 59 | 67 |
| unsupported construct | 1 | 4 |
| crashes | 1 | 0 |
| accepts (or timeout) | 10 | 0 |

## Probes

Design probes must compile; tb probes must run and print PASS (or the line the probe expects); `wrong` is a tb probe that ran without printing it.

| kind | probes | verilator | circt-verilog | arcilator |
|---|---:|---:|---:|---:|
| design | 19 | 19 | 17 | 9 |
| tb | 11 | 10 | 7 | 0 |
| total | 30 | 29 | 24 | 9 |

| probe | kind | feature | verilator | circt-verilog | arcilator |
|---|---|---|---:|---:|---:|
| d01_packed_union | design | packed union with struct members (instruction-format overlay) | pass | pass | fail |
| d02_latch | design | latch (always_latch register file) | pass | pass | pass |
| d03_multiclock | design | two unrelated clocks + a CDC synchronizer | pass | pass | fail |
| d04_negedge_async | design | negedge clock and async reset | pass | pass | fail |
| d05_gated_clock | design | latch-based clock gate | pass | pass | pass |
| d06_dpi | design | DPI-C import called from clocked logic | pass | pass | fail |
| d07_display | design | $display / $fatal in clocked logic | pass | pass | fail |
| d08_imm_assert | design | immediate assertion in clocked logic | pass | pass | fail |
| d09_sva | design | concurrent assertion (SVA) + cover property | pass | pass | fail |
| d10_covergroup | design | functional coverage (covergroup) | pass | fail | blocked |
| d11_multidriven_array | design | array elements written by two always_ff | pass | pass | pass |
| d12_false_comb_loop | design | structural (false) combinational loop through one always_comb | pass | pass | pass |
| d13_big_memory | design | 4 MiB memory array in an SV harness, $readmemh | pass | fail | blocked |
| d14_translate_off | design | pragma translate_off region with simulation-only code | pass | pass | pass |
| d15_interface | design | interface with modports | pass | pass | pass |
| d16_xprop | design | X values: x assignment, ===, casez with x | pass | pass | pass |
| d17_tristate | design | tri-state / inout bus | pass | pass | fail |
| d18_real | design | real arithmetic in a model | pass | pass | pass |
| d19_generate_params | design | parameters, generate-for, functions, packages, enums | pass | pass | pass |
| t01_timed_tb | tb | basic timed testbench: clock by #delay, $display, $finish | pass | pass | fail |
| t02_initial_display | tb | initial block with $display and format specifiers, no clock | pass | pass | fail |
| t03_fork_event | tb | fork/join, named events, wait, @(event) | pass | fail | blocked |
| t04_class_random | tb | classes, dynamic objects, randomize() with constraints | pass | fail | blocked |
| t05_queue_string | tb | queues, dynamic arrays, associative arrays, strings | pass | fail | blocked |
| t06_dut_tb | tb | DUT + testbench with clock, reset, stimulus and self-check | pass | pass | fail |
| t07_readmem | tb | $readmemh into a memory, file I/O | pass | pass | fail |
| t08_dpi_tb | tb | DPI-C import of a libc function from a testbench | pass | pass | fail |
| t09_xprop_tb | tb | 4-state X at simulation time (=== on uninitialised logic) | wrong | pass | fail |
| t10_sva_tb | tb | concurrent assertion firing in simulation | pass | pass | fail |
| t11_uvm_like | tb | virtual interface + class-based driver (UVM-style, without UVM) | pass | fail | blocked |
