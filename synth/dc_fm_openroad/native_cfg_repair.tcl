if {![file exists /work/extraction.json]} {error "requires repaired hierarchical pins"}
puts "NATIVE_CHECKPOINT paired CFG 80 macros with setup and hold repair"
set_routing_layers -signal M2-M7 -clock M4-M7
set_global_routing_layer_adjustment M2-M7 0.25
check_placement
estimate_parasitics -placement
repair_timing -setup -max_passes 3 -repair_tns 100 -skip_buffer_removal
estimate_parasitics -placement
repair_design -max_wire_length 100 -slew_margin 35 -cap_margin 10
detailed_placement
check_placement
estimate_parasitics -placement
repair_timing -hold -hold_margin 125 -max_buffer_percent 95
detailed_placement
check_placement
estimate_parasitics -placement
report_worst_slack -max -digits 4
report_worst_slack -min -digits 4
