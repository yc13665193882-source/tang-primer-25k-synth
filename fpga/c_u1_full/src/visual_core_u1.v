// -----------------------------------------------------------------------------
// visual_core_u1.v -- U1 显示核心：HUB75E 扫描 + 5 种显示模式
// Owner: B. 目标位置 rtl/b_visual/visual_core_u1.v。端口逐字照抄
// docs/interfaces/U1/u1_ports.v，参数为新增（不改端口）。
//
// 设计要点（对照 统一接口规范_U1.md §1/§2/§6）：
//   * 全模块只在 clk_audio 单一时钟域内工作，**不派生新时钟、不用门控时钟**。
//     hub_clk 是普通寄存器输出（在 pix_ce 上翻转），供面板移位使用。
//   * 复位/未初始化时 hub_oe_n = 1（高消隐），6 路 RGB、row、lat 全为 0。
//   * state_valid/state_ready 握手一整份快照；state_ready 恒 1，
//     B 只保留最新快照，跳过中间画面，刷新绝不对 C 反压。
//   * 显示刷新与 FFT 都在本域内分时使用，不影响音频侧（本模块无 ready）。
//
// 扫描时序（1/32 扫描，64x64 面板）：
//   每个"切片"(slice) 有 COL_TOT 个像素节拍：0..63 移位(oe 高)、64 锁存、65..95 显示(oe 低)
//   32 个切片 × 32 行 × 96 像素节拍 × 4 clk_audio ≈ 5.12 ms/帧 ≈ 195 Hz 刷新
//   hub_row[4:0] = 行号；RGB1 驱动 y = row，RGB2 驱动 y = row+32。
//   灰度用 32 级线性 PWM：像素在 slice < mag 的切片里点亮。
//   亮度通过把 mag 乘以 brightness/256 近似实现（一次小位宽乘法，不占 DSP 预算的大头）。
//
// 显示模式 display_mode：0 键位/曲谱、1 波形、2 频谱(128 点 FFT)、
//                        3 李萨如、4 参数菜单、5~7 保留(按 0 处理)
//   波形/李萨如/频谱都取自真实 I2S 样本（sample_l/sample_r + sample_tick）。
// -----------------------------------------------------------------------------
`timescale 1ns/1ps

module visual_core_u1 #(
    parameter integer PIX_DIV  = 2,      // 每 PIX_DIV 个 clk_audio 产生一个像素节拍
    parameter integer COL_TOT  = 96,     // 每个切片的像素节拍数（64 移位 + 1 锁存 + 31 显示）
    parameter integer COL_LAT  = 64,     // 锁存所在的像素节拍
    parameter integer SLICES   = 32,     // 灰度切片数（5 bit PWM）
    parameter integer ROWS     = 32,     // 1/32 扫描的行数
    parameter integer WAVE_DEC = 8,      // 波形/李萨如的抽取比（每 8 个 sample_tick 取一点）
    parameter integer FFT_N    = 128,    // 频谱 FFT 点数
    parameter integer ENABLE_UI_STATE = 0,
    parameter integer ENABLE_PRESETS = 0,ENABLE_CHALLENGE = 0
) (
    input  wire               clk_audio,
    input  wire               rst_n,
    input  wire               sample_tick,
    input  wire [31:0]        frame_id,
    input  wire signed [23:0] sample_l,
    input  wire signed [23:0] sample_r,
    input  wire               state_valid,
    input  wire [7:0]         keys_down,
    input  wire [7:0]         target_keys,
    input  wire [7:0]         beat_phase,
    input  wire [15:0]        score_step,
    input  wire [2:0]         display_mode,
    input  wire [3:0]         timbre,
    input  wire [15:0]        gain_q15,
    input  wire signed [17:0] bend_cents_q8,
    input  wire [15:0]        vibrato_depth_cents_q8,
    input  wire [7:0]         brightness,
    input  wire [7:0]         status_flags,
    input  wire [31:0]        ui_state,
    input wire [7:0] scene_id,scene_status,
    input wire scene_busy,challenge_active,
    input wire [255:0] challenge_status,
    output wire challenge_row_valid,
    input wire challenge_row_ready,
    output wire [6:0] challenge_row_index,
    input wire challenge_row_result_valid,
    input wire [15:0] challenge_row_data,
    output wire               state_ready,
    output wire               hub_r1,
    output wire               hub_g1,
    output wire               hub_b1,
    output wire               hub_r2,
    output wire               hub_g2,
    output wire               hub_b2,
    output wire [4:0]         hub_row,
    output wire               hub_clk,
    output wire               hub_lat,
    output wire               hub_oe_n
);

    // ---------------------------------------------------------------- 快照寄存器
    assign state_ready = 1'b1;

    reg [7:0]  keys_q;
    reg [7:0]  tgt_q;
    reg [7:0]  beat_q;
    reg [15:0] score_q;
    reg [2:0]  mode_q;
    reg [3:0]  timb_q;
    reg [15:0] gain_q;
    reg signed [17:0] bend_q;
    reg [15:0] vib_q;
    reg [7:0]  bri_q;
    reg [7:0]  stat_q;
    reg [31:0] ui_q;
    reg [14:0] ui_mode_glyph,ui_item_glyph;
    reg [74:0] view_label;

    // Five 3x5 glyphs: applied number and a readable view name. Decode once
    // per state snapshot, keeping font selection out of the pixel critical path.
    function [74:0] view_glyphs;
        input [2:0] view;
        begin case(view)
            0:view_glyphs={15'b111_101_101_101_111,15'b101_101_110_101_101,15'b111_100_110_100_111,15'b101_101_010_010_010,15'd0}; // 0KEY
            1:view_glyphs={15'b010_110_010_010_111,15'b101_101_101_111_101,15'b010_101_111_101_101,15'b101_101_101_101_010,15'b111_100_110_100_111}; // 1WAVE
            2:view_glyphs={15'b110_001_010_100_111,15'b111_100_111_001_111,15'b110_101_110_100_100,15'b111_100_110_100_111,15'b111_100_100_100_111}; // 2SPEC
            3:view_glyphs={15'b110_001_010_001_110,15'b101_101_010_101_101,15'b101_101_010_010_010,15'd0,15'd0}; // 3XY
            default:view_glyphs=75'd0;
        endcase end
    endfunction

    function [74:0] scene_glyphs;
        input [7:0] scene,code;
        input busy;
        begin
            if(busy)scene_glyphs={15'b101_101_101_111_101,15'b010_101_111_101_101,15'b111_010_010_010_111,15'b111_010_010_010_010,15'd0}; // WAIT
            else if(code!=0)scene_glyphs={15'b111_100_110_100_111,15'b110_101_110_101_101,15'b110_101_110_101_101,15'd0,15'd0}; // ERR
            else case(scene)
                0:scene_glyphs={15'b110_101_110_100_100,15'b111_010_010_010_111,15'b010_101_111_101_101,15'b101_111_111_101_101,15'b111_101_101_101_111}; // PIANO
                1:scene_glyphs={15'b111_101_101_101_111,15'b110_101_110_101_101,15'b111_100_101_101_111,15'b010_101_111_101_101,15'b101_111_111_101_101}; // ORGAN
                2:scene_glyphs={15'b111_100_111_001_111,15'b110_101_110_100_100,15'b010_101_111_101_101,15'b111_100_100_100_111,15'b111_100_110_100_111}; // SPACE
                3:scene_glyphs={15'b111_100_100_100_111,15'b101_101_111_101_101,15'b111_101_101_101_111,15'b110_101_110_101_101,15'd0}; // CHOR
                4:scene_glyphs={15'b110_101_101_101_110,15'b111_100_110_100_111,15'b100_100_100_100_111,15'b010_101_111_101_101,15'b101_101_010_010_010}; // DELAY
                default:scene_glyphs={15'b101_101_101_101_111,15'b111_100_111_001_111,15'b111_100_110_100_111,15'b110_101_110_101_101,15'd0}; // USER
            endcase
        end
    endfunction

    // 3x5 header glyphs, decoded only when the atomic UI snapshot arrives.
    // P=perform, S=settings, R=practice; T/D/B/G are the editable fields.
    function [14:0] mode_glyph;
        input [1:0] mode;
        begin case(mode)
            0:mode_glyph=15'b110_101_110_100_100;
            1:mode_glyph=15'b111_100_111_001_111;
            default:mode_glyph=15'b110_101_110_101_101;
        endcase end
    endfunction
    function [2:0] glyph_row_bits;
        input [14:0] glyph;
        input [2:0] row;
        begin case(row)
            0:glyph_row_bits=glyph[14:12];1:glyph_row_bits=glyph[11:9];
            2:glyph_row_bits=glyph[8:6];3:glyph_row_bits=glyph[5:3];
            4:glyph_row_bits=glyph[2:0];default:glyph_row_bits=0;
        endcase end
    endfunction
    function [14:0] item_glyph;
        input [5:0] ui;
        begin
            if(ui[1:0]==1)case(ui[3:2])
                0:item_glyph=ENABLE_PRESETS!=0 ? 15'b111_100_100_100_111 : 15'b111_010_010_010_010;
                1:item_glyph=15'b110_101_101_101_110;
                2:item_glyph=15'b110_101_110_101_110;
                3:item_glyph=15'b111_100_101_101_111;
            endcase
            else case(ui[5:4])
                0:item_glyph=15'b010_110_010_010_111;
                1:item_glyph=15'b110_001_010_100_111;
                default:item_glyph=15'b101_101_101_101_111;
            endcase
        end
    endfunction
    function [7:0] header_px;
        input [5:0] y,c;
        input [31:0] ui;
        input [14:0] mg,ig;
        input [74:0] vg;
        reg on;
        reg [2:0] color;
        reg [2:0] glyph_row;
        begin
            on=0;color=ui[1:0]==2 ? 3'd6 : 3'd1;
            glyph_row=0;
            if(y<5)begin
                if(c>=1 && c<=3)begin glyph_row=glyph_row_bits(mg,y[2:0]);on=glyph_row[2'd3-c[1:0]];end
                else if(c>=9 && c<=11)begin glyph_row=glyph_row_bits(ig,y[2:0]);on=glyph_row[2'd3-c[1:0]];end
                else if(c>=17 && c<=21)begin
                    color=ui[6] ? 3'd2 : 3'd5;
                    if(ui[7])on=c==17 || c==18 || c==20 || c==21;
                    else if(ui[6])on=(c-17 <= (y<=2 ? y : 4-y));
                    else on=y>=1 && y<=3 && c>=18 && c<=20;
                end else if(c>=25 && c<=27 && ui[15:8]!=0)begin color=3'd4;on=c==26 && y!=3;end
                else if(c>=31 && c<=33 && ui[16])begin color=3'd5;on=y==0 || y==4 || c==32;end
                else if(c>=40 && c<60 && c[1:0]!=3 &&
                        (ui[1:0]==0 || (ui[1:0]==1 && (ui[3:2]==1 || (ENABLE_PRESETS!=0 && ui[3:2]==0)))))begin
                    case(c[5:2])
                        10:glyph_row=glyph_row_bits(vg[74:60],y[2:0]);
                        11:glyph_row=glyph_row_bits(vg[59:45],y[2:0]);
                        12:glyph_row=glyph_row_bits(vg[44:30],y[2:0]);
                        13:glyph_row=glyph_row_bits(vg[29:15],y[2:0]);
                        default:glyph_row=glyph_row_bits(vg[14:0],y[2:0]);
                    endcase
                    color=3'd1;on=glyph_row[2-c[1:0]];
                end
            end
            header_px=on ? {color,5'd31} : 8'd0;
        end
    endfunction

    // ---------------------------------------------------------------- 显示缓冲
    // Wave/spectrum use synchronous RAM; validity replaces bulk memory reset.
    // The scanner's two audio clocks per half pixel leave one prefetch edge.
    // Two 64-column pages occupy the same single BSRAM budget. The scanner
    // reads the front page while a triggered trace fills the other page.
    (* syn_ramstyle = "block_ram" *) reg [5:0] wav_q  [0:127];
    (* syn_ramstyle = "block_ram" *) reg [5:0] spec_q [0:63];
    reg [63:0] spec_valid;
    reg wave_front,wave_front_valid;
    reg [5:0] wav_rd, spec_rd, wav_forward, spec_forward;
    reg wav_rd_valid, spec_rd_valid, wav_collision, spec_collision;
    wire [5:0] wav_pixel, spec_pixel;
    (* syn_ramstyle = "block_ram" *) reg [11:0] xy_memory [0:63];
    reg [63:0] xy_valid;
    reg [11:0] xy_scan_data, xy_env_data, xy_forward;
    reg xy_collision, xy_env_valid;
    wire [11:0] xy_scan_value;

    // ---------------------------------------------------------------- 像素渲染
    wire [17:0] bend_abs = bend_q[17] ? (~bend_q + 18'd1) : bend_q;

    // 返回 {颜色码[2:0], 强度[4:0]}。只读本模块的显示缓冲与快照。
    function [7:0] render_px;
        input [5:0] y;
        input [5:0] c;
        input [5:0] wave_value;
        input [5:0] spectrum_value;
        // Verilog function calls otherwise update only when their explicit
        // arguments change; keep every combinational display dependency here.
        input [124:0] paint_state;
        reg [2:0] mode_q;
        reg [7:0] stat_q,beat_q,keys_q,tgt_q,bri_q;
        reg [15:0] score_q,gain_q,vib_q;
        reg [3:0] timb_q;
        reg signed [17:0] bend_q;
        reg [17:0] bend_abs;
        reg [5:0] low_value,high_value;
        reg [2:0] code;
        reg [4:0] mag;
        reg [5:0] bar;
        reg [6:0] bartop;
        begin
            {mode_q,stat_q,beat_q,score_q,keys_q,tgt_q,timb_q,gain_q,bend_q,vib_q,bri_q,low_value,high_value}=paint_state;
            bend_abs=bend_q[17] ? (~bend_q + 18'd1) : bend_q;
            code = 3'd0;
            mag  = 5'd0;
            bar  = 6'd0;
            case (mode_q)
                3'd0: begin
                    if ((y >= 6'd58) && (y <= 6'd59) && stat_q[c[2:0]]) begin
                        code = 3'd5;            // 状态灯：琥珀
                        mag  = 5'd31;
                    end else if ((y < 6'd4) && (c[5:3] == beat_q[7:5])) begin
                        code = 3'd4;            // 节拍指示：红
                        mag  = 5'd31;
                    end else if ((y >= 6'd60) && ({1'b0, c} < {1'b0, score_q[15:10]})) begin
                        code = 3'd3;            // 曲谱进度条：蓝
                        mag  = 5'd31;
                    end else if ((y >= 6'd8) && (y <= 6'd55) &&
                                 (keys_q[c[5:3]] | tgt_q[c[5:3]])) begin
                        if (keys_q[c[5:3]] & tgt_q[c[5:3]]) begin
                            code = 3'd1;        // 按下且是目标键：白
                            mag  = 5'd31;
                        end else if (keys_q[c[5:3]]) begin
                            code = 3'd2;        // 按下：绿
                            mag  = 5'd31;
                        end else begin
                            code = 3'd3;        // 仅目标：暗蓝
                            mag  = 5'd20;
                        end
                    end
                end
                3'd1: begin
                    if (wave_value == y) begin
                        code = 3'd5;            // 波形：琥珀
                        mag  = 5'd31;
                    end
                end
                3'd2: begin
                    bartop = 7'd64 - {1'b0, spectrum_value};
                    if ({1'b0, y} >= bartop) begin
                        mag  = 5'd31;
                        if (c[5:1] > 5'd16) begin
                            code = 3'd4;        // 高频：红
                        end else begin
                            code = 3'd2;        // 低频：绿
                        end
                    end
                end
                3'd3: begin
                    if ((y >= low_value) && (y <= high_value)) begin
                        code = 3'd6;            // 李萨如：青
                        mag  = 5'd31;
                    end
                end
                3'd4: begin
                    if (y <= 6'd7) begin
                        // gain_q15 的全量程是 0..32768：32768 只有 bit15 置位，
                        // 取 [14:9] 会把满音量显示成空条（P2-1）。端点处理：
                        // 0->0、16384->32、32767->63、32768->63，单调不减。
                        bar = gain_q[15] ? 6'd63 : gain_q[14:9];
                        code = 3'd2;
                    end else if ((y >= 6'd10) && (y <= 6'd17)) begin
                        bar = vib_q[15:10];
                        code = 3'd5;
                    end else if ((y >= 6'd20) && (y <= 6'd27)) begin
                        bar = bend_abs[15:10];
                        code = 3'd6;
                    end else if ((y >= 6'd30) && (y <= 6'd37)) begin
                        bar = bri_q[7:2];
                        code = 3'd1;
                    end else if ((y >= 6'd40) && (y <= 6'd47)) begin
                        bar = {timb_q, 2'b00};
                        code = 3'd7;
                    end else begin
                        bar = 6'd0;
                        code = 3'd0;
                    end
                    if (bar > c) begin
                        mag = 5'd31;
                    end else begin
                        code = 3'd0;
                        mag  = 5'd0;
                    end
                end
                default: begin
                    code = 3'd0;
                    mag  = 5'd0;
                end
            endcase
            render_px = {code, mag};
        end
    endfunction

    // 颜色码 -> RGB555（纯常量，无乘法）
    function [14:0] code_rgb;
        input [2:0] code;
        begin
            case (code)
                3'd1:    code_rgb = {5'd31, 5'd31, 5'd31};   // 白
                3'd2:    code_rgb = {5'd0,  5'd26, 5'd0};    // 绿
                3'd3:    code_rgb = {5'd0,  5'd0,  5'd26};   // 蓝
                3'd4:    code_rgb = {5'd31, 5'd0,  5'd0};    // 红
                3'd5:    code_rgb = {5'd31, 5'd18, 5'd0};    // 琥珀
                3'd6:    code_rgb = {5'd0,  5'd28, 5'd28};   // 青
                3'd7:    code_rgb = {5'd28, 5'd0,  5'd28};   // 品红
                default: code_rgb = {5'd0,  5'd0,  5'd0};
            endcase
        end
    endfunction

    // ---------------------------------------------------------------- 扫描计数
    reg [7:0] pdiv;
    wire      pix_ce = (pdiv == (PIX_DIV - 1));
    reg       hub_clk_r;
    reg [7:0] px;
    reg [4:0] sl;
    reg [4:0] rw;
    reg       lat_r;
    reg       oe_r;
    reg [14:0] rgb_t;
    reg [14:0] rgb_b;

    // Maintain a one-pixel lookahead with its own counter registers. Previously
    // px -> increment/wrap -> RAM mux -> render crossed the entire pixel path.
    // These registers have exactly the same coordinates before every phase.
    reg [7:0] npx;
    reg [4:0] nsl, nrw;
    wire       pwrap = (px == (COL_TOT - 1));
    wire       swrap = pwrap && (sl == (SLICES - 1));
    wire       frame_end = swrap && (rw == (ROWS - 1));

    wire [5:0] ncol  = npx[5:0];
    assign xy_scan_value = !xy_valid[ncol] ? {6'd63,6'd0} :
        PIX_DIV<2 ? xy_memory[ncol] :
        (xy_collision ? xy_forward : xy_scan_data);
    // PIX_DIV=1 retains the original asynchronous lookup for that accelerated
    // simulation configuration. Production PIX_DIV=2 infers only RAM reads.
    assign wav_pixel = PIX_DIV < 2 ? (wave_front_valid ? wav_q[{wave_front,ncol}] : 6'd36) :
        (wav_rd_valid ? wav_rd : 6'd36);
    assign spec_pixel = PIX_DIV < 2 ? (spec_valid[ncol] ? spec_q[ncol] : 6'd0) :
        (spec_collision ? spec_forward : spec_rd_valid ? spec_rd : 6'd0);
    wire [5:0] ytop  = {1'b0, nrw};
    wire [5:0] ybot  = {1'b1, nrw};

    wire [124:0] paint_state = {mode_q,stat_q,beat_q,score_q,keys_q,tgt_q,timb_q,
        gain_q,bend_q,vib_q,bri_q,xy_scan_value};
    wire [7:0] pt_base = render_px(ytop, ncol, wav_pixel, spec_pixel, paint_state);
    wire [7:0] pt_header = header_px(ytop,ncol,ui_q,ui_mode_glyph,ui_item_glyph,view_label);
    wire [7:0] challenge_pt,challenge_pb;
    wire show_challenge=ENABLE_CHALLENGE!=0 && challenge_active &&
        (mode_q==0 || (ENABLE_UI_STATE!=0 && ui_q[1:0]==2));
    generate if(ENABLE_CHALLENGE!=0)begin: g_challenge_display
        challenge_display_u1 display(.clk_audio(clk_audio),.rst_n(rst_n),.scan_row(nrw),
            .prefetch_next(nsl==SLICES-1 && npx==COL_LAT),.column(ncol),.keys_down(keys_q),.status(challenge_status),
            .row_valid(challenge_row_valid),.row_ready(challenge_row_ready),.row_index(challenge_row_index),
            .row_result_valid(challenge_row_result_valid),.row_data(challenge_row_data),
            .pixel_top(challenge_pt),.pixel_bottom(challenge_pb));
    end else begin: g_no_challenge_display
        assign challenge_row_valid=0;assign challenge_row_index=0;assign challenge_pt=0;assign challenge_pb=0;
    end endgenerate
    wire [7:0] pt = show_challenge ? challenge_pt : ENABLE_UI_STATE!=0 && ytop<6 ? pt_header :
        ENABLE_UI_STATE!=0 && ui_q[1:0]==2 && ytop<8 ?
            (ncol[5:3]==beat_q[7:5] ? {3'd4,5'd31} : 8'd0) : pt_base;
    wire [7:0] pb = show_challenge ? challenge_pb : render_px(ybot, ncol, wav_pixel, spec_pixel, paint_state);

    // 一级渲染流水线：在“上升沿相位”把该像素的渲染结果锁存，使
    // 「RAM 读 -> 5 模式选择 -> 取色/取亮度」这条长组合路径终止在寄存器上；
    // 下一个（下降沿）相位再用短路径（5x8 乘法 + 比较 + 8->3 编码）提交到 RGB。
    // 时间关系：相位 A(px=P-1, npx=P) 锁存 render(P)；相位 B(px<-P) 提交 f(render(P))。
    reg [7:0] pt_r, pb_r;
    reg [4:0] sl_r;

    // Exact PWM thresholds for every intensity emitted by the renderer.
    // mag*bri5 > slice*32 iff slice < ceil(mag*bri5/32). Capture the
    // four nontrivial thresholds with the same snapshot edge as bri_q;
    // no extra pixel, brightness, or HUB75 output cycle is introduced.
    reg [4:0] pwm3_q,pwm12_q,pwm20_q,pwm22_q;
    wire [9:0] brightness5={5'd0,brightness[7:3]};
    wire [9:0] threshold3=(brightness5<<1)+brightness5+10'd31;
    wire [9:0] threshold12=(brightness5<<3)+(brightness5<<2)+10'd31;
    wire [9:0] threshold20=(brightness5<<4)+(brightness5<<2)+10'd31;
    wire [9:0] threshold22=(brightness5<<4)+(brightness5<<2)+(brightness5<<1)+10'd31;
    function pwm_on;
        input [4:0] mag,slice,bri,pwm3,pwm12,pwm20,pwm22;
        begin case(mag)
            5'd3:pwm_on=slice<pwm3;
            5'd12:pwm_on=slice<pwm12;
            5'd20:pwm_on=slice<pwm20;
            5'd22:pwm_on=slice<pwm22;
            5'd31:pwm_on=slice<bri;
            default:pwm_on=1'b0; // Only zero remains in the renderer domain.
        endcase end
    endfunction
    wire [14:0] ct=code_rgb(pt_r[7:5]),cb=code_rgb(pb_r[7:5]);
    wire on_t=pwm_on(pt_r[4:0],sl_r,bri_q[7:3],pwm3_q,pwm12_q,pwm20_q,pwm22_q);
    wire on_b=pwm_on(pb_r[4:0],sl_r,bri_q[7:3],pwm3_q,pwm12_q,pwm20_q,pwm22_q);

    wire [14:0] n_rgb_t = on_t ? ct : 15'd0;
    wire [14:0] n_rgb_b = on_b ? cb : 15'd0;
    wire        n_lat   = (npx == COL_LAT);
    wire        n_oe    = ~(npx > COL_LAT);

    // ---------------------------------------------------------------- 主时序
    // 数据在 hub_clk 下降沿更新，保证面板在上升沿采到稳定数据。
    always @(posedge clk_audio) begin
        if (!rst_n) begin
            pdiv     <= 8'd0;
            hub_clk_r<= 1'b0;
            px       <= 8'd0;
            sl       <= 5'd0;
            rw       <= 5'd0;
            npx      <= 8'd1;
            nsl      <= 5'd0;
            nrw      <= 5'd0;
            lat_r    <= 1'b0;
            oe_r     <= 1'b1;      // 复位即高消隐
            rgb_t    <= 15'd0;
            rgb_b    <= 15'd0;
            pt_r     <= 8'd0;
            pb_r     <= 8'd0;
            sl_r     <= 5'd0;
        end else begin
            if (pix_ce) begin
                pdiv      <= 8'd0;
                hub_clk_r <= ~hub_clk_r;
                if (!hub_clk_r) begin         // 本级之后为上升沿：预取下一像素
                    pt_r  <= pt;
                    pb_r  <= pb;
                    sl_r  <= nsl;
                end else begin                // 本级之后为下降沿：提交数据/位置
                    px    <= npx;
                    sl    <= nsl;
                    rw    <= nrw;
                    npx   <= npx == COL_TOT-1 ? 8'd0 : npx+8'd1;
                    if (npx == COL_TOT-1) begin
                        nsl <= nsl == SLICES-1 ? 5'd0 : nsl+5'd1;
                        if (nsl == SLICES-1)
                            nrw <= nrw == ROWS-1 ? 5'd0 : nrw+5'd1;
                    end
                    lat_r <= n_lat;
                    oe_r  <= n_oe;
                    rgb_t <= n_rgb_t;
                    rgb_b <= n_rgb_b;
                end
            end else begin
                pdiv <= pdiv + 8'd1;
            end
        end
    end

    // Shift exactly 64 pixels. px changes only on the internal falling phase,
    // so this output enable cannot glitch a high pulse. Blanking clocks must
    // not reach the panel while LAT is high: some HUB75 latches are transparent
    // during LAT and an extra edge rotates column zero onto the far right.
    assign hub_clk  = hub_clk_r && px < COL_LAT;
    assign hub_lat  = lat_r;
    assign hub_oe_n = oe_r;
    assign hub_row  = rw;
    // RGB555 打包：R=[14:10]、G=[9:5]、B=[4:0]。面板每色只有 1 bit，
    // 取每个色场的最高位。曾错接 [14]/[13]/[12]（红场的三个高位），
    // 导致绿色永远不亮、红色显示成白色（P1-1）。
    assign hub_r1   = rgb_t[14];
    assign hub_g1   = rgb_t[9];
    assign hub_b1   = rgb_t[4];
    assign hub_r2   = rgb_b[14];
    assign hub_g2   = rgb_b[9];
    assign hub_b2   = rgb_b[4];

    // ---------------------------------------------------------------- 快照握手
    always @(posedge clk_audio) begin
        if (!rst_n) begin
            keys_q  <= 8'd0;
            tgt_q   <= 8'd0;
            beat_q  <= 8'd0;
            score_q <= 16'd0;
            mode_q  <= 3'd0;
            timb_q  <= 4'd0;
            gain_q  <= 16'd0;
            bend_q  <= 18'sd0;
            vib_q   <= 16'd0;
            pwm3_q<=5'd1;pwm12_q<=5'd2;pwm20_q<=5'd3;pwm22_q<=5'd3;
            bri_q   <= 8'd32;      // 规范：初始 brightness 32
            stat_q  <= 8'd0;
            ui_q<=0;ui_mode_glyph<=mode_glyph(0);ui_item_glyph<=item_glyph(0);view_label<=view_glyphs(0);
        end else if (state_valid) begin
            keys_q  <= keys_down;
            tgt_q   <= target_keys;
            beat_q  <= beat_phase;
            score_q <= score_step;
            mode_q  <= display_mode;
            timb_q  <= timbre;
            gain_q  <= gain_q15;
            bend_q  <= bend_cents_q8;
            vib_q   <= vibrato_depth_cents_q8;
            bri_q   <= brightness;
            pwm3_q<=threshold3[9:5];pwm12_q<=threshold12[9:5];
            pwm20_q<=threshold20[9:5];pwm22_q<=threshold22[9:5];
            stat_q  <= status_flags;
            ui_q<=ENABLE_UI_STATE!=0 ? ui_state : 32'd0;
            ui_mode_glyph<=mode_glyph(ui_state[1:0]);ui_item_glyph<=item_glyph(ui_state[5:0]);
            view_label<=ENABLE_PRESETS!=0 && ui_state[1:0]==1 && ui_state[3:2]==0 ?
                scene_glyphs(scene_id,scene_status,scene_busy) : view_glyphs(display_mode);
        end
    end

    // ---------------------------------------------------------------- 采样与分析
    reg [3:0] wdec;
    reg [5:0] widx;
    localparam [1:0] W_WAIT=0,W_CAPTURE=1,W_READY=2;
    reg [1:0] wave_state;
    reg [10:0] wave_age;
    reg [9:0] wave_wait;
    reg [3:0] wave_dec;
    reg wave_armed;
    // 48kHz: at most 25 acquisitions/s, 64 columns * 8 samples = 10.67ms.
    // Negative hysteresis arms a rising zero crossing. Silence/DC use a
    // 20ms trigger timeout so the displayed trace cannot remain stale.
    wire wave_start=wave_state==W_WAIT && wave_age>=11'd1920 &&
        ((wave_armed && !sample_l[23]) || wave_wait==10'd959);
    wire wave_commit=pix_ce && hub_clk_r && npx==COL_TOT-1 &&
        nsl==SLICES-1 && nrw==ROWS-1 && wave_state==W_READY;
    reg [5:0] lx_r;
    reg [5:0] ly_r;
    // 包络写回流水线（见下文）：读值与坐标延时一拍，再比较/写回
    reg        env_pend;
    reg [5:0]  env_lx;
    reg signed [5:0] env_ly;


    // Fixed x8 DISPLAY gain preserves pressure dynamics; it never feeds back
    // into audio. Clamp before coordinate conversion, rather than wrapping.
    function [5:0] plot_y;
        input signed [23:0] value;
        reg signed [8:0] offset;
        begin offset=$signed(value[23:15]);
            if(offset>27)plot_y=6'd9;
            else if(offset< -27)plot_y=6'd63;
            else plot_y=9'sd36-offset;
        end
    endfunction
    function [5:0] plot_x;
        input signed [23:0] value;
        reg signed [8:0] offset;
        begin offset=$signed(value[23:15]);
            if(offset>27)plot_x=6'd59;
            else if(offset< -27)plot_x=6'd5;
            else plot_x=9'sd32+offset;
        end
    endfunction
    wire [5:0] wy=plot_y(sample_l);
    wire [5:0] lx=plot_x(sample_l),ly=plot_y(sample_r);

    // 先加宽到 17 位再移位：两个 16 位有符号数直接相加会在 16 位里
    // 溢出截断（+32767+32767 -> -2，-32768-32768 -> 0），满幅信号会变成
    // 近似静音，频谱整片是 0。
    wire signed [16:0] mono_sum = $signed(sample_l[23:8]) + $signed(sample_r[23:8]);
    wire        [15:0] mono16   = mono_sum[16:1];

    // FFT 控制
    localparam [2:0] F_COLL = 3'd0, F_GO = 3'd1, F_WAIT = 3'd2,
                     F_RDI  = 3'd3, F_RDI2 = 3'd5, F_RD = 3'd4,
                     F_ABS = 3'd6, F_SUM = 3'd7;
    reg [2:0]  fst;
    reg [7:0]  fcnt;
    reg [6:0]  rdc;
    reg        fft_start;
    reg        fft_load_en;
    reg [6:0]  fft_load_addr;
    reg [15:0] fft_load_data;
    reg [6:0]  fft_rd_addr;
    wire       fft_busy;
    wire       fft_done;
    wire signed [15:0] fft_re, fft_im;

    function [6:0] bitrev7;
        input [6:0] v;
        begin
            bitrev7 = {v[0], v[1], v[2], v[3], v[4], v[5], v[6]};
        end
    endfunction

    // |re|+|im| 的对数压缩成 0..63 的柱高
    function [5:0] mag2h;
        input [16:0] m;
        reg [3:0] p;
        reg [15:0] value;
        begin
            // Balanced leading-one encoder instead of a 17-way priority chain.
            // Zero and magnitude one both retain the accepted zero-height bin.
            p=0;value=m[15:0];
            if(|value[15:8])begin p[3]=1;value={8'd0,value[15:8]};end
            if(|value[7:4])begin p[2]=1;value={12'd0,value[7:4]};end
            if(|value[3:2])begin p[1]=1;value={14'd0,value[3:2]};end
            p[0]=value[1];
            mag2h=m[16] ? 6'd63 : {p,2'b00};
        end
    endfunction

    // Separate RAM return, absolute value, sum, and leading-one encoding.
    // Hold the read address/tag through these stages so bins cannot shift.
    reg [15:0] mag_re_r, mag_im_r;
    reg [16:0] mag_sum_r;
    wire [5:0] mag_h = mag2h(mag_sum_r);

    fft128 u_fft (
        .clk       (clk_audio),
        .rst_n     (rst_n),
        .load_en   (fft_load_en),
        .load_addr (fft_load_addr),
        .load_data ($signed(fft_load_data)),
        .start     (fft_start),
        .busy      (fft_busy),
        .done      (fft_done),
        .rd_addr   (fft_rd_addr),
        .rd_re     (fft_re),
        .rd_im     (fft_im)
    );

    wire wav_write = rst_n && sample_tick && (wave_start ||
        (wave_state==W_CAPTURE && wave_dec==WAVE_DEC-1));
    wire spec_write = rst_n && fst == F_RD;
    always @(posedge clk_audio) begin
        if (wav_write) wav_q[{!wave_front,widx}] <= wy;
        if (spec_write) spec_q[rdc[5:0]] <= mag_h;
        wav_rd <= wav_q[{wave_front,ncol}];
        spec_rd <= spec_q[ncol];
        // Explicit old-data collision forwarding makes the result independent
        // of the inferred RAM's read-during-write behaviour.
        wav_forward <= wy;
        spec_forward <= mag_h;
        if (!rst_n) begin
            spec_valid <= 0;
            wav_rd_valid <= 0; spec_rd_valid <= 0;
            wav_collision <= 0; spec_collision <= 0;
        end else begin
            if (spec_write) spec_valid[rdc[5:0]] <= 1'b1;
            wav_rd_valid <= wave_front_valid;
            spec_rd_valid <= spec_valid[ncol];
            wav_collision <= 1'b0;
            spec_collision <= spec_write && rdc[5:0] == ncol;
        end
    end

    always @(posedge clk_audio)begin
        if(!rst_n)begin
            wave_front<=0;wave_front_valid<=0;wave_state<=W_WAIT;
            wave_age<=1920;wave_wait<=0;wave_dec<=0;wave_armed<=0;widx<=0;
        end else begin
            // Switch before the first pixel's synchronous prefetch. Pixel
            // address/shift/latch timing remains unchanged.
            if(wave_commit)begin
                wave_front<=!wave_front;wave_front_valid<=1;
                wave_state<=W_WAIT;wave_wait<=0;widx<=0;
            end
            if(sample_tick)begin
                if(wave_age<1920)wave_age<=wave_age+1'b1;
                if($signed(sample_l)<=-24'sd8192)wave_armed<=1;
                else if(!sample_l[23])wave_armed<=0;
                case(wave_state)
                    W_WAIT:begin
                        if(wave_start)begin
                            wave_state<=W_CAPTURE;wave_age<=0;wave_wait<=0;
                            wave_dec<=0;widx<=1;
                        end else if(wave_age>=1920 && wave_wait<959)wave_wait<=wave_wait+1'b1;
                    end
                    W_CAPTURE:begin
                        if(wave_dec==WAVE_DEC-1)begin
                            wave_dec<=0;
                            if(widx==63)wave_state<=W_READY;
                            else widx<=widx+1'b1;
                        end else wave_dec<=wave_dec+1'b1;
                    end
                    default:begin end
                endcase
            end
        end
    end

    wire [5:0] xy_address = env_pend ? env_lx : lx;
    wire [5:0] xy_old_min = xy_env_valid ? xy_env_data[11:6] : 6'd63;
    wire [5:0] xy_old_max = xy_env_valid ? xy_env_data[5:0] : 6'd0;
    wire [5:0] xy_next_min = env_ly < xy_old_min ? env_ly :
        frame_end ? 6'd63 : xy_old_min;
    wire [5:0] xy_next_max = env_ly > xy_old_max ? env_ly :
        frame_end ? 6'd0 : xy_old_max;
    wire [11:0] xy_write_value = {xy_next_min,xy_next_max};
    always @(posedge clk_audio) begin
        if(rst_n && env_pend) begin
            xy_memory[xy_address] <= xy_write_value;
            xy_env_data <= xy_write_value;
        end else xy_env_data <= xy_memory[xy_address];
        xy_scan_data <= xy_memory[ncol];
        xy_forward <= xy_write_value;
        xy_collision <= rst_n && env_pend && env_lx == ncol;
        xy_env_valid <= xy_valid[lx];
        if(!rst_n) xy_valid <= 0;
        else begin
            if(frame_end) xy_valid <= 0;
            if(env_pend) xy_valid[env_lx] <= 1'b1;
        end
    end
    always @(posedge clk_audio) begin
        if (!rst_n) begin
            wdec          <= 4'd0;
            lx_r          <= 6'd0;
            ly_r          <= 6'd0;
            env_pend      <= 1'b0;
            env_lx        <= 6'd0;
            env_ly        <= 6'sd0;

            fst           <= F_COLL;
            fcnt          <= 8'd0;
            rdc           <= 7'd0;
            fft_start     <= 1'b0;
            fft_load_en   <= 1'b0;
            fft_load_addr <= 7'd0;
            fft_load_data <= 16'd0;
            fft_rd_addr   <= 7'd0;
            mag_re_r      <= 0;
            mag_im_r      <= 0;
            mag_sum_r     <= 0;
        end else begin
            fft_start   <= 1'b0;
            fft_load_en <= 1'b0;

            // ---- 每个显示帧清空李萨如包络，重新累积


            // ---- 波形 / 李萨如取样（按 WAVE_DEC 抽取）
            // 包络用两级完成：第一级锁存 lx/ly 和 RAM 读出的当前包络值，
            // 第二级才比较并写回。原实现是一条
            // 「输入样本 -> lx -> RAM 读 -> 比较 -> RAM 写使能」的 ~14 ns 组合链，
            // 在 76.8 MHz（13.02 ns）下必然违例；切成两级后各有整周期。
            env_pend <= 1'b0;
            if (sample_tick) begin
                if (wdec == (WAVE_DEC - 1)) begin
                    wdec     <= 4'd0;
                    lx_r     <= lx;
                    ly_r     <= ly;
                    env_pend <= 1'b1;
                    env_lx   <= lx;
                    env_ly   <= ly;

                end else begin
                    wdec <= wdec + 4'd1;
                end
            end



            // ---- 频谱：采集 128 点 -> FFT -> 读 64 个 bin 写 spec_q
            case (fst)
                F_COLL: begin
                    if (sample_tick) begin
                        fft_load_en   <= 1'b1;
                        fft_load_addr <= bitrev7(fcnt[6:0]);
                        fft_load_data <= mono16;
                        if (fcnt == (FFT_N - 1)) begin
                            fcnt <= 8'd0;
                            fst  <= F_GO;
                        end else begin
                            fcnt <= fcnt + 8'd1;
                        end
                    end
                end
                F_GO: begin
                    fft_start <= 1'b1;
                    fst       <= F_WAIT;
                end
                F_WAIT: begin
                    if (fft_done) begin
                        rdc        <= 7'd0;
                        fft_rd_addr<= 7'd1;      // bin 0 是直流，从 bin 1 起
                        fst        <= F_RDI;
                    end
                end
                F_RDI: begin
                    // fft128 的读延迟是 2 拍（rd_addr -> a_rd -> d_rd），
                    // 只等 1 拍会读到上一个地址（原来 spec_q[63] 拿到的是
                    // bin 63 而不是 Nyquist 的 bin 64）。
                    fst <= F_RDI2;
                end
                F_RDI2: begin
                    fst <= F_ABS;
                end
                F_ABS: begin
                    mag_re_r <= fft_re[15] ? (~fft_re + 16'd1) : fft_re;
                    mag_im_r <= fft_im[15] ? (~fft_im + 16'd1) : fft_im;
                    fst <= F_SUM;
                end
                F_SUM: begin
                    mag_sum_r <= {1'b0,mag_re_r} + {1'b0,mag_im_r};
                    fst <= F_RD;
                end
                F_RD: begin
                    if (rdc == 7'd63) begin
                        fst <= F_COLL;
                    end else begin
                        rdc         <= rdc + 7'd1;
                        fft_rd_addr <= rdc + 7'd2;
                        // Every new address needs the FFT's two read clocks;
                        // the previous implementation waited only for bin 1.
                        fst         <= F_RDI;
                    end
                end
                default: fst <= F_COLL;
            endcase
        end
    end

    // frame_id 本模块不用（显示不按帧号对齐），保留端口以匹配 U1。
    wire [31:0] unused_frame_id = frame_id;

endmodule




