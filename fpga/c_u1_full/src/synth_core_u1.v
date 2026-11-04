`timescale 1ns/1ps
// THR01 isolated 8 voices x 32 independent partials at 48kHz.
// Render 0..808, envelope II2, four registered stages, shared DSP chain.
// Test-only widened voice mask; formal U1 and production project unchanged.
module synth_core_u1 (
    input  wire          clk_audio,
    input  wire          rst_n,
    input  wire          sample_tick,
    input  wire [31:0]   frame_id,
    input  wire          note_valid,
    input  wire          note_on,
    input  wire [1:0]    note_source,
    input  wire [15:0]   note_id,
    input  wire [6:0]    note_pitch,
    input  wire [6:0]    note_velocity,
    input  wire [3:0]    note_timbre,
    input  wire [31:0]   note_frame,
    input  wire [3:0]    panic_source_mask,
    input  wire          ctrl_valid,
    input  wire [31:0]   ctrl_frame,
    input  wire signed [17:0] bend_cents_q8,
    input  wire [15:0]   vibrato_depth_cents_q8,
    input  wire [15:0]   vibrato_rate_millihz,
    output wire          note_ready,
    output wire          ctrl_ready,
    output wire          out_valid,
    output wire [31:0]   out_frame_id,
    output wire signed [23:0] out_l,
    output wire signed [23:0] out_r,
    output wire [7:0]    voice_active_mask,
    output wire [15:0]   active_osc_count,
    output wire          clip_pulse,
    output wire          deadline_fault,
    output wire          event_fault
);
    // Forward declarations are explicit for ModelSim and Gowin Verilog-2001.
    reg pop_req_r;
    reg [61:0] m1_p;
    wire [31:0] inc;
    wire [31:0] phase_next_c;

    // ------------------------------------------------------------------
    // Parameters / local constants
    // ------------------------------------------------------------------
    localparam integer FIFO_DEPTH = 32;
    localparam integer PAYLOAD_W  = 69;

    localparam [1:0] ST_IDLE    = 2'd0;
    localparam [1:0] ST_CONSUME = 2'd1;
    localparam [1:0] ST_RENDER  = 2'd2;
    localparam [1:0] ST_CTRL = 2'd3;
    reg [2:0] ctrl_wait;
    reg deadline_armed;

    // ------------------------------------------------------------------
    // Amplitude lookup ROM (128 x 17): {tbl, slot}; synchronous read with
    // one-clock read-ahead like ver_rom. tbl 0 = timbre 0-3 diagnostic
    // (slot0 full, rest 0), tbl 1 = timbre 4 piano, tbl 2 = timbre 5
    // organ, tbl 3 = timbre 6 verify constant 1024. Replaces the old
    // amp_sel() combinational case tree that sat on the m2 critical path.
    // ------------------------------------------------------------------
    (* ram_style = "block_ram" *) reg [16:0] amp_rom [0:127];
    initial begin
// amp_rom 128x17: {tbl,slot}; tbl 0 = timbre0-3 diagnostic (slot0 full, rest 0),
// tbl 1 = timbre4 piano, tbl 2 = timbre5 organ, tbl 3 = timbre6 verify 1024
// 2026-10-23: hammer-like piano balance and flute/drawbar organ registration.
// All 32 components retain independent phases/envelopes; these are synthesis
// coefficients, not prerecorded audio. Dynamic piano decay is in synth_core_u1.
amp_rom[0] = 17'd65536;
amp_rom[1] = 17'd0;
amp_rom[2] = 17'd0;
amp_rom[3] = 17'd0;
amp_rom[4] = 17'd0;
amp_rom[5] = 17'd0;
amp_rom[6] = 17'd0;
amp_rom[7] = 17'd0;
amp_rom[8] = 17'd0;
amp_rom[9] = 17'd0;
amp_rom[10] = 17'd0;
amp_rom[11] = 17'd0;
amp_rom[12] = 17'd0;
amp_rom[13] = 17'd0;
amp_rom[14] = 17'd0;
amp_rom[15] = 17'd0;
amp_rom[16] = 17'd0;
amp_rom[17] = 17'd0;
amp_rom[18] = 17'd0;
amp_rom[19] = 17'd0;
amp_rom[20] = 17'd0;
amp_rom[21] = 17'd0;
amp_rom[22] = 17'd0;
amp_rom[23] = 17'd0;
amp_rom[24] = 17'd0;
amp_rom[25] = 17'd0;
amp_rom[26] = 17'd0;
amp_rom[27] = 17'd0;
amp_rom[28] = 17'd0;
amp_rom[29] = 17'd0;
amp_rom[30] = 17'd0;
amp_rom[31] = 17'd0;
amp_rom[32] = 17'd65536;
amp_rom[33] = 17'd18000;
amp_rom[34] = 17'd10000;
amp_rom[35] = 17'd6500;
amp_rom[36] = 17'd3500;
amp_rom[37] = 17'd2200;
amp_rom[38] = 17'd1400;
amp_rom[39] = 17'd900;
amp_rom[40] = 17'd750;
amp_rom[41] = 17'd608;
amp_rom[42] = 17'd492;
amp_rom[43] = 17'd399;
amp_rom[44] = 17'd323;
amp_rom[45] = 17'd262;
amp_rom[46] = 17'd212;
amp_rom[47] = 17'd172;
amp_rom[48] = 17'd139;
amp_rom[49] = 17'd113;
amp_rom[50] = 17'd91;
amp_rom[51] = 17'd74;
amp_rom[52] = 17'd60;
amp_rom[53] = 17'd48;
amp_rom[54] = 17'd39;
amp_rom[55] = 17'd32;
amp_rom[56] = 17'd26;
amp_rom[57] = 17'd21;
amp_rom[58] = 17'd17;
amp_rom[59] = 17'd16;
amp_rom[60] = 17'd16;
amp_rom[61] = 17'd16;
amp_rom[62] = 17'd16;
amp_rom[63] = 17'd16;
amp_rom[64] = 17'd65536;
amp_rom[65] = 17'd19000;
amp_rom[66] = 17'd4000;
amp_rom[67] = 17'd12000;
amp_rom[68] = 17'd2500;
amp_rom[69] = 17'd4500;
amp_rom[70] = 17'd1000;
amp_rom[71] = 17'd6000;
amp_rom[72] = 17'd350;
amp_rom[73] = 17'd287;
amp_rom[74] = 17'd235;
amp_rom[75] = 17'd193;
amp_rom[76] = 17'd158;
amp_rom[77] = 17'd130;
amp_rom[78] = 17'd106;
amp_rom[79] = 17'd87;
amp_rom[80] = 17'd72;
amp_rom[81] = 17'd59;
amp_rom[82] = 17'd48;
amp_rom[83] = 17'd39;
amp_rom[84] = 17'd32;
amp_rom[85] = 17'd27;
amp_rom[86] = 17'd22;
amp_rom[87] = 17'd18;
amp_rom[88] = 17'd15;
amp_rom[89] = 17'd12;
amp_rom[90] = 17'd10;
amp_rom[91] = 17'd8;
amp_rom[92] = 17'd8;
amp_rom[93] = 17'd8;
amp_rom[94] = 17'd8;
amp_rom[95] = 17'd8;
amp_rom[96] = 17'd1024;
amp_rom[97] = 17'd1024;
amp_rom[98] = 17'd1024;
amp_rom[99] = 17'd1024;
amp_rom[100] = 17'd1024;
amp_rom[101] = 17'd1024;
amp_rom[102] = 17'd1024;
amp_rom[103] = 17'd1024;
amp_rom[104] = 17'd1024;
amp_rom[105] = 17'd1024;
amp_rom[106] = 17'd1024;
amp_rom[107] = 17'd1024;
amp_rom[108] = 17'd1024;
amp_rom[109] = 17'd1024;
amp_rom[110] = 17'd1024;
amp_rom[111] = 17'd1024;
amp_rom[112] = 17'd1024;
amp_rom[113] = 17'd1024;
amp_rom[114] = 17'd1024;
amp_rom[115] = 17'd1024;
amp_rom[116] = 17'd1024;
amp_rom[117] = 17'd1024;
amp_rom[118] = 17'd1024;
amp_rom[119] = 17'd1024;
amp_rom[120] = 17'd1024;
amp_rom[121] = 17'd1024;
amp_rom[122] = 17'd1024;
amp_rom[123] = 17'd1024;
amp_rom[124] = 17'd1024;
amp_rom[125] = 17'd1024;
amp_rom[126] = 17'd1024;
amp_rom[127] = 17'd1024;

    end

    function [16:0] amp_piano;
        input [4:0] k;
        begin
            case (k)
                5'd0:  amp_piano = 17'd65536;
                5'd1:  amp_piano = 17'd23170;
                5'd2:  amp_piano = 17'd12612;
                5'd3:  amp_piano = 17'd8192;
                5'd4:  amp_piano = 17'd5862;
                5'd5:  amp_piano = 17'd4459;
                5'd6:  amp_piano = 17'd3539;
                5'd7:  amp_piano = 17'd2896;
                5'd8:  amp_piano = 17'd2427;
                5'd9:  amp_piano = 17'd2072;
                5'd10: amp_piano = 17'd1796;
                5'd11: amp_piano = 17'd1577;
                5'd12: amp_piano = 17'd1398;
                5'd13: amp_piano = 17'd1251;
                5'd14: amp_piano = 17'd1128;
                5'd15: amp_piano = 17'd1024;
                5'd16: amp_piano = 17'd935;
                5'd17: amp_piano = 17'd858;
                5'd18: amp_piano = 17'd791;
                5'd19: amp_piano = 17'd733;
                5'd20: amp_piano = 17'd681;
                5'd21: amp_piano = 17'd635;
                5'd22: amp_piano = 17'd594;
                5'd23: amp_piano = 17'd557;
                5'd24: amp_piano = 17'd524;
                5'd25: amp_piano = 17'd494;
                5'd26: amp_piano = 17'd467;
                5'd27: amp_piano = 17'd442;
                5'd28: amp_piano = 17'd420;
                5'd29: amp_piano = 17'd399;
                5'd30: amp_piano = 17'd380;
                default: amp_piano = 17'd362;
            endcase
        end
    endfunction

    function [16:0] amp_organ;
        input [4:0] k;
        begin
            case (k)
                5'd0:  amp_organ = 17'd65536;
                5'd1:  amp_organ = 17'd32768;
                5'd2:  amp_organ = 17'd21845;
                5'd3:  amp_organ = 17'd16384;
                5'd4:  amp_organ = 17'd13107;
                5'd5:  amp_organ = 17'd10923;
                5'd6:  amp_organ = 17'd9362;
                5'd7:  amp_organ = 17'd8192;
                5'd8:  amp_organ = 17'd7282;
                5'd9:  amp_organ = 17'd6554;
                5'd10: amp_organ = 17'd5958;
                5'd11: amp_organ = 17'd5461;
                5'd12: amp_organ = 17'd5041;
                5'd13: amp_organ = 17'd4681;
                5'd14: amp_organ = 17'd4369;
                5'd15: amp_organ = 17'd4096;
                5'd16: amp_organ = 17'd3855;
                5'd17: amp_organ = 17'd3641;
                5'd18: amp_organ = 17'd3450;
                5'd19: amp_organ = 17'd3277;
                5'd20: amp_organ = 17'd3121;
                5'd21: amp_organ = 17'd2979;
                5'd22: amp_organ = 17'd2849;
                5'd23: amp_organ = 17'd2731;
                5'd24: amp_organ = 17'd2621;
                5'd25: amp_organ = 17'd2521;
                5'd26: amp_organ = 17'd2427;
                5'd27: amp_organ = 17'd2341;
                5'd28: amp_organ = 17'd2260;
                5'd29: amp_organ = 17'd2185;
                5'd30: amp_organ = 17'd2114;
                default: amp_organ = 17'd2048;
            endcase
        end
    endfunction

    // verify spectrum: f = 500 + 31.25*k Hz -> inc = 44739243 + k*2796203
    function [36:0] ver_lut;
        input [4:0] k;
        reg [36:0] v;
        begin
            case (k)
                5'd0:  v = 37'd44739243;
                5'd1:  v = 37'd47535446;
                5'd2:  v = 37'd50331649;
                5'd3:  v = 37'd53127852;
                5'd4:  v = 37'd55924055;
                5'd5:  v = 37'd58720258;
                5'd6:  v = 37'd61516461;
                5'd7:  v = 37'd64312664;
                5'd8:  v = 37'd67108867;
                5'd9:  v = 37'd69905070;
                5'd10: v = 37'd72701273;
                5'd11: v = 37'd75497476;
                5'd12: v = 37'd78293679;
                5'd13: v = 37'd81089882;
                5'd14: v = 37'd83886085;
                5'd15: v = 37'd86682288;
                5'd16: v = 37'd89478491;
                5'd17: v = 37'd92274694;
                5'd18: v = 37'd95070897;
                5'd19: v = 37'd97867100;
                5'd20: v = 37'd100663303;
                5'd21: v = 37'd103459506;
                5'd22: v = 37'd106255709;
                5'd23: v = 37'd109051912;
                5'd24: v = 37'd111848115;
                5'd25: v = 37'd114644318;
                5'd26: v = 37'd117440521;
                5'd27: v = 37'd120236724;
                5'd28: v = 37'd123032927;
                5'd29: v = 37'd125829130;
                5'd30: v = 37'd128625333;
                default: v = 37'd131421536;
            endcase
            ver_lut = v;
        end
    endfunction

    // per-voice offset in verify mode: j * 1000 Hz = j * 89478485
    function [36:0] ver_off;
        input [2:0] j;
        begin case(j)
            3'd0: ver_off=37'd0;
            3'd1: ver_off=37'd57266231;
            3'd2: ver_off=37'd114532461;
            3'd3: ver_off=37'd171798692;
            3'd4: ver_off=37'd229064922;
            3'd5: ver_off=37'd286331153;
            3'd6: ver_off=37'd343597384;
            3'd7: ver_off=37'd400863614;
            default:ver_off=0;
        endcase end
    endfunction

    function signed [23:0] saturate24;
        input signed [26:0] x;
        begin
            if (x > 27'sd8388607)       saturate24 = 24'sh7FFFFF;
            else if (x < -27'sd8388608) saturate24 = 24'sh800000;
            else                         saturate24 = x[23:0];
        end
    endfunction

    // balanced 64-bit popcount (3-level tree per byte, 3-level byte sum)
    function [6:0] pop64;
        input [63:0] x;
        reg [3:0] t0, t1, t2, t3, t4, t5, t6, t7;
        begin
            t0 = ((x[0]+x[1])+(x[2]+x[3]))+((x[4]+x[5])+(x[6]+x[7]));
            t1 = ((x[8]+x[9])+(x[10]+x[11]))+((x[12]+x[13])+(x[14]+x[15]));
            t2 = ((x[16]+x[17])+(x[18]+x[19]))+((x[20]+x[21])+(x[22]+x[23]));
            t3 = ((x[24]+x[25])+(x[26]+x[27]))+((x[28]+x[29])+(x[30]+x[31]));
            t4 = ((x[32]+x[33])+(x[34]+x[35]))+((x[36]+x[37])+(x[38]+x[39]));
            t5 = ((x[40]+x[41])+(x[42]+x[43]))+((x[44]+x[45])+(x[46]+x[47]));
            t6 = ((x[48]+x[49])+(x[50]+x[51]))+((x[52]+x[53])+(x[54]+x[55]));
            t7 = ((x[56]+x[57])+(x[58]+x[59]))+((x[60]+x[61])+(x[62]+x[63]));
            pop64 = ((t0+t1)+(t2+t3))+((t4+t5)+(t6+t7));
        end
    endfunction

    // ROM tables (BSRAM-inferable constant arrays; the large case functions
    // they replace cost ~1.8K LUTs on the 23040-LUT device)
    (* syn_romstyle = "block_rom" *) reg [31:0] midi_rom [0:127];
    (* syn_romstyle = "block_rom" *) reg [36:0] ver_rom  [0:31];
    initial begin
// auto-generated: MIDI pitch -> phase increment table (128 x 32bit)
    midi_rom[0] = 32'h000B29A6;
    midi_rom[1] = 32'h000BD393;
    midi_rom[2] = 32'h000C879A;
    midi_rom[3] = 32'h000D4656;
    midi_rom[4] = 32'h000E1069;
    midi_rom[5] = 32'h000EE681;
    midi_rom[6] = 32'h000FC953;
    midi_rom[7] = 32'h0010B9A3;
    midi_rom[8] = 32'h0011B83C;
    midi_rom[9] = 32'h0012C5F9;
    midi_rom[10] = 32'h0013E3C0;
    midi_rom[11] = 32'h00151286;
    midi_rom[12] = 32'h0016534C;
    midi_rom[13] = 32'h0017A726;
    midi_rom[14] = 32'h00190F34;
    midi_rom[15] = 32'h001A8CAC;
    midi_rom[16] = 32'h001C20D3;
    midi_rom[17] = 32'h001DCD02;
    midi_rom[18] = 32'h001F92A7;
    midi_rom[19] = 32'h00217345;
    midi_rom[20] = 32'h00237078;
    midi_rom[21] = 32'h00258BF2;
    midi_rom[22] = 32'h0027C781;
    midi_rom[23] = 32'h002A250C;
    midi_rom[24] = 32'h002CA698;
    midi_rom[25] = 32'h002F4E4B;
    midi_rom[26] = 32'h00321E69;
    midi_rom[27] = 32'h00351958;
    midi_rom[28] = 32'h003841A6;
    midi_rom[29] = 32'h003B9A04;
    midi_rom[30] = 32'h003F254E;
    midi_rom[31] = 32'h0042E68B;
    midi_rom[32] = 32'h0046E0F0;
    midi_rom[33] = 32'h004B17E5;
    midi_rom[34] = 32'h004F8F01;
    midi_rom[35] = 32'h00544A17;
    midi_rom[36] = 32'h00594D31;
    midi_rom[37] = 32'h005E9C97;
    midi_rom[38] = 32'h00643CD2;
    midi_rom[39] = 32'h006A32B1;
    midi_rom[40] = 32'h0070834C;
    midi_rom[41] = 32'h00773407;
    midi_rom[42] = 32'h007E4A9B;
    midi_rom[43] = 32'h0085CD16;
    midi_rom[44] = 32'h008DC1E1;
    midi_rom[45] = 32'h00962FCA;
    midi_rom[46] = 32'h009F1E03;
    midi_rom[47] = 32'h00A8942F;
    midi_rom[48] = 32'h00B29A62;
    midi_rom[49] = 32'h00BD392D;
    midi_rom[50] = 32'h00C879A3;
    midi_rom[51] = 32'h00D46562;
    midi_rom[52] = 32'h00E10697;
    midi_rom[53] = 32'h00EE680F;
    midi_rom[54] = 32'h00FC9536;
    midi_rom[55] = 32'h010B9A2B;
    midi_rom[56] = 32'h011B83C2;
    midi_rom[57] = 32'h012C5F93;
    midi_rom[58] = 32'h013E3C06;
    midi_rom[59] = 32'h0151285D;
    midi_rom[60] = 32'h016534C4;
    midi_rom[61] = 32'h017A725A;
    midi_rom[62] = 32'h0190F347;
    midi_rom[63] = 32'h01A8CAC4;
    midi_rom[64] = 32'h01C20D2F;
    midi_rom[65] = 32'h01DCD01E;
    midi_rom[66] = 32'h01F92A6D;
    midi_rom[67] = 32'h02173456;
    midi_rom[68] = 32'h02370784;
    midi_rom[69] = 32'h0258BF26;
    midi_rom[70] = 32'h027C780C;
    midi_rom[71] = 32'h02A250BA;
    midi_rom[72] = 32'h02CA6987;
    midi_rom[73] = 32'h02F4E4B5;
    midi_rom[74] = 32'h0321E68E;
    midi_rom[75] = 32'h03519587;
    midi_rom[76] = 32'h03841A5E;
    midi_rom[77] = 32'h03B9A03B;
    midi_rom[78] = 32'h03F254DA;
    midi_rom[79] = 32'h042E68AD;
    midi_rom[80] = 32'h046E0F07;
    midi_rom[81] = 32'h04B17E4C;
    midi_rom[82] = 32'h04F8F018;
    midi_rom[83] = 32'h0544A174;
    midi_rom[84] = 32'h0594D30E;
    midi_rom[85] = 32'h05E9C969;
    midi_rom[86] = 32'h0643CD1C;
    midi_rom[87] = 32'h06A32B0E;
    midi_rom[88] = 32'h070834BB;
    midi_rom[89] = 32'h07734076;
    midi_rom[90] = 32'h07E4A9B4;
    midi_rom[91] = 32'h085CD159;
    midi_rom[92] = 32'h08DC1E0F;
    midi_rom[93] = 32'h0962FC98;
    midi_rom[94] = 32'h09F1E02F;
    midi_rom[95] = 32'h0A8942E9;
    midi_rom[96] = 32'h0B29A61D;
    midi_rom[97] = 32'h0BD392D2;
    midi_rom[98] = 32'h0C879A37;
    midi_rom[99] = 32'h0D46561D;
    midi_rom[100] = 32'h0E106977;
    midi_rom[101] = 32'h0EE680EC;
    midi_rom[102] = 32'h0FC95367;
    midi_rom[103] = 32'h10B9A2B2;
    midi_rom[104] = 32'h11B83C1E;
    midi_rom[105] = 32'h12C5F930;
    midi_rom[106] = 32'h13E3C05E;
    midi_rom[107] = 32'h151285D2;
    midi_rom[108] = 32'h16534C39;
    midi_rom[109] = 32'h17A725A4;
    midi_rom[110] = 32'h190F346F;
    midi_rom[111] = 32'h1A8CAC39;
    midi_rom[112] = 32'h1C20D2EE;
    midi_rom[113] = 32'h1DCD01D9;
    midi_rom[114] = 32'h1F92A6CF;
    midi_rom[115] = 32'h21734564;
    midi_rom[116] = 32'h2370783C;
    midi_rom[117] = 32'h258BF260;
    midi_rom[118] = 32'h27C780BC;
    midi_rom[119] = 32'h2A250BA4;
    midi_rom[120] = 32'h2CA69872;
    midi_rom[121] = 32'h2F4E4B49;
    midi_rom[122] = 32'h321E68DE;
    midi_rom[123] = 32'h35195872;
    midi_rom[124] = 32'h3841A5DB;
    midi_rom[125] = 32'h3B9A03B1;
    midi_rom[126] = 32'h3F254D9D;
    midi_rom[127] = 32'h42E68AC9;

    end
    initial begin
ver_rom[0]=37'd35791394;
ver_rom[1]=37'd37580964;
ver_rom[2]=37'd39370534;
ver_rom[3]=37'd41160103;
ver_rom[4]=37'd42949673;
ver_rom[5]=37'd44739243;
ver_rom[6]=37'd46528812;
ver_rom[7]=37'd48318382;
ver_rom[8]=37'd50107952;
ver_rom[9]=37'd51897521;
ver_rom[10]=37'd53687091;
ver_rom[11]=37'd55476661;
ver_rom[12]=37'd57266231;
ver_rom[13]=37'd59055800;
ver_rom[14]=37'd60845370;
ver_rom[15]=37'd62634940;
ver_rom[16]=37'd64424509;
ver_rom[17]=37'd66214079;
ver_rom[18]=37'd68003649;
ver_rom[19]=37'd69793219;
ver_rom[20]=37'd71582788;
ver_rom[21]=37'd73372358;
ver_rom[22]=37'd75161928;
ver_rom[23]=37'd76951497;
ver_rom[24]=37'd78741067;
ver_rom[25]=37'd80530637;
ver_rom[26]=37'd82320207;
ver_rom[27]=37'd84109776;
ver_rom[28]=37'd85899346;
ver_rom[29]=37'd87688916;
ver_rom[30]=37'd89478485;
ver_rom[31]=37'd91268055;

    end

    // ------------------------------------------------------------------
    // Event FIFO: 69-bit payload in synchronous BSRAM. Only the on/source
    // tag is mirrored in registers for simultaneous source-panic cancellation.
    // ------------------------------------------------------------------
    wire [PAYLOAD_W-1:0] fifo_in = {note_on, note_source, note_id, note_pitch,
                                     note_velocity, note_timbre, note_frame};
    (* syn_ramstyle = "block_ram" *) reg [PAYLOAD_W-1:0] fifo_mem [0:FIFO_DEPTH-1];
    reg [2:0] fifo_tag [0:FIFO_DEPTH-1];
    reg [PAYLOAD_W-1:0] fifo_q, fifo_bypass_data;
    reg fifo_bypass;
    reg [4:0]   wr_ptr;
    reg [4:0]   rd_ptr;
    reg [5:0]   fifo_count;
    wire        fifo_push;
    wire        fifo_pop;
    integer     fifo_s;
    // Cancellation persists with an entry until overwrite, even if an
    // unmasked future head temporarily prevents popping that entry.
    reg [31:0] fifo_cancelled;
    integer cancel_i;
    always @(posedge clk_audio or negedge rst_n) begin
        if (!rst_n) fifo_cancelled <= 32'd0;
        else begin
            if (sample_tick)
                for (cancel_i=0; cancel_i<32; cancel_i=cancel_i+1)
                    if (fifo_tag[cancel_i][2] &&
                        panic_source_mask[fifo_tag[cancel_i][1:0]])
                        fifo_cancelled[cancel_i] <= 1'b1;
            if (fifo_push) fifo_cancelled[wr_ptr] <= 1'b0;
        end
    end

    always @(posedge clk_audio or negedge rst_n) begin
        if (!rst_n) begin
            wr_ptr     <= 5'd0;
            rd_ptr     <= 5'd0;
            fifo_count <= 6'd0;
        end else begin
            if (fifo_push && fifo_pop) begin
                wr_ptr <= wr_ptr + 5'd1;
                rd_ptr <= rd_ptr + 5'd1;
            end else if (fifo_push && !fifo_pop) begin
                fifo_count <= fifo_count + 6'd1;
                wr_ptr     <= wr_ptr + 5'd1;
            end else if (!fifo_push && fifo_pop) begin
                fifo_count <= fifo_count - 6'd1;
                rd_ptr     <= rd_ptr + 5'd1;
            end
        end
    end
    always @(posedge clk_audio) begin
        if (fifo_push) begin
            fifo_mem[wr_ptr] <= fifo_in;
            fifo_tag[wr_ptr] <= fifo_in[68:66];
        end
        fifo_q <= fifo_mem[rd_ptr];
    end

    // Unconditional RAM read has no address-dependent clock-enable path.
    // C1 pops; C2 reads the next pointer; C3 captures it before the next C0.
    // Forward a colliding write through both stages: RAM read-during-write
    // behavior must not affect a just-arrived event at the following tick.
    always @(posedge clk_audio or negedge rst_n) begin
        if (!rst_n) begin fifo_bypass<=0;fifo_bypass_data<=0;end
        else begin
            fifo_bypass<=fifo_push && wr_ptr==rd_ptr;
            if(fifo_push && wr_ptr==rd_ptr)fifo_bypass_data<=fifo_in;
        end
    end

    // Registered head with same-clock push bypass
    reg [PAYLOAD_W-1:0] head_r;
    wire [PAYLOAD_W-1:0] head_next = (fifo_push && (wr_ptr == rd_ptr)) ? fifo_in :
                                     fifo_bypass ? fifo_bypass_data : fifo_q;
    always @(posedge clk_audio or negedge rst_n) begin
        if (!rst_n)
            head_r <= {PAYLOAD_W{1'b0}};
        else
            head_r <= head_next;
    end

    wire        head_on       = head_r[68];
    wire [1:0]  head_source   = head_r[67:66];
    wire [15:0] head_id       = head_r[65:50];
    wire [6:0]  head_pitch    = head_r[49:43];
    wire [6:0]  head_velocity = head_r[42:36];
    wire [3:0]  head_timbre   = head_r[35:32];
    wire [31:0] head_frame    = head_r[31:0];

    // ------------------------------------------------------------------
    // Frame FSM and consume budget
    // ------------------------------------------------------------------
    reg [1:0]  state;
    reg [2:0]  consume_cnt;
    reg [5:0]  budget_rounds;   // events due for THIS frame, latched in IDLE
                                // on the tick edge (before tick-edge pushes)
    reg [31:0] frame_id_r;
    reg [3:0]  panic_r;
    reg [9:0]  render_cnt;      // win_cnt, 0..661

    reg        out_valid_r;
    reg [31:0] out_frame_id_r;

    reg [10:0] deadline_cnt;
    reg        deadline_fault_r;
    reg        event_fault_r;

    reg [3:0]  cur_source [0:7];
    reg [15:0] cur_id     [0:7];

    // Compare the next head in parallel byte slices at the existing head-read
    // register. C3 captures both payload and flags; C0 only combines flags.
    // frame_id_r is stable throughout CTRL/CONSUME. The eight CTRL clocks
    // settle these flags after the tick without adding a consume/render beat.
    // The sign is exactly signed(head_frame-frame_id_r), including half-wrap.
    reg [3:0] head_eq_r,head_lt_r;
    reg head_sign_r;
    always @(posedge clk_audio or negedge rst_n) begin
        if(!rst_n)begin head_eq_r<=4'hf;head_lt_r<=0;head_sign_r<=0;end
        else begin
            head_eq_r <= {head_next[30:24]==frame_id_r[30:24],
                          head_next[23:16]==frame_id_r[23:16],
                          head_next[15:8]==frame_id_r[15:8],
                          head_next[7:0]==frame_id_r[7:0]};
            head_lt_r <= {head_next[30:24]<frame_id_r[30:24],
                          head_next[23:16]<frame_id_r[23:16],
                          head_next[15:8]<frame_id_r[15:8],
                          head_next[7:0]<frame_id_r[7:0]};
            head_sign_r <= head_next[31]^frame_id_r[31];
        end
    end
    wire lower_borrow = head_lt_r[3] || (head_eq_r[3] &&
        (head_lt_r[2] || (head_eq_r[2] && (head_lt_r[1] || (head_eq_r[1] && head_lt_r[0])))));
    wire head_due = (fifo_count != 0) && (((&head_eq_r) && !head_sign_r) ||
        (head_sign_r ^ lower_borrow));
    wire head_panic_drop = (fifo_count != 0) && head_on &&
                           (fifo_cancelled[rd_ptr] || panic_r[head_source]);
    wire head_reject = head_on && (head_timbre > 4'd6);
    wire head_vel0   = head_on && (head_velocity == 7'd0);
    wire head_processable = head_due || head_panic_drop;
    wire in_consume = (state == ST_CONSUME);
    wire in_c0 = in_consume && (consume_cnt == 2'd0);
    wire in_c1 = in_consume && (consume_cnt == 2'd1);
    wire in_c2 = in_consume && (consume_cnt == 3'd3);
    wire in_c3 = in_consume && (consume_cnt == 3'd4);
    // pop_req_r is the registered C0 decision: it is 1 during beat C1
    // (cleared in C1), so the FSM state decode drops off the fifo CE path.
    assign fifo_pop  = pop_req_r;
    wire panic_accept_drop = sample_tick && note_on && panic_source_mask[note_source];
    assign fifo_push = note_valid && note_ready &&
                       !panic_accept_drop;
    // Cancellation accepts without storing, even when no FIFO slot is free.
    assign note_ready = (fifo_count < 6'd32) || fifo_pop || panic_accept_drop;

    // ------------------------------------------------------------------
    // Voice mirrors / per-partial state arrays
    // ------------------------------------------------------------------
    // Partial address: {voice, slot}, voice = addr[7:5], slot = addr[4:0].
    // phase[] is an SSRAM: the read/write mux for a 128x32 register array
    // cost ~6K LUTs on this device (that was the 96% congestion), so it is
    // implemented as distributed RAM with an explicit read-ahead pipeline.
    (* syn_ramstyle = "block_ram" *) reg [31:0] phase [0:255];
    // Independent per-partial amplitudes; two synchronous read ports are
    // implemented by identical RAM copies (render and envelope windows overlap).
    (* syn_ramstyle = "block_ram" *) reg [15:0] env [0:255];
    (* syn_ramstyle = "block_ram" *) reg [15:0] env_audio [0:255];
    reg [15:0] voice_env [0:7];
    reg [1:0] voice_est [0:7];
    reg [7:0] env_clear_voice;
    reg env_initialized;
    (* syn_ramstyle = "block_ram" *) reg [1:0]  est   [0:255];
    (* syn_ramstyle = "block_ram" *) reg [12:0] env_rem [0:255];
    reg [7:0] rem_clear_voice;
    reg rem_initialized;
    (* syn_ramstyle = "registers" *) reg [0:255] nyq;

    reg [6:0]  pitch_r    [0:7];
    reg [6:0]  velocity_r [0:7];
    reg [3:0]  timbre_r   [0:7];
    // A live stolen/retriggered voice bridges its last output into the new
    // oscillator over 64 samples (1.333ms). No extra oscillator or PCM clip.
    reg [6:0] fade_left [0:7];
    reg signed [23:0] fade_anchor [0:7];

    // envelope level / active instance mirrors for the allocator.
    // Synchronous reads (BSRAM-compatible): captured at C0, compared at C1.
    reg [15:0] env_lv [0:7];
    reg [1:0]  est_lv [0:7];
    reg        any_idle_r;
    reg [2:0]  idle_idx_r;

    // ------------------------------------------------------------------
    // Consume pipeline registers
    // ------------------------------------------------------------------
    reg        evt_on_r;
    reg [1:0]  evt_source_r;
    reg [15:0] evt_id_r;
    reg [6:0]  evt_pitch_r;
    reg [6:0]  evt_velocity_r;
    reg [3:0]  evt_timbre_r;
    reg        ev_ok_r;



    reg        env01_lt_r;
    reg        env23_lt_r;
    reg [16:0] env_min01_r;
    reg [16:0] env_min23_r;
    reg [16:0] env_min45_r;
    reg [2:0] env_idx45_r;
    reg [16:0] env_min67_r;
    reg [2:0] env_idx67_r;
    reg [16:0] alloc_cost[0:7];
    reg [2:0]  env_idx01_r;
    reg [2:0]  env_idx23_r;

    reg [7:0]  hit_cur_r;
    reg [7:0]  alloc_hist;   // voices allocated during this consume burst
    reg [2:0]  alloc_r;

    wire hit_cur0 = (cur_source[0] == evt_source_r) && (cur_id[0] == evt_id_r);
    wire hit_cur1 = (cur_source[1] == evt_source_r) && (cur_id[1] == evt_id_r);
    wire hit_cur2 = (cur_source[2] == evt_source_r) && (cur_id[2] == evt_id_r);
    wire hit_cur3 = (cur_source[3] == evt_source_r) && (cur_id[3] == evt_id_r);

    wire hit_cur4=(cur_source[4]==evt_source_r)&&(cur_id[4]==evt_id_r);
    wire hit_cur5=(cur_source[5]==evt_source_r)&&(cur_id[5]==evt_id_r);
    wire hit_cur6=(cur_source[6]==evt_source_r)&&(cur_id[6]==evt_id_r);
    wire hit_cur7=(cur_source[7]==evt_source_r)&&(cur_id[7]==evt_id_r);
    // tie-break: LOWEST index wins on equal envelope (per task book)
    wire choose03=env_min01_r<=env_min23_r;
    wire choose47=env_min45_r<=env_min67_r;
    reg [16:0] cost03;
    reg [16:0] cost47;
    reg [2:0] idx03;
    reg [2:0] idx47;
    wire [2:0] alloc_c=any_idle_r ? idle_idx_r : (cost03<=cost47 ? idx03:idx47);

    // ------------------------------------------------------------------
    // Command fan-out (C3 stage, combinational from registers only)
    // ------------------------------------------------------------------
    reg [7:0]  cmd_on;
    reg [7:0]  cmd_release;
    reg [7:0]  cmd_retrig;
    reg [1:0]  cmd_source;
    reg [15:0] cmd_id;
    reg [6:0]  cmd_pitch;
    reg [6:0]  cmd_velocity;
    reg [3:0]  cmd_timbre;

    always @(*) begin
        cmd_on      = 4'd0;
        cmd_release = 4'd0;
        cmd_retrig  = 4'd0;
        cmd_source  = evt_source_r;
        cmd_id      = evt_id_r;
        cmd_pitch   = evt_pitch_r;
        cmd_velocity = evt_velocity_r;
        cmd_timbre  = evt_timbre_r;
        if (in_c3) begin
            if (!evt_on_r) begin
                if (hit_cur_r[0])       cmd_release[0] = 1'b1;
                else if (hit_cur_r[1])  cmd_release[1] = 1'b1;
                else if (hit_cur_r[2])  cmd_release[2] = 1'b1;
                else if (hit_cur_r[3])  cmd_release[3] = 1'b1;
                else if (hit_cur_r[4]) cmd_release[4]=1'b1;
                else if (hit_cur_r[5]) cmd_release[5]=1'b1;
                else if (hit_cur_r[6]) cmd_release[6]=1'b1;
                else if (hit_cur_r[7]) cmd_release[7]=1'b1;
            end else if (ev_ok_r) begin
                if (hit_cur_r[0])       cmd_retrig[0] = 1'b1;
                else if (hit_cur_r[1])  cmd_retrig[1] = 1'b1;
                else if (hit_cur_r[2])  cmd_retrig[2] = 1'b1;
                else if (hit_cur_r[3])  cmd_retrig[3] = 1'b1;
                else if (hit_cur_r[4]) cmd_retrig[4]=1'b1;
                else if (hit_cur_r[5]) cmd_retrig[5]=1'b1;
                else if (hit_cur_r[6]) cmd_retrig[6]=1'b1;
                else if (hit_cur_r[7]) cmd_retrig[7]=1'b1;
                else                cmd_on[alloc_r] = 1'b1;
            end
        end
    end

    // Panic: smooth-release active voices of masked sources on the tick.
    wire [7:0] panic_release={panic_source_mask[cur_source[7]],panic_source_mask[cur_source[6]],panic_source_mask[cur_source[5]],panic_source_mask[cur_source[4]],panic_source_mask[cur_source[3]],panic_source_mask[cur_source[2]],panic_source_mask[cur_source[1]],panic_source_mask[cur_source[0]]};
    wire [7:0] cmd_release_eff=cmd_release | ((state==ST_IDLE)&&sample_tick ? panic_release:8'd0);

    // ------------------------------------------------------------------
    // Ctrl single-buffer + pitch ratio Q24 + global vibrato LFO
    // ------------------------------------------------------------------
    reg        ctrl_pending;
    reg [31:0] ctrl_frame_p;
    reg signed [17:0] bend_p;
    reg [15:0] vib_depth_p;
    reg [15:0] vib_rate_p;

    // Signed modulo-2^32 deadline: sign(a-b) is the top-bit XOR with
    // the borrow from bits30:0. Parallel short comparisons avoid a full
    // carry chain feeding the high-fanout control/DSP input select.
    (* syn_keep=1 *) wire [3:0] ctrl_eq, ctrl_lt;
    // Frame_id is stable between sample ticks. Precompute due on non-tick
    // clocks, including an input accepted on the very last clock before tick.
    // This removes the compare from the coefficient-mux -> DSP input path.
    wire [31:0] ctrl_compare_frame=ctrl_valid && !ctrl_pending ? ctrl_frame : ctrl_frame_p;
    assign ctrl_eq[0]=ctrl_compare_frame[7:0]==frame_id[7:0];
    assign ctrl_eq[1]=ctrl_compare_frame[15:8]==frame_id[15:8];
    assign ctrl_eq[2]=ctrl_compare_frame[23:16]==frame_id[23:16];
    assign ctrl_eq[3]=ctrl_compare_frame[30:24]==frame_id[30:24];
    assign ctrl_lt[0]=ctrl_compare_frame[7:0]<frame_id[7:0];
    assign ctrl_lt[1]=ctrl_compare_frame[15:8]<frame_id[15:8];
    assign ctrl_lt[2]=ctrl_compare_frame[23:16]<frame_id[23:16];
    assign ctrl_lt[3]=ctrl_compare_frame[30:24]<frame_id[30:24];
    wire ctrl_borrow=ctrl_lt[3] || (ctrl_eq[3] && ctrl_lt[2]) ||
        (ctrl_eq[3:2]==2'b11 && ctrl_lt[1]) || (&ctrl_eq[3:1] && ctrl_lt[0]);
    wire ctrl_due_comb=(ctrl_compare_frame[31]^frame_id[31]^ctrl_borrow) ||
        ((&ctrl_eq) && ctrl_compare_frame[31]==frame_id[31]);
    reg ctrl_due;
    always @(posedge clk_audio or negedge rst_n)begin
        if(!rst_n)ctrl_due<=0;
        else if(!sample_tick)ctrl_due<=ctrl_due_comb;
    end

    assign ctrl_ready = !ctrl_pending;

    always @(posedge clk_audio or negedge rst_n) begin
        if (!rst_n) begin
            ctrl_pending <= 1'b0;
            ctrl_frame_p <= 32'd0;
            bend_p      <= 18'sd0;
            vib_depth_p <= 16'd0;
            vib_rate_p  <= 16'd0;
        end else begin
            if (ctrl_valid && !ctrl_pending) begin
                ctrl_pending <= 1'b1;
                ctrl_frame_p <= ctrl_frame;
                bend_p      <= bend_cents_q8;
                vib_depth_p <= vibrato_depth_cents_q8;
                vib_rate_p  <= vibrato_rate_millihz;
            end
            if (sample_tick && ctrl_pending && ctrl_due)
                ctrl_pending <= 1'b0;
        end
    end

    reg signed [17:0] bend_r;
    reg [15:0] vib_depth_r;
    reg [15:0] vib_rate_r;
    reg [24:0] ratio_q24;
    reg [23:0] lfo_phase;

    wire apply_now = sample_tick && ctrl_pending && ctrl_due;
    wire [15:0] rate_mux = apply_now ? vib_rate_p : vib_rate_r;
    wire [15:0] depth_mux = apply_now ? vib_depth_p : vib_depth_r;
    wire signed [17:0] bend_mux = apply_now ? bend_p : bend_r;
    // Continuous triangle in [-128,+128], avoiding a sawtooth wrap step.
    wire signed [8:0] lfo_q8 = lfo_phase[23]
        ? 9'sd128-$signed({1'b0,lfo_phase[22:16],1'b0})
        : $signed({1'b0,lfo_phase[22:16],1'b0})-9'sd128;
    // The increment is rate_mHz*2^24/(48000*1000). The constant
    // approximation is divided by 2^23; each 36-bit add has its own stage.
    // Commit once per tick after five clocks, before the render window.
    reg [15:0] rate_s1;
    wire [35:0] rate_ext={20'd0,rate_s1};
    reg [35:0] lg0,lg1,lg2,lg3,lg4,lh0,lh1,lh2,lj0,lj1,lfo_sum_r;
    reg [4:0] lfo_valid;
    wire [23:0] lfo_inc={11'd0,lfo_sum_r[35:23]};

    // Eight short stages replace the unregistered compare -> modulation ->
    // polynomial -> ratio path. ST_CTRL waits eight clocks before rendering.
    // The snapshot is captured at tick_n and is used in render frame n.
    reg signed [17:0] bend_s1,bend_s2;
    reg [15:0] depth_s1;
    reg signed [8:0] lfo_s1;
    reg signed [25:0] vib_s2;
    reg signed [18:0] cents_s3;
    wire signed [28:0] cents_ext = {{10{cents_s3[18]}},cents_s3};
    reg signed [28:0] ug0_s4,ug1_s4,ug2_s4;
    wire signed [28:0] usum_s4 = (ug0_s4+ug1_s4)+ug2_s4;
    reg signed [24:0] u_s5,u_s6;
    reg signed [35:0] square_s6;
    reg [24:0] base_s7,square_s7;
    wire signed [17:0] u_for_square = u_s5[21:4];
    wire signed [14:0] vib_scaled_s2 = vib_s2[21:7];
    always @(posedge clk_audio or negedge rst_n) begin
        if (!rst_n) begin
            bend_r<=0;vib_depth_r<=0;vib_rate_r<=16'd5000;
            ratio_q24<=25'h1000000;lfo_phase<=0;
            rate_s1<=16'd5000;lfo_valid<=0;
            lg0<=0;lg1<=0;lg2<=0;lg3<=0;lg4<=0;
            lh0<=0;lh1<=0;lh2<=0;lj0<=0;lj1<=0;lfo_sum_r<=0;
            bend_s1<=0;bend_s2<=0;depth_s1<=0;lfo_s1<=0;vib_s2<=0;
            cents_s3<=0;ug0_s4<=0;ug1_s4<=0;ug2_s4<=0;
            u_s5<=0;u_s6<=0;square_s6<=0;base_s7<=25'h1000000;square_s7<=0;
        end else begin
            if (sample_tick) begin
                bend_s1<=bend_mux;depth_s1<=depth_mux;lfo_s1<=lfo_q8;
                rate_s1<=rate_mux;
                if(apply_now) begin
                    bend_r<=bend_p;vib_depth_r<=vib_depth_p;vib_rate_r<=vib_rate_p;
                end
            end
            lfo_valid<={lfo_valid[3:0],sample_tick};
            lg0<=(rate_ext<<21)+(rate_ext<<19);
            lg1<=(rate_ext<<18)+(rate_ext<<15);
            lg2<=(rate_ext<<13)+(rate_ext<<12);
            lg3<=(rate_ext<<11)+(rate_ext<<10);
            lg4<=(rate_ext<<8)+(rate_ext<<6);
            lh0<=lg0+lg1;lh1<=lg2+lg3;lh2<=lg4;
            lj0<=lh0+lh1;lj1<=lh2;
            lfo_sum_r<=lj0+lj1;
            if(lfo_valid[4])lfo_phase<=lfo_phase+lfo_inc;
            bend_s2<=bend_s1;
            vib_s2<=$signed({1'b0,depth_s1})*lfo_s1;
            cents_s3<=$signed({bend_s2[17],bend_s2})+
                       $signed({{4{vib_scaled_s2[14]}},vib_scaled_s2});
            ug0_s4<=(cents_ext<<<9)+(cents_ext<<<6);
            ug1_s4<=(cents_ext<<<4)+(cents_ext<<<3);
            ug2_s4<=(cents_ext<<<2)+(cents_ext<<<1);
            u_s5<=usum_s4[28:4];
            u_s6<=u_s5;
            square_s6<=u_for_square*u_for_square;
            base_s7<=25'h1000000+$unsigned(u_s6);
            square_s7<={6'd0,square_s6[35:17]};
            ratio_q24<=base_s7+square_s7;
        end
    end

    // ------------------------------------------------------------------
    // Render window scheduler + tag pipeline
    // ------------------------------------------------------------------
    wire window_active = (state == ST_RENDER);
    wire [9:0] win_cnt = render_cnt;

    // pipeline tags: 7-bit partial index {voice, slot} carried with each stage
    reg [7:0] t_incbase, t_m1a, t_m1p, t_inc;
    reg [7:0] t_wave, t_wd1, t_wd2;
    reg [7:0] t_m2a, t_m2p, t_m2d1, t_m2d2;
    reg [7:0] t_m3a, t_m3p;
    // SSRAM read-ahead for phase[]: read addr/inc latched one beat, the
    // synchronous read resolves the next beat, writeback lands two beats
    // after the tag (phase write stays on beat s+5 for partial s).
    reg [7:0]  phase_rd_addr;
    reg [7:0]  t_ph_wr2;
    reg [31:0] phase_q;
    reg [16:0] phase_low_r;
    reg [15:0] phase_high_r;
    reg [31:0] inc_r;
    reg [31:0] inc_r2;
    reg [31:0] inc_r3;
    reg [31:0] inc_r4;
    reg        inc_nyq_r;
    reg        inc_nyq_r2;
    reg        inc_nyq_r3;
    reg        inc_nyq_r4;
    reg [7:0]  cmd_on_v, cmd_retrig_v, cmd_release_v;

    always @(posedge clk_audio or negedge rst_n) begin
        if (!rst_n) begin
            t_incbase <= 7'd0;
            t_m1p <= 7'd0; t_inc <= 7'd0;
            t_wd1 <= 7'd0; t_wd2 <= 7'd0;
            t_m2p <= 7'd0;
            t_m2d1 <= 7'd0; t_m2d2 <= 7'd0;
            t_m3p <= 7'd0;
            phase_rd_addr <= 7'd0;
            t_ph_wr2  <= 7'd0;
            phase_q   <= 32'd0;
            phase_low_r<=0;phase_high_r<=0;
            inc_r     <= 32'd0;
            inc_r2    <= 32'd0;
            inc_r3    <= 32'd0;
            inc_r4    <= 32'd0;
            inc_nyq_r <= 1'b0;
            inc_nyq_r2 <= 1'b0;
            inc_nyq_r3 <= 1'b0;
            inc_nyq_r4 <= 1'b0;
            cmd_on_v  <= 4'd0;
            cmd_retrig_v <= 4'd0;
            cmd_release_v <= 4'd0;
        end else begin
            // each tag has exactly ONE driver (Gowin EX2000 history)
            t_m1p <= t_m1a; t_inc <= t_m1p;
            t_wd1 <= t_wave; t_wd2 <= t_wd1;
            t_m2p <= t_m2a; t_m2d1 <= t_m2p; t_m2d2 <= t_m2d1;
            t_m3p <= t_m3a;
            inc_r2 <= inc_r;
            inc_r3 <= inc_r2;
            inc_r4 <= inc_r3;
            inc_nyq_r2 <= inc_nyq_r;
            inc_nyq_r3 <= inc_nyq_r2;
            inc_nyq_r4 <= inc_nyq_r3;
            if (window_active && (win_cnt <= 10'd255)) begin
                t_incbase <= win_cnt[7:0];
            end
            // command latch: captured at the C3 beat, consumed by the next
            // render window, cleared at the IDLE beat before the next one
            // set the current event's bit, clear the opposite intent on the
            // same voice: a later command in the same burst wins (matches the
            // A-v3 "last event in frame wins" rule).
            if (in_c3) begin
                cmd_on_v     <= (cmd_on_v | cmd_on) & ~cmd_release_eff;
                cmd_retrig_v <= (cmd_retrig_v | cmd_retrig) & ~cmd_release_eff;
                cmd_release_v <= (cmd_release_v | cmd_release_eff) &
                                 ~(cmd_on | cmd_retrig);
            end else if ((state == ST_IDLE) && sample_tick) begin
                cmd_on_v     <= 4'd0;
                cmd_retrig_v <= 4'd0;
                cmd_release_v <= 4'd0;
            end
            if (window_active && (win_cnt >= 9'd3) && (win_cnt <= 10'd258)) begin
                phase_rd_addr <= t_m1p;
                // Read one beat earlier; writes trail this address by two
                // partials, so the read sees the same independent phase.
                phase_q <= phase[t_m1p];
                inc_r         <= inc;
                inc_nyq_r     <= (m1_p[61:55] != 7'd0);
            end
            if (window_active && (win_cnt >= 9'd4) && (win_cnt <= 10'd259)) begin
                // Split the exact modulo-2^32 add over the existing beats.
                phase_low_r <= {1'b0,phase_q[15:0]}+{1'b0,inc_r[15:0]};
                phase_high_r <= phase_q[31:16]+inc_r[31:16];
                t_ph_wr2 <= phase_rd_addr;
            end
        end
    end

    // ------------------------------------------------------------------
    // Frequency increment: harmonic index (slot+1) * m_inc[voice]
    // ------------------------------------------------------------------
    // ROM read-ahead: midi_rom is synchronous, so the address uses the NEXT
    // clock's voice index; m_inc_r one cycle later carries the right value.
    // voice(win_cnt+1) = win_cnt[7:5] + (win_cnt[4:0]==31): carry only at the
    // 32-slot boundary; a plain +1 misaddresses 31 of every 32 beats.
    wire [2:0]  midi_voice_a = win_cnt[7:5] + {2'd0, (win_cnt[4:0] == 5'd31)};
    wire [6:0]  midi_addr = pitch_r[midi_voice_a];
    reg  [31:0] m_inc_r;
    always @(posedge clk_audio or negedge rst_n) begin
        if (!rst_n)
            m_inc_r <= 32'd0;
        else if (window_active && (win_cnt <= 10'd255))
            m_inc_r <= midi_rom[midi_addr];
    end

    reg [26:0] dspa_a;
    reg [35:0] dspa_b;
    always @(posedge clk_audio or negedge rst_n) begin
        if (!rst_n) begin
            dspa_a <= 27'd0;
            dspa_b <= 36'd0;
        end else if (window_active && (win_cnt <= 10'd255)) begin
            dspa_a <= {22'd0, win_cnt[4:0]} + 27'd1;   // harmonic index slot+1
            dspa_b <= {4'd0, m_inc_r};
        end
    end
    wire [62:0] dspa_p = dspa_a * dspa_b;

    // verify-mode base locked one clock before m1 consumes it (keeps the
    // ver_lut + 37-bit offset add off the m1 input path)
    reg [36:0] ver_base_r;
    // ver_rom read-ahead by one slot so ver_base_r carries ver_rom[slot] +
    // ver_off[voice] for the current beat (m1 consumes it one beat later).
    wire [4:0]  ver_rom_a = win_cnt[4:0] + 5'd1;
    reg  [36:0] ver_rom_r;
    always @(posedge clk_audio or negedge rst_n) begin
        if (!rst_n)
            ver_rom_r <= 37'd0;
        else if (window_active && (win_cnt <= 10'd255))
            ver_rom_r <= ver_rom[ver_rom_a];
    end
    always @(posedge clk_audio or negedge rst_n) begin
        if (!rst_n)
            ver_base_r <= 37'd0;
        else if (window_active && (win_cnt <= 10'd255))
            ver_base_r <= ver_rom_r + ver_off(win_cnt[7:5]);
    end

    // ------------------------------------------------------------------
    // Multiplier 1: inc_base(37) * ratio_q24(25) -> 62 bit
    // ------------------------------------------------------------------
    reg [36:0] m1_a;
    reg [24:0] m1_b;


    always @(posedge clk_audio or negedge rst_n) begin
        if (!rst_n) begin
            m1_a <= 37'd0;
            m1_b <= 25'd0;
            t_m1a <= 7'd0;
        end else if (window_active && (win_cnt >= 9'd1) && (win_cnt <= 10'd256)) begin
            m1_a <= (timbre_r[t_incbase[7:5]] == 4'd6) ? ver_base_r
                                                       : dspa_p[36:0];
            m1_b <= ratio_q24;
            t_m1a <= t_incbase;
        end
    end
    always @(posedge clk_audio) begin
        m1_p <= m1_a * m1_b;
    end

    assign inc = m1_p[55:24];

    // ------------------------------------------------------------------
    // Phase update + Nyquist (full-width product).
    // phase[] is an SSRAM (syn_ramstyle distributed_ram): single write
    // port, no reset. The read-ahead tags above resolve the read, the
    // writeback below lands on beat s+5 for partial s (same beat as the
    // old design). Command clears re-zero through the write port.
    // ------------------------------------------------------------------
    reg phase_init_done;
    // Predecode the next phase write at the existing RAM-read stage. The
    // writeback beat remains s+5; counters no longer gate the RAM data mux.
    reg phase_write_en,phase_zero_r,phase_last_r;
    always @(posedge clk_audio or negedge rst_n)begin
        if(!rst_n)begin phase_write_en<=0;phase_zero_r<=1;phase_last_r<=0;end
        else begin
            phase_write_en<=window_active && win_cnt>=10'd4 && win_cnt<=10'd259;
            phase_last_r<=win_cnt==10'd259;
            if(window_active && win_cnt>=10'd4 && win_cnt<=10'd259)
                phase_zero_r<=!phase_init_done || cmd_on_v[phase_rd_addr[7:5]] || cmd_retrig_v[phase_rd_addr[7:5]];
        end
    end
    always @(posedge clk_audio)begin
        if(rst_n && phase_write_en)
            phase[t_ph_wr2]<=phase_zero_r ? 32'd0 : phase_next_c;
    end
    always @(posedge clk_audio or negedge rst_n) begin
        if (!rst_n) begin
            nyq <= 256'd0;
            phase_init_done <= 1'b0;
        end else if (phase_write_en) begin
            nyq[t_ph_wr2]<=phase_zero_r ? 1'b0 : inc_nyq_r2;
            if(phase_last_r)phase_init_done<=1'b1;
        end
    end

    // ------------------------------------------------------------------
    // Voice parameter registers + instance mirrors (command clocks only)
    // ------------------------------------------------------------------
    integer gv;
    always @(posedge clk_audio or negedge rst_n) begin
        if (!rst_n) begin
            for (gv = 0; gv < 8; gv = gv + 1) begin
                pitch_r[gv]    <= 7'd0;
                velocity_r[gv] <= 7'd100;
                timbre_r[gv]   <= 4'd5;
                cur_source[gv] <= 2'd0;
                cur_id[gv]     <= 16'd0;
            end
        end else if (in_c3) begin
            for (gv = 0; gv < 8; gv = gv + 1) begin
                if (cmd_on[gv] || cmd_retrig[gv]) begin
                    pitch_r[gv]    <= cmd_pitch;
                    velocity_r[gv] <= cmd_velocity;
                    timbre_r[gv]   <= cmd_timbre;
                    if (cmd_on[gv]) begin
                        cur_source[gv] <= cmd_source;
                        cur_id[gv]     <= cmd_id;
                    end
                end
            end
        end
    end

    // ------------------------------------------------------------------
    // Wavetable read (clock k+4 lock, wave valid k+5)
    // ------------------------------------------------------------------
    reg [9:0]  rom_addr;
    reg [1:0]  rom_tb;
    wire signed [15:0] rom_wave;
    wavetable_rom_u1 #(.SYNC_READ(1)) u_rom (
        .clk_audio(clk_audio), .timbre(rom_tb), .addr(rom_addr), .wave(rom_wave)
    );

    wire [15:0] phase_high_c=phase_high_r+{15'd0,phase_low_r[16]};
    assign phase_next_c = {phase_high_c,phase_low_r[15:0]};
    // the rom/m2 beat for partial s is s+5; the writeback tag wr2 lags the
    // read tag by one beat, so derive the slot directly from the beat count
    wire [7:0] rom_slot = t_ph_wr2;
    // read-ahead one partial: rom beat i resolves slot i-6, the m2 beat
    // right after needs that slot's amp/env, so read with +1 addressing
    wire [7:0] rom_slot_ahead = phase_last_r ? 7'd0 : phase_rd_addr;
    wire [1:0] amp_tbl =
        (timbre_r[rom_slot_ahead[7:5]] <= 4'd3) ? 2'd0 :
        (timbre_r[rom_slot_ahead[7:5]] == 4'd4) ? 2'd1 :
        (timbre_r[rom_slot_ahead[7:5]] == 4'd5) ? 2'd2 : 2'd3;
    wire [6:0] amp_rom_a = {amp_tbl, rom_slot_ahead[4:0]};
    reg [16:0] amp_rd;
    reg [15:0] env_audio_data;
    reg env_audio_zero;
    wire [15:0] env_audio_value=env_audio_zero ? 16'd0 : env_audio_data;
    reg [15:0] env_audio_hold;
    // The original gated read holds its final value between render windows.
    // M2 consumes that held value on the first beat, then consumes the RAM
    // pipeline. Keep this boundary behaviour without gating the BSRAM read.
    wire [15:0] env_m2rd=(win_cnt==10'd5) ? env_audio_hold : env_audio_value;
    reg [7:0]  env_ra_r;
    // Unconditional synchronous reads select the GW5A supported read-first
    // RAM mode. Gating the RAM output inferred unsupported DPB NO_CHANGE.
    always @(posedge clk_audio) env_audio_data<=env_audio[env_ra_r];
    always @(posedge clk_audio or negedge rst_n)begin
        if(!rst_n)env_audio_zero<=1;
        else env_audio_zero<=!env_initialized || env_clear_voice[env_ra_r[7:5]];
    end
    always @(posedge clk_audio or negedge rst_n)begin
        if(!rst_n)env_audio_hold<=0;
        else if(window_active && win_cnt==10'd261)env_audio_hold<=env_audio_value;
    end
    always @(posedge clk_audio or negedge rst_n) begin
        if (!rst_n) begin
            rom_addr <= 10'd0;
            rom_tb   <= 2'd0;
            t_wave   <= 7'd0;
            amp_rd   <= 17'd0;
            env_ra_r <= 7'd0;
        end else if (window_active && (win_cnt >= 9'd5) && (win_cnt <= 10'd260)) begin
            // first window after a note-on reads phase 0 (the SSRAM writeback
            // lands the same beat the read resolves, so gate the old value).
            // Otherwise use the exact just-written phase_next_c so the
            // wavetable sees the same phase the writeback commits this beat.
            rom_addr <= phase_zero_r
                        ? 10'd0 : phase_next_c[31:22];
            rom_tb   <= (timbre_r[rom_slot[7:5]] <= 4'd3)
                        ? timbre_r[rom_slot[7:5]][1:0] : 2'd0;
            t_wave   <= rom_slot;
            amp_rd   <= amp_rom[amp_rom_a];
            env_ra_r <= rom_slot_ahead + 7'd1;
        end
    end

    // ------------------------------------------------------------------
    // Multiplier 2: amp(17) * env(16) -> 33 bit (clock k+4)
    // ------------------------------------------------------------------
    reg [16:0] m2_a;
    reg [15:0] m2_b;
    reg [32:0] m2_p;
    always @(posedge clk_audio or negedge rst_n) begin
        if (!rst_n) begin
            m2_a <= 17'd0;
            m2_b <= 16'd0;
            t_m2a <= 7'd0;
        end else if (window_active && (win_cnt >= 9'd5) && (win_cnt <= 10'd260)) begin
            // beat i carries slot i-6; amp/env resolved one beat earlier
            // (read-ahead latches amp_rd/env_m2rd = slot i-6)
            m2_a <= amp_rd;
            m2_b <= env_m2rd;
            t_m2a <= rom_slot;
        end
    end
    always @(posedge clk_audio) begin
        m2_p <= m2_a * m2_b;
    end
    reg [32:0] m2_d1, m2_d2;
    always @(posedge clk_audio or negedge rst_n) begin
        if (!rst_n) begin
            m2_d1 <= 33'd0;
            m2_d2 <= 33'd0;
        end else begin
            m2_d1 <= m2_p;
            m2_d2 <= m2_d1;
        end
    end

    reg signed [15:0] wave_d1, wave_d2;
    always @(posedge clk_audio or negedge rst_n) begin
        if (!rst_n) begin
            wave_d1 <= 16'sd0;
            wave_d2 <= 16'sd0;
        end else begin
            wave_d1 <= rom_wave;
            wave_d2 <= wave_d1;
        end
    end

    // ------------------------------------------------------------------
    // Multiplier 3: wave(16) * (amp*env)(33) -> 48 bit (clock k+8)
    // ------------------------------------------------------------------
    reg signed [15:0] m3_a;
    reg signed [32:0] m3_b;
    reg signed [48:0] m3_p;
    always @(posedge clk_audio or negedge rst_n) begin
        if (!rst_n) begin
            m3_a <= 16'sd0;
            m3_b <= 33'sd0;
            t_m3a <= 7'd0;
        end else if (window_active && (win_cnt >= 9'd9) && (win_cnt <= 10'd264)) begin
            m3_a <= wave_d2;
            m3_b <= $signed(m2_d2);
            t_m3a <= t_m2d2;
        end
    end
    always @(posedge clk_audio) begin
        m3_p <= m3_a * m3_b;
    end

    // ------------------------------------------------------------------
    // Per-voice sum accumulate (clock k+10 = win_cnt 10..137)
    // ------------------------------------------------------------------
    // Four independent accumulators (no array read/write mux on the carry
    // path: each adder sees its own register directly, one clean ALU chain).
    reg signed [39:0] sum0, sum1, sum2, sum3, sum4, sum5, sum6, sum7;
    // Nyquist for this partial was written five beats earlier. Read it with
    // the multiply input tag, aligned with the existing product/tag register.
    reg sum_nyq_r;
    always @(posedge clk_audio or negedge rst_n)begin
        if(!rst_n)sum_nyq_r<=0;
        else sum_nyq_r<=nyq[t_m3a];
    end
    wire signed [39:0] sum_add =
        sum_nyq_r ? 40'sd0 : {{8{m3_p[48]}}, m3_p[48:16]};
    always @(posedge clk_audio or negedge rst_n) begin
        if (!rst_n) begin
            sum0 <= 40'sd0; sum1 <= 40'sd0;
            sum2 <= 40'sd0; sum3 <= 40'sd0;
            sum4<=0;sum5<=0;sum6<=0;sum7<=0;
        end else begin
            if (sample_tick) begin
                sum0 <= 40'sd0; sum1 <= 40'sd0;
                sum2 <= 40'sd0; sum3 <= 40'sd0;
            sum4<=0;sum5<=0;sum6<=0;sum7<=0;
            end else if (window_active && (win_cnt >= 9'd11) &&
                         (win_cnt <= 10'd266)) begin
                case (t_m3p[7:5])
                    3'd0: sum0<=sum0+sum_add;
                    3'd1: sum1<=sum1+sum_add;
                    3'd2: sum2<=sum2+sum_add;
                    3'd3: sum3<=sum3+sum_add;
                    3'd4: sum4<=sum4+sum_add;
                    3'd5: sum5<=sum5+sum_add;
                    3'd6: sum6<=sum6+sum_add;
                    3'd7: sum7<=sum7+sum_add;
                endcase
            end
        end
    end

    // ------------------------------------------------------------------
    // THR02: snapshot at the original release/panic edge, then share one
    // exact divider. Issue voices at render 16..23; write back by beat 28,
    // before the first envelope access at beat 256. Audio timing is unchanged.
    reg [15:0] release_num [0:7];
    reg [7:0] release_pending;
    reg [15:0] rel_base [0:7];
    reg [12:0] rel_rem [0:7];
    reg [12:0] rel_thr [0:7];
    wire release_issue=window_active && win_cnt>=10'd16 && win_cnt<=10'd23;
    wire [2:0] release_tag=win_cnt[2:0];
    wire release_done;
    wire [2:0] release_done_tag;
    wire [3:0] release_quotient;
    wire [12:0] release_remainder;
    release_div5760 u_release_div (
        .clk(clk_audio),.rst_n(rst_n),
        .in_valid(release_issue && release_pending[release_tag]),
        .in_tag(release_tag),.numerator(release_num[release_tag]),
        .out_valid(release_done),.out_tag(release_done_tag),
        .quotient(release_quotient),.remainder(release_remainder));
    integer dg;
    always @(posedge clk_audio or negedge rst_n) begin
        if(!rst_n) begin
            release_pending<=0;
            for(dg=0;dg<8;dg=dg+1) begin
                release_num[dg]<=0;rel_base[dg]<=0;rel_rem[dg]<=0;rel_thr[dg]<=5760;
            end
        end else begin
            for(dg=0;dg<8;dg=dg+1) begin
                if(((window_active && win_cnt==0 && cmd_release_v[dg]) ||
                    (state==ST_IDLE && sample_tick && panic_release[dg])) &&
                   voice_est[dg]!=2) begin
                    release_num[dg]<=voice_env[dg];
                    release_pending[dg]<=1;
                    rel_base[dg]<=0;
                end else begin
                    if(release_issue && release_tag==dg) release_pending[dg]<=0;
                    if(release_done && release_done_tag==dg) begin
                        rel_base[dg]<={12'd0,release_quotient};
                        rel_rem[dg]<=release_remainder;
                        rel_thr[dg]<=13'd5760-release_remainder;
                    end
                end
            end
        end
    end

    // THR01: four registered stages, envelope initiation interval two.
    // A partial keeps its own tag through read -> arithmetic -> decode -> write.
    wire env_issue=window_active && win_cnt>=10'd256 && win_cnt<=10'd766 && !win_cnt[0];
    wire [7:0] eslot_cnt=(win_cnt-10'd256)>>1;
    reg [2:0] env_valid;
    reg [7:0] env_rd_tag,env_math_tag,env_write_tag;
    reg [15:0] env_data_rd;
    reg [12:0] rem_rd;
    reg [1:0] env_math_state;
    wire [1:0] est_rd;
    wire [15:0] env_rd=(!env_initialized || env_clear_voice[env_rd_tag[7:5]]) ? 16'd0 : env_data_rd;
    wire [13:0] att_sub   = {1'b0, rem_rd} - 14'd224;   // 480-256
    wire        att_carry = !att_sub[13];
    wire [16:0] att_sum   = {1'b0, env_rd} + 17'd136 + att_carry;
    wire [13:0] dec_sub   = {1'b0, rem_rd} - 14'd3380;  // 3840-460
    wire        dec_carry = !dec_sub[13];
    wire [16:0] dec_sum   = {1'b0, env_rd} - 17'd5 - dec_carry;
    wire [13:0] rel_sub   = {1'b0, rem_rd} - {1'b0, rel_thr[env_rd_tag[7:5]]};
    wire        rel_carry = !rel_sub[13];
    wire [16:0] rel_sum   = {1'b0, env_rd} - {1'b0, rel_base[env_rd_tag[7:5]]}
                            - rel_carry;

    wire [13:0] att_add   = {1'b0, rem_rd} + 14'd256;
    wire [13:0] dec_add   = {1'b0, rem_rd} + 14'd460;
    wire [13:0] rel_add   = {1'b0, rem_rd} + {1'b0, rel_rem[env_rd_tag[7:5]]};

    reg [13:0] att_sub_l, dec_sub_l, rel_sub_l;
    reg        att_carry_l, dec_carry_l, rel_carry_l;
    reg [16:0] att_sum_l, dec_sum_l, rel_sum_l;
    // Piano partials keep decaying while the key is held. Upper harmonics
    // decay faster than the fundamental instead of sharing a fixed sustain.
    wire [15:0] piano_loss = env_rd_tag[4:0]<3 ? (env_rd>>14) :
        env_rd_tag[4:0]<8 ? (env_rd>>12) : (env_rd>>11);
    reg [15:0] piano_sum_l;
    reg [13:0] att_add_l, dec_add_l, rel_add_l;


    reg [15:0] env_wd;
    reg [12:0] rem_wd;
    reg [1:0] est_wd;
    reg env_we;
    always @(posedge clk_audio) begin
        if(env_issue)begin
            env_data_rd<=env[eslot_cnt];
            rem_rd<=(!rem_initialized || rem_clear_voice[eslot_cnt[7:5]]) ? 13'd0 : env_rem[eslot_cnt];
        end
        if(rst_n && env_valid[2] && env_we)begin
            env[env_write_tag]<=env_wd;
            env_audio[env_write_tag]<=env_wd;
            env_rem[env_write_tag]<=rem_wd;
        end
    end
    always @(posedge clk_audio or negedge rst_n)begin
        if(!rst_n)begin
            env_valid<=0;env_rd_tag<=0;env_math_tag<=0;env_write_tag<=0;
            env_math_state<=2;env_wd<=0;rem_wd<=0;est_wd<=2;env_we<=0;
            att_sub_l<=0;dec_sub_l<=0;rel_sub_l<=0;
            att_carry_l<=0;dec_carry_l<=0;rel_carry_l<=0;
            att_sum_l<=0;dec_sum_l<=0;rel_sum_l<=0;
            att_add_l<=0;dec_add_l<=0;rel_add_l<=0;piano_sum_l<=0;
        end else begin
            env_valid<={env_valid[1:0],env_issue};
            if(env_issue)env_rd_tag<=eslot_cnt;
            if(env_valid[0])begin
                env_math_tag<=env_rd_tag;env_math_state<=est_rd;
                    att_sub_l   <= att_sub;
                    att_carry_l <= att_carry;
                    att_sum_l   <= att_sum;
                    att_add_l   <= att_add;
                    dec_sub_l   <= dec_sub;
                    dec_carry_l <= dec_carry;
                    dec_sum_l   <= dec_sum;
                    piano_sum_l <= env_rd>piano_loss ? env_rd-piano_loss-1'b1 : 16'd0;
                    dec_add_l   <= dec_add;
                    rel_sub_l   <= rel_sub;
                    rel_carry_l <= rel_carry;
                    rel_sum_l   <= rel_sum;
                    rel_add_l   <= rel_add;
            end
            if(env_valid[1])begin
                env_write_tag<=env_math_tag;
                    env_wd  <= att_sum_l[16] ? 16'd65535 : att_sum_l[15:0];
                    rem_wd  <= att_carry_l ? att_sub_l[12:0] : att_add_l[12:0];
                    est_wd  <= att_sum_l[16] ? 2'd1 : 2'd0;
                    env_we  <= 1'b1;
                    if (env_math_state == 2'd1) begin
                        if(timbre_r[env_math_tag[7:5]]==4'd4)begin
                            env_wd<=piano_sum_l;rem_wd<=0;
                            est_wd<=piano_sum_l==0 ? 2'd3 : 2'd1;
                        end else if (dec_sum_l <= 17'd45875) begin
                            env_wd <= 16'd45875;
                            rem_wd <= 13'd0;
                            est_wd <= 2'd3;
                        end else begin
                            env_wd <= dec_sum_l[15:0];
                            rem_wd <= dec_carry_l ? dec_sub_l[12:0] : dec_add_l[12:0];
                            est_wd <= 2'd1;
                        end
                    end else if (env_math_state == 2'd2) begin
                        env_wd <= rel_sum_l[16] ? 16'd0 : rel_sum_l[15:0];
                        rem_wd <= rel_carry_l ? rel_sub_l[12:0] : rel_add_l[12:0];
                        est_wd <= 2'd2;
                    end else if (env_math_state == 2'd3) begin
                        env_we <= 1'b0;
                    end

            end
        end
    end
    integer ev,rv,ep;
    always @(posedge clk_audio or negedge rst_n)begin
        if(!rst_n)begin
            env_clear_voice<=0;env_initialized<=0;
            rem_clear_voice<=0;rem_initialized<=0;
            for(ev=0;ev<8;ev=ev+1)voice_env[ev]<=0;
        end else begin
            if(window_active && win_cnt==10'd770)begin
                env_clear_voice<=0;env_initialized<=1;rem_clear_voice<=0;rem_initialized<=1;
            end
            for(ev=0;ev<8;ev=ev+1)begin
                if(window_active && win_cnt==ev && (cmd_on_v[ev] || cmd_retrig_v[ev]))begin
                    env_clear_voice[ev]<=1;voice_env[ev]<=0;
                end
                if(window_active && win_cnt==ev && (cmd_on_v[ev] || cmd_retrig_v[ev] ||
                    (cmd_release_v[ev] && voice_est[ev]!=2)))rem_clear_voice[ev]<=1;
                if(state==ST_IDLE && sample_tick && panic_release[ev] && voice_est[ev]!=2)
                    rem_clear_voice[ev]<=1;
            end
            if(env_valid[2] && env_we)begin
                if(env_write_tag[4:0]==0)voice_env[env_write_tag[7:5]]<=env_wd;
            end
        end
    end
    // Only the eight fundamental states need immediate event-time access.
    // Other partials apply the frame command lazily at their scheduled read.
    // Each still owns a separate RAM state and writes its own next state.
    reg [7:0] panic_state_latched;
    reg [1:0] est_data_rd;
    always @(posedge clk_audio) begin
        est_data_rd<=est[eslot_cnt];
        if(rst_n && env_valid[2] && env_we) est[env_write_tag]<=est_wd;
    end
    wire [2:0] state_voice=env_rd_tag[7:5];
    assign est_rd=
        (cmd_on_v[state_voice] || cmd_retrig_v[state_voice]) ?
            ((timbre_r[state_voice]<=3 && env_rd_tag[4:0]!=0) ? 2'd2 : 2'd0) :
        (cmd_release_v[state_voice] || panic_state_latched[state_voice] || !env_initialized) ?
            2'd2 : est_data_rd;
    integer state_v;
    always @(posedge clk_audio or negedge rst_n) begin
        if(!rst_n) begin
            panic_state_latched<=0;
            for(state_v=0;state_v<8;state_v=state_v+1)voice_est[state_v]<=2;
        end else begin
            if(state==ST_IDLE && sample_tick)panic_state_latched<=panic_release;
            if(window_active && win_cnt<8 && ((|cmd_on_v)||(|cmd_retrig_v)||(|cmd_release_v))) begin
                for(state_v=0;state_v<8;state_v=state_v+1) begin
                    if(state_v==win_cnt[2:0]) begin
                        if(cmd_on_v[state_v] || cmd_retrig_v[state_v])voice_est[state_v]<=0;
                        else if(cmd_release_v[state_v])voice_est[state_v]<=2;
                    end
                end
            end else if(state==ST_IDLE && sample_tick) begin
                for(state_v=0;state_v<8;state_v=state_v+1)
                    if(panic_release[state_v])voice_est[state_v]<=2;
            end else if(env_valid[2] && env_we && env_write_tag[4:0]==0)
                voice_est[env_write_tag[7:5]]<=est_wd;
        end
    end

    // ------------------------------------------------------------------
    // THR02: count along the existing envelope write stream. Preserve the
    // THR01 snapshot semantics, including its pre-write value for slot 255.
    reg env_nyq_rd,env_nyq_math,env_nyq_write;
    reg env_prev_math,env_prev_write;
    reg [8:0] streaming_active_count;
    reg vact[0:7];
    reg [7:0] mask_r;
    reg [15:0] active_osc_count_r;
    integer ab;
    wire counted_nonzero=(env_write_tag==8'd255 || !env_we) ? env_prev_write : (env_wd!=0);
    always @(posedge clk_audio or negedge rst_n) begin
        if(!rst_n) begin
            env_nyq_rd<=0;env_nyq_math<=0;env_nyq_write<=0;
            env_prev_math<=0;env_prev_write<=0;
            streaming_active_count<=0;mask_r<=0;active_osc_count_r<=0;
            for(ab=0;ab<8;ab=ab+1)vact[ab]<=0;
        end else begin
            if(env_issue)env_nyq_rd<=nyq[eslot_cnt];
            if(env_valid[0])begin
                env_nyq_math<=env_nyq_rd;env_prev_math<=env_rd!=0;
            end
            if(env_valid[1])begin
                env_nyq_write<=env_nyq_math;env_prev_write<=env_prev_math;
            end
            if(window_active && win_cnt==0)streaming_active_count<=0;
            else if(env_valid[2])streaming_active_count<=streaming_active_count+
                (counted_nonzero && !env_nyq_write);
            if(window_active && win_cnt==10'd769)
                for(ab=0;ab<8;ab=ab+1)
                    vact[ab]<=(voice_est[ab]!=2)||voice_env[ab]!=0||fade_left[ab]!=0;
            if(window_active && win_cnt==10'd770)
                mask_r<={vact[7],vact[6],vact[5],vact[4],vact[3],vact[2],vact[1],vact[0]};
            if(window_active && win_cnt==10'd771)
                active_osc_count_r<={7'd0,streaming_active_count};
        end
    end

    // ------------------------------------------------------------------
    // Velocity tail and bridge: per voice, four clocks, shared multiplier
    // velocity shift/add; signed24 normalization uses >>>18 (64x old level).
    // ------------------------------------------------------------------
    wire [9:0] tail_offset=win_cnt-10'd772;
    wire [2:0] vsel=tail_offset[4:2];
    wire [9:0] prefetch_offset=win_cnt-10'd771;
    wire [2:0] tail_prefetch_voice=prefetch_offset[4:2];
    wire signed [39:0] sum_next_v=
        tail_prefetch_voice==3'd0 ? sum0 :
        tail_prefetch_voice==3'd1 ? sum1 :
        tail_prefetch_voice==3'd2 ? sum2 :
        tail_prefetch_voice==3'd3 ? sum3 :
        tail_prefetch_voice==3'd4 ? sum4 :
        tail_prefetch_voice==3'd5 ? sum5 :
        tail_prefetch_voice==3'd6 ? sum6 : sum7;
    reg signed [39:0] sum_v;
    reg [6:0] velocity_tail_r;
    always @(posedge clk_audio or negedge rst_n)begin
        if(!rst_n)begin sum_v<=0;velocity_tail_r<=0;end
        else if(window_active && win_cnt>=10'd771 && win_cnt<=10'd799 && prefetch_offset[1:0]==2'd0)begin
            sum_v<=sum_next_v;velocity_tail_r<=velocity_r[tail_prefetch_voice];
        end
    end
    // Exact 40x7 product: a single signed 36-bit DSP input and a signed top quintet.
    // The two registered terms retain the original velocity-tail beat.
    wire signed [41:0] velocity_lo_product = $signed({1'b0,sum_v[34:0]})*$signed({1'b0,velocity_tail_r});
    wire [11:0] velocity_u = {5'd0,velocity_tail_r};
    wire signed [11:0] velocity_hi_product =
        (sum_v[35] ? velocity_u : 12'd0) +
        (sum_v[36] ? (velocity_u<<1) : 12'd0) +
        (sum_v[37] ? (velocity_u<<2) : 12'd0) +
        (sum_v[38] ? (velocity_u<<3) : 12'd0) -
        (sum_v[39] ? (velocity_u<<4) : 12'd0);
    wire signed [46:0] vp1 = {5'd0,velocity_lo_product};
    wire signed [46:0] vp2 = {velocity_hi_product,35'd0};

    reg signed [46:0] vp1_r,vp2_r;
    reg signed [23:0] vsum_r [0:7];
    wire signed [46:0] raw_velocity=(vp1_r+vp2_r)>>>18;
    reg signed [23:0] raw_voice_r,raw_voice_d;
    reg signed [24:0] bridge_diff;
    reg [6:0] bridge_weight;
    reg signed [32:0] bridge_product;
    wire signed [32:0] bridge_result=
        $signed({{9{raw_voice_d[23]}},raw_voice_d})+(bridge_product>>>6);
    // Predict only the bridge writes at their existing preceding beats.
    // C2 sees the same owner/level state as C3 and alloc_c is the value that
    // C2 writes into alloc_r. The hit priority matches the command decoder.
    wire [2:0] bridge_target_c=
        hit_cur0 ? 3'd0 :
        hit_cur1 ? 3'd1 :
        hit_cur2 ? 3'd2 :
        hit_cur3 ? 3'd3 :
        hit_cur4 ? 3'd4 :
        hit_cur5 ? 3'd5 :
        hit_cur6 ? 3'd6 :
        hit_cur7 ? 3'd7 : alloc_c;
    reg [7:0] bridge_start_r,bridge_tail_write_r;
    integer bridge_pre_v;
    always @(posedge clk_audio or negedge rst_n) begin
        if(!rst_n)begin bridge_start_r<=0;bridge_tail_write_r<=0;end
        else for(bridge_pre_v=0;bridge_pre_v<8;bridge_pre_v=bridge_pre_v+1)begin
            bridge_start_r[bridge_pre_v] <= in_c2 && evt_on_r && ev_ok_r &&
                bridge_target_c==bridge_pre_v && (voice_est[bridge_pre_v]!=2'd2 ||
                voice_env[bridge_pre_v]!=0 || fade_left[bridge_pre_v]!=0);
            bridge_tail_write_r[bridge_pre_v] <= window_active &&
                win_cnt==(10'd774+bridge_pre_v*4);
        end
    end
    integer bridge_v;
    always @(posedge clk_audio or negedge rst_n) begin
        if(!rst_n) begin
            vp1_r<=0;vp2_r<=0;raw_voice_r<=0;raw_voice_d<=0;
            bridge_diff<=0;bridge_weight<=0;bridge_product<=0;
            for(bridge_v=0;bridge_v<8;bridge_v=bridge_v+1) begin
                vsum_r[bridge_v]<=0;fade_left[bridge_v]<=0;fade_anchor[bridge_v]<=0;
            end
        end else begin
            for(bridge_v=0;bridge_v<8;bridge_v=bridge_v+1)begin
                if(bridge_start_r[bridge_v])begin
                    fade_anchor[bridge_v]<=vsum_r[bridge_v];
                    fade_left[bridge_v]<=7'd64;
                end
                if(bridge_tail_write_r[bridge_v])begin
                    // Original step3 beat: signed24 convex bridge result.
                    vsum_r[bridge_v]<=bridge_result[23:0];
                    if(fade_left[bridge_v]!=0)fade_left[bridge_v]<=fade_left[bridge_v]-1'b1;
                end
            end
            if(window_active && win_cnt>=10'd772 && win_cnt<=10'd803) begin
                case(tail_offset[1:0])
                    2'd0: begin vp1_r<=vp1;vp2_r<=vp2;end
                    2'd1: begin
                        // Max coefficient sum is organ H32*65536 < 266000.
                        // |sum*velocity| < 32768*266000*65535/65536*127;
                        // after >>>18 the bound is <4.23M, within signed24.
                        raw_voice_r<=raw_velocity[23:0];
                        bridge_diff<=$signed({fade_anchor[vsel][23],fade_anchor[vsel]})-
                                     $signed({raw_velocity[23],raw_velocity[23:0]});
                        bridge_weight<=fade_left[vsel];
                    end
                    2'd2: begin
                        raw_voice_d<=raw_voice_r;
                        bridge_product<=bridge_diff*$signed({1'b0,bridge_weight});
                    end

                endcase
            end
        end
    end

    // ------------------------------------------------------------------
    // Eight-voice balanced registered mix.
    reg signed [24:0] pair0,pair1,pair2,pair3;
    reg signed [25:0] quad0,quad1;
    reg signed [26:0] mix_sum;
    reg signed [23:0] mix_out;
    reg clip_r;
    always @(posedge clk_audio or negedge rst_n)begin
        if(!rst_n)begin pair0<=0;pair1<=0;pair2<=0;pair3<=0;quad0<=0;quad1<=0;mix_sum<=0;mix_out<=0;clip_r<=0;end
        else begin
            if(window_active && win_cnt==10'd804)begin
                pair0<=$signed({vsum_r[0][23],vsum_r[0]})+$signed({vsum_r[1][23],vsum_r[1]});
                pair1<=$signed({vsum_r[2][23],vsum_r[2]})+$signed({vsum_r[3][23],vsum_r[3]});
                pair2<=$signed({vsum_r[4][23],vsum_r[4]})+$signed({vsum_r[5][23],vsum_r[5]});
                pair3<=$signed({vsum_r[6][23],vsum_r[6]})+$signed({vsum_r[7][23],vsum_r[7]});
            end
            if(window_active && win_cnt==10'd805)begin
                quad0<=$signed({pair0[24],pair0})+$signed({pair1[24],pair1});
                quad1<=$signed({pair2[24],pair2})+$signed({pair3[24],pair3});
            end
            if(window_active && win_cnt==10'd806)mix_sum<=$signed({quad0[25],quad0})+$signed({quad1[25],quad1});
            if(window_active && win_cnt==10'd807)begin
                mix_out<=saturate24(mix_sum);clip_r<=(mix_sum>27'sd8388607)||(mix_sum< -27'sd8388608);
            end
        end
    end
    always @(posedge clk_audio or negedge rst_n)begin
        if(!rst_n)begin out_valid_r<=0;out_frame_id_r<=0;end
        else begin
            out_valid_r<=window_active && win_cnt==10'd807;
            if(window_active && win_cnt==10'd807)out_frame_id_r<=frame_id_r;
        end
    end

    // ------------------------------------------------------------------
    // Frame FSM
    // ------------------------------------------------------------------
    always @(posedge clk_audio or negedge rst_n) begin
        if (!rst_n) begin
            state        <= ST_IDLE;
            ctrl_wait <= 0;
            deadline_armed <= 1'b0;
            consume_cnt  <= 2'd0;
            budget_rounds <= 6'd0;
            frame_id_r   <= 32'd0;
            panic_r      <= 4'd0;
            render_cnt   <= 9'd0;
            evt_on_r     <= 1'b0;
            evt_source_r <= 2'd0;
            evt_id_r     <= 16'd0;
            evt_pitch_r  <= 7'd0;
            evt_velocity_r <= 7'd0;
            evt_timbre_r <= 4'd0;
            ev_ok_r      <= 1'b0;
            pop_req_r    <= 1'b0;
            env01_lt_r   <= 1'b0;
            env23_lt_r   <= 1'b0;
            env_min01_r  <= 17'd0;
            env_min23_r  <= 17'd0;
            cost03<=0;cost47<=0;idx03<=0;idx47<=0;
            alloc_cost[0]<=0;alloc_cost[1]<=0;alloc_cost[2]<=0;alloc_cost[3]<=0;
            env_idx01_r  <= 2'd0;
            env_idx23_r  <= 2'd0;
            env_min45_r<=0;env_min67_r<=0;env_idx45_r<=0;env_idx67_r<=0;
            alloc_cost[4]<=0;alloc_cost[5]<=0;alloc_cost[6]<=0;alloc_cost[7]<=0;
            hit_cur_r    <= 4'd0;
            alloc_hist   <= 4'd0;
            alloc_r      <= 2'd0;
            deadline_cnt <= 11'd0;
            deadline_fault_r <= 1'b0;
            event_fault_r <= 1'b0;
        end else begin
            case (state)
                ST_IDLE: begin
                    if (sample_tick) begin
                        frame_id_r    <= frame_id;
                        panic_r       <= panic_source_mask;
                        budget_rounds <= fifo_count;
                        alloc_hist    <= 4'd0;  // events due for frame n;
                                                      // tick-edge pushes are
                                                      // NOT in this budget
                        state         <= ST_CTRL;
                        ctrl_wait     <= 0;
                        consume_cnt   <= 2'd0;
                    end
                end
                ST_CTRL: begin
                    if (ctrl_wait==3'd7) state<=ST_CONSUME;
                    else ctrl_wait<=ctrl_wait+1'b1;
                end
                ST_CONSUME: begin
                    case (consume_cnt)
                        2'd0: begin
                            if (!(head_processable && (budget_rounds != 6'd0))) begin
                                state      <= ST_RENDER;
                                render_cnt <= 9'd0;
                                pop_req_r  <= 1'b0;
                            end else begin
                                pop_req_r     <= 1'b1;
                                env_lv[0]    <= voice_env[0];
                                env_lv[1]    <= voice_env[1];
                                env_lv[2]    <= voice_env[2];
                                env_lv[3]    <= voice_env[3];
                                // A newly assigned owner is protected for this burst.
                                // A 17th rank bit excludes it even when every envelope
                                // is 65535. After four assignments begin the next round.
                                alloc_cost[0] <= {alloc_hist[0] && alloc_hist!=8'hff,voice_env[0]};
                                alloc_cost[1] <= {alloc_hist[1] && alloc_hist!=8'hff,voice_env[1]};
                                alloc_cost[2] <= {alloc_hist[2] && alloc_hist!=8'hff,voice_env[2]};
                                alloc_cost[3] <= {alloc_hist[3] && alloc_hist!=8'hff,voice_env[3]};
                                est_lv[0]    <= voice_est[0];
                                est_lv[1]    <= voice_est[1];
                                est_lv[2]    <= voice_est[2];
                                est_lv[3]    <= voice_est[3];
                                env_lv[4]<=voice_env[4];est_lv[4]<=voice_est[4];alloc_cost[4]<={alloc_hist[4] && alloc_hist!=8'hff,voice_env[4]};
                                env_lv[5]<=voice_env[5];est_lv[5]<=voice_est[5];alloc_cost[5]<={alloc_hist[5] && alloc_hist!=8'hff,voice_env[5]};
                                env_lv[6]<=voice_env[6];est_lv[6]<=voice_est[6];alloc_cost[6]<={alloc_hist[6] && alloc_hist!=8'hff,voice_env[6]};
                                env_lv[7]<=voice_env[7];est_lv[7]<=voice_est[7];alloc_cost[7]<={alloc_hist[7] && alloc_hist!=8'hff,voice_env[7]};
                                evt_on_r      <= head_on;
                                evt_source_r  <= head_source;
                                evt_id_r      <= head_id;
                                evt_pitch_r   <= head_pitch;
                                evt_velocity_r <= head_velocity;
                                evt_timbre_r  <= head_timbre;
                                if (head_panic_drop) begin
                                    ev_ok_r <= 1'b0;
                                end else if (head_reject) begin
                                    event_fault_r <= 1'b1;
                                    ev_ok_r <= 1'b0;
                                end else if (head_vel0) begin
                                    ev_ok_r <= 1'b0;
                                end else begin
                                    ev_ok_r      <= head_on && !panic_r[head_source];
                                end
                                consume_cnt <= 2'd1;
                            end
                        end
                        2'd1: begin
                            pop_req_r    <= 1'b0;
                            budget_rounds <= budget_rounds - 6'd1;
                            env01_lt_r   <= (alloc_cost[0] <= alloc_cost[1]);
                            env23_lt_r   <= (alloc_cost[2] <= alloc_cost[3]);
                            env_min01_r  <= (alloc_cost[0] <= alloc_cost[1])
                                            ? alloc_cost[0] : alloc_cost[1];
                            env_min23_r  <= (alloc_cost[2] <= alloc_cost[3])
                                            ? alloc_cost[2] : alloc_cost[3];
                            env_idx01_r  <= (alloc_cost[0] <= alloc_cost[1])
                                            ? 2'd0 : 2'd1;
                            env_idx23_r  <= (alloc_cost[2] <= alloc_cost[3])
                                            ? 2'd2 : 2'd3;
                            env_min45_r<=(alloc_cost[4]<=alloc_cost[5]) ? alloc_cost[4]:alloc_cost[5];
                            env_idx45_r<=(alloc_cost[4]<=alloc_cost[5]) ? 3'd4:3'd5;
                            env_min67_r<=(alloc_cost[6]<=alloc_cost[7]) ? alloc_cost[6]:alloc_cost[7];
                            env_idx67_r<=(alloc_cost[6]<=alloc_cost[7]) ? 3'd6:3'd7;
                            any_idle_r<=(!((est_lv[0]!=2'd2)||(env_lv[0]>16'd0))&&!alloc_hist[0]) ||
                                (!((est_lv[1]!=2'd2)||(env_lv[1]>16'd0))&&!alloc_hist[1]) ||
                                (!((est_lv[2]!=2'd2)||(env_lv[2]>16'd0))&&!alloc_hist[2]) ||
                                (!((est_lv[3]!=2'd2)||(env_lv[3]>16'd0))&&!alloc_hist[3]) ||
                                (!((est_lv[4]!=2'd2)||(env_lv[4]>16'd0))&&!alloc_hist[4]) ||
                                (!((est_lv[5]!=2'd2)||(env_lv[5]>16'd0))&&!alloc_hist[5]) ||
                                (!((est_lv[6]!=2'd2)||(env_lv[6]>16'd0))&&!alloc_hist[6]) ||
                                (!((est_lv[7]!=2'd2)||(env_lv[7]>16'd0))&&!alloc_hist[7]);
                            idle_idx_r<=(!((est_lv[0]!=2'd2)||(env_lv[0]>16'd0))&&!alloc_hist[0]) ? 3'd0 :
                                (!((est_lv[1]!=2'd2)||(env_lv[1]>16'd0))&&!alloc_hist[1]) ? 3'd1 :
                                (!((est_lv[2]!=2'd2)||(env_lv[2]>16'd0))&&!alloc_hist[2]) ? 3'd2 :
                                (!((est_lv[3]!=2'd2)||(env_lv[3]>16'd0))&&!alloc_hist[3]) ? 3'd3 :
                                (!((est_lv[4]!=2'd2)||(env_lv[4]>16'd0))&&!alloc_hist[4]) ? 3'd4 :
                                (!((est_lv[5]!=2'd2)||(env_lv[5]>16'd0))&&!alloc_hist[5]) ? 3'd5 :
                                (!((est_lv[6]!=2'd2)||(env_lv[6]>16'd0))&&!alloc_hist[6]) ? 3'd6 : 3'd7;
                            consume_cnt  <= 2'd2;
                        end
                        // C2: added half-minimum stage, preserving C1 FIFO pop.
                        3'd2: begin
                            cost03<=choose03 ? env_min01_r:env_min23_r;
                            cost47<=choose47 ? env_min45_r:env_min67_r;
                            idx03<=choose03 ? env_idx01_r:env_idx23_r;
                            idx47<=choose47 ? env_idx45_r:env_idx67_r;
                            consume_cnt<=3'd3;
                        end
                        3'd3: begin
                            hit_cur_r   <= {hit_cur7, hit_cur6, hit_cur5, hit_cur4, hit_cur3, hit_cur2, hit_cur1, hit_cur0};
                            alloc_r     <= alloc_c;
                            if (evt_on_r && ev_ok_r && !(|{hit_cur7, hit_cur6, hit_cur5, hit_cur4, hit_cur3, hit_cur2, hit_cur1, hit_cur0}))
                                alloc_hist <= (alloc_hist==8'hff ? 8'd0 : alloc_hist) | (8'b00000001 << alloc_c);
                            consume_cnt <= 3'd4;
                        end
                        3'd4: begin
                            consume_cnt <= 3'd0;
                        end
                    endcase
                end
                ST_RENDER: begin
                    render_cnt <= render_cnt + 9'd1;
                    if (win_cnt == 10'd808)
                        state <= ST_IDLE;
                end
            endcase

            // Only a requested, still-pending frame owns a deadline.
            if (sample_tick) begin
                if (deadline_armed) deadline_fault_r <= 1'b1;
                deadline_armed <= 1'b1;
                deadline_cnt <= 0;
            end else if (out_valid_r) begin
                deadline_armed <= 1'b0;
                deadline_cnt <= 0;
            end else if (deadline_armed) begin
                if (deadline_cnt==11'd1199) deadline_fault_r<=1'b1;
                else deadline_cnt<=deadline_cnt+1'b1;
            end
        end
    end

    // ------------------------------------------------------------------
    // Outputs
    // ------------------------------------------------------------------
    assign out_valid     = out_valid_r;
    assign out_frame_id  = out_frame_id_r;
    assign out_l         = mix_out;
    assign out_r         = mix_out;
    assign clip_pulse    = out_valid_r && clip_r;
    assign deadline_fault = deadline_fault_r;
    assign event_fault   = event_fault_r;
    assign voice_active_mask = mask_r;
    assign active_osc_count  = active_osc_count_r;

endmodule

`timescale 1ns/1ps
// THR02 exact unsigned 16-bit division by 5760 = 45 * 128.
// A four-stage pipeline accepts one numerator per clock. Quotient is 0..11.
module release_div5760 (
    input wire clk, input wire rst_n,
    input wire in_valid, input wire [2:0] in_tag,
    input wire [15:0] numerator,
    output wire out_valid, output wire [2:0] out_tag,
    output wire [3:0] quotient, output wire [12:0] remainder
);
    reg [3:0] valid;
    reg [2:0] tag0,tag1,tag2,tag3;
    reg [6:0] low0,low1,low2,low3;
    reg [8:0] rem0;
    reg [7:0] rem1;
    reg [6:0] rem2;
    reg [5:0] rem3;
    reg q0;
    reg [1:0] q1;
    reg [2:0] q2;
    reg [3:0] q3;
    always @(posedge clk or negedge rst_n) begin
        if(!rst_n) begin
            valid<=0;tag0<=0;tag1<=0;tag2<=0;tag3<=0;
            low0<=0;low1<=0;low2<=0;low3<=0;
            rem0<=0;rem1<=0;rem2<=0;rem3<=0;
            q0<=0;q1<=0;q2<=0;q3<=0;
        end else begin
            valid<={valid[2:0],in_valid};
            tag0<=in_tag;tag1<=tag0;tag2<=tag1;tag3<=tag2;
            low0<=numerator[6:0];low1<=low0;low2<=low1;low3<=low2;
            rem0<=numerator[15:7]>=9'd360 ? numerator[15:7]-9'd360 : numerator[15:7];
            q0<=numerator[15:7]>=9'd360;
            rem1<=rem0>=9'd180 ? rem0-9'd180 : rem0;
            q1<={q0,rem0>=9'd180};
            rem2<=rem1>=8'd90 ? rem1-8'd90 : rem1;
            q2<={q1,rem1>=8'd90};
            rem3<=rem2>=7'd45 ? rem2-7'd45 : rem2;
            q3<={q2,rem2>=7'd45};
        end
    end
    assign out_valid=valid[3];
    assign out_tag=tag3;
    assign quotient=q3;
    assign remainder={rem3,low3};
endmodule
