// Optional single-lane sequencer for a 16-wide Q5 pre-norm block.
// One outstanding vector. Inputs and residual are sampled on handshake.
// 0: RMSNorm with unit scale, 1: masked Softmax, 2: residual, 3: ReLU.
module groq_block_vector(
  input logic clk,rst_n,valid_i,ready_i,
  input logic [1:0] op_i,
  input logic [3:0] position_i,
  input logic [127:0] vector_i, residual_i,
  output logic ready_o,valid_o,
  output logic [127:0] result_o
);
  typedef enum logic [2:0] {IDLE,REDUCE,ROOT,EXP_SUM,OUTPUT_LANES,HOLD} state_t;
  state_t state;
  logic [127:0] x,skip;
  logic [1:0] op;
  logic [3:0] pos,lane;
  logic signed [7:0] maximum;
  logic [18:0] total;
  logic [9:0] root;
  logic [12:0] powers[16];
  logic signed [7:0] elem;
  logic [9:0] trial;
  logic [12:0] power;
  integer val,other,numerator,divisor;
  function automatic logic [7:0] clip(input integer v);
    return v>127 ? 8'h7f : v< -128 ? 8'h80 : v[7:0];
  endfunction
  // round(4096 * exp(-distance / 8)). All entries above 72 round to 0.
  function automatic logic [12:0] exp_code(input logic [7:0] distance);
    case(distance)
      8'd0: exp_code=13'd4096;
      8'd1: exp_code=13'd3615;
      8'd2: exp_code=13'd3190;
      8'd3: exp_code=13'd2815;
      8'd4: exp_code=13'd2484;
      8'd5: exp_code=13'd2192;
      8'd6: exp_code=13'd1935;
      8'd7: exp_code=13'd1707;
      8'd8: exp_code=13'd1507;
      8'd9: exp_code=13'd1330;
      8'd10: exp_code=13'd1174;
      8'd11: exp_code=13'd1036;
      8'd12: exp_code=13'd914;
      8'd13: exp_code=13'd807;
      8'd14: exp_code=13'd712;
      8'd15: exp_code=13'd628;
      8'd16: exp_code=13'd554;
      8'd17: exp_code=13'd489;
      8'd18: exp_code=13'd432;
      8'd19: exp_code=13'd381;
      8'd20: exp_code=13'd336;
      8'd21: exp_code=13'd297;
      8'd22: exp_code=13'd262;
      8'd23: exp_code=13'd231;
      8'd24: exp_code=13'd204;
      8'd25: exp_code=13'd180;
      8'd26: exp_code=13'd159;
      8'd27: exp_code=13'd140;
      8'd28: exp_code=13'd124;
      8'd29: exp_code=13'd109;
      8'd30: exp_code=13'd96;
      8'd31: exp_code=13'd85;
      8'd32: exp_code=13'd75;
      8'd33: exp_code=13'd66;
      8'd34: exp_code=13'd58;
      8'd35: exp_code=13'd52;
      8'd36: exp_code=13'd46;
      8'd37: exp_code=13'd40;
      8'd38: exp_code=13'd35;
      8'd39: exp_code=13'd31;
      8'd40: exp_code=13'd28;
      8'd41: exp_code=13'd24;
      8'd42: exp_code=13'd21;
      8'd43: exp_code=13'd19;
      8'd44: exp_code=13'd17;
      8'd45: exp_code=13'd15;
      8'd46: exp_code=13'd13;
      8'd47: exp_code=13'd12;
      8'd48: exp_code=13'd10;
      8'd49: exp_code=13'd9;
      8'd50: exp_code=13'd8;
      8'd51: exp_code=13'd7;
      8'd52: exp_code=13'd6;
      8'd53: exp_code=13'd5;
      8'd54: exp_code=13'd5;
      8'd55: exp_code=13'd4;
      8'd56: exp_code=13'd4;
      8'd57: exp_code=13'd3;
      8'd58: exp_code=13'd3;
      8'd59: exp_code=13'd3;
      8'd60: exp_code=13'd2;
      8'd61: exp_code=13'd2;
      8'd62: exp_code=13'd2;
      8'd63: exp_code=13'd2;
      8'd64: exp_code=13'd1;
      8'd65: exp_code=13'd1;
      8'd66: exp_code=13'd1;
      8'd67: exp_code=13'd1;
      8'd68: exp_code=13'd1;
      8'd69: exp_code=13'd1;
      8'd70: exp_code=13'd1;
      8'd71: exp_code=13'd1;
      8'd72: exp_code=13'd1;
      default: exp_code=0;
    endcase
  endfunction
  assign ready_o=state==IDLE;
  assign valid_o=state==HOLD;
  assign elem=x[lane*8+:8];
  assign trial=root | (10'd1<<lane);
  assign power=lane<=pos ? exp_code(8'(maximum-elem)) : 0;
  always_comb begin
    val=$signed(elem);
    other=$signed(skip[lane*8+:8]);
    numerator=0;
    divisor=1;
    case(op)
      0: begin numerator=128*val; if(root!=0) divisor=int'(root); end
      1: begin
        numerator=32*int'(powers[lane])+(int'(total)>>1);
        if(total!=0) divisor=int'(total);
      end
      2: numerator=val+other;
      3: numerator=val>0 ? val : 0;
    endcase
  end
  always_ff @(posedge clk or negedge rst_n) begin
    if(!rst_n) begin
      state<=IDLE;lane<=0;root<=0;maximum<=-128;total<=0;result_o<=0;
      x<=0;skip<=0;pos<=0;op<=0;
    end else case(state)
      IDLE: if(valid_i) begin
        x<=vector_i;skip<=residual_i;pos<=position_i;op<=op_i;
        state<=op_i<2 ? REDUCE : OUTPUT_LANES;
        total<=op_i==0 ? 19'd16 : 0;
        maximum<=-128;root<=0;lane<=0;
      end
      REDUCE: begin
        if(op==0) total<=total+19'(val*val);
        else if(lane<=pos && elem>maximum) maximum<=elem;
        lane<=lane+1'b1;
        if(lane==15) begin
          lane<=op==0 ? 9 : 0;
          state<=op==0 ? ROOT : EXP_SUM;
        end
      end
      ROOT: begin
        if(20'(trial)*20'(trial)<=total) root<=trial;
        if(lane==0) state<=OUTPUT_LANES;
        else lane<=lane-1'b1;
      end
      EXP_SUM: begin
        powers[lane]<=power;
        total<=total+power;
        lane<=lane+1'b1;
        if(lane==15) state<=OUTPUT_LANES;
      end
      OUTPUT_LANES: begin
        result_o[lane*8+:8]<=clip(numerator/divisor);
        lane<=lane+1'b1;
        if(lane==15) state<=HOLD;
      end
      HOLD: if(ready_i) state<=IDLE;
      default: state<=IDLE;
    endcase
  end
endmodule
