#include "Vw.h"
#include "verilated.h"
#include <cstdio>
#include <cstdint>
static uint64_t s=88172645463325252ULL; static uint64_t rnd(){s^=s<<13;s^=s>>7;s^=s<<17;return s;}
template<class T> void pw(const char*n,const T&w,int words){printf(" %s=",n);for(int i=words-1;i>=0;--i)printf("%08x",w[i]);}
int main(int argc,char**argv){
  VerilatedContext ctx; ctx.commandArgs(argc,argv); Vw t{&ctx};
  for(int i=0;i<40;i++){
    t.i1=rnd()&1; t.i5=rnd()&0x1f; t.i8=rnd(); t.i12=rnd()&0xfff; t.i16=rnd(); t.i17=rnd()&0x1ffff; t.i24=rnd()&0xffffff;
    t.i32=rnd(); t.i33=rnd()&0x1ffffffffULL; t.i40=rnd()&0xffffffffffULL; t.i64=rnd();
    t.i65[0]=rnd();t.i65[1]=rnd();t.i65[2]=rnd()&1;
    for(int k=0;k<3;k++)t.i96[k]=rnd(); for(int k=0;k<4;k++)t.i128[k]=rnd();
    for(int k=0;k<7;k++)t.i200[k]=rnd(); t.i200[6]&=0xff;
    t.s5=rnd()&0x1f; t.s17=rnd()&0x1ffff; t.s40=rnd()&0xffffffffffULL; t.s70[0]=rnd();t.s70[1]=rnd();t.s70[2]=rnd()&0x3f;
    t.off8=rnd(); t.be8=rnd();
    t.clk=0; t.eval(); ctx.timeInc(1); t.clk=1; t.eval(); ctx.timeInc(1);
    printf("%d: o1=%x o5=%x o8=%x o12=%x o16=%x o17=%x o24=%x o32=%x o33=%llx o40=%llx o64=%llx",i,t.o1,t.o5,t.o8,t.o12,t.o16,t.o17,t.o24,t.o32,(unsigned long long)t.o33,(unsigned long long)t.o40,(unsigned long long)t.o64);
    pw("o65",t.o65,3);pw("o96",t.o96,3);pw("o128",t.o128,4);pw("o200",t.o200,7);
    printf(" t5=%x t17=%x t40=%llx",t.t5,t.t17,(unsigned long long)t.t40);pw("t70",t.t70,3);
    printf(" sx8=%x sx32=%x sx64=%llx",t.sx8,t.sx32,(unsigned long long)t.sx64);pw("sx100",t.sx100,4);
    printf(" ooff8=%x obe8=%x r5=%x",t.ooff8,t.obe8,t.r5);pw("r65",t.r65,3);pw("r200",t.r200,7);printf("\n");
  }
  printf("sizes %zu %zu %zu %zu %zu %zu\n",sizeof(t.i1),sizeof(t.i12),sizeof(t.i17),sizeof(t.i33),sizeof(t.i65),sizeof(t.i200));
  t.final(); return 0; }
