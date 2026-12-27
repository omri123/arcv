// RUN: circt-verilog --ir-moore %s | FileCheck %s
// REQUIRES: slang

// `%p` prints an integral value in decimal (`%0p`: `'h` and hexadecimal), and
// the elements of unpacked structs and arrays as `'h` and hexadecimal inside
// `'{...}`, as Verilator does.

typedef struct { int x; logic [7:0] y; } us_t;

// CHECK-LABEL: moore.module @FormatPattern(
module FormatPattern(input int i, input us_t us, input logic [3:0] ua [2]);
  initial begin
    // CHECK: moore.fmt.int decimal {{%.+}}, align right, pad space width 0 signed : i32
    $display("%p", i);
    // CHECK: [[H:%.+]] = moore.fmt.literal "'h"
    // CHECK: [[HI:%.+]] = moore.fmt.int hex_lower {{%.+}}, align right, pad zero width 0 : i32
    // CHECK: moore.fmt.concat ([[H]], [[HI]]
    $display("%0p", i);
    // CHECK: [[O:%.+]] = moore.fmt.literal "'{"
    // CHECK: [[X:%.+]] = moore.fmt.literal "x:"
    // CHECK: [[XV:%.+]] = moore.struct_extract {{%.+}}, "x"
    // CHECK: [[XF:%.+]] = moore.fmt.int hex_lower [[XV]]
    // CHECK: [[SEP:%.+]] = moore.fmt.literal ", "
    // CHECK: [[Y:%.+]] = moore.fmt.literal "y:"
    // CHECK: [[YV:%.+]] = moore.struct_extract {{%.+}}, "y"
    // CHECK: [[YF:%.+]] = moore.fmt.int hex_lower [[YV]]
    // CHECK: [[C:%.+]] = moore.fmt.literal "}"
    // CHECK: moore.fmt.concat ([[O]], [[X]], [[H]], [[XF]], [[SEP]], [[Y]], [[H]], [[YF]], [[C]]
    $display("%p", us);
    // Elements from the lowest index: ua[0] is stored at offset 1.
    // CHECK: [[E0:%.+]] = moore.extract {{%.+}} from 1 : uarray<2 x l4> -> l4
    // CHECK: [[E1:%.+]] = moore.extract {{%.+}} from 0 : uarray<2 x l4> -> l4
    $display("%p", ua);
  end
endmodule
