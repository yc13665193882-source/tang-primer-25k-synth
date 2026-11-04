`timescale 1ns/1ps
// Simulation-only voltage response, programmable by the pressure testbench.
module Gowin_ADC(
    output reg adcrdy=0, output reg [13:0] adcvalue=0,
    output wire [7:0] mdrp_rdata,
    input wire [2:0] vsenctl, input wire adcen,drstn,adcreqi,adcmode,mdrp_clk,
    input wire [7:0] mdrp_wdata, input wire mdrp_a_inc,
    input wire [1:0] mdrp_opcode
);
    reg [13:0] voltage_code=211; // current released0.103V, normalized422
    assign mdrp_rdata=0;
    always @(negedge drstn) begin adcrdy=0; adcvalue=0; end
    always @(posedge adcreqi) if(drstn&&adcen) begin
        #37;
        if(drstn) begin
            adcvalue=voltage_code;
            adcrdy=1;
            #80; adcrdy=0;
        end
    end
endmodule
