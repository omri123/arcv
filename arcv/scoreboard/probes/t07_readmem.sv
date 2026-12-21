// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
// :kind: tb  :feature: $readmemh into a memory, file I/O
module top;
  logic [7:0] m [0:3];
  initial begin
    int fd = $fopen("probe_mem.hex", "w"); $fdisplay(fd, "11 22 33 44"); $fclose(fd);
    $readmemh("probe_mem.hex", m);
    if (m[2] == 8'h33) $display("PASS"); $finish;
  end
endmodule
