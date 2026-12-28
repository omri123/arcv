# arcv compatibility track: design note (phase-0 spike)

Status: spike, written 2026-12-22, brought up to date 2026-12-24 on this fork's `arcv`
at `e50efe750` (with `$finish`, `$stop` and `$fatal` support in arcilator; the branch is
rebased on `1e5573645`, where the driver tests were rerun); reference Verilator 5.054.

**Decision (2026-12-23): for phase 1 the generated model uses the installed Verilator
runtime (option A of section 5).**

The goal of the compatibility track is that `arcv` can stand in for `verilator`: the same
command line, the same files in the make directory, the same C++ model class, so that an
existing Verilator harness builds and runs without edits. This note describes the spike in
`arcv/driver/`, what it proved, the runtime decision (which runtime library the generated
model is built on), a measurement against Verilator's own regression suite, and the plan
for phase 1.

Contents: 1 What was built · 2 Results · 3 Driver design · 4 Model class mapping ·
5 Runtime decision report · 6 Verilator `test_regress` as a scoreboard · 7 Plan for phase 1 ·
8 Implementation language of the final driver · 9 Known gaps and known differences

## 1. What was built

`arcv/driver/arcv` (Python, one file) accepts a Verilator-style command line and

1. runs `circt-verilog` on the sources (include paths, defines, parameters, library
   directories, time scale and top module translated from the Verilator spelling),
2. runs `arcilator` on the result, then `opt` and `llc` to get an object file,
3. writes into the make directory (`--Mdir`, default `obj_dir`):

   | File | Content |
   |---|---|
   | `V<top>.h` | the model class, same shape as Verilator's primary header |
   | `V<top>.cpp` | binds the class to the arcilator model (state, eval, time, `$finish`, tracing) |
   | `V<top>___024root.h` | root class placeholder (hierarchy access is not implemented) |
   | `V<top>__arc.o` | the compiled arcilator model, symbols private to this model |
   | `V<top>__arcvio.o` | flushes the model's printed output (section 4.4); compiled by `arcv` against the LLVM headers of the CIRCT build |
   | `V<top>.mk`, `V<top>_classes.mk` | makefiles with Verilator's variable names; `make -C obj_dir -f V<top>.mk` builds `V<top>__ALL.a` or, with `--exe`, the executable |
   | `V<top>__main.cpp` | with `--main` / `--binary` |
   | `V<top>__arcv.log`, `V<top>__arcv_model.{mlir,json,ll}` | commands run and intermediate files (named after the prefix, like every other file, so that several models can be generated into one make directory at the same time) |

4. with `--build`, runs `make` like Verilator does.

For the spike the generated C++ is compiled against the headers and makefile rules of an
installed Verilator 5.054 runtime (option A of section 5). No Verilator file is in this
repository.

Tests: `python3 arcv/test/test_driver.py`: unit tests of the command line, the type
mapping and the time-scale rules, and differential cases (`arcv/test/cases/`): small
designs with C++ harnesses whose expected output was recorded from Verilator 5.054. A
case that `arcv` does not reproduce is kept as an expected failure with its reason, so
the list of known differences in section 9 is executable. With
`ARCV_REFERENCE_VERILATOR` set, the cases are also built with Verilator to confirm the
recorded output and to compare VCD files signal by signal.

## 2. Results

### 2.1 Snitch with its unmodified Verilator harness

The Snitch harness of `circt/arc-tests` (C++ driver with a Verilator model wrapper class,
makefile that calls `$(VERILATOR) ... --build` and links `VSnitch__ALL.a` with
`verilated.cpp`) was built twice from the same sources with no edit: once with Verilator
5.054 and once with `VERILATOR=arcv`. Both binaries then ran every benchmark on the
"Verilator" model of the harness.

| | Result (2026-12-24, `d8cf8e23e` + this driver; rerun on `e50efe750`: the first 15 benchmarks identical, the rest not run) |
|---|---|
| Benchmarks (27: Embench, CoreMark, Dhrystone, …) | 27 of 27: same exit status, same edge count, identical data-bus trace and program output |
| riscv-tests ISA (41) | 41 of 41 identical |
| Total | 548,578,952 clock edges and 290,876,143 trace lines compared, no difference |
| Lockstep inside the `arcv` build (arcilator model against the `arcv` model, all ports every cycle) | passed at the spike (9 benchmarks, 41 ISA tests); not rerun in this update |

The model class generated on `e50efe750` differs from the one of the full run only in an
`#include` and a comment (Snitch has no shadow-copied input), so the partial rerun checks
the compiler changes in between, not the driver.

"Identical data-bus trace" means: the harness logs every data-bus access with its cycle
number (`--trace-mem`); the complete log and the program output of the two binaries have
the same hash. The harness sources, makefiles and command lines are the same in both
builds; the only difference is the `VERILATOR` variable. The makefile's link line already
carries the Arc runtime library because the same binary also contains a plain arcilator
model (see the open point in section 3.3).

With `TRACE=1` the harness creates its own `VerilatedVcdC`, calls `model.trace()` and
`dump()`. Through `arcv` this produces a VCD with 136 signals (the same counts at the
spike and on `d8cf8e23e`) (Verilator: 1,259, of which
about 1,000 are package parameters). All 136 exist in Verilator's file; 128 have an
identical sequence of value changes over the whole `median` run, 8 differ because they
are packed structs or arrays that arcilator stores with padding (section 9).

Speed is not a goal of the spike. For orientation, at the spike's base: the `arcv`
model ran at the speed of the plain arcilator model (2.8 MHz, geometric mean over nine
benchmarks, three runs each, against 2.9 MHz measured for arcilator alone the day
before); Verilator ran the same core at 11.5 MHz. Not remeasured in this update.

### 2.2 Ibex and Rocket

The Ibex harness of the same repository (configuration "small", RV32IMC) was built the
same way, with one workaround that has nothing to do with the driver and that the
harness's own arcilator flow used as well: `ARCV_ARCILATOR_ARGS=--async-resets-as-sync`,
because arcilator did not support asynchronous resets then (without it the build stopped
with `'seq.firreg' op only synchronous resets are currently supported`). Since PRs
54/58/69/71 arcilator simulates true asynchronous resets, and neither the harness nor the
driver needs the option any more. The hand-written
loop of the spike is no longer needed. Both builds compile the same RTL.

| | Result (2026-12-24, `d8cf8e23e` + this driver; rerun on `e50efe750`: the first 9 benchmarks identical, the rest not run) |
|---|---|
| Benchmarks (27: Embench, CoreMark, Dhrystone, …) | 27 of 27: same exit status, same edge count, identical data-bus trace and program output |
| riscv-tests ISA (50) | 50 of 50 identical |
| Total | 233,280,462 clock edges and 98,585,721 trace lines compared, no difference |

The asynchronous-reset approximation is not visible in these runs (reset is held over
clock edges), but it is an approximation: Ibex counts as "runs through the driver",
not yet as "unmodified".

Rocket (`small-master`) does not build through `arcv` yet (checked again on
`d8cf8e23e`). Its harness gives the Verilator path SystemVerilog exported by firtool;
circt-verilog accepts it, arcilator rejects first the asynchronous resets and, with
those approximated, the `TLMonitor` process that contains assertions and prints
(`arc.coroutine.instance … combinational loop`), the largest arcilator blocker of
section 6 as well.

### 2.3 Verilator's examples

Each example was copied unchanged and run with `make VERILATOR=<arcv>` and with
Verilator 5.054.

| Example | Through `arcv` | Note |
|---|---|---|
| `make_hello_c` | runs; the run prints the same as Verilator's (`Hello World!`, `- top.v:12: Verilog $finish`) | the build prints no `V e r i l a t i o n   R e p o r t` lines |
| `make_hello_binary` | runs; same output, including the runtime's `S i m u l a t i o n   R e p o r t` lines (wall and CPU times differ run to run) | same |
| `make_tracing_c` | fails | `--coverage` is accepted with a warning; then, in order (each found by removing the previous one from a copy): the front end rejects `$dumpfile`/`$dumpvars` (`unsupported system call`); arcilator rejects `$test$plusargs` (`failed to legalize operation 'sim.plusargs.test'`), the concurrent `cover property` (`'verif.clocked_cover'`) and the immediate `assert` in `always_ff` (`'verif.assert'`) |
| `make_protect_lib`, `cmake_*`, `*_sc`, `json_py` | not attempted | protected libraries, the CMake package, SystemC and JSON output are out of scope of the spike |

### 2.4 Summary

| Question | Answer |
|---|---|
| Can an existing Verilator harness build unchanged against the generated model? | Yes for harnesses that use ports, `eval()`, `final()`, `gotFinish()`, the context and VCD tracing: Snitch, Ibex (with the reset option), `make_hello_c`, `make_hello_binary`, the fork's own tests, and the generated mains of `test_regress`. |
| Are the results identical to Verilator? | Cycle- and bus-identical on Snitch (68 programs) and Ibex (77 programs), sections 2.1 and 2.2; identical output on the two hello examples. Known differences are listed in section 9. |
| What limits wider use today? | Language coverage of circt-verilog and arcilator, not the driver: of 474 attemptable `test_regress` tests 89 pass on `e50efe750`; the first blockers are the front end (197) and arcilator (86). |

