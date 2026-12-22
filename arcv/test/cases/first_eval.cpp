#include "Vn.h"
#include "verilated.h"
#include <cstdio>
int main(int argc,char**argv){
  VerilatedContext ctx; Vn t{&ctx}; int hi = argc>2;
  t.clk=hi; t.d=0x11; t.eval(); printf("first eval clk=%d: qn=%02x qp=%02x\n",t.clk,t.qn,t.qp);
  t.d=0x22; t.eval(); printf("second eval:      qn=%02x qp=%02x\n",t.qn,t.qp);
  t.final(); return 0; }
