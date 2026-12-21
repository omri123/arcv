#!/usr/bin/env python3
# Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
# See https://llvm.org/LICENSE.txt for license information.
# SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
"""Feature scoreboard for circt-verilog + arcilator, with Verilator as reference.

Runs two suites and writes `scoreboard.json` and `scoreboard.md`:

  sv-tests  The hand-written tests of CHIPS Alliance sv-tests
            (`tests/chapter-*/**/*.sv`). The `:key: value` header of each test
            gives its files, top module, defines, type and whether it is
            expected to be rejected (`should_fail_because`).
  probes    The small feature probes in `probes/*.sv` next to this script.

Stages (each is `pass`, `fail`, `timeout` or `blocked`; a stage that does not
apply to a test, or whose tool is disabled, is absent):

  sv-tests
    vtor_elab  verilator --lint-only --timing
    vtor_sim   verilator --binary --timing, then run the binary; exit code 0
               (simulation tests only)
    cv         circt-verilog, full lowering to the core dialects
    arc_build  arcilator --emit-llvm on the output of circt-verilog
    arc_sim    arcilator --run --jit-entry=<top>_main; exit code 0
               (simulation tests only)
    For should-fail tests only vtor_elab and cv exist and `pass` means that
    the tool rejected the input.
  probes
    design probes (a synthesizable module with ports; compiled, not run):
      vtor_build  verilator --cc --build
      cv, arc_build as above
    tb probes (a self-checking testbench that prints PASS):
      vtor_sim  verilator --binary --timing, run, PASS printed
      cv        as above
      arc_sim   arcilator --run --jit-entry=top_main, PASS printed

`blocked` means that an earlier stage of the same tool chain did not pass.

Exit status: 0 when the scoreboard was produced (whatever the test results),
1 when --fail-on-regression found a regression, 2 on infrastructure failure.
Nothing in the sv-tests tree is executed or written.
"""

import argparse
import collections
import concurrent.futures
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import threading

SCHEMA_VERSION = 1
HERE = os.path.dirname(os.path.abspath(__file__))
PASS, FAIL, TIMEOUT, BLOCKED = "pass", "fail", "timeout", "blocked"

CHAPTER_TITLES = {
    "5": "lexical conventions",
    "6": "data types",
    "7": "aggregate data types",
    "8": "classes",
    "9": "processes",
    "10": "assignments",
    "11": "operators and expressions",
    "12": "procedural statements",
    "13": "tasks and functions",
    "14": "clocking blocks",
    "15": "interprocess communication",
    "16": "assertions",
    "18": "constrained random",
    "20": "utility system tasks",
    "21": "I/O system tasks",
    "22": "compiler directives",
    "23": "modules and hierarchy",
    "24": "programs",
    "25": "interfaces",
    "26": "packages",
}

SV_STAGES = ["vtor_elab", "vtor_sim", "cv", "arc_build", "arc_sim"]
PROBE_STAGES = ["vtor_build", "vtor_sim", "cv", "arc_build", "arc_sim"]


class InfraError(Exception):
  """A problem with the setup (not with a test)."""


#===------------------------------------------------------------------------===#
# Running tools
#===------------------------------------------------------------------------===#

_live = set()
_live_lock = threading.Lock()


def kill_group(pid):
  try:
    os.killpg(pid, signal.SIGKILL)
  except (ProcessLookupError, PermissionError):
    pass


def kill_all_live():
  with _live_lock:
    for pid in list(_live):
      kill_group(pid)