## 3. Driver design

### 3.1 Command line

Verilator accepts every long option with one or two dashes, joined forms (`-Ipath`,
`-DNAME=V`, `-GNAME=V`), plus-arguments (`+incdir+a+b`, `+define+A=1+B`, `+libext+.v`),
nested argument files (`-f`, `-F`) and treats every other argument as a Verilog source, a
C++ source (`.cpp/.cc/.c`) or a library (`.a/.o/.so`). The spike parses this with one
hand-written loop. Every option falls in one of four classes:

| Class | Options | Behaviour |
|---|---|---|
| Implemented | `--cc --exe --build --binary --main --lint-only -E --top-module/--top --prefix --Mdir -o -I +incdir+ -y +libext+ -v -D +define+ -U -G -pvalue+ -f -F --timescale --timing --trace/--trace-vcd --threads 1 -CFLAGS -LDFLAGS -MAKEFLAGS -j/--build-jobs --make gmake -O0..-O3 --getenv --get-supported --version -V --assert --no-assert --relative-includes --runtime-debug --prof-c --compiler-include --generate-key` | as Verilator (include order: see "Include files" below) |
| Accepted, no effect and no difference | warning control (`-Wall`, `-Wno-<x>`, `-Wwarn-<x>`, `-Werror-<x>`), Verilator's optimizer switches (`-fno-<name>`/`-f<name>` for the names in Verilator's manual, `-O<letter>`), `--x-assign 0|fast`, `--x-initial 0|fast`, `--language 1800-2023`, `-sv`, `+systemverilogext+`/`+1800-<year>ext+`, `--quiet-build`, and options that tune Verilator internals, its statistics or the shape of trace files (`--debug-check`, `--stats`, `--output-split*`, `--unroll-count`, `--trace-depth`, `--trace-structs`, …; complete list: `arcv --help-compat`) | silently accepted: the simulation is the same with or without them |
| Accepted with a warning | `--x-initial-edge`, `--coverage` and `--coverage-*` (no coverage points, `VM_COVERAGE=0`, no `coverage.dat`), Verilator's debugging and dump options (`--debug`, `--debugi*`, `--dumpi-*`, `--dump-tree`, …), `--prof-cfuncs` (only `-pg`), `--bbox-sys`, `--hierarchical` (built as one model), `+verilog1995ext+`/`+verilog2001ext+`/`+1364-<year>ext+`, `--x-assign 1|unique`, `--x-initial unique`, `--language`/`--default-language` other than 1800-2023, `--threads N` with N > 1 | `%Warning: arcv: <option>: …` on standard error: Verilator's behaviour for the option is not provided and the simulation can differ from Verilator's |
| Everything else | | `%Error: arcv: unsupported option '<opt>'`, one line per option, exit status 1 |

Build options act on the C++ that the driver compiles, as Verilator's do: `--runtime-debug`
adds Verilator's flags (`-ggdb`, `-fsanitize=address,undefined`, `-D_GLIBCXX_DEBUG`,
`-DVL_DEBUG=1`), `--prof-c` sets `VM_PROFC` (`-pg` through `verilated.mk`), `--compiler-include`
adds the header to the model's precompiled header, which the `--exe` sources then use too.
The design itself is compiled by arcilator and is not instrumented by any of them.
`--generate-key` prints a key as Verilator does and exits.

The optimizer switches are checked against the list of names in Verilator's manual, not
by pattern: `--fzzz` or a mistyped option is rejected.

Timing follows Verilator where the back end can and fails where it cannot. A design
with delays needs `--timing` (implied by `--binary`). Without `--timing` and
`--no-timing` the run fails, as with Verilator. With `--no-timing` Verilator ignores the
delays; arcilator always schedules them, so `arcv` rejects `--no-timing` for a design
that has delays instead of producing a different simulation. Designs without delays
accept all three. The check covers delays only: event controls and `wait` inside a
procedure (`initial @(posedge clk)`), which Verilator also refuses without `--timing`, are
accepted in all three modes (arcilator then schedules them or rejects them).

Front-end rules. slang reports some rule violations as errors that Verilator accepts
(diagnostics with a `-W` name). The driver turns off a rule only after checking, on a
design that hits it, that Verilator accepts the design and that `arcv` then gives
Verilator's output:

| slang rule | Relaxed | Checked on | Result |
|---|---|---|---|
| `-Wref-arg-automatic` (`ref` argument of a static subroutine) | yes | case `slang_ref_arg` (static `$unit` function with a `ref` argument on a variable and an array element) | same output as Verilator |
| `-Wimplicit-port-type-mismatch` (`.name` connection to a port of another width or signedness) | yes | case `slang_port_type` (narrower, wider, signed and unsigned in both directions, inputs and outputs) | same output as Verilator |
| `-Wmixed-var-assigns` (continuous and procedural assignments to one variable) | no | a variable on an output port that is also set in an `initial` block | different values (Verilator `c2=85` first, arcv `c2=2`) |
| `-Wmultiple-always-assigns` (variable driven by two `always_comb`) | no | two `always_comb` blocks writing one variable | different values (`m=4` with Verilator, `m=0` with arcv when only the second block sets it) |
| `-Wmultiple-cont-assigns` (two continuous assignments) | no | two `assign` to one variable | different values (Verilator takes the second, `v=2`; arcv the first, `v=1`) |
| `-Wrange-select-reversed` | no | `w[0:3]` of a `[7:0]` wire | circt-verilog crashes |
| `-Wbad-procedural-force` | no | (the front end rejects `force` on such targets anyway) | not checked |
| `-Windex-oob` | no | constant out-of-range element read | same output, but X-valued reads differ elsewhere (9.1 row 3); kept as an error |

Include files: Verilator 5.054 (`V3Options::filePath`) takes an absolute name as it is;
otherwise it looks in the `-I`, `+incdir+` and `-y` directories in command-line order,
then in the working directory and the make directory, and in the including file's
directory only with `--relative-includes`, last; in each directory it also tries the name
with `.v`, `.sv` and the `+libext+` extensions. circt-verilog looks in the including
file's directory first, then in the `-I`/`+incdir+` directories, with the name as
written, and has no option for Verilator's order. The driver therefore checks every
quoted include of the sources and of the files they include: when the two orders would
read different files, it stops with an error that names both. Include names that come
from a macro (`` `include `CFG ``) are checked when the macro is a string defined on the
command line or by a `` `define `` seen earlier; otherwise the driver warns that it
cannot check them. The check reads the sources in order and evaluates `` `ifdef ``,
`` `ifndef ``, `` `elsif ``, `` `else `` and `` `undef `` against the macros defined so far,
so a macro defined in a conditional branch takes its value from the active branch, and
includes in inactive branches are not checked.

