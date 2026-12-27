// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines --strict-whitespace %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// Signedness of packed arrays of named signed types (IEEE 1800-2023 § 7.4.1),
// from Verilator's t_array_packed_sign. The expected output is what the
// reference simulator (Verilator 5.054) prints for the same design.
// Not covered (still wrong): an element of a packed array declared signed
// with several dimensions (`nu[1][1]` there) is signed here, unsigned in
// Verilator.

module top;
  typedef logic signed [2:0] named_t;
  typedef named_t [1:0] named_named_t;
  typedef logic signed [1:0][2:0] named_unnamed_t;
  named_named_t [1:0] nn;
  named_t [1:0][1:0] n2d;
  named_unnamed_t [1:0] nu;
  logic signed [1:0][1:0][2:0] un;
  logic signed [11:0] w; logic signed [5:0] sl; logic signed [2:0] el;
  initial begin
    nn = 12'b100000_000000; n2d = nn; nu = nn; un = nn;
    w = $signed((nn >>> 1) >> 11); sl = $signed((nn[1] >>> 1) >> 5); el = $signed((nn[1][1] >>> 1) >> 2);
    // CHECK:nn 0 0 1
    $display("nn %0d %0d %0d", w, sl, el);
    w = $signed((n2d >>> 1) >> 11); el = $signed((n2d[1][1] >>> 1) >> 2);
    // CHECK-NEXT:n2d 0 1
    $display("n2d %0d %0d", w, el);
    w = $signed((nu >>> 1) >> 11); sl = $signed((nu[1] >>> 1) >> 5);
    // CHECK-NEXT:nu 0 1
    $display("nu %0d %0d", w, sl);
    w = $signed((un >>> 1) >> 11); sl = $signed((un[1] >>> 1) >> 5); el = $signed((un[1][1] >>> 1) >> 2);
    // CHECK-NEXT:un 1 0 0
    $display("un %0d %0d %0d", w, sl, el);
    // CHECK-NEXT:cmp 0 1 1
    $display("cmp %b %b %b", nn < 0, un < 0, nn[1][1] < 0);
    // CHECK-NEXT:ext 1
    w = nn; $display("ext %b", w[11]);
  end
endmodule
