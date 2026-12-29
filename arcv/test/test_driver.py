#!/usr/bin/env python3
# Part of the arcv project, under the Apache License v2.0 with LLVM Exceptions.
# SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
"""Tests of the arcv driver.

  python3 arcv/test/test_driver.py                 # everything that can run
  python3 arcv/test/test_driver.py CommandLine     # unit tests only (no tools needed)

Differential cases (class Cases): each case in `cases/` is a design and a C++
harness written against the Verilator model API.  The harness output expected
from the simulation is in `cases/<id>.expect`; it was recorded from Verilator
5.054 and is the definition of correct.  A case that arcv does not reproduce
yet is marked as an expected failure with its reason (see section 9 of
arcv/docs/compat-design.md); when it starts to pass, the run fails with
"unexpected success" and the mark has to be removed.

  ARCV_REFERENCE_VERILATOR=/path/to/verilator   also build every case with
        Verilator and check that the .expect files still match it, and compare
        waveform files signal by signal.
  ARCV_RECORD=1 (with the reference)            rewrite the .expect files.

The cases need ARCV_CIRCT_ROOT (or a `build` directory in the source tree) and
a Verilator runtime (ARCV_VERILATOR_ROOT or VERILATOR_ROOT); they are skipped
when either is missing.
"""

import importlib.machinery
import importlib.util
import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ARCV = os.path.normpath(os.path.join(HERE, "..", "driver", "arcv"))
CASES = os.path.join(HERE, "cases")
REFERENCE = os.environ.get("ARCV_REFERENCE_VERILATOR")
RECORD = os.environ.get("ARCV_RECORD") == "1"

sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader("arcv_driver", ARCV)
spec = importlib.util.spec_from_loader("arcv_driver", loader)
arcv = importlib.util.module_from_spec(spec)
loader.exec_module(arcv)


def parse(*argv):
    opts = arcv.Options()
    arcv.parse_args(list(argv), opts)
    return opts


def run_arcv(*argv, cwd=None, env=None):
    return subprocess.run([sys.executable, ARCV, *argv], capture_output=True, text=True, cwd=cwd,
                          env=env)


