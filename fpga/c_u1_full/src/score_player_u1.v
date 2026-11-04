`timescale 1ns/1ps
// Built-in + uploaded FSC1 guide. The uploaded scan uses <=1537 word reads/frame.
module score_player_u1 #(
    parameter integer SAMPLE_RATE_HZ=48000,
    parameter integer ENABLE_CHALLENGE=0
)(
    input wire clk_audio,rst_n,sample_tick,
    input wire [55:0] keymap,
    input wire [15:0] tempo_scale_q8,
    input wire uploaded_valid,
    input wire [9:0] uploaded_events,
    input wire [15:0] uploaded_tempo,uploaded_ppq,uploaded_version,
    input wire [5:0] uploaded_name_length,
    input wire [31:0] uploaded_end_tick,
    output wire read_enable,
    output wire [11:0] read_address,
    input wire read_valid,
    input wire [15:0] read_word,read_version,
    input wire cmd_valid,
    output wire cmd_ready,
    input wire [7:0] cmd,
    input wire [31:0] cmd_arg,
    output reg result_valid,
    input wire result_ready,
    output reg [7:0] result_status,
    output reg state_valid,
    input wire state_ready,
    output reg [7:0] target_keys,beat_phase,
    output reg [15:0] score_step,state_version,
    output reg [31:0] state_tick,
    output reg state_running,state_paused,
    output reg [1:0] state_selection,
    output reg [31:0] position_tick,
    output reg playing,paused,
    output reg [1:0] selection,
    output wire [15:0] base_tempo_bpm,
    output reg timing_fault,
    input wire [7:0] keys_down,keymap_revision,
    input wire challenge_row_valid,
    input wire [6:0] challenge_row_index,
    output wire challenge_row_ready,challenge_row_result_valid,
    output wire [15:0] challenge_row_data,
    input wire challenge_capture,
    output wire challenge_capture_ready,challenge_capture_done,
    output wire [15:0] challenge_generation,
    output wire challenge_lock,
    output wire [255:0] challenge_status,challenge_live_status
);
    localparam [31:0] DENOMINATOR=SAMPLE_RATE_HZ*60*256;
    wire [15:0] ppq=selection==2 ? uploaded_ppq : 16'd480;
    assign base_tempo_bpm=selection==2 ? uploaded_tempo : 16'd120;
    wire [4:0] builtin_count;
    wire [31:0] builtin_end;
    wire [63:0] builtin_data;
    reg [4:0] builtin_index;
    score_builtin_logic_u1 builtins(.clk_audio(clk_audio),.selected_score(selection==1),
        .event_index(builtin_index),.event_data(builtin_data),
        .event_count(builtin_count),.end_tick(builtin_end));
    wire [9:0] event_count=selection==2 ? uploaded_events : {5'd0,builtin_count};
    // <=512 FSC1 start deltas of u16 plus one u16 duration fit in 26 bits.
    // External state words retain their original zero-extended u32 format.
    wire [25:0] end_tick=selection==2 ? uploaded_end_tick[25:0] : builtin_end[25:0];
    // Serial constant-time setting calculation, 20 clocks, no DSP resources.
    reg [47:0] math_settings;
    reg [1:0] math_state;
    reg [3:0] math_bits;
    reg [26:0] multiplicand,accumulator,tick_increment;
    reg [24:0] beat_increment;
    reg [9:0] multiplier;
    reg [9:0] saved_ppq;
    reg math_ready,math_ok;
    wire [26:0] sum_product=accumulator+(multiplier[0] ? multiplicand : 27'd0);
    always @(posedge clk_audio or negedge rst_n)begin
        if(!rst_n)begin
            math_settings<=0;math_state<=0;math_bits<=0;multiplicand<=0;accumulator<=0;
            multiplier<=0;saved_ppq<=0;tick_increment<=0;beat_increment<=0;math_ready<=0;math_ok<=0;
        end else if(math_settings!={base_tempo_bpm,ppq,tempo_scale_q8})begin
            math_settings<={base_tempo_bpm,ppq,tempo_scale_q8};math_ready<=0;math_state<=1;
            math_bits<=10;multiplicand<={11'd0,base_tempo_bpm};accumulator<=0;
            multiplier<=tempo_scale_q8[9:0];saved_ppq<=ppq[9:0];
        end else if(math_state!=0)begin
            accumulator<=sum_product;multiplicand<=multiplicand<<1;multiplier<=multiplier>>1;
            math_bits<=math_bits-4'd1;
            if(math_bits==1)begin
                if(math_state==1)begin
                    beat_increment<=sum_product<<8;
                    math_ok<=sum_product>=5120 && sum_product<=76800 &&
                        ppq>=24 && ppq<=960 && tempo_scale_q8>=128 && tempo_scale_q8<=512;
                    multiplicand<=sum_product;accumulator<=0;multiplier<=saved_ppq[9:0];
                    math_bits<=10;math_state<=2;
                end else begin tick_increment<=sum_product;math_state<=0;math_ready<=1;end
            end
        end
    end
    reg pending;
    reg [7:0] pending_cmd;
    reg [31:0] pending_arg;
    reg [29:0] tick_remainder,beat_remainder;
    reg [7:0] phase;
    reg [15:0] observed_version;
    reg challenge_wait,challenge_start,challenge_resume,challenge_pause,challenge_stop;
    wire challenge_prepared,challenge_result_valid,challenge_run,challenge_finish;
    wire [7:0] challenge_result_status;
    wire [2:0] challenge_phase;
    assign cmd_ready=!pending && !result_valid && !challenge_wait;
    reg next_playing,next_paused;
    reg [1:0] next_selection;
    reg [25:0] next_position;
    reg [29:0] next_tick_remainder,next_beat_remainder;
    reg [7:0] next_phase,command_status;
    wire [29:0] tick_sum=tick_remainder+{3'd0,tick_increment};
    wire [29:0] beat_sum=beat_remainder+{5'd0,beat_increment};
    wire [30:0] tick_reduced={1'b0,tick_sum}-{1'b0,DENOMINATOR[29:0]};
    wire [30:0] beat_reduced={1'b0,beat_sum}-{1'b0,DENOMINATOR[29:0]};
    wire tick_wrap=!tick_reduced[30],beat_wrap=!beat_reduced[30];
    wire [25:0] position_advanced=position_tick[25:0]+26'd1;
    // Evaluate both end comparisons in parallel with the tick accumulator.
    // Avoid tick carry -> position increment -> 32-bit compare -> playing.
    (* syn_keep=1 *) wire end_without_step=position_tick[25:0]>=end_tick;
    (* syn_keep=1 *) wire end_after_step=position_advanced>=end_tick;
    always @*begin
        next_playing=playing;next_paused=paused;next_selection=selection;
        next_position=position_tick[25:0];next_tick_remainder=tick_remainder;
        next_beat_remainder=beat_remainder;next_phase=phase;command_status=0;
        if(pending)case(pending_cmd)
            0:if(pending_arg>2)command_status=3;
              else if(ENABLE_CHALLENGE!=0 && challenge_lock)command_status=6;
              else if(pending_arg==2 && !uploaded_valid)command_status=5;
              else begin next_selection=pending_arg[1:0];next_playing=0;next_paused=0;
                next_position=0;next_tick_remainder=0;next_beat_remainder=0;next_phase=0;end
            1:if(pending_arg!=0)command_status=3;
              // A valid scale for the previous score can be out of range for
              // the newly selected BPM. Report that before claiming playback
              // started; otherwise playing stays true on a frozen timeline.
              else if(!math_ready)command_status=6;
              else if(!math_ok)command_status=3;
              // Challenge START waits for exact-window preparation inside
              // CHECK, then acknowledges the completed preflight once.
              else begin next_playing=ENABLE_CHALLENGE!=0 ? 1'b0 : event_count!=0 && end_tick!=0;next_paused=0;
                if(!paused)begin next_position=0;next_tick_remainder=0;next_beat_remainder=0;next_phase=0;end end
            2:if(pending_arg!=0)command_status=3;
              else if(playing || (ENABLE_CHALLENGE!=0 && challenge_phase==2))begin next_playing=0;next_paused=1;end
            3:if(pending_arg!=0)command_status=3;
              else begin next_playing=0;next_paused=0;next_position=0;
                next_tick_remainder=0;next_beat_remainder=0;next_phase=0;end
            default:command_status=4;
        endcase
        else if(playing && math_ready && math_ok)begin
            if(tick_wrap)begin next_position=position_advanced;
                next_tick_remainder=tick_reduced[29:0];end
            else next_tick_remainder=tick_sum;
            if(beat_wrap)begin next_phase=phase+8'd1;
                next_beat_remainder=beat_reduced[29:0];end
            else next_beat_remainder=beat_sum;
            if(ENABLE_CHALLENGE!=0 ? challenge_finish :
                (tick_wrap ? end_after_step : end_without_step))begin next_playing=0;next_paused=0;end
        end
        else if(ENABLE_CHALLENGE!=0 && challenge_run && !paused)next_playing=1;
    end
    reg [2:0] scan_state;
    reg [55:0] scan_keymap;
    reg [25:0] scan_tick;
    reg [24:0] event_start;
    reg [15:0] scan_version,scan_step;
    reg [9:0] scan_count,event_number;
    reg [1:0] scan_selection;
    reg scan_running,scan_paused,odd_offset,odd_prefix;
    reg [7:0] scan_phase,scan_targets,pitch,velocity,carry_byte,duration_low;
    reg [1:0] word_phase;
    reg [10:0] words_issued,total_words;
    reg [11:0] scan_base;
    assign read_enable=scan_state==4 && words_issued<total_words;
    assign read_address=scan_base+{words_issued,1'b0};
    wire uploaded_word=scan_state==4 && read_valid && read_version==scan_version;
    wire process_event=scan_state==2 || (uploaded_word && !odd_prefix && word_phase==2);
    wire [24:0] this_start=scan_state==2 ? builtin_data[56:32] : event_start;
    wire [15:0] this_duration=scan_state==2 ? builtin_data[31:16] :
        odd_offset ? {read_word[7:0],duration_low} : read_word;
    wire [7:0] this_pitch=scan_state==2 ? builtin_data[7:0] : pitch;
    wire [7:0] this_velocity=scan_state==2 ? builtin_data[15:8] : velocity;
    wire [25:0] this_end={1'b0,this_start}+{10'd0,this_duration};
    generate if(ENABLE_CHALLENGE!=0)begin:g_challenge
        challenge_core_u1 #(.SAMPLE_RATE_HZ(SAMPLE_RATE_HZ)) core(
            .clk_audio(clk_audio),.rst_n(rst_n),.sample_tick(sample_tick),
            .time_advance(playing && math_ready && math_ok && !pending),
            .start_new(challenge_start),.resume_request(challenge_resume),.pause_request(challenge_pause),.stop_request(challenge_stop),
            .keys_down(keys_down),.keymap(keymap),.keymap_revision(keymap_revision),
            .tick_increment({5'd0,tick_increment}),.beat_increment({7'd0,beat_increment}),.settings_valid(math_ready && math_ok),
            .scan_begin(sample_tick),.scan_done(scan_state==3 && !sample_tick),.event_valid(process_event && !sample_tick),
            .scan_tick({6'd0,next_position}),.scan_remainder({2'd0,next_tick_remainder}),.score_end_tick({6'd0,end_tick}),.event_count(event_count),
            .event_id(event_number),.event_start({7'd0,this_start}),.event_duration(this_duration),.event_pitch(this_pitch),.event_velocity(this_velocity),
            .start_result_valid(challenge_result_valid),.start_result_status(challenge_result_status),.ready(challenge_prepared),
            .locked(challenge_lock),.run_request(challenge_run),.finish_request(challenge_finish),.phase(challenge_phase),
            .row_valid(challenge_row_valid),.row_index(challenge_row_index),.row_ready(challenge_row_ready),
            .row_result_valid(challenge_row_result_valid),.row_data(challenge_row_data),.capture(challenge_capture),
            .capture_ready(challenge_capture_ready),.capture_done(challenge_capture_done),.generation(challenge_generation),
            .status(challenge_status),.live_status(challenge_live_status));
    end else begin:g_no_challenge
        assign challenge_prepared=1'b1;assign challenge_result_valid=1'b0;assign challenge_result_status=0;
        assign challenge_run=1'b0;assign challenge_finish=1'b0;assign challenge_phase=0;assign challenge_lock=1'b0;
        assign challenge_row_ready=1'b0;assign challenge_row_result_valid=1'b0;assign challenge_row_data=0;
        assign challenge_capture_ready=1'b0;assign challenge_capture_done=1'b0;assign challenge_generation=0;
        assign challenge_status=0;assign challenge_live_status=0;
    end endgenerate
    // Split RAM duration -> end-time adder -> active interval compare.
    // Events still issue every three words; only the final scan drains one
    // extra clock (well inside the 1600-clock frame, including 512 events).
    reg eval_valid,eval_nonzero;
    reg [24:0] eval_start;
    reg [25:0] eval_end;
    reg [7:0] eval_pitch;
    reg [7:0] event_targets;
    integer k;
    always @*begin
        event_targets=0;
        if((scan_running || scan_paused) && eval_nonzero &&
           eval_start<=scan_tick && scan_tick<eval_end)
            for(k=0;k<8;k=k+1)if({1'b0,scan_keymap[7*k +: 7]}==eval_pitch)event_targets[k]=1;
    end
    always @(posedge clk_audio or negedge rst_n)begin
        if(!rst_n)begin
            pending<=0;pending_cmd<=0;pending_arg<=0;result_valid<=0;result_status<=0;
            selection<=0;playing<=0;paused<=0;position_tick<=0;tick_remainder<=0;beat_remainder<=0;phase<=0;
            observed_version<=0;scan_state<=0;scan_keymap<=0;scan_tick<=0;event_start<=0;
            scan_version<=0;scan_step<=0;scan_count<=0;event_number<=0;scan_selection<=0;
            scan_running<=0;scan_paused<=0;odd_offset<=0;odd_prefix<=0;scan_phase<=0;scan_targets<=0;
            pitch<=0;velocity<=0;carry_byte<=0;duration_low<=0;word_phase<=0;
            words_issued<=0;total_words<=0;scan_base<=0;builtin_index<=0;
            state_valid<=0;target_keys<=0;beat_phase<=0;score_step<=0;state_version<=0;
            state_tick<=0;state_running<=0;state_paused<=0;state_selection<=0;timing_fault<=0;
            eval_valid<=0;eval_nonzero<=0;eval_start<=0;eval_end<=0;eval_pitch<=0;
            challenge_wait<=0;challenge_start<=0;challenge_resume<=0;challenge_pause<=0;challenge_stop<=0;
        end else begin
            eval_valid<=0;
            challenge_start<=0;challenge_resume<=0;challenge_pause<=0;challenge_stop<=0;
            if(challenge_result_valid)begin
                challenge_wait<=0;result_valid<=1;result_status<=challenge_result_status;
            end
            if(result_valid && result_ready)result_valid<=0;
            if(state_valid && state_ready)state_valid<=0;
            if(cmd_valid && cmd_ready)begin pending<=1;pending_cmd<=cmd;pending_arg<=cmd_arg;end
            observed_version<=uploaded_version;
            if(selection==2 && uploaded_version!=observed_version)begin
                // A complete new score stops the old timeline. Do not mix bank versions.
                playing<=0;paused<=0;position_tick<=0;tick_remainder<=0;beat_remainder<=0;phase<=0;
                scan_state<=0;
                challenge_stop<=1;challenge_wait<=0;
            end else if(sample_tick)begin
                if(scan_state!=0)timing_fault<=1;
                if(playing && math_ready && !math_ok)timing_fault<=1;
                selection<=next_selection;playing<=next_playing;paused<=next_paused;
                position_tick<={6'd0,next_position};tick_remainder<=next_tick_remainder;
                beat_remainder<=next_beat_remainder;phase<=next_phase;
                if(pending)begin
                    pending<=0;result_valid<=1;result_status<=command_status;
                    if(ENABLE_CHALLENGE!=0 && command_status==0)case(pending_cmd)
                        0,3:challenge_stop<=1;
                        1:if(paused)challenge_resume<=1;
                          else begin challenge_start<=1;challenge_wait<=1;result_valid<=0;end
                        2:challenge_pause<=1;
                        default:begin end
                    endcase
                end
                // Challenge rational windows settle in the three clocks after
                // the frame capture. One launch stage keeps the earliest
                // built-in event behind that boundary without another read.
                scan_state<=ENABLE_CHALLENGE!=0 ? 3'd6 : next_selection==2 ? (uploaded_events==0 ? 3'd3 : 3'd4) : 3'd1;
                scan_selection<=next_selection;scan_count<=next_selection==2 ? uploaded_events : 10'd0;
                scan_keymap<=keymap;scan_tick<=next_position;scan_phase<=next_phase;
                scan_running<=next_playing;scan_paused<=next_paused;scan_version<=uploaded_version;
                scan_step<=0;scan_targets<=0;event_number<=0;event_start<=0;builtin_index<=0;
                odd_offset<=uploaded_name_length[0];odd_prefix<=uploaded_name_length[0];word_phase<=0;
                scan_base<=({6'd0,uploaded_name_length}+12'd14)&12'hffe;
                words_issued<=0;total_words<=({1'b0,uploaded_events}<<1)+{1'b0,uploaded_events}+{10'd0,uploaded_name_length[0]};
            end else begin
                if(eval_valid)scan_targets<=scan_targets|event_targets;
                if(scan_state==6)scan_state<=scan_selection==2 ? (scan_count==0 ? 3'd3 : 3'd4) : 3'd1;
                if(read_enable)words_issued<=words_issued+11'd1;
                if(scan_state==1)begin scan_count<={5'd0,builtin_count};scan_state<=2;end
                if(uploaded_word)begin
                    if(odd_prefix)begin carry_byte<=read_word[15:8];odd_prefix<=0;end
                    else begin
                        word_phase<=word_phase==2 ? 2'd0 : word_phase+2'd1;
                        case(word_phase)
                            0:begin
                                event_start<=event_start+(odd_offset ? {9'd0,read_word[7:0],carry_byte} : {9'd0,read_word});
                                if(odd_offset)pitch<=read_word[15:8];
                            end
                            1:if(odd_offset)begin velocity<=read_word[7:0];duration_low<=read_word[15:8];end
                              else begin pitch<=read_word[7:0];velocity<=read_word[15:8];end
                            2:carry_byte<=read_word[15:8];
                            default:begin end
                        endcase
                    end
                end
                if(process_event)begin
                    eval_valid<=1;eval_nonzero<=this_velocity!=0 && this_duration!=0;
                    eval_start<=this_start;eval_end<=this_end;eval_pitch<=this_pitch;
                    if(this_start<=scan_tick && (scan_running || scan_paused || scan_tick!=0))scan_step<={6'd0,event_number}+16'd1;
                    event_number<=event_number+10'd1;
                    if(event_number+10'd1==scan_count)scan_state<=5;
                    else if(scan_state==2)begin builtin_index<=builtin_index+5'd1;scan_state<=1;end
                end
                if(scan_state==5)scan_state<=3;
                if(scan_state==3)begin
                    if(!state_valid || state_ready)begin
                        state_valid<=1;target_keys<=scan_targets;beat_phase<=scan_phase;score_step<=scan_step;
                        state_tick<={6'd0,scan_tick};state_version<=scan_version;state_running<=scan_running;
                        state_paused<=scan_paused;state_selection<=scan_selection;
                    end
                    scan_state<=0;
                end
            end
        end
    end
endmodule


