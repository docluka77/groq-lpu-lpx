# Report timing paths only after binding the two complete Liberty sets.
define_corners tt ss
foreach corner {tt ss} {
    set libs [lsort [glob "$::env(OR_ASAP7_PDK)/lib_unpacked/*_RVT_[string toupper $corner]_nldm*.lib"]]
    if {[llength $libs] != 5} {error "Unexpected Liberty set"}
    foreach lib $libs {read_liberty -corner $corner $lib}
}
read_verilog $::env(OR_NETLIST)
link_design groq_lpu_chip_top
read_sdc map.sdc
check_setup -verbose -no_clock -unconstrained_endpoints -multiple_clock -loops > coverage.rpt
foreach c {tt ss} {
    foreach group {core host_clk} {
        foreach delay {max min} {
            set stem ${c}_${group}_${delay}
            report_checks -corner $c -path_group $group -path_delay $delay -digits 4 -no_line_splits \
                -fields {slew capacitance input_pin net} > ${stem}.rpt
            report_checks -corner $c -path_group $group -path_delay $delay -digits 4 -no_line_splits \
                -group_count 131072 -endpoint_count 1 -format summary > ${stem}_endpoints.rpt
        }
    }
    foreach check {max_slew max_capacitance} {
        report_check_types -corner $c -$check -digits 4 -no_line_splits > ${c}_${check}_worst.rpt
        report_check_types -corner $c -$check -digits 4 -no_line_splits -violators > ${c}_${check}.rpt
    }
}
puts "ASAP7_GROUP_STA_DONE"
exit
