`timescale 1ns/1ps
// Toggle individual notes on debounced press edges. Physical keys remain
// separate for scoring/status. Mode transitions release all held notes.
module key_hold_u1(
    input wire clk_audio,rst_n,sample_tick,
    input wire key_hold,
    input wire [7:0] keys_down,
    output wire [7:0] audio_keys_down
);
    reg previous_mode;
    reg [7:0] previous_keys,held_keys,blocked_keys;
    wire [7:0] presses=keys_down & ~previous_keys & ~blocked_keys;
    // Gate the transition immediately, so key_events sees the release on
    // the first sample after a mode change. Ordinary mode adds no latency.
    assign audio_keys_down=(key_hold!=previous_mode) ? 8'd0 :
        key_hold ? held_keys : (keys_down & ~blocked_keys);
    always @(posedge clk_audio or negedge rst_n) begin
        if(!rst_n)begin
            previous_mode<=0;previous_keys<=0;held_keys<=0;blocked_keys<=0;
        end else if(sample_tick)begin
            previous_mode<=key_hold;
            previous_keys<=keys_down;
            if(key_hold!=previous_mode)begin
                held_keys<=0;blocked_keys<=keys_down;
            end else begin
                blocked_keys<=blocked_keys & keys_down;
                held_keys<=key_hold ? (held_keys ^ presses) : 8'd0;
            end
        end
    end
endmodule
