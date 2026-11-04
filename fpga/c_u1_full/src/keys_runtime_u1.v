`timescale 1ns/1ps
module keys_runtime_u1 #(
    parameter integer CLOCKS_PER_MS=76800
)(
    input wire clk_audio,rst_n,
    input wire [7:0] key_i,
    input wire [2:0] debounce_ms,
    output reg [7:0] keys_down
);
    reg [7:0] sync1,sync2;
    reg [18:0] count[0:7];
    reg [18:0] limit;
    always @*case(debounce_ms)
        1:limit=CLOCKS_PER_MS;2:limit=2*CLOCKS_PER_MS;
        // FIX01: leave room for synthesis/I2S/DAC within the 5ms target.
        // The parameter service rejects 4/5; malformed direct inputs use 3ms.
        default:limit=3*CLOCKS_PER_MS;
    endcase
    integer i;
    always @(posedge clk_audio or negedge rst_n)begin
        if(!rst_n)begin sync1<=0;sync2<=0;keys_down<=0;for(i=0;i<8;i=i+1)count[i]<=0;end
        else begin
            sync1<=~key_i;sync2<=sync1;
            for(i=0;i<8;i=i+1)begin
                if(sync2[i]==keys_down[i])count[i]<=0;
                else if(count[i]>=limit-19'd1)begin keys_down[i]<=sync2[i];count[i]<=0;end
                else count[i]<=count[i]+19'd1;
            end
        end
    end
endmodule


