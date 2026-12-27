// Many $value$plusargs into targets of 1 to 128 bits in one process, then a
// $display (a misaligned 128-bit load of the value buffer crashed here).
module pw(input clk);
  reg w1; reg [7:0] w8; reg [31:0] w32; reg [63:0] w64; reg [64:0] w65; reg [99:0] w100; reg [127:0] w128;
  reg signed [7:0] s8; reg signed [31:0] s32; reg [127:0] d128; reg [64:0] d65;
  initial begin
    w1 = 0; w8 = 0; w32 = 0; w64 = 0; w65 = 0; w100 = 0; w128 = 0; s8 = 0; s32 = 0; d128 = 0; d65 = 0;
    void'($value$plusargs("A=%h", w1));
    void'($value$plusargs("A=%h", w8));
    void'($value$plusargs("A=%h", w32));
    void'($value$plusargs("A=%h", w64));
    void'($value$plusargs("A=%h", w65));
    void'($value$plusargs("A=%h", w100));
    void'($value$plusargs("A=%h", w128));
    void'($value$plusargs("S=%d", s8));
    void'($value$plusargs("S=%d", s32));
    void'($value$plusargs("BIG=%d", d128));
    void'($value$plusargs("BIG=%d", d65));
    $display("w1=%h w8=%h w32=%h w64=%h", w1, w8, w32, w64);
    $display("w65=%h w100=%h w128=%h", w65, w100, w128);
    $display("s8=%0d s32=%0d d128=%h d65=%h", s8, s32, d128, d65);
  end
endmodule
