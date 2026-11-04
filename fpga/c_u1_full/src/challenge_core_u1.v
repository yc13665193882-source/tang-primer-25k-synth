`timescale 1ns/1ps
// Pure observer of the existing FSC1 scan: no extra score reads and no audio
// backpressure. One 1024x16 true-dual-port RAM holds 512 judgement words,
// two 64-row rasters, and a third, explicitly captured, telemetry raster.
module challenge_core_u1 #(
    parameter integer SAMPLE_RATE_HZ=48000
)(
    input wire clk_audio,rst_n,sample_tick,time_advance,
    input wire start_new,resume_request,pause_request,stop_request,
    input wire [7:0] keys_down,
    input wire [55:0] keymap,
    input wire [7:0] keymap_revision,
    input wire [31:0] tick_increment,beat_increment,
    input wire settings_valid,
    input wire scan_begin,scan_done,event_valid,
    input wire [31:0] scan_tick,scan_remainder,score_end_tick,
    input wire [9:0] event_count,event_id,
    input wire [31:0] event_start,
    input wire [15:0] event_duration,
    input wire [7:0] event_pitch,event_velocity,
    output reg start_result_valid,
    output reg [7:0] start_result_status,
    output wire ready,locked,run_request,finish_request,
    output reg [2:0] phase,
    input wire row_valid,
    input wire [6:0] row_index,
    output wire row_ready,
    output reg row_result_valid,
    output reg [15:0] row_data,
    input wire capture,
    output wire capture_ready,
    output reg capture_done,
    output reg [15:0] generation,
    output reg [255:0] status,
    output wire [255:0] live_status
);
    localparam [31:0] DEN=SAMPLE_RATE_HZ*60*256;
    localparam integer N50=SAMPLE_RATE_HZ/20;
    localparam integer N80=SAMPLE_RATE_HZ*2/25;
    localparam integer N120=SAMPLE_RATE_HZ*3/25;
    localparam integer N300=SAMPLE_RATE_HZ*3/10;
    localparam integer NPIX=SAMPLE_RATE_HZ/32;
    localparam integer NVIEW=NPIX*64;
    localparam [2:0] IDLE=0,CHECK=1,COUNT=2,RUN=3,PAUSE=4,FINISHED=5,INVALID=6;
    function integer phase_zero_bits;
        input integer samples;
        integer bit_number;
        begin
            phase_zero_bits=0;
            for(bit_number=0;bit_number<30;bit_number=bit_number+1)
                if(((samples|DEN)&((32'd1<<(bit_number+1))-1))==0)
                    phase_zero_bits=bit_number+1;
        end
    endfunction
    localparam integer Z50=phase_zero_bits(N50),Z80=phase_zero_bits(N80),Z120=phase_zero_bits(N120);

    // Configuration-time serial phase simulation calculates exact boundaries.
    // At 48 kHz this takes 96000 fabric clocks (1.25 ms), zero multipliers.
    reg [26:0] prepared_increment;
    reg [29:0] prep_rem;
    reg [13:0] prep_tick;
    reg [16:0] prep_count;
    reg prepared;
    reg [7:0] off50_tick;
    reg [8:0] off80_tick;
    reg [9:0] off120_tick;
    // N*increment modulo DEN retains every low zero bit common to N and DEN.
    // At 48 kHz the three exact offsets have 5/8/7 constant zero bits.
    reg [29:Z50] off50_fraction;
    reg [29:Z80] off80_fraction;
    reg [29:Z120] off120_fraction;
    wire [29:0] off50_rem={off50_fraction,{Z50{1'b0}}};
    wire [29:0] off80_rem={off80_fraction,{Z80{1'b0}}};
    wire [29:0] off120_rem={off120_fraction,{Z120{1'b0}}};
    reg [10:0] long_ticks;
    reg [13:0] view_ticks;
    // 1500 samples * maximum increment 73,728,000 is below 2^37.
    reg [36:0] pixel_phase;
    // Legal BPM/PPQ/scale bounds guarantee increment<=73728000 and
    // a two-second offset<=9600 ticks. Narrowing is exact under that contract.
    wire [29:0] prep_sum=prep_rem+{3'd0,tick_increment[26:0]};
    wire [30:0] prep_reduced={1'b0,prep_sum}-{1'b0,DEN[29:0]};
    wire [13:0] prep_tick_plus_one=prep_tick+14'd1;
    wire [13:0] prep_next_tick=prep_reduced[30] ? prep_tick : prep_tick_plus_one;
    wire [29:0] prep_next_rem=prep_reduced[30] ? prep_sum : prep_reduced[29:0];
    always @(posedge clk_audio or negedge rst_n)begin
        if(!rst_n)begin
            prepared_increment<=0;prep_rem<=0;prep_tick<=0;prep_count<=0;prepared<=0;
            off50_tick<=0;off50_fraction<=0;off80_tick<=0;off80_fraction<=0;
            off120_tick<=0;off120_fraction<=0;long_ticks<=0;view_ticks<=0;pixel_phase<=0;
        end else if(!settings_valid || prepared_increment!=tick_increment[26:0])begin
            prepared_increment<=tick_increment[26:0];prep_rem<=0;prep_tick<=0;prep_count<=0;
            prepared<=0;pixel_phase<=0;
        end else if(!prepared)begin
            prep_rem<=prep_next_rem;prep_tick<=prep_next_tick;prep_count<=prep_count+17'd1;
            if(prep_count<NPIX)pixel_phase<=pixel_phase+{10'd0,tick_increment[26:0]};
            if(prep_count==N50-1)begin off50_tick<=prep_next_tick[7:0];off50_fraction<=prep_next_rem[29:Z50];end
            if(prep_count==N80-1)begin off80_tick<=prep_next_tick[8:0];off80_fraction<=prep_next_rem[29:Z80];end
            if(prep_count==N120-1)begin off120_tick<=prep_next_tick[9:0];off120_fraction<=prep_next_rem[29:Z120];end
            if(prep_count==N300-1)long_ticks<=prep_next_tick[10:0]+{10'd0,(prep_next_rem!=0)};
            if(prep_count==NVIEW-1)begin view_ticks<=prep_next_tick;prepared<=1;end
        end
    end

    reg [15:0] session,wrong_count;
    // A score contains at most 512 notes. Counts retain the full legal range;
    // only wrong presses can accumulate without that score-length bound.
    reg [9:0] perfect_count,good_count,miss_count,combo,max_combo;
    reg [18:0] points;
    reg [9:0] total_notes,resolved_notes;
    reg [2:0] last_grade;
    reg paused_ever;
    reg [2:0] invalid_reason;
    reg [1:0] count_beats;
    reg [31:0] timeline_samples;
    reg [29:0] count_rem;
    reg [7:0] count_phase;
    reg [55:0] locked_map;
    reg [7:0] locked_revision;
    reg [7:0] previous_keys,frame_keys,frame_edges,consumed_edges;
    reg [3:0] frame_success;
    reg frame_failure;
    reg [7:0] ahead50;
    reg [8:0] ahead80;
    reg [9:0] ahead120;
    reg signed [8:0] behind50;
    reg signed [10:0] behind120;
    reg behind50_fraction,behind120_fraction;
    reg [25:0] latest_tick;
    reg [29:0] latest_remainder;
    reg [1:0] boundary_phase;
    reg scan_end_reached;
    // Frame capture is a register boundary: never concatenate the player's
    // tick accumulator/command mux with this rational-window arithmetic.
    wire [29:0] boundary_rem=latest_remainder;
    wire [29:0] boundary_offset_rem=boundary_phase==1 ? off50_rem : boundary_phase==2 ? off80_rem : off120_rem;
    wire [9:0] boundary_offset_tick=boundary_phase==1 ? {2'd0,off50_tick} : boundary_phase==2 ? {1'b0,off80_tick} : off120_tick;
    wire [30:0] boundary_sum={1'b0,boundary_rem}+{1'b0,boundary_offset_rem};
    wire [9:0] boundary_ahead=boundary_offset_tick+{9'd0,(boundary_sum>={1'b0,DEN[29:0]})};
    wire signed [10:0] boundary_behind=-$signed({1'b0,boundary_offset_tick})-
        $signed({10'd0,(boundary_rem<boundary_offset_rem)});
    wire [29:0] count_sum=count_rem+{5'd0,beat_increment[24:0]};
    wire [30:0] count_reduced={1'b0,count_sum}-{1'b0,DEN[29:0]};
    assign locked=phase==CHECK || phase==COUNT || phase==RUN || phase==PAUSE;
    assign run_request=phase==RUN;
    assign finish_request=phase==FINISHED || phase==INVALID;
    reg clearing;
    reg [8:0] clear_judge;
    reg validation_active,validation_failed;
    reg [2:0] validation_reason;
    reg [9:0] validation_notes;
    // FSC1 encodes <=512 unsigned 16-bit start deltas: start<2^25 and
    // start+duration<2^26, including the final maximum-duration event.
    reg [25:0] validation_end[0:3];
    reg [2:0] validation_lane[0:3];
    reg [3:0] validation_used;
    assign ready=prepared && !clearing;

    reg pipe_valid,pipe_note;
    reg [8:0] pipe_id;
    reg [24:0] pipe_start;
    reg [25:0] pipe_end;
    reg signed [16:0] pipe_delta;
    reg pipe_far_past,pipe_far_future;
    reg [15:0] pipe_duration;
    wire [15:0] judge_q;
    reg [7:0] pipe_lanes;
    reg [2:0] pipe_lane;
    reg pipe_unique;
    reg [7:0] event_lanes;
    reg [2:0] event_lane;
    reg event_unique;
    integer k;
    always @*begin
        event_lanes=0;event_lane=0;
        for(k=0;k<8;k=k+1)if({1'b0,locked_map[k*7 +: 7]}==event_pitch)begin
            event_lanes[k]=1;event_lane=k[2:0];
        end
        // The locked map is checked during RAM clearing before preflight.
        // Thus a mapped pitch is unique in every accepted running session.
        event_unique=event_lanes!=0;
    end
    reg validation_free,validation_overlap;
    reg [3:0] pipe_available,pipe_same_lane;
    reg [1:0] validation_slot;
    integer v;
    always @*begin
        validation_free=0;validation_slot=0;validation_overlap=0;
        for(v=3;v>=0;v=v-1)begin
            if(pipe_available[v])begin
                validation_free=1;validation_slot=v[1:0];
            end else if(pipe_same_lane[v])validation_overlap=1;
        end
    end
    wire signed [26:0] event_delta=$signed({2'b0,event_start[24:0]})-$signed({1'b0,latest_tick});
    wire signed [17:0] delta_end=$signed({pipe_delta[16],pipe_delta})+$signed({2'd0,pipe_duration});
    wire expired=pipe_far_past || (!pipe_far_future &&
        (pipe_delta<$signed(behind120) || (pipe_delta==$signed(behind120) && behind120_fraction)));
    wire accurate=!pipe_far_past && !pipe_far_future && pipe_delta<=$signed({1'b0,ahead50}) &&
        (pipe_delta>$signed(behind50) || (pipe_delta==$signed(behind50) && !behind50_fraction));
    wire press_match=(frame_edges[pipe_lane] && !consumed_edges[pipe_lane]) &&
        !pipe_far_future && !pipe_far_past && pipe_delta<=$signed({1'b0,ahead120});
    wire long_note=pipe_duration>={5'd0,long_ticks};
    wire hold_complete=pipe_far_past || (!pipe_far_future && delta_end<=$signed({1'b0,ahead80}));
    wire settle_success=judge_q[1:0]==0 ? (!expired && press_match && !long_note) :
        judge_q[1:0]!=3 && hold_complete;
    wire settle_failure=judge_q[1:0]==0 ? expired :
        judge_q[1:0]!=3 && !hold_complete && !frame_keys[pipe_lane];
    wire settle_perfect=judge_q[1:0]==0 ? accurate : judge_q[1:0]==1;
    wire [7:0] unmatched_edges=frame_edges & ~consumed_edges;
    wire [3:0] wrong_this_frame={3'd0,unmatched_edges[0]}+{3'd0,unmatched_edges[1]}+
        {3'd0,unmatched_edges[2]}+{3'd0,unmatched_edges[3]}+{3'd0,unmatched_edges[4]}+
        {3'd0,unmatched_edges[5]}+{3'd0,unmatched_edges[6]}+{3'd0,unmatched_edges[7]};
    wire judge_write=pipe_valid && pipe_note && phase==RUN && pipe_unique &&
        (judge_q[1:0]==0 ? (expired || press_match) :
        (judge_q[1:0]!=3 && (hold_complete || !frame_keys[pipe_lane])));
    wire [15:0] judge_write_data=judge_q[1:0]==0 && !expired && press_match && long_note ?
        (accurate ? 16'd1 : 16'd2) : 16'd3;
    wire a_enable=clearing || judge_write || event_valid;
    wire a_write=clearing || judge_write;
    wire [9:0] a_address={1'b0,(clearing ? clear_judge : judge_write ? pipe_id : event_id[8:0])};
    wire [15:0] a_data=clearing ? 16'd0 : judge_write_data;
    // One command-side result per preflight; individual judgements settle only
    // once, with the RAM flag written before the next original scan can revisit.
    integer z;
    function [6:0] map_pitch;
        input [55:0] map_value;
        input [2:0] lane;
        begin
            case(lane)
                0:map_pitch=map_value[6:0];1:map_pitch=map_value[13:7];
                2:map_pitch=map_value[20:14];3:map_pitch=map_value[27:21];
                4:map_pitch=map_value[34:28];5:map_pitch=map_value[41:35];
                6:map_pitch=map_value[48:42];default:map_pitch=map_value[55:49];
            endcase
        end
    endfunction
    // All 28 distinct pairs are visited during the first 64 of the existing
    // 512 RAM-clear clocks; no extra start latency or parallel comparator bank.
    wire duplicate_pair=clear_judge[8:6]==0 && clear_judge[5:3]<clear_judge[2:0] &&
        map_pitch(locked_map,clear_judge[5:3])==map_pitch(locked_map,clear_judge[2:0]);
    always @(posedge clk_audio or negedge rst_n)begin
        if(!rst_n)begin
            phase<=IDLE;session<=0;perfect_count<=0;good_count<=0;miss_count<=0;wrong_count<=0;
            combo<=0;max_combo<=0;points<=0;total_notes<=0;resolved_notes<=0;last_grade<=0;
            paused_ever<=0;invalid_reason<=0;count_beats<=0;timeline_samples<=0;count_rem<=0;count_phase<=0;
            locked_map<=0;locked_revision<=0;previous_keys<=0;frame_keys<=0;frame_edges<=0;consumed_edges<=0;
            frame_success<=0;frame_failure<=0;ahead50<=0;ahead80<=0;ahead120<=0;behind50<=0;behind120<=0;
            behind50_fraction<=0;behind120_fraction<=0;
            latest_tick<=0;latest_remainder<=0;boundary_phase<=0;scan_end_reached<=0;clearing<=1;clear_judge<=0;
            validation_active<=0;validation_failed<=0;validation_reason<=0;validation_notes<=0;validation_used<=0;
            for(z=0;z<4;z=z+1)begin validation_end[z]<=0;validation_lane[z]<=0;end
            pipe_valid<=0;pipe_note<=0;pipe_id<=0;pipe_start<=0;pipe_end<=0;pipe_duration<=0;
            pipe_lanes<=0;pipe_lane<=0;pipe_unique<=0;pipe_delta<=0;pipe_far_past<=0;pipe_far_future<=0;
            pipe_available<=0;pipe_same_lane<=0;
            start_result_valid<=0;start_result_status<=0;
        end else begin
            start_result_valid<=0;pipe_valid<=event_valid && !clearing;
            if(clearing)begin
                clear_judge<=clear_judge+9'd1;
                if(clear_judge==511)clearing<=0;
                if(phase==CHECK && duplicate_pair)begin validation_failed<=1;validation_reason<=1;end
            end
            if(event_valid)begin
                pipe_id<=event_id[8:0];pipe_start<=event_start[24:0];pipe_end<={1'b0,event_start[24:0]}+{10'd0,event_duration};
                pipe_duration<=event_duration;pipe_note<=event_duration!=0 && event_velocity!=0;
                pipe_lanes<=event_lanes;pipe_lane<=event_lane;pipe_unique<=event_unique;
                pipe_delta<=event_delta[16:0];pipe_far_past<=event_delta < -27'sd65535;pipe_far_future<=event_delta>27'sd9600;
                // FSC1 emits at most one event per two clocks. The previous
                // event commits its slot before these comparisons are sampled.
                for(z=0;z<4;z=z+1)begin
                    pipe_available[z]<=!validation_used[z] || validation_end[z]<={1'b0,event_start[24:0]};
                    pipe_same_lane[z]<=validation_lane[z]==event_lane;
                end
            end
            if(sample_tick)begin
                previous_keys<=keys_down;
                if(phase==RUN && time_advance)timeline_samples<=timeline_samples+32'd1;
                if(phase==COUNT)begin
                    if(!count_reduced[30])begin
                        count_rem<=count_reduced[29:0];count_phase<=count_phase+8'd1;
                        if(count_phase==255)begin
                            count_beats<=count_beats-8'd1;
                            if(count_beats==1)phase<=RUN;
                        end
                    end else count_rem<=count_sum;
                end
            end
            if(scan_begin)begin
                latest_tick<=scan_tick[25:0];latest_remainder<=scan_remainder[29:0];
                frame_keys<=keys_down;frame_edges<=phase==RUN ? keys_down & ~previous_keys : 8'd0;
                consumed_edges<=0;frame_success<=0;frame_failure<=0;
                boundary_phase<=1;
                if(phase==CHECK && ready && !validation_active)begin
                    validation_active<=1;validation_notes<=0;validation_used<=0;
                end
            end else if(boundary_phase!=0)begin
                if(boundary_phase==1)begin
                    // Completion uses this scan's timestamp, as do note windows.
                    scan_end_reached<={6'd0,latest_tick}>=score_end_tick;
                    ahead50<=boundary_ahead[7:0];behind50<=boundary_behind[8:0];
                    behind50_fraction<=boundary_rem!=boundary_offset_rem;boundary_phase<=2;
                end else if(boundary_phase==2)begin ahead80<=boundary_ahead[8:0];boundary_phase<=3;end
                else begin
                    ahead120<=boundary_ahead;behind120<=boundary_behind;
                    behind120_fraction<=boundary_rem!=boundary_offset_rem;boundary_phase<=0;
                end
            end
            if(pipe_valid && pipe_note)begin
                if(phase==CHECK && validation_active)begin
                    validation_notes<=validation_notes+10'd1;
                    if(!pipe_unique)begin validation_failed<=1;if(!validation_failed)validation_reason<=2;end
                    else if(validation_overlap)begin validation_failed<=1;if(!validation_failed)validation_reason<=3;end
                    else if(!validation_free)begin validation_failed<=1;if(!validation_failed)validation_reason<=4;end
                    else begin
                        validation_used[validation_slot]<=1;
                        validation_end[validation_slot]<=pipe_end;validation_lane[validation_slot]<=pipe_lane;
                    end
                end else if(phase==RUN && pipe_unique)begin
                    if(judge_q[1:0]==0 && !expired && press_match)begin
                        consumed_edges[pipe_lane]<=1;last_grade<=accurate ? 3'd1 : 3'd2;
                    end
                    // Short notes and completed holds share one score adder
                    // and one set of enables for each bounded statistic.
                    if(settle_failure)begin
                        miss_count<=miss_count+10'd1;resolved_notes<=resolved_notes+10'd1;
                        frame_failure<=1;last_grade<=3;
                    end else if(settle_success)begin
                        resolved_notes<=resolved_notes+10'd1;frame_success<=frame_success+4'd1;
                        points<=points+(settle_perfect ? 19'd1000 : 19'd600);
                        if(settle_perfect)perfect_count<=perfect_count+10'd1;else good_count<=good_count+10'd1;
                    end
                end
            end
            if(scan_done)begin
                if(phase==CHECK && validation_active)begin
                    validation_active<=0;total_notes<=validation_notes;start_result_valid<=1;
                    if(validation_failed || validation_notes==0)begin
                        phase<=INVALID;invalid_reason<=validation_notes==0 ? 8'd5 : validation_reason;start_result_status<=3;
                    end else begin phase<=COUNT;count_beats<=2;count_rem<=0;count_phase<=0;start_result_status<=0;end
                end
                if(phase==RUN)begin
                    if(frame_failure || unmatched_edges!=0)combo<=0;
                    else begin combo<=combo+{6'd0,frame_success};
                        if(combo+{6'd0,frame_success}>max_combo)max_combo<=combo+{6'd0,frame_success};end
                    if(unmatched_edges!=0)begin
                        wrong_count<=wrong_count>16'hfff7 ? 16'hffff : wrong_count+{12'd0,wrong_this_frame};last_grade<=4;
                    end
                    if(resolved_notes==total_notes && scan_end_reached)phase<=FINISHED;
                end
            end
            if(start_new)begin
                phase<=CHECK;session<=session+16'd1;perfect_count<=0;good_count<=0;miss_count<=0;wrong_count<=0;
                combo<=0;max_combo<=0;points<=0;resolved_notes<=0;total_notes<=0;last_grade<=0;paused_ever<=0;
                timeline_samples<=0;locked_map<=keymap;locked_revision<=keymap_revision;
                validation_active<=0;validation_failed<=0;validation_reason<=0;
                invalid_reason<=0;clearing<=1;clear_judge<=0;frame_edges<=0;consumed_edges<=0;
            end
            if(pause_request && (phase==RUN || phase==COUNT))begin phase<=PAUSE;paused_ever<=1;end
            if(resume_request && phase==PAUSE)begin phase<=COUNT;count_beats<=1;count_rem<=0;count_phase<=0;end
            if(stop_request)begin
                phase<=IDLE;session<=session+16'd1;frame_edges<=0;consumed_edges<=0;validation_active<=0;
                perfect_count<=0;good_count<=0;miss_count<=0;wrong_count<=0;combo<=0;max_combo<=0;points<=0;
                total_notes<=0;resolved_notes<=0;last_grade<=0;paused_ever<=0;timeline_samples<=0;invalid_reason<=0;
                clearing<=1;clear_judge<=0;
            end
        end
    end

    // One signed DSP accumulator performs both exact tick projection and the
    // <=64 pixel-phase subtractions, with no fabric-wide arithmetic feedback.
    localparam [2:0] R_CLEAR=0,R_WAIT=1,R_MUL=2,R_SUB=3,R_DIV=4,R_PAINT=5,R_DONE=6;
    reg [2:0] render_state;
    reg front_bank;
    reg [9:0] build_event;
    reg [25:0] grid_tick;
    reg [29:0] grid_remainder;
    reg [31:0] grid_samples,front_samples;
    reg [9:0] grid_count;
    reg [25:0] render_end;
    reg render_long,head_visible,endpoint;
    reg [2:0] render_lane;
    reg [5:0] start_bin,end_bin,quotient;
    reg [13:0] multiply_bits;
    // DEN is divisible by 2^13 at the supported audio/sample-test rates.
    // Flipping delta's bit13 forms signed(delta-8192) without a subtractor.
    // The DSP preload cancels that bias; both signed inputs then fit 27x18.
    // Gowin's PRE_LOAD parameter validator requires an unsigned bit vector.
    localparam [47:0] PROJECT_BIAS={3'd0,DEN,13'd0};
    localparam signed [17:0] PROJECT_SCALE=DEN>>13;
    wire project_load=render_state==R_MUL;
    wire signed [26:0] project_a=project_load ? {~multiply_bits[13],multiply_bits[12:0],13'd0} : 27'sd0;
    wire signed [47:0] project_c=project_load ? {18'd0,grid_remainder} : {11'd0,pixel_phase};
    wire signed [47:0] project_acc;
    wire project_nonnegative=!project_acc[47];
    wire project_enable=project_load || render_state==R_SUB ||
        (render_state==R_DIV && project_nonnegative && quotient!=63);
    MULTALU27X18 #(.OREG_CLK("CLK0"),.OREG_CE("CE0"),.OREG_RESET("RESET0"),
        .MULT_RESET_MODE("ASYNC"),.DYN_ACC_SEL("TRUE"),.PRE_LOAD(PROJECT_BIAS),
        .ADD_SUB_0(1'b0),.ADD_SUB_1(1'b1),.C_SEL(1'b1)) project_dsp(
        .A(project_a),.B(PROJECT_SCALE),.C(project_c),.D(26'd0),.SIA(27'd0),.CASI(48'd0),
        .PSEL(1'b0),.ASEL(1'b0),.CSEL(1'b1),.CASISEL(1'b0),.PADDSUB(1'b0),
        .ACCSEL(!project_load),.ADDSUB(2'b10),.CLK({1'b0,clk_audio}),
        .CE({1'b0,project_enable}),.RESET({1'b0,!rst_n}),.DOUT(project_acc),.CASO(),.SOA());
    wire [9:0] front_base=front_bank ? 10'd576 : 10'd512;
    wire [9:0] back_base=front_bank ? 10'd512 : 10'd576;
    reg clear_done,paint_done;
    reg copy_busy;
    reg [9:0] refresh_counter;
    reg refresh_due,build_active;
    wire render_accept=render_state==R_WAIT && pipe_valid && {1'b0,pipe_id}==build_event &&
        build_active && (phase==COUNT || phase==RUN || phase==PAUSE || phase==FINISHED);
    always @(posedge clk_audio or negedge rst_n)begin
        if(!rst_n)begin
            render_state<=R_CLEAR;front_bank<=0;build_event<=0;grid_tick<=0;grid_remainder<=0;grid_samples<=0;
            front_samples<=0;grid_count<=0;render_end<=0;render_long<=0;head_visible<=0;endpoint<=0;render_lane<=0;
            start_bin<=0;end_bin<=0;quotient<=0;multiply_bits<=0;generation<=0;
            refresh_counter<=0;refresh_due<=1;build_active<=0;
        end else begin
            if(sample_tick)begin
                // A fixed 1024 audio samples gives 46.875 refresh grants/s.
                // Tiny scores must not wrap generation at fabric-clock speed.
                if(&refresh_counter)begin refresh_counter<=0;refresh_due<=1;end
                else refresh_counter<=refresh_counter+10'd1;
            end
            if(render_state==R_CLEAR && clear_done)begin
                render_state<=R_WAIT;build_event<=0;
            end
            if(scan_begin && render_state==R_WAIT && !build_active && refresh_due &&
                (phase==COUNT || phase==RUN || phase==PAUSE || phase==FINISHED))begin
                build_active<=1;refresh_due<=0;grid_tick<=scan_tick[25:0];grid_remainder<=scan_remainder[29:0];
                grid_samples<=timeline_samples+{31'd0,(phase==RUN && time_advance)};grid_count<=event_count;
            end
            if(render_accept)begin
                render_lane<=pipe_lane;render_end<=pipe_end;render_long<=long_note;endpoint<=0;
                head_visible<=pipe_start>grid_tick || (pipe_start==grid_tick && grid_remainder==0);
                if(!pipe_note || !pipe_unique || pipe_start>grid_tick+view_ticks+32'd1 || pipe_end<=grid_tick)
                    render_state<=R_DONE;
                else if(pipe_start<=grid_tick)begin
                    start_bin<=0;endpoint<=1;
                    multiply_bits<=pipe_end-grid_tick;render_state<=R_MUL;
                    if(pipe_end>grid_tick+view_ticks+32'd1)begin end_bin<=63;render_state<=R_PAINT;end
                end else begin
                    multiply_bits<=pipe_start-grid_tick;render_state<=R_MUL;
                end
            end
            if(render_state==R_MUL)begin
                render_state<=R_SUB;
            end
            if(render_state==R_SUB)begin
                quotient<=0;render_state<=R_DIV;
            end
            if(render_state==R_DIV)begin
                if(project_nonnegative && quotient!=63)begin quotient<=quotient+6'd1;end
                else if(!endpoint && project_nonnegative)render_state<=R_DONE;
                else if(endpoint)begin end_bin<=quotient;render_state<=R_PAINT;end
                else begin
                    start_bin<=quotient;endpoint<=1;
                    multiply_bits<=render_end-grid_tick;render_state<=R_MUL;
                    if(!render_long || render_end>grid_tick+view_ticks+32'd1)begin end_bin<=63;render_state<=R_PAINT;end
                end
            end
            if(render_state==R_PAINT && paint_done)render_state<=R_DONE;
            if(render_state==R_DONE && !copy_busy)begin
                if(build_event+10'd1>=grid_count)begin
                    front_bank<=~front_bank;generation<=generation==16'hffff ? 16'd1 : generation+16'd1;
                    front_samples<=grid_samples;render_state<=R_CLEAR;build_active<=0;
                end else begin build_event<=build_event+10'd1;render_state<=R_WAIT;end
            end
            if(start_new || stop_request)begin
                render_state<=R_CLEAR;generation<=0;front_samples<=0;
                build_active<=0;refresh_due<=1;refresh_counter<=0;
            end
        end
    end

    reg front_density,build_density;
    assign live_status={
        3'd0,front_density,last_grade,paused_ever,
        6'd0,total_notes,5'd0,points,
        6'd0,max_combo,6'd0,combo,wrong_count,6'd0,miss_count,6'd0,good_count,6'd0,perfect_count,
        timeline_samples,front_samples,generation,session,
        (phase==COUNT ? {6'd0,count_beats} : phase==INVALID ? {5'd0,invalid_reason} : 8'd0),5'd0,phase};
    reg [2:0] bstate;
    wire [15:0] bq;
    reg [5:0] bindex,paint_index,clear_index;
    reg [9:0] captured_front;
    reg [15:0] paint_bits;
    reg b_zero,copy_zero;
    wire [5:0] projected_bin=6'd63-paint_index;
    always @*begin
        paint_bits=0;
        if(head_visible && projected_bin==start_bin)paint_bits[render_lane]=1;
        if(render_long && projected_bin>=start_bin && projected_bin<=end_bin)paint_bits[8+render_lane]=1;
    end
    assign row_ready=bstate==0 && !capture;
    assign capture_ready=bstate==0 && !copy_busy;
    reg b_enable,b_write;
    reg [9:0] b_address;
    reg [15:0] b_data;
    always @*begin
        b_enable=0;b_write=0;b_address=0;b_data=0;
        case(bstate)
            0:begin
                if(capture && capture_ready)begin b_enable=1;b_address=front_base;end
                else if(row_valid && row_ready)begin b_enable=1;
                    b_address=(row_index[6] ? 10'd640 : front_base)+{4'd0,row_index[5:0]};end
                else if(copy_busy)begin b_enable=1;b_address=captured_front+{4'd0,bindex};end
                else if(render_state==R_CLEAR)begin b_enable=1;b_write=1;b_address=back_base+{4'd0,clear_index};end
                else if(render_state==R_PAINT)begin b_enable=1;b_address=back_base+{4'd0,paint_index};end
            end
            2:begin b_enable=1;b_write=1;b_address=10'd640+{4'd0,bindex};b_data=b_zero ? 16'd0 : bq;end
            3:begin b_enable=1;b_write=1;b_address=back_base+{4'd0,paint_index};b_data=bq|paint_bits;end
            default:begin end
        endcase
    end
    challenge_ram_u1 storage(.clk(clk_audio),.a_enable(a_enable),.a_write(a_write),.a_address(a_address),.a_data(a_data),.a_q(judge_q),
        .b_enable(b_enable),.b_write(b_write),.b_address(b_address),.b_data(b_data),.b_q(bq));
    always @(posedge clk_audio or negedge rst_n)begin
        if(!rst_n)begin
            bstate<=0;bindex<=0;paint_index<=0;clear_index<=0;captured_front<=0;b_zero<=0;copy_zero<=0;
            front_density<=0;build_density<=0;
            row_result_valid<=0;row_data<=0;capture_done<=0;copy_busy<=0;status<=0;clear_done<=0;paint_done<=0;
        end else begin
            row_result_valid<=0;capture_done<=0;clear_done<=0;paint_done<=0;
            case(bstate)
                0:begin
                    if(capture && capture_ready)begin
                        status<=live_status;copy_busy<=1;captured_front<=front_base;bindex<=0;
                        b_zero<=generation==0;copy_zero<=generation==0;bstate<=2;
                    end else if(row_valid && row_ready)begin
                        b_zero<=!row_index[6] && generation==0;bstate<=1;
                    end else if(copy_busy)begin b_zero<=copy_zero;bstate<=2;end
                    else if(render_state==R_CLEAR)begin
                        clear_index<=clear_index+6'd1;
                        if(clear_index==63)clear_done<=1;
                    end else if(render_state==R_PAINT)begin
                        bstate<=3;
                    end
                end
                1:begin row_data<=b_zero ? 16'd0 : bq;row_result_valid<=1;bstate<=0;end
                2:begin
                    bindex<=bindex+6'd1;bstate<=0;
                    if(bindex==63)begin copy_busy<=0;capture_done<=1;end
                end
                3:begin
                    paint_index<=paint_index+6'd1;bstate<=0;
                    if((bq[7:0]&paint_bits[7:0])!=0)build_density<=1;
                    if(paint_index==63)paint_done<=1;
                end
                default:bstate<=0;
            endcase
            if(render_state!=R_CLEAR)clear_index<=0;
            if(render_state!=R_PAINT)paint_index<=0;
            if(render_state==R_CLEAR && clear_index==0)build_density<=0;
            if(render_state==R_DONE && !copy_busy && build_event+10'd1>=grid_count)front_density<=build_density;
            if(start_new || stop_request)front_density<=0;
        end
    end
endmodule

// A single shared address per physical port is deliberate: a read address and
// a different write address in the same clock would infer extra memory ports.
module challenge_ram_u1(
    input wire clk,a_enable,a_write,
    input wire [9:0] a_address,
    input wire [15:0] a_data,
    output reg [15:0] a_q,
    input wire b_enable,b_write,
    input wire [9:0] b_address,
    input wire [15:0] b_data,
    output reg [15:0] b_q
);
    (* syn_ramstyle="block_ram" *) reg [15:0] memory[0:1023];
    // Gowin requires the RAM output read to be unconditional here. Consumers
    // qualify q with their registered transaction, so idle q is irrelevant.
    always @(posedge clk)begin
        if(a_enable && a_write)begin memory[a_address]<=a_data;a_q<=a_data;end
        else a_q<=memory[a_address];
    end
    always @(posedge clk)begin
        if(b_enable && b_write)begin memory[b_address]<=b_data;b_q<=b_data;end
        else b_q<=memory[b_address];
    end
endmodule


