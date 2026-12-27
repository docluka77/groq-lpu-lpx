// Compile only for the all-IHP profile. Count elaborated model instances,
// including unused addresses. No calls to the storage internals.
package native_ihp_counts;
    int unsigned data = 0;
    int unsigned ecc = 0;
endpackage

module native_ihp_data_probe;
    initial native_ihp_counts::data++;
endmodule

module native_ihp_ecc_probe;
    initial native_ihp_counts::ecc++;
endmodule

module native_ihp_check;
    localparam int PARAM = 8*2*2 + 16;
    localparam int FETCH = 8*16*3 + 8*3;
    localparam int SECDED = (8*2 + 4)*4*2;
    initial begin
        #1;
        $display("NATIVE_IHP_MODELS data=%0d ecc=%0d", native_ihp_counts::data, native_ihp_counts::ecc);
        if (native_ihp_counts::data != PARAM+FETCH+SECDED || native_ihp_counts::ecc != SECDED)
            $fatal(1, "native IHP model instance count mismatch");
    end
endmodule

bind RM_IHPSG13_1P_2048x64_c2_bm_bist native_ihp_data_probe count_data();
bind RM_IHPSG13_1P_4096x8_c3_bm_bist native_ihp_ecc_probe count_ecc();
bind tb_native_layer native_ihp_check check_models();
