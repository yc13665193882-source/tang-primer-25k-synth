`timescale 1ns/1ps
module sync_debounce_u1 #(
    parameter integer WIDTH=8,
    parameter integer STABLE_CYCLES=230400,
    parameter [WIDTH-1:0] ACTIVE_LOW=0
)(
    input wire clk_audio, rst_n,
    input wire [WIDTH-1:0] async_i,
    output reg [WIDTH-1:0] level
);
    function integer bits;
        input integer n;
        begin n=n-1; bits=1; while(n>1) begin bits=bits+1; n=n>>1; end end
    endfunction
    localparam integer CW=bits(STABLE_CYCLES);
    reg [WIDTH-1:0] sync1,sync2;
    reg [CW-1:0] count[0:WIDTH-1];
    integer k;
    always @(posedge clk_audio or negedge rst_n) begin
        if(!rst_n) begin
            sync1<=0; sync2<=0; level<=0;
            for(k=0;k<WIDTH;k=k+1) count[k]<=0;
        end else begin
            sync1<=async_i ^ ACTIVE_LOW;
            sync2<=sync1;
            for(k=0;k<WIDTH;k=k+1) begin
                if(sync2[k]==level[k]) count[k]<=0;
                else if(count[k]>=STABLE_CYCLES-1) begin
                    level[k]<=sync2[k]; count[k]<=0;
                end else count[k]<=count[k]+1'b1;
            end
        end
    end
endmodule