Defaults follow Verilator: prefix `V<top>` (or `V<first file>` without `--top-module`),
make directory `obj_dir`, language IEEE 1800-2023, all source files one compilation unit
(macros and `` `timescale `` carry over from file to file), missing include directories
tolerated, a source file given without a directory is looked up in the include and
library directories.

**Time scale.** The model's time unit and precision come from the sources, by the rules
Verilator 5.054 shows in ten measured combinations (`arcv/test`, class `TimescaleScan`
and the `timescale_*` cases):

- a module without a time scale of its own takes `--timescale` if given, else the first
  `` `timescale `` that appears in the sources, else `1ps/1ps`;
- the model's time unit is that of the first module in source order, the precision is
  the finest precision of any module; `timeunit`/`timeprecision` declarations in a
  module count;
- so a `` `timescale `` in the source wins over `--timescale`, which only fills gaps.

The driver finds the directives with a small preprocessing pass of its own over the
sources (it follows `` `include `` and evaluates `` `ifdef `` against the defined macro
names), because circt-verilog does not report them. It does not see directives or module
headers produced by macro expansion, nor modules found only through `-y`. The context's
`timeunit()` and `timeprecision()`, `$time` and the `$timescale` line of the VCD then
agree with Verilator's.

`arcv --getenv VERILATOR_ROOT` prints the root of the runtime the models are compiled
against, because harness makefiles use it to find `verilated.cpp`.

Diagnostics use Verilator's prefixes (`%Error:`, `%Warning:`) and name the failing stage
(`circt-verilog failed`, `arcilator failed`, `c++ build failed`), followed by that tool's
output. Verilator's own message texts are not reproduced.

### 3.2 Object code and symbols

arcilator emits one LLVM module per design with global functions named after the top
module (`<top>_eval`, process functions, the `arcRuntimeModel_<top>` descriptor). Two
models with the same top module name in one program would collide; this happens in
practice (the Snitch harness links an arcilator model and a Verilator model of the same
top). The driver therefore runs `opt -passes=internalize` keeping only the descriptor,
and renames the descriptor to `V<prefix>__arcModel` with `objcopy`. The final driver
should ask arcilator for a symbol prefix instead.

`$test$plusargs` and `$value$plusargs` become calls of `arcRuntimeIR_plusargsTest` and
`arcRuntimeIR_plusargsValue` in the model (arcilator lowers `sim.plusargs.test` and
`sim.plusargs.value` to them; the Arc runtime's own versions search the arguments given
to `arcRuntimeSetCommandArgs`, or arcilator's `--jit-plusarg` in JIT runs). The same
`objcopy` step renames the two calls to `V<prefix>__arcPlusargsTest` and
`V<prefix>__arcPlusargsValue`, which the model class defines with Verilator's
`VL_TESTPLUSARGS_I` and `VL_VALUEPLUSARGS_INW`: plusargs come from
`VerilatedContext::commandArgs`, and matching and conversion are Verilator's own (cases
`plusargs` and `plusargs_none`). Values are passed as 64-bit words, so widths above 64
bits work; a real target receives the bits of a `double`. A `string` target is not
supported yet (arcilator rejects the `sim.plusargs.value` of a string).

The same `opt`/`llc` step is where code generation options for the model belong. One is
known to pay: compiling the model without LLVM's SLP vectorizer was measured 5–11% faster
on the cores (speed track, 2026-12-24); the driver does not set it yet.

### 3.3 Make interface

`V<top>.mk` sets the variables that the runtime's `verilated.mk` reads (`VERILATOR_ROOT`,
`VM_PREFIX`, `VM_PREFIX_INCLUDE`, `VM_USER_CFLAGS`, `VM_USER_LDLIBS`; in
`V<top>_classes.mk` the object lists `VM_CLASSES_FAST`, `VM_GLOBAL_FAST` and the feature
switches `VM_TRACE`, `VM_SC`, …), includes `verilated.mk` for the compile and archive
rules, and adds what is arcv's: the arcilator object and the output helper as members of
`V<top>__ALL.a`, a
compile rule for the application sources given with `--exe` and the link rule of the
executable. Application sources are found through `VPATH`, because makefiles written
for Verilator models extend `VPATH` themselves. Callers that include `V<top>.mk` from
their own makefile and pass `VM_PREFIX`, `CPPFLAGS`, `OPT_FAST` (as `test_regress` does)
work unchanged. Two additions to the flags: the Arc runtime's include directory in
`VM_USER_CFLAGS`, and `-lCIRCTArcRuntime -lLLVMSupport` with their library directories in
`VM_USER_LDLIBS`.

Open point: a harness that links `V<top>__ALL.a` by hand, without `V<top>.mk`, does not
get `-lCIRCTArcRuntime -lLLVMSupport` (the Snitch and Ibex harnesses have them because
they also link a plain arcilator model). The archive has to become self-contained (a static Arc runtime
folded into `__ALL.a`); see section 7.

## 4. Model class mapping

### 4.1 Class shape

```c++
class Vtop : public VerilatedModel {
  public:
    explicit Vtop(VerilatedContext* context, const char* instanceName = "TOP");
    explicit Vtop(const char* instanceName = "TOP");
    ~Vtop() override;
    CData& clk;  QData& a;  VlWide<3>& wide;  ...            // ports
    Vtop___024root* const rootp;
    static constexpr bool traceCapable = ...;
    void eval();  void eval_step();  void eval_end_step();  void final();
    bool eventsPending();  uint64_t nextTimeSlot();
    void trace(VerilatedTraceBaseC* file, int levels, int options = 0);
    const char* name() const;
    VerilatedContext* contextp() const;   // from VerilatedModel
};
```

These are the names and signatures application code uses on a Verilator model; the
class has nothing else in common with the one Verilator writes (section 5.4). A model
constructed without a context binds to the thread's current context, as in Verilator
(the generated mains of `test_regress` rely on it). Several models, and several
instances of one model, can live in one program and one context.

### 4.2 Ports

| Width | Member type (as in a Verilator model) | Storage in the Arc state |
|---|---|---|
| 1–8 | `CData&` (`uint8_t`) | 1 byte |
| 9–16 | `SData&` | 2 bytes |
| 17–32 | `IData&` | 3 or 4 bytes |
| 33–64 | `QData&` | 5 to 8 bytes |
| > 64 | `VlWide<N>&`, N 32-bit words, least significant first | ⌈bits/8⌉ bytes, little endian |

Port members are references, as in Verilator. Where the Arc state slot has exactly the
size of the C++ type (1, 2, 4, 8 bytes, or a multiple of 4 bytes for wide ports) the
reference points straight into the model state: no copy, and the application sees the
same storage the model computes on. Otherwise (for example a 17-bit port, 3 bytes in the
state) the member refers to a shadow variable that `eval()` copies in before and out
after the model's evaluation. Arc aligns each slot to its size rounded up to a power of
two (at most 16), so the direct references are correctly aligned.

The port list is read from the top `hw.module` signature in circt-verilog's output, not
from arcilator's state file, so that ports arcilator removes as unused still exist in the
class. Types other than packed vectors (unpacked arrays, `inout`) are rejected with
`unsupported port`; Verilator maps them to `VlUnpacked<…>` and to `__en`/`__out` pairs.
The declared range of a port (`[15:8]`, `[0:7]`) does not change its C++ type or value;
it is lost in the IR today and will matter for tracing and VPI.

### 4.3 Names

Verilator encodes identifiers for C++: a character outside `[A-Za-z0-9_]` becomes
`__0<hex>` and a double underscore becomes `___05F`. The driver applies the same rule to
port names and to the prefix, so `V<top>.h` has the same member names.

### 4.4 `eval()`, clocks, time, `$finish`

`eval()` copies shadow inputs, stores the context time (converted to femtoseconds, the
unit of Arc's time slot) into the model state, calls `arcRuntimeEval`, copies shadow
outputs and checks the termination status. Clocks need nothing special: they are ports,
and arcilator detects edges by comparing with the previous value held in its state. One
call settles the model, as with Verilator: Snitch and Ibex are identical with one
`eval()` per input change (section 2), and so are two clocks, a divided clock, a clock
used as data, a latch, `eval()` without an input change, and two clocks rising in one
`eval()` (case `clocks_steady`).

- `$time` reads the context time; unit and precision follow the sources (section 3.1).
- A process resumed by a clock edge sees the values that registers on that clock had
  before the edge, as with Verilator: `$display`, conditions and assertions in a clocked
  process print and test pre-edge values (cases `display_edge`, `counter`).
- `eval()` evaluates the model again while its next wake-up is the current time: a process
  that waits for `#0` resumes in the same time step, before `eval()` returns, as with
  Verilator (case `zero_delay`; before, such a process never resumed). A time step that never
  ends stops as with Verilator once the number of `#0` passes in one `eval()` call reaches
  `--converge-limit` (default 10000): `%Error-DIDNOTCONVERGE: Inactive region did not converge
  after '--converge-limit' of N tries`, `Aborting...`, exit status 1, after the model's own output
  of that call. The limit applies only to these `#0` passes, not to Verilator's other regions
  (active, NBA, settle), which the model does not count; a limit below 2, which stops Verilator in
  those regions too, is refused. `--sched-zero-delay`
  is accepted without effect: Verilator's default already gives full `#0` support to every
  design that can execute one. `--no-sched-zero-delay` stays rejected (Verilator stops at
  run time on an executed `#0`; the model would continue).
- `eventsPending()` / `nextTimeSlot()` are mapped to Arc's "next wake-up" slot. Delays in
  an `initial` block driven this way give Verilator's result (case `delays`).
- `final()` stores the context time and the inputs, as `eval()` does, and runs the final
  blocks; for a model that was never evaluated it runs only the final blocks, as
  Verilator does, and leaves the model uninitialized, so a later `eval()` runs the
  initial phase (cases `final_only`, `final_first`; row 15 of 9.1 for what the final
  blocks see then).
- `eventsPending()` is false once the simulation has finished (case `finish_events`), so
  harness loops and the generated `--main` stop at `$finish` as Verilator's do.

**`$finish`, `$stop`, `$fatal`.** arcilator lowers them to the termination flag of the
model state (offset 8: 1 for `$finish`, 2 for `$stop` and `$fatal`; the first termination
keeps its value); `arcRuntimeEval` returns it. The driver maps it onto Verilator's
runtime:

| Design does | Verilator 5.054 | `arcv` model |
|---|---|---|
| `$finish` | prints `- <file>:<line>: Verilog $finish` where the statement runs, sets `gotFinish()`; the rest of the time step runs | the same line, printed by the model at the same point: the driver inserts a print of it before every `sim.terminate success` of the front end's output, with the source line taken from the location (`circt-verilog --mlir-print-debuginfo`; the file named as on the command line). After the evaluation, `contextp->gotFinish(true)` |
| `eval()` after `$finish` | evaluates: processes woken by input changes still run, `final` runs | the same: `arcRuntimeEval` skips a terminated model, so the class calls the model's eval function directly; the flag stays set, and the model itself no longer resumes processes that wait for time (arcilator's `$finish` semantics) |
| `$stop`, `$fatal` | `vl_stop()`: `%Error: <file>:<line>: Verilog $stop`, `Aborting...`, exit status 1 (unless the context is set not to stop on errors); ignored once the simulation has finished | when the evaluation returns status 2 (the model gives it only if no `$finish` came first): `vl_stop()` of the runtime; the position is known when the design has one `$stop`/`$fatal` statement, with several the message has none (`%Error: Verilog $stop`). A front end that marks these operations with their place (`sim.source`) makes the model print the two lines itself, at the right position; the driver detects that in the front end's output and then only does the rest of `vl_stop()` (error and finish flags, flush and exit callbacks, exit status 1) |
| `$finish` in `final`, in `initial` at time 0, in a loop, from a macro | as above | the same (status checked after `initial`, every `eval()` and `final()`) |
| `$stop`/`$fatal` in `final`; `$finish` in a task | stops / finishes | rejected by arcilator (error, no model) |

