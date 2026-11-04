//============================================================================
// audio_fx_u1 -- U1 stereo effects: bypass / delay / chorus / reverb
//
// Owner: B.  Interface frozen by docs/interfaces/U1/u1_ports.v against main
// plan v1.13 section 3.12.  Port names/widths and the 128-edge latency are
// contract, not preference: the whole system frame budget (A<=1200 + C 1 +
// B 128 of 1600) is built on them.
//
// LATENCY.  out_valid is asserted 128 clk_audio edges after the in_valid edge
// that carried the sample, for EVERY mode including bypass, and out_frame_id
// reproduces in_frame_id unchanged.  Pipeline:
//
//   cycle e    : in_valid/in_l/in_r/in_frame_id sampled; effect tap address
//                resolved and presented to the delay memory
//   cycle e+1  : stage 1 -- dry sample, resolved mode/coefficients, tap offset
//   cycle e+2  : stage 2 -- delay data returned, wet/dry mix, feedback
//                write-back, saturation, clip flag
//   +128       : tail FIFO (128 stages), so the result lands on edge e+128
//
// DELAY MEMORY.  One simple-dual-port block, MAXD x 48 bit, as
// {L[23:0],R[23:0]}.  delay_samples is accepted in 1 .. MAXD-1; anything
// outside is rejected with cfg_status=1 rather than aliased.  MAXD is the
// build's reported maximum delay and is the knob C turns against the BSRAM
// budget.
//
// EFFECTS.
//   mode 0 bypass : wet source is the dry sample, so out == dry exactly for
//                   any wet_q15 and the mode crossfade is silent.
//   mode 1 delay  : single tap at delay_samples with a feedback path.
//                   memory[wr] = dry + (feedback_q15 * tap) >>> 15
//   mode 2 chorus : tap at delay_samples + LFO offset in 0..depth samples.
//                   Nearest-neighbour tap selection -- see LIMITS below.
//   mode 3 reverb : damped feedback comb, preset picks the comb length;
//                   ENHANCED_REVERB adds four early reflections using serial
//                   reads of the same delay RAM, with output-only wet gain.
//
// PARAMETER CHANGES.  Applied at the cfg_frame boundary, then crossfaded over
// 128 accepted samples: a pure wet change ramps old->new directly, a mode
// change first ramps the wet coefficient to zero (tap still on the old mode),
// switches, then ramps up to the new wet.  Because bypass outputs the dry
// sample, the wet coefficient reaching zero makes the switch inaudible.
//
// LIMITS (reported, not hidden).
//   * chorus uses the nearest integer tap.  Linear interpolation needs two
//     independent delay-line reads per cycle, i.e. 2x the memory, which does
//     not fit the BSRAM share.
//   * reverb retains one late feedback comb per preset. Enhanced mode uses
//     four feed-forward early taps, not a full Schroeder feedback network.
//   * deadline_fault is sticky and set when a configuration is accepted whose
//     cfg_frame has already passed, i.e. a target frame that can no longer be
//     honoured.
//============================================================================

