# Multi-threaded arcilator: design note (threads spike)

*Status: phase-0 spike, 2026-12-22, corrected after independent review. The prototype described
here is on branch `threads/spike`, a reference branch that is not meant to be merged; phase 1
rebuilds from its analysis. It is correct on the designs tested but it is a prototype; §8 lists
what is prototype-only.*

Goal of the threads track: `arcilator` models that run one simulation on several threads and
scale at least as well as `verilator --threads`. This note records how arcilator evaluates a
cycle today, which accesses would race, the architectures compared, what the prototype measures,
the architecture we recommend, what it asks of the other tracks, and the plan.

## 0. Summary

- **Recommendation.** Partition the logic of the clock edges by *state-write cones with
  replication* (the RepCut idea [1]), give every partition its own region of the state buffer, and
  run an edge in two phases: all partitions *evaluate* concurrently from the pre-edge state,
  then every partition *commits* its own next-state region. No partition ever waits for another
  inside a phase. Everything with an effect outside the state buffer (prints, DPI calls,
  `$finish`, tracing) stays on the calling thread in its original order.
- **Why this and not a Verilator-style task graph.** After `LowerState` the Arc IR already has
  the property the scheme needs: inside a clock block every value is computed from pre-edge
  state. Cutting it by cones needs no dependency scheduling, no cost-accurate static schedule and
  no mid-cycle waits, and the result does not depend on timing. The price is replicated logic,
  and it is small with a real hypergraph partitioner: **1.0 / 2.8 / 6.9 / 11.6%** of the clocked
  logic of BOOM mega at 2 / 4 / 8 / 16 partitions (§4).
- **Prototype.** `arcilator --threads=N` (pass `arc-partition-eval` plus a small spinning thread
  pool). It is cycle-identical to Verilator in lockstep on Rocket, BOOM small and BOOM mega at
  every partition count tested, and the order of side effects is the serial order (§5).
- **Measured** on a 32-core server (§6 says what else ran), 5 repetitions, spread ≤ 6%, speed
  relative to the
  single-threaded arcilator model:

  | Design | 2 threads | 4 threads | 8 threads | Verilator 5.054 `--threads`, same machine (relative to its own 1 thread) |
  |---|---:|---:|---:|---|
  | Rocket small | 1.19× | 1.50× | | 0.98× / 0.92× |
  | BOOM small | 2.10× | 2.40× | 3.22× | 1.21× / 1.77× / 2.15× |
  | BOOM mega | 1.86× | 3.69× (3.90× with profile feedback) | 5.98× | 2.49× / 8.53× / 12.65× |
  | BOOM mega, two cores | 2.12× | 3.64× | 6.70× | 1.74× / 6.06× / 16.7× |

  In absolute speed the threaded arcilator model is 0.95× / 0.55× / 0.60× of Verilator at
  2 / 4 / 8 threads on BOOM mega (1.27× at one thread), 1.77× / 0.88× / 0.58× on the two-core
  BOOM mega (1.46×), 0.79× / 0.62× / 0.68× on BOOM small (0.46×) and 0.87× / 1.15× on Rocket
  (0.71×).