Inputs before `initial`. As with Verilator, input values the application sets before
the first `eval()` are visible to `initial` blocks: the first `eval()` stores the inputs
in the model state before it runs the model's initial function (ports that alias the
state are there already). Case `initial_inputs`. arcilator (from `e50efe750`) reads
undriven top-level clock inputs in its initial phase, so a clock that is 1 at the first
`eval()` gives no edge, as with Verilator (cases `clocks_high`, `first_eval_high`).

Model output and application output. The Arc runtime prints `$display` text through
LLVM's buffered standard output stream, not through C stdio, so on a pipe or file the
model's lines and the application's `printf` lines would come out in two blocks. Each
model call therefore flushes C stdio before and the model's stream after (a helper object
`V<top>__arcvio.o`, compiled by `arcv` against the LLVM headers of the CIRCT build, does
the second). Both are free when nothing was printed; with a harness that prints every
cycle there is one write per `eval()` instead of stdio's batching.

`%m` and the instance name. A Verilator model names `%m` from the name given to its
constructor (`TOP` by default, `top` in the mains of `test_regress`) followed by the path
from the top module, e.g. `TOP.e.u`. arcilator resolves `%m` at compile time; with
`--hier-path-runtime-root`, which the driver passes, every such name is preceded by a
format fragment of its own (`sim.fmt.hier_root`, runtime format action `Action_HierRoot`)
that the Arc runtime prints as the instance name given at allocation (runtime argument
`hierRoot`) and a dot. The text of literals is never changed, so user text with any bytes
prints as before (cases `hier_name_bytes`, `hier_name_bytes_dut`, `hier_name_bytes_empty`). The model class passes its `name()`, so `%m`,
`$error`/`$fatal` messages and assertion reports name the instance as Verilator does
(cases `errors`, `fatal`, `hier_name`, `hier_name_dut`). The runtime's argument syntax
(`key="value";…`) has no escapes, so the class leaves out `"` and `;` of the name: a
model named `x;y"z` prints `xyz.top` where Verilator prints `x;y"z.top`.

`--main` / `--binary` generate a program that behaves like Verilator's: evaluate until
`gotFinish()`; with `--timing` stop when no event is pending and otherwise advance to
`nextTimeSlot()` (or by one unit for a design without delays); without `--timing` advance
by one unit; then `final()` and the runtime's `statsPrintSummary()`.

Differences from Verilator in this area that the driver cannot remove (each with its
case in section 9): `$error` and failing assertions do not stop the run; the message of `$fatal` has
another form.

### 4.5 Tracing

With `--trace` arcilator is run with all `--observe-*` options, and `V<top>.cpp` gets
generated functions that declare every observed slot of the Arc state (hierarchical
name, width) to the runtime's VCD writer and hand over the values at each `dump()`,
through the registration interface of the trace classes (`addInitCb`, `addFullCb`,
`addChgCb`). The application's `VerilatedVcdC` object, `open()`, `dump()`, `close()`
work unchanged, also with two instances in one file and with a file opened late, and
the top-level ports appear both in the instance scope and in the top module scope as in
Verilator's file. For every signal that is in both files the value changes are
identical in all cases tried (cases `trace*`, `counter_trace`, Snitch).

What differs from Verilator's file (section 9): signals that arcilator's optimizer
removes are absent; an unpacked array is one flat vector, not one signal per element;
state that arcilator keeps as a memory is not dumped; packed structs and arrays can
have a padded width; parameters are not listed; every observed signal is compared at
every dump, where Verilator skips inactive groups.

### 4.6 Hierarchy access

Not implemented. Verilator exposes internals in two ways that harnesses use (3 of the 16
surveyed projects): `rootp->top__DOT__inst__DOT__sig` members of `V<top>___024root` for
signals marked public (`/*verilator public*/`, `--public-flat-rw`), and the VPI. The
mapping is direct for scalars and packed vectors: arcilator's state file already has the
hierarchical name, offset and width of every observed state, so the root class can hold
reference members with Verilator's `__DOT__` names. It needs (a) a way to mark signals
public, since slang does not read Verilator's comment pragmas, and (b) for arrays and
memories a layout that matches `VlUnpacked<T,N>` (element stride and order), which
arcilator does not guarantee today.

## 5. Runtime decision report

The model class needs a runtime library underneath: `VerilatedContext`, the static
`Verilated::` functions, `VerilatedVcdC`, `svdpi.h`, the build rules. Two ways to get it.

- **Option A: reuse Verilator's runtime.** The generated model includes `verilated.h`,
  derives from `VerilatedModel`, and the application links Verilator's `verilated*.cpp`,
  exactly as it does today. The runtime stays a separate, unmodified component under its
  own licence, found at build time (`VERILATOR_ROOT`). This is what the spike does.
- **Option B: write an API-compatible runtime.** Headers with the same file names,
  classes, macros and types, implemented by us on top of the Arc runtime, under this
  fork's licence.

### 5.1 What harnesses actually use

Survey of the C/C++ harness code of 16 open-source projects (Verilator's examples, Ibex,
CVA6, OpenTitan, arc-tests, VeeR-EL2, PicoRV32, VexRiscv, rocket-chip, testchipip, LiteX,
cocotb, ZipCPU, snitch_cluster, SERV, chipyard), by regular expressions over
comment-stripped sources; 13 of them have a C++ main loop. Verilator's `test_regress/t/*.cpp`
(182 files) was counted separately as the stress test of the API. Symbols by number of
projects:

| Tier | Symbols |
|---|---|
| 1: at least half of the projects (17 symbols) | tracing: `tfp->open()`, `close()`, `dump()`, `model->trace()`, `Verilated::traceEverOn` (13 each), `verilated_vcd_c.h` (12), `VerilatedVcdC` (11) · model: `eval()` (12), direct port members (11 projects, 2,136 occurrences), `V<model>.h` (10) · context: `Verilated::commandArgs` (12), `Verilated::gotFinish` (11), `verilated.h` (11), user-defined `sc_time_stamp()` (9), `vluint64_t` (9) · DPI: `extern "C"` (10), `svdpi.h` (8) |
| 2: 2 to 7 projects (61 symbols) | `VerilatedFstC` / `verilated_fst_c.h` (7), `VM_TRACE` (7), `model->final()` (6), `vpi_get_vlog_info` + `vpi_user.h` (6, plusargs in rocket-chip style DPI code), `tfp->flush()` (5), `VM_COVERAGE` / `VerilatedCov::write` (5), `svOpenArrayHandle` (5), `svGetArrayPtr` (4), `svBit`, `svScope`, `svSetScope`, `svGetScopeFromName` (3 each), `__DOT__` / `V*___024root.h` (3), `Verilated::randReset` (3), `commandArgsPlusMatch` (3), `rootp` (2), `Verilated::threadContextp` (2), SystemC (2), subclassing `VerilatedVcdFile` (2) |
| 3: one project (204 symbols) | 154 VPI names (cocotb), `VerilatedSave`/`VerilatedRestore` (LiteX), `eval_step`/`eval_end_step`/`eventsPending`/`nextTimeSlot` (cocotb), SAIF (cocotb), the `VerilatedContext` object API (`contextp->timeInc()` …: Verilator's own examples only) |
| only in `test_regress` (282 symbols) | mostly VPI, `VM_PREFIX`, `vl_fatal`, `VL_*` macros, `scopesDump` |

Typical harnesses use a small, old and stable part of the API: the static `Verilated::`
functions, ports, `eval()`, VCD or FST tracing, and DPI. The long tail is VPI (one
project, but that project is cocotb) and the regression suite.

Command-line options these projects pass, by number of project trees (17): `-D` 13;
`-f`, `--trace` 11; `-I`, `-Wall`, `--cc`, `-CFLAGS` 10; `--prefix`, `-Wno-fatal` 9;
`--build`, `--exe`, `--Mdir`, `+incdir+`, `-j` 8; `--top-module`, `--trace-structs`,
`--trace-fst`, `-LDFLAGS`, `-O3`, `+define+` 7; `--coverage`, `--unroll-count` 6;
`--timing`, `--timescale`, `--x-assign`, `--threads` 5; `--vpi`, `-G`, `-y` 4. Of these
the spike lacks `--trace-fst`, `--coverage` and `--vpi`.

### 5.2 Size and churn of Verilator's runtime (5.054)

| Part | Lines | | Part | Lines |
|---|---|---|---|---|
| Core (`verilated.{h,cpp}`, types, funcs, os, syms) | 15,145 | | VCD | 1,152 |
| VPI | 5,019 | | Trace common | 1,055 |
| Coverage | 4,488 | | SAIF | 1,065 |
| Random / constraints | 3,291 | | DPI | 928 |
| FST writer (`fstcpp/`, MIT) | 2,975 | | Timing | 858 |
| `vltstd/` (IEEE headers) | 2,185 | | FST glue, threads, save/restore | 817 / 634 / 605 |

Total 41,876 lines. Commits per year touching the four central files, 2021 to 2026:
`verilated.h` 35, 26, 18, 20, 16, 58; `verilated.cpp` 41, 47, 28, 40, 34, 89;
`verilated_types.h` 4, 31, 35, 19, 21, 57; `verilated_funcs.h` 10, 28, 18, 21, 18, 45.

The **user-facing** API is stable and additive: no name was removed from `class Verilated`
between 4.200 and 5.054 (53 → 59 names), `VerilatedContext` only grew (35 → 77). Breaks
in that period are few: internals moved behind `rootp` (4.210), `verilated_heavy.h`
folded into `verilated.h` (4.212), `vluint64_t` deprecated but still defined (4.222),
some trace option renames (4.226), C++14 minimum (5.020), multi-threaded FST removed
(5.048).

The **interface between generated code and the runtime** is internal and moves: there is
no version check in generated code, but types and hooks come and go (`VlTriggerVec`
existed at 5.002 and is gone at 5.054; `VerilatedEvalLoop` and the pure virtual
`evalBegin()…evalFinal()` hooks of `VerilatedModel` are new; `WDataInP` became a class).
The spike touches this internal interface in four places: the base class
`VerilatedModel` (20 hooks overridden as no-ops), `addModel`/`traceBaseModelCbAdd`, the
trace registration and value calls, and the variable names of `verilated.mk`.

### 5.3 The two options, feature by feature

| Feature | Option A: Verilator's runtime | Option B: own runtime |
|---|---|---|
| Context, time, plusargs, `gotFinish`, `Verilated::` statics, types and macros (`vluint64_t`, `CData`, `VL_PRINTF`, …) | Work today, exactly, including the long tail used only by `test_regress`. | To write: about 80 methods plus types and macros. The 17 tier-1 symbols are small; exact behaviour of the tail (messages, `+verilator+` runtime arguments) is the cost. |
| VCD | Works today through `VerilatedVcdC` (section 4.5). We generate the registration code against an internal interface. Dump cost: every observed signal compared per dump. | `VerilatedVcdC` becomes a thin class over the Arc runtime's own VCD encoder, which is fed by trace taps inside the model (changes only). Likely faster; `open/dump/close/flush`, `set_time_unit`, file rollover and user subclasses of `VerilatedVcdFile` must be reproduced. |
| FST | Same generated code pattern, Verilator's `VerilatedFstC` and bundled MIT `fstcpp`; needs `lz4`/`zlib`. Not done in the spike. | The Arc runtime has an FST encoder (optional build feature); wrap as for VCD. |
| DPI | `svdpi.h` and the scope functions come with the runtime; we generate import/export glue and register scopes (`VerilatedScope`). Open arrays (`svOpenArrayHandle`, 5 projects) work on Verilator's variable descriptors, which we would have to emit. | Own `svdpi.h` (the IEEE header has its own licence, `LicenseRef-IEEE-1800`; every simulator ships it) and our own implementation of scopes and open arrays, about 1,000 lines. |
| Public signals, VPI | `verilated_vpi.cpp` (5,019 lines) works on tables of scopes and variables (name, pointer, type, range). Emitting those tables for the Arc state gives VPI, and so cocotb, without writing a VPI. Requires Arc layouts that match the descriptors (arrays). | Write the VPI subset cocotb needs (about 22 functions, callbacks, value formats): 3,000–5,000 lines and the largest single item. |
| `--timing` (delays, events) | Verilator's timing runtime is tied to its generated coroutines and is of no use to us. The application-visible part (`eventsPending`, `nextTimeSlot`) maps to Arc's wake-up slot under either option. | Same. |
| Save / restore | `VerilatedSave`/`VerilatedRestore` are stream helpers; we generate `operator<<` that writes the Arc state (one block). | Same code plus our own two stream classes (about 300 lines). |
| Coverage | `VerilatedCov` gives the `coverage.dat` writer and `verilator_coverage` compatibility; the model must register coverage points, which needs compiler support first. | Own writer for the same file format, about 1,000 lines. |
| Multi-threading | The context owns the thread pool (`contextp->threads(n)`, `threadPoolp()`); a threaded Arc model can take its workers from it, as Verilator models do, or bring its own pool. Message queues for prints from worker threads exist (`VL_PRINTF_MT`). | Free design; must still honour `contextp->threads(n)` and `--threads`. |
| Build rules | `verilated.mk` is reused: `OPT_FAST`, `OPT_GLOBAL`, `VM_*`, ccache, PCH behave as users expect. | Own `verilated.mk` with the same variables. |

### 5.4 Licence consequences in plain words

Verilator's runtime files are under `LGPL-3.0-only OR Artistic-2.0` (56 files);
`vltstd/svdpi.h`, `vpi_user.h`, `sv_vpi_user.h` are IEEE headers
(`LicenseRef-IEEE-1800`); `fstcpp/` is MIT. This fork is Apache-2.0 with LLVM exception.

Option A:
- The fork contains no Verilator file. It contains a generator whose output includes
  `verilated.h` and calls the runtime. The fork stays Apache-2.0.
- What the generator and its output share with Verilator is the interface, and it is
  stated here exactly. The generated files are written in arcv's own form (structure,
  private names, comments, the `--main` program, the make rules); they were written from
  the public runtime headers, `verilated.mk`, the manual and the needs of application
  code, not from Verilator's code generator or its output. (The first version of the
  spike had followed the layout of Verilator's generated header and makefile; that was
  replaced.) What remains identical to text Verilator generates is dictated by the
  interface:
  - file names an application or makefile refers to: `V<prefix>.h`, `V<prefix>.mk`,
    `V<prefix>_classes.mk`, `V<prefix>__ALL.a`, `V<prefix>___024root.h`,
    `V<prefix>__pch.h` (named by `verilated.mk`);
  - the public members application code calls or reads, with their signatures: the two
    constructors, the port members and their types, `eval()`, `eval_step()`,
    `eval_end_step()`, `final()`, `eventsPending()`, `nextTimeSlot()`, `trace()`,
    `name()`, `rootp`, `traceCapable`;
  - what the base class `VerilatedModel` and the trace classes in the public headers
    require of any model: the overrides of its pure virtual members (`hierName()`,
    `modelName()`, `threads()`, the `eval…`/`dumpTriggers…` hooks, `traceConfig()`), the
    calls `addModel()`, `traceBaseModelCbAdd()`, `addInitCb()`, `addFullCb()`,
    `addChgCb()`, `addCleanupCb()`, and the `decl…`/`full…`/`chg…` calls of the VCD
    writer;
  - the makefile variables `verilated.mk` reads (section 3.3) and the line
    `include $(VERILATOR_ROOT)/include/verilated.mk`.

  A mechanical comparison of the driver with Verilator's three emitter sources finds 11
  identical lines, all from this list: seven member declarations (`void eval();`,
  `void eval_step();`, `void final();`, `bool eventsPending();`,
  `uint64_t nextTimeSlot();`, `const char* name() const;`, the `traceCapable` constant),
  the two calls `eval_step();` and `eval_end_step();` that make up `eval()`, the
  signature of the `traceConfig()` override, and the `include` line.
- A user builds a simulation exactly as with Verilator: their harness, our generated
  model and Verilator's runtime sources are compiled and linked together. For the user
  nothing changes against today: they already link the same runtime under the same
  licence. Verilator's documentation (FAQ, "Will Verilator output remain under my own
  license/copyright?") says that the user's SystemVerilog, DPI/VPI and `main()` code that
  calls into the runtime remains under the user's own licence, and that a changed
  runtime header must be published under the LGPL.
- If we distribute a ready-to-use package (container image, release archive) that
  contains the runtime, the runtime is shipped unmodified, with its licence files, as a
  separate component next to our Apache-2.0 files. Otherwise the user installs Verilator
  (or only its `include/` directory) themselves.
- If we ever need to change a runtime file, the change is published under the runtime's
  licence in a separate place, not in this fork. The plan avoids needing that.

This section describes what each option means in practice; it is not legal advice, and
the choice is the project owner's.

Option B:
- Everything is Apache-2.0 and self-contained; no Verilator installation is needed.
- The new headers must present the same names, signatures, macros and file names. That is
  interface, and writing a compatible implementation is established practice, but the
  implementation must be written from the documented behaviour and the public
  declarations, not adapted from the LGPL/Artistic source files. For a project written by
  agents that have read that source (the authors of this spike have), this needs an
  explicit working rule and a reviewer who checks it. This is the owner's call.
- `svdpi.h` and `vpi_user.h` come from the IEEE standard under either option.

### 5.5 Maintenance against Verilator releases

Verilator releases roughly every one to two months.

- Option A pins one runtime release (5.054 now). The driver refuses a runtime of another
  version, and the generated header has a compile-time check against
  `VERILATOR_VERSION_INTEGER`. A bump means: rebuild, run the driver tests and the
  `test_regress` scoreboard against the new release, fix the generated glue where the
  internal interface moved. From the history that is the four touch points of section
  5.2; an estimate from the observed changes is hours to a few days per release, not
  every release. Users on another Verilator version need the pinned runtime next to
  theirs (headers only, no build).
- Option B tracks only the user-facing API, which has changed incompatibly a handful of
  times in five years, but owes every new user-visible feature (new context methods, new
  trace options, new `+verilator+` arguments) and every behaviour difference a harness
  runs into.

### 5.6 Cost estimate

