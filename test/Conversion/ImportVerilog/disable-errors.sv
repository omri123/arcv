// RUN: circt-translate --import-verilog --verify-diagnostics --split-input-file %s
// REQUIRES: slang
// UNSUPPORTED: valgrind

// `disable` statements that need process control are rejected.

module OtherProcess;
  int x;
  initial begin : worker
    #5 x = 1;
  end
  // expected-error @below {{unsupported `disable` of a block outside the procedure that contains it}}
  initial #1 disable worker;
endmodule

// -----

module Fork;
  int x;
  initial begin : b
    fork
      #5 x = 1;
    join_none
    // expected-error @below {{unsupported `disable` in a procedure that may start another process}}
    #1 disable b;
  end
endmodule

// -----

module TaskForks;
  int x;
  task automatic spawn();
    fork
      #5 x = 1;
    join_none
  endtask
  initial begin : b
    spawn();
    // expected-error @below {{unsupported `disable` in a procedure that may start another process}}
    #1 disable b;
  end
endmodule

// -----

module InTask;
  int x;
  task t();
    begin : tb
      x = 1;
      // expected-error @below {{unsupported `disable` outside a procedure body}}
      disable tb;
    end
  endtask
  initial t();
endmodule

// -----

module DisableTask;
  task t();
    #5;
  endtask
  initial begin
    // expected-error @below {{unsupported `disable` of a task}}
    disable t;
  end
endmodule
