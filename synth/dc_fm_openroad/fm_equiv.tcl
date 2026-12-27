# Synopsys Formality (X-2025.06) RTL vs Gate Netlist Formal Equivalence Check
# Environment variables: FM_TOP, FM_RTL_FILES, FM_GATE_NETLIST, FM_OUT, FM_LIB_MODE (dc_db | sg13_v), FM_PARAMS (optional)
if {[info exists ::env(GROQ_SYN_ROOT)]} {
    set syn_root $::env(GROQ_SYN_ROOT)
} elseif {[info exists ::env(SYNOPSYS)]} {
    set syn_root $::env(SYNOPSYS)
}
if {$::env(FM_LIB_MODE) eq "dc_db" && (![info exists syn_root] || ![file readable "$syn_root/libraries/syn/class.db"])} {
    puts stderr "Set GROQ_SYN_ROOT to the DC installation containing libraries/syn/class.db"
    exit 1
}
set top $::env(FM_TOP)
set out_dir $::env(FM_OUT)
set lib_mode $::env(FM_LIB_MODE)
file mkdir $out_dir

# Respect a launcher pinned to a single logical CPU.
if {[info exists ::env(OR_CPUS)] && [string is integer -strict $::env(OR_CPUS)]} {
    set_host_options -max_cores 1
} else {
    set_host_options -max_cores 2
}
set search_path [list . rtl sram_ip]
set hdlin_sverilog_std 2017
set hdlin_auto_top false
set verification_failing_point_limit 20
set verification_inversion_push true
set sv_files [split $::env(FM_RTL_FILES) " "]
if {$top eq "groq_lpu_imem" && $lib_mode eq "asap7_v"} {
    # Scope this front-end diagnostic to the proven eight-row implementation.
    # Keep the normal priority interpretation. Do not add assumptions on PC
    # or on storage. The row proof uses the real enables for all eight slices.
    if {$::env(FM_PARAMS) ne "P_DEPTH=8" || ![file isfile row_proof/result]} {
        puts stderr "Missing IMEM row exclusivity proof"
        exit 1
    }
    set fd [open row_proof/result r]
    set row_status [gets $fd]
    close $fd
    if {$row_status ne "IMEM_ROWS_PROVEN slices=8 depth=8"} {exit 1}
    puts $row_status
    set hdlin_ignore_parallel_case true
    set_mismatch_message_filter -warn FMR_ELAB-116
}