| | Option A | Option B |
|---|---|---|
| To reach the tier-1 surface | done in the spike | core context + statics + types + VCD class + `verilated.mk`: about 3,000–4,000 lines |
| Tier 2 (FST, DPI scopes and open arrays, coverage file, save/restore, plusargs through VPI) | generated glue per feature, a few hundred lines each | about 3,000 more lines |
| VPI for cocotb | emit scope and variable tables | 3,000–5,000 lines |
| `test_regress` tail | free where it is runtime-only | open-ended |
| Ongoing | internal-interface breaks at runtime bumps | feature parity with each Verilator release |

### 5.7 What the compat track needs from the threads track

1. `eval()` stays one synchronous call: when it returns, all outputs and all observed
   state are settled and no worker is running, so that port references into the state,
   `dump()` between evals and `final()` stay valid.
2. The number of threads is a build-time property (`--threads N`, reported by
   `V<top>::threads()`), and the pool is obtainable per context: either the model takes
   workers from `contextp()->threadPoolp()` (possible under option A) or the pool is
   created behind a function we can call from the model constructor with
   `contextp()->threads()`; several models in one context must be able to share it.
3. Prints, `$finish`/`$fatal`, and DPI calls from worker threads are delivered on the
   thread that called `eval()`, in a deterministic order (Verilator queues them per
   eval), so results stay identical to the single-threaded model.
4. The state layout of a partitioned model keeps ports and observed signals at stable
   offsets described by the same state file, and keeps the three header slots (time,
   termination flag, next wake-up) with their meaning.
5. Entry points keep the shape `initial(state)`, `eval(state)`, `final(state)` behind
   `arcRuntimeEval`; if the pool handle has to be passed, it goes through the runtime
   instance, not through new arguments of the model functions.
6. Option names follow Verilator where they exist (`--threads`, `--threads-max-mtasks`,
   `--threads-dpi`), so the driver can pass them through.

### 5.8 Recommendation

**Use option A for phase 1, behind one adapter, and decide about option B at the end of
phase 1 with the scoreboard in hand.**

- Every surveyed harness compiles against the real headers, so there are no
  API-compatibility bugs of our own making, and the features with the largest runtime
  share (VCD, FST, VPI, DPI helpers, coverage file) are reused instead of rewritten. The
  spike reached an unmodified third-party harness with identical results in one day; the
  same surface under option B is weeks of work that produces no new capability.
- The scoreboard says the bottleneck is language support, not the runtime (section 6).
  Effort belongs there.
- The price is a dependency on an installed Verilator runtime of one pinned version, and
  generated code that follows an internal interface. To contain it: all code that
  touches Verilator internals is generated from one template module of the driver (the
  "runtime adapter"), the model's own logic talks only to the Arc runtime, and a CI job
  builds the tests against the pinned release and against the latest one. With that
  split, option B later means writing a second adapter and the headers, without touching
  the rest.
- Reasons to choose B instead: the fork must be installable without Verilator, or one
  licence for everything is a requirement, or tracing and threading designs are held
  back by the Verilator-shaped interfaces. None of them is pressing in phase 1.

## 6. Verilator `test_regress` as a scoreboard

### 6.1 How it is run

`test_regress` (4,635 tests in 5.054) is driven by `driver.py`, which runs
`perl $VERILATOR_ROOT/bin/verilator …`, then `make` with its own `Makefile_obj` that
includes `V<test>.mk`, then the executable. The cheapest way to point it at `arcv` is a
shim `VERILATOR_ROOT`: a directory of symbolic links to an unpacked Verilator tree where
only `bin/verilator` is replaced by a small wrapper that executes the driver under test.
Nothing in Verilator's tree is modified or copied into our repositories, and the test
sources stay where they are. Neutrality check: real Verilator through the shim gives the
same result as a native run on all 382 sampled tests that invoke the tool.

Default invocation for a simulation test:

```
verilator --prefix Vt_x -cc -Mdir obj_vlt/t_x --fdedup --debug-check --comp-limit-members 10
  --x-assign unique --exe ../obj_vlt/t_x/Vt_x__main.cpp <test flags> -f input.vc
  +define+TEST_OBJ_DIR=… +define+TEST_DUMPFILE=… t/t_x.v
make -C obj_vlt/t_x -f …/Makefile_obj VM_PREFIX=Vt_x CPPFLAGS_DRIVER=… OPT_FAST=-O0 Vt_x
obj_vlt/t_x/Vt_x
```

A test passes when the run exits with status 0 after `$finish` (some compare output with
a golden file). The generated main uses `VerilatedContext`, `new Vt_x{"top"}`,
`topp->clk`, `eval()`, `final()`, `timeInc()`, `gotFinish()`.

Licences: `driver.py` and the makefiles are `LGPL-3.0-only OR Artistic-2.0`; of the
3,735 Verilog test files 3,473 are CC0-1.0, 241 LGPL/Artistic, 18 Unlicense and 3 other;
the test scripts are LGPL/Artistic except 6; `t/uvm` is Apache-2.0. The suite is used in
place and is not vendored; our result files contain test names and classes only.

### 6.2 What can be attempted at all

Static classification of all 4,635 tests: 3,131 compile and execute, 355 compile only,
1,072 lint only, 77 pure Python. 1,270 expect Verilator's own diagnostic text or
internal statistics and can never match another tool; 171 are not applicable (SystemC,
CMake, distribution checks, tools such as `verilator_coverage`). That leaves about 3,194
attemptable (2,834 simulations, 203 compile-only, 157 lint), about 69% of the suite.

### 6.3 Sample result

Two disjoint samples, every 12th test of the sorted list from index 0 and from index 6:
773 tests. Denominator: tests not excluded statically and passed by reference Verilator
on the same machine (58 are not, for missing tools such as a constraint solver).

| | Attemptable | Pass | First blocker: option | front end | arcilator | port type | C++ build | wrong result | other |
|---|---|---|---|---|---|---|---|---|---|
| All | 474 | 23 (4.9%) | 81 | 196 | 169 | 2 | 0 | 0 | 3 |
| Simulation | 417 | 1 (0.2%) | 70 | 186 | 158 | 2 | 0 | 0 | 0 |
| Compile only | 35 | 5 | 9 | 7 | 11 | 0 | 0 | 0 | 3 |
| Lint only | 22 | 17 | 2 | 3 | 0 | 0 | 0 | 0 | 0 |
| All, rerun 2026-12-24 (tree `d8cf8e23e`, this driver) | 474 | 67 (14.1%) | 80 | 196 | 114 | 2 | 0 | 9 | 6 |
| All, rerun 2026-12-24 (trees `feb7650af` and `e50efe750`, this driver; the same tests in every column) | 474 | 89 (18.8%) | 80 | 197 | 86 | 2 | 0 | 13 | 7 |

These rows are from the first version of the driver. A rerun with the driver of this
branch gives the same 23 passes and nearly the same first blockers: 80 option, 196 front
end, 168 arcilator, 2 port type, 5 other (one test moved because `--no-timing` on a
design with delays is now an error; one more is a time-out).

**Reruns (2026-12-24)** with this branch's driver: on `d8cf8e23e` **67 passes** (31 + 36;
the driver of the spike gave 65 on the same tree, no test lost; new: `t_runflag_quiet`,
`t_wrapper_del_context_bad`); on `feb7650af` (clocked processes that print or finish
now compile) and on `e50efe750` **89 passes** (42 + 47, the same tests on both trees),
64 of the 417 attemptable simulations (spike: 1). On both thirteen attemptable tests build, run and fail the test's own check
("runtime-wrong"):

| Test | What differs | Where |
|---|---|---|
| `t_display_impure` | static function variable folded (row 8 of 9.1) | back end |
| `t_runflag_errorlimit_bad` | `$error` does not stop (row 1; the driver warns) | back end |
| `t_timescale_default` | `$printtimescale` text (row 9) | front end |
| `t_define_override_empty` | `%s` of an empty string (row 5b) | back end |
| `t_array_packed_sign`, `t_math_pow3`, `t_math_signed3_noopt`, `t_repeat`, and on `feb7650af` also `t_case_itemwidth`, `t_castdyn_enum`, `t_gen_intdot`, `t_tri_eqcase` | the design's own self-check finds a wrong value and calls `$stop`; exit status 1 as Verilator gives for a failing test | back end (values) |
| `t_flag_xinitial_0` | the test reads a file that only Verilator's code generator writes | not attemptable by construction |

Apart from the last two rows, the table above is from the spike's first run (driver of
2026-12-22, tree `a0b2febf0`), when only 7 of the 474 tests reached a built model. A test
stops at its first failing stage, so each column is a first blocker. The largest
blockers of that run, processes with side effects that read state they write and
`$finish` in clocked processes, have been removed by arcilator since; the remaining
first blockers are the front end and arcilator. A run of the sample takes a few minutes
with six jobs.

## 7. Plan for the compat track in phase 1

Ordered so that each stage is measurable on the scoreboard or on a core.

