#include "Vs.h"
#include "verilated.h"
#include <cstdio>
#include <cstdlib>
int main(int argc, char** argv) {
  VerilatedContext ctx; ctx.commandArgs(argc, argv); Vs t{&ctx};
  t.mode = argc > 2 ? atoi(argv[2]) : 0;
  t.clk = 0; t.eval();
  int n = 0;
  for (int i = 0; i < 30; i++) {
    ctx.timeInc(1); t.clk = !t.clk; t.eval();
    printf("i=%d cyc=%u fin=%d\n", i, t.cyc, ctx.gotFinish());
    if (ctx.gotFinish() && ++n > 4) break;  // keep evaluating after $finish
  }
  t.final(); printf("done\n"); return 0; }
