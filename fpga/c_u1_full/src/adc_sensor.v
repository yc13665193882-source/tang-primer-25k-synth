`timescale 1ns / 1ps

// C module: ADC wrapper for the pressure-sensor velocity input.
//
// Instantiates the Gowin GW5A-25 delta-sigma ADC (Gowin_ADC), configured by
// the IP Core Generator in Voltage mode with Source = PAD (glo_left / bus0 =
// J8/K8). Produces a clean adc_data[11:0] + adc_valid handshake in the
// clk_audio domain for input_ctrl.
module adc_sensor #(
    parameter integer CLK_FREQ_HZ = 76800000,
    parameter integer ADC_SAMPLE_HZ = 1000
) (
    input  wire        clk_audio,
    input  wire        rst_n,
    output wire [11:0] adc_data,
    output wire        adc_valid
);

    wire [13:0] adcvalue;
    wire        adcrdy;
    wire [7:0]  mdrp_rdata;
    reg         adcreqi;
    // Keep the conversion request rate constant when the audio clock changes.
    // Default: 76.8 MHz / 1 kHz = 76800 cycles, requiring 17 counter bits.
    function integer count_width;
        input integer count;
        integer value;
        begin
            value = count - 1;
            count_width = 0;
            while (value > 0) begin
                count_width = count_width + 1;
                value = value >> 1;
            end
            if (count_width < 1) count_width = 1;
        end
    endfunction
    localparam integer REQUEST_CYCLES = CLK_FREQ_HZ / ADC_SAMPLE_HZ;
    localparam integer REQ_CNT_W = count_width(REQUEST_CYCLES);
    // Keep request low for at least 1 us after completion. This covers more
    // than two nominal 2.5 MHz OSC periods, so a completion near the next
    // periodic slot cannot hide the request's falling edge from the ADC.
    localparam integer REARM_CYCLES = (CLK_FREQ_HZ + 999999) / 1000000;
    localparam integer REARM_CNT_W = count_width(REARM_CYCLES + 1);
    reg [REQ_CNT_W-1:0] req_cnt;
    reg [REARM_CNT_W-1:0] rearm_cnt;

    // Two-stage synchronizer: adcrdy comes from the ADC's internal OSC clock
    // domain and must be brought into clk_audio before it is used.
    reg         adcrdy_s1;
    reg         adcrdy_s2;
    reg         adcrdy_prev;
    reg  [11:0] adc_latch;
    reg         adc_valid_r;

    // UG299: adcreqi is an asynchronous rising-edge measurement request.
    // The generated IP uses its internal 2.5 MHz OSC, not clk_audio; its CLK
    // port is intentionally absent from the generated Gowin_ADC wrapper.
    // Keep the request high until synchronized completion; a single audio-
    // clock pulse would be only 13 ns at 76.8 MHz and has no documented minimum
    // pulse-width guarantee at the internal OSC input. Request opportunities
    // occur at ADC_SAMPLE_HZ; skip an opportunity while a conversion is busy
    // or while the minimum low request interval is being enforced.
    // CLK_FREQ_HZ must be an integer multiple of ADC_SAMPLE_HZ, with at least
    // two audio-clock cycles per request. Missing completion holds the request
    // until rst_n is asserted; hardware timing/calibration still need testing.
    always @(posedge clk_audio or negedge rst_n) begin
        if (!rst_n) begin
            req_cnt <= {REQ_CNT_W{1'b0}};
            rearm_cnt <= {REARM_CNT_W{1'b0}};
            adcreqi <= 1'b0;
        end else begin
            req_cnt <= (req_cnt == REQUEST_CYCLES - 1) ?
                       {REQ_CNT_W{1'b0}} : req_cnt + 1'b1;
            if (adcrdy_s2 && !adcrdy_prev) begin
                adcreqi <= 1'b0;
                rearm_cnt <= REARM_CYCLES;
            end else if (rearm_cnt != 0) begin
                rearm_cnt <= rearm_cnt - 1'b1;
            end else if (req_cnt == REQUEST_CYCLES - 1 && !adcreqi)
                adcreqi <= 1'b1;
        end
    end

    Gowin_ADC u_gowin_adc (
        .adcrdy     (adcrdy),
        .adcvalue   (adcvalue),
        .mdrp_rdata (mdrp_rdata),
        .vsenctl    (3'b000),   // glo_left = bus0 = J8/K8
        .adcen      (1'b1),
        .drstn      (rst_n),
        .adcreqi    (adcreqi),
        .adcmode    (1'b1),     // voltage mode
        .mdrp_clk   (1'b0),
        .mdrp_wdata (8'd0),
        .mdrp_a_inc (1'b0),
        .mdrp_opcode(2'b00)
    );

    // UG299 specifies a high-active completion indication, not a one-audio-
    // cycle pulse. Synchronize the indication and accept only its rising edge
    // so a held-high ready level produces exactly one adc_valid pulse.
    // adcvalue is held by the ADC after completion; wait for the two-stage
    // ready synchronizer before sampling this stable multi-bit result.
    always @(posedge clk_audio or negedge rst_n) begin
        if (!rst_n) begin
            adcrdy_s1   <= 1'b0;
            adcrdy_s2   <= 1'b0;
            adcrdy_prev <= 1'b0;
            adc_latch   <= 12'd0;
            adc_valid_r <= 1'b0;
        end else begin
            adcrdy_s1 <= adcrdy;
            adcrdy_s2 <= adcrdy_s1;
            adcrdy_prev <= adcrdy_s2;
            // UG299 section 2.3.1: voltage = unsigned ADCVALUE / 2048.
            // Normalize 0..1 V to a 12-bit code, saturating at full scale.
            if (adcrdy_s2 && !adcrdy_prev && adcreqi)
                adc_latch <= (adcvalue >= 14'd2048) ? 12'hfff :
                             {adcvalue[10:0], 1'b0};
            adc_valid_r <= adcrdy_s2 && !adcrdy_prev && adcreqi;
        end
    end

    assign adc_data  = adc_latch;
    assign adc_valid = adc_valid_r;

endmodule


