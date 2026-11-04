// =============================================================================
//  record_downsample_u1.v  ---  B 侧录音低通抽取模块（U1 统一接口）
//
//  对应规范: docs/interfaces/U1/统一接口规范_U1.md  第 105 / 107 / 109 行
//
//  行为:
//    * 观察最终 I2S 立体样本（clk/rst, sample_tick, frame_id, sample_l/r,
//      capture_enable），不参与音频通路，不回压 I2S。
//    * 先以 25 位加法求左右平均（signed24），再经 97 阶线性相位低通，
//      每 3 个 48k 样本抽取 1 个 16k 样本。
//    * 定标（signed24 -> signed16）: Q15 系数和精确为 32768，即低通直流增益
//      1.0；录音输出为 16 位，故再算术右移 8 位并四舍五入（加 2^22），总增益
//      2^-8。24 位音频在本工程取满幅（peak ≈ 0.9 * 2^23），绝不可以用增益
//      1.0 直接饱和到 16 位——那会把全部正常节目源削平。移后饱和到
//      [-32768, 32767]，饱和即 clip_pulse。
//    * 低通系数/定标/频响/混叠抑制的独立参考:
//          scripts/design_record_filter.py   (numpy，独立于本 RTL)
//      结论: N=97, fc=7.0kHz, Hamming, Q15
//            通带 0~5.25kHz 波动 0.023dB；-3dB @ 6.80kHz；>11.2kHz 衰减 64.7dB
//            最坏混叠（8~24kHz 折叠进 0~8kHz） -53.5 dB @ 8.0kHz
//            sum(hq) = 32768 -> 定点直流增益 1.0；sum|hq| = 63832
//    * 全局抽取相位自复位起固定，第三个输入样本是第一个抽取点（dph==2）。
//    * capture_enable 在 sample_tick 取样；每次 0->1 样本序号清 0。
//    * 只对捕获期间输出 valid 的样本递增 record_index。
//    * record_valid 单拍、无 ready；record_sample/record_index 同拍稳定成对。
//    * 上电/复位后先丢弃前 N_TAP 个抽取点：样本环形缓冲推断为 BSRAM，其上电
//      内容未定义，写满 N_TAP 个样本之前抽头窗口会读到未定义值。因此 warm
//      计时（写满 N_TAP 个样本）之前不启动 MAC 作业，录音开头绝不夹带垃圾。
//      实物上电后约 N_TAP/48kHz ≈ 2.0 ms 起才可能交付，C 无需特殊处理。
//    * 固定流水线延迟: 抽取输入点所在 sample_tick -> record_valid 共 104 拍
//      （规范上限 128 拍）。链路: 发射1 + BSRAM输出1 + d2 1 + ma 1 + 乘积1
//      + 累加1 = 6 拍 + N_TAP-1 = 96 拍，共 102 拍锁存，第 104 拍输出 valid。
//    * 停止录音后不再交出新采样点；停录前已标记 capture 的在途样本仍会 flush。
//
//  时序: 单时钟域 clk_audio（76.8MHz）。MAC 每拍一个抽头，
//        97 抽头 + 5 级流水，抽取周期 192 拍，余量充足。
// =============================================================================
`default_nettype none

module record_downsample_u1 #(
    parameter integer N_TAP  = 97,      // FIR 抽头数（奇数，线性相位）
    parameter integer BUF_AW = 7        // 样本环形缓冲深度 = 2^BUF_AW = 128
)(
    input  wire               clk_audio,
    input  wire               rst_n,
    input  wire               sample_tick,
    input  wire [31:0]        frame_id,
    input  wire signed [23:0] sample_l,
    input  wire signed [23:0] sample_r,
    input  wire               capture_enable,

    output reg                record_valid,
    output reg  signed [15:0] record_sample,
    output reg  [31:0]        record_index,
    output reg                clip_pulse,
    output reg                filter_fault
);

    // 参数位选不能用 parameter 直接切片，先落到 localparam
    localparam [7:0] N_TAP8    = N_TAP;         // 97
    localparam [7:0] ACC_LAST  = N_TAP + 5;     // 102: mcnt>=5 且 mcnt<102 期间累加
    localparam [7:0] DONE_CNT  = N_TAP + 5;     // 102: 此拍 acc 已含最后一个抽头，锁存

    // ------------------------------------------------------------------ 系数 ROM
    // 由 scripts/design_record_filter.py 生成，Q15，sum = 32768。
    // 97 抽头线性相位对称，此处存前 49 个唯一系数（含中心抽点）。
    function signed [15:0] coef_of;
        input [6:0] i;
        begin
            case (i)
                7'd0 : coef_of =  16'sd0;
                7'd1 : coef_of = -16'sd14;
                7'd2 : coef_of = -16'sd18;
                7'd3 : coef_of = -16'sd8;
                7'd4 : coef_of =  16'sd11;
                7'd5 : coef_of =  16'sd25;
                7'd6 : coef_of =  16'sd20;
                7'd7 : coef_of = -16'sd4;
                7'd8 : coef_of = -16'sd32;
                7'd9 : coef_of = -16'sd39;
                7'd10: coef_of = -16'sd12;
                7'd11: coef_of =  16'sd33;
                7'd12: coef_of =  16'sd62;
                7'd13: coef_of =  16'sd43;
                7'd14: coef_of = -16'sd21;
                7'd15: coef_of = -16'sd83;
                7'd16: coef_of = -16'sd88;
                7'd17: coef_of = -16'sd15;
                7'd18: coef_of =  16'sd90;
                7'd19: coef_of =  16'sd140;
                7'd20: coef_of =  16'sd78;
                7'd21: coef_of = -16'sd67;
                7'd22: coef_of = -16'sd186;
                7'd23: coef_of = -16'sd169;
                7'd24: coef_of =  16'sd0;
                7'd25: coef_of =  16'sd205;
                7'd26: coef_of =  16'sd275;
                7'd27: coef_of =  16'sd120;
                7'd28: coef_of = -16'sd172;
                7'd29: coef_of = -16'sd375;
                7'd30: coef_of = -16'sd294;
                7'd31: coef_of =  16'sd60;
                7'd32: coef_of =  16'sd435;
                7'd33: coef_of =  16'sd512;
                7'd34: coef_of =  16'sd158;
                7'd35: coef_of = -16'sd412;
                7'd36: coef_of = -16'sd753;
                7'd37: coef_of = -16'sd512;
                7'd38: coef_of =  16'sd245;
                7'd39: coef_of =  16'sd989;
                7'd40: coef_of =  16'sd1061;
                7'd41: coef_of =  16'sd185;
                7'd42: coef_of = -16'sd1187;
                7'd43: coef_of = -16'sd2020;
                7'd44: coef_of = -16'sd1285;
                7'd45: coef_of =  16'sd1320;
                7'd46: coef_of =  16'sd5023;
                7'd47: coef_of =  16'sd8275;
                7'd48: coef_of =  16'sd9570;   // 中心抽点（吸收全部量化余量）
                default: coef_of = 16'sd0;
            endcase
        end
    endfunction

    // 线性相位对称展开：第 t 个抽头用第 min(t, N_TAP-1-t) 个唯一系数
    function [6:0] fold_idx;
        input [6:0] t;
        begin
            fold_idx = (t < (N_TAP - 1 - t)) ? t : (N_TAP - 1 - t);
        end
    endfunction

    // ------------------------------------------------------- 左右平均（25 位加法）
    wire signed [24:0] lr_sum = {sample_l[23], sample_l} + {sample_r[23], sample_r};
    wire signed [23:0] mono   = lr_sum[24:1];   // 25 位和取高 24 位 = 平均

    // ------------------------------------------------------------ 样本环形缓冲
    // 推断为 BSRAM（1 写口 + 1 同步读口）。写指针每 sample_tick 前进一格。
    reg  signed [23:0] sbuf [0:(1 << BUF_AW) - 1];
    reg  [BUF_AW-1:0]  wptr;
    reg  [BUF_AW-1:0]  raddr;
    reg  signed [23:0] rd_reg;          // BSRAM 输出寄存器（1 拍延迟）

    // ---------------------------------------------------------------- 抽取相位
    reg  [1:0] dph;                     // 自复位起固定，capture_enable 不影响
    wire       dec_pt = (dph == 2'd2);  // 第 3、6、9... 个输入样本

    // ---------------------------------------------------------------- 采集控制
    reg        cap_q;
    wire       cap_rise = capture_enable & ~cap_q;

    // ---------------------------------------------------------------- 帧号监视
    // frame_id 每个 sample_tick 递增 1（规范第 27 行）。跳变 = 上游丢/重样本，
    // 会破坏录音连续性，作为 sticky filter_fault 的一个来源。
    reg  [31:0] frame_prev;
    reg         frame_seen;
    wire        frame_bad = frame_seen & (frame_id != (frame_prev + 32'd1));

    // ---------------------------------------------------------------- MAC 引擎
    reg        job_busy;
    reg        job_cap;                 // 本次作业是否属于录音（输入点处取样）
    reg        job_kill;                // 0->1 取消在途旧作业（不得混进新录音序号）
    reg  [BUF_AW-1:0] base;
    reg  [7:0] mcnt;
    reg  [6:0] k1, k2, k3;
    reg  signed [23:0] d2, ma;
    reg  signed [15:0] mb;
    reg  signed [39:0] prod;
    reg  signed [39:0] acc;
    reg  signed [39:0] acc_final;
    reg  [31:0] idx_cur;                // 当前待提交样本的序号（与 record_sample 成对）

    // 缓冲预热：自复位起已写入的样本数，饱和于 N_TAP。BSRAM 上电内容未定义，
    // 写满 N_TAP 个样本后抽头窗口（base-0 .. base-(N_TAP-1)）才全部是真实数据。
    // 8 位足够：BUF_AW=7 => 深度 128，N_TAP <= 128。
    reg  [7:0]  warm;
    wire        warm_ok = (warm == N_TAP8);

    // 抽头 t 在 mcnt==t 发射，其乘积在 mcnt==t+5 落到 acc。
    // 因此只在 mcnt in [5, N_TAP+4] 期间累加；否则流水线里是重复的末抽头，
    // 继续累加会多算。mcnt==N_TAP+5 (=102) 时 acc 已最终稳定。
    wire mac_issue = job_busy && (mcnt < N_TAP8);
    wire acc_en    = job_busy && (mcnt >= 8'd5) && (mcnt < ACC_LAST);
    wire emit      = job_busy && (mcnt == DONE_CNT);

    // 说明：40 位累加器不需要溢出保护。系数绝对值之和 sum|hq| = 63832
    // （scripts/design_record_filter.py 输出），输入满幅 |sample| <= 2^23，
    // 故任意前缀和 |acc| <= 2^23 * 63832 = 535.5e9 < 2^39 = 549.8e9，
    // 40 位有符号可容纳，且前缀界不超过总和界。故此处不设 acc 溢出判定，
    // 只由饱和输出给出 clip_pulse。

    // Q15 定标 + 24->16 位宽定标：总增益 = 2^15 / 2^23 = 2^-8。
    // 右移 23 前加 2^22 做四舍五入。|acc| <= 2^38.96，移后 |y| <= 2^15.96
    // = 65170，18 位有符号足够，故 y18 不丢位。再饱和到 signed16。
    // 提交拍要用「本拍刚算完的 acc」，不能用 acc_final：acc_final <= acc 与
    // record_sample <= y16 在同一拍发生，此时 y16 仍由上一作业的 acc_final 决定，
    // 会整体滞后一次作业（实测 dut_acc 与金模型完全一致、但输出差一个作业）。
    wire signed [39:0] acc_out = emit ? acc : acc_final;
    wire signed [17:0] y18    = (acc_out + 40'sd4194304) >>> 23;
    wire               sat_hi = (y18 >  18'sd32767);
    wire               sat_lo = (y18 < -18'sd32768);
    wire               sat    = sat_hi | sat_lo;
    wire signed [15:0] y16    = sat_hi ? 16'sh7fff :
                                sat_lo ? 16'sh8000 : y18[15:0];

    always @(posedge clk_audio) begin
        if (!rst_n) begin
            wptr         <= {BUF_AW{1'b0}};
            raddr        <= {BUF_AW{1'b0}};
            rd_reg       <= 24'sd0;
            dph          <= 2'd0;
            cap_q        <= 1'b0;
            frame_prev   <= 32'd0;
            frame_seen   <= 1'b0;
            job_busy     <= 1'b0;
            job_cap      <= 1'b0;
            job_kill     <= 1'b0;
            base         <= {BUF_AW{1'b0}};
            mcnt         <= 8'd0;
            k1           <= 7'd0;
            k2           <= 7'd0;
            k3           <= 7'd0;
            d2           <= 24'sd0;
            ma           <= 24'sd0;
            mb           <= 16'sd0;
            prod         <= 40'sd0;
            acc          <= 40'sd0;
            acc_final    <= 40'sd0;
            record_valid <= 1'b0;
            record_sample<= 16'sd0;
            record_index <= 32'd0;
            idx_cur      <= 32'd0;
            warm         <= 8'd0;
            clip_pulse   <= 1'b0;
            filter_fault <= 1'b0;
        end else begin
            // ---------------------------------------------------- 采样域事件
            rd_reg <= sbuf[raddr];              // BSRAM 同步读（始终在跑）

            // 0->1 标志在途旧作业作废。放在作业启动之前，使「同拍启动的新作业」
            // 由后面的 job_kill <= 0 覆盖，即新作业永远不被自己这一拍取消。
            if (cap_rise) begin
                job_kill <= 1'b1;
            end

            if (sample_tick) begin
                sbuf[wptr] <= mono;             // 写入最终 I2S 的左右平均值
                wptr       <= wptr + 1'b1;
                if (!warm_ok) begin             // 预热计时，饱和于 N_TAP
                    warm <= warm + 8'd1;
                end

                cap_q <= capture_enable;        // capture_enable 在 sample_tick 取样

                if (frame_bad) begin
                    filter_fault <= 1'b1;       // sticky
                end
                frame_prev <= frame_id;
                frame_seen <= 1'b1;

                // 抽取相位：0,1,2,0,... 复位后第 3 个样本即 dph==2
                dph <= dec_pt ? 2'd0 : (dph + 2'd1);

                // 0->1 时样本序号在 always 末尾清 0（优先级最高）

                // 抽取点启动一次 MAC；预热未完成前不启动（缓冲历史未定义）
                if (dec_pt && !job_busy && warm_ok) begin
                    job_busy <= 1'b1;
                    job_cap  <= capture_enable;
                    job_kill <= 1'b0;           // 新作业不被取消
                    base     <= wptr;
                    mcnt     <= 8'd0;
                    acc      <= 40'sd0;
                end
            end

            // ---------------------------------------------------- MAC 流水线
            // 每拍发射一个抽头地址：tap t -> sbuf[base-t]
            if (mac_issue) begin
                raddr <= base - mcnt[BUF_AW-1:0];
                k1    <= mcnt[6:0];
                mcnt  <= mcnt + 8'd1;
            end else if (job_busy) begin
                mcnt <= mcnt + 8'd1;
            end

            k2   <= k1;
            k3   <= k2;
            d2   <= rd_reg;
            ma   <= d2;
            mb   <= coef_of(fold_idx(k3));
            prod <= ma * mb;

            if (acc_en) begin
                acc <= acc + prod;
            end

            // ---------------------------------------------------- 完成 / 提交
            if (emit) begin
                job_busy     <= 1'b0;
                acc_final    <= acc;            // 此拍 acc 已含最后一个抽头
                record_valid <= 1'b0;
                clip_pulse   <= 1'b0;
                if (job_cap && !job_kill && !cap_rise) begin
                    record_valid  <= 1'b1;
                    record_sample <= y16;
                    // 序号与样本成对：本拍输出 idx_cur，内部计数随后 +1，
                    // 使下游在同一拍看到的 index 正好属于该 sample。
                    record_index  <= idx_cur;
                    idx_cur       <= idx_cur + 32'd1;
                    clip_pulse    <= sat;
                end
            end else begin
                record_valid <= 1'b0;
                clip_pulse   <= 1'b0;
            end

            // 0->1 优先级最高：本拍即便有作业提交也不得占用新录音的序号 0
            if (cap_rise) begin
                record_index <= 32'd0;
                idx_cur      <= 32'd0;
            end
        end
    end

endmodule

`default_nettype wire