def run_tool(cmd, cwd, timeout, log_name):
  """Run `cmd` in its own process group with output going to a file.

  Returns (exit code or None on timeout, output). On timeout the whole process
  group is killed, so that no stray compiler or simulator survives. Only the
  head and the tail of a very long output are kept.
  """
  log_path = os.path.join(cwd, log_name)
  with open(log_path, "wb") as log:
    try:
      proc = subprocess.Popen(cmd,
                              cwd=cwd,
                              stdin=subprocess.DEVNULL,
                              stdout=log,
                              stderr=subprocess.STDOUT,
                              start_new_session=True)
    except OSError as e:
      raise InfraError(f"cannot execute {cmd[0]}: {e}") from e
    with _live_lock:
      _live.add(proc.pid)
    try:
      rc = proc.wait(timeout=timeout)
    except subprocess.TimeoutExpired:
      rc = None
    finally:
      # Also reaps children that outlived a tool that exited normally.
      kill_group(proc.pid)
      proc.wait()
      with _live_lock:
        _live.discard(proc.pid)
  limit = 1 << 16
  with open(log_path, "rb") as log:
    data = log.read(limit)
    size = os.fstat(log.fileno()).st_size
    if size > 2 * limit:
      log.seek(size - limit)
      data += b"\n" + log.read(limit)
    else:
      data += log.read()
  return rc, data.decode("utf-8", errors="replace")


class Sanitizer:
  """Turns tool output into a short, machine-independent first error line."""

  def __init__(self, work_dir, prefixes):
    # Per-test directories are random names directly below the work directory.
    self.tmp_re = re.compile(re.escape(work_dir) + r"/[^/\s]+/")
    # Longest first, so that nested directories are removed completely.
    self.prefixes = sorted({p.rstrip("/") + "/" for p in prefixes if p},
                           key=len,
                           reverse=True)

  def clean(self, line):
    line = self.tmp_re.sub("", line)
    for p in self.prefixes:
      line = line.replace(p, "")
    # Source locations, then the directory part of any other absolute path
    # (e.g. in assertion messages), then addresses.
    line = re.sub(r"\S+\.(?:sv|svh|v|vh|mlir|ll):\d+(?::\d+)?:\s*", "", line)
    line = re.sub(r"(?<![\w.\-])/(?:[\w.+\-]+/)+", "", line)
    line = re.sub(r"0x[0-9a-fA-F]{6,}", "0x?", line)
    return " ".join(line.split())[:200]

  def first_error(self, rc, log):
    if rc is None:
      return "timeout"
    lines = [l for l in log.splitlines() if l.strip()]
    for line in lines:
      if "error" in line.lower() or "Assertion" in line:
        return self.clean(line)
    if rc < 0:
      return f"terminated by signal {-rc}"
    if lines:
      return self.clean(lines[-1])
    return f"exit code {rc}"


def status_of(rc, ok=None):
  if rc is None:
    return TIMEOUT
  if ok is None:
    ok = rc == 0
  return PASS if ok else FAIL


#===------------------------------------------------------------------------===#
# sv-tests
#===------------------------------------------------------------------------===#


def is_uvm(meta):
  """Tests that need the UVM library, which is a submodule of sv-tests that
  is deliberately not fetched. sv-tests marks all of them with the tag `uvm`;
  a reference into the UVM checkout is treated the same way."""
  if "uvm" in meta.get("tags", "").split():
    return True
  refs = meta.get("files", "") + " " + meta.get("incdirs", "")
  return "third_party/tests/uvm" in refs


def sv_test_meta(src, path):
  with open(path, errors="replace") as f:
    text = f.read()
  meta = {k: v.strip() for k, v in re.findall(r"^:(\w+):(.*)$", text, re.M)}
  uvm = is_uvm(meta)
  test_dir = os.path.dirname(path)
  files = []
  for name in meta.get("files", "").split() or [os.path.basename(path)]:
    if os.path.isabs(name):
      files.append(name)
    elif "/" in name:
      files.append(os.path.join(src, name))
    else:
      files.append(os.path.join(test_dir, name))
  top = meta.get("top_module", "")
  if not top:
    modules = re.findall(r"module\s+(\w+)\s*[#(;]", text)
    top = "top" if "top" in modules else (modules[0] if modules else "")
  rel = os.path.relpath(path, os.path.join(src, "tests"))
  return {
      "id": "sv-tests/" + rel,
      "chapter": rel.split("/")[0][len("chapter-"):],
      "tags": meta.get("tags", ""),
      "files": files,
      "incdirs": [
          os.path.join(src, i) for i in meta.get("incdirs", "").split()
      ],
      "defines": meta.get("defines", "").split(),
      "top": top,
      "simulation": "simulation" in meta.get("type", ""),
      "should_fail": "should_fail_because" in meta,
      "uvm": uvm,
  }


