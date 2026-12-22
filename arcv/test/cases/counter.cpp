// Harness written against the Verilator model API only.
#include "Vcounter.h"
#include "verilated.h"
#if VM_TRACE
#include "verilated_vcd_c.h"
#endif
#include <cstdio>
#include <memory>

int main(int argc, char** argv) {
  const std::unique_ptr<VerilatedContext> contextp{new VerilatedContext};
  contextp->commandArgs(argc, argv);
  const std::unique_ptr<Vcounter> top{new Vcounter{contextp.get()}};
#if VM_TRACE
  contextp->traceEverOn(true);
  const std::unique_ptr<VerilatedVcdC> tfp{new VerilatedVcdC};
  top->trace(tfp.get(), 99);
  tfp->open(argc > 1 ? argv[1] : "counter.vcd");
#endif
  top->clk = 0;
  top->rst = 1;
  top->a = 0x123456789aULL;
  top->eval();
  for (int i = 0; i < 40; ++i) {
    contextp->timeInc(1);
    top->clk = !top->clk;
    if (i == 4) top->rst = 0;
    if (!top->clk) top->a += 0x1111;
    top->eval();
#if VM_TRACE
    tfp->dump(contextp->time());
#endif
  }
  std::printf("count=%x wide=%08x_%08x_%08x staged=%x time=%lu\n", top->count, top->wide[2],
              top->wide[1], top->wide[0], top->staged,
              static_cast<unsigned long>(contextp->time()));
  top->final();
#if VM_TRACE
  tfp->close();
#endif
  return 0;
}
