#include "Ve.h"
#include "verilated.h"
#include <cstdio>
int main(int argc,char**argv){
  VerilatedContext ctx; ctx.commandArgs(argc,argv); Ve t{&ctx};
  t.clk=0; t.d=0; t.eval();
  for(int i=0;i<20 && !ctx.gotFinish();i++){
    ctx.timeInc(1); t.clk=!t.clk; t.d=i/2; t.eval();
    printf("i=%d cyc=%u\n",i,t.cyc); fflush(stdout);
  }
  t.final(); printf("done\n"); return 0; }
