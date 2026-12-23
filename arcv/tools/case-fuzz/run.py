#!/usr/bin/env python3
"""Differential run of the case-statement lowerings of circt-verilog.

usage: run.py --bin <dir with circt-verilog and arcilator> [--verilator <exe>]
              [--ff [--no-reset]] [--full-case] [--latch-reads] [--z-items]
              [--seeds A:B] [-j N] [--work DIR] [--timeout S] [--keep]

For every seed, gen.py produces one module. It is compiled twice with
circt-verilog, with and without `--unique-case-parallel`, and both results are
simulated with `arcilator --run` over the same input sequence (after one cycle of reset for
clocked modules). With
--verilator the same sequence is also run through Verilator.

A seed is reported as
  REGRESSION-BUILD  the priority chain builds, the parallel lowering does not
  REGRESSION-VALUE  both build and their outputs differ (with --verilator: and
                    the parallel lowering is not the one that agrees with it)
  CHAIN-DIFFERS     their outputs differ and the parallel lowering agrees with
                    Verilator
  REFERENCE         both agree with each other, but not with Verilator
  ONLY-PARALLEL     only the parallel lowering builds; its outputs are compared
                    with Verilator
  UNCOMPARED        (with --verilator) a module that builds is not compared
                    because Verilator rejects it; counted in the summary
and the run fails (exit code 1) on any regression, and if a module that only
the parallel lowering builds differs from Verilator. REFERENCE lines are
differences of circt-verilog/arcilator as a whole from Verilator; they are
listed but do not fail the run.
"""
import argparse
import concurrent.futures
import os
import random
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import gen  # noqa: E402

BATCH = 25  # modules per Verilator build


def stimulus(seed):
  r = random.Random(seed ^ 0x5eed)
  return list(range(64)) + [r.randrange(64) for _ in range(64)]


def driver(name, ff, inputs):
  """An MLIR function that runs the model and prints `out` once per input."""
  inst = f"!arc.sim.instance<@{name}>"
  d = ["func.func @main() {", f"  arc.sim.instantiate @{name} as %m {{"]
  if ff:
    # One clock cycle in reset first.
    d += [
        "    %lo = seq.const_clock low", "    %hi = seq.const_clock high",
        "    %r1 = arith.constant 1 : i1", "    %r0 = arith.constant 0 : i1",
        f'    arc.sim.set_input %m, "rst" = %r1 : i1, {inst}',
        f'    arc.sim.set_input %m, "clk" = %hi : !seq.clock, {inst}',
        f"    arc.sim.step %m : {inst}",
        f'    arc.sim.set_input %m, "clk" = %lo : !seq.clock, {inst}',
        f"    arc.sim.step %m : {inst}",
        f'    arc.sim.set_input %m, "rst" = %r0 : i1, {inst}'
    ]
  for i, v in enumerate(inputs):
    d += [
        f"    %c{i} = arith.constant {v} : i6",
        f'    arc.sim.set_input %m, "in" = %c{i} : i6, {inst}'
    ]
    if ff:
      d += [
          f'    arc.sim.set_input %m, "clk" = %hi : !seq.clock, {inst}',
          f"    arc.sim.step %m : {inst}",
          f'    arc.sim.set_input %m, "clk" = %lo : !seq.clock, {inst}'
      ]
    d += [
        f"    arc.sim.step %m : {inst}",
        f'    %o{i} = arc.sim.get_port %m, "out" : i24, {inst}',
        f'    arc.sim.emit "o", %o{i} : i24'
    ]
  return "\n".join(d + ["  }", "  return", "}"])


