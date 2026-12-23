#!/usr/bin/env python3
"""Generate a random SystemVerilog module built around case statements.

usage: gen.py <seed> [--ff [--no-reset]] [--full-case] [--latch-reads] [--z-items]
              [--name NAME]

The module has a 6-bit input `in`, an output `out` that concatenates its
variables, and for --ff a clock and a synchronous reset. Its body is a random mix of `unique`,
`unique0`, `priority` and plain `case`/`casez`/`casex` statements, nested in
each other and in `if`/`else`, with whole and partial assignments, reads of the
assigned variables inside and after the statements, function calls, and an
optional block of default assignments. It is meant for differential runs of
two lowerings or two simulators (see run.py), not as a test of one construct.

A combinational body reads a variable only where an earlier statement of the
same block has assigned all of it on every path (a default assignment, or a
statement that assigns it on every path): a read before the block's own write
makes the block a latch, whose value depends on the simulator's scheduling
(IEEE 1800-2017 9.2.2.2.1; Verilator warns ALWCOMBORDER and gives either the
old or the new value). `--latch-reads` restores the old, looser reads (for
runs of the two lowerings without a reference simulator). Case items have no Z
bits unless `--z-items` is given: Verilator rejects them, so such modules
cannot be compared with it.
"""
import argparse
import random

VARS = {"a": 4, "b": 4, "c": 8, "t": 4, "s": 4}  # name -> width
FIELDS = {"s": [("x", 2), ("y", 2)]}


