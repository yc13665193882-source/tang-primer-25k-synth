// B: GW5A-25A PLLA wrapper. Default CLK_AUDIO_SEL=2: 50 -> 76.8 MHz.
// Alternatives: 0=15.36 MHz, 1=49.147727... MHz. See docs/clock_plan.md.
// Nominal fs is exactly 48 kHz for selections 0 and 2; oscillator tolerance remains.
`timescale 1ns/1ps

module audio_clock_gen #(
    parameter CLK_AUDIO_SEL = 2      // 默认 76.8 MHz，名义 48 kHz
) (
    input  wire clk_in,       // 50 MHz 板载晶振
    input  wire rst_n,        // 异步复位，低有效
    output wire clk_audio,    // 音频主时钟
    output wire pll_locked    // PLL 锁定指示，高有效
);

    //------------------------------------------------------------------
    // PLL 分频参数（三种方案，均已经过高云工具验证）
    //------------------------------------------------------------------
    localparam IDIV_SEL_C       = 1;
    localparam FBDIV_SEL_C      = (CLK_AUDIO_SEL == 1) ? 1  : 12;
    localparam MDIV_SEL_C       = (CLK_AUDIO_SEL == 1) ? 21 : 2;
    localparam MDIV_FRAC_SEL_C  = (CLK_AUDIO_SEL == 1) ? 5  : 0;
    localparam ODIV0_SEL_C      = (CLK_AUDIO_SEL == 1) ? 22 :
                                  (CLK_AUDIO_SEL == 2) ? 15 : 78;
    localparam ODIV0_FRAC_SEL_C = (CLK_AUDIO_SEL == 1) ? 0  :
                                  (CLK_AUDIO_SEL == 2) ? 5  : 1;

    // PLLA 复位：高有效，与外部低有效复位反相
    wire pll_reset = ~rst_n;

    //------------------------------------------------------------------
    // 高云 GW5A PLLA 原语
    //   ICP_SEL / LPF_RES 写 X，由高云软件按配置自动计算环路参数，
    //   这与 IP Core Generator 生成的默认行为一致。
    //   若团队改用 IP Core Generator 生成 PLL_ADV，只需保证这些分频参数相同。
    //------------------------------------------------------------------
    PLLA #(
        .FCLKIN            ("50.0"),        // 输入时钟频率(MHz)，软件用它计算参数
        .IDIV_SEL          (IDIV_SEL_C),
        .FBDIV_SEL         (FBDIV_SEL_C),
        .MDIV_SEL          (MDIV_SEL_C),
        .MDIV_FRAC_SEL     (MDIV_FRAC_SEL_C),
        .ODIV0_SEL         (ODIV0_SEL_C),
        .ODIV0_FRAC_SEL    (ODIV0_FRAC_SEL_C),
        .ODIV1_SEL         (8),
        .ODIV2_SEL         (8),
        .ODIV3_SEL         (8),
        .ODIV4_SEL         (8),
        .ODIV5_SEL         (8),
        .ODIV6_SEL         (8),
        .CLKOUT0_EN        ("TRUE"),
        .CLKOUT1_EN        ("FALSE"),
        .CLKOUT2_EN        ("FALSE"),
        .CLKOUT3_EN        ("FALSE"),
        .CLKOUT4_EN        ("FALSE"),
        .CLKOUT5_EN        ("FALSE"),
        .CLKOUT6_EN        ("FALSE"),
        .CLKFB_SEL         ("INTERNAL"),
        .CLK0_IN_SEL       (1'b0),
        .CLK0_OUT_SEL      (1'b0),
        .CLK1_IN_SEL       (1'b0),
        .CLK1_OUT_SEL      (1'b0),
        .CLK2_IN_SEL       (1'b0),
        .CLK2_OUT_SEL      (1'b0),
        .CLK3_IN_SEL       (1'b0),
        .CLK3_OUT_SEL      (1'b0),
        .CLK4_IN_SEL       (2'b00),
        .CLK4_OUT_SEL      (1'b0),
        .CLK5_IN_SEL       (1'b0),
        .CLK5_OUT_SEL      (1'b0),
        .CLK6_IN_SEL       (1'b0),
        .CLK6_OUT_SEL      (1'b0),
        .CLKOUT0_DT_DIR    (1'b1),
        .CLKOUT1_DT_DIR    (1'b1),
        .CLKOUT2_DT_DIR    (1'b1),
        .CLKOUT3_DT_DIR    (1'b1),
        .CLKOUT0_DT_STEP   (0),
        .CLKOUT1_DT_STEP   (0),
        .CLKOUT2_DT_STEP   (0),
        .CLKOUT3_DT_STEP   (0),
        .DYN_DPA_EN        ("FALSE"),
        .DYN_PE0_SEL       ("FALSE"),
        .DYN_PE1_SEL       ("FALSE"),
        .DYN_PE2_SEL       ("FALSE"),
        .DYN_PE3_SEL       ("FALSE"),
        .DYN_PE4_SEL       ("FALSE"),
        .DYN_PE5_SEL       ("FALSE"),
        .DYN_PE6_SEL       ("FALSE"),
        .RESET_I_EN        ("FALSE"),
        .RESET_O_EN        ("FALSE"),
        .ICP_SEL           (6'bXXXXXX),     // X = 由高云软件自动计算
        .LPF_RES           (3'bXXX),        // X = 由高云软件自动计算
        .LPF_CAP           (2'b00),
        .SSC_EN            ("FALSE")
    ) u_plla (
        .CLKIN          (clk_in),
        .CLKFB          (1'b0),
        .RESET          (pll_reset),
        .PLLPWD         (1'b0),
        .RESET_I        (1'b0),
        .RESET_O        (1'b0),
        .PSSEL          (3'b000),
        .PSDIR          (1'b0),
        .PSPULSE        (1'b0),
        .SSCPOL         (1'b0),
        .SSCON          (1'b0),
        .SSCMDSEL       (7'd0),
        .SSCMDSEL_FRAC  (3'd0),
        .MDCLK          (1'b0),
        .MDOPC          (2'b00),
        .MDAINC         (1'b0),
        .MDWDI          (8'h00),
        .MDRDO          (),
        .CLKOUT0        (clk_audio),
        .CLKOUT1        (),
        .CLKOUT2        (),
        .CLKOUT3        (),
        .CLKOUT4        (),
        .CLKOUT5        (),
        .CLKOUT6        (),
        .CLKFBOUT       (),
        .LOCK           (pll_locked)
    );

endmodule


