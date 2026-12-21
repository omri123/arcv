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

Stages (a stage that does not apply to a test, or whose tool is disabled, is
absent):

  sv-tests
    vtor_elab  verilator --lint-only --timing
    vtor_sim   verilator --binary --timing, then run the binary
               (simulation tests only)
    cv         circt-verilog, full lowering to the core dialects
    arc_build  arcilator --emit-llvm on the output of circt-verilog
    arc_sim    arcilator --run --jit-entry=<top>_main (simulation tests only)
    For should-fail tests only vtor_elab and cv exist and `pass` means that
    the tool rejected the input with a diagnostic.
  probes
    design probes (a synthesizable module with ports; compiled, not run):
      vtor_build  verilator --cc --build
      cv, arc_build as above
    tb probes (a self-checking testbench that prints PASS, or the line given
    by `:expect:` in the probe):
      vtor_sim  verilator --binary --timing, run, expected line printed
      cv        as above
      arc_sim   arcilator --run --jit-entry=top_main, expected line printed

Status of a stage:

  pass         the tool succeeded. For a simulation of an sv-tests test: exit
               code 0 and every `:assert: (<expr>)` line that the test printed
               is true, which is the criterion of sv-tests itself.
  unchecked    simulation of an sv-tests test only: exit code 0, but no
               `:assert:` line was printed, so nothing checked the result.
  wrong        a simulation ran to completion (exit code 0) with a wrong
               result: an `:assert:` line is false, or a tb probe did not
               print its expected line.
  fail         the tool reported an error or crashed; for a should-fail test:
               the tool accepted the input.
  unsupported  should-fail test only: the tool stopped because it does not
               support a construct, which is not a diagnosis of the error.
  crash        should-fail test only: the tool crashed (signal, assertion
               failure, internal error) instead of rejecting the input.
  timeout      the time limit was exceeded.
  blocked      an earlier stage of the same tool chain did not pass.

