# The routed checkpoint and the input reports are checked by the launcher.
# Include alternate launch paths for endpoints with multiple short inputs.
set stages {}
set counts {}
foreach {corner margin delay} {tt 72 14.8 ss 104 21.0} {
    set cnt 0
    foreach suffix {min_nonpositive min_alternates} {
        set fp [open /base/${corner}_${suffix}.rpt r]
        while {[gets $fp line] >= 0} {
            set fields [regexp -all -inline {\S+} $line]
            if {[llength $fields] < 2 || [lindex $fields 0] eq "Startpoint"} {continue}
            if {[llength $fields] != 5} {error "Bad path $line"}
            lassign $fields src stype dst dtype slack
            if {![string is double -strict $slack]} {error "Bad slack $line"}
            if {$suffix eq "min_nonpositive"} {incr cnt}
            if {$stype eq "(input)"} {
                set key "port:$src"
                set reserve $margin
            } else {
                if {$slack > 3.0} {continue}
                if {![regexp {^(_[0-9]+_)/D$} $dst _ inst]} {error "Bad endpoint $dst"}
                set key "pin:$inst"
                set reserve [expr {$corner eq "tt" ? 35 : 48}]
            }
            set n [expr {int(ceil(($reserve-$slack)/$delay))}]
            if {![dict exists $stages $key] || $n > [dict get $stages $key]} {dict set stages $key $n}
        }
        close $fp
    }
    if {$cnt < 1 || $cnt >= 100000} {error "Invalid input path count $cnt"}
    puts "HOLD_INPUT $corner $cnt"
}
# Fallback for live neighbors hidden by the per-endpoint search limit.
# Bounds come from the earlier 6616bd0 experiment and are only used for
# missing bits. Preserve actual routed measurements where available.
set floors {
    c2c_deskew_done_i 34 c2c_nack_req_i 32 c2c_nack_seq_i 32
    c2c_retrain_req_i 34 c2c_rx_crc8_i 30 c2c_rx_ts1_seen_i 33
    c2c_rx_ts2_seen_i 35 c2c_rx_tx_timestamp_i 31
    csr_paddr_i 31 csr_penable_i 30 csr_psel_i 30 csr_pwrite_i 29 csr_pwdata_i 33
    dot_accum_clear_i 35 dot_accum_en_i 35 dot_act_scale_i 21 dot_act_stream_i 28
    dot_valid_i 39 dot_wt_scale_i 34 dot_wt_stream_i 26
    kv_in_addr_i 37 kv_in_bank_i 36 kv_in_hi_i 19 kv_in_lo_i 33 kv_in_valid_i 38
    phy_rx_frame_i 27 phy_rx_valid_i 26
    spec_bonus_tok_i 36 spec_logits_i 31 spec_token_ids_i 32 spec_rng_seed_step_i 14
    spec_tree_draft_prob_i 33 spec_tree_draft_tok_i 40 spec_tree_parent_i 40
    spec_tree_rand_u_i 35 spec_tree_target_prob_i 42 spec_valid_i 33
}
foreach p [$block getBTerms] {
    set name [$p getName]
    if {[$p getIoType] ne "INPUT" || ![regexp {^([a-z_0-9]+)(\[[0-9]+\])?$} $name _ field]} {continue}
    if {![dict exists $floors $field] || [dict exists $stages port:$name]} {continue}
    set net [$p getNet]
    if {$net eq "NULL" || ![llength [$net getITerms]]} {continue}
    dict set stages port:$name [dict get $floors $field]
}
