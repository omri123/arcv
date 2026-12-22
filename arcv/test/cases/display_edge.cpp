#include "Vp.h"
#include "verilated.h"
#include <cstdio>
int main(int argc,char**argv){
  VerilatedContext ctx; ctx.commandArgs(argc,argv); Vp t{&ctx};
  t.clk=0; t.d=0; t.eval();
  for(int i=0;i<8;i++){ ctx.timeInc(1); t.clk=!t.clk; t.d=i; t.eval(); }
  t.final(); fflush(stdout); printf("done prec=%d unit=%d\n",ctx.timeprecision(),ctx.timeunit()); return 0; }
