module sub #(parameter int W = 8)(input clk, input [W-1:0] d, output logic [W-1:0] q);
  logic [W-1:0] r1;
  wire [W-1:0] nd = ~d;
  always_ff @(posedge clk) begin r1 <= nd; q <= r1; end
endmodule
module tr(input clk, input rst, input [7:0] a, input [69:0] wa, input signed [11:0] sa,
          output logic [7:0] o, output [69:0] wo, output logic [32:0] o33, output logic flag);
  typedef struct packed { logic [2:0] x; logic [4:0] y; } st_t;
  typedef enum logic [1:0] {IDLE, RUN, DONE} state_t;
  st_t s; state_t state;
  logic [7:0] mem [0:3];
  logic [3:0][7:0] parr;
  logic [15:8] hi; logic [0:7] be;
  wire [7:0] sq;
  logic signed [11:0] sreg;
  sub #(8) u0(.clk, .d(a), .q(sq));
  sub #(70) u1(.clk, .d(wa), .q(wo));
  always_ff @(posedge clk) begin
    if (rst) begin o <= 0; o33 <= 0; flag <= 0; s <= '0; state <= IDLE; hi <= 0; be <= 0; parr <= '0; sreg <= 0; end
    else begin
      o <= o + sq; o33 <= {o33[31:0], a[0]}; flag <= ^a; s <= st_t'(a); state <= state_t'(a[1:0]);
      mem[a[1:0]] <= a; hi <= a; be <= a; parr <= {parr[2:0], a}; sreg <= sa;
    end
  end
endmodule