class CommandLine(unittest.TestCase):
    def test_single_and_double_dash(self):
        a = parse("-cc", "-Mdir", "d", "-prefix", "Vx", "-top", "t", "a.v")
        b = parse("--cc", "--Mdir", "d", "--prefix", "Vx", "--top-module", "t", "a.v")
        for o in (a, b):
            self.assertEqual((o.mode, o.mdir, o.prefix, o.top, o.vfiles), ("cc", "d", "Vx", "t", ["a.v"]))

    def test_plusargs_and_joined(self):
        o = parse("+incdir+a+b", "-Ic", "+define+X=1+Y", "-DZ=2", "-GW=8", "+libext+.v+.sv", "-y", "lib")
        self.assertEqual(o.incdirs, ["a", "b", "c"])
        self.assertEqual(o.defines, ["X=1", "Y", "Z=2"])
        self.assertEqual(o.params, ["W=8"])
        self.assertEqual(o.libexts, [".v", ".sv"])
        self.assertEqual(o.libdirs, ["lib"])

    def test_binary_implies(self):
        o = parse("--binary", "t.sv")
        self.assertTrue(o.main and o.exe and o.build and o.mode == "cc" and o.timing)

    def test_jobs(self):
        self.assertEqual(parse("-j", "4", "t.v").jobs, 4)
        o = parse("-j", "t.v")
        self.assertEqual((o.jobs, o.vfiles), (0, ["t.v"]))
        self.assertEqual(parse("--build-jobs", "3").jobs, 3)

    def test_file_kinds(self):
        o = parse("t.v", "main.cpp", "x.sv", "lib.a", "y.cc")
        self.assertEqual(o.vfiles, ["t.v", "x.sv"])
        self.assertEqual(o.cppfiles, ["main.cpp", "y.cc"])
        self.assertEqual(o.libs, ["lib.a"])

    def test_ignored(self):
        o = parse("-Wall", "-Wno-WIDTH", "-Wno-fatal", "--x-assign", "fast", "--x-initial", "0",
                  "-O3", "-Oi", "-fno-inline", "--fdedup", "-fno-dfg-peephole-foo", "--debug-check",
                  "--comp-limit-members", "10", "+librescan", "+notimingchecks", "--threads", "1",
                  "-sv", "--language", "1800-2023", "--future0", "some-option", "t.v")
        self.assertEqual((o.unsupported, o.no_effect, o.vfiles), ([], [], ["t.v"]))

    def test_no_effect_warns(self):
        o = parse("--x-assign", "unique", "--x-assign", "1",
                  "--x-initial", "unique", "--language", "1364-2005", "--default-language", "1800-2017")
        self.assertEqual(o.unsupported, [])
        self.assertEqual(len(o.no_effect), 5)
        p = run_arcv("--lint-only", "--x-assign", "unique", os.path.join(CASES, "widths.sv"))
        self.assertIn("%Warning: arcv: --x-assign unique:", p.stderr)

    def test_no_assert_drops_assertions(self):
        """--no-assert: assertion statements are left out (front end
        --drop-assertions), as with Verilator; --assert is the default."""
        for argv, expect in ((["t.v"], False), (["--no-assert", "t.v"], True),
                             (["--no-assert", "--assert", "t.v"], False)):
            o = parse(*argv)
            o.fallback_timescale = (-12, -12)
            self.assertEqual("--drop-assertions" in arcv.front_end_args(o), expect, argv)
            self.assertEqual(o.no_effect, [])

    def test_x_initial_edge_warns(self):
        o = parse("--x-initial-edge", "t.v")
        self.assertEqual(len(o.no_effect), 1)
        self.assertIn("not implemented", o.no_effect[0])

    def test_argfile_hash_is_not_a_comment(self):
        with tempfile.TemporaryDirectory() as d:
            f = os.path.join(d, "a.f")
            with open(f, "w") as fh:
                fh.write("a.v // comment\n  # b.v\nc.v # d.v\n")
            o = parse("-f", f)
        self.assertEqual(o.vfiles, ["a.v", "c.v", "#", "d.v"])

    def test_missing_parameter(self):
        with tempfile.TemporaryDirectory() as d:
            f = os.path.join(d, "t.sv")
            with open(f, "w") as fh:
                fh.write("module t #(parameter W = 4)(); // NOPE in a comment\nendmodule\n")
            self.assertEqual(arcv.missing_parameters(parse("-GW=8", "-GNOPE=3", f)), ["NOPE"])
            self.assertEqual(arcv.missing_parameters(parse("-GNOPE=3", "-y", d, f)), [])

    def test_coverage_warns(self):
        o = parse("--coverage", "--coverage-max-width", "64", "-coverage-toggle", "t.v")
        self.assertEqual(o.unsupported, [])
        self.assertEqual(o.vfiles, ["t.v"])
        self.assertEqual(len(o.no_effect), 3)
        self.assertIn("coverage is not collected", o.no_effect[0])

    def test_more_coverage_and_debug_options_warn(self):
        o = parse("--coverage-branch", "--coverage-fsm", "--coverage-per-instance",
                  "--coverage-max-bins", "1048576", "--debug", "--debugi", "0",
                  "--debugi-V3LinkDot", "9", "--dumpi-graph", "3", "--debug-emitv",
                  "--runtime-debug", "--prof-c", "--bbox-sys", "+verilog2001ext+v", "t.v")
        self.assertEqual(o.unsupported, [])
        self.assertEqual(o.vfiles, ["t.v"])
        # --runtime-debug and --prof-c are implemented (build flags), not warnings.
        self.assertEqual(len(o.no_effect), 11)
        self.assertIn("coverage is not collected", o.no_effect[3])
        self.assertIn("debugging output", o.no_effect[4])
        self.assertTrue(o.profc)
        self.assertIn("-DVL_DEBUG=1", o.cflags)

    def test_hierarchical_warns(self):
        o = parse("--hierarchical", "t.v")
        self.assertEqual((o.vfiles, o.unsupported), (["t.v"], []))
        self.assertIn("built as one model", o.no_effect[0])

    def test_build_and_language_options_ignored(self):
        o = parse("--quiet-build", "--no-debug-check", "--no-unlimited-stack",
                  "--threads-max-mtasks", "1", "+systemverilogext+v", "+1800-2017ext+sv", "t.v")
        self.assertEqual((o.vfiles, o.unsupported, o.no_effect), (["t.v"], [], []))

    def test_timing_option(self):
        self.assertIsNone(parse("t.v").timing)
        self.assertTrue(parse("--no-timing", "--timing").timing)
        self.assertFalse(parse("--timing", "--no-timing").timing)

    def test_valued_ignored_and_pvalue(self):
        o = parse("--decorations", "node", "-pvalue+W=4", "t.v")
        self.assertEqual((o.vfiles, o.params, o.unsupported), (["t.v"], ["W=4"], []))

    def test_unsupported_is_reported(self):
        o = parse("--cc", "--no-such-option", "--pins-bv", "t.v", "+nonsense+x", "--fzzz",
                  "--flatten-typo", "-Oxy", "--x-assign-typo")
        self.assertEqual(o.unsupported, ["--no-such-option", "--pins-bv", "+nonsense+x", "--fzzz",
                                         "--flatten-typo", "-Oxy", "--x-assign-typo"])
        p = run_arcv("--cc", "--no-such-option", "t.v")
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("%Error: arcv: unsupported option '--no-such-option'", p.stderr)

    def test_runtime_version_is_checked(self):
        with tempfile.TemporaryDirectory() as d:
            os.mkdir(os.path.join(d, "include"))
            open(os.path.join(d, "include", "verilated.h"), "w").close()
            with open(os.path.join(d, "include", "verilated_config.h"), "w") as f:
                f.write("#define VERILATOR_VERSION_INTEGER 5032000\n")
            env = dict(os.environ, ARCV_VERILATOR_ROOT=d)
            p = subprocess.run([sys.executable, ARCV, "--getenv", "VERILATOR_ROOT"],
                               capture_output=True, text=True, env=env)
            self.assertNotEqual(p.returncode, 0)
            self.assertIn("is version 5032000", p.stderr)
            with open(os.path.join(d, "include", "verilated_config.h"), "w") as f:
                f.write(f"#define VERILATOR_VERSION_INTEGER {arcv.RUNTIME_VERSION_INTEGER}\n")
            p = subprocess.run([sys.executable, ARCV, "--getenv", "VERILATOR_ROOT"],
                               capture_output=True, text=True, env=env)
            self.assertEqual((p.returncode, p.stdout.strip()), (0, d))

    def test_argument_file(self):
        with tempfile.TemporaryDirectory() as d:
            with open(os.path.join(d, "in.vc"), "w") as f:
                f.write("// comment\n+incdir+inc -DA=1\n# other comment\n-y lib top.v\n")
            o = parse("-f", os.path.join(d, "in.vc"))
            self.assertEqual((o.incdirs, o.defines, o.libdirs, o.vfiles), (["inc"], ["A=1"], ["lib"], ["top.v"]))
            o = parse("-F", os.path.join(d, "in.vc"))
            self.assertEqual(o.vfiles, [os.path.join(d, "top.v")])

    def test_mangle(self):
        self.assertEqual(arcv.mangle("a_b"), "a_b")
        self.assertEqual(arcv.mangle("a__b"), "a___05Fb")
        self.assertEqual(arcv.mangle("a.b"), "a__02Eb")

    def test_port_types(self):
        P = arcv.Port
        got = [(P("in", "c", n).ctype, P("in", "c", n).size) for n in (1, 8, 9, 16, 17, 32, 33, 64, 65, 70, 200)]
        self.assertEqual(got, [("CData", 1), ("CData", 1), ("SData", 2), ("SData", 2), ("IData", 4),
                               ("IData", 4), ("QData", 8), ("QData", 8), ("VlWide<3>", 12),
                               ("VlWide<3>", 12), ("VlWide<7>", 28)])
        p = P("out", "c", 17)
        p.offset = 40
        self.assertFalse(p.aliased)  # 3 bytes in the Arc state, 4 in the C++ type
        p = P("out", "c", 32)
        p.offset = 40
        self.assertTrue(p.aliased)

    def test_timescale_text(self):
        self.assertEqual(arcv.timescale_exponents("1ns/10ps"), (-9, -11))
        self.assertEqual(arcv.timescale_exponents("100us"), (-4, -4))
        self.assertEqual([arcv.exponent_text(e) for e in (-12, -11, -10, -9, 0)],
                         ["1ps", "10ps", "100ps", "1ns", "1s"])


