#include "Vpt.h"
#include "verilated.h"
#include <cstdio>
int main(int argc, char** argv) {
  VerilatedContext ctx; ctx.commandArgs(argc, argv); Vpt t{&ctx};
  t.clk = 0; t.eval();
  for (int i = 0; i < 12; i++) {
    ctx.timeInc(1); t.clk = !t.clk;
    t.d = 3 * i + 1;
    t.eval();
    printf("i=%d a=%u\n", i, (unsigned)t.a);
  }
  t.final(); return 0; }