def circt(args, sv, name, parallel, inputs):
  """Returns (status, outputs or first error line, Moore IR)."""
  flag = f"--unique-case-parallel={int(parallel)}"
  cv = os.path.join(args.bin, "circt-verilog")
  moore = subprocess.run([cv, sv, flag, "--ir-moore"],
                         capture_output=True,
                         text=True).stdout
  try:
    r = subprocess.run([cv, sv, flag],
                       capture_output=True,
                       text=True,
                       timeout=args.timeout)
  except subprocess.TimeoutExpired:
    return "import-timeout", "", moore
  if r.returncode:
    return "import-fail", (r.stderr.strip().splitlines() or ["?"])[0], moore
  ir = r.stdout.rstrip()
  assert ir.endswith("}")
  ir = ir[:-1] + driver(name, args.ff, inputs) + "\n}\n"
  try:
    r = subprocess.run(
        [os.path.join(args.bin, "arcilator"), "--run", "--jit-entry=main"],
        input=ir,
        capture_output=True,
        text=True,
        timeout=args.timeout)
  except subprocess.TimeoutExpired:
    return "arcilator-timeout", "", moore
  if r.returncode:
    err = [l for l in r.stderr.splitlines() if "error" in l] or ["?"]
    return "arcilator-fail", err[0].split("error:")[-1].strip(), moore
  vals = [int(l.split("=")[1], 16) for l in r.stdout.splitlines() if "=" in l]
  return "ok", vals, moore


def one(args, seed):
  name = f"dut{seed}"
  sv = os.path.join(args.work, f"{name}.sv")
  with open(sv, "w") as f:
    f.write(
        gen.Gen(seed, args.ff, name, args.full_case, not args.no_reset,
                args.latch_reads, args.z_items).module())
  inputs = stimulus(seed)
  chain = circt(args, sv, name, False, inputs)
  par = circt(args, sv, name, True, inputs)
  return seed, chain, par


def verilator(args, seeds):
  """Run a batch of modules through Verilator; returns {seed: outputs}."""
  tag = f"v{seeds[0]}"
  tb = os.path.join(args.work, f"{tag}_tb.sv")
  # Every module has its own input and clock: a module with state must only
  # see its own stimulus.
  lines = ["module tb;"]
  for s in seeds:
    clk = f".clk(clk{s}), .rst(rst{s}), " if args.ff else ""
    lines += [
        f"  logic clk{s} = 0;", f"  logic rst{s} = 0;",
        f"  logic [5:0] in{s} = 0;", f"  logic [23:0] o{s};",
        f"  dut{s} d{s}({clk}.in(in{s}), .out(o{s}));"
    ]
  lines.append("  initial begin")
  for s in seeds:
    if args.ff:
      lines.append(f"    rst{s} = 1; #1 clk{s} = 1; #1 clk{s} = 0; rst{s} = 0;")
    for v in stimulus(s):
      lines.append(f"    in{s} = 6'd{v}; " +
                   (f"#1 clk{s} = 1; #1 clk{s} = 0; " if args.ff else "") +
                   f'#1 $display("{s} %h", o{s});')
  lines += ["    $finish;", "  end", "endmodule"]
  with open(tb, "w") as f:
    f.write("\n".join(lines) + "\n")
  env = dict(os.environ)
  env.pop("VERILATOR_ROOT", None)
  mdir = os.path.join(args.work, f"obj_{tag}")
  srcs = [os.path.join(args.work, f"dut{s}.sv") for s in seeds]
  r = subprocess.run([
      args.verilator, "--binary", "--timing", "-Wno-fatal", "-Wno-lint",
      "-Wno-style", "--no-assert", "--x-initial", "0", "--x-assign", "0", "-O0",
      "--top", "tb", "-Mdir", mdir, "-o", "sim", tb
  ] + srcs,
                     capture_output=True,
                     text=True,
                     env=env)
  out = {}
  if r.returncode:
    if len(seeds) > 1:  # isolate the module Verilator rejects
      for s in seeds:
        out.update(verilator(args, [s]))
    return out
  r = subprocess.run([os.path.join(mdir, "sim")],
                     capture_output=True,
                     text=True)
  for l in r.stdout.splitlines():
    p = l.split()
    if len(p) == 2 and p[0].isdigit():
      out.setdefault(int(p[0]), []).append(int(p[1], 16))
  if not args.keep:
    shutil.rmtree(mdir, ignore_errors=True)
  return out


