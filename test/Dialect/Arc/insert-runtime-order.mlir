// RUN: circt-opt %s --arc-insert-runtime | FileCheck %s

// The runtime models are emitted in the order of the models, not in the hash
// order of their names (which made the output differ from run to run).

// CHECK: arc.runtime.model @arcRuntimeModel_zeta "zeta"
// CHECK: arc.runtime.model @arcRuntimeModel_alpha "alpha"
// CHECK: arc.runtime.model @arcRuntimeModel_mu "mu"
// CHECK: arc.runtime.model @arcRuntimeModel_beta "beta"
// CHECK: arc.runtime.model @arcRuntimeModel_omega "omega"
// CHECK: arc.runtime.model @arcRuntimeModel_gamma "gamma"
// CHECK: arc.runtime.model @arcRuntimeModel_kappa "kappa"
// CHECK: arc.runtime.model @arcRuntimeModel_delta "delta"

arc.model @zeta io !hw.modty<input clk : i1> storageBytes 1 eval @zeta_eval {
^bb0(%arg0: !arc.storage):
  %in_clk = arc.root_input "clk", %arg0 {offset = 0 : i32} : (!arc.storage) -> !arc.state<i1>
}
func.func private @zeta_eval(!arc.storage)

arc.model @alpha io !hw.modty<input clk : i1> storageBytes 1 eval @alpha_eval {
^bb0(%arg0: !arc.storage):
  %in_clk = arc.root_input "clk", %arg0 {offset = 0 : i32} : (!arc.storage) -> !arc.state<i1>
}
func.func private @alpha_eval(!arc.storage)

arc.model @mu io !hw.modty<input clk : i1> storageBytes 1 eval @mu_eval {
^bb0(%arg0: !arc.storage):
  %in_clk = arc.root_input "clk", %arg0 {offset = 0 : i32} : (!arc.storage) -> !arc.state<i1>
}
func.func private @mu_eval(!arc.storage)

arc.model @beta io !hw.modty<input clk : i1> storageBytes 1 eval @beta_eval {
^bb0(%arg0: !arc.storage):
  %in_clk = arc.root_input "clk", %arg0 {offset = 0 : i32} : (!arc.storage) -> !arc.state<i1>
}
func.func private @beta_eval(!arc.storage)

arc.model @omega io !hw.modty<input clk : i1> storageBytes 1 eval @omega_eval {
^bb0(%arg0: !arc.storage):
  %in_clk = arc.root_input "clk", %arg0 {offset = 0 : i32} : (!arc.storage) -> !arc.state<i1>
}
func.func private @omega_eval(!arc.storage)

arc.model @gamma io !hw.modty<input clk : i1> storageBytes 1 eval @gamma_eval {
^bb0(%arg0: !arc.storage):
  %in_clk = arc.root_input "clk", %arg0 {offset = 0 : i32} : (!arc.storage) -> !arc.state<i1>
}
func.func private @gamma_eval(!arc.storage)

arc.model @kappa io !hw.modty<input clk : i1> storageBytes 1 eval @kappa_eval {
^bb0(%arg0: !arc.storage):
  %in_clk = arc.root_input "clk", %arg0 {offset = 0 : i32} : (!arc.storage) -> !arc.state<i1>
}
func.func private @kappa_eval(!arc.storage)

arc.model @delta io !hw.modty<input clk : i1> storageBytes 1 eval @delta_eval {
^bb0(%arg0: !arc.storage):
  %in_clk = arc.root_input "clk", %arg0 {offset = 0 : i32} : (!arc.storage) -> !arc.state<i1>
}
func.func private @delta_eval(!arc.storage)