class FrontEndText(unittest.TestCase):
    """Rewrites of the front end's input and output that need no tools."""

    def test_relaxed_slang_rules(self):
        o = parse("t.v")
        o.fallback_timescale = (-12, -12)
        args = arcv.front_end_args(o)
        self.assertIn("-Wno-ref-arg-automatic", args)
        self.assertIn("-Wno-implicit-port-type-mismatch", args)
        self.assertIn("--allow-use-before-declare", args)
        # Rules whose relaxed designs simulate differently stay errors.
        for rule in ("mixed-var-assigns", "multiple-always-assigns", "multiple-cont-assigns",
                     "bad-procedural-force", "range-select-reversed", "index-oob"):
            self.assertNotIn("-Wno-" + rule, args)

    def test_define_without_value_is_empty(self):
        o = parse("+define+A+B=2", "-DC", "t.v")
        o.fallback_timescale = (-12, -12)
        args = arcv.front_end_args(o)
        self.assertEqual([args[i + 1] for i, a in enumerate(args) if a == "-D"], ["A=", "B=2", "C="])

    def test_ports_with_locations(self):
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "m.mlir")
            with open(path, "w") as f:
                f.write('#loc2 = loc("t.sv":1:16)\nmodule {\n  hw.module @t(in %clk : !seq.clock loc(#loc2), '
                        'in %d : i8 loc("t.sv":1:30), out q : i8) {\n  }\n}\n')
            self.assertEqual(arcv.module_ports(path, "t"),
                             ("t", [("in", "clk", "!seq.clock"), ("in", "d", "i8"), ("out", "q", "i8")]))

    def test_termination_messages(self):
        """A print of Verilator's `$finish` line is inserted before each
        `sim.terminate success`, with the line from the location (aliases,
        call sites, file names as given); failure sites are returned."""
        text = "\n".join([
            '#loc1 = loc("dir/a.sv":7:5 to :12)',
            '#loc3 = loc(callsite(#loc1 at #loc4))',
            '#loc4 = loc("a.sv":20:3)',
            'module {',
            '  llhd.process {',
            '    sim.terminate success, quiet loc(#loc3)',
            '    sim.terminate failure, quiet loc("a\\22b.sv":9:1)',
            '    sim.pause quiet loc(#loc4)',
            '    sim.terminate success, quiet loc(unknown)',
            '  }',
            '}',
        ])
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "m.mlir")
            with open(path, "w") as f:
                f.write(text)
            failures = arcv.instrument_terminations(path)
            with open(path) as f:
                out = f.read().splitlines()
        self.assertEqual(failures, [('a"b.sv', 9), ("a.sv", 20)])
        self.assertEqual(out[5:7], [
            '    %arcv_finish_message_0 = sim.fmt.literal "- dir/a.sv:7: Verilog $finish\\0A"',
            '    sim.proc.print %arcv_finish_message_0'])
        self.assertIn('    %arcv_finish_message_1 = sim.fmt.literal "- :0: Verilog $finish\\0A"', out)
        self.assertEqual(sum("sim.proc.print" in line for line in out), 2)

    def test_stop_reported_by_model(self):
        """A front end that records the place of $stop/$fatal (`sim.source`)
        makes the model print Verilator's message itself; the class then only
        exits.  The place is renamed to the file as given."""
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "m.mlir")
            src = os.path.join(d, "t.sv")
            open(src, "w").close()
            with open(path, "w") as f:
                f.write("\n".join([
                    "module {",
                    "  llhd.process {",
                    f'    sim.pause quiet {{sim.source = "{os.path.relpath(src)}:8"}} loc("x.sv":8:3)',
                    "  }",
                    "}"]))
            self.assertTrue(arcv.model_reports_stop(path))
            arcv.instrument_terminations(path, [src])
            with open(path) as f:
                self.assertIn(f'sim.source = "{src}:8"', f.read())
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "m.mlir")
            with open(path, "w") as f:
                f.write('    sim.pause quiet loc("x.sv":8:3)\n')
            self.assertFalse(arcv.model_reports_stop(path))
            # An immediate assertion without an action block: arcilator prints
            # its report and the stop lines.
            with open(path, "w") as f:
                f.write('      verif.assert %5 label "" {sim.report = {place = "t.sv:3", '
                        'source = "t.sv:3"}} : i1\n')
            self.assertTrue(arcv.model_reports_stop(path))
            with open(path, "w") as f:
                f.write('      verif.assert %5 label "" : i1\n')
            self.assertFalse(arcv.model_reports_stop(path))
        ports = [arcv.Port("in", "clk", 1)]
        own = arcv.gen_source("Vt", "t", ports, "sym", "", stop_site=("t.sv", 8))
        self.assertIn('vl_stop("t.sv", 8, ', own)
        theirs = arcv.gen_source("Vt", "t", ports, "sym", "", model_reports_stop=True)
        self.assertNotIn("vl_stop(", theirs)
        self.assertIn("std::exit(1);", theirs)

    def test_llvm_headers_of_an_installed_llvm(self):
        with tempfile.TemporaryDirectory() as d:
            cmake = os.path.join(d, "llvm", "lib", "cmake", "llvm")
            os.makedirs(cmake)
            os.makedirs(os.path.join(d, "llvm", "include", "llvm", "Support"))
            with open(os.path.join(cmake, "LLVMConfig.cmake"), "w") as f:
                f.write('set(LLVM_INCLUDE_DIRS "${LLVM_INSTALL_PREFIX}/include")\n')
            os.makedirs(os.path.join(d, "circt", "bin"))
            with open(os.path.join(d, "circt", "CMakeCache.txt"), "w") as f:
                f.write(f"LLVM_DIR:PATH={cmake}\n")
            env = {k: os.environ.get(k) for k in ("ARCV_CIRCT_ROOT", "ARCV_LLVM_INCLUDE", "ARCV_ARC_LIBDIRS")}
            os.environ["ARCV_CIRCT_ROOT"] = os.path.join(d, "circt")
            for k in ("ARCV_LLVM_INCLUDE", "ARCV_ARC_LIBDIRS"):
                os.environ.pop(k, None)
            try:
                self.assertEqual(arcv.Tools().llvm_includes, [os.path.join(d, "llvm", "include")])
            finally:
                for k, v in env.items():
                    if v is None:
                        os.environ.pop(k, None)
                    else:
                        os.environ[k] = v

    def test_include_search_order(self):
        """Verilator takes an include from the -I/+incdir+/-y directories, then
        the working directory, and the including file's directory only with
        --relative-includes; the front end looks in the including file's
        directory first.  A file found differently is reported."""
        d = os.path.join(CASES, "incorder")
        top = os.path.join(d, "src", "top.sv")
        conflicts, _ = arcv.include_conflicts(parse("-I" + os.path.join(d, "inc"), top))
        self.assertEqual([(w, n, os.path.relpath(t, d), os.path.relpath(o, d)) for w, n, t, o in conflicts],
                         [(top, "cfg.vh", "inc/cfg.vh", "src/cfg.vh")])
        conflicts, _ = arcv.include_conflicts(parse("--relative-includes", "-I" + os.path.join(d, "inc"), top))
        self.assertEqual(len(conflicts), 1)
        self.assertEqual(arcv.include_conflicts(parse(top)), ([], []))
        self.assertEqual(arcv.include_conflicts(parse("-I" + os.path.join(d, "src"), top)), ([], []))

    def layout(self, files):
        d = tempfile.mkdtemp(prefix="arcv-inc-")
        self.addCleanup(shutil.rmtree, d, True)
        for name, text in files.items():
            os.makedirs(os.path.join(d, os.path.dirname(name)), exist_ok=True)
            with open(os.path.join(d, name), "w") as f:
                f.write(text)
        old = os.getcwd()
        os.chdir(d)
        self.addCleanup(os.chdir, old)
        return d

    def test_include_working_directory_after_include_dirs(self):
        inc = '`include "cfg.vh"\nmodule top; endmodule\n'
        # Top file in the working directory, ./cfg.vh and inc/cfg.vh differ:
        # Verilator reads inc/cfg.vh, the front end ./cfg.vh.
        self.layout({"top.sv": inc, "cfg.vh": "1", "inc/cfg.vh": "2"})
        conflicts, _ = arcv.include_conflicts(parse("-Iinc", "top.sv"))
        self.assertEqual([(t, o) for _, _, t, o in conflicts], [("inc/cfg.vh", "cfg.vh")])
        # cfg.vh only in the working directory: both read it.
        self.layout({"top.sv": inc, "cfg.vh": "1"})
        self.assertEqual(arcv.include_conflicts(parse("top.sv")), ([], []))
        # Top in src/ without a cfg.vh there: both read inc/cfg.vh, not ./cfg.vh.
        self.layout({"src/top.sv": inc, "cfg.vh": "3", "inc/cfg.vh": "2"})
        self.assertEqual(arcv.include_conflicts(parse("-Iinc", "src/top.sv")), ([], []))
        # -y directories are include directories for Verilator, not for the front end.
        self.layout({"src/top.sv": inc, "src/cfg.vh": "1", "lib/cfg.vh": "2"})
        conflicts, _ = arcv.include_conflicts(parse("-y", "lib", "src/top.sv"))
        self.assertEqual([(t, o) for _, _, t, o in conflicts], [("lib/cfg.vh", "src/cfg.vh")])
        # Verilator also tries the name with .v/.sv/+libext+ extensions.
        self.layout({"src/top.sv": '`include "cfg"\nmodule top; endmodule\n', "src/cfg": "1",
                     "inc/cfg.v": "2"})
        conflicts, _ = arcv.include_conflicts(parse("-Iinc", "src/top.sv"))
        self.assertEqual([(t, o) for _, _, t, o in conflicts], [("inc/cfg.v", "src/cfg")])

    def test_include_named_by_macro(self):
        files = {"src/cfg.vh": "1", "inc/cfg.vh": "2"}
        self.layout(dict(files, **{"src/top.sv": '`define CFGFILE "cfg.vh"\n`include `CFGFILE\n'}))
        conflicts, unresolved = arcv.include_conflicts(parse("-Iinc", "src/top.sv"))
        self.assertEqual(([(t, o) for _, _, t, o in conflicts], unresolved), ([("inc/cfg.vh", "src/cfg.vh")], []))
        self.layout(dict(files, **{"src/top.sv": "`include `CFGFILE\n"}))
        conflicts, _ = arcv.include_conflicts(parse("-Iinc", '+define+CFGFILE="cfg.vh"', "src/top.sv"))
        self.assertEqual(len(conflicts), 1)
        conflicts, unresolved = arcv.include_conflicts(parse("-Iinc", "src/top.sv"))
        self.assertEqual((conflicts, unresolved), ([], [("src/top.sv", "CFGFILE")]))

    def test_include_under_conditions(self):
        """The macro naming an include is taken from the active branch of
        `ifdef; includes in inactive branches are not checked."""
        top = ('`ifdef USE_A\n`define CFG "cfg.vh"\n`else\n`define CFG "other.vh"\n`endif\n'
               "`include `CFG\nmodule top; endmodule\n")
        self.layout({"src/top.sv": top, "src/cfg.vh": "1", "inc/cfg.vh": "2", "src/other.vh": "3"})
        conflicts, unresolved = arcv.include_conflicts(parse("-Iinc", "+define+USE_A", "src/top.sv"))
        self.assertEqual(([(n, t, o) for _, n, t, o in conflicts], unresolved),
                         ([("cfg.vh", "inc/cfg.vh", "src/cfg.vh")], []))
        self.assertEqual(arcv.include_conflicts(parse("-Iinc", "src/top.sv")), ([], []))
        # An include inside an inactive branch is not a conflict.
        self.layout({"src/top.sv": '`ifdef NEVER\n`include "cfg.vh"\n`endif\nmodule top; endmodule\n',
                     "src/cfg.vh": "1", "inc/cfg.vh": "2"})
        self.assertEqual(arcv.include_conflicts(parse("-Iinc", "src/top.sv")), ([], []))
        # `undef, `ifndef and `elsif.
        self.layout({"src/top.sv": '`define A\n`undef A\n`ifndef A\n`define CFG "x.vh"\n`elsif B\n'
                     '`define CFG "cfg.vh"\n`endif\n`include `CFG\n', "src/x.vh": "1", "inc/x.vh": "2"})
        conflicts, _ = arcv.include_conflicts(parse("-Iinc", "src/top.sv"))
        self.assertEqual([n for _, n, _, _ in conflicts], ["x.vh"])

    def test_include_hard_link_is_not_a_conflict(self):
        d = self.layout({"src/top.sv": '`include "cfg.vh"\n', "src/cfg.vh": "1"})
        os.makedirs("inc")
        os.link("src/cfg.vh", "inc/cfg.vh")
        self.assertEqual(arcv.include_conflicts(parse("-Iinc", "src/top.sv")), ([], []))

    def test_names_for_cxx_and_mlir(self):
        self.assertEqual(arcv.cxx_string('a"b\\c?\n'), '"a\\042b\\134c\\077\\012"')
        self.assertEqual(arcv.mlir_string('x"\n'), '"x\\22\\0A"')
        self.assertEqual(arcv.mlir_unescape("a\\22b\\0A"), 'a"b\n')