# Reference container (RTL) — optional DC SVF guidance for DesignWare multipliers
if {[info exists ::env(FM_SVF)] && $::env(FM_SVF) ne ""} {
    set synopsys_auto_setup true
    set_svf $::env(FM_SVF)
} else {
    set synopsys_auto_setup false
    if {[info exists ::env(FM_MERGE_DUP_REGS)] && $::env(FM_MERGE_DUP_REGS) eq "1"} {
        set verification_merge_duplicated_registers true
    }
}
# Optional multi-level bottom-up hierarchical verification:
# FM_HIER_LEAF can list one or more space-separated sub-modules in bottom-up
# order (e.g. "groq_mxm_mul8s groq_mxm_col_int8"). Each level is proven 100%
# gate-equivalent before being composed as a verified boundary into the next.
if {[info exists ::env(FM_HIER_LEAF)] && $::env(FM_HIER_LEAF) ne ""} {
    set leaves [split $::env(FM_HIER_LEAF) " "]
    set proven {}
    foreach leaf $leaves {
        if {$leaf eq ""} { continue }
        read_sverilog -r -define {SYNTHESIS} $sv_files
        foreach p $proven { set_black_box "r:/WORK/$p" }
        set_top "r:/WORK/$leaf"
        if {$lib_mode eq "dc_db"} {
            read_db -i "$syn_root/libraries/syn/class.db"
        } elseif {$lib_mode eq "sg13_v"} {
            read_verilog -i $::env(FM_SG13_FUNC_V)
        } elseif {$lib_mode eq "asap7_v"} {
            foreach vf [split $::env(FM_ASAP7_STD_V) " "] {
                if {$vf ne ""} { read_verilog -i $vf }
            }
        }
        read_verilog -i $::env(FM_GATE_NETLIST)
        foreach p $proven { set_black_box "i:/WORK/$p" }
        set_top "i:/WORK/$leaf"
        match
        set leaf_status [verify]
        if {$leaf_status != 1} {
            puts "FM_EQUIV_LEAF_FAIL leaf=$leaf status=$leaf_status"
            exit 1
        }
        puts "FM_EQUIV_LEAF_PASS leaf=$leaf"
        lappend proven $leaf
        setup
        remove_container -all
    }
    # Now verify parent top composing all already-proven sub-module boundaries
    read_sverilog -r -define {SYNTHESIS} $sv_files
    foreach p $proven { set_black_box "r:/WORK/$p" }
    if {[info exists ::env(FM_PARAMS)] && $::env(FM_PARAMS) ne ""} {
        set_top -parameter $::env(FM_PARAMS) "r:/WORK/$top"
    } else {
        set_top "r:/WORK/$top"
    }
    if {$lib_mode eq "dc_db"} {
        read_db -i "$syn_root/libraries/syn/class.db"
    } elseif {$lib_mode eq "sg13_v"} {
        read_verilog -i $::env(FM_SG13_FUNC_V)
    }
    read_verilog -i $::env(FM_GATE_NETLIST)
    foreach p $proven { set_black_box "i:/WORK/$p" }
    set_top "i:/WORK/$top"
} else {
    read_sverilog -r -define {SYNTHESIS} $sv_files
    if {[info exists ::env(FM_PARAMS)] && $::env(FM_PARAMS) ne ""} {
        set_top -parameter $::env(FM_PARAMS) "r:/WORK/$top"
    } else {
        set_top "r:/WORK/$top"
    }

    # Implementation container (Gate Netlist)
    if {$lib_mode eq "dc_db"} {
        read_db -i "$syn_root/libraries/syn/class.db"
    } elseif {$lib_mode eq "sg13_v"} {
        if {[info exists ::env(FM_SG13_FUNC_V)] && $::env(FM_SG13_FUNC_V) ne ""} {
            read_verilog -i $::env(FM_SG13_FUNC_V)
        } else {
            read_verilog -i -define {FUNCTIONAL} "$::env(VIEWS)/sg13g2_stdcell.v"
        }
    } elseif {$lib_mode eq "asap7_v"} {
        foreach vf [split $::env(FM_ASAP7_STD_V) " "] {
            if {$vf eq ""} { continue }
            if {$top eq "groq_sram_macro_sp"} {
                # Match the cell instances, including the re-encoded March FSM.
                read_verilog -i -tech $vf
            } else {
                read_verilog -i $vf
            }
        }
    }
    read_verilog -i $::env(FM_GATE_NETLIST)
    set_top "i:/WORK/$top"
}

