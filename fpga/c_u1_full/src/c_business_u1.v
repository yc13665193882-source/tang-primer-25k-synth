`timescale 1ns/1ps
// Real C service backend. Input frames have already passed CRC and SEQ replay checks.
module c_business_u1 #(
    parameter integer SAMPLE_RATE_HZ=48000,
    parameter integer ENABLE_LOCAL_SCORE=0,
    parameter integer ENABLE_PRESETS=0,ENABLE_CHALLENGE=0
)(
    input wire clk_audio,rst_n,sample_tick,
    input wire [31:0] frame_id,
    input wire [55:0] keymap,
    input wire [7:0] keys_down,keymap_rev,
    input wire local_score_valid,
    output wire local_score_ready,
    input wire [7:0] local_score_cmd,
    input wire [31:0] local_score_arg,
    output reg local_score_result_valid,
    input wire local_score_result_ready,
    output reg [7:0] local_score_result_status,
    input wire request_valid,
    output wire request_ready,
    input wire [6:0] request_type,
    input wire [15:0] request_length,
    input wire [95:0] request_head,
    output wire [8:0] payload_address,
    input wire [7:0] payload_data,
    output reg response_valid,
    input wire response_ready,
    output reg [7:0] response_status,
    output reg [6:0] response_type,
    output reg [4:0] response_length,
    output reg [127:0] response_head,
    input wire [63:0] parameter_enabled,
    input wire [15:0] supported_timbres,max_delay_samples,
    input wire local_valid,
    input wire [6:0] local_mask,
    input wire [3:0] local_timbre,
    input wire [15:0] local_master,local_depth,local_rate,
    input wire [7:0] local_brightness,
    input wire signed [17:0] local_bend,
    input wire [2:0] local_display_mode,
    input wire local_scene_valid,
    output wire local_scene_ready,
    input wire [2:0] local_scene_id,
    output wire [7:0] scene_id,scene_status,
    output wire [15:0] config_revision,
    output wire scene_busy,
    output wire challenge_locked,
    output wire [255:0] challenge_live_status,
    input wire challenge_row_valid,
    output wire challenge_row_ready,
    input wire [6:0] challenge_row_index,
    output wire challenge_row_result_valid,
    output wire [15:0] challenge_row_data,
    output wire [2:0] debounce_ms,display_mode,
    output wire key_hold,
    output wire [15:0] pressure_floor,pressure_deadzone,master_gain_q15,tempo_scale_q8,
    output wire [3:0] timbre,
    output wire [7:0] brightness,
    output wire signed [17:0] bend_cents_q8,
    output wire [15:0] vibrato_depth_cents_q8,vibrato_rate_millihz,
    output wire cfg_valid,
    input wire cfg_ready,
    output wire [31:0] cfg_frame,
    output wire [1:0] fx_mode,reverb_preset,
    output wire [15:0] wet_q15,feedback_q15,delay_samples,chorus_depth_q8,chorus_rate_millihz,
    input wire cfg_result_valid,
    input wire [31:0] cfg_result_frame,
    input wire [2:0] cfg_status,
    input wire record_source_available,record_valid,
    input wire signed [15:0] record_sample,
    input wire [31:0] record_index,
    output wire capture_enable,
    output wire record_packet_valid,
    input wire record_packet_ready,
    output wire [6:0] record_packet_type,
    output wire [9:0] record_packet_length,
    input wire record_payload_read_enable,
    input wire [8:0] record_payload_address,
    output wire record_payload_valid,
    output wire [7:0] record_payload_data,
    output wire score_loaded,
    output wire uploaded_score_available,
    output wire [7:0] record_state,
    output wire [31:0] score_state,
    output wire guide_valid,
    output wire [7:0] target_keys,beat_phase,
    output wire [15:0] score_step,
    output wire [31:0] position_tick,
    output wire playing,paused,
    output wire [1:0] score_selection,
    output wire service_fault
);
    reg [4:0] state;
    reg [6:0] kind;
    reg [15:0] length;
    reg [95:0] head;
    reg [8:0] index;
    reg [9:0] left;
    reg [31:0] pending_crc,active_crc;
    reg [1:0] store_command;
    reg [31:0] store_total_len,store_crc32;
    reg local_origin,prefer_local;
    wire local_eligible=ENABLE_LOCAL_SCORE!=0 && local_score_valid && !local_score_result_valid;
    // One consumer, round-robin arbitration. A held local result does not
    // block UART traffic, but prevents accepting a second local transaction.
    assign local_score_ready=ENABLE_LOCAL_SCORE!=0 && state==0 && !response_valid &&
        !local_score_result_valid && (!request_valid || prefer_local);
    assign request_ready=state==0 && !response_valid && !(local_eligible && prefer_local);
    assign payload_address=index;
    wire store_cmd_ready,store_chunk_ready,store_data_ready,store_result_valid,uploading,loaded;
    wire [7:0] store_status;
    wire [12:0] received,active_size;
    wire [9:0] events;
    wire [15:0] tempo,ppq,version,read_word,read_version;
    wire [5:0] name_length;
    wire [31:0] score_end;
    wire read_enable,read_valid;
    wire [11:0] read_address;
    score_store_u1 store(.clk_audio(clk_audio),.rst_n(rst_n),.sample_tick(sample_tick),
        .cmd_valid(state==2),.cmd_ready(store_cmd_ready),
        .cmd(store_command),.cmd_total_len(store_total_len),
        .cmd_crc32(store_crc32),.cmd_tempo(head[79:64]),
        .cmd_count(head[87:80]),.cmd_flags(head[95:88]),
        .chunk_valid(state==4),.chunk_ready(store_chunk_ready),.chunk_offset(head[31:0]),
        .chunk_length(left),.data_valid(state==7),.data_ready(store_data_ready),.data_byte(payload_data),
        .result_valid(store_result_valid),.result_ready(state==3 || state==15),.result_status(store_status),
        .uploading(uploading),.received_bytes(received),.active_valid(loaded),.active_size(active_size),
        .active_events(events),.active_tempo(tempo),.active_ppq(ppq),.active_version(version),
        .active_name_length(name_length),.active_end_tick(score_end),.read_enable(read_enable),
        .read_address(read_address),.read_valid(read_valid),.read_data(),.read_word_data(read_word),.read_version(read_version));
    wire player_cmd_ready,player_result_valid,player_fault;
    wire [7:0] player_status;
    wire [15:0] base_tempo;
    wire guide_running,guide_paused;
    wire [31:0] guide_tick;
    wire player_row_valid,player_row_ready,player_row_result_valid;
    wire [6:0] player_row_index;
    wire [15:0] player_row_data,challenge_generation;
    wire capture_valid,capture_ready,capture_done;
    wire [255:0] captured_challenge_status;
    score_player_u1 #(.SAMPLE_RATE_HZ(SAMPLE_RATE_HZ),.ENABLE_CHALLENGE(ENABLE_CHALLENGE)) player(
        .keys_down(keys_down),.keymap_revision(keymap_rev),
        .challenge_row_valid(player_row_valid),.challenge_row_ready(player_row_ready),.challenge_row_index(player_row_index),
        .challenge_row_result_valid(player_row_result_valid),.challenge_row_data(player_row_data),
        .challenge_capture(capture_valid),.challenge_capture_ready(capture_ready),.challenge_capture_done(capture_done),
        .challenge_generation(challenge_generation),.challenge_lock(challenge_locked),
        .challenge_status(captured_challenge_status),.challenge_live_status(challenge_live_status),
        .clk_audio(clk_audio),.rst_n(rst_n),.sample_tick(sample_tick),.keymap(keymap),
        .tempo_scale_q8(tempo_scale_q8),.uploaded_valid(loaded),.uploaded_events(events),
        .uploaded_tempo(tempo),.uploaded_ppq(ppq),.uploaded_version(version),
        .uploaded_name_length(name_length),.uploaded_end_tick(score_end),
        .read_enable(read_enable),.read_address(read_address),.read_valid(read_valid),.read_word(read_word),.read_version(read_version),
        .cmd_valid(state==10),.cmd_ready(player_cmd_ready),.cmd(kind==7'h42 ? 8'd0 : head[7:0]),
        .cmd_arg(kind==7'h42 ? 32'd2 : head[39:8]),.result_valid(player_result_valid),
        .result_ready(state==11),.result_status(player_status),.state_valid(guide_valid),.state_ready(1'b1),
        .target_keys(target_keys),.beat_phase(beat_phase),.score_step(score_step),.state_version(),
        .state_tick(guide_tick),.state_running(guide_running),.state_paused(guide_paused),.state_selection(),
        .position_tick(position_tick),.playing(playing),.paused(paused),.selection(score_selection),
        .base_tempo_bpm(base_tempo),.timing_fault(player_fault));
    assign score_loaded=score_selection!=2 || loaded;
    assign uploaded_score_available=loaded;
    assign score_state={score_step,beat_phase,target_keys};
    wire param_ready,param_response_valid,param_fault;
    wire [7:0] param_id,param_status;
    wire [31:0] param_value;
    remote_params_u1 #(.ENABLE_PRESETS(ENABLE_PRESETS),.ENABLE_CHALLENGE(ENABLE_CHALLENGE)) parameters(.clk_audio(clk_audio),.rst_n(rst_n),.sample_tick(sample_tick),.frame_id(frame_id),
        .local_scene_valid(local_scene_valid),.local_scene_ready(local_scene_ready),.local_scene_id(local_scene_id),
        .scene_id(scene_id),.scene_status(scene_status),.config_revision(config_revision),.scene_busy(scene_busy),
        .challenge_locked(ENABLE_CHALLENGE!=0 && challenge_locked),
        .enabled_mask(parameter_enabled),.supported_timbres(supported_timbres),.max_delay_samples(max_delay_samples),
        .base_tempo_bpm(base_tempo),.keys_down(keys_down),.keymap_rev(keymap_rev),
        .request_valid(state==8),.request_ready(param_ready),.request_write(kind==7'h23),
        .request_id(head[7:0]),.request_value(head[39:8]),.response_valid(param_response_valid),
        .response_ready(state==9),.response_id(param_id),.response_status(param_status),.response_value(param_value),
        .local_valid(local_valid),.local_mask(local_mask),.local_timbre(local_timbre),
        .local_master(local_master),.local_depth(local_depth),.local_rate(local_rate),
        .local_brightness(local_brightness),.local_bend(local_bend),.local_display_mode(local_display_mode),
        .debounce_ms(debounce_ms),.display_mode(display_mode),.key_hold(key_hold),.pressure_floor(pressure_floor),.pressure_deadzone(pressure_deadzone),
        .master_gain_q15(master_gain_q15),.tempo_scale_q8(tempo_scale_q8),.timbre(timbre),.brightness(brightness),
        .bend_cents_q8(bend_cents_q8),.vibrato_depth_cents_q8(vibrato_depth_cents_q8),.vibrato_rate_millihz(vibrato_rate_millihz),
        .cfg_valid(cfg_valid),.cfg_ready(cfg_ready),.cfg_frame(cfg_frame),.fx_mode(fx_mode),
        .reverb_preset(reverb_preset),.wet_q15(wet_q15),.feedback_q15(feedback_q15),.delay_samples(delay_samples),
        .chorus_depth_q8(chorus_depth_q8),.chorus_rate_millihz(chorus_rate_millihz),
        .cfg_result_valid(cfg_result_valid),.cfg_result_frame(cfg_result_frame),.cfg_status(cfg_status),.backend_fault(param_fault));
    wire recorder_ready,recorder_result_valid,record_fault;
    wire [7:0] recorder_status;
    wire [1:0] recorder_state;
    wire [31:0] produced,dropped,overflow_events;
    assign record_state={6'd0,recorder_state};
    record_packet_u1 recorder(.clk_audio(clk_audio),.rst_n(rst_n),.sample_tick(sample_tick),
        .source_available(record_source_available),.control_valid(state==12),.control_ready(recorder_ready),
        .control_cmd(head[1:0]),.result_valid(recorder_result_valid),.result_ready(state==13),
        .result_status(recorder_status),.capture_enable(capture_enable),.record_valid(record_valid),
        .record_sample(record_sample),.record_index(record_index),.record_state(recorder_state),
        .produced_samples(produced),.dropped_samples(dropped),.overflow_events(overflow_events),.source_fault(record_fault),
        .packet_valid(record_packet_valid),.packet_ready(record_packet_ready),.packet_type(record_packet_type),
        .packet_length(record_packet_length),.payload_read_enable(record_payload_read_enable),
        .payload_address(record_payload_address),.payload_valid(record_payload_valid),.payload_data(record_payload_data));
    assign service_fault=player_fault || param_fault || record_fault;
    wire [7:0] score_status=uploading ? 8'd1 : playing ? 8'd3 : score_loaded ? 8'd2 : 8'd0;
    wire [7:0] status_step=score_step>=255 ? 8'hff : score_step[7:0];
    wire [127:0] score_reply={48'd0,status_step,uploading ? pending_crc : active_crc,{19'd0,received},score_status};
    wire query_ready,query_result_valid,query_row_valid,query_row_ready;
    wire [7:0] query_status;
    wire [127:0] query_reply;
    wire [6:0] query_row_index;
    generate if(ENABLE_CHALLENGE!=0)begin: g_challenge_query
        // One read return in flight; fair arbitration never backpressures audio.
        reg row_busy,row_query,prefer_query;
        wire choose_query=query_row_valid && (!challenge_row_valid || prefer_query);
        assign player_row_valid=!row_busy && (query_row_valid || challenge_row_valid);
        assign player_row_index=choose_query ? query_row_index : challenge_row_index;
        assign query_row_ready=!row_busy && choose_query && player_row_ready;
        assign challenge_row_ready=!row_busy && !choose_query && player_row_ready;
        assign challenge_row_result_valid=player_row_result_valid && row_busy && !row_query;
        assign challenge_row_data=player_row_data;
        always @(posedge clk_audio or negedge rst_n)begin
            if(!rst_n)begin row_busy<=0;row_query<=0;prefer_query<=0;end
            else begin
                if(player_row_valid && player_row_ready)begin
                    row_busy<=1;row_query<=choose_query;prefer_query<=!choose_query;
                end
                if(player_row_result_valid)row_busy<=0;
            end
        end
        challenge_query_u1 query(.clk_audio(clk_audio),.rst_n(rst_n),
            .request_valid(state==16),.request_ready(query_ready),.request_length(length),.request_head(head[31:0]),
            .response_valid(query_result_valid),.response_ready(state==17),.response_status(query_status),.response_head(query_reply),
            .capture_valid(capture_valid),.capture_ready(capture_ready),.capture_done(capture_done),.captured_status(captured_challenge_status),
            .frame_id(frame_id),.keymap_revision(keymap_rev),.score_selection(score_selection),
            .score_version(score_selection==2 ? version : 16'd0),.tempo_bpm(base_tempo),.tempo_scale_q8(tempo_scale_q8),
            .ppq(score_selection==2 ? ppq : 16'd480),
            .row_valid(query_row_valid),.row_ready(query_row_ready),.row_index(query_row_index),
            .row_result_valid(player_row_result_valid && row_busy && row_query),.row_data(player_row_data));
    end else begin: g_no_challenge_query
        assign player_row_valid=0;assign player_row_index=0;assign capture_valid=0;
        assign challenge_row_ready=0;assign challenge_row_result_valid=0;assign challenge_row_data=0;
        assign query_ready=0;assign query_result_valid=0;assign query_status=4;assign query_reply=0;
        assign query_row_valid=0;assign query_row_index=0;assign query_row_ready=0;
    end endgenerate
    always @(posedge clk_audio or negedge rst_n)begin
        if(!rst_n)begin
            state<=0;kind<=0;length<=0;head<=0;index<=0;left<=0;pending_crc<=0;active_crc<=0;
            store_command<=0;store_total_len<=0;store_crc32<=0;
            response_valid<=0;response_status<=0;response_type<=0;response_length<=0;response_head<=0;
            local_origin<=0;prefer_local<=1;local_score_result_valid<=0;local_score_result_status<=0;
        end else begin
            if(response_valid && response_ready)response_valid<=0;
            if(local_score_result_valid && local_score_result_ready)local_score_result_valid<=0;
            case(state)
                0:if(local_score_valid && local_score_ready)begin
                    kind<=7'h43;length<=5;head<={56'd0,local_score_arg,local_score_cmd};state<=10;
                    local_origin<=1;prefer_local<=0;
                end else if(request_valid && request_ready)begin
                    local_origin<=0;prefer_local<=1;
                    kind<=request_type;length<=request_length;head<=request_head;state<=1;
                    // Normalize END's reversed fields before the store's validity
                    // comparisons; keep kind decode off the store address path.
                    store_command<=request_type==7'h40 ? 2'd0 : request_type==7'h42 ? 2'd1 : 2'd2;
                    store_total_len<=request_type==7'h42 ? request_head[63:32] : request_head[31:0];
                    store_crc32<=request_type==7'h42 ? request_head[31:0] : request_head[63:32];
                    response_type<=0;response_length<=0;response_head<=0;response_status<=0;
                end
                1:case(kind)
                    7'h40:if(ENABLE_CHALLENGE!=0 && challenge_locked)begin response_valid<=1;response_status<=6;state<=0;end
                        else if(length==12)state<=2;else begin response_valid<=1;response_status<=3;state<=0;end
                    7'h42:if(ENABLE_CHALLENGE!=0 && challenge_locked)begin response_valid<=1;response_status<=6;state<=0;end
                        else if(length==8)begin response_type<=7'h44;response_length<=10;state<=2;end
                        else begin response_valid<=1;response_status<=3;state<=0;end
                    7'h45:if(length==0)state<=2;else begin response_valid<=1;response_status<=3;state<=0;end
                    7'h41:if(length>=5 && length<=512)begin index<=4;left<=length[9:0]-10'd4;state<=4;end
                        else begin response_valid<=1;response_status<=3;state<=0;end
                    7'h23,7'h24:begin
                        response_type<=kind==7'h23 ? 7'h26 : 7'h25;response_length<=kind==7'h23 ? 4 : 6;
                        if((kind==7'h23 && length==5) || (kind==7'h24 && length==1))state<=8;
                        else begin response_valid<=1;response_status<=3;response_head<={80'd0,32'd0,8'd3,head[7:0]};state<=0;end
                    end
                    7'h43:if(length==5)begin response_type<=7'h44;response_length<=10;state<=10;end
                        else begin response_valid<=1;response_status<=3;state<=0;end
                    7'h46:if(ENABLE_CHALLENGE!=0)begin response_type<=7'h47;response_length<=16;state<=16;end
                        else begin response_valid<=1;response_status<=4;state<=0;end
                    7'h60:if(length==1 && head[7:0]<=3)begin response_type<=7'h61;response_length<=16;state<=12;end
                        else begin response_valid<=1;response_status<=3;state<=0;end
                    default:begin response_valid<=1;response_status<=4;state<=0;end
                endcase
                2:if(store_cmd_ready)state<=3;
                3:if(store_result_valid)begin
                    if(kind==7'h40 && store_status==0)pending_crc<=head[63:32];
                    if(kind==7'h42 && store_status==0)begin active_crc<=head[31:0];state<=10;end
                    else begin response_valid<=1;response_status<=store_status;
                        response_head<=kind==7'h42 && store_status!=0 ? {score_reply[127:8],8'd4} : score_reply;state<=0;end
                end
                4:if(store_chunk_ready)state<=15;
                15:if(store_result_valid)begin response_valid<=1;response_status<=store_status;state<=0;end
                    else if(store_data_ready)state<=5;
                5:state<=6;
                6:state<=7;
                7:if(store_data_ready)begin
                    left<=left-10'd1;index<=index+9'd1;
                    if(left==1)state<=3;else state<=5;
                end
                8:if(param_ready)state<=9;
                9:if(param_response_valid)begin
                    response_valid<=1;response_status<=param_status;
                    response_head<=kind==7'h24 ? {80'd0,param_value,param_status,param_id} : {96'd0,16'd0,param_status,param_id};state<=0;
                end
                10:if(player_cmd_ready)state<=11;
                16:if(query_ready)state<=17;
                17:if(query_result_valid)begin
                    response_valid<=1;response_status<=query_status;response_head<=query_reply;state<=0;
                end
                11:if(player_result_valid)begin
                    if(local_origin)local_score_result_status<=player_status;
                    else response_status<=player_status;
                    if(player_status==0)state<=14;
                    else begin
                        if(local_origin)local_score_result_valid<=1;
                        else begin response_valid<=1;response_head<=score_reply;end
                        state<=0;
                    end
                end
                14:if(guide_valid)begin
                    if(local_origin)local_score_result_valid<=1;
                    else begin response_valid<=1;response_head<=score_reply;end
                    state<=0;
                end
                12:if(recorder_ready)state<=13;
                13:if(recorder_result_valid)begin
                    response_valid<=1;response_status<=recorder_status;
                    response_head<={overflow_events,dropped,produced,16'd0,7'd0,record_fault,6'd0,recorder_state};state<=0;
                end
                default:state<=0;
            endcase
        end
    end
endmodule