def main():
  ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
  ap.add_argument("--bin", required=True)
  ap.add_argument("--verilator")
  ap.add_argument("--ff", action="store_true", help="clocked bodies")
  ap.add_argument("--full-case", action="store_true", help="see gen.py")
  ap.add_argument("--no-reset", action="store_true", help="see gen.py")
  ap.add_argument("--latch-reads", action="store_true", help="see gen.py")
  ap.add_argument("--z-items", action="store_true", help="see gen.py")
  ap.add_argument("--seeds", default="0:200")
  ap.add_argument("-j", type=int, default=4)
  ap.add_argument("--work", default="case-fuzz-work")
  ap.add_argument("--timeout",
                  type=int,
                  default=30,
                  help="seconds per tool invocation")
  ap.add_argument("--keep",
                  action="store_true",
                  help="keep Verilator build directories")
  args = ap.parse_args()
  lo, hi = (int(x) for x in args.seeds.split(":"))
  seeds = list(range(lo, hi))
  os.makedirs(args.work, exist_ok=True)

  with concurrent.futures.ThreadPoolExecutor(args.j) as pool:
    results = {s: (c, p) for s, c, p in pool.map(lambda s: one(args, s), seeds)}
    ref = {}
    if args.verilator:
      built = [s for s in seeds if results[s][1][0] == "ok"]
      batches = [built[i:i + BATCH] for i in range(0, len(built), BATCH)]
      for out in pool.map(lambda b: verilator(args, b), batches):
        ref.update(out)

  n = dict(total=len(seeds),
           chain_ok=0,
           par_ok=0,
           differ_ir=0,
           compared=0,
           ref_ok=0,
           reg_build=0,
           reg_value=0,
           ref_diff=0,
           new_build=0,
           chain_diff=0,
           new_ref_diff=0,
           uncompared=0)
  for s in seeds:
    chain, par = results[s]
    if args.verilator and par[0] == "ok" and s not in ref:
      n["uncompared"] += 1
      print(f"UNCOMPARED seed {s}: Verilator rejects the module")
    n["chain_ok"] += chain[0] == "ok"
    n["par_ok"] += par[0] == "ok"
    n["differ_ir"] += chain[2] != par[2]
    if chain[0] == "ok" and par[0] != "ok":
      n["reg_build"] += 1
      print(f"REGRESSION-BUILD seed {s}: parallel {par[0]}: {par[1]}")
    elif chain[0] != "ok" and par[0] == "ok":
      n["new_build"] += 1
      if s in ref:
        same = ref[s] == par[1]
        n["new_ref_diff"] += not same
        print(f"ONLY-PARALLEL seed {s}: chain {chain[0]}; parallel "
              f"{'agrees with' if same else 'DIFFERS from'} Verilator")
    elif chain[0] == "ok" and chain[1] != par[1]:
      if s in ref and ref[s] == par[1]:
        n["chain_diff"] += 1
        print(f"CHAIN-DIFFERS seed {s}: the parallel lowering agrees with "
              f"Verilator, the priority chain does not")
      else:
        n["reg_value"] += 1
        print(f"REGRESSION-VALUE seed {s}")
    elif chain[0] == "ok" and s in ref:
      n["compared"] += 1
      if ref[s] == chain[1]:
        n["ref_ok"] += 1
      else:
        n["ref_diff"] += 1
        k = next(i for i, (x, y) in enumerate(zip(ref[s], chain[1])) if x != y)
        print(f"REFERENCE seed {s}: both lowerings differ from Verilator "
              f"(step {k}: {chain[1][k]:06x} vs {ref[s][k]:06x})")
  print(f"{n['total']} modules ({'clocked' if args.ff else 'combinational'}): "
        f"chain builds {n['chain_ok']}, parallel builds {n['par_ok']} "
        f"({n['new_build']} only with parallel); "
        f"parallel lowering changes the IR of {n['differ_ir']}")
  print(f"regressions: build {n['reg_build']}, value {n['reg_value']}" +
        (f"; chain differs from parallel and Verilator: {n['chain_diff']}"
         if n["chain_diff"] else ""))
  if args.verilator:
    print(
        f"against Verilator: {n['compared']} compared, {n['ref_ok']} identical, "
        f"{n['ref_diff']} different with both lowerings; of the modules only the "
        f"parallel lowering builds, {n['new_ref_diff']} different; "
        f"{n['uncompared']} of {n['par_ok']} built not compared (Verilator "
        f"rejects them)")
  return 1 if n["reg_build"] or n["reg_value"] or n["new_ref_diff"] else 0


if __name__ == "__main__":
  sys.exit(main())
