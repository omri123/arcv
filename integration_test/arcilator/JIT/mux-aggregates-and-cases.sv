// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck %s
// RUN: circt-verilog %s | arcilator --mux-to-if-max-aggregate-bits=0 --switch-sink=false --run --jit-entry=top_main | FileCheck %s
// RUN: circt-verilog %s | arcilator --mux-to-if-min-ops=1 --run --jit-entry=top_main | FileCheck %s
// RUN: circt-verilog %s | arcilator --until-after=state-lowering | FileCheck %s --check-prefix=IR
// REQUIRES: arcilator-jit, slang

// A combinational process that assigns a packed struct and an unpacked array
// in nested branches, and a `case` whose items compute different values.
// arcilator turns the struct and array muxes into branches together with the
// integer ones (`arc-mux-groups-to-if`), and moves the logic of each `case`
// item into its switch case (`arc-mux-chains-to-switch`); the values must not
// depend on either. The expected values are those of Verilator 5.054 for the
// same design.

// IR: hw.bitcast {{.*}} : (!hw.struct<ie: i1, pie: i1, pp: i2, cause: i4>) -> i8
// IR: scf.index_switch
// IR-NEXT: case 0 {
// IR-NEXT: comb.

// CHECK:      cycle=0 a=00 b=00 op=0 st=00 l0=00 l1=00 r=00 acc=0000
// CHECK-NEXT: cycle=1 a=03 b=01 op=1 st=00 l0=09 l1=03 r=06 acc=0000
// CHECK-NEXT: cycle=2 a=06 b=05 op=2 st=90 l0=00 l1=00 r=fc acc=0909
// CHECK-NEXT: cycle=3 a=09 b=0c op=3 st=90 l0=0c l1=6c r=0f acc=0a05
// CHECK-NEXT: cycle=4 a=0c b=16 op=5 st=71 l0=00 l1=0a r=22 acc=1680
// CHECK-NEXT: cycle=5 a=0f b=23 op=7 st=7b l0=33 l1=0d r=46 acc=16ac
// CHECK-NEXT: cycle=6 a=12 b=33 op=1 st=b3 l0=00 l1=21 r=3d acc=49ff
// CHECK-NEXT: cycle=7 a=15 b=46 op=2 st=bb l0=5a l1=be r=fc acc=4a5d
// CHECK-NEXT: cycle=8 a=18 b=5c op=3 st=75 l0=00 l1=00 r=ec acc=a617
// CHECK-NEXT: cycle=9 a=1b b=75 op=5 st=75 l0=75 l1=57 r=43 acc=a703
// CHECK-NEXT: cycle=10 a=1e b=91 op=7 st=89 l0=00 l1=00 r=fd acc=1c9d
// CHECK-NEXT: cycle=11 a=21 b=b0 op=1 st=89 l0=98 l1=b0 r=1a acc=1d9a
// CHECK-NEXT: cycle=12 a=24 b=d2 op=2 st=4d l0=00 l1=ae r=00 acc=b664
// CHECK-NEXT: cycle=13 a=27 b=f7 op=3 st=4b l0=d7 l1=a1 r=7e acc=b712

typedef struct packed {
  logic       ie;
  logic       pie;
  logic [1:0] pp;
  logic [3:0] cause;
} status_t;

module Unit(input logic [7:0] a, input logic [7:0] b, input logic [2:0] op,
            input status_t st_q, output status_t st_d,
            output logic [7:0] lane [2], output logic [7:0] r);
  always_comb begin
    st_d = st_q;
    lane[0] = 8'd0;
    lane[1] = 8'd0;
    if (a[0]) begin
      st_d.ie = b[0];
      st_d.pie = st_q.ie;
      st_d.pp = a[2:1] ^ b[3:2];
      st_d.cause = (a + b) >> 4;
      lane[0] = (a ^ b) + 8'd7;
      lane[1] = a * b;
    end else if (b[1]) begin
      st_d.cause = 4'd11;
      lane[1] = b - a;
    end
  end
  always_comb begin
    case (op)
      3'd0: r = (a + b) * (a - b);
      3'd1: r = (a << 1) ^ (b >> 1);
      3'd2: r = ~(a & b) + 8'd1;
      3'd3: r = a * 8'd3 - b;
      3'd5: r = (a | b) ^ 8'h3c;
      default: r = a - (b * b);
    endcase
  end
endmodule

module top;
  logic clk = 0;
  logic [7:0] a = 0, b = 0;
  logic [2:0] op = 0;
  logic [15:0] acc = 0;
  status_t st = '0, st_d;
  logic [7:0] lane [2];
  logic [7:0] r, l0, l1;
  int cycle = 0;
  assign l0 = lane[0];
  assign l1 = lane[1];

  Unit u(.a(a), .b(b), .op(op), .st_q(st), .st_d(st_d), .lane(lane), .r(r));

  always @(posedge clk) begin
    a <= a + 8'd3;
    b <= b + a + 8'd1;
    op <= op + 3'd1 + a[3];
    st <= st_d;
    acc <= acc + {l0, l1} + {8'd0, r};
  end

  initial begin
    repeat (14) begin
      #1;
      $display("cycle=%0d a=%h b=%h op=%0d st=%h l0=%h l1=%h r=%h acc=%h",
               cycle, a, b, op, st, l0, l1, r, acc);
      clk = 1;
      #1;
      clk = 0;
      cycle = cycle + 1;
    end
  end
endmodule
