#include "Vhn.h"
#include "verilated.h"
#include <cstdio>
#include <cstdlib>
#include <memory>
int main(int argc, char** argv) {
  VerilatedContext ctx; ctx.commandArgs(argc, argv);
  const int mode = argc > 2 ? atoi(argv[2]) : 0;
  std::unique_ptr<Vhn> t{mode == 0 ? new Vhn{&ctx} : new Vhn{&ctx, "dut"}};
  t->clk = 0; t->eval();
  for (int i = 0; i < 16; i++) { ctx.timeInc(1); t->clk = !t->clk; t->d = i / 2; t->eval(); }
  t->final(); printf("done\n"); return 0; }