def discover_sv_tests(src, flt):
  """The hand-written tests: every .sv file below tests/chapter-*.

  Not included: tests/generic, tests/uvm and tests/testbenches (templates and
  material for the generators) and everything that the generators would
  produce from third_party submodules."""
  tests_dir = os.path.join(src, "tests")
  if not os.path.isdir(tests_dir):
    raise InfraError(f"{src} is not an sv-tests checkout (no tests/ directory)")
  metas = []
  for chapter in sorted(os.listdir(tests_dir)):
    if not re.fullmatch(r"chapter-\d+", chapter):
      continue
    for dirpath, _, names in os.walk(os.path.join(tests_dir, chapter)):
      for name in names:
        if name.endswith(".sv"):
          metas.append(sv_test_meta(src, os.path.join(dirpath, name)))
  metas = [m for m in metas if flt.search(m["id"])]
  if not metas:
    raise InfraError(f"no sv-tests selected in {tests_dir}")
  return sorted(metas, key=lambda m: m["id"])


def category_of(meta):
  if meta["uvm"]:
    return "uvm"
  return "should-fail" if meta["should_fail"] else "should-pass"


def run_sv_test(meta, cfg):
  res = {
      "suite": "sv-tests",
      "chapter": meta["chapter"],
      "category": category_of(meta),
      "simulation": meta["simulation"],
      "stages": {},
      "errors": {},
  }
  if meta["uvm"]:
    return res  # Listed, not run.
  stages, errors, san = res["stages"], res["errors"], cfg.sanitizer
  should_fail, sim, top = meta["should_fail"], meta["simulation"], meta["top"]
  tmo = cfg.timeout
  with tempfile.TemporaryDirectory(dir=cfg.work_dir) as tmp:
    common = [f"-I{i}" for i in meta["incdirs"]]
    common += [f"-D{d}" for d in meta["defines"]]

    def step(stage, cmd, timeout=tmo):
      """Returns True if the tool exited with 0."""
      rc, log = run_tool(cmd, tmp, timeout, stage + ".log")
      # For a should-fail test, "pass" is a rejection by the tool.
      stages[stage] = status_of(rc, (rc != 0) if should_fail else None)
      if rc != 0:
        errors[stage] = san.first_error(rc, log)
      return rc == 0

    if cfg.verilator:
      vflags = [
          "--timing", "-Wno-fatal", "-Wno-UNOPTFLAT", "-Wno-BLKANDNBLK",
          "-Wpedantic", "-Wno-context", "-DUVM_NO_DPI"
      ]
      vflags += ["--top-module", top] if top else []
      vflags += common
      ok = step("vtor_elab",
                [cfg.verilator, "--lint-only"] + vflags + meta["files"])
      if sim and not should_fail:
        if not ok:
          stages["vtor_sim"] = BLOCKED
        elif step("vtor_sim", [
            cfg.verilator, "--binary", "--build-jobs", "1", "-CFLAGS", "-O0",
            "--Mdir", "vb", "-o", "Vsim"
        ] + vflags + meta["files"], cfg.build_timeout):
          step("vtor_sim", [os.path.join(tmp, "vb", "Vsim")])

    cflags = [
        "--timescale=1ns/1ns", "--single-unit", "-Wno-implicit-conv",
        "-Wno-error=index-oob", "-Wno-error=range-oob",
        "-Wno-error=range-width-oob"
    ]
    cflags += ["--top=" + top] if top else []
    ok = step("cv", [cfg.circt_verilog] + cflags + common + meta["files"] +
              ["-o", "x.mlir"])
    if not should_fail:
      if not ok:
        stages["arc_build"] = BLOCKED
      else:
        ok = step("arc_build",
                  [cfg.arcilator, "x.mlir", "--emit-llvm", "-o", "x.ll"])
      if sim:
        if not ok or not top:
          stages["arc_sim"] = BLOCKED
        else:
          step("arc_sim",
               [cfg.arcilator, "x.mlir", "--run", f"--jit-entry={top}_main"])
  return res


#===------------------------------------------------------------------------===#
# Probes
#===------------------------------------------------------------------------===#


