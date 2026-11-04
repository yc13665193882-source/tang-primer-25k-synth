// -----------------------------------------------------------------------------
// fft128.v -- 128 点 radix-2 基 2 DIT FFT（定点 Q15，单块 128x32 缓冲）
// 由 scripts/gen_fft128.py 生成旋转因子表；B 组 U1 交付的一部分。
// 供 rtl/b_visual/visual_core_u1.v 的频谱显示使用，也可单独综合。
//
// 约定：
//   * 输入样本必须在 FFT 空闲(busy=0)时用 load_en/load_addr/load_data 写入，
//     load_addr 必须是"位反转"后的地址（调用方负责），这样 DIT 的输出即为自然序。
//   * start 单拍脉冲启动一次变换；done 单拍脉冲表示结果可读。
//   * 结果通过 rd_addr 读取，经 a_rd 和 d_rd 两拍有效。
//   * 每级蝶形都做 >>>1 归一化，总缩放 1/128（= 1/N），中间值不会溢出 16 bit。
// -----------------------------------------------------------------------------
`timescale 1ns/1ps

module fft128 (
    input  wire               clk,
    input  wire               rst_n,
    input  wire               load_en,
    input  wire [6:0]         load_addr,
    input  wire signed [15:0] load_data,
    input  wire               start,
    output reg                busy,
    output reg                done,
    input  wire [6:0]         rd_addr,
    output wire signed [15:0] rd_re,
    output wire signed [15:0] rd_im
);

    reg [31:0] mem [0:127];

    // {im[15:0], re[15:0]} = exp(-j*2*pi*j/128)，Q15
    function [31:0] twid;
        input [5:0] j;
        begin
            case (j)
                6'd00: twid = {16'sd0, 16'sd32767};
                6'd01: twid = {-16'sd1608, 16'sd32728};
                6'd02: twid = {-16'sd3212, 16'sd32609};
                6'd03: twid = {-16'sd4808, 16'sd32412};
                6'd04: twid = {-16'sd6393, 16'sd32137};
                6'd05: twid = {-16'sd7962, 16'sd31785};
                6'd06: twid = {-16'sd9512, 16'sd31356};
                6'd07: twid = {-16'sd11039, 16'sd30852};
                6'd08: twid = {-16'sd12539, 16'sd30273};
                6'd09: twid = {-16'sd14010, 16'sd29621};
                6'd10: twid = {-16'sd15446, 16'sd28898};
                6'd11: twid = {-16'sd16846, 16'sd28105};
                6'd12: twid = {-16'sd18204, 16'sd27245};
                6'd13: twid = {-16'sd19519, 16'sd26319};
                6'd14: twid = {-16'sd20787, 16'sd25329};
                6'd15: twid = {-16'sd22005, 16'sd24279};
                6'd16: twid = {-16'sd23170, 16'sd23170};
                6'd17: twid = {-16'sd24279, 16'sd22005};
                6'd18: twid = {-16'sd25329, 16'sd20787};
                6'd19: twid = {-16'sd26319, 16'sd19519};
                6'd20: twid = {-16'sd27245, 16'sd18204};
                6'd21: twid = {-16'sd28105, 16'sd16846};
                6'd22: twid = {-16'sd28898, 16'sd15446};
                6'd23: twid = {-16'sd29621, 16'sd14010};
                6'd24: twid = {-16'sd30273, 16'sd12539};
                6'd25: twid = {-16'sd30852, 16'sd11039};
                6'd26: twid = {-16'sd31356, 16'sd9512};
                6'd27: twid = {-16'sd31785, 16'sd7962};
                6'd28: twid = {-16'sd32137, 16'sd6393};
                6'd29: twid = {-16'sd32412, 16'sd4808};
                6'd30: twid = {-16'sd32609, 16'sd3212};
                6'd31: twid = {-16'sd32728, 16'sd1608};
                6'd32: twid = {-16'sd32767, 16'sd0};
                6'd33: twid = {-16'sd32728, -16'sd1608};
                6'd34: twid = {-16'sd32609, -16'sd3212};
                6'd35: twid = {-16'sd32412, -16'sd4808};
                6'd36: twid = {-16'sd32137, -16'sd6393};
                6'd37: twid = {-16'sd31785, -16'sd7962};
                6'd38: twid = {-16'sd31356, -16'sd9512};
                6'd39: twid = {-16'sd30852, -16'sd11039};
                6'd40: twid = {-16'sd30273, -16'sd12539};
                6'd41: twid = {-16'sd29621, -16'sd14010};
                6'd42: twid = {-16'sd28898, -16'sd15446};
                6'd43: twid = {-16'sd28105, -16'sd16846};
                6'd44: twid = {-16'sd27245, -16'sd18204};
                6'd45: twid = {-16'sd26319, -16'sd19519};
                6'd46: twid = {-16'sd25329, -16'sd20787};
                6'd47: twid = {-16'sd24279, -16'sd22005};
                6'd48: twid = {-16'sd23170, -16'sd23170};
                6'd49: twid = {-16'sd22005, -16'sd24279};
                6'd50: twid = {-16'sd20787, -16'sd25329};
                6'd51: twid = {-16'sd19519, -16'sd26319};
                6'd52: twid = {-16'sd18204, -16'sd27245};
                6'd53: twid = {-16'sd16846, -16'sd28105};
                6'd54: twid = {-16'sd15446, -16'sd28898};
                6'd55: twid = {-16'sd14010, -16'sd29621};
                6'd56: twid = {-16'sd12539, -16'sd30273};
                6'd57: twid = {-16'sd11039, -16'sd30852};
                6'd58: twid = {-16'sd9512, -16'sd31356};
                6'd59: twid = {-16'sd7962, -16'sd31785};
                6'd60: twid = {-16'sd6393, -16'sd32137};
                6'd61: twid = {-16'sd4808, -16'sd32412};
                6'd62: twid = {-16'sd3212, -16'sd32609};
                6'd63: twid = {-16'sd1608, -16'sd32728};
                default: twid = {16'sd0, 16'sd32767};
            endcase
        end
    endfunction

    reg [6:0]  a_rd;
    reg [31:0] d_rd;
    reg        we_r;
    reg [6:0]  wa_r;
    reg [31:0] wd_r;

    // we_r/wa_r/wd_r are driven only by the FFT FSM below (a single always
    // block) - assigning we_r here too made Gowin report EX2000 "constantly
    // driven from multiple places" and drop the whole module to a black box.
    always @(posedge clk) begin
        if (we_r) begin
            mem[wa_r] <= wd_r;
        end else if (load_en) begin
            mem[load_addr] <= {16'sd0, load_data};
        end
    end

    always @(posedge clk) d_rd <= mem[a_rd];

    assign rd_re = d_rd[15:0];
    assign rd_im = d_rd[31:16];

    // 复数乘法的 4 个实乘被合并到**唯一一只乘法器** mp 上顺序完成（S_M0..S_M3），
    // 每个蝶形从 4 拍变 7 拍。FFT 只在 visual_core_u1 的 F_WAIT 里被等 done，
    // 采集间隔是 128x1600 拍，时间极其富余，所以变慢只影响频谱刷新周期，
    // 不改变任何数值（算术逐位等价）。这样 4 只 MULTALU27X18 收成 1 只。
    localparam [3:0] S_PRE = 4'd0,
                     S_RDA = 4'd1,
                     S_RDB = 4'd2,
                     S_WA  = 4'd3,
                     S_WB  = 4'd4,
                     S_M0  = 4'd5,
                     S_M1  = 4'd6,
                     S_M2  = 4'd7,
                     S_M3  = 4'd8,
                     S_DONE = 4'd9,
                     S_BUTTERFLY = 4'd10,
                     S_SUMIM = 4'd11;

    reg [3:0]  st;
    reg [3:0]  stage;
    reg [7:0]  m_r, hm_r;
    reg [6:0]  k_r, j_r;
    reg signed [15:0] are, aim, bre, bim;
    reg signed [15:0] xre_r, xim_r, yre_r, yim_r;

    // ---- 唯一的一只乘法器：复数乘法 4 个实乘分 4 拍共用 ----
    reg  signed [15:0] ma_m, mb_m;
    reg  signed [31:0] p1r, p3r;
    reg  signed [47:0] tre_r;
    reg  signed [47:0] tim_r;
    wire signed [31:0] mp = ma_m * mb_m;
    reg signed [31:0] mp_r;
    // Unconditional product register lets the DSP absorb its output stage.
    // ROM -> multiplier and product -> complex sum are separate timing paths.
    always @(posedge clk)mp_r<=mp;

    wire [6:0] twidx = k_r << (4'd7 - stage);
    // 64 entries x 32 bit = 2 kbit, which the synthesizer packs into one pROM
    // block.  Forcing it into distributed logic saves that block but costs about
    // 2.2 MHz of Fmax, and adding a pipeline register in front of it cost as
    // much again (three standalone runs: 79.07 with the pROM straight into the
    // multiplier, 76.86 forced to logic plus a register, 76.83 pROM plus a
    // register).  So the plain pROM version is kept: BSRAM 24 with a 2.9% timing
    // margin rather than BSRAM 23 with 0.08%, and the captain listed timing as
    // the integration risk.  See the handoff notes for the trade-off.
    wire [31:0]        tw = twid(twidx[5:0]);
    wire signed [15:0] wr = tw[15:0];
    wire signed [15:0] wi = tw[31:16];

    wire signed [47:0] are48 = {{32{are[15]}}, are};
    wire signed [47:0] aim48 = {{32{aim[15]}}, aim};

    wire signed [47:0] mp48  = {{16{mp_r[31]}},mp_r};
    wire signed [47:0] p1r48 = {{16{p1r[31]}}, p1r};
    wire signed [47:0] p3r48 = {{16{p3r[31]}}, p3r};

    // tre = (bre*wr - bim*wi) >>> 15 ，在 mp = bim*wi 的那一拍成立
    // 注意移位量是 15 不是 16：twid 表是 Q15（32768 表示 1.0），
    // (x*32767)>>16 ≈ x/2 会让每级都少一半能量，输出幅度只有正确的约 1/7。
    // 这个错在冲激用例上看不出来（B 操作数几乎全是 0），只有单音用例能暴露。
    wire signed [47:0] tre_n = (p1r48 - mp48) >>> 15;
    // tim = (bre*wi + bim*wr) >>> 15 ，在 mp = bim*wr 的那一拍成立
    wire signed [47:0] tim_n = (p3r48 + mp48) >>> 15;

    // Register both complex products before the butterfly add/subtract.
    // This removes multiply -> product sum -> butterfly sum from one cycle.
    wire signed [47:0] xre_o = (are48 + tre_r) >>> 1;
    wire signed [47:0] xim_o = (aim48 + tim_r) >>> 1;
    wire signed [47:0] yre_o = (are48 - tre_r) >>> 1;
    wire signed [47:0] yim_o = (aim48 - tim_r) >>> 1;

    wire [7:0] jnxt = {1'b0, j_r} + m_r;
    wire [7:0] knxt = {1'b0, k_r} + 8'd1;
    wire       j_last = (jnxt >= 8'd128);
    wire       k_last = (knxt >= {1'b0, hm_r});
    wire       s_last = (stage >= 4'd7);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            busy  <= 1'b0;
            done  <= 1'b0;
            st    <= S_PRE;
            stage <= 4'd1;
            m_r   <= 8'd2;
            hm_r  <= 8'd1;
            k_r   <= 7'd0;
            j_r   <= 7'd0;
            a_rd  <= 7'd0;
        end else begin
            done <= 1'b0;
            we_r <= 1'b0;

            if (!busy) begin
                a_rd <= rd_addr;
                if (start) begin
                    busy  <= 1'b1;
                    stage <= 4'd1;
                    m_r   <= 8'd2;
                    hm_r  <= 8'd1;
                    k_r   <= 7'd0;
                    j_r   <= 7'd0;
                    a_rd  <= 7'd0;
                    st    <= S_PRE;
                end
            end else begin
                case (st)
                    S_PRE: begin
                        // B 操作数（mem[j+hm]）的地址必须在这里就摆好：d_rd 是同步读，
                        // 在 S_RDB 采到的其实是上一拍 a_rd 指向的内容。原先这一句写在
                        // S_RDA 里，导致 bre/bim 永远等于 mem[j]（= A 自己），蝶形退化成
                        // B=A —— 频谱整体是错的，只是过去 tb 只断言“最高 bin 有能量”
                        // 才没暴露。S_WB 已经把 a_rd 设成 j，这里改成 j+hm 正好让
                        // S_RDA 采到 A、S_RDB 采到 B。
                        a_rd <= j_r + hm_r[6:0];
                        st   <= S_RDA;
                    end
                    S_RDA: begin
                        are  <= d_rd[15:0];
                        aim  <= d_rd[31:16];
                        st   <= S_RDB;
                    end
                    S_RDB: begin
                        bre  <= d_rd[15:0];
                        bim  <= d_rd[31:16];
                        a_rd <= jnxt[6:0];
                        ma_m <= d_rd[15:0];          // = bre
                        mb_m <= wr;
                        st   <= S_M0;
                    end
                    S_M0: begin
                        ma_m <= bim;
                        mb_m <= wi;
                        st   <= S_M1;
                    end
                    S_M1: begin
                        p1r <= mp_r;                 // registered bre * wr
                        ma_m  <= bre;
                        mb_m  <= wi;
                        st    <= S_M2;
                    end
                    S_M2: begin
                        tre_r <= tre_n;              // registered bim * wi
                        ma_m <= bim;
                        mb_m <= wr;
                        st   <= S_M3;
                    end
                    S_M3: begin
                        p3r <= mp_r;                 // registered bre * wi
                        st <= S_SUMIM;
                    end
                    S_SUMIM: begin
                        tim_r <= tim_n;
                        st <= S_BUTTERFLY;
                    end
                    S_BUTTERFLY: begin
                        xre_r <= xre_o[15:0];
                        xim_r <= xim_o[15:0];
                        yre_r <= yre_o[15:0];
                        yim_r <= yim_o[15:0];
                        st    <= S_WA;
                    end
                    S_WA: begin
                        wa_r <= j_r;
                        wd_r <= {xim_r, xre_r};
                        we_r <= 1'b1;
                        st   <= S_WB;
                    end
                    S_WB: begin
                        wa_r <= j_r + hm_r[6:0];
                        wd_r <= {yim_r, yre_r};
                        we_r <= 1'b1;
                        if (!j_last) begin
                            j_r  <= jnxt[6:0];
                            a_rd <= jnxt[6:0];
                            // 同样必须回到 S_PRE：只有那里会把 a_rd 换成 j+hm，
                            // 直接跳 S_RDA 会让 S_RDB 采到的 B 还是 A 自己
                            // （当 A=B=0 时看不出来，任何非零输入都会错）。
                            st   <= S_PRE;
                        end else if (!k_last) begin
                            k_r  <= knxt[6:0];
                            j_r  <= knxt[6:0];
                            a_rd <= knxt[6:0];
                            // 必须回到 S_PRE 把 B 地址（j+hm）也摆好；直接跳 S_RDA
                            // 会跳过那一句，A/B 两个操作数都会取错地址。
                            st   <= S_PRE;
                        end else if (!s_last) begin
                            stage <= stage + 4'd1;
                            m_r   <= m_r << 1;
                            hm_r  <= hm_r << 1;
                            k_r   <= 7'd0;
                            j_r   <= 7'd0;
                            a_rd  <= 7'd0;
                            st    <= S_PRE;
                        end else begin
                            // 最后一只蝶形的 Y 写要到下一拍才真正落进 mem，
                            // 所以 done 必须再等一拍（S_DONE）才置起，
                            // 否则调用方一看到 done 就读 mem[127] 会读到旧值。
                            st <= S_DONE;
                        end
                    end
                    S_DONE: begin
                        busy <= 1'b0;
                        done <= 1'b1;
                        st   <= S_PRE;
                    end
                    default: st <= S_PRE;
                endcase
            end
        end
    end

endmodule