# Explicit 2D-to-1D packed port mapping for modules with 2D packed SV ports
set ref_name $top
if {[info exists ::env(FM_PARAMS)] && $::env(FM_PARAMS) ne ""} {
    set p_clean $::env(FM_PARAMS)
    regsub -all {=} $p_clean "" p_clean
    regsub -all {,} $p_clean "_" p_clean
    set ref_name "${top}_${p_clean}"
}
set ref_path "r:/WORK/${ref_name}"
set impl_path "i:/WORK/${top}"
if {$top eq "groq_mxm_zero_select" && $lib_mode eq "asap7_v"} {
    # Yosys flattens each [15:0][127:0] stream array. DC carries
    # this correspondence in the native SVF for the class.db check.
    foreach bus {east_i west_i} {
        for {set s 0} {$s < 16} {incr s} {
            for {set b 0} {$b < 128} {incr b} {
                set idx [expr {$s * 128 + $b}]
                set_user_match -type port "${ref_path}/${bus}\[$s\]\[$b\]" "${impl_path}/${bus}\[$idx\]"
            }
        }
    }
} elseif {$top eq "groq_lpu_imem" && $lib_mode eq "asap7_v"} {
    # Same 8-slice packed interfaces as the ICU. The write port is 1-D.
    foreach {bus width} {pc_slice_i 16 pc_row_i 8 bundle_o 144} {
        for {set s 0} {$s < 8} {incr s} {
            for {set b 0} {$b < $width} {incr b} {
                set idx [expr {$s * $width + $b}]
                set_user_match -type port "${ref_path}/${bus}\[$s\]\[$b\]" "${impl_path}/${bus}\[$idx\]"
            }
        }
    }
} elseif {$top eq "groq_icu_slice"} {
    for {set s 0} {$s < 8} {incr s} {
        for {set b 0} {$b < 8} {incr b} {
            set idx [expr {$s * 8 + $b}]
            set_user_match -type port "${ref_path}/pc_row_o\[$s\]\[$b\]" "${impl_path}/pc_row_o\[$idx\]"
        }
        for {set b 0} {$b < 144} {incr b} {
            set idx [expr {$s * 144 + $b}]
            set_user_match -type port "${ref_path}/imem_vliw_bundle_i\[$s\]\[$b\]"  "${impl_path}/imem_vliw_bundle_i\[$idx\]"
            set_user_match -type port "${ref_path}/slice_vliw_bundle_o\[$s\]\[$b\]" "${impl_path}/slice_vliw_bundle_o\[$idx\]"
        }
        for {set b 0} {$b < 16} {incr b} {
            set idx [expr {$s * 16 + $b}]
            set_user_match -type port "${ref_path}/pc_slice_o\[$s\]\[$b\]"        "${impl_path}/pc_slice_o\[$idx\]"
            set_user_match -type port "${ref_path}/slice_nop_timer_o\[$s\]\[$b\]" "${impl_path}/slice_nop_timer_o\[$idx\]"
        }
    }
} elseif {$top eq "groq_head_reduce"} {
    for {set s 0} {$s < 8} {incr s} {
        for {set b 0} {$b < 3} {incr b} {
            set idx [expr {$s * 3 + $b}]
            set_user_match -type port "${ref_path}/src_i\[$s\]\[$b\]" "${impl_path}/src_i\[$idx\]"
        }
        for {set b 0} {$b < 32} {incr b} {
            set idx [expr {$s * 32 + $b}]
            set_user_match -type port "${ref_path}/tag_i\[$s\]\[$b\]" "${impl_path}/tag_i\[$idx\]"
        }
        for {set b 0} {$b < 128} {incr b} {
            set idx [expr {$s * 128 + $b}]
            set_user_match -type port "${ref_path}/data_i\[$s\]\[$b\]" "${impl_path}/data_i\[$idx\]"
        }
    }
    for {set s 0} {$s < 32} {incr s} {
        for {set b 0} {$b < 32} {incr b} {
            set idx [expr {$s * 32 + $b}]
            set_user_match -type port "${ref_path}/logits_o\[$s\]\[$b\]" "${impl_path}/logits_o\[$idx\]"
        }
    }
}

if {$top in {groq_sram_macro_sp groq_nim_realsync} && $lib_mode eq "asap7_v"} {
    source pairs.tcl
}
match
report_matched_points > "$out_dir/matched.rpt"
report_unmatched_points > "$out_dir/unmatched.rpt"
# Optional wall budget for diagnostic runs. A partial proof remains a failure.
if {[info exists ::env(GROQ_FM_VERIFY_LIMIT)]} {
    set verification_timeout_limit $::env(GROQ_FM_VERIFY_LIMIT)
    printvar verification_timeout_limit
}
set status [verify]
report_failing_points > "$out_dir/failing.rpt"
report_passing_points > "$out_dir/passing.rpt"
if {[info exists ::env(GROQ_FM_VERIFY_LIMIT)]} {
    report_aborted_points > "$out_dir/aborted.rpt"
    report_unverified_points > "$out_dir/unverified.rpt"
}

if {$status == 1} {
    puts "FM_EQUIV_PASS top=$top mode=$lib_mode"
    exit 0
} else {
    puts "FM_EQUIV_FAIL top=$top mode=$lib_mode status=$status"
    exit 1
}
