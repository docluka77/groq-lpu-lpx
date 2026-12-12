set design $::env(BLOCK)
set speed $::env(SPEED)
array set name {store groq_weight_store column weight_column newroot root_slice oldroot root_slice}
set std(ss) $::env(CORNERS)/sg13g2_stdcell_slow*
set std(tt) $::env(VIEWS)/sg13g2_stdcell_typ*
set std(ff) $::env(CORNERS)/sg13g2_stdcell_fast*
read_liberty [glob $std($speed).lib]
if {$design=="store"} {
    set ram(ss) $::env(SRAM_CORNERS)/*2048x64*slow*lib
    set ram(tt) $::env(VIEWS)/*2048x64*typ*lib
    set ram(ff) $::env(SRAM_CORNERS)/*2048x64*fast*lib
    read_liberty [glob $ram($speed)]
}
if {$design=="store"} { read_verilog conditioned.v } else { read_verilog column.v }
link_design $name($design)
create_clock -name core -period 20 [get_ports clk]
if {$design=="store"} {
    set_input_transition 0.100 [get_ports clk]
    set_propagated_clock [get_clocks core]
}
set_input_delay 0 -clock core [all_inputs -no_clock]
set_output_delay 0 -clock core [all_outputs]
set_input_transition 0.1 [all_inputs -no_clock]
set_load 0.005 [all_outputs]
report_checks -path_delay max -digits 4
report_checks -path_delay min -digits 4
report_worst_slack -max -digits 4
report_worst_slack -min -digits 4
if {$design=="store"} {
set fp [open "$design.$speed.pins" w]
foreach pattern {A_CLK A_MEN A_WEN A_REN A_DIN* A_ADDR*} {
 foreach pin [get_pins -hierarchical *$pattern] {
    set vertex [lindex [$pin vertices] 0]
    foreach edge {rise fall} {
        foreach bound {min max} {
            set v [sta::format_time [$vertex slew_corner $edge [sta::find_corner default] $bound] 8]
            puts $fp "[get_full_name $pin] $edge $bound $v"
        }
    }
 }
}
close $fp
}
puts STA_DONE
