`timescale 1ns/1ps
// Complete C UART + score/parameter/record services. External A/B consumers are explicit.
module c_service_core_u1 #(
    parameter integer CLK_HZ=76800000,
    parameter integer BAUD=921600,
    parameter integer SAMPLE_RATE_HZ=48000,
    parameter integer FW_MINOR=4,
    parameter integer ENABLE_ENGINE_STATUS=0,
    parameter integer ENABLE_UI_STATUS=0,ENABLE_LOCAL_SCORE=0,
    parameter integer ENABLE_PRESETS=0,ENABLE_CHALLENGE=0
)(
    input wire clk_audio,rst_n,sample_tick,
    input wire comm_rx_i,comm_tx_ready_n_i,
    output wire comm_tx_o,comm_rx_ready_n_o,link_up,
    input wire [7:0] keys_down,
    output wire [55:0] keymap,
    output wire [7:0] keymap_rev,
    output reg [31:0] frame_id,
    input wire [31:0] panel_state,
    input wire [31:0] engine_state,ui_state,
    input wire local_score_valid,
    output wire local_score_ready,
    input wire [7:0] local_score_cmd,
    input wire [31:0] local_score_arg,
    output wire local_score_result_valid,
    input wire local_score_result_ready,
    output wire [7:0] local_score_result_status,
    output wire uploaded_score_available,
    output wire communication_overflow,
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
    output wire scene_busy,challenge_locked,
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
    output wire guide_valid,
    output wire [31:0] score_state,position_tick,
    output wire playing,paused,
    output wire [1:0] score_selection,
    output wire service_fault
);
    // Parallel byte carries avoid a 32-bit ripple increment on frame tags.
    (* syn_keep = 1 *) wire [7:0] frame_add_0 = frame_id[7:0] + 8'd1;
    (* syn_keep = 1 *) wire [7:0] frame_add_1 = frame_id[15:8] + {7'd0,&frame_id[7:0]};
    (* syn_keep = 1 *) wire [7:0] frame_add_2 = frame_id[23:16] + {7'd0,&frame_id[15:0]};
    (* syn_keep = 1 *) wire [7:0] frame_add_3 = frame_id[31:24] + {7'd0,&frame_id[23:0]};
    wire [31:0] frame_add_one = {frame_add_3,frame_add_2,frame_add_1,frame_add_0};
    wire req_valid,req_ready,res_valid,res_ready;
    wire [6:0] req_type,res_type;
    wire [15:0] req_length;
    wire [95:0] req_head;
    wire [8:0] payload_address;
    wire [7:0] payload_data,res_status;
    wire [4:0] res_length;
    wire [127:0] res_head;
    wire packet_valid,packet_ready,record_read_enable,record_read_valid,score_loaded;
    wire [6:0] packet_type;
    wire [9:0] packet_length;
    wire [8:0] record_read_address;
    wire [7:0] record_read_data,record_state;
    wire [7:0] target_keys,beat_phase;
    wire [15:0] score_step;
    always @(posedge clk_audio or negedge rst_n)begin
        if(!rst_n)frame_id<=0;else if(sample_tick)frame_id<=frame_add_one;
    end
    cc_service_uart_u1 #(.CLK_HZ(CLK_HZ),.BAUD(BAUD),.ENABLE_PANEL(1),
        .FW_MINOR(FW_MINOR),.ENABLE_ENGINE_STATUS(ENABLE_ENGINE_STATUS),.ENABLE_UI_STATUS(ENABLE_UI_STATUS),.ENABLE_CHALLENGE(ENABLE_CHALLENGE)) endpoint(
        .clk_audio(clk_audio),.rst_n(rst_n),.sample_tick(sample_tick),
        .panel_state({panel_state[31:18],timbre[1:0],master_gain_q15}),
        .keymap(keymap),.keymap_rev(keymap_rev),.comm_rx_i(comm_rx_i),.comm_tx_ready_n_i(comm_tx_ready_n_i),
        .comm_tx_o(comm_tx_o),.comm_rx_ready_n_o(comm_rx_ready_n_o),.link_up(link_up),
        .rx_frames(),.tx_frames(),.replays(),.business_caps({9'd0,parameter_enabled[42],(ENABLE_CHALLENGE!=0),(ENABLE_PRESETS!=0),2'd0,1'b1,record_source_available}),
        .challenge_locked(challenge_locked),
        .supported_timbres(supported_timbres),.max_delay_samples(max_delay_samples),.score_loaded(score_loaded),.record_state(record_state),.score_state(score_state),
        .engine_state(engine_state),.ui_state(ui_state),.communication_overflow(communication_overflow),
        .business_valid(req_valid),.business_ready(req_ready),.business_type(req_type),.business_length(req_length),.business_head(req_head),
        .business_payload_address(payload_address),.business_payload_data(payload_data),
        .business_response_valid(res_valid),.business_response_ready(res_ready),.business_status(res_status),
        .business_response_type(res_type),.business_response_length(res_length),.business_response_head(res_head),
        .record_packet_valid(packet_valid),.record_packet_ready(packet_ready),.record_packet_type(packet_type),.record_packet_length(packet_length),
        .record_payload_read_enable(record_read_enable),.record_payload_address(record_read_address),
        .record_payload_valid(record_read_valid),.record_payload_data(record_read_data));
    c_business_u1 #(.SAMPLE_RATE_HZ(SAMPLE_RATE_HZ),.ENABLE_LOCAL_SCORE(ENABLE_LOCAL_SCORE),
        .ENABLE_PRESETS(ENABLE_PRESETS),.ENABLE_CHALLENGE(ENABLE_CHALLENGE)) business(
        .clk_audio(clk_audio),.rst_n(rst_n),.sample_tick(sample_tick),.frame_id(frame_id),
        .keymap(keymap),.keys_down(keys_down),.keymap_rev(keymap_rev),
        .local_score_valid(local_score_valid),.local_score_ready(local_score_ready),.local_score_cmd(local_score_cmd),.local_score_arg(local_score_arg),
        .local_score_result_valid(local_score_result_valid),.local_score_result_ready(local_score_result_ready),
        .local_score_result_status(local_score_result_status),.uploaded_score_available(uploaded_score_available),
        .request_valid(req_valid),.request_ready(req_ready),.request_type(req_type),.request_length(req_length),.request_head(req_head),
        .payload_address(payload_address),.payload_data(payload_data),.response_valid(res_valid),.response_ready(res_ready),
        .response_status(res_status),.response_type(res_type),.response_length(res_length),.response_head(res_head),
        .parameter_enabled(parameter_enabled),.supported_timbres(supported_timbres),.max_delay_samples(max_delay_samples),
        .local_valid(local_valid),.local_mask(local_mask),.local_timbre(local_timbre),.local_master(local_master),
        .local_depth(local_depth),.local_rate(local_rate),.local_brightness(local_brightness),.local_bend(local_bend),.local_display_mode(local_display_mode),
        .local_scene_valid(local_scene_valid),.local_scene_ready(local_scene_ready),.local_scene_id(local_scene_id),
        .scene_id(scene_id),.scene_status(scene_status),.config_revision(config_revision),.scene_busy(scene_busy),
        .challenge_locked(challenge_locked),.challenge_live_status(challenge_live_status),
        .challenge_row_valid(challenge_row_valid),.challenge_row_ready(challenge_row_ready),.challenge_row_index(challenge_row_index),
        .challenge_row_result_valid(challenge_row_result_valid),.challenge_row_data(challenge_row_data),
        .debounce_ms(debounce_ms),.display_mode(display_mode),.key_hold(key_hold),.pressure_floor(pressure_floor),.pressure_deadzone(pressure_deadzone),
        .master_gain_q15(master_gain_q15),.tempo_scale_q8(tempo_scale_q8),.timbre(timbre),.brightness(brightness),
        .bend_cents_q8(bend_cents_q8),.vibrato_depth_cents_q8(vibrato_depth_cents_q8),.vibrato_rate_millihz(vibrato_rate_millihz),
        .cfg_valid(cfg_valid),.cfg_ready(cfg_ready),.cfg_frame(cfg_frame),.fx_mode(fx_mode),.reverb_preset(reverb_preset),
        .wet_q15(wet_q15),.feedback_q15(feedback_q15),.delay_samples(delay_samples),
        .chorus_depth_q8(chorus_depth_q8),.chorus_rate_millihz(chorus_rate_millihz),
        .cfg_result_valid(cfg_result_valid),.cfg_result_frame(cfg_result_frame),.cfg_status(cfg_status),
        .record_source_available(record_source_available),.record_valid(record_valid),.record_sample(record_sample),.record_index(record_index),
        .capture_enable(capture_enable),.record_packet_valid(packet_valid),.record_packet_ready(packet_ready),.record_packet_type(packet_type),
        .record_packet_length(packet_length),.record_payload_read_enable(record_read_enable),.record_payload_address(record_read_address),
        .record_payload_valid(record_read_valid),.record_payload_data(record_read_data),.score_loaded(score_loaded),.record_state(record_state),
        .score_state(score_state),.guide_valid(guide_valid),.target_keys(target_keys),.beat_phase(beat_phase),.score_step(score_step),
        .position_tick(position_tick),.playing(playing),.paused(paused),.score_selection(score_selection),.service_fault(service_fault));
endmodule
