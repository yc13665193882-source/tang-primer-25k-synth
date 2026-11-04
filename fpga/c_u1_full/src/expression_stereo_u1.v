`timescale 1ns/1ps
// C U1: one shared unsigned Q15 expression applied to signed24 stereo.
// Two register stages: accepted at edge e, valid output after edge e+1.
module expression_stereo_u1 (
    input wire clk_audio, rst_n,
    input wire in_valid,
    input wire [31:0] in_frame_id,
    input wire signed [23:0] in_l, in_r,
    input wire [15:0] in_gain_q15,
    output reg out_valid,
    output reg [31:0] out_frame_id,
    output reg signed [23:0] out_l, out_r,
    output reg gain_fault
);
    reg product_valid;
    reg [31:0] product_frame;
    reg signed [40:0] product_l, product_r;
    wire [15:0] bounded_gain = in_gain_q15 > 16'd32768 ? 16'd32768 : in_gain_q15;
    wire signed [40:0] scaled_l = product_l >>> 15;
    wire signed [40:0] scaled_r = product_r >>> 15;
    always @(posedge clk_audio or negedge rst_n) begin
        if (!rst_n) begin
            product_valid <= 0; product_frame <= 0;
            product_l <= 0; product_r <= 0;
            out_valid <= 0; out_frame_id <= 0;
            out_l <= 0; out_r <= 0; gain_fault <= 0;
        end else begin
            product_valid <= in_valid;
            out_valid <= product_valid;
            if (in_valid) begin
                product_frame <= in_frame_id;
                product_l <= in_l * $signed({1'b0, bounded_gain});
                product_r <= in_r * $signed({1'b0, bounded_gain});
                if (in_gain_q15 > 16'd32768) gain_fault <= 1;
            end
            if (product_valid) begin
                out_frame_id <= product_frame;
                out_l <= scaled_l[23:0];
                out_r <= scaled_r[23:0];
            end
        end
    end
endmodule


