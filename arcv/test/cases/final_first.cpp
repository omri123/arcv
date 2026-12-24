#include "Vff.h"
#include "verilated.h"
#include <cstdio>
int main(int argc, char** argv) {
  VerilatedContext ctx; ctx.commandArgs(argc, argv); Vff t{&ctx};
  printf("final before eval\n");
  t.final();
  printf("c=%u\n", t.c);
  t.eval();
  printf("after eval c=%u\n", t.c);
  t.final();
  printf("done\n");
  return 0; }
