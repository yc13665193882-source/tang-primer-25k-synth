`timescale 1ns/1ps
// ROM-free full U1 display producer; capture actual builtin/uploaded player results.
module display_snapshot_u1 #(parameter integer ENABLE_UI_STATE=0)(
    input wire clk_audio,rst_n,capture_valid,
    input wire [7:0] current_keys_down,current_target_keys,current_beat_phase,
    input wire [15:0] current_score_step,
    input wire [2:0] current_display_mode,
    input wire [3:0] current_timbre,
    input wire [15:0] current_gain_q15,
    input wire signed [17:0] current_bend_cents_q8,
    input wire [15:0] current_vibrato_depth_cents_q8,
    input wire [7:0] current_brightness,current_status_flags,
    input wire score_running,
    input wire [31:0] current_ui_state,
    output wire [31:0] ui_state,
    output reg state_valid,
    input wire state_ready,
    output wire [7:0] keys_down,target_keys,beat_phase,
    output wire [15:0] score_step,
    output wire [2:0] display_mode,
    output wire [3:0] timbre,
    output wire [15:0] gain_q15,
    output wire signed [17:0] bend_cents_q8,
    output wire [15:0] vibrato_depth_cents_q8,
    output wire [7:0] brightness,status_flags
);
    localparam [144:0] RESET_STATE={32'd0,8'd0,8'd0,8'd0,16'd0,3'd0,4'd0,16'd0,18'd0,16'd0,8'd32,8'd0};
    reg [144:0] active_snapshot,latest_snapshot;
    reg latest_dirty;
    assign {ui_state,keys_down,target_keys,beat_phase,score_step,display_mode,timbre,gain_q15,
        bend_cents_q8,vibrato_depth_cents_q8,brightness,status_flags}=active_snapshot;
    always @(posedge clk_audio or negedge rst_n)begin
        if(!rst_n)begin state_valid<=0;active_snapshot<=RESET_STATE;latest_snapshot<=RESET_STATE;latest_dirty<=0;end
        else begin
            if(!state_valid || state_ready)begin
                state_valid<=latest_dirty;
                if(latest_dirty)begin active_snapshot<=latest_snapshot;latest_dirty<=0;end
            end
            if(capture_valid)begin
                latest_snapshot<={ENABLE_UI_STATE!=0 ? current_ui_state : 32'd0,current_keys_down,current_target_keys,current_beat_phase,current_score_step,
                    current_display_mode,current_timbre,current_gain_q15,current_bend_cents_q8,current_vibrato_depth_cents_q8,
                    current_brightness,1'b0,current_status_flags[6:2],score_running,current_status_flags[0]};
                latest_dirty<=1;
            end
        end
    end
endmodule


