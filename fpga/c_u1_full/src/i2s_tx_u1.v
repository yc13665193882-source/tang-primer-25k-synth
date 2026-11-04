// B / U1: stereo I2S transmitter + the chain-wide sample timebase.
// Owner: B. Destination: rtl/i2s_tx_u1.v (rtl root, NOT a subdirectory).
// Interface frozen by docs/interfaces/U1/统一接口规范_U1.md; port list copied verbatim
// from docs/interfaces/U1/u1_ports.v. Do not change widths or delays.
//
// Frame arithmetic (CLK_AUDIO_SEL = 2, the U1 configuration)
//   clk_audio            = 76.8 MHz
//   CLK_PER_BCLK         = 25          -> i2s_bclk = 3.072 MHz
//   bits per frame       = 64          -> i2s_lrck = 48 kHz
//   clk_audio per frame  = 25 * 64 = 1600  -> sample_tick period, jitter 0
//
// Slot format: standard I2S, one bit delay, 32-bit slots, signed 24-bit payload
//   slot word  = {1'b0, data[23:0], 7'b0}
//   i2s_lrck low  = left  slot (frame bits  0..31)
//   i2s_lrck high = right slot (frame bits 32..63)
//   i2s_din changes on the same clk_audio edge that drops i2s_bclk.
//
// Stereo: sample_l and sample_r are latched into two INDEPENDENT slot registers on the
// sample_tick edge, taking the value present BEFORE that edge (U1 section 2.4). The left
// channel is never reused to feed the right channel.
//
// Timebase: sample_tick is high for exactly one clk_audio cycle per frame, at frame
// position 1597 = bit_idx 63, bcnt 22 — two cycles before the left slot is loaded.
// C increments frame_id on the rising edge of sample_tick, and audio_fx_u1 /
// visual_core_u1 / record_downsample_u1 all time off that same edge. The chain budget
// A <= 1200 + C 1 + B 128 = 1331 leaves 266 cycles of margin at this phase, matching the
// "约270拍" figure recorded in the U1 chain verification.
//
// rst_n is C's already synchronised audio_run_rst_n. This module adds no reset
// synchroniser of its own and derives no new clock.
//
// Self-contained on purpose: the divider of the first-stage rtl/i2s_clk_div.v is inlined
// so that this file compiles standalone and C only has to add ONE file to the source list.
`timescale 1ns/1ps

module i2s_tx_u1 #(
    parameter integer CLK_AUDIO_SEL = 2     // 2 = 76.8 MHz (U1), 0 = 15.36 MHz, 1 = 49.147727 MHz
) (
    input  wire               clk_audio,
    input  wire               rst_n,
    input  wire signed [23:0] sample_l,
    input  wire signed [23:0] sample_r,
    output wire               i2s_bclk,
    output wire               i2s_lrck,
    output wire               i2s_din,
    output wire               sample_tick
);

    //------------------------------------------------------------------
    // 分频参数：每个 BCLK 周期 CLK_PER_BCLK 拍 clk_audio，其中高 BCLK_HIGH 拍
    //------------------------------------------------------------------
    localparam CLK_PER_BCLK = (CLK_AUDIO_SEL == 1) ? 16 :
                              (CLK_AUDIO_SEL == 2) ? 25 : 5;
    localparam BCLK_HIGH    = (CLK_AUDIO_SEL == 1) ? 8  :
                              (CLK_AUDIO_SEL == 2) ? 13 : 3;
    // 采样节拍在最后一个 BCLK 周期内提前 2 拍给出，正好落在锁存沿之前
    localparam TICK_BCNT    = CLK_PER_BCLK - 3;

    // 帧内位置（0..63）与 BCLK 周期内位置（0..CLK_PER_BCLK-1）
    reg [5:0] bit_idx_r;
    reg [5:0] bcnt_r;

    always @(posedge clk_audio or negedge rst_n) begin
        if (!rst_n) begin
            bit_idx_r <= 6'd0;
            bcnt_r    <= 6'd0;
        end else if (bcnt_r == CLK_PER_BCLK - 1) begin
            bcnt_r    <= 6'd0;                                  // 一个 BCLK 周期结束
            bit_idx_r <= (bit_idx_r == 6'd63) ? 6'd0            // 一帧 64 bit
                                              : bit_idx_r + 6'd1;
        end else begin
            bcnt_r <= bcnt_r + 6'd1;
        end
    end

    //------------------------------------------------------------------
    // 时基：每 1600 拍一个 clk_audio 周期的高脉冲，抖动 0
    //------------------------------------------------------------------
    // Decode one clock early, then register the high-fanout timebase. The
    // resulting pulse is at exactly the original counter position, including
    // the first frame after reset; consumers no longer see a counter LUT chain.
    reg sample_tick_r;
    always @(posedge clk_audio or negedge rst_n) begin
        if (!rst_n) sample_tick_r <= 1'b0;
        else sample_tick_r <= (bit_idx_r == 6'd63) && (bcnt_r == TICK_BCNT-1);
    end
    assign sample_tick = sample_tick_r;

    //------------------------------------------------------------------
    // 左右各自锁存：取 sample_tick 沿之前的最终值（非阻塞赋值天然实现“沿前”语义）
    //------------------------------------------------------------------
    reg [23:0] slot_l;
    reg [23:0] slot_r;

    always @(posedge clk_audio or negedge rst_n) begin
        if (!rst_n) begin
            slot_l <= 24'd0;                                    // 复位后第一帧输出零
            slot_r <= 24'd0;
        end else if (sample_tick) begin
            slot_l <= sample_l;
            slot_r <= sample_r;
        end
    end

    //------------------------------------------------------------------
    // 32 bit 声道槽：1 位延时 + 24 bit 数据 + 7 位补零（标准 I2S）
    //------------------------------------------------------------------
    wire [31:0] word_l = {1'b0, slot_l, 7'b0};
    wire [31:0] word_r = {1'b0, slot_r, 7'b0};

    //------------------------------------------------------------------
    // BCLK 下降沿：bcnt 由 CLK_PER_BCLK-1 回到 0 的那个时钟沿
    // 左声道槽在 bit_idx 63 载入，右声道槽在 bit_idx 31 载入
    //------------------------------------------------------------------
    wire bclk_fall = (bcnt_r == CLK_PER_BCLK - 1);
    wire load_l    = bclk_fall && (bit_idx_r == 6'd63);
    wire load_r    = bclk_fall && (bit_idx_r == 6'd31);

    reg [31:0] sr;
    reg        din_r;

    wire [31:0] sr_next = load_l ? word_l :
                          load_r ? word_r : sr;

    always @(posedge clk_audio or negedge rst_n) begin
        if (!rst_n) begin
            sr    <= 32'd0;
            din_r <= 1'b0;
        end else if (bclk_fall) begin
            din_r <= sr_next[31];                               // DIN 与 BCLK 下降沿同一个时钟沿变化
            sr    <= {sr_next[30:0], 1'b0};
        end
    end

    assign i2s_din = din_r;

    //------------------------------------------------------------------
    // BCLK / LRCK 寄存输出，避免计数译码毛刺
    //   BCLK：一个周期内先低 (CLK_PER_BCLK-BCLK_HIGH) 拍，再高 BCLK_HIGH 拍，
    //         使其下降沿正好落在 DIN 变化的那个时钟沿上。
    //   LRCK：低 32 个 BCLK = 左声道，高 32 个 = 右声道。
    //------------------------------------------------------------------
    reg bclk_r;
    reg lrck_r;

    always @(posedge clk_audio or negedge rst_n) begin
        if (!rst_n) begin
            bclk_r <= 1'b0;
            lrck_r <= 1'b0;
        end else begin
            if (bcnt_r == CLK_PER_BCLK - BCLK_HIGH - 1)
                bclk_r <= 1'b1;
            else if (bclk_fall)
                bclk_r <= 1'b0;

            if (bclk_fall) begin
                if (bit_idx_r == 6'd31)      lrck_r <= 1'b1;    // 进入右声道槽
                else if (bit_idx_r == 6'd63) lrck_r <= 1'b0;    // 进入左声道槽
            end
        end
    end

    assign i2s_bclk = bclk_r;
    assign i2s_lrck = lrck_r;

endmodule