- **What limits the prototype** (BOOM mega, §6.3): at 8 threads the slowest partition takes
  1.30× the mean because the static cost estimate is wrong by ±30% per partition; 16% of the
  wall time is serial (logic outside the clock blocks, per-eval spills); joins cost 7%.
  Verilator also needs less CPU per cycle once its model is split: its single-threaded model is
  cache-bound and its total CPU falls by more than a third from 1 to 4 threads, while
  arcilator's partitions need 17% less than its single-threaded model. How much of the gap at
  8 threads is balance and serial work, and how much is CPU efficiency, is **not settled** by
  these measurements (Verilator's CPU inside mtasks was not measured); phase 1 opens with that
  measurement (§8).
- **Measured on a 32-core server; an 8-core development machine gives the same direction with
  much more noise** (§6.4). All server numbers are from one machine and one day.

## 1. How arcilator evaluates a cycle today

The pipeline (`tools/arcilator`, `lib/Tools/arcilator/pipelines.cpp`) turns the flattened design
into one `arc.model` whose body is the eval function. The passes that define the execution model:

| Stage | Pass | What it fixes |
|---|---|---|
| Arc conversion | `ConvertToArcs`, `Dedup`, `FlattenModules` | Combinational logic becomes pure `arc.define` functions; registers become `arc.state` ops with a clock, optional enable and reset; memories become `arc.memory` with read and write ports |
| State lowering | `LowerState` | Emits the eval body: straight-line SSA code with explicit `arc.state_read` / `arc.state_write` / `arc.memory_read` / `arc.memory_write` on storage slots, clock edges as `scf.if` |
| | `MergeIfs`, `LowerArcsToFuncs` | Adjacent ifs with one condition merge; arcs become `func.func` |
| State allocation | `AllocateState` | Every slot gets a byte offset in one flat buffer (inputs, registers, memories, outputs, in order of creation; each slot aligned to its size up to 16 bytes) |
| | `ExtractModelFunctions` | The body becomes `@<model>_eval(storage)`; initial and final regions become functions of their own |
| LLVM | `LowerArcToLLVM` | A slot access is a GEP on the storage pointer plus a load or store |

The eval function of a design with one main clock looks like this (Rocket; BOOM has the same
shape with six clock blocks):

```
eval(storage):
  ; prologue: runs on every eval
  clk      = read in_clock;  prev = read prev_clk;  write prev_clk = clk
  posedge  = clk & ~prev
  x_old    = read some registers / memories      ; "old" values needed after the clock block
  if posedge {                                    ; clock block: 72% of the ops (Rocket), 79% (BOOM mega)
    v1 = read regA; v2 = read regB; ...           ; pre-edge values
    if reset { write regC = 0 } else { if en { write regC = f(v1, v2) } }
    write regA = g(v1, read regD)
    if wen { memory_write mem[addr] = data }
    ...
  }
  if posedge2 { ... }  ...                        ; other clocks; a second block of the first clock
  ; epilogue: outputs and pass-through logic, runs on every eval
  write out_x = h(read regA, read in_y)
```

Facts that matter for threading, read from `LowerState.cpp` and from the generated IR:

1. **There is one copy of every register.** There is no separate old and new buffer. A
   register's new value is computed from *old* values of its inputs (`Phase::Old`) and written in
   place. "Old" is guaranteed by **position**: `LowerState` emits every read of a state's
   pre-edge value before the write to that state, and when a later consumer still needs the old
   value it inserts a read just before the clock `if` and keeps the SSA value alive.
2. **Order inside the clock block is therefore load-bearing.** Reordering two statements, or
   running them at the same time, can turn an old read into a new read.
3. **Writes are conditional.** Enables and resets become nested `scf.if`s around the write
   (1,368 of 1,488 register writes in Rocket are nested), so a register that is not enabled is
   simply not written.
4. **Memories** are byte arrays in the same buffer. A write port is an `arc.memory_write` under
   its enable; a masked write reads the word, merges and writes it. Read ports are plain
   `arc.memory_read`s, placed before the writes of the same memory when old data is needed.
5. **Slots are byte-granular.** Two different states never share a byte, so there are no
   read-modify-write hazards between states (Verilator has them for packed bits). Neighbouring
   states do share cache lines.
6. **The driver calls eval several times per cycle** (inputs, rising edge, falling edge in our
   harnesses). Only the eval that sees the edge runs the clock blocks; the prologue and epilogue
   run every time.
7. **Effects outside the buffer** go through the runtime library (`ArcRuntime`): formatted
   printing (`sim.proc.print` → `arcRuntimeIR_format*`), `sim.clocked_terminate`, DPI calls
   (`func.call` to external functions), trace taps (a state write with a tap index appends to a
   trace buffer), and the per-eval "next wakeup" slot of timed processes
   (`arc.set_next_wakeup`). None of this is thread-safe today, and none of it needs to be for
   the single-threaded model.

### 1.1 What would race

If the statements of a clock block ran on several threads with no other change:

| # | Access pair | Example | Consequence |
|---|---|---|---|
| R1 | in-place register write vs. read of its old value by another cone | `write regA` on thread 1, `g(read regA)` for `regB` on thread 2 | `regB` computed from the new `regA`: wrong value, timing dependent |
| R2 | memory write vs. read port of the same memory | store queue write, load read | same |
| R3 | two writers of one state (reset `if` and enable `if` are separate statements; partial writes) | | lost update unless both stay on one thread in order |
| R4 | two write ports of one memory hitting one word in one cycle | | last-writer order must stay the program order |
| R5 | hoisted old-value reads (before the clock block) used inside it | | fine as long as they stay before the dispatch; they are values, not accesses |
| R6 | conditional write + deferred commit | a "next" copy that was not written this cycle | commit would install a stale value unless next == current is kept as an invariant |
| R7 | runtime effects: print, terminate, DPI, trace buffer, wakeup slot | two threads appending to one stream | interleaved or lost output, order depends on timing |
| R8 | false sharing | `regA` (thread 1) and `regB` (thread 2) in one cache line | correct but slow |
| R9 | prologue/epilogue and the other clock blocks | they read and write the same states | must not overlap the parallel phase |

R1–R4 and R6 are solved by the two-phase scheme of §3, R7 by keeping those effects serial,
R8 by the state layout, R9 by confining concurrency to one block at a time.

## 2. Architectures compared

### (a) State-write cones with replication, one barrier per edge (RepCut on the Arc IR)

- **Unit of partitioning:** a state write (with its enable/reset `if`s). Each unit goes to exactly
  one partition. A partition evaluates the whole fan-in cone of its units, back to state reads.
  Logic that several partitions need is *copied* into each of them.
- **Synchronisation:** none during evaluation: every partition reads pre-edge state only. One
  join, then the commit, then one more join.
- **Determinism:** by construction. A partition's inputs are the pre-edge state; no partition
  observes another one's progress.
- **Cost:** replicated work; shadow copies and a commit for the states that cross partitions;
  a hypergraph partitioner at compile time.

### (b) Static task graph over arcs (Verilator's mtasks)

How Verilator 5.054 does it, from its sources (`V3OrderParallel.cpp`,
`V3OrderMTask{Graph,Contraction,FixHazards}.cpp`, `V3ExecGraph.cpp`, `verilated_threads.{h,cpp}`):

- The fine-grained logic graph of the `nba` region is coarsened by greedy edge and sibling merges
  that minimise the critical path, until the best merge would exceed 60% of the ideal per-thread
  share. A cap of 50 mtasks per thread forces more merging: while more remain, the limit is
  raised by 20% and merging continues. Costs are static instruction-count estimates.
- Data hazards are removed by *ordering edges* only: per variable, writers are chained and
  readers bracketed between them, assuming every write is a read-modify-write. No variable is
  duplicated.
- Mtasks are packed onto threads by list scheduling, with a 30% "sandbag" on cross-thread
  completion times because cost estimates are, in the words of the source, typically off by ±60%. The result is a fully static
  per-thread sequence. At run time a thread spin-waits on the progress word of the producing
  thread before an mtask with a cross-thread dependency.
- Variables are sorted by the set of mtasks that write them, each group cache-line aligned.
- Only `nba` is parallel; triggers, `act`, `ico`, the testbench and the message drain are serial.
  `$display` and `$finish` inside mtasks are queued per thread and drained at the end of eval in
  mtask-id order (deterministic, but not the serial order); `$fwrite` is not queued; DPI imports
  that are not declared pure are serialised with each other by graph edges; `$random` is
  per-thread.
- The serial fallback is decided on every eval: if the static cost of the logic triggered in
  this eval is below a threshold (80,000 cost units), the mtasks run serially on the calling
  thread.

On the Arc IR the same design would schedule arcs (or statements of the clock block) as tasks
with dependency edges, keep single copies of all logic and of all state, and add ordering edges
between a register write and every reader of its old value.

- **Synchronisation:** every cross-thread dependency is a wait. Measured on Verilator (earlier
  work on this machine, BOOM mega and dual-core Rocket): cross-core data traffic and waiting were
  the main losses; thread utilisation was 70% at 4 threads and 46–48% at 8.
- **Critical path:** the coarsened graph has one. Verilator's was 8–12% of the work on BOOM mega
  at 8–16 threads, which bound it at 8 threads, although the fine-grained critical path of the
  same design is 0.3–0.5% of the work (ours: §4). The limit comes from coarsening, not the RTL.
- **Old-value reads make it worse on the Arc IR:** a register write must run after *all* readers
  of the old value, wherever they are. Those are exactly the edges replication deletes.
- **Determinism:** needs the ordering edges to be complete; a missing edge is a silent race.
- **Advantage:** no replicated work, and it handles logic that is not bounded by registers
  (long pass-through paths, latches, zero-delay loops between processes).

### (c) Variants considered

| Variant | Verdict |
|---|---|
| Per-instance partitions (one thread per core of a multi-core SoC) | A special case of (a): a hypergraph partitioner finds it when it exists (replication ≈ 0). Not general: a single BOOM core has no such cut |
| Per-clock-domain threads | Domains are very unequal (one clock holds 79–94% of the logic). Useful later as an *additional* axis: blocks of different clocks that fire in one eval and do not share state can run together |
| (a) for clocked logic + (b) for the rest | This is the long-term shape. Register-bounded logic gets cones; pass-through logic and, later, testbench processes get a (small) task graph or stay serial. Verilator also only parallelises its register-update region |
| Double buffering all state (ping-pong between two full buffers) | Removes the commit, but every state must then be written every cycle; arcilator's conditional writes (enable not set → no work) would be lost. Rejected |
| Locks or atomics on shared state | Non-deterministic order, slow. Rejected |

### Comparison

| Criterion | (a) cones + replication | (b) task graph |
|---|---|---|
| Extra work | replication: 1.0 / 3.4 / 7.3 / 13.7% at 2 / 4 / 8 / 16 (BOOM mega), plus commit copies (14–26 KB per cycle) | none |
| Waits per cycle | 2 joins | one per cross-thread dependency (hundreds) |
| Balance | partition weights within 5–8% at 2–4, 19–21% at 8 (cones are lumpy); cost-model error on top | same cost-model error; critical path adds a second limit |
| Sensitivity to cost-model error | a slow partition delays the join, nothing else | a mis-costed task stalls its consumers on other threads; needs sandbagging or PGO |
| Cache behaviour | each partition writes only its own regions; cross-partition reads touch other partitions' *current* regions, read-only during evaluation | variables sorted by writer set; values produced and consumed on different cores within the cycle |
| Determinism | structural | relies on complete ordering edges |
| Side effects | serial residual on the calling thread, original order | per-thread queues, drained at end of eval in task order |
| Compile time | hypergraph partitioning (1–3 s for BOOM mega); partition functions compile faster than one giant function | coarsening + scheduling |
| Logic not bounded by registers | needs a second mechanism | native |

## 3. The prototype: `arcilator --threads=N`

Pass `arc-partition-eval` (`lib/Dialect/Arc/Transforms/PartitionEval.cpp`) runs after state
allocation, on `@<model>_eval`. It transforms the clock blocks (the top-level `scf.if`s of eval);
the prologue and epilogue are unchanged and run on the calling thread.

**Region.** All clock blocks of eval are treated as one region when that is valid: no block may
read a state or memory that an earlier block writes (it would need the new value), and the
operations between the blocks (edge detectors of the later clocks) must be movable in front of
the first block. This holds on Rocket and BOOM (four and nine blocks). Otherwise only the largest
block is partitioned and the others stay serial.

**Analysis.**

1. Top-level operations of the clock blocks are split into *units* (operations with a write,
   including whole nested `scf.if` trees) and *pure* operations (everything else, including
   reads and calls to arcs).
2. Every access is resolved to a storage slot. A read that can follow a write of the same state
   on the same path is an error (it would need the new value; `LowerState` does not produce this
   on the designs tested; reads and writes in different branches of one `if` are fine).
3. Units that write the same state are tied together (R3).
4. Units are assigned to partitions, either by the built-in greedy heuristic or from a file
   produced by an external hypergraph partitioner (`--threads-dump-graph`, `--threads-assignment`).
   A partition contains its units plus the closure of the pure operations they use.
5. For each state: its writer partition and the set of reader partitions.

**Transformation.**

- **Partition functions.** `@<model>_eval_part<i>(storage)` is a clone of the region
  restricted to partition *i*, in the original order, each block under its own clock condition.
  Order inside a partition is preserved, so everything `LowerState` guaranteed by position still
  holds within it.
- **State regions** (R1, R8). Every state written in the block moves to a region owned by its
  writer partition, separated from other regions by at least a cache line:
  - *private*: read by no other partition; written in place as before;
  - *current* / *next*: read by another partition. Reads use *current*, writes go to *next*.
- **Commit** (R1, R6). After all partitions have finished, each partition copies its *next*
  region over its *current* region with one `memcpy` (`@<model>_eval_commit<i>`), on its own
  thread. *next* == *current* holds whenever no evaluation is in progress, so a conditional write
  that does not happen needs no special case; writes to such a state from outside the block
  (initial values, other clock blocks) are mirrored into *next* to keep the invariant.
- **Memories** (R2, R4). A write port in the block stores address, data and a valid flag into
  slots of its partition instead of writing. After the commit the calling thread applies the
  valid writes in program order.
- **Live-ins** (R5). Values computed before the block and used inside it are written to spill
  slots before the dispatch and read from there by the partitions.
- **Serial residual** (R7). Units with any other effect (and everything that uses their
  results) are not moved. They stay in eval, run after the partitions have finished and before
  the commit, in their original order, and see the same pre-edge state.
- **Eval** becomes: prologue; `if any edge { spill; spawn parts 1..N-1; part 0; join }`; what is
  left of the clock blocks (the serial residual); `if any edge { spawn commits; commit 0; join;
  apply memory writes }`; epilogue.

**Runtime** (`arcv/threads/arcv_threads.cpp`): `arcv_par_spawn(storage, fn, index)`,
`arcv_par_join(storage)`, `arcv_par_copy(storage, dst, src, size)`. Workers are persistent
threads that spin on one cache-line-aligned word each, so a dispatch is one line transfer each
way and no system call. `ARCV_THREAD_CPUS=c0,c1,…` pins the calling thread and the workers;
`ARCV_THREAD_PROF=1` prints the busy time of every partition. The same runtime is linked into
`arcilator` itself, so `arcilator --run --threads=N` works in the JIT.

## 4. Partitioning numbers

Graph of the partitioned region after state allocation (`--threads-dump-graph`): nodes are
top-level operations, weights estimate cost (one unit per 64 result bits, callee bodies included).

| Design | ops in eval | in the clock blocks | largest block alone | units | weight | critical path (share of weight) |
|---|---:|---:|---:|---:|---:|---:|
| Rocket small | 16,785 | 14,356 | 12,088 | 691 | 21,986 | 2.78% |
| BOOM small | 83,018 | 68,477 | 59,565 | 5,436 | 128,785 | 0.51% |
| BOOM mega | 234,350 | 195,897 | 185,541 | 17,166 | 493,970 | 0.32% |

(`ops in eval` counts constants and slot addresses, 37,000 of them in BOOM mega's prologue; the
real work outside the clock blocks of BOOM mega is about 1,700 operations per eval.)

Replicated weight and balance (heaviest partition ÷ ideal share): the RepCut partitioner (`rcp`,
Mt-KaHyPar, imbalance target 3%, seed 42) on the whole region, and for comparison the pass's
built-in greedy assignment on the largest block.

| Design | N | hypergraph: replicated | heaviest ÷ ideal | states crossing partitions (bytes committed per edge) | greedy: replicated | heaviest ÷ ideal |
|---|---:|---:|---:|---:|---:|---:|
| Rocket small | 2 | 1.5% | 1.02 | 157 of 1,258 (185) | 13.7% | 1.14 |
| | 4 | 4.9% | 1.15 | 310 (414) | 24–26% | 1.25 |
| BOOM small | 2 | 1.9% | 1.04 | 2,880 of 11,792 (4.1 KB) | | |
| | 4 | 3.5% | 1.14 | 6,681 (9.3 KB) | 12.7% | 1.13 |
| | 8 | 7.1% | 1.30 | 7,411 (10.6 KB) | | |
| BOOM mega | 2 | 1.0% | 1.02 | 6,713 of 35,660 (9.1 KB) | 6.4% | 1.06 |
| | 4 | 2.8% | 1.07 | 7,868 (10.4 KB) | 13.3% | 1.13 |
| | 8 | 6.9% | 1.18 | 19,917 (26.9 KB) | 23.0% | 1.24 |
| | 16 | 11.6% | 1.43 | 27,264 (36.5 KB) | | |
| BOOM mega, two cores | 2 | 0.0% | 1.00 | 2,068 of 70,506 (3.7 KB) | | |
| | 4 | 0.9% | 1.03 | 15,828 (21.5 KB) | 7.6% | 1.08 |
| | 8 | 3.1% | 1.08 | 17,710 (26.2 KB) | | |
| | 16 | 6.9% | 1.19 | | | |

- On the dual-core design (982,242 weight units, 33,846 units) the partitioner finds the cut
  between the cores by itself: nothing is replicated at 2 partitions, and 16 partitions cost
  what 8 cost on one core. Thread counts scale with design size.
- The hypergraph partitioner replicates 3–6× less than the greedy heuristic and runs in 1–3
  seconds on BOOM mega. (Replication turned out not to be what limits speed at 4 partitions:
  §6.2.)
- The numbers agree with an independent estimate made earlier on the `hw`-level netlist of the
  same design with different weights (3.2 / 9.7 / 18.8% at 4 / 8 / 16).
- Not every design can be cut. Snitch has 15 units (its register file is one array-typed state)
  whose cones share nearly all logic: the greedy assignment replicates 72% at 2 partitions.
  The pass leaves such a model serial (predicted speedup of the clocked logic, total weight ÷
  heaviest partition plus serial residual, below 1.3; `--threads-min-speedup`). State
  granularity (array registers as memories) decides whether they can be partitioned at all.
- At 16 partitions balance (1.43) is the larger loss: single cones are too big. Splitting heavy
  cones (replicating more) or a unit finer than a merged `if` tree is the remedy.
- The fine-grained critical path is 0.3% of the work on BOOM mega: the RTL itself limits neither
  architecture.
- Compile time: the partitioned BOOM mega model builds faster than a single function
  (arcilator + `opt -O1` + `llc -O3` + driver on the server: 105–130 s for 2–16 partitions
  against 181 s for one partition), because the partition functions are smaller.

## 5. Correctness

- **Lockstep against Verilator.** The benchmark drivers run the arcilator model and a
  single-threaded Verilator 5.054 model of the same design in one process and compare all ports
  after every eval. Every threaded arcilator build passed on five programs (median, qsort,
  dhrystone, memcpy, multiply; 15k–464k cycles each) with the reference cycle counts:
  Rocket small at 2 and 4 partitions, BOOM small at 2, 4 and 8, BOOM mega at 1, 2, 4, 8 and 16,
  the two-core BOOM mega at 2, 4, 8 and 16 (two programs),
  with fused clock blocks and with only the largest block partitioned, with hypergraph, greedy
  and profile-guided assignments, with and without state relocation. Snitch (SystemVerilog
  through `circt-verilog`) passes at 2 partitions on three programs.
- **ISA suite in lockstep** (riscv-tests rv64ui/um/ua/uc, 86 tests): 86 of 86 pass on Rocket small
  at 4 partitions, BOOM small at 4 and BOOM mega at 4 and 8.
- **Timing runs.** Every run of every variant in §6 simulated exactly the cycle count of the
  single-threaded model.
- **Order of side effects.** `integration_test/arcilator/JIT/threads.mlir`: a model with two
  clocked DPI calls that print; the output of `--threads=1|2|3` is byte-identical to the
  single-threaded model's.
- **Unit tests.** `test/Dialect/Arc/partition-eval*.mlir`: shadowing, commit, deferred memory
  writes, spills, the serial residual, block fusion and its refusal, and the diagnostics.
- **Independent review.** A reviewer who did not write the pass tried to break it: 90 random
  designs (4–14 registers with enables and resets, memories with several ports, two clocks or a
  derived clock) at 1, 2, 3 and 5 partitions against the serial model, and 24 of the JIT
  integration tests at 1–3 partitions, showed no difference. The review found six defects
  outside what Rocket and BOOM exercise (two models in one module, tracing, serial operations
  that take a storage handle, a state written by a group of units, a unit with a result,
  a live-in value without a bit width); all are fixed or refused with a diagnostic and have
  regression tests (`partition-eval-*.mlir`, `JIT/threads-two-models.mlir`). The code generated
  for Rocket and BOOM is byte-identical before and after these fixes.
- **Second review.** ThreadSanitizer on the instrumented 4-partition Rocket model and the runtime,
  in lockstep on two programs: no report (and immediate reports when the join is disabled).
  Targeted designs (old-value reads across partitions, wide registers, two clocks, derived and
  gated clocks, negedge flops, multi-port and masked memories, initial values, DPI calls with
  global state) at 1, 2, 3, 4 and 7 partitions against the serial model, all state compared
  after every eval: no difference. Without `--threads` the generated LLVM IR and state file are
  byte-identical to the base. The one silent difference found is the external-write case of §7.
- Clocked `$display`/`$finish` could not be tested: the serial flow does not accept them at this
  base, so the order of serial effects is covered by the DPI tests only.
- `check-circt` passes with the pass in the tree (it is off unless `--threads` is given).

## 6. Measurements

**Setup.** A 32-core server (no SMT, 1 MB L2 per core, four groups of 8 cores each sharing an
L3). Benchmark drivers with eval timers off; 5 repetitions, variants interleaved per repetition;
the tables give the geometric mean over five programs (median, qsort, dhrystone, memcpy,
multiply) of the per-program median speed in simulated kHz. Verilator 5.054 is built as a
throughput model (`-O3 --x-assign fast --x-initial fast --no-assert`, clang `-O3`); arcilator
models are `opt -O3 | llc -O3` (Rocket) and `opt -O1 | llc -O3` (BOOM). Partitions come from the
hypergraph partitioner unless noted. The driver calls eval three times per cycle; one of them
sees the clock edge.

- **What else ran on the server.** Three sessions. In the first two, the BOOM mega campaign ran
  on cores 8–23 while the BOOM small and Rocket campaigns ran at the same time on cores 24–31
  (another L3 group); in the second session short profiling runs also used cores 24–31 during
  the BOOM mega campaign. Nothing else ran. The single-threaded repetitions of BOOM mega are
  the same whether or not they overlapped with the other campaign, so the effect appears to be
  nil, but the campaigns were not exclusive. The two-core campaign (third session) ran alone.
- **Pinning differs between the simulators.** Every run is restricted to its cores with
  `taskset` (one L3 group; two groups for 16 threads). The arcilator runtime additionally pins
  each of its threads to one core of the set. Verilator skips its own thread placement when the
  affinity is already restricted, so its threads float within the set. This can only hurt
  Verilator, slightly.
- **Sessions.** Tables in §6.1 are from the second session (BOOM mega, BOOM small, Rocket) and
  the third (two cores), except where a row says otherwise.

### 6.1 Scaling

| BOOM mega | arcilator kHz | vs. 1 thread | Verilator kHz | vs. 1 thread | arcilator ÷ Verilator |
|---|---:|---:|---:|---:|---:|
| 1 thread | 11.13 | 1.00× | 8.74 | 1.00× | 1.27 |
| 2 threads | 20.68 | 1.86× | 21.77 | 2.49× | 0.95 |
| 4 threads | 41.08 | 3.69× | 74.60 | 8.53× | 0.55 |
| 4 threads, profile feedback | 43.44 | 3.90× | | | 0.58 |
| 8 threads | 66.50 | 5.98× | 110.62 | 12.65× | 0.60 |
| 16 threads (two L3 groups); Verilator from the first session, not the same session as arcilator | 47.46 | 4.27× | 51.4 (spread 99%) | 5.9× | 0.9 |

| BOOM small | arcilator kHz | vs. 1 thread | Verilator kHz | vs. 1 thread | arcilator ÷ Verilator |
|---|---:|---:|---:|---:|---:|
| 1 thread | 52.01 | 1.00× | 114.00 | 1.00× | 0.46 |
| 2 threads | 109.21 | 2.10× | 138.04 | 1.21× | 0.79 |
| 4 threads | 124.70 | 2.40× | 201.95 | 1.77× | 0.62 |
| 8 threads | 167.71 | 3.22× | 245.13 | 2.15× | 0.68 |

| BOOM mega, two cores (four programs, without qsort) | arcilator kHz | vs. 1 thread | Verilator kHz | vs. 1 thread | arcilator ÷ Verilator |
|---|---:|---:|---:|---:|---:|
| 1 thread | 5.39 | 1.00× | 3.70 | 1.00× | 1.46 |
| 2 threads | 11.41 | 2.12× | 6.43 | 1.74× | 1.77 |
| 4 threads | 19.62 | 3.64× | 22.42 | 6.06× | 0.88 |
| 8 threads | 36.10 | 6.70× | 61.87 | 16.72× | 0.58 |
| 16 threads (two L3 groups) | 39.55 | 7.34× | | | |

| Rocket small | arcilator kHz | vs. 1 thread | Verilator kHz | vs. 1 thread | arcilator ÷ Verilator |
|---|---:|---:|---:|---:|---:|
| 1 thread | 435.9 | 1.00× | 615.1 | 1.00× | 0.71 |
| 2 threads | 520.6 | 1.19× | 600.9 | 0.98× | 0.87 |
| 4 threads | 653.7 | 1.50× | 566.0 | 0.92× | 1.15 |

Worst spread between repetitions of one program: ≤ 3% for BOOM, ≤ 6% for Rocket, except Verilator
at 16 threads. Per-program speedups are within ±2% of the geometric mean for arcilator.

- Arcilator's threaded model gains on every design, including Rocket, where Verilator loses.
- On BOOM small arcilator scales better than Verilator (3.22× against 2.15× at 8 threads) but
  starts from a single-threaded model that is 0.46× as fast.
- On BOOM mega Verilator scales superlinearly (8.5× on 4 threads). Its 6 MB single-threaded model
  is cache-bound; split over 4 cores it needs half the CPU time (§6.3). Arcilator's model gains
  much less from being split, and that, not synchronisation, is most of the 4-thread gap.
- On the two-core design the cut between the cores costs nothing (0.0% replicated): two threads
  give 2.12×, more than Verilator's 1.74×. Beyond that the same limits as on one core apply
  (measured partition times at 4 threads: 2.5 to 3.4 s for equal weights).
- Both simulators lose when the threads span two L3 groups on the single-core design (16
  threads); on the two-core design 16 threads still gain a little over 8.

### 6.2 What matters in the prototype (BOOM mega)

| Change | 4 threads | 8 threads | Note |
|---|---:|---:|---|
| Fusing all clock blocks into one region (against largest block only) | 35.08 → 41.08 kHz (+17%) | 58.96 → 66.50 (+13%) | removes most serial work. BOOM mega only: on BOOM small at 4 threads the fused build is slower (133.83 kHz with the largest block only, first session, against 124.70 fused, second session; its fused 4-way partition is balanced to 1.14 against 1.09); at 2 threads fusion helps there (96.96 → 109.21) and at 8 it makes no difference (166.26 → 167.71) |
| Profile feedback on partition weights | 41.08 → 43.44 (+6%) after two iterations | no gain in two iterations | on the largest-block variant: +14% and +13% after one and two iterations. On the development machine the same profile-guided 4-thread build is slower than the plain one (38.04 against 39.70 kHz, within that machine's noise) |
| Hypergraph partitioner instead of greedy (replication 3.3% against 13.3%) | 35.43 → 35.13 (±0) | | largest-block variant |
| Private states in per-partition regions instead of their original place | 34.67 → 35.01 (+1%) | 58.72 → 59.05 (+1%) | states crossing partitions are in separate regions in both |
| One partition (new layout, no threads) against the unmodified model | 11.14 → 11.53 (+4%) | | cost of the scheme itself is negative |
| Counting array elements in the cost estimate | −3% | −10% | reverted |

"Profile feedback": run once with `ARCV_THREAD_PROF=1`, scale the weight of every operation by
time ÷ weight of the partitions that contain it, repartition. It is a crude, partition-level
correction and does not converge reliably; it shows how much balance is worth.

### 6.3 Where the time goes (BOOM mega, dhrystone, 71,831 cycles)

| seconds | arcilator 1 thread | 2 | 4 | 8 | Verilator 1 | 4 | 8 |
|---|---:|---:|---:|---:|---:|---:|---:|
| wall | 6.54 | 3.48 | 1.77 | 1.10 | 8.17 | 1.04 | 0.69 |
| CPU in partitions, all threads (arcilator: sum of measured busy times; Verilator: not measured, threads × wall is an upper bound that includes spinning and serial work) | | 5.76 | 5.21 | 5.21 | | < 4.07 | < 5.33 |
| slowest partition | | 3.27 | 1.55 | 0.84 | | | |
| mean partition (= perfectly balanced) | | 2.88 | 1.30 | 0.65 | | | |
| calling thread outside the parallel region | | 0.15 | 0.15 | 0.17 | | | |
| join overhead (region − slowest partition) | | 0.06 | 0.08 | 0.08 | | | |

- **Balance.** The hypergraph partitioner balances its own weights to 1.07 (4) and 1.18 (8), but
  measured partition times differ by up to 1.6× (4) and 1.9× (8): time per weight unit varies by
  ±30% between partitions. The slowest partition is 1.19× (4) and 1.30× (8) the mean.
- **Serial part.** 8% of the wall time at 4 threads and 16% at 8: the prologue and epilogue of
  three evals per cycle, 334 spills per edge, and the memory commit. Before block fusion it was
  14% and 25%.
- **Joins.** Two dispatch/join rounds cost about 1.1 µs per cycle, 4–7% of the wall time.
- **CPU efficiency.** Splitting reduces arcilator's CPU time from 6.3 s to 5.2 s (−17%, despite
  replication). Verilator's CPU inside mtasks was not measured. Threads × wall bounds it at
  4.07 s (4 threads) and 5.33 s (8), down from 8.1 s single-threaded, but that bound includes
  the time its threads spin and its serial work; an independent `perf stat` run on another
  machine found its total CPU cycles falling by 38% from 1 to 4 threads, spinning included. If
  its threads are busy about half the time at 8 threads, as an earlier measurement on another
  machine found (46–48% utilisation), its mtasks need roughly 2.5–2.7 s, half of arcilator's
  5.2 s. So the 8-thread gap is probably CPU efficiency as well as balance and serial work; the
  split between them has to be measured (`verilator --prof-exec`, per-partition profile) and is
  the first task of phase 1.
- **False sharing.** Not visible once the states that cross partitions have regions of their
  own (§6.2, private-state relocation: 1%).

### 6.4 Development machine (8 cores), indicative

Same builds and protocol on an 8-core development machine with SMT (threads on distinct
physical cores; 8 threads use all of them), with nothing else running. Spread between repetitions is up to
107%, so these only confirm the direction.

| kHz | arcilator 1 / 2 / 4 / 8 threads | vs. 1 thread | Verilator 1 / 2 / 4 / 8 | vs. 1 thread |
|---|---|---|---|---|
| BOOM mega | 13.09 / 24.58 / 39.70 / 34.70 | 1.88× / 3.03× / 2.65× | 10.85 / 25.03 / 69.06 / 67.93 | 2.31× / 6.37× / 6.26× |
| BOOM mega, two cores | 6.73 / 13.27 / 17.81 / 14.77 | 1.97× / 2.65× / 2.19× | 4.69 / 7.71 / 19.34 / 26.92 | 1.64× / 4.13× / 5.74× |
| BOOM small | 63.83 / 126.30 / 135.21 / 142.28 | 1.98× / 2.12× / 2.23× | 135.38 / 156.84 / 210.81 / 192.78 | 1.16× / 1.56× / 1.42× |
| Rocket small | 569.97 / 620.21 / 743.89 | 1.09× / 1.31× | 769.19 / 777.04 / 711.10 | 1.01× / 0.92× |

What should be re-measured on a quiet machine when the design changes: every number in §6.1–6.3;
on the development machine only differences of 2× or more are meaningful. An independent
repetition there gave 13.83 / 35.80 kHz for arcilator at 1 / 4 threads on BOOM mega (2.59×)
and 10.51 / 64.33 for Verilator.

## 7. Recommended architecture and what it requires

**Architecture.** Two-phase, partition-owned state, replication (§2a, §3), with these rules:

1. *Partitions read pre-edge state and write only what they own.* Private state in place; shared
   state through next/current regions committed by the owner.
2. *The calling thread owns everything else:* model inputs and outputs, pass-through logic,
   memories' commit, every effect outside the state buffer, and the driver.
3. *One concurrent region at a time per model instance;* nested or overlapping regions never
   happen. Clock blocks that fire in the same eval run one after another (later: together, when
   they share no state).
4. *Results never depend on the number of threads or on timing.* A threaded model is
   cycle-identical to the serial one, including the order of its output.

**Requirements on other tracks.**

| Area | Rule | Why |
|---|---|---|
| Side effects (prints, `$finish`/`$fatal`, assertions, file I/O, `$random`, coverage counters) | Lower them so that the effect is one operation the partitioner can recognise as "not a state write" (anything that is not pure and not a state/memory access). Such operations stay serial and in program order. Do not hide an effect inside an arc that looks pure | Keeps output identical to the serial model with no queues. If profiles show serial effects matter (heavy `$display` logging), add per-partition buffers merged in program order |
| DPI | Imports run on the calling thread by default. A `pure` import (or a `--threads-dpi`-style switch) may be evaluated inside partitions and may be replicated, so it must be free of effects and reentrant | Same policy as Verilator's default |
| Runtime API (`ArcRuntime`, compat `Vtop`) | `eval()` is called from one thread; the thread pool belongs to the model instance (or `VerilatedContext`) and is created with it; `ARCV_THREAD_*` settings map to `--threads`/context options. Runtime functions callable from generated code are either serial-only or documented thread-safe | The prototype's pool is global and supports one instance |
| State layout | Offsets are not in creation order and may change with `--threads`; consumers use the model info (JSON / generated header), never assumed offsets. The storage must be allocated 64-byte aligned. Reserve the right to move states between regions | Regions per partition; false sharing |
| External writes to state: pokes between evals (through the state file or header offsets, VPI put, the compat layer's signal setters), random initial state written over the whole buffer, DPI *export* functions that write state, `force`/`release`, partial save/restore, `$readmemh` | Every such write must keep *next* equal to *current*. Known silent difference in the prototype: a register with a mux enable that another register reads, poked by the driver between evals, keeps the poked value in the serial model until its next enabled write, but reverts at the next edge with `--threads=2` (350 of 600 observed values differ over 200 half steps in the reviewer's reproducer); nothing detects it. Options for v1, to be decided with the State and Compat tracks: commit only the states written in the edge (dirty bits), which removes the hazard; or mark shadowed slots in the model info and route every runtime and compat setter through one helper that writes both copies. `force` has to persist across commits, so it belongs inside the model, not in a runtime helper. Whole-buffer save/restore is safe because it includes the shadows | Invariant next == current outside evaluation |
| Memories | Writes inside a partitioned block are deferred and applied in program order, so several writers to one word behave as in the serial model. New memory features (init, `$readmemh`, multi-port, masks, async read) keep reads and writes as `arc.memory_read`/`arc.memory_write` on a slot | The partitioner resolves accesses by slot |
| Tracing | Trace from committed state after the edge (or per-partition trace buffers merged by tap index), not from a shared buffer appended by state writes | R7; prototype ignores trace taps |
| Clocks, latches, async resets, derived clocks | State updates stay inside a block guarded by one edge condition, reading pre-edge values. A state written under two different conditions in one eval, or a read of a just-written state inside a block, must be visible to the partitioner (it refuses today) | The cone cut is only valid for "all read old" blocks |
| Timed processes, event scheduler (phase 2) | Run on the calling thread. `arc.set_next_wakeup` and coroutine state are serial | They are effects with their own ordering rules |
| `LowerState` | Keep emitting old-value reads before writes; document it as an invariant; add a verifier | The prototype checks it itself |

## 8. Plan

**Prototype-only today:** the good partitions come from an external partitioner through files
(the built-in assignment is a greedy placeholder); the thread pool is global, supports one model
instance per process and spins forever; storage alignment is handled by padding; trace taps of
moved states are not updated (tracing with `--threads` is refused); blocks with a
read-after-write, serial operations that take a state or storage handle, and live-in values
without a bit width are refused, not handled; a register poked from outside (through the state
file offsets) between evals is overwritten by the next commit unless its "next" copy is written
too; the serial fallback is a static
prediction that knows nothing about dispatch cost or design size; profiling hooks and the `--threads-*` debugging options
are not a stable interface.

| Stage | Content | Exit |
|---|---|---|
| **v1** (phase 1) | *Opens with a measured go/no-go* on the two hypotheses this note rests on: that balance and the serial part explain the gap to Verilator at 8 threads, and that both can be fixed (Verilator `--prof-exec` for its CPU inside mtasks, a per-partition and per-operation profile of the arcilator model, on a quiet machine). Then: built-in multilevel hypergraph partitioner (or Mt-KaHyPar as an optional dependency); partition-aware layout inside `AllocateState` instead of relocation after it; thread pool inside `ArcRuntime`, per instance, with an in-use check, aligned storage, sleeping when idle; the external-write rule of §7; serial residual with ordered prints, `$finish`, DPI policy, each tested end to end; trace taps; `Vtop` option plumbing; per-model serial fallback with a remark for every unsupported shape (today: hard errors), so that `--threads` can be switched on across a regression suite; reports as remarks or statistics instead of unconditional output. **CI gates:** a ThreadSanitizer job (instrumented model and runtime in lockstep) and a differential fuzzer (random designs, serial against `--threads=N`, all state compared after every eval) | BOOM mega at 4 threads faster than the *single-threaded arcilator model of the same commit* (>1×), cycle-identical, in CI; no slowdown on small designs; TSan and fuzzer gates green |
| **v2** (phase 2) | (scope set by the go/no-go) Balance from measured costs (per-operation profile or a calibrated cost model, then repartition; or more partitions than threads, packed onto threads by measured time); cone splitting above 8 partitions; epilogue and pass-through logic in the parallel region; spills replaced by direct reads where legal; per-partition code quality (function splitting, layout) together with the Speed track; activity skipping per partition; SMT- and cache-topology-aware pinning | within 20% of Verilator at 4–8 threads on BOOM mega on a quiet server |
| **v3** | Task graph for logic that is not register-bounded; several model instances; interaction with timed processes | parity or better at 16+ threads; multi-core SoCs |

## 9. Risks and open questions

| Risk or question | Evidence so far | Mitigation |
|---|---|---|
| The gap to Verilator at 8 threads may be mostly CPU efficiency of the generated code, not balance and serial work | Verilator's CPU inside mtasks was not measured; an estimate from its utilisation puts it at half of arcilator's (§6.3) | Go/no-go measurement at the start of phase 1; if confirmed, the threads goal depends on the Speed track more than on partitioning |
| Parity with Verilator at 4 threads needs single-thread work, not only threading | Verilator needs ≤ 4.1 s CPU on 4 threads where arcilator's partitions need 5.2 s; on BOOM small arcilator is 0.46× at one thread | Speed track items (control flow for muxes, lazy evaluation, code size) count directly towards the threads goal |
| Static cost model: ±30% per partition | §6.3; crude profile feedback gives +6–14% but does not converge | Per-operation profiling (sampled program counters mapped to operations) or calibration against measured partitions; Verilator has the same problem and ships PGO for it |
| Serial fraction grows with thread count | 16% at 8 threads | Move the epilogue into the region; skip it on evals without input changes (Speed track: triggered evaluation) |
| Designs where clock blocks cannot be fused, or with reads of new values inside a block (derived clocks, latches, multi-phase logic) | Not seen on Rocket and BOOM; the pass falls back to the largest block or refuses | Sequence regions (one dispatch per group of blocks); handle "read new" by ordering inside one partition |
| Heavy use of side effects (testbench-style `$display` in clocked code) makes the serial residual large | Not measured: no design in the set prints | Per-partition effect buffers merged in program order, if profiles ask for it |
| Why arcilator's code gains only 17% from being split while Verilator's gains much more | Not investigated (no performance counters on the server) | Profile partition functions with hardware counters on bare metal; compare instruction counts and cache misses per partition |
| Memory-heavy designs: all memory writes are applied serially | 37–94 write ports on BOOM, cheap | Per-partition memory ownership when one partition holds all accesses of a memory |
| 16 threads and beyond | Slower than 8 for both simulators across two L3 groups; balance 1.43 | Topology-aware placement; finer units; measure on a machine with one large shared L3 |
| Numbers come from one machine | The development machine's numbers (§6.4) are noisy | Re-measure in CI's measurement tier when the partitioner is built in |

## References

[1] Haoyuan Wang and Scott Beamer. *RepCut: Superlinear Parallel RTL Simulation with
Replication-Aided Partitioning.* ASPLOS 2023. The cone partitioning with replication, the
hypergraph formulation and the partitioner (`rcp`) used for the measurements come from this
work; the two-phase commit by partition-owned regions, the serial residual and the fusion of
clock blocks are specific to this prototype.
