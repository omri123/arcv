// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
// :kind: design  :feature: packed union with struct members (instruction-format overlay)
typedef struct packed { logic [6:0] funct7; logic [4:0] rs2; logic [4:0] rs1; logic [2:0] funct3; logic [4:0] rd; logic [6:0] opcode; } rtype_t;
typedef struct packed { logic [11:0] imm; logic [4:0] rs1; logic [2:0] funct3; logic [4:0] rd; logic [6:0] opcode; } itype_t;
typedef union packed { logic [31:0] instr; rtype_t r; itype_t i; } instr_t;
module top(input logic clk, input logic [31:0] in, output logic [4:0] rd, output logic [11:0] imm);
  instr_t x;
  always_ff @(posedge clk) x <= instr_t'(in);
  assign rd = x.r.rd;
  assign imm = x.i.imm;
endmodule
