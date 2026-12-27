// Plusargs come from VerilatedContext::commandArgs.
#include "Vpw.h"
#include "verilated.h"
#include <cstdio>
#include <memory>
int main(int argc, char** argv) {
    VerilatedContext ctx;
    ctx.commandArgs(argc, argv);
    std::unique_ptr<Vpw> t{new Vpw{&ctx}};
    t->clk = 0;
    t->eval();
    t->final();
    printf("done\n");
    return 0;
}
