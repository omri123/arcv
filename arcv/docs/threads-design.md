# Multi-threaded arcilator: design note (threads spike)

*Status: phase-0 spike, 2026-12-22. The prototype described here is on branch `threads/spike`.
It is correct on the designs tested but it is a prototype; §8 lists what is prototype-only.*

Goal of the threads track: `arcilator` models that run one simulation on several threads and
scale at least as well as `verilator --threads`. This note records how arcilator evaluates a
cycle today, which accesses would race, the architectures compared, what the prototype measures,
the architecture we recommend, what it asks of the other tracks, and the plan.

## 0. Summary

- **Recommendation.** Partition the logic of each clock edge by *state-write cones with
  replication* (the RepCut idea), give every partition its own region of the state buffer, and
  run a clock edge in two phases: all partitions *evaluate* concurrently from the pre-edge state,
  then every partition *commits* its own next-state region. No partition ever waits for another
  inside a phase. Everything with an effect outside the state buffer (prints, DPI calls,
  `$finish`, tracing) stays on the calling thread in its original order.
- **Why this and not a Verilator-style task graph.** After `LowerState` the Arc IR already has
  the property the scheme needs: inside a clock block every value is computed from pre-edge
  state. Cutting it by cones needs no dependency scheduling, no cost-accurate static schedule and
  no mid-cycle waits, and the result does not depend on timing. The price is replicated logic,
  and it is small when a real hypergraph partitioner is used: **1.0 / 3.4 / 7.3 / 13.7%** of the
  clocked logic of BOOM mega at 2 / 4 / 8 / 16 partitions (§4).
- **Prototype.** `arcilator --threads=N` (pass `arc-partition-eval` plus a 150-line spinning
  thread pool). Cycle-identical to the single-threaded model and to Verilator in lockstep on
  Rocket and on BOOM small and mega at every partition count tested (§5).
- **Measured.** See §6. MEASURED-SUMMARY
- **What limits the prototype** (in order): MEASURED-LIMITS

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
  share (or until at most 50 mtasks per thread remain). Costs are static instruction-count
  estimates.
- Data hazards are removed by *ordering edges* only: per variable, writers are chained and
  readers bracketed between them, assuming every write is a read-modify-write. No variable is
  duplicated.
- Mtasks are packed onto threads by list scheduling, with a 30% "sandbag" on cross-thread
  completion times because cost estimates are off by up to ±60%. The result is a fully static
  per-thread sequence. At run time a thread spin-waits on the progress word of the producing
  thread before an mtask with a cross-thread dependency.
- Variables are sorted by the set of mtasks that write them, each group cache-line aligned.
- Only `nba` is parallel; triggers, `act`, `ico`, the testbench and the message drain are serial.
  `$display` and `$finish` inside mtasks are queued per thread and drained at the end of eval in
  mtask-id order (deterministic, but not the serial order); `$fwrite` is not queued; DPI imports
  that are not declared pure are serialised with each other by graph edges; `$random` is
  per-thread.
- A model whose triggered logic is below a static cost threshold runs its mtasks serially on the
  calling thread.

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
allocation, on `@<model>_eval`. It transforms the largest clock block; everything else in eval
is unchanged and runs on the calling thread.

**Analysis.**

