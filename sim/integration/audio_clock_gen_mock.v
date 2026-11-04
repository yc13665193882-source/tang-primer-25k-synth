`timescale 1ns/1ps
// Nominal clock source for the portable integration test. This is not a PLL
// implementation or a frequency-accuracy test. Both supported simulators use
// this model. Never add this file to a hardware project.
module audio_clock_gen #(
    parameter CLK_AUDIO_SEL=2
)(
    input wire clk_in, input wire rst_n,
    output reg clk_audio=0, output reg pll_locked=0
);
    localparam real HALF_PERIOD_NS=(CLK_AUDIO_SEL==2) ? 500000000.0/76800000.0 :
                                  (CLK_AUDIO_SEL==1) ? 500000000.0/49147727.2727 :
                                                      500000000.0/15360000.0;
    always #(HALF_PERIOD_NS) clk_audio=~clk_audio;
    initial forever begin
        wait(rst_n===1'b1);
        #50000;
        if(rst_n) begin
            pll_locked=1;
            @(negedge rst_n);
            pll_locked=0;
        end
    end
endmodule
