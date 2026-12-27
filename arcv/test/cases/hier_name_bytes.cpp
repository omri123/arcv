// Mode (argv[2]): 0 default name, 1 named "dut", 2 named "".
#include "Vhb.h"
#include "verilated.h"
#include <cstdio>
#include <cstdlib>
#include <memory>
int main(int argc, char** argv) {
  VerilatedContext ctx; ctx.commandArgs(argc, argv);
  const int mode = argc > 2 ? atoi(argv[2]) : 0;
  std::unique_ptr<Vhb> t{mode == 0 ? new Vhb{&ctx} : new Vhb{&ctx, mode == 1 ? "dut" : ""}};
  t->clk = 0; t->eval(); t->final(); printf("done\n"); return 0; }
