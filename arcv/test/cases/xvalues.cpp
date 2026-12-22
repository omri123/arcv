#include "Vx.h"
#include "verilated.h"
#include <cstdio>
static uint64_t s=88172645463325252ULL; static uint64_t rnd(){s^=s<<13;s^=s>>7;s^=s<<17;return s;}
int main(int argc,char**argv){
  VerilatedContext ctx; ctx.commandArgs(argc,argv); Vx t{&ctx};
  for(int i=0;i<64;i++){
    t.a=rnd(); t.b=(i%4==0)?0:(i%4==1? rnd()&0xf : rnd()); t.sa=(i%8==2)?0x80:rnd(); t.sb=(i%8==2)?0xff:((i%8==5)?0:rnd()); t.sel=i&3; t.idx=rnd()&7;
    t.clk=0; t.eval(); ctx.timeInc(1); t.clk=1; t.eval(); ctx.timeInc(1);
    printf("%d a=%02x b=%02x sa=%02x sb=%02x sel=%d idx=%d: div=%02x mod=%02x sdiv=%02x smod=%02x shl=%02x shr=%02x ashr=%02x xmux=%02x xcase=%02x oob=%02x uninit=%02x xreg=%02x eqx=%d pw=%02x mul=%04x oobbit=%x wdiv=%x_%08x_%08x\n",
      i,t.a,t.b,t.sa,t.sb,t.sel,t.idx,t.div,t.mod,t.sdiv,t.smod,t.shl,t.shr,t.ashr,t.xmux,t.xcase,t.oob,t.uninit,t.xreg,t.eqx,t.pw,t.mul,t.oobbit,t.wdiv[2],t.wdiv[1],t.wdiv[0]);
  }
  t.final(); return 0; }
