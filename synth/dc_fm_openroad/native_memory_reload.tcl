set_thread_count 1
read_lef /asap7/lef/asap7_tech_1x_201209.lef
define_corners tt ss
foreach part {lmem kv} {
    read_lef /$part/groq_native_$part.lef
    foreach corner {tt ss} {
        read_liberty -corner $corner /$part/groq_native_${part}_$corner.lib
    }
    set master [[ord::get_db] findMaster groq_native_$part]
    set n [llength [$master getMTerms]]
    if {($part eq "lmem" && $n!=748) || ($part eq "kv" && $n!=1041)} {error "pin count"}
    puts "RELOADED $part $n"
}
puts "ABSTRACT_LOAD_OK"
exit