def discover_probes(probes_dir, flt):
  if not os.path.isdir(probes_dir):
    raise InfraError(f"no probes directory {probes_dir}")
  metas = []
  for name in sorted(os.listdir(probes_dir)):
    if not name.endswith(".sv"):
      continue
    path = os.path.join(probes_dir, name)
    with open(path) as f:
      text = f.read()
    m = re.search(r":kind:\s*(\w+)\s+:feature:\s*(.*)", text)
    if not m or m.group(1) not in ("design", "tb"):
      raise InfraError(f"{path}: missing ':kind: design|tb  :feature: ...'")
    meta = {
        "id": "probe/" + name[:-len(".sv")],
        "path": path,
        "kind": m.group(1),
        "feature": m.group(2).strip(),
    }
    if flt.search(meta["id"]):
      metas.append(meta)
  return metas


def run_probe(meta, cfg):
  res = {
      "suite": "probes",
      "kind": meta["kind"],
      "feature": meta["feature"],
      "stages": {},
      "errors": {},
  }
  stages, errors, san = res["stages"], res["errors"], cfg.sanitizer
  tb, path, tmo = meta["kind"] == "tb", meta["path"], cfg.timeout
  with tempfile.TemporaryDirectory(dir=cfg.work_dir) as tmp:
    # Inputs that some probes expect in the working directory: the C side of
    # the DPI design probe (Verilator only) and an empty memory image.
    with open(os.path.join(tmp, "dpi.c"), "w") as f:
      f.write("int add_one(int x) { return x + 1; }\n")
    with open(os.path.join(tmp, "mem.hex"), "w"):
      pass

    def step(stage, cmd, timeout=tmo, want_pass=False):
      rc, log = run_tool(cmd, tmp, timeout, stage + ".log")
      ok = rc == 0 and (not want_pass or "PASS" in log)
      stages[stage] = status_of(rc, ok)
      if not ok:
        errors[stage] = san.first_error(rc, log)
      return ok

    if cfg.verilator:
      vflags = [
          "-Wno-fatal", "-Wno-lint", "-Wno-style", "--timing", "--top-module",
          "top"
      ]
      if tb:
        if step("vtor_sim",
                [cfg.verilator, "--binary"] + vflags + [path, "-o", "Vtop"],
                cfg.build_timeout):
          step("vtor_sim", [os.path.join(tmp, "obj_dir", "Vtop")],
               want_pass=True)
      else:
        step("vtor_build",
             [cfg.verilator, "--cc", "--build"] + vflags + [path, "dpi.c"],
             cfg.build_timeout)

    arc_stage = "arc_sim" if tb else "arc_build"
    if not step("cv", [cfg.circt_verilog, "--top=top", path, "-o", "x.mlir"]):
      stages[arc_stage] = BLOCKED
    elif tb:
      step("arc_sim",
           [cfg.arcilator, "x.mlir", "--run", "--jit-entry=top_main"],
           want_pass=True)
    else:
      step("arc_build", [cfg.arcilator, "x.mlir", "--emit-llvm", "-o", "x.ll"])
  return res


#===------------------------------------------------------------------------===#
# Summary and report
#===------------------------------------------------------------------------===#


def count(tests, stage):
  return sum(1 for t in tests if t["stages"].get(stage) == PASS)


def chapter_key(ch):
  return (int(ch), "") if ch.isdigit() else (1 << 30, ch)


