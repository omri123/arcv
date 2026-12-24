#include "Vii.h"
#include "verilated.h"
#include <cstdio>
int main(int argc, char** argv) {
  VerilatedContext ctx; ctx.commandArgs(argc, argv); Vii t{&ctx};
  t.clk = 0; t.a = 42; t.w = 70000; t.eval();
  printf("after eval0 q=%u\n", t.q);
  for (int i = 0; i < 4; i++) { ctx.timeInc(1); t.clk = !t.clk; t.a = i; t.eval(); printf("i=%d q=%u\n", i, t.q); }
  t.final(); return 0; }