module audio_fx_u1 #(
    parameter integer ABITS    = 12,            // delay memory address width
    parameter integer MAXD     = 1 << ABITS,    // build maximum delay + 1
    parameter integer TAIL_LEN = 128,           // total latency remains 128 edges
    // Production 48k path has 1600 clocks/sample. Separate RAM, operands,
    // products and saturation for timing closure; minimum input spacing is 4.
    // Default 0 retains the accepted continuous-input implementation.
    parameter integer PIPELINED = 0,
    // Four taps reuse the delay RAM. Minimum input spacing 16 clocks.
    parameter integer ENHANCED_REVERB = 0
) (
    input  wire               clk_audio,
    input  wire               rst_n,
    input  wire               sample_tick,
    input  wire [31:0]        frame_id,
    input  wire               in_valid,
    input  wire [31:0]        in_frame_id,
    input  wire signed [23:0] in_l,
    input  wire signed [23:0] in_r,
    input  wire               cfg_valid,
    input  wire [31:0]        cfg_frame,
    input  wire [1:0]         fx_mode,
    input  wire [15:0]        wet_q15,
    input  wire [15:0]        feedback_q15,
    input  wire [15:0]        delay_samples,
    input  wire [15:0]        chorus_depth_q8,
    input  wire [15:0]        chorus_rate_millihz,
    input  wire [1:0]         reverb_preset,
    output wire               cfg_ready,
    output wire               cfg_result_valid,
    output wire [31:0]        cfg_result_frame,
    output wire [2:0]         cfg_status,
    output wire               out_valid,
    output wire [31:0]        out_frame_id,
    output wire signed [23:0] out_l,
    output wire signed [23:0] out_r,
    output wire               clip_pulse,
    output wire               deadline_fault
);

    localparam integer XFD = 128;                       // crossfade length, samples
    localparam integer TW  = 7;                         // TAIL_LEN <= 128
    localparam integer TAIL_STORAGE = TAIL_LEN - (PIPELINED ? 5 : 0) - (PIPELINED && ENHANCED_REVERB ? 9 : 0);

    //------------------------------------------------------------------
    // Saturation helpers.  Audio never wraps: clamp and raise clip.
    //------------------------------------------------------------------
    function signed [23:0] sat24;
        input signed [47:0] v;
        begin
            if (v > 48'sd8388607)       sat24 = 24'sh7FFFFF;
            else if (v < -48'sd8388608) sat24 = 24'sh800000;
            else                        sat24 = v[23:0];
        end
    endfunction

    function sat_hit;
        input signed [47:0] v;
        begin
            sat_hit = (v > 48'sd8388607) || (v < -48'sd8388608);
        end
    endfunction

    //------------------------------------------------------------------
    // Delay memory and its registered read.
    //------------------------------------------------------------------
    reg [47:0] dmem [0:MAXD-1];
    reg [47:0] dq;

    reg [ABITS-1:0] wr_ptr;                 // next sample slot to write
    // Post-reset write count, saturated at MAXD (P1-3).  A slot addressed at
    // age "tap" was last written tap writes ago, so its content is only
    // trustworthy once at least tap writes have happened since the last reset.
    // gen_cnt counts accepted samples (including the pending write) and stops
    // at MAXD; a same-address read uses explicit write forwarding. This makes
    // "age <= gen_cnt" exact for any number of runtime resets -- a power-on
    // BSRAM has no clear, so a runtime reset leaves stale audio in the line.
    reg [12:0] gen_cnt;

    //------------------------------------------------------------------
    // Configuration handshake.  cfg_ready mirrors the U1 model: one deep.
    //------------------------------------------------------------------
    reg        cfg_pending;
    reg [31:0] pend_frame;
    reg [2:0]  pend_status;
    reg [15:0] pend_wet;
    reg [15:0] pend_fb;
    reg [15:0] pend_delay;
    reg [15:0] pend_depth;
    reg [15:0] pend_rate;
    reg [1:0]  pend_mode;
    reg [1:0]  pend_preset;

    reg        cfg_result_valid_r;
    reg [31:0] cfg_result_frame_r;
    reg [2:0]  cfg_status_r;
    reg        deadline_fault_r;

    //------------------------------------------------------------------
    // Applied parameters and the crossfade state.
    //------------------------------------------------------------------
    reg [1:0]  mode_cur;      // mode currently driving the delay tap
    reg [1:0]  mode_new;      // mode to switch to when the ramp reaches zero
    reg [15:0] wet_tgt;       // wet coefficient the current ramp heads for
    reg [15:0] wet_new;       // pending wet, latched for the switch phase
    reg [15:0] wet_from;      // wet coefficient the current ramp starts from
    reg [2:0]  xf_state;      // 0 idle, 1 ramp down/old mode, 2 ramp up/new mode
    reg [7:0]  xf_cnt;
    reg        mode_change;   // this ramp is a duck-and-switch, not a wet trim

    reg [15:0] delay_cur;
    reg [15:0] fb_cur;
    reg [15:0] depth_cur;
    reg [15:0] rate_cur;
    reg [1:0]  preset_cur;

    reg [31:0] lfo_phase;
    reg signed [23:0] damp_l, damp_r;

    //------------------------------------------------------------------
    // Effective wet coefficient for the sample being accepted right now.
    //------------------------------------------------------------------
    wire signed [16:0] w_to_s   = $signed({1'b0, wet_tgt});
    wire signed [16:0] w_from_s = $signed({1'b0, wet_from});
    wire signed [16:0] w_delta  = w_to_s - w_from_s;
    // xf_cnt runs 0..XFD inclusive so the ramp lands exactly on wet_from/wet_tgt
    // at both ends; stopping at XFD-1 would leave a 1/128 residual step.
    // xf_cnt is 0..128 (8 bit) and w_delta is 17 bit signed, so the product fits
    // in 26 bit with no truncation. Use one DSP for this exact signed product
    // instead of the former three-level shift-add tree. No register or sample
    // delay is added: config commits and input beats see the same coefficient.
    wire signed [25:0] w_prod = w_delta * $signed({1'b0,xf_cnt});
    wire signed [16:0] w_ramp   = w_from_s + (w_prod >>> 7);
    wire        [15:0] w_eff    = (xf_state == 3'd0) ? wet_tgt : w_ramp[15:0];

    //------------------------------------------------------------------
    // Chorus LFO.  phase_inc = rate_millihz * 2^32 / 48e6, approximated by
    // (rate * 91546) >> 10.  Triangle from the phase MSBs: cheap and adequate
    // for a modulation source, and rate 5 Hz lands within 0.1% of target.
    //------------------------------------------------------------------
    // 91546 = 2^16 + 2^14 + 2^13 + 2^10 + 2^8 + 2^7 + 2^4 + 2^3 + 2^1.
    // The original spelled this as a constant multiply, which Verilog evaluates
    // at 32 bit (rate_cur is 16 bit, the constant forces 32) and then shifts
    // right by 10.  The shift-add below is likewise evaluated modulo 2^32, so it
    // reproduces the same low 32 bits, truncation included.  phase_inc is only
    // recomputed when a configuration is accepted, not per sample, so the nine
    // adders cost nothing that matters.
    wire [31:0] rate_ext = {16'd0, rate_cur};
    wire [31:0] p16 = rate_ext << 16;
    wire [31:0] p14 = rate_ext << 14;
    wire [31:0] p13 = rate_ext << 13;
    wire [31:0] p10 = rate_ext << 10;
    wire [31:0] p8  = rate_ext <<  8;
    wire [31:0] p7  = rate_ext <<  7;
    wire [31:0] p4  = rate_ext <<  4;
    wire [31:0] p3  = rate_ext <<  3;
    wire [31:0] p1  = rate_ext <<  1;
    wire [31:0] q0 = p16 + p14;
    wire [31:0] q1 = p13 + p10;
    wire [31:0] q2 = p8  + p7;
    wire [31:0] q3 = p4  + p3;
    wire [31:0] r0 = q0 + q1;
    wire [31:0] r1 = q2 + q3;
    wire [31:0] pi_sum = (r0 + r1) + p1;   // balanced; depth 4 instead of 8
    wire [31:0] phase_inc = pi_sum >> 10;
    wire [15:0] ph16      = lfo_phase[31:16];
    // 65535-x is bitwise inversion; avoid a comparator/subtractor in the
    // LFO -> tap-address path (same unsigned triangular wave at every phase).
    wire [15:0] tri16     = {1'b0,ph16[14:0] ^ {15{ph16[15]}}};
    wire [5:0]  depth_smp = depth_cur[13:8];                 // 0..32 samples
    // Explicit 22-bit product: a 16-bit expression before >>15 discarded the
    // useful high bits and limited modulation to just 0/1 sample.
    wire [21:0] chorus_product = depth_smp * tri16;
    wire [5:0] chorus_mod = chorus_product[20:15];

    // Reverb comb length per preset (Freeverb-style, scaled for 48 kHz).
    reg [11:0] rev_len;
    always @(*) begin
        case (preset_cur)
            2'd0:    rev_len = 12'd1116;
            2'd1:    rev_len = 12'd1188;
            2'd2:    rev_len = 12'd1277;
            default: rev_len = 12'd1356;
        endcase
    end

    // Tap offset for the sample arriving this cycle, clamped into the memory.
    wire [13:0] tap_raw = (mode_cur == 2'd3) ? {2'b0, rev_len} :
                          ((mode_cur == 2'd2) ? ({2'b0, delay_cur} + {8'b0, chorus_mod})
                                              : {2'b0, delay_cur});
    wire [13:0] tap_clamped = (tap_raw > (MAXD - 1)) ? (MAXD - 1) : tap_raw;
    // Static base address and remaining room run in parallel with chorus
    // multiplication; avoid delay+modulation -> clamp -> pointer subtraction.
    wire [ABITS-1:0] delay_base_addr = wr_ptr - delay_cur[ABITS-1:0];
    wire [13:0] chorus_room = (MAXD-1) - delay_cur;
    wire chorus_clipped = delay_cur>(MAXD-1) || {8'd0,chorus_mod}>chorus_room;
    wire [ABITS-1:0] chorus_addr = chorus_clipped ? wr_ptr-(MAXD-1) :
        delay_base_addr-chorus_mod;
    wire [ABITS-1:0] rd_addr = mode_cur==2 ? chorus_addr : wr_ptr-tap_clamped[ABITS-1:0];

    //------------------------------------------------------------------
    // Stage 1 registers.
    //------------------------------------------------------------------
    reg               s1_valid;
    reg [31:0]        s1_frame;
    reg signed [23:0] s1_l, s1_r;
    reg [ABITS-1:0]   s1_wrptr;
    reg [1:0]         s1_mode;
    reg [15:0]        s1_w;
    reg [15:0]        s1_fb;
    reg               read_ok_r;
    reg               read_forward_r;
    reg [47:0]        read_forward_data;

    //------------------------------------------------------------------
    // Stage 2: mix and feedback.  dq holds the tap addressed last cycle.
    //------------------------------------------------------------------
    // Stale-slot mask (P1-3): dq holds the slot addressed last cycle; the slot
    // is stale when fewer writes than its age have happened since reset.
    // tap_clamped is 14 bit but never exceeds MAXD-1, so [12:0] is exact.
    // read_ok is registered one cycle early (with the read address): the mask
    // select is then a register output instead of the delay_cur -> clamp ->
    // compare chain, which had become the critical path into the DSP.
    wire [47:0] tap_data = read_forward_r ? read_forward_data : dq;
    wire signed [23:0] tap_l = read_ok_r ? tap_data[47:24] : 24'sd0;
    wire signed [23:0] tap_r = read_ok_r ? tap_data[23:0]  : 24'sd0;

    wire is_rev  = (s1_mode == 2'd3);

    // Wet source: bypass feeds the dry sample straight through so that the wet
    // coefficient collapsing to zero really does silence the effect.
    wire signed [23:0] wet_src_l = (s1_mode == 2'd0) ? s1_l : tap_l;
    wire signed [23:0] wet_src_r = (s1_mode == 2'd0) ? s1_r : tap_r;

    // Reverb damping sits in the feedback path only.
    wire signed [23:0] fb_src_l = is_rev ? damp_l : tap_l;
    wire signed [23:0] fb_src_r = is_rev ? damp_r : tap_r;

    // Reverb damping one-pole, widened to 25 bits (P1-2).  The tap-damp
    // difference spans [-2^24+1, +2^24-1], which does not fit in signed24;
    // computing it inside 24-bit arithmetic wrapped loud inputs (e.g.
    // tap=+5800000 with a settled damp=-5800000 produced -7094304 instead of
    // -2900000).  The widened difference feeds the same >>>2 lerp and saturates
    // back into the 24-bit damp register.
    wire signed [24:0] ddiff_l = $signed({tap_l[23], tap_l}) - $signed({damp_l[23], damp_l});
    wire signed [24:0] ddiff_r = $signed({tap_r[23], tap_r}) - $signed({damp_r[23], damp_r});
    wire signed [23:0] damp_n_l = sat24($signed(damp_l) + (ddiff_l >>> 2));
    wire signed [23:0] damp_n_r = sat24($signed(damp_r) + (ddiff_r >>> 2));

    // Move the exact integer dry term inside the Q15 sum so Gowin can use
    // the DSP post-adder. This preserves floor rounding for negative samples
    // and avoids a separate 26-bit carry chain after the multiplier.
    wire signed [47:0] wb_q15_l = ($signed(s1_l) <<< 15) +
                      ($signed({1'b0, s1_fb}) * $signed(fb_src_l));
    wire signed [47:0] wb_q15_r = ($signed(s1_r) <<< 15) +
                      ($signed({1'b0, s1_fb}) * $signed(fb_src_r));
    wire signed [47:0] wb_acc_l = wb_q15_l >>> 15;
    wire signed [47:0] wb_acc_r = wb_q15_r >>> 15;
    wire signed [23:0] wb_l = sat24(wb_acc_l);
    wire signed [23:0] wb_r = sat24(wb_acc_r);

    wire signed [16:0] g_wet = $signed({1'b0, s1_w});
    // g_dry == 32768 - g_wet, so the convex mix can be rewritten as
    //     dry*g_dry + wet*g_wet  ==  (dry <<< 15) + (wet - dry)*g_wet
    // which is exact integer algebra (no rounding step is added or removed) and
    // costs one multiplier per channel instead of two.  g_dry was only ever used
    // here, so it is gone.
    wire signed [24:0] dwet_l = $signed(wet_src_l) - $signed(s1_l);
    wire signed [24:0] dwet_r = $signed(wet_src_r) - $signed(s1_r);
    wire signed [47:0] mix_acc_l = ($signed(s1_l) <<< 15) + (dwet_l * g_wet);
    wire signed [47:0] mix_acc_r = ($signed(s1_r) <<< 15) + (dwet_r * g_wet);
    wire signed [47:0] mix_sc_l  = mix_acc_l >>> 15;
    wire signed [47:0] mix_sc_r  = mix_acc_r >>> 15;
    wire signed [23:0] mix_l = sat24(mix_sc_l);
    wire signed [23:0] mix_r = sat24(mix_sc_r);
    // clip_pulse reports any saturation inside the module.  The output mix is a
    // convex combination of dry and wet (g_dry + g_wet == 32768), so it can only
    // reach, never exceed, full scale; the real headroom limit is the delay-line
    // write-back, where dry + (fb*tap)>>15 can exceed signed24.  Bypass and
    // chorus both run with fb == 0, so clip_pulse stays low there and still
    // matches the U1 reference model exactly.
    wire clip_now = sat_hit(mix_sc_l) || sat_hit(mix_sc_r) ||
                    sat_hit(wb_acc_l) || sat_hit(wb_acc_r);

    wire [ABITS-1:0] memory_read_address,memory_write_address;
    wire memory_write_valid,damp_write_valid,pipeline_overrun;
    wire [47:0] memory_write_data;
    wire signed [23:0] damp_write_l,damp_write_r;
    wire [81:0] result_word;
    generate if(PIPELINED==0)begin:gen_continuous
        assign memory_read_address=rd_addr;
        assign memory_write_valid=s1_valid;
        assign memory_write_address=s1_wrptr;
        assign memory_write_data={wb_l,wb_r};
        assign damp_write_valid=s1_valid && is_rev;
        assign damp_write_l=damp_n_l;assign damp_write_r=damp_n_r;
        assign result_word={clip_now,s1_valid,s1_frame,mix_l,mix_r};
        assign pipeline_overrun=1'b0;
    end else begin:gen_pipeline
        reg [3:0] rev_phase;
        reg [ABITS-1:0] rev_address,rev_pointer;
        reg [12:0] rev_generation,rev_input_generation;
        reg [1:0] rev_preset,rev_mode;
        reg signed [25:0] rev_sum_l,rev_sum_r;
        reg signed [23:0] rev_average_l,rev_average_r;
        reg signed [23:0] rev_late_l,rev_late_r;
        reg signed [25:0] rev_wet_sum_l,rev_wet_sum_r;
        function [11:0] diffuse_tap;
            input [1:0] index,preset;
            reg [11:0] base;
            begin
                case(index)0:base=907;1:base=1153;2:base=1429;default:base=1747;endcase
                diffuse_tap=base+{preset,5'd0};
            end
        endfunction
        wire [1:0] rev_index=(rev_phase-2)>>1;
        reg rev_read_ok_q;
        wire rev_read_ok=rev_read_ok_q;
        wire signed [25:0] rev_tap_l=rev_read_ok ? $signed(dq[47:24]) : 26'sd0;
        wire signed [25:0] rev_tap_r=rev_read_ok ? $signed(dq[23:0]) : 26'sd0;
        reg [ABITS-1:0] read_address_q,p2_ptr,p3_ptr,p4_ptr;
        reg p2_valid,p3_valid,p4_valid,p2_ok;
        reg [13:0] p1_tap;
        reg [12:0] generation_0,generation_1;
        reg [15:0] delay_0;
        reg [11:0] reverb_0;
        reg [21:0] chorus_product_0;
        reg address_valid,tap_valid,address_ok;
        reg [ABITS-1:0] tap_ptr,address_ptr;
        reg [31:0] tap_frame,address_frame;
        reg [1:0] tap_mode,address_mode;
        reg [15:0] tap_w,tap_fb,address_w,address_fb;
        reg signed [23:0] tap_dry_l,tap_dry_r,address_l,address_r;
        wire [16:0] chorus_tap_0={1'b0,delay_0}+{11'd0,chorus_product_0[20:15]};
        wire [16:0] resolved_tap_0=s1_mode==3 ? {5'd0,reverb_0} :
            s1_mode==2 ? chorus_tap_0 : {1'b0,delay_0};
        reg [31:0] p2_frame,p3_frame,p4_frame;
        reg [1:0] p2_mode;
        reg [15:0] p2_w,p2_fb,p3_w,p3_fb;
        reg signed [23:0] p2_l,p2_r,p3_l,p3_r,p4_l,p4_r,p3_fbl,p3_fbr;
        reg signed [24:0] p3_diff_l,p3_diff_r;
        reg signed [41:0] wet_product_l,wet_product_r;
        reg signed [40:0] feedback_product_l,feedback_product_r;
        wire signed [23:0] ptap_l=ENHANCED_REVERB && p2_mode==3 ? rev_late_l : p2_ok ? dq[47:24] : 24'sd0;
        wire signed [23:0] ptap_r=ENHANCED_REVERB && p2_mode==3 ? rev_late_r : p2_ok ? dq[23:0] : 24'sd0;
        // Preserve late-comb feedback rather than feeding the averaged early
        // taps back (that suppresses decay at comb cancellation frequencies).
        wire signed [47:0] rev_wet_pre_l=$signed(rev_wet_sum_l);
        wire signed [47:0] rev_wet_pre_r=$signed(rev_wet_sum_r);
        wire signed [23:0] rev_wet_l=sat24(rev_wet_pre_l);
        wire signed [23:0] rev_wet_r=sat24(rev_wet_pre_r);
        wire signed [23:0] pwet_l=p2_mode==0 ? p2_l : ENHANCED_REVERB && p2_mode==3 ? rev_wet_l : ptap_l;
        wire signed [23:0] pwet_r=p2_mode==0 ? p2_r : ENHANCED_REVERB && p2_mode==3 ? rev_wet_r : ptap_r;
        wire signed [24:0] pdiff_l=$signed({ptap_l[23],ptap_l})-$signed({damp_l[23],damp_l});
        wire signed [24:0] pdiff_r=$signed({ptap_r[23],ptap_r})-$signed({damp_r[23],damp_r});
        wire signed [47:0] pmix_l=$signed(p4_l)+(wet_product_l>>>15);
        wire signed [47:0] pmix_r=$signed(p4_r)+(wet_product_r>>>15);
        wire signed [47:0] pwrite_l=$signed(p4_l)+(feedback_product_l>>>15);
        wire signed [47:0] pwrite_r=$signed(p4_r)+(feedback_product_r>>>15);
        wire pclip=sat_hit(pmix_l)||sat_hit(pmix_r)||sat_hit(pwrite_l)||sat_hit(pwrite_r)||
            (ENHANCED_REVERB && p2_mode==3 && (sat_hit(rev_wet_pre_l)||sat_hit(rev_wet_pre_r)));
        // Four-tap averaging has unity DC gain. Output-only wet gain never
        // enters feedback, preserving the feedback<1 stability condition.
        always @(posedge clk_audio or negedge rst_n)begin
            if(!rst_n)begin
                rev_phase<=0;rev_address<=0;rev_pointer<=0;rev_generation<=0;rev_input_generation<=0;rev_read_ok_q<=0;
                rev_preset<=0;rev_mode<=0;rev_sum_l<=0;rev_sum_r<=0;
                rev_average_l<=0;rev_average_r<=0;
                rev_late_l<=0;rev_late_r<=0;
                rev_wet_sum_l<=0;rev_wet_sum_r<=0;
            end else if(ENHANCED_REVERB!=0)begin
                // Odd read phases 1/3/5/7 prepare validity for the following
                // even accumulation phases 2/4/6/8, without changing RAM timing.
                rev_read_ok_q<=diffuse_tap(rev_phase[2:1],rev_preset)<=rev_generation;
                if(in_valid)begin rev_input_generation<=gen_cnt;rev_preset<=preset_cur;end
                if(address_valid)begin
                    rev_phase<=1;rev_pointer<=address_ptr;rev_generation<=rev_input_generation;
                    rev_mode<=address_mode;
                    rev_address<=address_ptr-diffuse_tap(0,rev_preset);
                    rev_sum_l<=0;rev_sum_r<=0;
                end else if(rev_phase!=0)begin
                    rev_phase<=rev_phase==9 ? 0 : rev_phase+1'b1;
                    if(rev_phase==1)begin
                        rev_late_l<=p2_ok ? dq[47:24] : 24'sd0;
                        rev_late_r<=p2_ok ? dq[23:0] : 24'sd0;
                    end
                    if(rev_phase==9)begin
                        rev_wet_sum_l<=$signed({rev_late_l[23],rev_late_l,1'b0})+
                            ($signed({{2{rev_average_l[23]}},rev_average_l})>>>1);
                        rev_wet_sum_r<=$signed({rev_late_r[23],rev_late_r,1'b0})+
                            ($signed({{2{rev_average_r[23]}},rev_average_r})>>>1);
                    end
                    if(rev_phase==2 || rev_phase==4 || rev_phase==6 || rev_phase==8)begin
                        rev_sum_l<=rev_sum_l+rev_tap_l;rev_sum_r<=rev_sum_r+rev_tap_r;
                        rev_address<=rev_pointer-diffuse_tap(rev_index+2'd1,rev_preset);
                        if(rev_phase==8)begin
                            rev_average_l<=(rev_sum_l+rev_tap_l)>>>2;
                            rev_average_r<=(rev_sum_r+rev_tap_r)>>>2;
                        end
                    end
                end
            end
        end
        assign memory_read_address=ENHANCED_REVERB && rev_phase!=0 && rev_mode==3 ? rev_address : read_address_q;
        assign memory_write_valid=p4_valid;
        assign memory_write_address=p4_ptr;
        assign memory_write_data={sat24(pwrite_l),sat24(pwrite_r)};
        assign damp_write_valid=p2_valid && p2_mode==3;
        // This convex update is floor((3*damp+tap)/4), always in the
        // signed24 input range. The old saturation branch was unreachable.
        wire signed [24:0] damp_next_l=$signed({damp_l[23],damp_l})+(pdiff_l>>>2);
        wire signed [24:0] damp_next_r=$signed({damp_r[23],damp_r})+(pdiff_r>>>2);
        assign damp_write_l=damp_next_l[23:0];
        assign damp_write_r=damp_next_r[23:0];
        assign result_word={pclip,p4_valid,p4_frame,sat24(pmix_l),sat24(pmix_r)};
        assign pipeline_overrun=in_valid && (s1_valid || tap_valid || address_valid || (ENHANCED_REVERB && rev_phase!=0));
        // Products have their own registers; no asynchronous clear on DSP data.
        // Valid and all externally visible state are reset separately.
        always @(posedge clk_audio)begin
            chorus_product_0<=chorus_product;
            wet_product_l<=p3_diff_l*$signed({1'b0,p3_w});
            wet_product_r<=p3_diff_r*$signed({1'b0,p3_w});
            feedback_product_l<=p3_fbl*$signed({1'b0,p3_fb});
            feedback_product_r<=p3_fbr*$signed({1'b0,p3_fb});
        end
        always @(posedge clk_audio or negedge rst_n)begin
            if(!rst_n)begin
                read_address_q<=0;p2_ptr<=0;p3_ptr<=0;p4_ptr<=0;
                p2_valid<=0;p3_valid<=0;p4_valid<=0;p2_ok<=0;
                p1_tap<=0;generation_0<=0;generation_1<=0;delay_0<=0;reverb_0<=0;
                tap_valid<=0;address_valid<=0;address_ok<=0;
                tap_ptr<=0;address_ptr<=0;tap_frame<=0;address_frame<=0;
                tap_mode<=0;address_mode<=0;tap_w<=0;tap_fb<=0;address_w<=0;address_fb<=0;
                tap_dry_l<=0;tap_dry_r<=0;address_l<=0;address_r<=0;
                p2_frame<=0;p3_frame<=0;p4_frame<=0;p2_mode<=0;
                p2_w<=0;p2_fb<=0;p3_w<=0;p3_fb<=0;
                p2_l<=0;p2_r<=0;p3_l<=0;p3_r<=0;p4_l<=0;p4_r<=0;
                p3_fbl<=0;p3_fbr<=0;p3_diff_l<=0;p3_diff_r<=0;
            end else begin
                // At input edge e capture coefficients/product; e+1 resolves
                // and clamps the tap; e+2 computes the ring address; e+3
                // returns RAM alongside p2. Tags/dry/gain follow the same
                // stages. Shorten the tail by two so output stays e+128.
                delay_0<=delay_cur;reverb_0<=rev_len;generation_0<=gen_cnt;
                p1_tap<=resolved_tap_0>(MAXD-1) ? MAXD-1 : resolved_tap_0[13:0];
                generation_1<=generation_0;
                tap_valid<=s1_valid;tap_ptr<=s1_wrptr;tap_frame<=s1_frame;
                tap_mode<=s1_mode;tap_w<=s1_w;tap_fb<=s1_fb;tap_dry_l<=s1_l;tap_dry_r<=s1_r;
                if(!ENHANCED_REVERB || tap_valid)read_address_q<=tap_ptr-p1_tap[ABITS-1:0];
                address_valid<=tap_valid;address_ptr<=tap_ptr;address_frame<=tap_frame;
                address_ok<=p1_tap!=0 && p1_tap<=generation_1;
                address_mode<=tap_mode;address_w<=tap_w;address_fb<=tap_fb;
                address_l<=tap_dry_l;address_r<=tap_dry_r;
                p2_valid<=ENHANCED_REVERB ? rev_phase==9 : address_valid;
                // Only the ring pointer advances during blank clocks. Dry
                // data/tags/config stay stable until the next input. Avoid a
                // ~180-load register-enable net on this densely packed device.
                p2_ptr<=ENHANCED_REVERB ? rev_pointer : address_ptr;p2_frame<=address_frame;
                if(!ENHANCED_REVERB || address_valid)p2_ok<=address_valid && address_ok;
                p2_mode<=address_mode;p2_w<=address_w;p2_fb<=address_fb;
                p2_l<=address_l;p2_r<=address_r;
                p3_valid<=p2_valid;p3_ptr<=p2_ptr;p3_frame<=p2_frame;
                p3_l<=p2_l;p3_r<=p2_r;p3_w<=p2_w;p3_fb<=p2_fb;
                p3_diff_l<=$signed({pwet_l[23],pwet_l})-$signed({p2_l[23],p2_l});
                p3_diff_r<=$signed({pwet_r[23],pwet_r})-$signed({p2_r[23],p2_r});
                p3_fbl<=p2_mode==3 ? damp_l : ptap_l;
                p3_fbr<=p2_mode==3 ? damp_r : ptap_r;
                p4_valid<=p3_valid;p4_ptr<=p3_ptr;p4_frame<=p3_frame;
                p4_l<=p3_l;p4_r<=p3_r;
            end
        end
    end endgenerate

    //------------------------------------------------------------------
    // Tail FIFO.  Fixed TAIL_LEN-cycle delay; the write pointer advances every
    // cycle and the read pointer runs one slot ahead, so a value written on
    // cycle t reappears on cycle t+TAIL_LEN.  Memory is never reset (BSRAM has
    // no async clear); out_valid is masked until every slot has been written.
    //
    // End-to-end latency verified against b_fx_u1_model: in_valid at edge e ->
    // s1_valid at e+1 -> tail write at e+1 -> tail read at e+128 -> out_valid
    // at edge e+128.  The frozen model uses a 129-deep valid_pipe
    // (out_valid = valid_pipe[128]), which is 128 register edges after the
    // input edge e; TAIL_LEN must be exactly 128.  At 127 the module came out
    // one edge early and diverged from the model on every single sample.
    //------------------------------------------------------------------
    reg [81:0] tail_mem [0:TAIL_STORAGE-1];
    reg [81:0] tail_dout;
    reg [TW-1:0] tail_wp;
    reg [TW:0]   fill_cnt;

    wire [TW-1:0] tail_wp_next = (tail_wp == TAIL_STORAGE-1) ? {TW{1'b0}} : (tail_wp + 1'b1);
    wire          fifo_ready   = fill_cnt >= TAIL_STORAGE;

    //------------------------------------------------------------------
    // Sequential core.
    //------------------------------------------------------------------
    // Simulation-only memory clear.  Gowin BSRAM powers up zeroed and cannot
    // be cleared by a runtime reset, so the delay line needs no reset at all;
    // post-reset stale reads are masked by gen_cnt (P1-3).  A behavioural
    // `reg` array is X in the simulator, and one X sample written back into
    // the delay line poisons that slot forever.
    //
    // This block must NOT reach the synthesizer.  Gowin unrolls the for loop
    // and aborts with
    //   ERROR (EX3934) : Loop count limit of 2000 exceeded,
    //   condition is never false (".../rtl/b_fx/audio_fx_u1.v":277)
    //   Module 'audio_fx_u1' remains a black box due to errors in its contents
    // which silently removes the module from the whole-chip build.  Guarding it
    // with `SIMULATION` keeps the synthesised netlist identical to the
    // hardware-correct (unreset) BSRAM.  Compile with +define+SIMULATION to get
    // a deterministic legacy simulation. The full integration regression also
    // runs without the define; read_ok_r masks every unwritten/reset slot.
`ifdef SIMULATION
    integer k;
    initial begin
        for (k = 0; k < MAXD; k = k + 1) dmem[k] = 48'd0;
        for (k = 0; k < TAIL_STORAGE; k = k + 1) tail_mem[k] = 82'd0;
    end
`endif

    always @(posedge clk_audio or negedge rst_n) begin
        if (!rst_n) begin
            dq            <= 48'd0;
            wr_ptr        <= {ABITS{1'b0}};
            gen_cnt       <= 13'd0;
            lfo_phase     <= 32'd0;
            damp_l        <= 24'sd0;
            damp_r        <= 24'sd0;

            cfg_pending       <= 1'b0;
            pend_frame        <= 32'd0;
            pend_status       <= 3'd0;
            pend_wet          <= 16'd0;
            pend_fb           <= 16'd0;
            pend_delay        <= 16'd0;
            pend_depth        <= 16'd0;
            pend_rate         <= 16'd0;
            pend_mode         <= 2'd0;
            pend_preset       <= 2'd0;
            cfg_result_valid_r<= 1'b0;
            cfg_result_frame_r<= 32'd0;
            cfg_status_r      <= 3'd0;
            deadline_fault_r  <= 1'b0;

            mode_cur     <= 2'd0;
            mode_new     <= 2'd0;
            wet_tgt      <= 16'd0;
            wet_new      <= 16'd0;
            wet_from     <= 16'd0;
            xf_state     <= 3'd0;
            xf_cnt       <= 8'd0;
            mode_change  <= 1'b0;
            delay_cur    <= 16'd0;
            fb_cur       <= 16'd0;
            depth_cur    <= 16'd0;
            rate_cur     <= 16'd0;
            preset_cur   <= 2'd0;

            s1_valid  <= 1'b0;
            s1_frame  <= 32'd0;
            s1_l      <= 24'sd0;
            s1_r      <= 24'sd0;
            s1_wrptr  <= {ABITS{1'b0}};
            s1_mode   <= 2'd0;
            s1_w      <= 16'd0;
            s1_fb     <= 16'd0;
            read_ok_r <= 1'b0;
            read_forward_r <= 1'b0;
            read_forward_data <= 48'd0;

            tail_dout <= 82'd0;
            tail_wp   <= {TW{1'b0}};
            fill_cnt  <= {(TW+1){1'b0}};
        end else begin
            //--------------------------------------------------------------
            // Memory read (registered, one cycle behind the address).
            //--------------------------------------------------------------
            dq <= dmem[memory_read_address];
            // Delay zero is only the reset/unconfigured state. It addresses the
            // current, not-yet-written slot: even feedback==0 would propagate X
            // in simulation and runtime reset must not reuse stale ring data.
            read_ok_r <= in_valid && (tap_clamped != 0) && (tap_clamped[12:0] <= gen_cnt);
            // Consecutive inputs with delay=1 read the preceding sample at the
            // same edge it is committed. Bypass the RAM's old collision data.
            read_forward_r <= s1_valid && rd_addr == s1_wrptr;
            read_forward_data <= {wb_l, wb_r};

            //--------------------------------------------------------------
            // Stage 1 capture.  Coefficients are resolved for this sample only.
            //--------------------------------------------------------------
            s1_valid <= in_valid;
            // The enhanced read sequence takes nine additional clocks. Its
            // payload must belong to the accepted beat even when the source
            // changes its invalid buses or cfg commits during that sequence.
            // Hold only the entry registers; downstream stages remain free
            // running to avoid a high-fanout pipeline-wide enable.
            if(!(PIPELINED && ENHANCED_REVERB) || in_valid)begin
                s1_frame <= in_frame_id;
                s1_l     <= in_l;
                s1_r     <= in_r;
                s1_mode  <= mode_cur;
                s1_w     <= w_eff;
                s1_fb    <= ((mode_cur == 2'd1) || (mode_cur == 2'd3)) ? fb_cur : 16'd0;
            end
            s1_wrptr <= wr_ptr;
            // The write pointer must advance in step with the incoming sample,
            // not with the write-back.  It is therefore bumped here, on the
            // input cycle, while the actual store still happens one cycle later
            // in the slot saved in s1_wrptr.  Advancing it in the write-back
            // block instead made two back-to-back valid cycles read and
            // overwrite the very same slot.
            if (in_valid) begin
                wr_ptr <= (wr_ptr == MAXD-1) ? {ABITS{1'b0}} : (wr_ptr + 1'b1);
                if (gen_cnt < MAXD) gen_cnt <= gen_cnt + 13'd1;
            end

            //--------------------------------------------------------------
            // Delay line write-back, one cycle later so the feedback term has
            // the tap data.  Always advances so the line stays coherent in
            // every mode; feedback is zero outside delay/reverb.
            //--------------------------------------------------------------
            if(memory_write_valid)dmem[memory_write_address]<=memory_write_data;
            if(damp_write_valid)begin damp_l<=damp_write_l;damp_r<=damp_write_r;end
            if(s1_valid)lfo_phase<=lfo_phase+phase_inc;
            if(pipeline_overrun)deadline_fault_r<=1'b1;

            //--------------------------------------------------------------
            // Tail FIFO: written every cycle, valid travels inside the word.
            //--------------------------------------------------------------
            tail_mem[tail_wp] <= result_word;
            // Gate the read port on fifo_ready.  tail_mem is BSRAM and cannot be
            // cleared by the reset, so without this gate the read port would
            // expose stale pre-reset words -- and out_frame_id / out_l / out_r
            // are observable even while out_valid is low.  Holding tail_dout at
            // its reset value until the FIFO is full keeps every output at zero
            // after reset, which U1 requires, and costs nothing: fifo_ready
            // asserts exactly on the cycle the first valid word is readable.
            if (fifo_ready) tail_dout <= tail_mem[tail_wp_next];
            tail_wp   <= tail_wp_next;
            if (!fifo_ready) fill_cnt <= fill_cnt + 1'b1;

            //--------------------------------------------------------------
            // Crossfade advance, once per accepted sample.
            //--------------------------------------------------------------
            if (in_valid) begin
                if (xf_state == 3'd1) begin
                    if (xf_cnt == XFD) begin
                        xf_cnt <= 8'd0;
                        if (mode_change) begin
                            mode_cur <= mode_new;
                            wet_from <= 16'd0;
                            wet_tgt  <= wet_new;
                            xf_state <= 3'd2;
                        end else begin
                            xf_state <= 3'd0;
                        end
                    end else begin
                        xf_cnt <= xf_cnt + 1'b1;
                    end
                end else if (xf_state == 3'd2) begin
                    if (xf_cnt == XFD) begin
                        xf_state <= 3'd0;
                        xf_cnt   <= 8'd0;
                    end else begin
                        xf_cnt <= xf_cnt + 1'b1;
                    end
                end
            end

            //--------------------------------------------------------------
            // Configuration handshake.
            //--------------------------------------------------------------
            cfg_result_valid_r <= 1'b0;

            if (sample_tick && cfg_pending && ($signed(frame_id - pend_frame) >= 0)) begin
                cfg_result_valid_r <= 1'b1;
                cfg_result_frame_r <= frame_id;
                cfg_status_r       <= pend_status;
                cfg_pending        <= 1'b0;

                if (pend_status == 3'd0) begin
                    delay_cur  <= pend_delay;
                    fb_cur     <= pend_fb;
                    depth_cur  <= pend_depth;
                    rate_cur   <= pend_rate;
                    preset_cur <= pend_preset;

                    wet_from    <= w_eff;
                    wet_new     <= pend_wet;
                    xf_cnt      <= 8'd0;
                    if (pend_mode != mode_cur) begin
                        // Duck to silence on the old tap, switch the mode, then
                        // ramp up to the NEW wet.  wet_tgt is only parked at
                        // zero for the first phase; the switch below restores
                        // it, otherwise the module would settle at wet == 0 and
                        // output pure dry for the rest of the run.
                        mode_new    <= pend_mode;
                        mode_change <= 1'b1;
                        wet_tgt     <= 16'd0;
                        xf_state    <= 3'd1;
                    end else begin
                        mode_change <= 1'b0;
                        wet_tgt     <= pend_wet;
                        xf_state    <= 3'd1;
                    end
                end
            end else if (cfg_valid && cfg_ready) begin
                cfg_pending  <= 1'b1;
                pend_frame   <= cfg_frame;
                pend_wet     <= wet_q15;
                pend_fb      <= feedback_q15;
                pend_delay   <= delay_samples;
                pend_depth   <= chorus_depth_q8;
                pend_rate    <= chorus_rate_millihz;
                pend_mode    <= fx_mode;
                pend_preset  <= reverb_preset;

                // delay_samples upper bound is this build's MAXD, not the
                // spec's 8192: refuse rather than alias the address.
                if ((wet_q15 > 16'd32768) || (feedback_q15 > 16'd31129) ||
                    (delay_samples == 16'd0) || (delay_samples >= MAXD) ||
                    (chorus_depth_q8 > 16'd8192) || (chorus_rate_millihz > 16'd5000))
                    pend_status <= 3'd1;
                else
                    pend_status <= 3'd0;

                if ($signed(cfg_frame - frame_id) < 0) deadline_fault_r <= 1'b1;
            end
        end
    end

    //------------------------------------------------------------------
    // Outputs.  out_* are read straight off the tail register, so the extra
    // "valid travels with the data" logic is not needed here.
    //------------------------------------------------------------------
    assign cfg_ready        = ~cfg_pending;
    assign cfg_result_valid = cfg_result_valid_r;
    assign cfg_result_frame = cfg_result_frame_r;
    assign cfg_status       = cfg_status_r;

    assign out_valid    = fifo_ready && tail_dout[80];
    assign out_frame_id = tail_dout[79:48];
    assign out_l        = tail_dout[47:24];
    assign out_r        = tail_dout[23:0];
    assign clip_pulse   = fifo_ready && tail_dout[81];
    assign deadline_fault = deadline_fault_r;

endmodule


