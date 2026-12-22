#include "Vtr.h"
#include "verilated.h"
#include "verilated_vcd_c.h"
#include <cstdio>
#include <string>
static uint64_t s=88172645463325252ULL; static uint64_t rnd(){s^=s<<13;s^=s>>7;s^=s<<17;return s;}
int main(int argc,char**argv){
  VerilatedContext ctx; ctx.commandArgs(argc,argv); ctx.traceEverOn(true);
  int mode = argc>2 ? atoi(argv[2]) : 0;   // 0: one inst; 1: two inst one file; 2: open late; 3: no tracing
  Vtr t{&ctx, mode==1 ? "A" : "TOP"}; Vtr* t2 = mode==1 ? new Vtr{&ctx,"B"} : nullptr;
  VerilatedVcdC tfp;
  if(mode!=3){ t.trace(&tfp,99); if(t2) t2->trace(&tfp,99); }
  if(mode==0||mode==1) tfp.open(argv[1]);
  t.clk=0; t.rst=1; t.a=0; t.eval(); if(t2){t2->clk=0;t2->rst=1;t2->a=0;t2->eval();}
  if(mode!=3) tfp.dump(ctx.time());
  for(int i=0;i<60;i++){
    ctx.timeInc(1);
    if(mode==2 && i==20) tfp.open(argv[1]);
    t.clk=!t.clk; if(i==5) t.rst=0;
    if(!t.clk){ t.a=rnd(); t.wa[0]=rnd(); t.wa[1]=rnd(); t.wa[2]=rnd()&0x3f; t.sa=rnd()&0xfff; }
    t.eval();
    if(t2){ t2->clk=t.clk; t2->rst=(i<9); t2->a=t.a+1; t2->wa[0]=~t.wa[0]; t2->wa[1]=i; t2->wa[2]=1; t2->sa=i; t2->eval(); }
    if(mode!=3) tfp.dump(ctx.time());
  }
  printf("o=%x o33=%llx flag=%d wo=%x_%08x_%08x\n",t.o,(unsigned long long)t.o33,t.flag,t.wo[2],t.wo[1],t.wo[0]);
  if(t2) printf("B o=%x o33=%llx wo=%x_%08x_%08x\n",t2->o,(unsigned long long)t2->o33,t2->wo[2],t2->wo[1],t2->wo[0]);
  t.final(); if(t2) t2->final(); if(mode!=3) tfp.close(); delete t2; return 0; }
