// Enumerate 4-state inputs for the seven pin interchanges in the MXM map.
// This checks cell function only. Pin delays may differ.
`timescale 1ns/1ps
module tb_native_mxm_symmetry;
    logic a,b,c;
    wire [6:0] l,r;
    MAJx3_ASAP7_75t_R l0(.A(a),.B(b),.C(c),.Y(l[0])), r0(.A(a),.B(c),.C(b),.Y(r[0]));
    OR3x1_ASAP7_75t_R l1(.A(a),.B(b),.C(c),.Y(l[1])), r1(.A(a),.B(c),.C(b),.Y(r[1]));
    OAI21x1_ASAP7_75t_R l2(.A1(a),.A2(b),.B(c),.Y(l[2])), r2(.A1(b),.A2(a),.B(c),.Y(r[2]));
    OA21x2_ASAP7_75t_R l3(.A1(a),.A2(b),.B(c),.Y(l[3])), r3(.A1(b),.A2(a),.B(c),.Y(r[3]));
    XNOR2x2_ASAP7_75t_R l4(.A(a),.B(b),.Y(l[4])), r4(.A(b),.B(a),.Y(r[4]));
    XOR2x2_ASAP7_75t_R l5(.A(a),.B(b),.Y(l[5])), r5(.A(b),.B(a),.Y(r[5]));
    NOR2x1_ASAP7_75t_R l6(.A(a),.B(b),.Y(l[6])), r6(.A(b),.B(a),.Y(r[6]));
    function automatic logic state4(input int index);
        case(index%4)
            0: return 1'b0;
            1: return 1'b1;
            2: return 1'bx;
            default: return 1'bz;
        endcase
    endfunction
    initial begin
        for(int n=0;n<64;n++) begin
            a=state4(n);b=state4(n/4);c=state4(n/16);
            #10;
            if (l!==r || (!$isunknown({a,b,c}) && $isunknown(l)))
                $fatal(1,"MXM_SWAP_ERROR vector=%0d",n);
        end
        $display("MXM_SYMMETRY_PASS vectors=64 pairs=7");
        $finish;
    end
endmodule