| Stage | Content | Done when |
|---|---|---|
| C1 Scoreboard in CI | The shim runner and classifier as a nightly job over the whole suite; results table published with the other scoreboards; per-class trend. | Nightly table exists; the baseline of section 6 is reproduced on the full suite. |
| C2 Runtime adapter | Split the generated code into model logic and one runtime adapter; CI build against the pinned and the latest Verilator release. Self-contained `V<top>__ALL.a` (static Arc runtime inside). | A harness that links only `__ALL.a` and `verilated.cpp` builds; version mismatch is a clear error. |
| C3 Model semantics | `$error`/assertions that stop, `$fatal`'s message, the `$stop` position with several statements (`$finish`, `$stop`, `$fatal` themselves are done); `--x-initial`/`--x-assign` (zero and `unique` with `+verilator+rand+reset`); `--assert`/`--no-assert`; several models and several instances in one context; `eval_step`/`eval_end_step`. Needs small arcilator entry points (clock seeding, symbol prefix, typed state description). | Differential tests against Verilator for each; Snitch, Ibex, Rocket harnesses identical with tracing on. |
| C4 Ports and hierarchy | Unpacked array, struct and `inout` ports; real port ranges; `rootp` with `__DOT__` members for public signals; a public marking that works with the front end (`--public-flat-rw`, pragmas); array layout compatible with `VlUnpacked`. | The memory-in-harness variants of Snitch and Ibex (which read `rootp->…tbmem`) build unchanged; CVA6's and ZipCPU's root accesses compile. |
| C5 Tracing parity | Aggregates with their real bit layout, memories per element, activity-based dumping, `--trace-fst`, trace depth and structure options, `$dumpfile`/`$dumpvars` in the design. | VCD from Snitch, Ibex, Rocket has the same signal set and values as Verilator's for all design signals; tracing overhead measured against Verilator's. |
| C6 DPI | Import and export glue, scopes (`svSetScope`, `svGetScopeFromName`), open arrays, context functions. Depends on DPI calls in processes being accepted by arcilator. | Ibex simple-system and the rocket-chip DTM/`plusarg` DPI code link and run. |
| C7 Options by reach | From the survey and the scoreboard: `--coverage*` (after compiler support), `--vpi` (variable tables for `verilated_vpi`), `--savable`, `--hierarchical` (accept as non-hierarchical), `-Wno-*` semantics for lint, `--protect-lib` (reject clearly). | No option used by the surveyed projects is "unsupported". |
| C8 Final driver | Port to C++ in-tree (section 8), keeping the Python driver as the reference until the C++ one passes the same tests and scoreboard. | One `arcv` binary; `make install` gives a working drop-in. |

Dependencies on other tracks, in order of effect on the scoreboard: processes with side
effects that read what they drive (Processes track; also Rocket's `TLMonitor`); asynchronous resets (State track; done in PRs 54/58/69/71, the Ibex
run no longer uses `--async-resets-as-sync`); DPI calls inside processes; front-end features
from the table in 6.3.

## 8. Implementation language of the final driver

Recommendation: **C++, in-tree, linking the CIRCT libraries** (`ImportVerilog`, the Arc
pipeline, LLVM code generation), with the option table as the single source for parsing,
`--help` and documentation. Keep the Python driver through stages C1–C7 as the fast place
to settle behaviour, then port (C8).

Reasons for C++ as the end state:

- **One installed binary.** A drop-in for `verilator` has to exist as an executable on
  `PATH` that build systems, containers and CI images call. A Python script needs an
  interpreter of a suitable version plus five helper executables found by path
  conventions; the spike already needed environment variables to keep tool and library
  versions together.
- **Information instead of text scraping.** The spike reads the port list with a regular
  expression over printed MLIR and the state layout from a JSON file. In-process, the
  driver has the module's ports with types, ranges and struct fields, the state
  allocation with types (needed for aggregates in traces, section 9), source locations
  for `$finish` lines, and can request things the command-line tools do not expose
  (symbol prefix, public signals, clock seeding).
- **Front-end options for free.** slang's own driver already parses the Verilog-style
  arguments (`+incdir+`, `-y`, `-f`, `+define+`, library maps); in-process they can be
  handed over instead of translated one by one.
- **Speed of the flow.** No MLIR and LLVM IR text round trips. On Snitch the stages took
  about 3.3 s (front end), 0.3 s (arcilator), 1.5 s (`opt`), 0.4 s (`llc`) on a loaded
  machine; text I/O is small there but grows with design size.
- **Tests with the rest of the tree.** lit tests next to the other tools; one build.

Reasons not to start with it now: the command-line surface and the generated code are
still moving every day against the scoreboard, and a Python template is changed in
minutes. LLVM's `cl::opt` cannot express Verilator's command line (single-dash long
options, optional values, plus-arguments), so the parser is hand-written in either
language and ports directly.

## 9. Known gaps and known differences

### 9.1 Different results from Verilator, with no diagnostic

These build and run through `arcv` and give a result that differs from Verilator
5.054. None can be removed in the driver; each is an item for the track named. The
cases are in `arcv/test/cases/` and run as expected failures.

