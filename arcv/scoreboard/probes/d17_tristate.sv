// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
// :kind: design  :feature: tri-state / inout bus
module top(input logic oe, input logic [7:0] d, inout wire [7:0] pad, output logic [7:0] q);
  assign pad = oe ? d : 8'bz;
  assign q = pad;
endmodule