Exit status: 0 when the scoreboard was produced (whatever the test results),
1 when --fail-on-regression found a regression (or something missing), 2 on
infrastructure failure.
Nothing in the sv-tests tree is executed or written.
"""

import argparse
import ast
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

SCHEMA_VERSION = 2
HERE = os.path.dirname(os.path.abspath(__file__))
PASS, FAIL, TIMEOUT, BLOCKED = "pass", "fail", "timeout", "blocked"
UNCHECKED, WRONG = "unchecked", "wrong"
UNSUPPORTED, CRASH = "unsupported", "crash"
# For comparisons: how good a status is. Everything else counts as 0.
RANK = {PASS: 2, UNCHECKED: 1}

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
    # No line says what went wrong: give the exit code, and the last line of
    # the output marked as such, since it is often unrelated.
    if lines:
      return f"exit code {rc}; last output: " + self.clean(lines[-1])
    return f"exit code {rc}"


#===------------------------------------------------------------------------===#
# Judging the output of a tool
#===------------------------------------------------------------------------===#

_BIN_OPS = {
    ast.Add: lambda a, b: a + b,
    ast.Sub: lambda a, b: a - b,
    ast.Mult: lambda a, b: a * b,
    ast.Div: lambda a, b: a / b,
    ast.FloorDiv: lambda a, b: a // b,
    ast.Mod: lambda a, b: a % b,
    ast.BitAnd: lambda a, b: a & b,
    ast.BitOr: lambda a, b: a | b,
    ast.BitXor: lambda a, b: a ^ b,
    ast.LShift: lambda a, b: a << _shift_amount(b),
    ast.RShift: lambda a, b: a >> _shift_amount(b),
}


def _shift_amount(n):
  if not 0 <= n <= 4096:
    raise ValueError("shift amount out of range")
  return n


def _contains(a, b):
  if not isinstance(a, str) or not isinstance(b, str):
    raise ValueError("unsupported operands of 'in'")
  return a in b


_UNARY_OPS = {
    ast.Not: lambda a: not a,
    ast.USub: lambda a: -a,
    ast.UAdd: lambda a: +a,
    ast.Invert: lambda a: ~a,
}
_CMP_OPS = {
    ast.Eq: lambda a, b: a == b,
    ast.NotEq: lambda a, b: a != b,
    ast.Lt: lambda a, b: a < b,
    ast.LtE: lambda a, b: a <= b,
    ast.Gt: lambda a, b: a > b,
    ast.GtE: lambda a, b: a >= b,
    ast.In: _contains,
    ast.NotIn: lambda a, b: not _contains(a, b),
}


def _eval_node(node):
  """Evaluates the constant expressions that sv-tests assertions consist of:
  literals, comparisons, and/or/not and simple arithmetic. Anything else
  (names, calls, attributes, ...) raises ValueError."""
  if isinstance(node, ast.Constant):
    if node.value is None or isinstance(node.value, (bool, int, float, str)):
      return node.value
  elif isinstance(node, ast.BoolOp):
    # `and`/`or` return an operand, as in Python.
    value = None
    for operand in node.values:
      value = _eval_node(operand)
      if bool(value) != isinstance(node.op, ast.And):
        break
    return value
  elif isinstance(node, ast.UnaryOp) and type(node.op) in _UNARY_OPS:
    return _UNARY_OPS[type(node.op)](_eval_node(node.operand))
  elif isinstance(node, ast.BinOp) and type(node.op) in _BIN_OPS:
    left, right = _eval_node(node.left), _eval_node(node.right)
    if all(isinstance(v, (int, float)) for v in (left, right)):
      return _BIN_OPS[type(node.op)](left, right)
  elif isinstance(node, ast.Compare):
    left = _eval_node(node.left)
    for op, comparator in zip(node.ops, node.comparators):
      right = _eval_node(comparator)
      if type(op) not in _CMP_OPS:
        raise ValueError("unsupported comparison")
      if not _CMP_OPS[type(op)](left, right):
        return False
      left = right
    return True
  raise ValueError("unsupported expression")


def assert_holds(expr):
  """Whether the expression of an `:assert:` line is true. An expression that
  cannot be evaluated (for example because it contains `x`) is false."""
  try:
    return bool(_eval_node(ast.parse(expr.strip(), mode="eval").body))
  except Exception:  # pylint: disable=broad-except
    return False


def assert_lines(log):
  """The expressions of the `:assert: <expr>` lines in the output of a
  simulation. As in sv-tests, the first `:<word>:` of a line decides whether
  it is one."""
  exprs = []
  for line in log.splitlines():
    m = re.search(r":([a-z]+):(.*)", line.strip())
    if m and m.group(1) == "assert":
      exprs.append(m.group(2).strip())
  return exprs


def judge_sv_simulation(log):
  """Status and error of an sv-tests simulation that exited with code 0: the
  criterion of sv-tests (every printed assertion is true), except that a run
  without any assertion is reported as `unchecked` rather than `pass`."""
  exprs = assert_lines(log)
  if not exprs:
    return UNCHECKED, None
  for expr in exprs:
    if not assert_holds(expr):
      return WRONG, "assert failed: " + " ".join(expr.split())[:160]
  return PASS, None


CRASH_RE = re.compile(
    r"Assertion .* failed|PLEASE submit a bug report|Stack dump:|"
    r"UNREACHABLE executed|LLVM ERROR|Internal Error|internal fault|"
    r"Segmentation fault|core dumped", re.I)
UNSUPPORTED_RE = re.compile(
    r"\bunsupported\b|\bnot (?:yet |currently )?supported\b|"
    r"\bnot (?:yet )?implemented\b|\bunimplemented\b|failed to legalize", re.I)


def judge_rejection(rc, log, error):
  """Status of a stage of a should-fail test, given the exit code, the output
  and the first error line. Only a diagnostic counts as a correct rejection:
  not a crash, and not giving up on an unsupported construct."""
  if rc == 0:
    return FAIL
  if rc < 0 or CRASH_RE.search(log):
    return CRASH
  if UNSUPPORTED_RE.search(error):
    return UNSUPPORTED
  return PASS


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
  with open(path, errors="replace", encoding="utf-8") as f:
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

    def step(stage, cmd, timeout=tmo, simulation=False):
      """Returns True if the tool exited with 0. `simulation`: this is the
      run of a simulation, whose output decides whether it passed."""
      rc, log = run_tool(cmd, tmp, timeout, stage + ".log")
      error = san.first_error(rc, log) if rc != 0 else None
      if rc is None:
        status = TIMEOUT
      elif should_fail:
        status = judge_rejection(rc, log, error)
        if rc == 0:
          error = "accepted"
        elif status == CRASH and rc > 0:
          # Record the line that shows the crash, not an earlier diagnostic.
          error = next(
              (san.clean(l) for l in log.splitlines() if CRASH_RE.search(l)),
              error)
      elif rc != 0:
        status = FAIL
      elif simulation:
        status, error = judge_sv_simulation(log)
      else:
        status = PASS
      stages[stage] = status
      errors.pop(stage, None)
      if error:
        errors[stage] = error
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
          step("vtor_sim", [os.path.join(tmp, "vb", "Vsim")], simulation=True)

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
               [cfg.arcilator, "x.mlir", "--run", f"--jit-entry={top}_main"],
               simulation=True)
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
    with open(path, encoding="utf-8") as f:
      text = f.read()
    m = re.search(r":kind:\s*(\w+)\s+:feature:\s*(.*)", text)
    if not m or m.group(1) not in ("design", "tb"):
      raise InfraError(f"{path}: missing ':kind: design|tb  :feature: ...'")
    # A tb probe passes if it prints a line containing PASS, or, with
    # `// :expect: <line>`, exactly that line.
    expect = re.search(r"^//\s*:expect:\s*(.*\S)\s*$", text, re.M)
    if expect and m.group(1) != "tb":
      raise InfraError(f"{path}: ':expect:' is for tb probes only")
    meta = {
        "id": "probe/" + name[:-len(".sv")],
        "path": path,
        "kind": m.group(1),
        "feature": m.group(2).strip(),
        "expect": expect.group(1) if expect else None,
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
    with open(os.path.join(tmp, "dpi.c"), "w", encoding="utf-8") as f:
      f.write("int add_one(int x) { return x + 1; }\n")
    with open(os.path.join(tmp, "mem.hex"), "w", encoding="utf-8"):
      pass

    def step(stage, cmd, timeout=tmo, want_pass=False):
      rc, log = run_tool(cmd, tmp, timeout, stage + ".log")
      status, error = PASS, None
      if rc is None:
        status = TIMEOUT
      elif rc != 0:
        status = FAIL
      elif want_pass and meta["expect"]:
        if meta["expect"] not in [l.strip() for l in log.splitlines()]:
          status, error = WRONG, "expected line not printed: " + meta["expect"]
      elif want_pass and "PASS" not in log:
        status, error = WRONG, "PASS not printed"
      if rc != 0:
        error = san.first_error(rc, log)
      stages[stage] = status
      errors.pop(stage, None)
      if error:
        errors[stage] = error
      return status == PASS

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


def count(tests, stage, status=PASS):
  return sum(1 for t in tests if t["stages"].get(stage) == status)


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

    def row(ts, names, extra=None):
      """Per stage the number of passes; for the stages in `extra` also the
      number of tests with each of the given statuses, as <stage>_<status>."""
      r = {"tests": len(ts)}
      for s in names:
        r[s] = count(ts, s)
        for status in (extra or {}).get(s, []):
          r[f"{s}_{status}"] = count(ts, s, status)
      return r

    chapters = {}
    for ch in sorted({t["chapter"] for t in good}, key=chapter_key):
      chapters[ch] = row([t for t in good if t["chapter"] == ch], stages)
    sim_stages = (["vtor_sim"]
                  if have_vtor else []) + ["cv", "arc_build", "arc_sim"]
    out["sv-tests"] = {
        "files":
            len(sv),
        "uvm_excluded":
            sum(1 for t in sv if t["category"] == "uvm"),
        "chapters":
            chapters,
        "total":
            row(good, stages),
        "simulation":
            row(sim, sim_stages, {
                "vtor_sim": [UNCHECKED, WRONG],
                "arc_sim": [UNCHECKED, WRONG]
            }),
        "should_fail":
            row(bad, (["vtor_elab"] if have_vtor else []) + ["cv"], {
                "vtor_elab": [UNSUPPORTED, CRASH],
                "cv": [UNSUPPORTED, CRASH]
            }),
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
    L += [
        "Simulation tests (should-pass tests of type `simulation`). A run "
        "**passes** if it exits with code 0 and every `:assert:` line it "
        "prints is true (the criterion of sv-tests); it is **unchecked** if "
        "it exits with code 0 without printing any `:assert:` line, and has a "
        "**wrong result** if it exits with code 0 and an `:assert:` is false:",
        ""
    ]

    def sim_rows(tool, stage):
      return [[f"{tool}: passes (all asserts true)", s[stage]],
              [f"{tool}: runs, unchecked (no assert)", s[f"{stage}_unchecked"]],
              [f"{tool}: wrong result (false assert)", s[f"{stage}_wrong"]]]

    rows = [["simulation tests", s["tests"]]]
    if have_vtor:
      rows += sim_rows("Verilator", "vtor_sim")
    rows += [["circt-verilog lowers", s["cv"]],
             ["arcilator compiles", s["arc_build"]]]
    rows += sim_rows("arcilator", "arc_sim")
    table(["", "tests"], rows)

    wrong = [(tid, stage)
             for tid in sorted(tests)
             for stage in ("vtor_sim", "arc_sim")
             if tests[tid]["suite"] == "sv-tests" and
             tests[tid]["stages"].get(stage) == WRONG]
    if wrong:
      L += ["Wrong results:", ""]
      for tid, stage in wrong:
        tool = "Verilator" if stage == "vtor_sim" else "arcilator"
        err = tests[tid].get("errors", {}).get(stage, "")
        L.append(f"- `{tid[len('sv-tests/'):]}` ({tool}): {err}")
      L.append("")

    f = sv["should_fail"]
    L += [
        f"Should-fail tests: {f['tests']}. A tool **rejects** a test if it "
        "reports an error; stopping at an unsupported construct or crashing "
        "is counted separately:", ""
    ]
    cols = (["vtor_elab"] if have_vtor else []) + ["cv"]
    names = {"vtor_elab": "Verilator", "cv": "circt-verilog"}
    table([""] + [names[c] for c in cols],
          [["rejects"] + [f[c] for c in cols],
           ["unsupported construct"] + [f[c + "_unsupported"] for c in cols],
           ["crashes"] + [f[c + "_crash"] for c in cols],
           ["accepts (or timeout)"] + [
               f["tests"] - f[c] - f[c + "_unsupported"] - f[c + "_crash"]
               for c in cols
           ]])

  pr = summary.get("probes")
  if pr:
    tools = [
        k for k in ("verilator", "circt-verilog", "arcilator")
        if k in pr["total"]
    ]
    L += [
        "## Probes", "",
        "Design probes must compile; tb probes must run and print PASS (or "
        "the line the probe expects); `wrong` is a tb probe that ran without "
        "printing it.", ""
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
  """Prints the differences between two scoreboards.

  Returns (regressions, removed): the number of stages whose status became
  worse (`pass` > `unchecked` > everything else), and the number of tests and
  stages of the old scoreboard that are missing from the new one."""
  ot, nt = old["tests"], new["tests"]
  worse, better, other = [], [], []
  stages_added, stages_removed = [], []
  for tid in sorted(set(ot) & set(nt)):
    os_, ns = ot[tid]["stages"], nt[tid]["stages"]
    stages_added += [f"{tid} [{s}]" for s in sorted(set(ns) - set(os_))]
    stages_removed += [
        f"{tid} [{s}] (was {os_[s]})" for s in sorted(set(os_) - set(ns))
    ]
    for stage in sorted(set(os_) & set(ns)):
      if os_[stage] == ns[stage]:
        continue
      entry = (tid, stage, os_[stage], ns[stage],
               nt[tid].get("errors", {}).get(stage, ""))
      was, now = RANK.get(os_[stage], 0), RANK.get(ns[stage], 0)
      (worse if now < was else better if now > was else other).append(entry)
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

  section("newly failing", worse)
  section("newly passing", better)
  section("other status changes", other)
  section("tests added", added)
  section("tests removed", removed)
  section("stages added", stages_added)
  section("stages removed", stages_removed)
  return len(worse), len(removed) + len(stages_removed)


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
                       check=False,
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
                       check=False,
                       text=True)
    if p.returncode == 0:
      return p.stdout.strip()
  return "unknown"


def load(path):
  try:
    with open(path, encoding="utf-8") as f:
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
                 help="print the stages that became worse or better and the "
                 "tests and stages added or removed, relative to an older "
                 "scoreboard")
  g.add_argument("--input",
                 metavar="NEW.json",
                 help="with --compare: do not run anything, compare OLD.json "
                 "with this scoreboard")
  g.add_argument("--fail-on-regression",
                 action="store_true",
                 help="with --compare: exit with 1 if a stage is worse than "
                 "in OLD.json (pass > unchecked > anything else), or if a test "
                 "or a stage of OLD.json is missing (see --allow-removed)")
  g.add_argument("--allow-removed",
                 action="store_true",
                 help="with --fail-on-regression: tests and stages of OLD.json "
                 "that are missing from the new scoreboard are reported but "
                 "are not a failure (e.g. with --filter or --no-verilator)")
  args = p.parse_args(argv)
  if args.input and not args.compare:
    p.error("--input needs --compare")
  if args.fail_on_regression and not args.compare:
    p.error("--fail-on-regression needs --compare")
  if args.allow_removed and not args.fail_on_regression:
    p.error("--allow-removed needs --fail-on-regression")
  if args.jobs < 1:
    p.error("--jobs must be at least 1")
  return args


def run_suites(args):
  try:
    flt = re.compile(args.filter)
  except re.error as e:
    raise InfraError(f"bad --filter: {e}") from e

  cfg = argparse.Namespace(timeout=args.timeout,
                           build_timeout=args.build_timeout,
                           circt_verilog=None,
                           arcilator=None,
                           verilator=None,
                           work_dir=None,
                           sanitizer=None)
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
  with open(json_path, "w", encoding="utf-8") as f:
    json.dump(board, f, indent=1, sort_keys=True)
    f.write("\n")
  # Render from the sorted form, as a later reader of the JSON would.
  board = load(json_path)
  with open(os.path.join(args.output_dir, "scoreboard.md"),
            "w",
            encoding="utf-8") as f:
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
      regressions, removed = compare(load(args.compare), new)
      if args.fail_on_regression:
        if removed and not args.allow_removed:
          print(
              f"scoreboard: {removed} tests or stages of {args.compare} are "
              "missing (--allow-removed accepts this)",
              file=sys.stderr)
          return 1
        if regressions:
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