class TimescaleScan(unittest.TestCase):
    """Time scale of a design from its sources (rules measured on Verilator 5.054)."""

    def scale(self, files, *argv):
        with tempfile.TemporaryDirectory() as d:
            paths = []
            for name, text in files.items():
                paths.append(os.path.join(d, name))
                with open(paths[-1], "w") as f:
                    f.write(text)
            opts = parse(*argv, "-I" + d, *[p for p in paths if p.endswith(".sv")])
            return arcv.design_timescale(opts)

    def test_default(self):
        self.assertEqual(self.scale({"a.sv": "module top; endmodule\n"}), (-12, -12, (-12, -12)))
        self.assertEqual(self.scale({"a.sv": "module top; endmodule\n"}, "--timescale", "1us/10ns"),
                         (-6, -8, (-6, -8)))

    def test_directive_wins_over_option(self):
        src = {"a.sv": "`timescale 1ns/1ns\nmodule top; endmodule\n"}
        self.assertEqual(self.scale(src)[:2], (-9, -9))
        self.assertEqual(self.scale(src, "--timescale", "1us/1us")[:2], (-9, -9))

    def test_module_without_scale(self):
        first = {"a.sv": "module sub; endmodule\n`timescale 1ns/1ns\nmodule top; sub u(); endmodule\n"}
        self.assertEqual(self.scale(first), (-9, -9, (-9, -9)))
        self.assertEqual(self.scale(first, "--timescale", "1us/1us"), (-6, -9, (-6, -6)))
        later = {"a.sv": "module top; sub u(); endmodule\n`timescale 1ns/10ps\nmodule sub; endmodule\n"}
        self.assertEqual(self.scale(later), (-9, -11, (-9, -11)))

    def test_first_module_gives_unit_finest_precision(self):
        src = {"a.sv": "`timescale 1us/1ns\nmodule sub; endmodule\n"
                       "`timescale 1ns/100ps\nmodule top; sub u(); endmodule\n"}
        self.assertEqual(self.scale(src)[:2], (-6, -10))

    def test_timeunit_declarations(self):
        src = {"a.sv": "module top; timeunit 10ns; timeprecision 100ps; endmodule\n"}
        self.assertEqual(self.scale(src)[:2], (-8, -10))
        src = {"a.sv": "module top; timeunit 1ns / 1ps; endmodule\n"}
        self.assertEqual(self.scale(src)[:2], (-9, -12))

    def test_include_conditionals_comments(self):
        src = {
            "ts.vh": "`timescale 1us/100ns\n",
            "a.sv": '`include "ts.vh"\n`ifdef NEVER\n`timescale 1s/1s\n`endif\n'
                    "// `timescale 1fs/1fs\n/* module ghost; endmodule */\n"
                    'module top; initial $display("`timescale 1s/1s module x"); endmodule\n',
        }
        self.assertEqual(self.scale(src)[:2], (-6, -7))
        self.assertEqual(self.scale(src, "-DNEVER")[:2], (0, 0))


