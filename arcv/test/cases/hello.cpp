// The harness shape of Verilator's make_hello_c example: evaluate until $finish.
#include "Vtop.h"
#include "verilated.h"
#include <cstdio>
int main(int argc, char** argv) {
  VerilatedContext* ctx = new VerilatedContext;
  ctx->commandArgs(argc, argv);
  Vtop* top = new Vtop{ctx};
  int evals = 0;
  while (!ctx->gotFinish()) { top->eval(); ++evals; }
  top->final();
  printf("evals=%d\n", evals);
  delete top; delete ctx;
  return 0; }
