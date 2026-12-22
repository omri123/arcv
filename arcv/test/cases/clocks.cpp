#include "Vc.h"
#include "verilated.h"
#include <cstdio>
static void p(const char*w,Vc&t){printf("%-10s q1=%02x q2=%02x qn=%02x qa=%02x qdiv=%02x comb=%02x clkdata=%x lat=%02x ini=%02x both=%02x crs=%04x\n",w,t.q1,t.q2,t.qn,t.qa,t.qdiv,t.comb,t.clkdata,t.lat,t.ini,t.both,t.crs);}
int main(int argc,char**argv){
  VerilatedContext ctx; ctx.commandArgs(argc,argv); Vc t{&ctx};
  int mode = argc>2 ? atoi(argv[2]) : 0;
  t.clk = (mode==1); t.clk2=0; t.rst_n=0; t.arst=0; t.d=0x11; t.en=1;
  p("preeval",t);
  t.eval(); p("eval0",t);
  t.eval(); p("eval0b",t);
  t.clk=0; t.eval(); p("clk0",t);
  for(int i=0;i<24;i++){
    ctx.timeInc(1);
    if(i==3) t.rst_n=1;
    t.d=0x11*(i&7)+1;
    if(i==9){t.arst=1; t.eval(); p("arst1",t); t.eval(); p("arst1b",t);}
    if(i==11){t.arst=0; t.eval(); p("arst0",t);}
    if(i==13){t.en=0; t.eval(); p("en0",t); t.d=0x77; t.eval(); p("d77",t);}
    if(i==15){t.en=1;}
    t.clk=1; if(i%3==0) t.clk2=1; t.eval(); p("clk1",t);
    t.eval(); p("clk1b",t);
    if(i==6){ t.clk=0; t.clk=1; t.eval(); p("glitch",t);}      // no visible change
    if(i==7){ t.clk=0; t.clk2=0; t.eval(); t.clk=1; t.clk2=1; t.eval(); p("simul",t);}  // both edges same eval
    ctx.timeInc(1);
    t.clk=0; if(i%3==1) t.clk2=0; t.eval(); p("clk0",t);
  }
  t.final(); return 0; }