def have_tools():
    import contextlib
    import io
    try:
        with contextlib.redirect_stderr(io.StringIO()):
            t = arcv.Tools()
            t.verilator_root()
            for name in ("circt-verilog", "arcilator", "opt", "llc"):
                t.tool(name)
            return True
    except SystemExit:
        return False


def vcd_changes(path):
    """Map hierarchical signal name -> list of (time, value) changes."""
    scope, names, vals, t, hdr = [], {}, {}, 0, True
    with open(path, errors="replace") as f:
        for line in f:
            line = line.strip()
            if hdr:
                m = re.match(r"\$scope \S+ (\S+) \$end", line)
                if m:
                    scope.append(m.group(1))
                elif line.startswith("$upscope"):
                    scope.pop()
                elif line.startswith("$enddefinitions"):
                    hdr = False
                else:
                    m = re.match(r"\$var \S+ \d+ (\S+) (\S+)", line)
                    if m:
                        names.setdefault(m.group(1), []).append(".".join(scope + [m.group(2)]))
                continue
            if not line or line[0] == "$":
                continue
            if line[0] == "#":
                t = int(line[1:])
                continue
            v, code = line[1:].split() if line[0] in "bB" else (line[0], line[1:])
            seq = vals.setdefault(code, [])
            v = v.lstrip("0") or "0"
            if not seq or seq[-1][1] != v:
                seq.append((t, v))
    return {n: vals.get(code, []) for code, ns in names.items() for n in ns}


def vcd_timescale(path):
    with open(path, errors="replace") as f:
        m = re.search(r"\$timescale\s+(\S+)\s+\$end", f.read(4096))
    return m.group(1) if m else None


# Reasons for expected failures: differences from Verilator that are not in the
# driver.  Each is described, with its case, in compat-design.md section 9.
OUTPUT = "%0t, and %x and %o after a %-5d, are padded differently"
XVALUES = "operations whose result is X (division by zero, out-of-range selects) give other values"
FINAL_FIRST = "final() before any eval(): the final block sees values set by initial blocks"


class Case:
    def __init__(self, ident, design, top, flags=(), args=(), xfail=None, lines=None, vcd=False,
                 harness=None):
        self.ident = ident  # name of the test and of cases/<ident>.expect
        self.design = design  # cases/<design>.sv and, unless given, cases/<design>.cpp
        self.harness = harness or (design.split("_")[0] if design.startswith("timescale") else design)
        self.top = top
        self.flags = tuple(flags)
        self.args = tuple(args)  # after the waveform file name, which is argv[1]
        self.xfail = xfail
        self.lines = lines  # slice of output lines to compare (default: all)
        self.vcd = vcd  # the harness writes a waveform file


