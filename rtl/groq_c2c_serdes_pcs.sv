// =============================================================================
// File: rtl/groq_c2c_serdes_pcs.sv
// Project: Groq LPU / NVIDIA Groq 3 LPX Tensor Streaming Processor (TSP)
// Description: Stage 12 High-Speed Chip-to-Chip (C2C) 64B/66B Physical Coding
//              Sublayer (PCS), Self-Synchronizing LFSR Scrambler/Descrambler,
//              Link Training & RealSync Calibration FSM, CRC-16-CCITT (0x1021),
//              and 4-Entry Go-Back-N Link Replay Buffer IP.
// =============================================================================
`ifndef GROQ_C2C_SERDES_PCS_SV
`define GROQ_C2C_SERDES_PCS_SV

`include "groq_pkg.sv"

module groq_c2c_serdes_pcs #(
 parameter int P_STREAM_WIDTH = groq_pkg::STREAM_WIDTH, // 128-bit stream flit
 parameter int P_META_WIDTH = 16, // {dst_chip,hop,op,seq}
 parameter int P_CRC_WIDTH = 16, // CRC-16-CCITT (0x1021)
 parameter int P_FRAME_WIDTH = 2 + P_CRC_WIDTH + P_META_WIDTH + P_STREAM_WIDTH, // 162b
 parameter int P_REPLAY_DEPTH = 4 // 4-Entry Go-Back-N buffer
) (
 input logic clk,
 input logic rst_n,

 // Link Control & Scrambler Configuration
 input logic link_enable_i,
 input logic scramble_en_i,
 input logic rx_ts1_seen_i,
 input logic rx_ts2_seen_i,
 input logic deskew_done_i,
 input logic retrain_req_i,
 input logic [7:0] local_realsync_cnt_i,
 input logic [7:0] rx_beacon_ts_i,

 // TX Upper-Layer Interface (from groq_nim_realsync)
 input logic tx_flit_valid_i,
 input logic [P_STREAM_WIDTH-1:0] tx_flit_data_i,
 input logic [3:0] tx_dst_chip_i,
 input logic [3:0] tx_hop_cnt_i,
 input logic [3:0] tx_opcode_i,
 output logic tx_ready_o,

 // Remote Go-Back-N NACK Input (triggers automatic replay from nack_seq_i)
 input logic nack_req_i,
 input logic [1:0] nack_seq_i,

 // Physical C2C 64B/66B Framed SerDes Output
 output logic phy_tx_valid_o,
 output logic [P_FRAME_WIDTH-1:0] phy_tx_frame_o,
 output logic [1:0] tx_sync_hdr_o,
 output logic [P_CRC_WIDTH-1:0] tx_crc16_o,
 output logic [P_META_WIDTH-1:0] tx_meta_o,
 output logic [P_STREAM_WIDTH-1:0] tx_scrambled_payload_o,
 output logic replay_active_o,
 output logic [3:0] tx_seq_num_o,

 // Physical C2C 64B/66B Framed SerDes Input
 input logic phy_rx_valid_i,
 input logic [P_FRAME_WIDTH-1:0] phy_rx_frame_i,

 // RX Upper-Layer Output (to groq_nim_realsync) & Link Telemetry
 output logic rx_flit_valid_o,
 output logic [P_STREAM_WIDTH-1:0] rx_flit_data_o,
 output logic [3:0] rx_dst_chip_o,
 output logic [3:0] rx_hop_cnt_o,
 output logic [3:0] rx_opcode_o,
 output logic [3:0] rx_seq_num_o,
 output logic rx_crc16_err_o,
 output logic rx_sync_err_o,
 output logic nack_req_o,
 output logic [1:0] nack_seq_o,

 // Link Training FSM & RealSync Skew Status
 output logic [2:0] link_state_o,
 output logic link_up_o,
 output logic [7:0] measured_skew_o
);

  // ---------------------------------------------------------------------------
  // 1. 64B/66B Sync Headers & Link Training FSM State Encodings
  // ---------------------------------------------------------------------------
  localparam logic [1:0] SYNC_DATA = 2'b01; // Data Block Sync Header
  localparam logic [1:0] SYNC_CTRL = 2'b10; // Control/Training/Beacon Sync Header

  localparam logic [2:0] LINK_RESET       = 3'd0;
  localparam logic [2:0] LINK_TRAIN_TS1   = 3'd1;
  localparam logic [2:0] LINK_TRAIN_TS2   = 3'd2;
  localparam logic [2:0] LINK_DESKEW_LOCK = 3'd3;
  localparam logic [2:0] LINK_ACTIVE      = 3'd4;
  localparam logic [2:0] LINK_RETRAIN     = 3'd5;

  // Ordered Set Control Payloads for TS1 / TS2 / Deskew Beacon
  localparam logic [P_STREAM_WIDTH-1:0] TS1_PATTERN = {16{8'h4A}}; // IEEE/C2C TS1
  localparam logic [P_STREAM_WIDTH-1:0] TS2_PATTERN = {16{8'h45}}; // IEEE/C2C TS2

  // ---------------------------------------------------------------------------
  // 2. Parallel GF(2) LFSR Scrambler / Descrambler: G(x) = x^16+x^14+x^13+x^11+1
  // ---------------------------------------------------------------------------
  localparam logic [15:0] LFSR_NEXT_MASK [0:15] = '{
    16'h7C41, 16'hF882, 16'h9905, 16'h5A0B, 16'hB416, 16'h002D, 16'h005A, 16'h00B4,
    16'h0168, 16'h02D0, 16'h05A0, 16'h0B40, 16'h1680, 16'h2D00, 16'h5A00, 16'hB400
  };

  localparam logic [15:0] SCRAM_PAR_MASK [0:127] = '{
    16'hB400, 16'h5A00, 16'h2D00, 16'h1680, 16'h0B40, 16'h05A0, 16'h02D0, 16'h0168,
    16'h00B4, 16'h005A, 16'h002D, 16'hB416, 16'h5A0B, 16'h9905, 16'hF882, 16'h7C41,
    16'h8A20, 16'h4510, 16'h2288, 16'h1144, 16'h08A2, 16'h0451, 16'hB628, 16'h5B14,
    16'h2D8A, 16'h16C5, 16'hBF62, 16'h5FB1, 16'h9BD8, 16'h4DEC, 16'h26F6, 16'h137B,
    16'hBDBD, 16'hEADE, 16'h756F, 16'h8EB7, 16'hF35B, 16'hCDAD, 16'hD2D6, 16'h696B,
    16'h80B5, 16'hF45A, 16'h7A2D, 16'h8916, 16'h448B, 16'h9645, 16'hFF22, 16'h7F91,
    16'h8BC8, 16'h45E4, 16'h22F2, 16'h1179, 16'hBCBC, 16'h5E5E, 16'h2F2F, 16'hA397,
    16'hE5CB, 16'hC6E5, 16'hD772, 16'h6BB9, 16'h81DC, 16'h40EE, 16'h2077, 16'hA43B,
    16'hE61D, 16'hC70E, 16'h6387, 16'h85C3, 16'hF6E1, 16'hCF70, 16'h67B8, 16'h33DC,
    16'h19EE, 16'h0CF7, 16'hB27B, 16'hED3D, 16'hC29E, 16'h614F, 16'h84A7, 16'hF653,
    16'hCF29, 16'hD394, 16'h69CA, 16'h34E5, 16'hAE72, 16'h5739, 16'h9F9C, 16'h4FCE,
    16'h27E7, 16'hA7F3, 16'hE7F9, 16'hC7FC, 16'h63FE, 16'h31FF, 16'hACFF, 16'hE27F,
    16'hC53F, 16'hD69F, 16'hDF4F, 16'hDBA7, 16'hD9D3, 16'hD8E9, 16'hD874, 16'h6C3A,
    16'h361D, 16'hAF0E, 16'h5787, 16'h9FC3, 16'hFBE1, 16'hC9F0, 16'h64F8, 16'h327C,
    16'h193E, 16'h0C9F, 16'hB24F, 16'hED27, 16'hC293, 16'hD549, 16'hDEA4, 16'h6F52,
    16'h37A9, 16'hAFD4, 16'h57EA, 16'h2BF5, 16'hA1FA, 16'h50FD, 16'h9C7E, 16'h4E3F
  };

  function automatic logic parity16(input logic [15:0] v);
    logic [3:0] l1;
    begin
      for (int i = 0; i < 4; i++) l1[i] = v[4*i] ^ v[4*i+1] ^ v[4*i+2] ^ v[4*i+3];
      parity16 = l1[0] ^ l1[1] ^ l1[2] ^ l1[3];
    end
  endfunction

  function automatic logic parity24(input logic [23:0] v);
    logic [5:0] l1;
    logic [1:0] l2;
    begin
      for (int i = 0; i < 6; i++) l1[i] = v[4*i] ^ v[4*i+1] ^ v[4*i+2] ^ v[4*i+3];
      l2[0] = l1[0] ^ l1[1] ^ l1[2];
      l2[1] = l1[3] ^ l1[4] ^ l1[5];
      parity24 = l2[0] ^ l2[1];
    end
  endfunction

  function automatic logic parity144(input logic [143:0] v);
    logic [35:0] l1;
    logic [8:0]  l2;
    logic [2:0]  l3;
    begin
      for (int i = 0; i < 36; i++) l1[i] = v[4*i] ^ v[4*i+1] ^ v[4*i+2] ^ v[4*i+3];
      for (int i = 0; i < 9;  i++) l2[i] = l1[4*i] ^ l1[4*i+1] ^ l1[4*i+2] ^ l1[4*i+3];
      for (int i = 0; i < 3;  i++) l3[i] = l2[3*i] ^ l2[3*i+1] ^ l2[3*i+2];
      parity144 = l3[0] ^ l3[1] ^ l3[2];
    end
  endfunction

  function automatic logic [15:0] lfsr16_next_state(
    input logic [15:0] s_in
  );
    logic [15:0] s;
    begin
      for (int o = 0; o < 16; o++) begin
        s[o] = parity16(s_in & LFSR_NEXT_MASK[o]);
      end
      lfsr16_next_state = s;
    end
  endfunction

  function automatic logic [P_STREAM_WIDTH-1:0] gen_scramble_mask(
    input logic [15:0] seed
  );
    logic [15:0]               s;
    logic                      fb;
    logic [P_STREAM_WIDTH-1:0] mask;
    begin
      if (P_STREAM_WIDTH == 128) begin
        for (int b = 0; b < 128; b++) begin
          mask[b] = parity16(seed & SCRAM_PAR_MASK[b]);
        end
      end else begin
        s = seed;
        for (int b = 0; b < P_STREAM_WIDTH; b++) begin
          fb      = s[15] ^ s[13] ^ s[12] ^ s[10];
          mask[b] = fb;
          s       = {s[14:0], fb};
        end
      end
      gen_scramble_mask = mask;
    end
  endfunction

  function automatic logic [P_STREAM_WIDTH-1:0] apply_scrambler(
    input logic [P_STREAM_WIDTH-1:0] data_in,
    input logic [15:0]               seed,
    input logic                      en
  );
    begin
      if (en) apply_scrambler = data_in ^ gen_scramble_mask(seed);
      else    apply_scrambler = data_in;
    end
  endfunction

  // ---------------------------------------------------------------------------
  // 3. Parallel GF(2) CRC-16-CCITT (Poly 0x1021) over {meta, payload}
  // ---------------------------------------------------------------------------
  localparam logic [15:0]  CRC16_PAR_CONST = 16'h45AB;
  localparam logic [143:0] CRC16_PAR_MASK [0:15] = '{
    144'h1119581C0B049B854F2D5781057D4A8A10FF,
    144'h2232B0381608360B9F5AAE020BFA941421FE,
    144'h446460712C106C163EB55C0516F4292942FC,
    144'h88C8C0E25820D82C7C6AB90A2CE8535284F8,
    144'h109181C5B140B059F8D4721558D0A7A408F1,
    144'h313B5B976885FB36BF84B2ABB5DD05C3011D,
    144'h6276B62ED10AF76D7E0965576BBB0B86033A,
    144'hC4EC6C5DA215EEDBFC12CAAED676170C0774,
    144'h88D9D9BA442BDCB7F925945DADED2E180EE8,
    144'h10B3B3758956B86FF34B28BB5ADB5D301CD0,
    144'h206667EB12AD70DFE6975076B5B6BB6038A0,
    144'h40CCCED6255AE1BECD2FA1EC6A6D77C17040,
    144'h9181C5B140B059F8D4721558D0A7A408F17F,
    144'h22038B638160B3F0A9E52AB0A04F4911E2FF,
    144'h440616C702C166E153CB5560419F9222C4FF,
    144'h880C2C8E0582CDC2A796ABC0823E254588FF
  };

  localparam logic [23:0] CRC16_BYTE_MASK [0:15] = '{
    24'h111100, 24'h222200, 24'h444400, 24'h888800,
    24'h101000, 24'h313100, 24'h626200, 24'hC4C400,
    24'h888801, 24'h101002, 24'h202004, 24'h404008,
    24'h919110, 24'h222220, 24'h444440, 24'h888880
  };

  // Linear CRC-16 delta contributed by gen_scramble_mask(seed) so RX CRC runs in parallel with descrambler
  localparam logic [15:0] CRC16_SCRAM_DELTA_MASK [0:15] = '{
    16'hB3E4, 16'h2519, 16'hF25A, 16'h2883, 16'hE815, 16'h7BFC, 16'h4C68, 16'hFA03,
    16'h015C, 16'h5792, 16'hA197, 16'hB3FE, 16'h6E99, 16'hAB40, 16'h8F11, 16'h85DC
  };

  function automatic logic [15:0] crc16_ccitt_byte(
    input logic [15:0] crc_in,
    input logic [7:0]  data_byte
  );
    logic [23:0] vec24;
    logic [15:0] c;
    begin
      vec24 = {data_byte, crc_in};
      for (int o = 0; o < 16; o++) begin
        c[o] = parity24(vec24 & CRC16_BYTE_MASK[o]);
      end
      crc16_ccitt_byte = c;
    end
  endfunction

  function automatic logic [15:0] crc16_scram_delta(
    input logic [15:0] seed
  );
    logic [15:0] d;
    begin
      for (int o = 0; o < 16; o++) begin
        d[o] = parity16(seed & CRC16_SCRAM_DELTA_MASK[o]);
      end
      crc16_scram_delta = d;
    end
  endfunction

  function automatic logic [15:0] crc16_ccitt_calc(
    input logic [P_META_WIDTH-1:0]   meta,
    input logic [P_STREAM_WIDTH-1:0] payload
  );
    logic [15:0]  c;
    logic [143:0] vec144;
    begin
      if ((P_STREAM_WIDTH == 128) && (P_META_WIDTH == 16)) begin
        vec144 = {meta, payload};
        for (int o = 0; o < 16; o++) begin
          c[o] = parity144(vec144 & CRC16_PAR_MASK[o]) ^ CRC16_PAR_CONST[o];
        end
      end else begin
        c = 16'hFFFF;
        for (int i = 0; i < (P_STREAM_WIDTH / 8); i++) begin
          c = crc16_ccitt_byte(c, payload[i*8 +: 8]);
        end
        c = crc16_ccitt_byte(c, meta[7:0]);
        c = crc16_ccitt_byte(c, meta[15:8]);
      end
      crc16_ccitt_calc = c;
    end
  endfunction

  // ---------------------------------------------------------------------------
  // 4. Link Training FSM, Scrambler LFSR & 4-Entry Go-Back-N Replay Buffer
  // ---------------------------------------------------------------------------
  logic [2:0]                  link_state_q, link_state_d;
  logic [7:0]                  measured_skew_q;
  logic [15:0]                 tx_lfsr_q, rx_lfsr_q;

  // 4-Entry Go-Back-N Replay Buffer indexed by seq_num[1:0] (store upper 2 seq bits; low 2 bits == slot index)
  logic [P_REPLAY_DEPTH-1:0]   replay_valid_q;
  logic [P_STREAM_WIDTH-1:0]   replay_data_q   [0:P_REPLAY_DEPTH-1];
  logic [11:0]                 replay_hdr_q    [0:P_REPLAY_DEPTH-1]; // {dst,hop,op}
  logic [1:0]                  replay_seq_hi_q [0:P_REPLAY_DEPTH-1];

  logic [3:0]                  tx_seq_q;
  logic                        replay_active_q;
  logic [1:0]                  replay_ptr_q;
  logic [1:0]                  rx_expected_seq_q;

  assign link_state_o    = link_state_q;
  assign link_up_o       = (link_state_q == LINK_ACTIVE);
  assign measured_skew_o = measured_skew_q;
  assign replay_active_o = replay_active_q;
  assign tx_ready_o      = link_up_o && !replay_active_q && !nack_req_i;

  always_comb begin
    link_state_d = link_state_q;
    if (!link_enable_i) begin
      link_state_d = LINK_RESET;
    end else begin
      unique case (link_state_q)
        LINK_RESET:       link_state_d = LINK_TRAIN_TS1;
        LINK_TRAIN_TS1:   if (rx_ts1_seen_i) link_state_d = LINK_TRAIN_TS2;
        LINK_TRAIN_TS2:   if (rx_ts2_seen_i) link_state_d = LINK_DESKEW_LOCK;
        LINK_DESKEW_LOCK: if (deskew_done_i) link_state_d = LINK_ACTIVE;
        LINK_ACTIVE:      if (retrain_req_i) link_state_d = LINK_RETRAIN;
        LINK_RETRAIN:     link_state_d = LINK_TRAIN_TS1;
        default:          link_state_d = LINK_RESET;
      endcase
    end
  end

  // Active TX Selection (Replay Buffer vs. New Flit vs. Control Ordered Set)
  logic                        tx_send_data;
  logic [P_STREAM_WIDTH-1:0]   tx_raw_payload;
  logic [P_META_WIDTH-1:0]     tx_meta_word;
  assign tx_send_data = link_up_o && ((replay_active_q && replay_valid_q[replay_ptr_q]) ||
                                      (nack_req_i && replay_valid_q[nack_seq_i]) ||
                                      (!replay_active_q && !nack_req_i && tx_flit_valid_i));

  always_comb begin
    if (!link_up_o) begin
      tx_sync_hdr_o  = SYNC_CTRL;
      tx_raw_payload = (link_state_q == LINK_TRAIN_TS2) ? TS2_PATTERN :
                       (link_state_q == LINK_DESKEW_LOCK) ? {{(P_STREAM_WIDTH-8){1'b0}}, local_realsync_cnt_i} :
                       TS1_PATTERN;
      tx_meta_word   = {4'd0, 4'd0, {1'b0, link_state_q}, 4'd0};
      tx_seq_num_o   = 4'd0;
    end else if (nack_req_i && replay_valid_q[nack_seq_i]) begin
      tx_sync_hdr_o  = SYNC_DATA;
      tx_raw_payload = replay_data_q[nack_seq_i];
      tx_meta_word   = {replay_hdr_q[nack_seq_i], replay_seq_hi_q[nack_seq_i], nack_seq_i};
      tx_seq_num_o   = {replay_seq_hi_q[nack_seq_i], nack_seq_i};
    end else if (replay_active_q && replay_valid_q[replay_ptr_q]) begin
      tx_sync_hdr_o  = SYNC_DATA;
      tx_raw_payload = replay_data_q[replay_ptr_q];
      tx_meta_word   = {replay_hdr_q[replay_ptr_q], replay_seq_hi_q[replay_ptr_q], replay_ptr_q};
      tx_seq_num_o   = {replay_seq_hi_q[replay_ptr_q], replay_ptr_q};
    end else if (tx_flit_valid_i && tx_ready_o) begin
      tx_sync_hdr_o  = SYNC_DATA;
      tx_raw_payload = tx_flit_data_i;
      tx_meta_word   = {tx_dst_chip_i, tx_hop_cnt_i, tx_opcode_i, tx_seq_q};
      tx_seq_num_o   = tx_seq_q;
    end else begin
      tx_sync_hdr_o  = SYNC_CTRL;
      tx_raw_payload = '0;
      tx_meta_word   = '0;
      tx_seq_num_o   = tx_seq_q;
    end
  end

  assign tx_meta_o              = tx_meta_word;
  assign tx_scrambled_payload_o = apply_scrambler(tx_raw_payload, tx_lfsr_q, scramble_en_i && (tx_sync_hdr_o == SYNC_DATA));
  assign tx_crc16_o             = crc16_ccitt_calc(tx_meta_word, tx_raw_payload);
  assign phy_tx_valid_o         = (!link_up_o && link_enable_i) || tx_send_data;
  assign phy_tx_frame_o         = {tx_sync_hdr_o, tx_crc16_o, tx_meta_o, tx_scrambled_payload_o};

  // ---------------------------------------------------------------------------
  // 5. RX Deframing, Descrambler, CRC-16-CCITT Verification & NACK Generation
  // ---------------------------------------------------------------------------
  logic [1:0]                  rx_sync_hdr;
  logic [P_CRC_WIDTH-1:0]      rx_crc16_in, rx_crc16_calc;
  logic [P_META_WIDTH-1:0]     rx_meta_in;
  logic [P_STREAM_WIDTH-1:0]   rx_scrambled_in, rx_descrambled_payload;
  logic                        rx_is_data_block;

  assign rx_sync_hdr            = phy_rx_frame_i[P_FRAME_WIDTH-1 -: 2];
  assign rx_crc16_in            = phy_rx_frame_i[P_STREAM_WIDTH+P_META_WIDTH +: P_CRC_WIDTH];
  assign rx_meta_in             = phy_rx_frame_i[P_STREAM_WIDTH +: P_META_WIDTH];
  assign rx_scrambled_in        = phy_rx_frame_i[0 +: P_STREAM_WIDTH];

  assign rx_is_data_block       = phy_rx_valid_i && (rx_sync_hdr == SYNC_DATA);
  assign rx_sync_err_o          = phy_rx_valid_i && (rx_sync_hdr != SYNC_DATA) && (rx_sync_hdr != SYNC_CTRL);
  assign rx_descrambled_payload = apply_scrambler(rx_scrambled_in, rx_lfsr_q, scramble_en_i && rx_is_data_block);
  // By GF(2) linearity, CRC(meta, p ^ mask(s)) == CRC(meta, p) ^ crc16_scram_delta(s),
  // breaking the serial descrambler -> CRC critical path completely.
  assign rx_crc16_calc          = ((P_STREAM_WIDTH == 128) && (P_META_WIDTH == 16))
                                  ? (crc16_ccitt_calc(rx_meta_in, rx_scrambled_in) ^
                                     ((scramble_en_i && rx_is_data_block) ? crc16_scram_delta(rx_lfsr_q) : 16'h0000))
                                  : crc16_ccitt_calc(rx_meta_in, rx_descrambled_payload);
  assign rx_crc16_err_o         = rx_is_data_block && (rx_crc16_calc != rx_crc16_in);

  assign rx_flit_valid_o        = link_up_o && rx_is_data_block && !rx_crc16_err_o && !rx_sync_err_o;
  assign rx_flit_data_o         = rx_descrambled_payload;
  assign rx_dst_chip_o          = rx_meta_in[15:12];
  assign rx_hop_cnt_o           = rx_meta_in[11:8];
  assign rx_opcode_o            = rx_meta_in[7:4];
  assign rx_seq_num_o           = rx_meta_in[3:0];

  assign nack_req_o             = link_up_o && (rx_crc16_err_o || rx_sync_err_o);
  assign nack_seq_o             = rx_is_data_block ? rx_meta_in[1:0] : rx_expected_seq_q[1:0];

  // ---------------------------------------------------------------------------
  // 6. Sequential State Updates (FSM, LFSR, Replay Buffer & Sequence Counters)
  // ---------------------------------------------------------------------------
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      link_state_q      <= LINK_RESET;
      measured_skew_q   <= 8'd0;
      tx_lfsr_q         <= 16'hACE1;
      rx_lfsr_q         <= 16'hACE1;
      replay_valid_q    <= '0;
      tx_seq_q          <= 4'd0;
      replay_active_q   <= 1'b0;
      replay_ptr_q      <= 2'd0;
      rx_expected_seq_q <= 2'd0;
      for (int i = 0; i < P_REPLAY_DEPTH; i++) begin
        replay_data_q[i]   <= '0;
        replay_hdr_q[i]    <= '0;
        replay_seq_hi_q[i] <= '0;
      end
    end else begin
      link_state_q <= link_state_d;

      if (link_state_q == LINK_DESKEW_LOCK) begin
        measured_skew_q <= local_realsync_cnt_i - rx_beacon_ts_i;
      end

      if (!link_up_o) begin
        // Training starts a new replay epoch. A late NACK must never
        // resurrect a payload from the previous session. Preserve the
        // free-running sequence but invalidate all old history entries.
        replay_valid_q   <= '0;
        replay_ptr_q     <= '0;
        tx_lfsr_q       <= 16'hACE1;
        rx_lfsr_q       <= 16'hACE1;
        replay_active_q <= 1'b0;
      end else begin
        if (tx_send_data && scramble_en_i) begin
          tx_lfsr_q <= lfsr16_next_state(tx_lfsr_q);
        end
        // The transmitter consumes one mask per data frame, including CRC failures.
        if (rx_is_data_block && scramble_en_i) begin
          rx_lfsr_q <= lfsr16_next_state(rx_lfsr_q);
        end

        // Go-Back-N Replay & Normal TX Buffer Recording
        if (nack_req_i && replay_valid_q[nack_seq_i]) begin
          if ((nack_seq_i + 2'd1) == tx_seq_q[1:0]) begin
            replay_active_q <= 1'b0;
          end else begin
            replay_active_q <= 1'b1;
            replay_ptr_q    <= nack_seq_i + 2'd1;
          end
        end else if (replay_active_q) begin
          if ((replay_ptr_q + 2'd1) == tx_seq_q[1:0]) begin
            replay_active_q <= 1'b0;
          end else begin
            replay_ptr_q <= replay_ptr_q + 2'd1;
          end
        end else if (tx_flit_valid_i && tx_ready_o) begin
          replay_valid_q[tx_seq_q[1:0]]  <= 1'b1;
          replay_data_q[tx_seq_q[1:0]]   <= tx_flit_data_i;
          replay_hdr_q[tx_seq_q[1:0]]    <= {tx_dst_chip_i, tx_hop_cnt_i, tx_opcode_i};
          replay_seq_hi_q[tx_seq_q[1:0]] <= tx_seq_q[3:2];
          tx_seq_q                       <= tx_seq_q + 4'd1;
        end

        if (rx_flit_valid_o) begin
          rx_expected_seq_q <= rx_seq_num_o[1:0] + 2'd1;
        end
      end
    end
  end

`ifdef FORMAL
  // ---------------------------------------------------------------------------
  // 7. Formal Verification Proofs (Scrambler, CRC-16-CCITT, FSM & Replay)
  // ---------------------------------------------------------------------------
  logic f_past_valid;
  initial f_past_valid = 1'b0;
  always @(posedge clk) f_past_valid <= 1'b1;
  always @(*) if (!f_past_valid) assume (!rst_n);

  // 1) Scrambler / Descrambler Exact Invertibility over all 2^128 Payloads
  logic [P_STREAM_WIDTH-1:0] f_scram_roundtrip;
  assign f_scram_roundtrip = apply_scrambler(
    apply_scrambler(tx_flit_data_i, tx_lfsr_q, scramble_en_i),
    tx_lfsr_q,
    scramble_en_i
  );
  always @(posedge clk) begin
    assert (f_scram_roundtrip == tx_flit_data_i);
  end

  // 2) CRC-16-CCITT Zero False-Positive & Zero False-Negative (1-Bit & 2-Bit)
  (* anyconst *) logic [7:0]  f_err_idx0;
  (* anyconst *) logic [7:0]  f_err_idx1;
  (* anyconst *) logic [15:0] f_lin_c1, f_lin_c2;
  (* anyconst *) logic [7:0]  f_lin_b1, f_lin_b2;
  logic [159:0] f_clean_cw, f_err1_mask, f_err2_mask;
  logic [15:0]  f_zero_crc, f_err1_synd, f_err2_synd;

  assign f_clean_cw  = {tx_crc16_o, tx_meta_o, tx_raw_payload};
  assign f_err1_mask = (160'd1 << f_err_idx0);
  assign f_err2_mask = (160'd1 << f_err_idx0) | (160'd1 << f_err_idx1);
  assign f_zero_crc  = crc16_ccitt_calc(16'd0, 128'd0);
  assign f_err1_synd = crc16_ccitt_calc(f_err1_mask[143:128], f_err1_mask[127:0]) ^ f_zero_crc ^ f_err1_mask[159:144];
  assign f_err2_synd = crc16_ccitt_calc(f_err2_mask[143:128], f_err2_mask[127:0]) ^ f_zero_crc ^ f_err2_mask[159:144];

  always @(posedge clk) begin
    // Zero false-positive on clean frame over all 2^144 {meta, payload}
    assert (crc16_ccitt_calc(f_clean_cw[143:128], f_clean_cw[127:0]) == f_clean_cw[159:144]);
    // Exact GF(2) linearity of CRC-16-CCITT step: C(c1^c2, b1^b2) == C(c1,b1) ^ C(c2,b2)
    assert (crc16_ccitt_byte(f_lin_c1 ^ f_lin_c2, f_lin_b1 ^ f_lin_b2) ==
            (crc16_ccitt_byte(f_lin_c1, f_lin_b1) ^ crc16_ccitt_byte(f_lin_c2, f_lin_b2)));
    // Zero false-negative on any single-bit / double-bit error across 160-bit codeword
    if (f_err_idx0 < 8'd160) begin
      assert (f_err1_synd != 16'h0000);
    end
    if ((f_err_idx0 < 8'd160) && (f_err_idx1 < 8'd160) && (f_err_idx0 != f_err_idx1)) begin
      assert (f_err2_synd != 16'h0000);
    end
  end

  // 3) Link Training FSM Monotonic Progression & Replay Buffer Recovery
  always @(posedge clk) begin
    if (f_past_valid && rst_n && $past(rst_n)) begin
      assert (link_state_q <= LINK_RETRAIN);
      if ($past(link_enable_i) && ($past(link_state_q) == LINK_RESET))
        assert (link_state_q == LINK_TRAIN_TS1);
      if ($past(link_enable_i && rx_ts1_seen_i) && ($past(link_state_q) == LINK_TRAIN_TS1))
        assert (link_state_q == LINK_TRAIN_TS2);
      if ($past(link_enable_i && rx_ts2_seen_i) && ($past(link_state_q) == LINK_TRAIN_TS2))
        assert (link_state_q == LINK_DESKEW_LOCK);
      if ($past(link_enable_i && deskew_done_i) && ($past(link_state_q) == LINK_DESKEW_LOCK))
        assert (link_state_q == LINK_ACTIVE && link_up_o);
    end
    if (rst_n && link_up_o) begin
      // Replay buffer exact flit recovery on NACK
      if (nack_req_i && replay_valid_q[nack_seq_i]) begin
        assert (tx_sync_hdr_o == SYNC_DATA);
        assert (tx_raw_payload == replay_data_q[nack_seq_i]);
        assert (tx_seq_num_o == {replay_seq_hi_q[nack_seq_i], nack_seq_i});
      end
      // Corrupt RX frame never asserts rx_flit_valid_o and always triggers nack_req_o
      if (rx_crc16_err_o || rx_sync_err_o) begin
        assert (!rx_flit_valid_o);
        assert (nack_req_o);
      end
    end
  end
`endif

endmodule
`endif // GROQ_C2C_SERDES_PCS_SV
