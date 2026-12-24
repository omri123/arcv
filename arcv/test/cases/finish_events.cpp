#include "Vfe.h"
#include "verilated.h"
#include <cstdio>
int main(int argc, char** argv) {
  VerilatedContext ctx; ctx.commandArgs(argc, argv); Vfe t{&ctx};
  for (int i = 0; i < 40; i++) {
    t.eval();
    printf("t=%lu n=%u fin=%d pending=%d\n", (unsigned long)ctx.time(), t.n, ctx.gotFinish(), t.eventsPending());
    if (!t.eventsPending()) break;
    ctx.time(t.nextTimeSlot());
  }
  t.final();
  printf("end t=%lu n=%u\n", (unsigned long)ctx.time(), t.n);
  return 0; }