ALL_CASES = [
    # The fixture of the build and trace tests.
    Case("counter", "counter", "counter"),
    Case("counter_final", "counter", "counter", lines=slice(-2, None)),
    Case("counter_trace", "counter", "counter", flags=["--trace"], lines=slice(-2, None), vcd=True),
    # Build options that do not change the simulation.
    Case("counter_profc", "counter", "counter", flags=["--prof-c"]),
    Case("counter_runtime_debug", "counter", "counter", flags=["--runtime-debug"]),
    Case("counter_compiler_include", "counter", "counter",
         flags=["--compiler-include", os.path.join(CASES, "compiler_include.h")]),
    # Ports of 1 to 200 bits, signed, offset and big-endian ranges.
    Case("widths", "widths", "w"),
    # Two clocks, divided clock, clock as data, latch, resets, initial values.
    Case("clocks", "clocks", "c", args=["0"]),
    Case("clocks_steady", "clocks", "c", args=["0"], lines=slice(6, None)),
    Case("clocks_high", "clocks", "c", args=["1"]),
    # Asynchronous resets written by the harness between evaluations.
    Case("async_reset", "async_reset", "ar"),
    Case("first_eval_low", "first_eval", "n"),
    Case("first_eval_high", "first_eval", "n", args=["1"]),
    Case("display_edge", "display_edge", "p"),
    Case("formats", "formats", "f", xfail=OUTPUT),
    Case("errors", "errors", "e"),
    Case("xvalues", "xvalues", "x", xfail=XVALUES),
    # $finish, $stop, $fatal: messages, gotFinish(), exit status, evaluation
    # after $finish, final blocks, a $stop after $finish (ignored).
    Case("finish", "finish", "t", args=["0"]),
    Case("finish_stop", "finish", "t", args=["1"]),
    Case("stop", "stop", "s", args=["0"]),
    Case("fatal", "fatal", "s", args=["0"], harness="stop"),
    # Inputs set before the first eval() are seen by initial blocks.
    Case("initial_inputs", "initial_inputs", "ii"),
    # $finish in an include file found through an absolute -I.
    Case("finish_include", "finish_include", "t", args=["0"], harness="finish",
         flags=["-I" + os.path.join(CASES, "inc")]),
    # eventsPending() is false after $finish.
    Case("finish_events", "finish_events", "fe", flags=["--timing"]),
    # final(): never evaluated; and with time and inputs changed after the last eval().
    Case("final_only", "final_only", "fo", args=["0"]),
    Case("final_late", "final_only", "fo", args=["1"]),
    # final() before the first eval(), then eval() and final(): runs and
    # matches from the eval() on; the first final block sees the initial
    # value of a variable set in an initial block (row 15 of 9.1).
    Case("final_first", "final_first", "ff", lines=slice(2, None)),
    Case("final_first_all", "final_first", "ff", xfail=FINAL_FIRST),
    # slang rule checks Verilator does not enforce, relaxed by the driver.
    Case("slang_ref_arg", "slang_ref_arg", "ra"),
    Case("slang_port_type", "slang_port_type", "pt"),
    # --no-assert leaves out assertion statements, as Verilator does.
    Case("noassert", "noassert", "na", flags=["--no-assert"]),
    # $test$plusargs / $value$plusargs, without and with plusargs.
    Case("plusargs_none", "plusargs", "pa"),
    Case("plusargs", "plusargs", "pa", args=[
        "+FOO", "+BAR", "+W=0123456789abcdef_fedcba9876543210ff", "+DW=-5", "+D=3",
        "+D=9", "+B=1x01", "+S=hello_world", "+Q=12abc", "+R=2.25", "+E=3e2"]),
    Case("plusargs_widths_none", "plusargs_widths", "pw"),
    Case("plusargs_widths", "plusargs_widths", "pw", args=[
        "+A=123456789abcdef0fedcba9876543210ff", "+S=-5", "+BIG=18446744073709551617"]),
    # %m names the instance from the model's constructor name.
    Case("hier_name", "hier_name", "hn", args=["0"]),
    Case("hier_name_dut", "hier_name", "hn", args=["1"]),
    Case("hier_name_bytes", "hier_name_bytes", "hb", args=["0"]),
    Case("hier_name_bytes_dut", "hier_name_bytes", "hb", args=["1"]),
    Case("hier_name_bytes_empty", "hier_name_bytes", "hb", args=["2"]),
    # make_hello_c's shape: an initial block that finishes, eval() until gotFinish().
    Case("hello", "hello", "top"),
    # Delays driven through eventsPending() / nextTimeSlot().
    Case("delays", "delays", "d", flags=["--timing"]),
    # Waveforms: one instance, two instances in one file, file opened late.
    Case("trace", "trace", "tr", flags=["--trace"], args=["0"], vcd=True),
    Case("trace_two", "trace", "tr", flags=["--trace"], args=["1"], vcd=True),
    Case("trace_late", "trace", "tr", flags=["--trace"], args=["2"], vcd=True),
    # Time scale from the sources (see TimescaleScan for the rules).
    Case("timescale_3", "timescale_3", "top", flags=["--timescale", "1us/1us"]),
    Case("timescale_4", "timescale_4", "top"),
    Case("timescale_6", "timescale_6", "top"),
    Case("timescale_7", "timescale_7", "top"),
]


@unittest.skipUnless(have_tools(), "CIRCT tools or Verilator runtime not found")
class Cases(unittest.TestCase):
    """Generated: one test per entry of ALL_CASES (see the end of the file)."""

    @classmethod
    def setUpClass(cls):
        cls.dir = tempfile.mkdtemp(prefix="arcv-test-")
        cls.built = {}

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.dir, True)

    def build(self, tool, case):
        """Build the case once per tool and flag set; return the executable."""
        key = (tool, case.design, case.flags)
        if key not in self.built:
            mdir = os.path.join(self.dir, f"{len(self.built)}")
            cmd = [tool, "--cc", "--exe", "--build", "-j", "2", "-Wno-fatal", "--top-module", case.top,
                   "--Mdir", mdir, "-o", "sim", *case.flags, os.path.join(CASES, case.design + ".sv"),
                   os.path.join(CASES, case.harness + ".cpp")]
            env = dict(os.environ)
            if tool != ARCV:
                env.pop("VERILATOR_ROOT", None)
            p = subprocess.run(cmd, capture_output=True, text=True, env=env)
            self.built[key] = (os.path.join(mdir, "sim"), p)
        exe, p = self.built[key]
        self.assertEqual(p.returncode, 0, f"build failed:\n{(p.stdout + p.stderr)[-3000:]}")
        return exe

    def simulate(self, exe, case, tag):
        vcd = os.path.join(self.dir, f"{case.ident}.{tag}.vcd")
        p = subprocess.run([exe, vcd, *case.args], capture_output=True, text=True, timeout=60,
                           cwd=self.dir)
        # Messages name source files as they were given to the tool; drop the
        # directory so that the expected output does not depend on the machine.
        out = p.stdout
        for prefix in {CASES, os.path.realpath(CASES)}:
            out = out.replace(prefix + os.sep, "")
        return out + f"exit={p.returncode}\n", vcd

    def check(self, case):
        expect_path = os.path.join(CASES, case.ident + ".expect")
        ref_vcd = None
        if REFERENCE:
            ref, ref_vcd = self.simulate(self.build(REFERENCE, case), case, "ref")
            if RECORD:
                with open(expect_path, "w") as f:
                    f.write(ref)
        with open(expect_path) as f:
            expect = f.read()
        if REFERENCE:
            self.assertEqual(ref, expect, f"{case.ident}.expect is not what the reference prints")
        got, vcd = self.simulate(self.build(ARCV, case), case, "arcv")
        part = case.lines or slice(None)
        self.assertEqual(got.splitlines()[part], expect.splitlines()[part])
        if case.vcd:
            mine = vcd_changes(vcd)
            self.assertGreater(len(mine), 5)
            if ref_vcd:
                theirs = vcd_changes(ref_vcd)
                common = sorted(set(mine) & set(theirs))
                self.assertGreaterEqual(len(common), 15)
                for name in common:
                    self.assertEqual(mine[name], theirs[name], name)
                self.assertEqual(vcd_timescale(vcd), vcd_timescale(ref_vcd))


def _case_test(case):
    def test(self):
        self.check(case)
    test.__doc__ = f"{case.ident}" + (f" (expected failure: {case.xfail})" if case.xfail else "")
    return unittest.expectedFailure(test) if case.xfail else test


for _case in ALL_CASES:
    setattr(Cases, "test_" + _case.ident, _case_test(_case))