1. Top-level operations of the clock block are split into *units* (operations with a write,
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

- **Partition functions.** `@<model>_eval_part<i>(storage)` is a clone of the clock block
  restricted to partition *i*, in the original order. Order inside a partition is preserved, so
  everything `LowerState` guaranteed by position still holds within it.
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
- **Serial residual** (R7). Units with any other effect are not moved. They stay in eval, run
  after the partitions have finished and before the commit, in their original order, and see the
  same pre-edge state.
- **Eval** becomes: prologue; `if posedge { spill; spawn parts 1..N-1; part 0; join; serial
  residual; spawn commits; commit 0; join; apply memory writes }`; rest unchanged.

**Runtime** (`arcv/threads/arcv_threads.cpp`): `arcv_par_spawn(storage, fn, index)`,
`arcv_par_join(storage)`, `arcv_par_copy(storage, dst, src, size)`. Workers are persistent
threads that spin on one cache-line-aligned word each, so a dispatch is one line transfer each
way and no system call. `ARCV_THREAD_CPUS=c0,c1,…` pins the calling thread and the workers.

## 4. Partitioning numbers

Graph of the clock block after state allocation (`--threads-dump-graph`): nodes are top-level
operations, weights estimate cost (one unit per 64 result bits, callee bodies included).

| Design | ops in eval | in the main clock block | units | weight | critical path (share of weight) |
|---|---:|---:|---:|---:|---:|
| Rocket small | 16,785 | 12,088 (72%) | 530 | 17,658 | 3.47% |
| BOOM small | 83,018 | 59,565 (72%) | 4,907 | 113,559 | 0.57% |
| BOOM mega | 234,350 | 185,541 (79%) | 16,595 | 473,889 | 0.32% |

(`ops in eval` counts 37,000 constants and slot addresses in BOOM mega's prologue; real work
outside the main block is about 12,000 operations, 6%.)

Replicated weight and balance (heaviest partition ÷ ideal share), built-in greedy assignment
against the RepCut partitioner (`rcp`, Mt-KaHyPar, imbalance target 3%, seed 42):

| Design | N | greedy: replicated | heaviest ÷ ideal | hypergraph: replicated | heaviest ÷ ideal | states crossing partitions |
|---|---:|---:|---:|---:|---:|---:|
| Rocket small | 2 | 13.7% | 1.14 | 2.2% | 1.06 | |
| | 4 | 24–26% | 1.25 | 9.2% | 1.13 | |
| BOOM small | 2 | | | 1.8% | 1.07 | |
| | 4 | 12.7% | 1.13 | 4.3% | 1.09 | |
| | 8 | | | 8.4% | 1.19 | |
| BOOM mega | 2 | 6.4% | 1.06 | 1.0% | 1.05 | |
| | 4 | 13.3% | 1.13 | 3.3% | 1.08 | 9,901 of 34,590 (13.9 KB) |
| | 8 | 23.0% | 1.24 | 7.3% | 1.19 | 19,587 (26.2 KB) |
| | 16 | | | 13.7% | 1.44 | |

- The hypergraph partitioner replicates 3–6× less than the greedy heuristic. It runs in 1–3
  seconds on BOOM mega. Threads v1 needs one built in (§7).
- The numbers agree with an independent estimate made earlier on the `hw`-level netlist of the
  same design with different weights (3.2 / 9.7 / 18.8% at 4 / 8 / 16).
- At 16 partitions balance (1.44) becomes the larger loss: single cones are too big. Splitting
  heavy cones (replicating more) or a finer unit than a merged `if` tree is the remedy.
- The fine-grained critical path is 0.3% of the work on BOOM mega: the RTL itself does not limit
  either architecture.

## 5. Correctness

MEASURED-CORRECTNESS

## 6. Measurements

MEASURED-TABLES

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
| External writes to state (`force`/deposit, VPI put, save/restore, `$readmemh`, the compat layer's signal setters) | Write through a runtime helper that updates *current* and *next* (or call a "sync shadows" hook afterwards). Save/restore snapshots the whole buffer, which includes the shadows | Invariant next == current outside evaluation |
| Memories | Writes inside a partitioned block are deferred and applied in program order, so several writers to one word behave as in the serial model. New memory features (init, `$readmemh`, multi-port, masks, async read) keep reads and writes as `arc.memory_read`/`arc.memory_write` on a slot | The partitioner resolves accesses by slot |
| Tracing | Trace from committed state after the edge (or per-partition trace buffers merged by tap index), not from a shared buffer appended by state writes | R7; prototype ignores trace taps |
| Clocks, latches, async resets, derived clocks | State updates stay inside a block guarded by one edge condition, reading pre-edge values. A state written under two different conditions in one eval, or a read of a just-written state inside a block, must be visible to the partitioner (it refuses today) | The cone cut is only valid for "all read old" blocks |
| Timed processes, event scheduler (phase 2) | Run on the calling thread. `arc.set_next_wakeup` and coroutine state are serial | They are effects with their own ordering rules |
| `LowerState` | Keep emitting old-value reads before writes; document it as an invariant; add a verifier | The prototype checks it itself |

## 8. Plan

**Prototype-only today:** external partitioner via files; only the largest clock block is
partitioned; global thread pool, one instance, no JIT support; storage alignment handled by
padding; trace taps on moved states not updated; no lit tests; the read-after-write and
multiple-writer cases are refused, not handled; serial residual implemented but not exercised by
a test with prints.

| Stage | Content | Exit |
|---|---|---|
| **v1** (phase 1) | Built-in multilevel hypergraph partitioner (or Mt-KaHyPar as an optional dependency, MIT licence); thread pool inside `ArcRuntime`, per instance, aligned storage; all clock blocks; serial residual with ordered prints, `$finish`, DPI policy, tested end to end; lit tests per analysis case; trace taps; `Vtop` option plumbing | >1× at 4 threads on BOOM mega, cycle-identical, in CI; small designs fall back to serial automatically |
| **v2** (phase 2) | Balance: measured costs (profile-guided repartition), cone splitting above 8 partitions; pass-through logic and same-eval clock blocks in the parallel region; per-partition code quality (function splitting, layout); activity skipping per partition; NUMA/SMT-aware pinning | within 20% of Verilator's scaling on BOOM mega at 4–8 threads on a quiet server |
| **v3** | Hybrid with a task graph for logic that is not register-bounded; multi-instance; interaction with timed processes | parity or better at 16+ threads; multi-core SoCs |

## 9. Risks and open questions

MEASURED-RISKS
