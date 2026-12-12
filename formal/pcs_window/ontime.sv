// All 16-bit timestamps and flight delays, including rollover. Check the
// background receive path without an explicit NIM instruction. A preexisting
// match has priority over an arriving frame on the single release port.
module ontime(input logic clk, rst_n, input logic [15:0] now_t, flight, stamp,
              input logic [127:0] data, input logic [7:0] crc,
              output logic bad, hit);
    logic present, crc_error, release_v;
    logic [127:0] stream;
    logic [15:0] target;
    groq_nim_realsync dut(
        .clk(clk),.rst_n(rst_n),.op_valid_i(1'b0),.nim_op_i('0),
        .realsync_aligned_time_i(now_t),.expected_flight_cycles_i(flight),
        .local_chip_id_i('0),.tx_dst_chip_i('0),.ugal_nonminimal_en_i(1'b0),
        .link_congested_i(1'b0),.local_stream_in_valid_i(1'b0),.local_stream_in_data_i('0),
        .local_stream_out_valid_o(present),.local_stream_out_data_o(stream),
        .c2c_rx_valid_i(1'b1),.c2c_rx_data_i(data),.c2c_rx_tx_timestamp_i(stamp),
        .c2c_rx_dst_chip_i('0),.c2c_rx_crc8_i(crc),.crc_err_o(crc_error),
        .deskew_release_valid_o(release_v),.deskew_released_target_cycle_o(target));
    logic [3:0] matching, saved_valid;
    logic [127:0] payload;
    logic check_out, sampled_error;
    for (genvar i=0;i<4;i++)
        assign matching[i] = dut.buf_valid[i] && dut.buf_target_cycle[i]==now_t;
    wire due = (stamp+flight==now_t) && !(|matching);
    assign hit = due && !crc_error && (&dut.buf_valid) && stamp>now_t;
    always_ff @(posedge clk) begin
        sampled_error <= due && (release_v!=!crc_error ||
                         (release_v && target!=now_t));
        check_out <= due && !crc_error;
        saved_valid <= dut.buf_valid;
        payload <= data;
    end
    assign bad = sampled_error || (check_out && (!present || stream!=payload ||
                                                saved_valid!=dut.buf_valid));
endmodule
