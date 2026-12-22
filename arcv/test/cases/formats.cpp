#include "Vf.h"
#include "verilated.h"
#include <cstdio>
int main(int argc,char**argv){
  VerilatedContext ctx; ctx.commandArgs(argc,argv); Vf t{&ctx};
  t.clk=0; t.d=7; t.eval();
  int n=0;
  for(int i=0;i<30 ;i++){
    ctx.timeInc(5); t.clk=!t.clk; t.eval();
    printf("i=%d clk=%d q=%02x cyc=%u fin=%d\n",i,t.clk,t.q,t.cyc,ctx.gotFinish());
    if(ctx.gotFinish() && ++n>4) break;   // keep evaluating after $finish a few times
  }
  t.final(); printf("done time=%lu\n",(unsigned long)ctx.time()); return 0; }
