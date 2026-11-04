`timescale 1ns/1ps
// One held packet and a coalesced latest state; neither can block note events.
module expression_control_u1 (
    input wire clk_audio,rst_n,sample_tick,
    input wire [31:0] frame_id,
    input wire signed [17:0] bend_target,
    input wire [15:0] depth_target,rate_millihz,
    output reg ctrl_valid,
    input wire ctrl_ready,
    output reg [31:0] ctrl_frame,
    output reg signed [17:0] bend_cents_q8,
    output reg [15:0] vibrato_depth_cents_q8,vibrato_rate_millihz
);
    // Parallel byte carries avoid a 32-bit ripple increment on frame tags.
    (* syn_keep = 1 *) wire [7:0] frame_add_0 = frame_id[7:0] + 8'd1;
    (* syn_keep = 1 *) wire [7:0] frame_add_1 = frame_id[15:8] + {7'd0,&frame_id[7:0]};
    (* syn_keep = 1 *) wire [7:0] frame_add_2 = frame_id[23:16] + {7'd0,&frame_id[15:0]};
    (* syn_keep = 1 *) wire [7:0] frame_add_3 = frame_id[31:24] + {7'd0,&frame_id[23:0]};
    wire [31:0] frame_add_one = {frame_add_3,frame_add_2,frame_add_1,frame_add_0};
    reg signed [17:0] smooth_bend;
    reg [15:0] smooth_depth,saved_rate;
    reg [31:0] latest_frame;
    reg dirty;
    reg signed [17:0] next_bend;
    reg [15:0] next_depth;
    wire signed [18:0] bend_delta=$signed(bend_target)-$signed(smooth_bend);
    // Unsigned endpoints need a signed 17-bit delta (-65535..65535).
    // Parallel threshold tests preserve the exact 200-unit sample slew.
    wire signed [16:0] depth_delta=$signed({1'b0,depth_target})-$signed({1'b0,smooth_depth});
    always @* begin
        if(bend_delta>19'sd800) next_bend=smooth_bend+18'sd800;
        else if(bend_delta< -19'sd800) next_bend=smooth_bend-18'sd800;
        else next_bend=bend_target;
        if(depth_delta>17'sd200) next_depth=smooth_depth+16'd200;
        else if(depth_delta< -17'sd200) next_depth=smooth_depth-16'd200;
        else next_depth=depth_target;
    end
    always @(posedge clk_audio or negedge rst_n) begin
        if(!rst_n) begin
            smooth_bend<=0;smooth_depth<=0;saved_rate<=5000;
            ctrl_valid<=0;ctrl_frame<=0;latest_frame<=0;dirty<=0;
            bend_cents_q8<=0;vibrato_depth_cents_q8<=0;vibrato_rate_millihz<=5000;
        end else begin
            if(ctrl_valid && ctrl_ready) ctrl_valid<=0;
            if(sample_tick) begin
                smooth_bend<=next_bend;smooth_depth<=next_depth;
                saved_rate<=rate_millihz;latest_frame<=frame_add_one;
                if(!ctrl_valid || ctrl_ready) begin
                    ctrl_valid<=1;dirty<=0;ctrl_frame<=frame_add_one;
                    bend_cents_q8<=next_bend;vibrato_depth_cents_q8<=next_depth;
                    vibrato_rate_millihz<=rate_millihz;
                end else dirty<=1;
            end else if((!ctrl_valid || ctrl_ready) && dirty) begin
                ctrl_valid<=1;dirty<=0;ctrl_frame<=latest_frame;
                bend_cents_q8<=smooth_bend;vibrato_depth_cents_q8<=smooth_depth;
                vibrato_rate_millihz<=saved_rate;
            end
        end
    end
endmodule