class Gen:

  def __init__(self,
               seed,
               ff,
               name,
               full_case=False,
               reset=True,
               latch_reads=False,
               z_items=False):
    self.r = random.Random(seed)
    # Combinational bodies only read variables in `defined` (see the module
    # docstring); clocked bodies may read anything (registers hold state).
    self.strict = not ff and not latch_reads
    self.z_items = z_items
    self.ff = ff
    self.name = name
    self.funcs = []
    self.tasks = []  # void functions with an output argument
    # In a clocked block some variables are registers (non-blocking only).
    self.regs = set(self.r.sample(sorted(VARS), self.r.randint(
        1, 3))) if ff else set()
    self.in_func = False
    self.full_case = full_case
    self.reset = reset
    # Variables with a default assignment; most reads use these, since a
    # combinational read of a variable that is assigned later is a loop.
    self.defined = []
    self.free_reads = ff
    self.candidates = []
    # Module-level `localparam`s that non-literal items refer to.
    self.params = []

  # --- expressions -------------------------------------------------------
  def in_slice(self, w):
    lo = self.r.randint(0, 6 - w)
    return f"in[{lo + w - 1}:{lo}]" if w > 1 else f"in[{lo}]"

  def var_ref(self, w=None):
    pool = sorted(VARS)
    if self.defined and not self.free_reads and (self.r.random() < 0.85 or
                                                 self.strict):
      pool = self.defined
    v = self.r.choice(pool)
    k = self.r.random()
    if v in FIELDS and k < 0.5:
      f, fw = self.r.choice(FIELDS[v])
      return f"{v}.{f}", fw
    if k < 0.3:
      ww = min(VARS[v], w or self.r.choice([1, 2]))
      lo = self.r.randint(0, VARS[v] - ww)
      return (f"{v}[{lo + ww - 1}:{lo}]" if ww > 1 else f"{v}[{lo}]"), ww
    return v, VARS[v]

  def expr(self, w, depth=2, reads=0.35):
    k = self.r.random()
    if depth == 0 or k < 0.3:
      k = self.r.random()
      if k < reads and (not self.in_func or self.r.random() < 0.3) and (
          self.defined or self.free_reads or
          (self.r.random() < 0.15 and not self.strict)):
        e, ew = self.var_ref(w)
        return e if ew == w else f"{w}'({e})"
      if k < 0.75:
        return self.in_slice(w) if w <= 6 else f"{{{self.in_slice(w - 6)}, in}}"
      return f"{w}'d{self.r.randrange(1 << w)}"
    if k < 0.75:
      op = self.r.choice(["+", "-", "&", "|", "^"])
      return f"({self.expr(w, depth - 1, reads)} {op} {self.expr(w, depth - 1, reads)})"
    if k < 0.85:
      return f"(~{self.expr(w, depth - 1, reads)})"
    if k < 0.93 and self.funcs and not self.in_func:
      f, fw, aw = self.r.choice(self.funcs)
      return f"{w}'({f}({self.expr(aw, depth - 1, reads)}))"
    return f"({self.cond()} ? {self.expr(w, depth - 1, reads)} : {self.expr(w, depth - 1, reads)})"

  def cond(self):
    k = self.r.random()
    if k < 0.6:
      return f"in[{self.r.randrange(6)}]"
    w = self.r.choice([2, 3])
    return f"({self.expr(w, 1)} == {w}'d{self.r.randrange(1 << w)})"

  # --- statements --------------------------------------------------------
  def target(self):
    v = self.r.choice(sorted(VARS))
    k = self.r.random()
    if v in FIELDS and k < 0.5:
      f, fw = self.r.choice(FIELDS[v])
      return v, f"{v}.{f}", fw
    if k < 0.25:
      ww = self.r.choice([1, 2])
      lo = self.r.randrange(0, VARS[v] - ww + 1, ww)
      return v, (f"{v}[{lo + ww - 1}:{lo}]" if ww > 1 else f"{v}[{lo}]"), ww
    if k < 0.29 and not self.ff and v not in FIELDS and v in self.defined:
      return v, f"{v}[in[{self.r.randrange(5)}]]", 1
    return v, v, VARS[v]

  def assign(self, ind, pool=None):
    if self.in_func:
      return [f"{ind}{self.in_func} = {self.expr(4, 2)};"]
    if pool and self.r.random() < 0.8:
      # Assign the same storage in several branches.
      v, t, w = self.r.choice(pool)
    else:
      v, t, w = self.target()
      if pool is not None:
        pool.append((v, t, w))
    op = "<=" if v in self.regs else "="
    if not self.ff and t == v and v != "c" and self.r.random() < 0.03:
      # An assignment inside one arm of a conditional operator.
      return [
          f"{ind}c[{w - 1}:0] = {self.cond_in()} ? ({v} = {self.expr(w)}) : {self.expr(w, 1)};"
      ]
    return [f"{ind}{t} {op} {self.expr(w)};"]

  def block(self, ind, depth, pool=None, n=None, top=False):
    out = []
    for _ in range(n or self.r.choice([1, 1, 1, 2, 3])):
      out += self.stmt(ind, depth, pool, top)
    return out

  def body(self, ind, depth, pool):
    b = self.block(ind + "  ", depth, pool)
    return [f"{ind}begin"] + b + [f"{ind}end"]

  def stmt(self, ind, depth, pool=None, top=False):
    k = self.r.random()
    if depth == 0 or k < 0.4:
      return self.assign(ind, pool)
    if k < 0.6:
      out = [f"{ind}if ({self.cond()})"] + self.body(ind, depth - 1, pool)
      if self.r.random() < 0.6:
        out += [f"{ind}else"] + self.body(ind, depth - 1, pool)
      return out
    if k < 0.66 and self.tasks and not self.in_func:
      v = self.r.choice(["a", "b", "t"])
      return [f"{ind}{self.r.choice(self.tasks)}({self.expr(2, 1)}, {v});"]
    if k < 0.61 and not self.in_func and not self.ff:
      v = self.r.choice(sorted(VARS))
      return [
          f"{ind}for (int i = 0; i < {VARS[v]}; i++) {v}[i] = in[i % 6] ^ {self.cond()};"
      ]
    return self.case(ind, depth - 1, pool, top)

  @staticmethod
  def bits(const, w):
    """The bit string (MSB first, 0/1/x/z/?) of a literal `const`."""
    size, val = const.split("'")
    if val[0] == "d":
      return f"{int(val[1:]):0{w}b}"
    assert val[0] == "b"
    return val[1:].rjust(w, val[1] if val[1] in "xz?" and len(val) == 2 else "0")

  def random_bits(self, w):
    return "".join(self.r.choice("01?x") for _ in range(w))

  def param(self, w, bits, unpacked=None):
    n = f"P{len(self.params)}"
    if unpacked is None:
      self.params.append(f"  localparam logic [{w - 1}:0] {n} = {w}'b{bits};")
    else:
      vals = ", ".join(f"{w}'b{b}" for b in unpacked)
      self.params.append(
          f"  localparam logic [{w - 1}:0] {n} [{len(unpacked)}] = '{{{vals}}};")
    return n

  def nonliteral(self, const, w):
    """An item expression with the bits of the literal `const` that is not a
    literal: a concatenation, a `localparam`, a `localparam` concatenated with
    literal bits, a slice of a wider `localparam`, or an element of a
    `localparam` table. X, Z and wildcard bits are kept."""
    r = self.r
    b = self.bits(const, w)
    k = r.random()
    if k < 0.3 and w > 1:
      cut = r.randint(1, w - 1)
      return f"{{{cut}'b{b[:cut]}, {w - cut}'b{b[cut:]}}}"
    if k < 0.45:
      return self.param(w, b)
    if k < 0.65 and w > 1:
      cut = r.randint(1, w - 1)
      return f"{{{self.param(cut, b[:cut])}, {w - cut}'b{b[cut:]}}}"
    if k < 0.85:
      lo = r.randint(0, 3)
      hi_pad = r.randint(0, 3)
      full = self.random_bits(hi_pad) + b + self.random_bits(lo)
      n = self.param(len(full), full)
      return f"{n}[{lo + w - 1}:{lo}]"
    idx = r.randint(0, 2)
    table = [self.random_bits(w) for _ in range(3)]
    table[idx] = b
    return f"{self.param(w, None, table)}[{idx}]"

  def patterns(self, kind, w):
    """Item expressions: mostly disjoint, sometimes overlapping or with X."""
    items = self.literal_patterns(kind, w)
    # Sometimes the same patterns written as constant expressions that are
    # not literals.
    if self.r.random() < 0.3:
      items = [[self.nonliteral(e, w) if self.r.random() < 0.7 else e
                for e in exprs] for exprs in items]
    return items

  def literal_patterns(self, kind, w):
    r = self.r
    vals = list(range(1 << w))
    r.shuffle(vals)
    n = r.randint(1, len(vals))
    if r.random() < 0.25:
      n = len(vals)  # every value listed
    consts = [f"{w}'d{v}" for v in vals[:n]]
    if kind != "case" and w > 1 and r.random() < 0.6:
      # Wildcard patterns that split the values by their top bits.
      keep = r.randint(1, w - 1)
      tops = list(range(1 << keep))
      r.shuffle(tops)
      tops = tops[:r.randint(1, len(tops))]
      wild = "?" if kind == "casez" or r.random() < 0.5 else "x"
      consts = [f"{w}'b{t:0{keep}b}{wild * (w - keep)}" for t in tops]
    if r.random() < 0.08:
      consts.insert(r.randrange(len(consts) + 1), r.choice(consts))  # duplicate
    if r.random() < 0.06:
      consts.insert(r.randrange(len(consts) + 1), f"{w}'b{'x' * w}")
    if r.random() < 0.06 and w > 1:
      # A value with one X or Z bit, in front of the others.
      v = list(f"{r.randrange(1 << w):0{w}b}")
      v[r.randrange(w)] = r.choice("xz")
      if not self.z_items:
        v = ["x" if b == "z" else b for b in v]
      consts.insert(r.randrange(len(consts) + 1), f"{w}'b{''.join(v)}")
    items = []
    while consts:
      k = r.choice([1, 1, 1, 2])
      items.append(consts[:k])
      consts = consts[k:]
    return items

  def case(self, ind, depth, pool=None, top=False):
    r = self.r
    check = r.choice(
        ["unique ", "unique ", "unique ", "unique0 ", "priority ", ""])
    kind = r.choice(["case", "case", "casez", "casex"])
    w = r.choice([1, 2, 2, 3])
    if r.random() < 0.8 or self.in_func:
      sel = "k" if self.in_func and r.random(
      ) < 0.7 and w == 2 else self.in_slice(w)
    else:
      sel = self.expr(w, 1, reads=0.8)
    attr = "(* full_case *) " if self.full_case and r.random() < 0.1 else ""
    # Most of the time the items assign a common set of targets, which is
    # what makes a variable assigned on every path.
    mine = [] if r.random() < 0.8 else None
    if mine is not None and pool and r.random() < 0.5:
      mine = pool
    out = [f"{ind}{attr}{check}{kind} ({sel})"]
    for exprs in self.patterns(kind, w):
      out += [f"{ind}  {', '.join(exprs)}:"] + self.body(
          ind + "    ", depth, mine)
    if r.random() < 0.65:
      out += [f"{ind}  default:"] + self.body(ind + "    ", depth, mine)
      if top and mine and not self.strict:
        # Probably assigned by every item: worth reading afterwards.
        self.candidates += [v for v, t, _ in mine if v == t]
    return out + [f"{ind}endcase"]

  def total_assign(self, ind, v, seen):
    """Assign all of `v`, whole or in parts; `seen` can be read."""
    r = self.r
    saved, saved_free = self.defined, self.free_reads
    self.defined = list(seen)
    self.free_reads = False
    w = VARS[v]
    k = r.random()
    if v in FIELDS and k < 0.5:
      parts = [(f"{v}.{f}", fw) for f, fw in FIELDS[v]]
    elif k < 0.3:
      parts = [(f"{v}[{w - 1}:{w // 2}]", w - w // 2),
               (f"{v}[{w // 2 - 1}:0]", w // 2)]
    else:
      parts = [(v, w)]
    r.shuffle(parts)
    out = [
        f"{ind}{t} = {self.expr(pw, 1, reads=0.3 if seen else 0)};"
        for t, pw in parts
    ]
    self.defined, self.free_reads = saved, saved_free
    return out

  def total(self, ind, vs, depth):
    """A statement that assigns every variable of `vs` on every path."""
    r = self.r
    k = r.random()
    if depth == 0 or k < 0.3:
      out, seen = [], []
      for v in r.sample(vs, len(vs)):
        out += self.total_assign(ind, v, seen)
        seen.append(v)
      return out
    if k < 0.45:
      return ([f"{ind}if ({self.cond_in()})", f"{ind}begin"] +
              self.total(ind + "  ", vs, depth - 1) +
              [f"{ind}end", f"{ind}else", f"{ind}begin"] +
              self.total(ind + "  ", vs, depth - 1) + [f"{ind}end"])
    if k < 0.55 and len(vs) > 1:
      cut = r.randint(1, len(vs) - 1)
      return self.total(ind, vs[:cut], depth) + self.total(ind, vs[cut:], depth)
    check = r.choice(
        ["unique ", "unique ", "unique ", "unique0 ", "priority ", ""])
    kind = r.choice(["case", "case", "casez", "casex"])
    w = r.choice([1, 2, 2, 3])
    out = [f"{ind}{check}{kind} ({self.in_slice(w)})"]
    for exprs in self.patterns(kind, w):
      out += [f"{ind}  {', '.join(exprs)}:", f"{ind}    begin"]
      out += self.total(ind + "      ", vs, depth - 1) + [f"{ind}    end"]
    out += [f"{ind}  default:", f"{ind}    begin"]
    out += self.total(ind + "      ", vs, depth - 1) + [f"{ind}    end"]
    return out + [f"{ind}endcase"]

  def cond_in(self):
    return f"in[{self.r.randrange(6)}]"

  def function(self, n):
    """A function around a case statement: it returns a value, or assigns an
    output argument, which is the caller's variable under another name."""
    if self.r.random() < 0.3 and not self.ff:
      self.in_func = "o"
      lines = [
          f"  function automatic void g{n}(input logic [1:0] k, output logic [3:0] o);"
      ]
      if self.r.random() < 0.5:
        lines.append("    o = 4'd9;")
      lines += self.case("    ", 1) + ["  endfunction"]
      self.tasks.append(f"g{n}")
    else:
      self.in_func = "r"
      lines = [
          f"  function automatic logic [3:0] f{n}(input logic [1:0] k);",
          "    logic [3:0] r;", "    r = 4'd9;"
      ]
      lines += self.case("    ", 1)
      lines += ["    return r;", "  endfunction"]
      self.funcs.append((f"f{n}", 4, 2))
    self.in_func = False
    return lines

  def module(self):
    r = self.r
    clocked = self.ff
    lines = []
    for n in range(r.choice([0, 0, 1, 2])):
      lines += self.function(n)
    body = []
    # Default assignments in front of the statements, for some variables.
    style = r.random()
    defaults = sorted(VARS) if style < 0.35 else (
        [] if style < 0.65 else r.sample(sorted(VARS), r.randint(1, 4)))
    for v in defaults:
      if v not in self.regs:
        body.append(f"    {v} = {self.expr(VARS[v], 1, reads=0)};")
        self.defined.append(v)
    # For the others, often a statement that assigns them on every path
    # without a default in front: the shape that needs every path through
    # a case statement to be visible as such.
    rest = [v for v in sorted(VARS) if v not in defaults and v not in self.regs]
    if rest and not clocked and r.random() < 0.7:
      body += self.total("    ", rest, r.choice([1, 2, 2, 3]))
      self.defined += rest
    body += self.block("    ", 3, n=r.choice([1, 1, 2, 3]), top=True)
    # Use the variables after the statements, whether or not they had a
    # default: a variable assigned by every branch above can be read here.
    self.defined = sorted(set(self.defined + self.candidates))
    # Draw only where the old generator drew (it short-circuited), so that
    # `--latch-reads --z-items` reproduces the modules of older versions.
    free = not self.free_reads and r.random() < 0.15
    self.free_reads = self.free_reads or (free and not self.strict)
    for _ in range(r.choice([0, 1, 1, 2])):
      body += self.assign("    ") if r.random() < 0.7 else self.stmt("    ", 1)
    if clocked and self.reset:
      # A synchronous reset gives every variable a defined value: without it
      # the simulators may differ in what a register holds before its first
      # assignment.
      reset = [
          f"      {v} {'<=' if v in self.regs else '='} '0;"
          for v in sorted(VARS)
      ]
      body = (["    if (rst) begin"] + reset + ["    end else begin"] + body +
              ["    end"])
    ports = "input logic clk, input logic rst, " if clocked else ""
    head = [
        f"module {self.name}({ports}input logic [5:0] in, output logic [23:0] out);",
        "  typedef struct packed { logic [1:0] x; logic [1:0] y; } s_t;",
        "  logic [3:0] a, b, t;", "  logic [7:0] c;", "  s_t s;"
    ] + self.params
    proc = "always_ff @(posedge clk)" if clocked else "always_comb"
    return "\n".join(
        head + lines + [f"  {proc} begin"] + body +
        ["  end", "  assign out = {a, b, c, t, s};", "endmodule"]) + "\n"


if __name__ == "__main__":
  ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
  ap.add_argument("seed", type=int)
  ap.add_argument("--ff",
                  action="store_true",
                  help="clocked body instead of combinational")
  ap.add_argument("--name", default="dut")
  ap.add_argument("--full-case",
                  action="store_true",
                  help="put (* full_case *) on some statements")
  ap.add_argument("--latch-reads",
                  action="store_true",
                  help="combinational bodies may read a variable before the "
                  "block assigns it (not comparable with Verilator)")
  ap.add_argument("--z-items",
                  action="store_true",
                  help="case items may contain Z bits (Verilator rejects them)")
  ap.add_argument(
      "--no-reset",
      action="store_true",
      help="with --ff: the reset input is not used, registers start undefined")
  args = ap.parse_args()
  print(Gen(args.seed, args.ff, args.name, args.full_case, not args.no_reset,
            args.latch_reads, args.z_items).module(),
        end="")
