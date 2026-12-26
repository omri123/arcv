// RUN: circt-opt %s --arc-sink-compares | FileCheck %s

// Four arguments receive `S == K` with the same K at both call sites: the arc
// takes S instead and compares itself. %d gets different constants at the
// two sites and %e is no compare: both stay arguments.
// CHECK-LABEL: arc.define @Chain(%arg0: i8, %arg1: i8, %arg2: i1, %arg3: i1, %arg4: i8, %arg5: i3)
// CHECK-DAG: comb.icmp bin eq %arg5, %c0_i3
// CHECK-DAG: comb.icmp bin eq %arg5, %c1_i3
// CHECK-DAG: comb.icmp bin eq %arg5, %c2_i3
// CHECK-DAG: comb.icmp bin ne %arg5, %c-3_i3
arc.define @Chain(%a: i8, %b: i8, %c: i1, %c0: i1, %c1: i1, %c2: i1, %n5: i1, %d: i1, %e: i8) -> i8 {
  %m3 = comb.mux %n5, %a, %e : i8
  %m2 = comb.mux %c2, %b, %m3 : i8
  %m1 = comb.mux %c1, %a, %m2 : i8
  %m0 = comb.mux %c0, %b, %m1 : i8
  %x = comb.mux %c, %m0, %a : i8
  %y = comb.mux %d, %x, %b : i8
  arc.output %y : i8
}

// The compares only the calls used are gone; %t == 1 has another user.
// CHECK-LABEL: arc.define @Caller
// CHECK-NOT: comb.icmp
// CHECK: [[D1:%.+]] = comb.icmp eq %arg0, %c3_i3
// CHECK-NEXT: [[T1:%.+]] = comb.icmp eq %arg1, %c1_i3
// CHECK-NEXT: [[D2:%.+]] = comb.icmp eq %arg1, %c-4_i3
// CHECK-NEXT: arc.call @Chain(%arg2, %arg3, %arg4, [[D1]], %arg5, %arg0)
// CHECK-NEXT: arc.call @Chain(%arg2, %arg3, %arg4, [[D2]], %arg5, %arg1)
// CHECK-NEXT: arc.output {{%.+}}, {{%.+}}, [[T1]]
arc.define @Caller(%s: i3, %t: i3, %a: i8, %b: i8, %c: i1, %e: i8) -> (i8, i8, i1) {
  %k0 = hw.constant 0 : i3
  %k1 = hw.constant 1 : i3
  %k2 = hw.constant 2 : i3
  %k3 = hw.constant 3 : i3
  %k4 = hw.constant 4 : i3
  %k5 = hw.constant 5 : i3
  %s0 = comb.icmp eq %s, %k0 : i3
  %s1 = comb.icmp eq %k1, %s : i3
  %s2 = comb.icmp eq %s, %k2 : i3
  %s5 = comb.icmp ne %s, %k5 : i3
  %s3 = comb.icmp eq %s, %k3 : i3
  %t0 = comb.icmp eq %t, %k0 : i3
  %t1 = comb.icmp eq %t, %k1 : i3
  %t2 = comb.icmp eq %t, %k2 : i3
  %t5 = comb.icmp ne %t, %k5 : i3
  %t4 = comb.icmp eq %t, %k4 : i3
  %r0 = arc.call @Chain(%a, %b, %c, %s0, %s1, %s2, %s5, %s3, %e) : (i8, i8, i1, i1, i1, i1, i1, i1, i8) -> i8
  %r1 = arc.call @Chain(%a, %b, %c, %t0, %t1, %t2, %t5, %t4, %e) : (i8, i8, i1, i1, i1, i1, i1, i1, i8) -> i8
  // A compare with another user stays in the caller.
  arc.output %r0, %r1, %t1 : i8, i8, i1
}

// Arcs used other than by `arc.call` are left alone.
// CHECK-LABEL: arc.define @Stateful(%arg0: i1, %arg1: i1, %arg2: i1, %arg3: i1)
arc.define @Stateful(%c0: i1, %c1: i1, %c2: i1, %c3: i1) -> i1 {
  %0 = comb.or %c0, %c1, %c2, %c3 : i1
  arc.output %0 : i1
}
hw.module @User(in %clk: !seq.clock, in %s: i2, out o: i1) {
  %k0 = hw.constant 0 : i2
  %k1 = hw.constant 1 : i2
  %k2 = hw.constant 2 : i2
  %k3 = hw.constant 3 : i2
  %c0 = comb.icmp eq %s, %k0 : i2
  %c1 = comb.icmp eq %s, %k1 : i2
  %c2 = comb.icmp eq %s, %k2 : i2
  %c3 = comb.icmp eq %s, %k3 : i2
  %0 = arc.state @Stateful(%c0, %c1, %c2, %c3) clock %clk latency 1 : (i1, i1, i1, i1) -> i1
  hw.output %0 : i1
}
