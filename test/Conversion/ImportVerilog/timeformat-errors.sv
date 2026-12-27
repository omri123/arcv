// RUN: circt-translate --import-verilog --verify-diagnostics --split-input-file %s
// REQUIRES: slang

module NonConstantSuffix;
  string s = " ns";
  // expected-error @below {{unsupported $timeformat suffix: not a constant string}}
  initial $timeformat(-9, 2, s, 10);
endmodule
