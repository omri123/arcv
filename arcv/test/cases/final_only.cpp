#include "Vfo.h"
#include "verilated.h"
#include <cstdio>
#include <cstdlib>
int main(int argc, char** argv) {
  VerilatedContext ctx; ctx.commandArgs(argc, argv); Vfo t{&ctx};
  const int mode = argc > 2 ? atoi(argv[2]) : 0;
  t.clk = 0; t.a8 = 3; t.a17 = 5;
  if (mode == 1) {
    t.eval();
    for (int i = 0; i < 6; i++) { ctx.timeInc(5); t.clk = !t.clk; t.eval(); }
    ctx.timeInc(5);  // time passes after the last eval()
    t.a8 = 9; t.a17 = 77;  // inputs change before final()
  }
  t.final();
  printf("done mode=%d\n", mode);
  return 0; }