def summarize(tests, have_vtor):
  out = {}
  sv = [t for t in tests.values() if t["suite"] == "sv-tests"]
  if sv:
    stages = (["vtor_elab"] if have_vtor else []) + ["cv", "arc_build"]
    good = [t for t in sv if t["category"] == "should-pass"]
    bad = [t for t in sv if t["category"] == "should-fail"]
    sim = [t for t in good if t["simulation"]]

    def row(ts, names):
      r = {"tests": len(ts)}
      r.update({s: count(ts, s) for s in names})
      return r

    chapters = {}
    for ch in sorted({t["chapter"] for t in good}, key=chapter_key):
      chapters[ch] = row([t for t in good if t["chapter"] == ch], stages)
    sim_stages = (["vtor_sim"]
                  if have_vtor else []) + ["cv", "arc_build", "arc_sim"]
    out["sv-tests"] = {
        "files": len(sv),
        "uvm_excluded": sum(1 for t in sv if t["category"] == "uvm"),
        "chapters": chapters,
        "total": row(good, stages),
        "simulation": row(sim, sim_stages),
        "should_fail": row(bad, (["vtor_elab"] if have_vtor else []) + ["cv"]),
    }
  probes = [t for t in tests.values() if t["suite"] == "probes"]
  if probes:
    out["probes"] = {}
    for kind, vstage, astage in (("design", "vtor_build", "arc_build"),
                                 ("tb", "vtor_sim", "arc_sim")):
      ts = [t for t in probes if t["kind"] == kind]
      r = {"tests": len(ts)}
      if have_vtor:
        r["verilator"] = count(ts, vstage)
      r["circt-verilog"] = count(ts, "cv")
      r["arcilator"] = count(ts, astage)
      out["probes"][kind] = r
    out["probes"]["total"] = {
        k: sum(out["probes"][kind][k] for kind in ("design", "tb"))
        for k in out["probes"]["design"]
    }
  return out


def pct(n, total):
  return f"{n} ({round(100 * n / total)}%)" if total else str(n)


def render_markdown(board):
  meta, summary, tests = board["metadata"], board["summary"], board["tests"]
  have_vtor = "verilator" in meta["tools"]
  L = ["# Scoreboard", ""]
  for tool, version in sorted(meta["tools"].items()):
    L.append(f"- {tool}: {version}")
  if "sv-tests" in summary:
    L.append(f"- sv-tests: {meta['sv_tests_commit']}")
  L.append(f"- per-step timeout: {meta['timeout']} s" +
           (f"; filter: `{meta['filter']}`" if meta["filter"] else ""))
  L.append("")

  def table(header, rows, left=1):
    L.append("| " + " | ".join(header) + " |")
    L.append("|" + "|".join(["---"] * left + ["---:"] * (len(header) - left)) +
             "|")
    for r in rows:
      L.append("| " + " | ".join(str(c) for c in r) + " |")
    L.append("")

  sv = summary.get("sv-tests")
  if sv:
    L += [
        "## sv-tests", "",
        f"{sv['files']} hand-written test files; {sv['uvm_excluded']} need "
        "the UVM library and are not run; "
        f"{sv['should_fail']['tests']} are expected to be rejected. The rest "
        "(should-pass), per LRM chapter:", ""
    ]
    cols = (["vtor_elab"] if have_vtor else []) + ["cv", "arc_build"]
    names = {
        "vtor_elab": "Verilator elaborates",
        "cv": "circt-verilog lowers",
        "arc_build": "arcilator compiles"
    }
    rows = []
    for ch in sorted(sv["chapters"], key=chapter_key):
      r = sv["chapters"][ch]
      title = f"{ch} {CHAPTER_TITLES.get(ch, '')}".strip()
      rows.append([title, r["tests"]] + [r[c] for c in cols])
    t = sv["total"]
    rows.append(["**total**", t["tests"]] +
                [pct(t[c], t["tests"]) for c in cols])
    table(["LRM chapter", "tests"] + [names[c] for c in cols], rows)

    s = sv["simulation"]
    rows = [["simulation tests", s["tests"]]]
    if have_vtor:
      rows.append(["Verilator builds and runs", s["vtor_sim"]])
    rows += [["circt-verilog lowers", s["cv"]],
             ["arcilator compiles", s["arc_build"]],
             ["arcilator runs", s["arc_sim"]]]
    L += [
        "Simulation tests (should-pass tests of type `simulation`); a run "
        "counts if it exits with code 0:", ""
    ]
    table(["", "tests"], rows)

    f = sv["should_fail"]
    line = f"Should-fail tests: {f['tests']}; circt-verilog rejects {f['cv']}"
    if have_vtor:
      line += f", Verilator rejects {f['vtor_elab']}"
    L += [line + ".", ""]

  pr = summary.get("probes")
  if pr:
    tools = [
        k for k in ("verilator", "circt-verilog", "arcilator")
        if k in pr["total"]
    ]
    L += [
        "## Probes", "",
        "Design probes must compile; tb probes must run and print PASS.", ""
    ]
    table(["kind", "probes"] + tools,
          [[k, pr[k]["tests"]] + [pr[k][t]
                                  for t in tools]
           for k in ("design", "tb", "total")])

    def mark(test, stage):
      return {
          PASS: "pass",
          None: "-"
      }.get(test["stages"].get(stage), test["stages"].get(stage))

    rows = []
    for tid in sorted(tests):
      t = tests[tid]
      if t["suite"] != "probes":
        continue
      tb = t["kind"] == "tb"
      r = [tid[len("probe/"):], t["kind"], t["feature"].replace("|", "/")]
      if have_vtor:
        r.append(mark(t, "vtor_sim" if tb else "vtor_build"))
      r += [mark(t, "cv"), mark(t, "arc_sim" if tb else "arc_build")]
      rows.append(r)
    table(["probe", "kind", "feature"] + tools, rows, left=3)
  return "\n".join(L).rstrip() + "\n"