@unittest.skipUnless(have_tools(), "CIRCT tools or Verilator runtime not found")
class Flow(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="arcv-test-")
        self.addCleanup(shutil.rmtree, self.dir, True)

    def test_make_interface(self):
        """--cc without --build, then `make -C <Mdir> -f V<top>.mk` as with Verilator."""
        mdir = os.path.join(self.dir, "m")
        p = run_arcv("--cc", "--exe", "--top-module", "counter", "--Mdir", mdir,
                     os.path.join(CASES, "counter.sv"), os.path.join(CASES, "counter.cpp"))
        self.assertEqual(p.returncode, 0, p.stderr)
        for f in ("Vcounter.h", "Vcounter.cpp", "Vcounter.mk", "Vcounter_classes.mk", "Vcounter___024root.h"):
            self.assertTrue(os.path.isfile(os.path.join(mdir, f)), f)
        p = subprocess.run(["make", "-C", mdir, "-f", "Vcounter.mk", "-j2"], capture_output=True, text=True)
        self.assertEqual(p.returncode, 0, p.stderr[-4000:])
        out = subprocess.run([os.path.join(mdir, "Vcounter")], capture_output=True, text=True).stdout
        with open(os.path.join(CASES, "counter.expect")) as f:
            self.assertEqual(out.splitlines()[-1], f.read().splitlines()[-2])

    def test_binary(self):
        """--binary: the generated main runs to $finish (or to the last event) and
        prints the runtime's summary; output recorded from Verilator 5.054."""
        expect = {
            "hello": ["Hello from the design", "- hello.sv:5: Verilog $finish",
                      "- S i m u l a t i o n   R e p o r t: Verilator 5.054 2026-11-01",
                      "- Verilator: $finish at 0s; walltime"],
            "delays": ["- S i m u l a t i o n   R e p o r t: Verilator 5.054 2026-11-01",
                       "- Verilator: end at 45ns; walltime"],
        }
        for design, top in (("hello", "top"), ("delays", "d")):
            mdir = os.path.join(self.dir, design)
            p = run_arcv("--binary", "-j", "2", "--top-module", top, "--Mdir", mdir, "--prefix", "Vb",
                         os.path.join(CASES, design + ".sv"))
            self.assertEqual(p.returncode, 0, p.stderr[-4000:])
            r = subprocess.run([os.path.join(mdir, "Vb")], capture_output=True, text=True, timeout=60)
            self.assertEqual(r.returncode, 0)
            out = r.stdout.replace(CASES + os.sep, "").splitlines()
            out = [re.sub(r"; walltime.*", "; walltime", line) for line in out]
            self.assertEqual(out[:len(expect[design])], expect[design])

    def test_build_options_in_makefiles(self):
        """--prof-c, --runtime-debug and --compiler-include reach the build as with Verilator."""
        mdir = os.path.join(self.dir, "m")
        hdr = os.path.join(CASES, "compiler_include.h")
        p = run_arcv("--cc", "--exe", "--prof-c", "--runtime-debug", "--compiler-include", hdr,
                     "--top-module", "counter", "--Mdir", mdir, os.path.join(CASES, "counter.sv"),
                     os.path.join(CASES, "counter.cpp"))
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertNotIn("%Warning", p.stderr)
        with open(os.path.join(mdir, "Vcounter_classes.mk")) as f:
            self.assertIn("VM_PROFC = 1", f.read())
        with open(os.path.join(mdir, "Vcounter.mk")) as f:
            mk = f.read()
        self.assertIn("-DVL_DEBUG=1", mk)
        self.assertIn("-fsanitize=address,undefined", mk)
        self.assertIn("$(VK_PCH_I_FAST)", mk)
        with open(os.path.join(mdir, "Vcounter__pch.h")) as f:
            self.assertIn(f'#include "{hdr}"', f.read())

    def test_generate_key(self):
        p = run_arcv("--generate-key")
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertRegex(p.stdout, r"^VL-KEY-[A-Za-z0-9+/]{86}==\n$")

    def test_zero_delay(self):
        """`#0` wakes the process again in the same time step, as with Verilator 5.054
        (output recorded from it, with and without --sched-zero-delay)."""
        expect = ["x=2 t=0", "i=5 t=0", "one t=1", "end t=3",
                  "- zero_delay.sv:13: Verilog $finish"]
        for i, flags in enumerate(([], ["--sched-zero-delay"])):
            mdir = os.path.join(self.dir, f"z{i}")
            p = run_arcv("--binary", "-j", "2", "--Mdir", mdir, *flags,
                         os.path.join(CASES, "zero_delay.sv"))
            self.assertEqual(p.returncode, 0, p.stderr[-4000:])
            r = subprocess.run([os.path.join(mdir, "Vzero_delay")], capture_output=True, text=True,
                               timeout=60)
            self.assertEqual(r.returncode, 0)
            out = r.stdout.replace(CASES + os.sep, "").splitlines()
            self.assertEqual(out[:len(expect)], expect)
        # Two processes: one reads what the other writes between `#0` steps.
        mdir = os.path.join(self.dir, "two")
        p = run_arcv("--binary", "-j", "2", "--Mdir", mdir, os.path.join(CASES, "zero_delay_two.sv"))
        self.assertEqual(p.returncode, 0, p.stderr[-4000:])
        r = subprocess.run([os.path.join(mdir, "Vzero_delay_two")], capture_output=True, text=True,
                           timeout=60)
        self.assertEqual(r.stdout.splitlines()[:2], ["b=12334 a=4 t=0", "a=4"])

    def test_zero_delay_forever(self):
        """A time step that never ends stops with Verilator's error once the number of `#0`
        passes reaches --converge-limit; the model's own output comes first (output and
        exit status recorded from Verilator 5.054)."""
        for flags, limit in (([], 10000), (["--converge-limit", "50"], 50)):
            mdir = os.path.join(self.dir, f"f{limit}")
            p = run_arcv("--binary", "-j", "2", "--Mdir", mdir, *flags,
                         os.path.join(CASES, "zero_delay_forever.sv"))
            self.assertEqual(p.returncode, 0, p.stderr[-4000:])
            r = subprocess.run([os.path.join(mdir, "Vzero_delay_forever")], capture_output=True,
                               text=True, timeout=60)
            self.assertEqual(r.returncode, 1)
            self.assertEqual((r.stdout + r.stderr).splitlines(),
                             ["start",
                              "%Error-DIDNOTCONVERGE: Inactive region did not converge after "
                              f"'--converge-limit' of {limit} tries", "Aborting..."])
        # Exactly the limit: three `#0` passes with --converge-limit 3 already fail.
        mdir = os.path.join(self.dir, "f3")
        p = run_arcv("--binary", "-j", "2", "--Mdir", mdir, "--converge-limit", "3",
                     os.path.join(CASES, "zero_delay_three.sv"))
        self.assertEqual(p.returncode, 0, p.stderr[-4000:])
        r = subprocess.run([os.path.join(mdir, "Vzero_delay_three")], capture_output=True,
                           text=True, timeout=60)
        self.assertEqual(r.returncode, 1)
        self.assertEqual((r.stdout + r.stderr).splitlines(),
                         ["three",
                          "%Error-DIDNOTCONVERGE: Inactive region did not converge after "
                          "'--converge-limit' of 3 tries", "Aborting..."])
        # A limit below 2 is refused: Verilator then stops in other regions as well.
        p = run_arcv("--binary", "--Mdir", os.path.join(self.dir, "f1"), "--converge-limit", "1",
                     os.path.join(CASES, "zero_delay_three.sv"))
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("unsupported: --converge-limit 1", p.stderr)

    def test_delays_need_timing(self):
        """Delays without --timing are an error, not a silently different simulation."""
        src = os.path.join(CASES, "delays.sv")
        p = run_arcv("--cc", "--no-timing", "--top-module", "d", "--Mdir", os.path.join(self.dir, "a"), src)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("%Error: arcv: unsupported: --no-timing with a design that has delays", p.stderr)
        p = run_arcv("--cc", "--top-module", "d", "--Mdir", os.path.join(self.dir, "b"), src)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("%Error: arcv: the design has delays: use --timing", p.stderr)
        p = run_arcv("--cc", "--no-timing", "--top-module", "w", "--Mdir", os.path.join(self.dir, "c"),
                     os.path.join(CASES, "widths.sv"))
        self.assertEqual(p.returncode, 0, p.stderr)


