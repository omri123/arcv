#include "Vna.h"
#include "verilated.h"
#include <cstdio>
int main(int argc, char** argv) {
  VerilatedContext ctx; ctx.commandArgs(argc, argv); Vna t{&ctx};
  t.clk = 0; t.eval();
  for (int i = 0; i < 20 && !ctx.gotFinish(); i++) {
    ctx.timeInc(1); t.clk = !t.clk; t.eval();
    printf("i=%d cyc=%u\n", i, t.cyc);
  }
  t.final(); printf("done\n"); return 0; }