#===------------------------------------------------------------------------===#
# Comparison
#===------------------------------------------------------------------------===#


def compare(old, new, out=sys.stdout):
  """Prints the differences; returns the number of newly failing stages."""
  ot, nt = old["tests"], new["tests"]
  newly_pass, newly_fail = [], []
  for tid in sorted(set(ot) & set(nt)):
    os_, ns = ot[tid]["stages"], nt[tid]["stages"]
    for stage in sorted(set(os_) & set(ns)):
      if os_[stage] == ns[stage]:
        continue
      entry = (tid, stage, os_[stage], ns[stage],
               nt[tid].get("errors", {}).get(stage, ""))
      if os_[stage] == PASS:
        newly_fail.append(entry)
      elif ns[stage] == PASS:
        newly_pass.append(entry)
  added, removed = sorted(set(nt) - set(ot)), sorted(set(ot) - set(nt))

  def section(title, entries):
    print(f"{title}: {len(entries)}", file=out)
    for e in entries:
      if isinstance(e, tuple):
        tid, stage, was, now, err = e
        print(f"  {tid} [{stage}] {was} -> {now}" + (f": {err}" if err else ""),
              file=out)
      else:
        print(f"  {e}", file=out)

  section("newly failing", newly_fail)
  section("newly passing", newly_pass)
  section("tests added", added)
  section("tests removed", removed)
  return len(newly_fail)


#===------------------------------------------------------------------------===#
# Main
#===------------------------------------------------------------------------===#


def find_tool(value, required):
  path = shutil.which(value)
  if path:
    return os.path.abspath(path)
  if required:
    raise InfraError(f"tool not found: {value}")
  return None


def tool_version(path):
  try:
    p = subprocess.run([path, "--version"],
                       capture_output=True,
                       text=True,
                       timeout=60,
                       stdin=subprocess.DEVNULL)
  except (OSError, subprocess.TimeoutExpired) as e:
    raise InfraError(f"cannot run {path} --version: {e}") from e
  if p.returncode != 0:
    raise InfraError(f"{path} --version failed:\n{p.stdout}{p.stderr}")
  lines = [l.strip() for l in p.stdout.splitlines() if l.strip()]
  # Drop the generic LLVM banner of the CIRCT tools.
  lines = [l for l in lines if not l.startswith("LLVM (")]
  return "; ".join(lines)


def sv_tests_commit(src, override):
  if override:
    return override
  if os.path.exists(os.path.join(src, ".git")):
    p = subprocess.run(["git", "-C", src, "rev-parse", "HEAD"],
                       capture_output=True,
                       text=True)
    if p.returncode == 0:
      return p.stdout.strip()
  return "unknown"


def load(path):
  try:
    with open(path) as f:
      board = json.load(f)
    if not isinstance(board.get("tests"), dict):
      raise ValueError("no 'tests' object")
    return board
  except (OSError, ValueError) as e:
    raise InfraError(f"cannot read scoreboard {path}: {e}") from e