def have_circt_tools():
    import contextlib
    import io
    try:
        with contextlib.redirect_stderr(io.StringIO()):
            t = arcv.Tools()
            for name in ("circt-verilog", "arcilator", "opt", "llc"):
                t.tool(name)
            return bool(t.llvm_includes)
    except SystemExit:
        return False


@unittest.skipUnless(have_circt_tools(), "CIRCT tools not found")
class Generation(unittest.TestCase):
    """Model generation (--cc, no C++ build) with the CIRCT tools only: runs
    circt-verilog, the driver's rewrites, arcilator, opt, llc and the output
    helper's compile.  A stand-in runtime root holds only the version header,
    so this runs where no Verilator is installed (CI)."""

    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="arcv-test-")
        self.addCleanup(shutil.rmtree, self.dir, True)
        root = os.path.join(self.dir, "runtime")
        os.makedirs(os.path.join(root, "include"))
        with open(os.path.join(root, "include", "verilated_config.h"), "w") as f:
            f.write(f"#define VERILATOR_VERSION_INTEGER {arcv.RUNTIME_VERSION_INTEGER}\n")
        open(os.path.join(root, "include", "verilated.h"), "w").close()
        self.env = dict(os.environ, ARCV_VERILATOR_ROOT=root)

    def src(self, name, text):
        path = os.path.join(self.dir, name)
        with open(path, "w") as f:
            f.write(text)
        return path

    def test_generated_files(self):
        mdir = os.path.join(self.dir, "m")
        p = run_arcv("--cc", "--top-module", "t", "--Mdir", mdir, os.path.join(CASES, "finish.sv"),
                     env=self.env)
        self.assertEqual(p.returncode, 0, p.stderr[-3000:])
        for f in ("Vt.h", "Vt.cpp", "Vt.mk", "Vt_classes.mk", "Vt___024root.h", "Vt__arc.o",
                  "Vt__arcvio.o", "Vt__arcv.log", "Vt__arcv_model.mlir"):
            self.assertTrue(os.path.isfile(os.path.join(mdir, f)), f)
        with open(os.path.join(mdir, "Vt__arcv_model.mlir")) as f:
            self.assertIn('"- ' + os.path.join(CASES, "finish.sv") + ':11: Verilog $finish\\0A"',
                          f.read())
        with open(os.path.join(mdir, "Vt.cpp")) as f:
            cpp = f.read()
        self.assertIn("if (contextp()->gotFinish()) return false;", cpp)
        # The model prints Verilator's stop lines itself (`model_reports_stop`):
        # the driver only exits with status 1 after a failure.
        self.assertNotIn("vl_stop(", cpp)
        self.assertIn("std::exit(1);", cpp)

    def test_parallel_models_in_one_mdir(self):
        """Two models generated at once into one make directory keep their own
        intermediate files (all are named after the prefix)."""
        one = self.src("one.sv", "module top(input [7:0] a, output [7:0] y); assign y = a + 8'd1; endmodule\n")
        two = self.src("two.sv", "module top(input [7:0] a, output [7:0] y); assign y = a ^ 8'h5a; endmodule\n")
        mdir = os.path.join(self.dir, "m")
        for _ in range(3):
            procs = [subprocess.Popen([sys.executable, ARCV, "--cc", "--prefix", pre, "--Mdir", mdir, src],
                                      stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=self.env)
                     for pre, src in (("Vone", one), ("Vtwo", two))]
            for pr in procs:
                _, err = pr.communicate(timeout=300)
                self.assertEqual(pr.returncode, 0, err[-2000:])
            with open(os.path.join(mdir, "Vone__arcv_model.mlir")) as f:
                text = f.read()
                self.assertIn("comb.add", text)
                self.assertNotIn("comb.xor", text)
            with open(os.path.join(mdir, "Vtwo__arcv_model.mlir")) as f:
                text = f.read()
                self.assertIn("comb.xor", text)
                self.assertNotIn("comb.add", text)

    def test_missing_parameter_is_an_error(self):
        p = run_arcv("--cc", "-GNOPE=3", "--top-module", "w", "--Mdir", os.path.join(self.dir, "m"),
                     os.path.join(CASES, "widths.sv"), env=self.env)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("parameters from the command line were not found in the design: NOPE", p.stderr)

    def test_include_order_conflict_is_an_error(self):
        d = os.path.join(CASES, "incorder")
        p = run_arcv("--cc", "-I" + os.path.join(d, "inc"), "--Mdir", os.path.join(self.dir, "m"),
                     os.path.join(d, "src", "top.sv"), env=self.env)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn('`include "cfg.vh": Verilator reads', p.stderr)

    def test_async_reset_option_warns(self):
        env = dict(self.env, ARCV_ARCILATOR_ARGS="--async-resets-as-sync")
        p = run_arcv("--cc", "--top-module", "w", "--Mdir", os.path.join(self.dir, "m"),
                     os.path.join(CASES, "widths.sv"), env=env)
        self.assertEqual(p.returncode, 0, p.stderr[-2000:])
        self.assertIn("%Warning: arcv: ARCV_ARCILATOR_ARGS=--async-resets-as-sync", p.stderr)


if __name__ == "__main__":
    unittest.main()
