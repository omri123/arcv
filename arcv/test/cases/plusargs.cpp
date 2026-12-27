// Plusargs come from VerilatedContext::commandArgs.
#include "Vpa.h"
#include "verilated.h"
#include <cstdio>
#include <memory>
int main(int argc, char** argv) {
    VerilatedContext ctx;
    ctx.commandArgs(argc, argv);
    std::unique_ptr<Vpa> t{new Vpa{&ctx}};
    t->clk = 0;
    t->eval();
    t->final();
    printf("done\n");
    return 0;
}