| # | Difference | Smallest example | Verilator | arcv | Case | Owner |
|---|---|---|---|---|---|---|
| 1 | (fixed) `$error` and failing immediate assertions stop the run as with Verilator (PRs 31/35/36), and `--no-assert` leaves out `assert`, `assume` and `cover` statements with their action blocks, as Verilator 5.054 does (front end option `--drop-assertions`); so is `expect`; standalone severity tasks stay. `$assertoff`/`$asserton` are rejected by the front end in both modes (they could become no-ops under `--no-assert`) | `assert (cyc != 3);` built with `--no-assert` | no message, the run goes on | the same | `noassert` | — |
| 3 | Operations whose result is X in the standard give other two-state values | `a / 0`; `arr[idx]` with `idx` out of range; `a[13]` of an 8-bit `a` | 0; 0; 1 in the case's first such vector | the dividend; another element's value; 0 | `xvalues` | Types and tasks |
| 4 | `--x-assign 1`, `--x-assign unique`, and `--x-initial unique` with `+verilator+rand+reset` have no effect | `assign y = sel ? a : 'x;` | all ones, or random | 0; the driver prints a warning for these option values | none (the default, `--x-assign fast`, is in `xvalues`) | Types and tasks |
| 5 | Formatting: `%0t` is zero-padded to 20 digits; after a `%-5d` in the same format string Verilator prints the following `%x` and `%o` without leading zeros, arcv pads them to the value's width | `$display("t=%0t", $time)`; `$display("[%-5d] [%x] [%o]", q, cyc, q)` with a 32-bit `cyc` = 4 and an 8-bit `q` = 28 | `t=0`; `[28   ] [4] [34]` | `t=00000000000000000000`; `[28   ] [00000004] [034]` | `formats` | Types and tasks |
| 5b | Formatting: `%s` of an empty string | `` $display("[%s]", `STRINGIFY()) `` | `[ ]` | `[]` | none (`test_regress` `t_define_override_empty`) | Types and tasks |
| 6 | (fixed) The message of `$fatal`: same form as Verilator's since PR 31, with the instance name since the `%m` root hook (row 18) | `$fatal(1, "boom at %0d", cyc);` | `[9] %Fatal: fatal.sv:4: Assertion failed in TOP.s: boom at 4` | the same | `fatal` | — |
| 7 | Position in the `$stop` message when the design has more than one `$stop`/`$fatal` statement | two `$stop` | `%Error: t.v:8: Verilog $stop` | `%Error: Verilog $stop` (exit status the same) | none (the one-statement form is in `stop`) | Compat (needs the site from arcilator) |
| 8 | Static variables in functions are folded as constants | `function integer f; static integer i = 0; return ++i; endfunction`, called twice | `1`, `2` | `1`, `1` | none (`test_regress` `t_display_impure`) | Types and tasks (known, recorded as unowned) |
| 9 | `$printtimescale` without the module name | `$printtimescale;` in module `t` | `Time scale of t is 1ps / 1ps` | `Time scale is 1ps / 1ps` | none (`test_regress` `t_timescale_default`) | Types and tasks |
| 10 | Fractional delays are truncated to the time unit by the front end | `#2.5` in a `1ns/1ps` module | waits 2.5 ns | waits 2 ns (`llhd.int_to_time 2000000` fs) | none | Types and tasks / State (front end; also without the driver) |
| 11 | Output order of processes woken by the same event | four instances of one module that print on the same clock edge | Verilator's order | lines of two instances in another order (both orders are legal) | none | Processes |
| 12 | `%X` prints upper-case hex digits | `$display("%X", 8'hcd)` | `cd` | `CD` | none | Types and tasks |
| 13 | Input bits above a port's width written by the harness (outside Verilator's documented contract: unused bits must be zero) | `top->nib = 18;` for a 4-bit input | the model's own result for the dirty value | another result | none | none (harness contract) |
| 14 | Asynchronous resets with `ARCV_ARCILATOR_ARGS=--async-resets-as-sync` (opt-in, the driver warns) | `always @(posedge clk or negedge rst_n)`, reset asserted between clock edges | reset applies at once | reset applies at the next clock edge | none | State |
| 15 | `final()` before the first `eval()`: the final blocks see values that the design's `initial` blocks set (arcilator applies such initial values when the instance is created); later `eval()` and `final()` calls behave as with Verilator | `initial c = 7;`, `final $display(c)`, harness calls `final()` first | `c=0` | `c=7` | `final_first_all` | State |
| 16 | `--x-initial-edge` (the driver warns) | clock input 1 at the first `eval()`, a register clock initialised to 1 | the initial value counts as an edge: `n=1 m=1` | no edge: `n=0 m=0` | none | State |
| 17 | A quoted `include whose name comes from a macro the driver cannot evaluate (a macro with arguments, one defined through another macro, or one whose definition depends on conditions on macro expressions the check does not evaluate; `` `ifdef `` branches are evaluated), when the two search orders of section 3.1 find different files (the driver warns that it cannot check the include) | `` `include `CFG `` with such a macro, `src/cfg.vh` and `inc/cfg.vh` both present, `-Iinc` | reads `inc/cfg.vh` | reads `src/cfg.vh` | none | Compat (needs the list of resolved includes from the front end) |
| 18 | (fixed) `%m` starts with the model's instance name (arcilator `--hier-path-runtime-root`, runtime argument `hierRoot`; section 4.4) | `$error` in module `e` of a model constructed as `Ve{ctx}` (name `TOP`) | `Assertion failed in TOP.e` | the same | `errors`, `fatal`, `hier_name`, `hier_name_dut` | — |
| 19 | `unique`/`unique0`/`priority` case and `unique`/`unique0`/`priority if` violations are not checked (no item or branch matched, and several matched for `unique`/`unique0`) (with Verilator's default `--assert`; with `--no-assert` both are silent) | `unique case (d[1:0])` with no item for `2'd3` | `%Error: …: Assertion failed in TOP.t: unique case, but none matched for '2'h3'`, `Verilog $stop`, exit status 1 | no message, the run goes on | none | Processes / Types and tasks (front end) |

The usual lockstep comparison of a core does not meet these (no prints, no divisions by
zero in the benchmarks). Row 2 (the first `eval()` saw clock edges that Verilator does
not, cases `clocks`, `clocks_high`, `first_eval_low`, `first_eval_high`) is fixed on
`e50efe750`, where arcilator decides the start value of each edge detector per clock
source; for a clock that is 1 at the first `eval()` this relies on the driver's contract
that inputs are stored before the initial procedures run (section 4.4).

Fixed since the spike, no longer in this table: model output not interleaved with the
application's (each model call now flushes, section 4.4); `$finish` without
Verilator's message, and no evaluation after `$finish` (section 4.4); `+define+X` /
`-DX` without a value defined `X` as `1` instead of empty (`test_regress`
`t_define_override_empty` now differs only in row 5's `%s` of an empty string).

`$display`/`$write` in a clocked process used to print register values from after the
clock edge (`cyc=1`, `cyc=2`, … for `always @(posedge clk) $display("cyc=%0d", cyc);`
next to `always_ff @(posedge clk) cyc <= cyc + 1;`, where Verilator prints `cyc=0`,
`cyc=1`, …). Arc now samples the arguments of a clocked process before the edge, and the
cases `display_edge` and `counter` pass; `formats` prints the same values as Verilator
and still fails only on 5 and 6.
That is why Snitch and Ibex are identical while these cases are not.

### 9.2 Differences in trace files

For every signal present in both VCD files the value changes are identical. The files
differ in which signals they contain:

- signals removed by arcilator's optimizer are absent (unused registers, an enum state
  register, internal wires: 14 of 41 signals in the `trace` case; 136 of 1,259 remain
  for Snitch, where about 1,000 of Verilator's are package parameters);
- an unpacked array `logic [7:0] mem [0:3]` is one 32-bit signal `mem`; Verilator has
  `mem[0]` … `mem[3]`. State that arcilator keeps as a memory is not dumped at all;
- packed structs and packed arrays can appear with arcilator's padded storage width (8
  of 136 Snitch signals), because the state description has no types;
- parameters are not listed; declared ranges appear as `[width-1:0]`;
- every observed signal is compared at every dump.

### 9.3 Not implemented

- Hierarchy access (`rootp` members), public signals, VPI, DPI glue, coverage,
  save/restore, FST and SAIF, SystemC, `--hierarchical`, protected libraries, the CMake
  package (`verilator-config.cmake`).
- Ports other than packed vectors (`unsupported port`).
- Assertion control, X-value options, threads: accepted with a warning (section 3.1).
- `+verilator+error+limit` and a context set not to stop on errors: `$stop` goes
  through the runtime's `vl_stop()` and honours them, but the model has already
  stopped all its processes (arcilator ends the simulation at a failure).
- `V<top>__ALL.a` needs `-lCIRCTArcRuntime` and `-lLLVMSupport` at link time
  (`V<top>.mk` adds both).
- No `- V e r i l a t i o n   R e p o r t` lines when the model is generated.
- Time scale: directives produced by macro expansion and modules found only through
  `-y` are not seen by the driver's scan (section 3.1).
- Verilator stops on lint warnings without `-Wno-fatal`; `arcv` has no lint and builds
  such designs.
- Lint mode reports the front end's diagnostics, not Verilator's warnings; tests that
  expect Verilator's messages are out of reach by construction.

### 9.4 What the front end and arcilator need for the next harnesses

Checked on `11a114720`.

**`make_tracing_c`** (after `--coverage`, which the driver now accepts with a warning):

1. `$dumpfile(name)` / `$dumpvars(levels, scope…)` in the design: the front end rejects them
   (`unsupported system call`). Needed: ImportVerilog keeps them as operations with their
   arguments, in process order (for example `sim.dumpfile`, `sim.dumpvars`), arcilator
   lowers them to calls of a runtime hook, and the model class implements the hook the way
   Verilator's runtime does (`traceEverOn` must be set; open a `VerilatedVcdC` on the file,
   register the model with the given depth, dump at every `eval()` until `$dumpoff`/`final`).
   Only the last step is the driver's.
2. `$test$plusargs` / `$value$plusargs`: arcilator rejects `sim.plusargs.test`
   (`failed to legalize`). Needed: a lowering to a runtime call with the format string; the
   model class answers it from `contextp()->commandArgsPlusMatch()`, as Verilator does.
3. Concurrent `cover property`: `verif.clocked_cover` is not legalized. Coverage is not
   collected (section 3.1), so arcilator could drop cover statements; that is a back-end
   decision.
The immediate `assert` in its `always_ff`, a fourth blocker before, compiles since the
assertion work of PRs 31/35/36.

With these three constructs removed from a copy, the example builds through `arcv` with
its own flags (including `--coverage`). It prints the same as Verilator on the same
copy, except the `%0t` padding of row 5 of 9.1, and it writes no `coverage.dat`.

**Rocket `small-master`.** The harness gives the Verilator path the SystemVerilog that firtool
exports, so through `arcv` Rocket goes SystemVerilog → circt-verilog → arcilator, whereas the
harness's own arcilator path goes FIRRTL → `firtool --ir-hw` → arcilator. Two differences:

- Asynchronous resets: `'seq.firreg' op only synchronous resets are currently supported`
  (`always @(posedge clock or posedge reset)` in the exported code). The harness's arcilator
  path passed `--async-resets-as-sync`; through `arcv` the same option is
  `ARCV_ARCILATOR_ARGS=--async-resets-as-sync`, as for Ibex. That removed this error. Since
  PRs 54/58/69/71 the error is gone without the option: arcilator simulates the resets.
- Then `'arc.coroutine.instance' op is on a combinational loop: the process reads a value it
  drives and waits for a change of a value` at the first `TLMonitor` `always @(posedge
  clock)`. firtool's exporter puts a monitor's immediate assertions (2,198 in the design) and its register
  updates into one `always` block. circt-verilog keeps such a block as an `llhd.process`, since
  the assertions are side effects, and arcilator cannot schedule it. In the `--ir-hw` path the
  assertions are `sv.assert` operations next to `seq.firreg` registers, and arcilator removes
  them. Reduced: `always @(posedge clock) begin if (a & ~reset) assert(b); q <= q + 1; end`
  gives the same error on `11a114720`. Since PRs 31/35/36 the same assertion compiles in an
  `always` block of its own, and with `$fatal` instead of `assert` the mixed block compiles
  as well (`feb7650af` splits clocked processes into registers and an observer for prints and
  `$finish`), so what is missing is that split for immediate assertions. The `TLMonitor` module alone (with the
  harness's `verilator-stubs.sv`) compiles once its `assert` statements are removed from the
  source. Removing only the `verif.assert` operations from circt-verilog's output does not
  help: the process has already been kept. Two ways out: the same register/observer split for
  processes whose side effects are immediate assertions (front end, Processes track), or
  leaving the assertions out before the process is formed. The second is what Verilator's
  `--no-assert` means, and the harness passes `--no-assert`: since the driver maps it to
  `circt-verilog --drop-assertions` (fork PR 50), `TLMonitor` compiles through `arcv`. The
  build then stops at the next blocker, in arcilator:
  `rocket.sv:34388:5: error: 'arc.call' op is on a combinational loop`, in
  `TLDebugModuleOuter` (remarks "computing new phase here / computing old phase here" on the
  DMI registers).

### 9.5 Found on the way, outside the driver

- circt-verilog exits with status 1 and no message for an include directory that does
  not exist (the driver drops such directories).
- arcilator rejects asynchronous resets, `$stop`/`$fatal` in `final` blocks, a task
  that contains `$finish`, DPI calls in a clocked process, and processes with prints
  that also read state they write.
