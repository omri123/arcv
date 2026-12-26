// -Wref-arg-automatic: 'ref' argument of a static $unit function (shape of
// t_func_ref), called from an initial block.
function int get_set(ref int x);
  automatic int y = x;
  x = 5;
  return y;
endfunction
module ra(input clk, output int a, output int b);
  int v, w, z;
  int arr[2];
  int cnt;
  initial begin
    v = 7;
    w = get_set(v);
    $display("v=%0d w=%0d", v, w);
    arr[0] = 10;
    z = get_set(arr[0]);
    $display("arr0=%0d z=%0d", arr[0], z);
  end
  always_ff @(posedge clk) cnt <= cnt + 1;
  assign a = arr[0] + cnt;
  assign b = v + w + z;
endmodule
