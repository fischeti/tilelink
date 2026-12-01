# Copyright 2026 Tim Fischer
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

# Times the netlist of `TOP` as if a flop drove every input and took every output: inputs from a
# flop's `QN` with no input delay, outputs into a flop's `D` with no output delay. A clock `X_clk_i`
# times the ports `X_*`; `clk_i` times the others; clocks are asynchronous to each other. Prints
# per path group the period it needs, in ps, and its ends. Inputs from the environment: `TOP`,
# `LIBS`, `OUT`.
# The ASAP7 libraries time some pins from outputs.
suppress_msg 1212
foreach l $::env(LIBS) { read_liberty $l }
read_verilog $::env(OUT)/netlist.v
link_design $::env(TOP)

set flop  DFFHQNx1_ASAP7_75t_R
set clks  [get_ports *clk_i]
set group {}
set prefixes {}
foreach c $clks {
  create_clock -name [get_name $c] -period 1000 $c
  set prefix [string range [get_name $c] 0 end-5]
  if {$prefix ne ""} { lappend prefixes $prefix }
}
# The ports whose name starts with one of `prefixes`, or with none of them.
proc with_prefix {ports prefixes {want 1}} {
  set keep {}
  foreach p $ports {
    set match 0
    foreach x $prefixes { if {[string match ${x}* [get_name $p]]} { set match 1 } }
    if {$match == $want} { lappend keep $p }
  }
  return $keep
}
foreach c $clks {
  set name   [get_name $c]
  set prefix [string range $name 0 end-5]
  if {$prefix eq ""} {
    set ins  [with_prefix [all_inputs -no_clocks] $prefixes 0]
    set outs [with_prefix [all_outputs] $prefixes 0]
  } else {
    set ins  [with_prefix [all_inputs -no_clocks] [list $prefix]]
    set outs [with_prefix [all_outputs] [list $prefix]]
  }
  set_input_delay 0 -clock $name $ins
  set_output_delay 0 -clock $name $outs
  lappend group -group $name
}
if {[llength $clks] > 1} { set_clock_groups -asynchronous {*}$group }
set_false_path -from [get_ports *rst_ni]
set_driving_cell -lib_cell $flop -pin QN [all_inputs -no_clocks]
set_load [get_property [get_lib_pins */$flop/D] capacitance] [all_outputs]

proc worst {name from to} {
  set ends {}
  if {[llength $from] && [llength $to]} {
    set ends [find_timing_paths -from $from -to $to -path_delay max -group_path_count 1]
  }
  if {[llength $ends] == 0} {
    puts "$name - - -"
    return
  }
  set e [lindex $ends 0]
  set period [expr {1000 - [sta::time_sta_ui [$e slack]]}]
  set from_pin [get_full_name [get_property $e startpoint]]
  set to_pin   [get_full_name [get_property $e endpoint]]
  puts [format "%s %.1f %s %s" $name $period $from_pin $to_pin]
}

worst reg2reg [all_registers -clock_pins] [all_registers -data_pins]
worst in2reg [all_inputs -no_clocks] [all_registers -data_pins]
worst reg2out [all_registers -clock_pins] [all_outputs]
worst in2out [all_inputs -no_clocks] [all_outputs]
