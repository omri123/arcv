#include "Vra.h"
#include "verilated.h"
#include <cstdio>
int main(int argc, char** argv) {
  VerilatedContext ctx; ctx.commandArgs(argc, argv); Vra t{&ctx};
  t.clk = 0; t.eval();
  for (int i = 0; i < 12; i++) {
    ctx.timeInc(1); t.clk = !t.clk;

    t.eval();
    printf("i=%d a=%u b=%u\n", i, (unsigned)t.a, (unsigned)t.b);
  }
  t.final(); return 0; }
