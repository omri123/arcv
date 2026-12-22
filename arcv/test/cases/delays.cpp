#include "Vd.h"
#include "verilated.h"
#include <cstdio>
int main(int argc,char**argv){
  VerilatedContext ctx; ctx.commandArgs(argc,argv); Vd t{&ctx};
  t.a=1;
  for(int i=0;i<40 && ctx.time()<100000;i++){
    t.eval();
    printf("time=%lu clk=%d cnt=%u dly=%u pending=%d\n",(unsigned long)ctx.time(),t.clk,t.cnt,t.dly,(int)t.eventsPending());
    if(i==6) t.a=9;
    if(!t.eventsPending()) { ctx.timeInc(1000); continue; }
    ctx.time(t.nextTimeSlot());
  }
  t.final(); return 0; }
