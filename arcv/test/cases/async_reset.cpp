// Harness written against the Verilator model API only. The reset pins are
// written between evaluations, with and without a clock edge in the same
// evaluation.
#include "Var.h"
#include "verilated.h"
#include <cstdio>
#include <memory>

int main(int argc, char** argv) {
  const std::unique_ptr<VerilatedContext> contextp{new VerilatedContext};
  contextp->commandArgs(argc, argv);
  const std::unique_ptr<Var> top{new Var{contextp.get()}};
  auto show = [&](const char* what) {
    std::printf("%-28s q=%02x p=%02x\n", what, top->q, top->p);
  };
  auto edge = [&](unsigned d) {
    top->d = d;
    top->clk = 1;
    top->eval();
    top->clk = 0;
    top->eval();
  };
  // Resets inactive from the start: the first eval sees no edge.
  top->clk = 0;
  top->rst_n = 1;
  top->rst = 0;
  top->d = 0x10;
  top->eval();
  show("start");
  edge(0x11);
  show("edge");
  // Assert between clock edges, in an eval without a clock edge.
  top->rst_n = 0;
  top->rst = 1;
  top->eval();
  show("assert without edge");
  // Release between clock edges: nothing happens until the next edge.
  top->rst_n = 1;
  top->rst = 0;
  top->eval();
  show("release without edge");
  edge(0x22);
  show("edge");
  // Assert in the same eval as a clock edge: the reset wins.
  top->rst_n = 0;
  top->rst = 1;
  top->d = 0x33;
  top->clk = 1;
  top->eval();
  show("assert with edge");
  top->clk = 0;
  top->eval();
  // Clock edges while the reset is held.
  edge(0x44);
  show("edge while held");
  // Release in the same eval as a clock edge: the edge sees the released
  // reset.
  top->rst_n = 1;
  top->rst = 0;
  top->d = 0x55;
  top->clk = 1;
  top->eval();
  show("release with edge");
  top->clk = 0;
  top->eval();
  edge(0x66);
  show("edge");
  top->final();
  return 0;
}