def parse_args(argv):
  env = os.environ.get
  p = argparse.ArgumentParser(
      description="Feature scoreboard for circt-verilog + arcilator "
      "(sv-tests and feature probes), with Verilator as optional reference.",
      epilog="Exit status: 0 scoreboard produced; 1 regression found with "
      "--fail-on-regression; 2 infrastructure failure.")
  g = p.add_argument_group("tools (default: from PATH)")
  g.add_argument("--circt-verilog",
                 default=env("CIRCT_VERILOG", "circt-verilog"),
                 metavar="PATH",
                 help="env: CIRCT_VERILOG")
  g.add_argument("--arcilator",
                 default=env("ARCILATOR", "arcilator"),
                 metavar="PATH",
                 help="env: ARCILATOR")
  g.add_argument("--verilator",
                 default=env("VERILATOR"),
                 metavar="PATH",
                 help="env: VERILATOR; when neither is given, the Verilator "
                 "stages are skipped if no verilator is on PATH")
  g.add_argument("--no-verilator",
                 action="store_true",
                 help="skip the Verilator stages")
  g = p.add_argument_group("suites")
  g.add_argument("--sv-tests",
                 default=env("SV_TESTS_DIR"),
                 metavar="DIR",
                 help="sv-tests checkout (see fetch-sv-tests.sh); "
                 "env: SV_TESTS_DIR")
  g.add_argument("--sv-tests-commit",
                 metavar="SHA",
                 help="commit to record when DIR is not a git checkout")
  g.add_argument("--no-sv-tests",
                 action="store_true",
                 help="run the probes only")
  g.add_argument("--no-probes", action="store_true", help="run sv-tests only")
  g.add_argument("--probes-dir",
                 default=os.path.join(HERE, "probes"),
                 metavar="DIR",
                 help=argparse.SUPPRESS)
  g.add_argument("-f",
                 "--filter",
                 default="",
                 metavar="REGEX",
                 help="run only tests whose id matches (re.search), e.g. "
                 "'^sv-tests/chapter-7/' or 'probe/t'")
  g = p.add_argument_group("execution")
  g.add_argument("-j",
                 "--jobs",
                 type=int,
                 default=os.cpu_count() or 1,
                 metavar="N",
                 help="tests run in parallel (default: all cores)")
  g.add_argument("--timeout",
                 type=float,
                 default=60.0,
                 metavar="SEC",
                 help="limit for each tool invocation and each simulation "
                 "run (default: 60)")
  g.add_argument("--build-timeout",
                 type=float,
                 default=300.0,
                 metavar="SEC",
                 help="limit for Verilator's C++ builds (default: 300)")
  g.add_argument("--work-dir",
                 default=env("SCOREBOARD_WORK_DIR"),
                 metavar="DIR",
                 help="scratch space (default: a temporary directory); "
                 "env: SCOREBOARD_WORK_DIR")
  g.add_argument("-o",
                 "--output-dir",
                 default=env("SCOREBOARD_OUT_DIR", "."),
                 metavar="DIR",
                 help="where scoreboard.json and scoreboard.md "
                 "go (default: .); env: SCOREBOARD_OUT_DIR")
  g = p.add_argument_group("comparison")
  g.add_argument("--compare",
                 metavar="OLD.json",
                 help="print tests that newly pass or newly fail (per stage) "
                 "and tests added or removed, relative to an older scoreboard")
  g.add_argument("--input",
                 metavar="NEW.json",
                 help="with --compare: do not run anything, compare OLD.json "
                 "with this scoreboard")
  g.add_argument("--fail-on-regression",
                 action="store_true",
                 help="with --compare: exit with 1 if a stage that passed in "
                 "OLD.json no longer passes")
  args = p.parse_args(argv)
  if args.input and not args.compare:
    p.error("--input needs --compare")
  if args.fail_on_regression and not args.compare:
    p.error("--fail-on-regression needs --compare")
  if args.jobs < 1:
    p.error("--jobs must be at least 1")
  return args


