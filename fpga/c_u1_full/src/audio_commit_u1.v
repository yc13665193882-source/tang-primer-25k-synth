`timescale 1ns/1ps
// C U1 frame commit. frame_id is the PRE-edge render counter at sample_tick.
// Outputs settle before the next I2S tick. Same-edge late input cannot rescue
// that tick. Missed frames are zero, and stale/future/duplicate frames rejected.
module audio_commit_u1 (
    input wire clk_audio, rst_n, sample_tick,
    input wire [31:0] frame_id,
    input wire in_valid,
    input wire [31:0] in_frame_id,
    input wire signed [23:0] in_l, in_r,
    output wire signed [23:0] sample_l, sample_r,
    output reg frame_fault,
    output reg [31:0] frames_missed, frames_rejected
);
    reg started, pending_valid;
    reg signed [23:0] pending_l, pending_r;
    wire [31:0] expected_play_frame = frame_id - 32'd1;
    // U1 frame_id increments ONLY on sample_tick. Acceptance below already
    // proves the stored sample belongs to this slot, and every tick clears the
    // slot before the next render. Therefore pending_valid implies a matching
    // playback tag, including wrap and simultaneous tick/new-frame input.
    // Do not repeat a 32-bit compare on the audio -> display/record data path.
    wire available = started && pending_valid;
    assign sample_l = available ? pending_l : 24'sd0;
    assign sample_r = available ? pending_r : 24'sd0;
    // Resolve both frame comparisons before the late sample_tick select.
    // Same-edge input still fills only the new slot; no commit cycle changes.
    wire matches_tick_frame = in_frame_id == frame_id;
    wire matches_render_frame = in_frame_id == expected_play_frame;
    // At a tick, the consumed old slot becomes available for the NEW render
    // frame. Otherwise only one result for the current render is allowed.
    wire accept_slot = sample_tick ? matches_tick_frame : (matches_render_frame && !pending_valid);
    always @(posedge clk_audio or negedge rst_n) begin
        if (!rst_n) begin
            started <= 0; pending_valid <= 0;
            pending_l <= 0; pending_r <= 0;
            frame_fault <= 0; frames_missed <= 0; frames_rejected <= 0;
        end else begin
            if (sample_tick) begin
                started <= 1;
                pending_valid <= 0;
                if (started && !available) begin
                    frame_fault <= 1;
                    frames_missed <= frames_missed + 1'b1;
                end
            end
            if (in_valid) begin
                if (started && accept_slot) begin
                    pending_valid <= 1;
                    pending_l <= in_l; pending_r <= in_r;
                end else begin
                    frame_fault <= 1;
                    frames_rejected <= frames_rejected + 1'b1;
                end
            end
        end
    end
endmodule


