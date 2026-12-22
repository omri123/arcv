#include "Vtop.h"
#include "verilated.h"
#include <cstdio>
int main(int argc, char** argv) {
  VerilatedContext ctx; Vtop t{&ctx};
  t.clk = 0; t.eval();
  for (int i = 0; i < 4; ++i) { ctx.timeInc(1); t.clk = !t.clk; t.eval(); }
  t.final();
  printf("unit=%d prec=%d\n", ctx.timeunit(), ctx.timeprecision());
  return 0;
}