def run_suites(args):
  try:
    flt = re.compile(args.filter)
  except re.error as e:
    raise InfraError(f"bad --filter: {e}") from e

  cfg = argparse.Namespace(timeout=args.timeout,
                           build_timeout=args.build_timeout)
  cfg.circt_verilog = find_tool(args.circt_verilog, True)
  cfg.arcilator = find_tool(args.arcilator, True)
  cfg.verilator = None
  if not args.no_verilator:
    cfg.verilator = find_tool(args.verilator or "verilator",
                              bool(args.verilator))
    if not cfg.verilator:
      print("scoreboard: no verilator found, skipping the Verilator stages",
            file=sys.stderr)
  tools = {
      "circt-verilog": tool_version(cfg.circt_verilog),
      "arcilator": tool_version(cfg.arcilator),
  }
  if cfg.verilator:
    tools["verilator"] = tool_version(cfg.verilator)

  jobs = []
  src = None
  if not args.no_sv_tests:
    if not args.sv_tests:
      raise InfraError("no sv-tests checkout: give --sv-tests DIR (see "
                       "fetch-sv-tests.sh) or --no-sv-tests")
    src = os.path.realpath(args.sv_tests)
    try:
      jobs += [(m["id"], run_sv_test, m) for m in discover_sv_tests(src, flt)]
    except InfraError:
      if not args.filter or not os.path.isdir(os.path.join(src, "tests")):
        raise
  if not args.no_probes:
    probes_dir = os.path.realpath(args.probes_dir)
    jobs += [(m["id"], run_probe, m) for m in discover_probes(probes_dir, flt)]
  if not jobs:
    raise InfraError("no tests selected")

  os.makedirs(args.output_dir, exist_ok=True)
  if args.work_dir:
    os.makedirs(args.work_dir, exist_ok=True)
  work = tempfile.mkdtemp(prefix="scoreboard-", dir=args.work_dir)
  cfg.work_dir = os.path.realpath(work)
  cfg.sanitizer = Sanitizer(cfg.work_dir,
                            [src, os.path.realpath(args.probes_dir)])

  tests = {}
  try:
    with concurrent.futures.ThreadPoolExecutor(args.jobs) as pool:
      futures = {pool.submit(fn, meta, cfg): tid for tid, fn, meta in jobs}
      try:
        for n, fut in enumerate(concurrent.futures.as_completed(futures), 1):
          tests[futures[fut]] = fut.result()
          if n % 50 == 0 or n == len(futures):
            print(f"scoreboard: {n}/{len(futures)}",
                  file=sys.stderr,
                  flush=True)
      except BaseException:
        for fut in futures:
          fut.cancel()
        kill_all_live()
        raise
  finally:
    shutil.rmtree(work, ignore_errors=True)

  for t in tests.values():
    if not t["errors"]:
      del t["errors"]
  board = {
      "schema": SCHEMA_VERSION,
      "metadata": {
          "tools":
              tools,
          "sv_tests_commit":
              sv_tests_commit(src, args.sv_tests_commit) if src else None,
          "timeout":
              args.timeout,
          "build_timeout":
              args.build_timeout,
          "filter":
              args.filter,
      },
      "summary": summarize(tests, bool(cfg.verilator)),
      "tests": tests,
  }
  json_path = os.path.join(args.output_dir, "scoreboard.json")
  with open(json_path, "w") as f:
    json.dump(board, f, indent=1, sort_keys=True)
    f.write("\n")
  # Render from the sorted form, as a later reader of the JSON would.
  board = load(json_path)
  with open(os.path.join(args.output_dir, "scoreboard.md"), "w") as f:
    f.write(render_markdown(board))
  print(f"scoreboard: wrote {json_path} and scoreboard.md", file=sys.stderr)
  return board


def main(argv):
  args = parse_args(argv)
  try:
    if args.input:
      new = load(args.input)
    else:
      new = run_suites(args)
    if args.compare:
      regressions = compare(load(args.compare), new)
      if regressions and args.fail_on_regression:
        return 1
    return 0
  except InfraError as e:
    print(f"scoreboard: error: {e}", file=sys.stderr)
    return 2
  except KeyboardInterrupt:
    print("scoreboard: interrupted", file=sys.stderr)
    return 2
  except Exception:  # pylint: disable=broad-except
    import traceback
    traceback.print_exc()
    return 2


if __name__ == "__main__":
  sys.exit(main(sys.argv[1:]))
