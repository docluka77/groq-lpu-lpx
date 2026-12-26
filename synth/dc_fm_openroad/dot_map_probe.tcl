# DOT-only nominal boundary, ideal core clock, zero placement and wire RC.
define_corners tt ss
foreach c {tt ss} {
    set libs [lsort [glob "$::env(ASAP7_PDK)/lib_unpacked/*_RVT_[string toupper $c]_nldm*.lib"]]
    if {[llength $libs] != 5} {error "Expected five libraries at $c"}
    foreach lib $libs {read_liberty -corner $c $lib}
}
read_verilog buffered.v
link_design groq_mxfp8_nvfp4_dot_engine
report_units
create_clock -period 1200 -name core [get_ports clk]
set data {}
foreach p [all_inputs] {
    if {[get_full_name $p] ni {clk rst_n}} {lappend data $p}
}
if {[llength $data] != 279 || [llength [all_outputs]] != 105} {error "Incomplete DOT interface"}
set_case_analysis 1 [get_ports rst_n]
set_input_delay -clock core 120 $data
set_driving_cell -lib_cell BUFx2_ASAP7_75t_R -pin Y -input_transition_rise 0 -input_transition_fall 0 $data
set_output_delay -clock core 120 [all_outputs]
set_load -pin_load 5 [all_outputs]
write_sdc map.sdc
check_setup -verbose -no_clock -unconstrained_endpoints -multiple_clock -loops > coverage.rpt
foreach c {tt ss} {
    foreach delay {max min} {
        set stem ${c}_${delay}
        report_checks -corner $c -path_group core -path_delay $delay -digits 4 -no_line_splits \
            -fields {slew capacitance input_pin net} > ${stem}.rpt
        report_checks -corner $c -path_group core -path_delay $delay -digits 4 -no_line_splits \
            -group_count 131072 -endpoint_count 1 -format summary > ${stem}_endpoints.rpt
    }
    foreach limit {max_slew max_capacitance} {
        report_check_types -corner $c -$limit -digits 4 -no_line_splits > ${c}_${limit}_worst.rpt
        report_check_types -corner $c -$limit -digits 4 -no_line_splits -violators > ${c}_${limit}.rpt
    }
}
puts "DOT_PROBE_STA_DONE"
exit
