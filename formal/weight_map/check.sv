// Prove alias freedom over every address pair, and eight simultaneous
// distinct bank selections for every legal tile. Low row bits pass through.
module check(input logic clk,input logic [7:0] a,b,input logic [2:0] i,j);
    wire [3:0] x,y;
    wire [6:0] s,t;
    groq_weight_map first(a,i,x,s);
    groq_weight_map second(b,j,y,t);
    always @(posedge clk) begin
        assume(a<=130 && b<=130);
        assert(x<9 && y<9);
        if(a!=b || i!=j) assert({x,s}!={y,t});
        if(a==b && i!=j) assert(x!=y);
        if(x==8) assert(s==a && a<24 && i==a[2:0]);
        else assert(x==i);
        cover(a==130 && b==23 && i==7 && j==7 && x==7 && y==8);
    end
endmodule
