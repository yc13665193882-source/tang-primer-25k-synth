`timescale 1ns/1ps
// Complete U1 integration; A/B internals optimized with frozen port semantics.
module top_u1 #(
    parameter integer KEY_CLOCKS_PER_MS=76800,
    parameter integer PANEL_BUTTON_CYCLES=230400,
    parameter integer PANEL_ENCODER_CYCLES=3840,
    parameter integer PANEL_LONG_HOLD_TICKS=48000
)(
    input wire clk_in,
    input wire [7:0] key_i,
    input wire enc_a_i,enc_b_i,s1_i,s2_i,
    input wire comm_rx_i,comm_tx_ready_n_i,
    output wire comm_tx_o,comm_rx_ready_n_o,
    output wire i2s_bclk,i2s_lrck,i2s_din,
    output wire hub_r1,hub_g1,hub_b1,hub_r2,hub_g2,hub_b2,
    output wire [4:0] hub_row,
    output wire hub_clk,hub_lat,hub_oe_n
);
    wire clk_audio,pll_locked;
    wire audio_rst_n=pll_locked;
    reg [1:0] audio_reset_sync;
    always @(posedge clk_audio or negedge audio_rst_n)begin
        if(!audio_rst_n)audio_reset_sync<=0;else audio_reset_sync<={audio_reset_sync[0],1'b1};
    end
    wire audio_run_rst_n=audio_reset_sync[1];
    audio_clock_gen #(.CLK_AUDIO_SEL(2)) u_audio_clock_gen(.clk_in(clk_in),.rst_n(1'b1),.clk_audio(clk_audio),.pll_locked(pll_locked));
    wire sample_tick;
    wire [31:0] frame_id;
    wire [7:0] keys_down;
    wire key_hold;
    wire [7:0] audio_keys_down;
    key_hold_u1 u_key_hold(.clk_audio(clk_audio),.rst_n(audio_run_rst_n),
        .sample_tick(sample_tick),.key_hold(key_hold),.keys_down(keys_down),.audio_keys_down(audio_keys_down));
    wire [55:0] keymap;
    wire [2:0] debounce_ms,display_mode;
    wire [3:0] timbre;
    wire [15:0] master_gain_q15,pressure_floor,pressure_deadzone;
    wire [7:0] brightness;
    wire signed [17:0] bend_target;
    wire [15:0] depth_target,rate_target;
    wire local_valid,menu_active,encoder_fault;
    wire [6:0] local_mask;
    wire [1:0] menu_field,panel_mode,score_selection;
    wire score_playing,score_paused,uploaded_score_available;
    wire local_score_valid,local_score_ready,local_score_result_valid,local_score_result_ready,local_score_busy;
    wire [7:0] local_score_cmd,local_score_result_status,last_score_status;
    wire [31:0] local_score_arg;
    wire [3:0] local_timbre;
    wire [15:0] local_master,local_depth;
    wire signed [17:0] local_bend;
    wire [7:0] local_brightness;
    wire [2:0] local_mode;
    wire local_scene_valid,local_scene_ready,scene_busy,challenge_locked;
    wire [2:0] local_scene_id;
    wire [7:0] scene_id,scene_status;
    wire [15:0] config_revision;
    wire [255:0] challenge_live_status;
    wire challenge_row_valid,challenge_row_ready,challenge_row_result_valid;
    wire [6:0] challenge_row_index;
    wire [15:0] challenge_row_data;
    keys_runtime_u1 #(.CLOCKS_PER_MS(KEY_CLOCKS_PER_MS)) u_keys(
        .clk_audio(clk_audio),.rst_n(audio_run_rst_n),.key_i(key_i),.debounce_ms(debounce_ms),.keys_down(keys_down));
    panel_performance_remote_u1 #(.BUTTON_CYCLES(PANEL_BUTTON_CYCLES),.ENCODER_CYCLES(PANEL_ENCODER_CYCLES),
        .LONG_HOLD_TICKS(PANEL_LONG_HOLD_TICKS),.ENABLE_PRACTICE(1),.ENABLE_PRESETS(1)) u_panel(
        .clk_audio(clk_audio),.rst_n(audio_run_rst_n),.sample_tick(sample_tick),.enc_a_i(enc_a_i),.enc_b_i(enc_b_i),.s1_i(s1_i),.s2_i(s2_i),
        .score_selection(score_selection),.score_playing(score_playing),.score_paused(score_paused),
        .local_score_valid(local_score_valid),.local_score_ready(local_score_ready),.local_score_cmd(local_score_cmd),.local_score_arg(local_score_arg),
        .local_score_result_valid(local_score_result_valid),.local_score_result_ready(local_score_result_ready),.local_score_result_status(local_score_result_status),
        .local_score_busy(local_score_busy),.last_score_status(last_score_status),.panel_mode(panel_mode),
        .applied_timbre(timbre),.applied_master(master_gain_q15),.applied_depth(depth_target),.applied_bend(bend_target),
        .applied_scene_id(scene_id),.local_scene_valid(local_scene_valid),.local_scene_ready(local_scene_ready),.local_scene_id(local_scene_id),
        .applied_brightness(brightness),.applied_mode(display_mode),.local_valid(local_valid),.local_mask(local_mask),
        .local_timbre(local_timbre),.local_master(local_master),.local_depth(local_depth),.local_bend(local_bend),
        .local_brightness(local_brightness),.local_mode(local_mode),.menu_active(menu_active),.menu_field(menu_field),.encoder_fault(encoder_fault));
    wire note_valid,note_ready,note_on,event_fault;
    wire [1:0] note_source;
    wire [15:0] note_id;
    wire [6:0] note_pitch,note_velocity;
    wire [3:0] note_timbre,panic_source_mask;
    wire [31:0] note_frame;
    key_events_u1 u_notes(.clk_audio(clk_audio),.rst_n(audio_run_rst_n),.sample_tick(sample_tick),.frame_id(frame_id),
        .keys_down(audio_keys_down),.keymap(keymap),.timbre(timbre),.note_valid(note_valid),.note_ready(note_ready),.note_on(note_on),
        .note_source(note_source),.note_id(note_id),.note_pitch(note_pitch),.note_velocity(note_velocity),.note_timbre(note_timbre),
        .note_frame(note_frame),.panic_source_mask(panic_source_mask),.event_fault(event_fault));
    wire ctrl_valid,ctrl_ready;
    wire [31:0] ctrl_frame;
    wire signed [17:0] bend_cents_q8;
    wire [15:0] vibrato_depth_cents_q8,vibrato_rate_millihz;
    expression_control_u1 u_expression_control(.clk_audio(clk_audio),.rst_n(audio_run_rst_n),.sample_tick(sample_tick),.frame_id(frame_id),
        .bend_target(bend_target),.depth_target(depth_target),.rate_millihz(rate_target),.ctrl_valid(ctrl_valid),.ctrl_ready(ctrl_ready),
        .ctrl_frame(ctrl_frame),.bend_cents_q8(bend_cents_q8),.vibrato_depth_cents_q8(vibrato_depth_cents_q8),.vibrato_rate_millihz(vibrato_rate_millihz));
    wire synth_valid,synth_clip,synth_deadline,synth_event_fault;
    wire [31:0] synth_frame;
    wire signed [23:0] synth_l,synth_r;
    wire [7:0] voice_active_mask;
    wire [15:0] active_osc_count;
    synth_core_u1 u_synth(.clk_audio(clk_audio),.rst_n(audio_run_rst_n),.sample_tick(sample_tick),.frame_id(frame_id),
        .note_valid(note_valid),.note_ready(note_ready),.note_on(note_on),.note_source(note_source),.note_id(note_id),
        .note_pitch(note_pitch),.note_velocity(note_velocity),.note_timbre(note_timbre),.note_frame(note_frame),.panic_source_mask(panic_source_mask),
        .ctrl_valid(ctrl_valid),.ctrl_ready(ctrl_ready),.ctrl_frame(ctrl_frame),.bend_cents_q8(bend_cents_q8),
        .vibrato_depth_cents_q8(vibrato_depth_cents_q8),.vibrato_rate_millihz(vibrato_rate_millihz),
        .out_valid(synth_valid),.out_frame_id(synth_frame),.out_l(synth_l),.out_r(synth_r),.voice_active_mask(voice_active_mask),
        .active_osc_count(active_osc_count),.clip_pulse(synth_clip),.deadline_fault(synth_deadline),.event_fault(synth_event_fault));
    wire [11:0] adc_data,baseline;
    wire adc_valid,calibrated;
    wire [15:0] target_gain_q15,gain_q15;
    adc_sensor u_adc_sensor(.clk_audio(clk_audio),.rst_n(audio_run_rst_n),.adc_data(adc_data),.adc_valid(adc_valid));
    pressure_gain_u1 u_pressure_gain(.clk_audio(clk_audio),.rst_n(audio_run_rst_n),.adc_data(adc_data),.adc_valid(adc_valid),
        .sample_tick(sample_tick),.minimum_gain_q15(pressure_floor),.deadzone_codes(pressure_deadzone[11:0]),.master_gain_q15(master_gain_q15),
        .calibrated(calibrated),.baseline(baseline),.target_gain_q15(target_gain_q15),.gain_q15(gain_q15));
    reg [15:0] render_gain;
    always @(posedge clk_audio or negedge audio_run_rst_n)begin
        if(!audio_run_rst_n)render_gain<=2048;else if(sample_tick)render_gain<=gain_q15;
    end
    wire expression_valid,gain_fault;
    wire [31:0] expression_frame;
    wire signed [23:0] expression_l,expression_r;
    expression_stereo_u1 u_expression_audio(.clk_audio(clk_audio),.rst_n(audio_run_rst_n),.in_valid(synth_valid),.in_frame_id(synth_frame),
        .in_l(synth_l),.in_r(synth_r),.in_gain_q15(render_gain),.out_valid(expression_valid),.out_frame_id(expression_frame),
        .out_l(expression_l),.out_r(expression_r),.gain_fault(gain_fault));
    wire cfg_valid,cfg_ready,cfg_result_valid;
    wire [31:0] cfg_frame,cfg_result_frame;
    wire [2:0] cfg_status;
    wire [1:0] fx_mode,reverb_preset;
    wire [15:0] wet_q15,feedback_q15,delay_samples,chorus_depth_q8,chorus_rate_millihz;
    wire fx_valid,fx_clip,fx_deadline;
    wire [31:0] fx_frame;
    wire signed [23:0] fx_l,fx_r,sample_l,sample_r;
    audio_fx_u1 #(.PIPELINED(1),.ENHANCED_REVERB(1)) u_fx(.clk_audio(clk_audio),.rst_n(audio_run_rst_n),.sample_tick(sample_tick),.frame_id(frame_id),
        .in_valid(expression_valid),.in_frame_id(expression_frame),.in_l(expression_l),.in_r(expression_r),
        .cfg_valid(cfg_valid),.cfg_frame(cfg_frame),.fx_mode(fx_mode),.wet_q15(wet_q15),.feedback_q15(feedback_q15),
        .delay_samples(delay_samples),.chorus_depth_q8(chorus_depth_q8),.chorus_rate_millihz(chorus_rate_millihz),.reverb_preset(reverb_preset),
        .cfg_ready(cfg_ready),.cfg_result_valid(cfg_result_valid),.cfg_result_frame(cfg_result_frame),.cfg_status(cfg_status),
        .out_valid(fx_valid),.out_frame_id(fx_frame),.out_l(fx_l),.out_r(fx_r),.clip_pulse(fx_clip),.deadline_fault(fx_deadline));
    wire frame_fault;
    wire [31:0] frames_missed,frames_rejected;
    audio_commit_u1 u_commit(.clk_audio(clk_audio),.rst_n(audio_run_rst_n),.sample_tick(sample_tick),.frame_id(frame_id),
        .in_valid(fx_valid),.in_frame_id(fx_frame),.in_l(fx_l),.in_r(fx_r),.sample_l(sample_l),.sample_r(sample_r),
        .frame_fault(frame_fault),.frames_missed(frames_missed),.frames_rejected(frames_rejected));
    i2s_tx_u1 #(.CLK_AUDIO_SEL(2)) u_i2s(.clk_audio(clk_audio),.rst_n(audio_run_rst_n),.sample_l(sample_l),.sample_r(sample_r),
        .i2s_bclk(i2s_bclk),.i2s_lrck(i2s_lrck),.i2s_din(i2s_din),.sample_tick(sample_tick));
    wire capture_enable,record_valid,record_clip,record_fault;
    wire signed [15:0] record_sample;
    wire [31:0] record_index;
    record_downsample_u1 u_record(.clk_audio(clk_audio),.rst_n(audio_run_rst_n),.sample_tick(sample_tick),.frame_id(frame_id),
        .sample_l(sample_l),.sample_r(sample_r),.capture_enable(capture_enable),.record_valid(record_valid),.record_sample(record_sample),
        .record_index(record_index),.clip_pulse(record_clip),.filter_fault(record_fault));
    wire link_up,service_fault,guide_valid,communication_overflow;
    wire [31:0] score_state,position_tick;
    reg clip_seen;
    always @(posedge clk_audio or negedge audio_run_rst_n)begin
        if(!audio_run_rst_n)clip_seen<=0;else if(synth_clip || fx_clip || record_clip)clip_seen<=1;
    end
    wire audio_fault=frame_fault || synth_deadline || synth_event_fault || fx_deadline || gain_fault || record_fault || event_fault;
    wire [7:0] status_flags={1'b0,clip_seen,communication_overflow,(audio_fault || service_fault),link_up,capture_enable,score_playing,calibrated};
    wire [31:0] panel_state={6'd0,timbre[3:2],1'b0,1'b1,menu_active,encoder_fault,menu_field,timbre[1:0],master_gain_q15};
    wire [31:0] ui_state={13'd0,uploaded_score_available,1'b1,local_score_busy,last_score_status,
        score_paused,score_playing,score_selection,menu_field,panel_mode};
    c_service_core_u1 #(.FW_MINOR(8),.ENABLE_ENGINE_STATUS(1),.ENABLE_UI_STATUS(1),.ENABLE_LOCAL_SCORE(1),
        .ENABLE_PRESETS(1),.ENABLE_CHALLENGE(1)) u_services(
        .clk_audio(clk_audio),.rst_n(audio_run_rst_n),.sample_tick(sample_tick),.comm_rx_i(comm_rx_i),.comm_tx_ready_n_i(comm_tx_ready_n_i),
        .comm_tx_o(comm_tx_o),.comm_rx_ready_n_o(comm_rx_ready_n_o),.link_up(link_up),.keys_down(keys_down),.keymap(keymap),.keymap_rev(),
        .frame_id(frame_id),.panel_state(panel_state),.ui_state(ui_state),
        .local_score_valid(local_score_valid),.local_score_ready(local_score_ready),.local_score_cmd(local_score_cmd),.local_score_arg(local_score_arg),
        .local_score_result_valid(local_score_result_valid),.local_score_result_ready(local_score_result_ready),.local_score_result_status(local_score_result_status),
        .uploaded_score_available(uploaded_score_available),.engine_state({status_flags,active_osc_count,voice_active_mask}),.communication_overflow(communication_overflow),
        .parameter_enabled(64'h000007ff0007307e),.supported_timbres(16'h007f),.max_delay_samples(16'd4095),
        .local_valid(local_valid),.local_mask(local_mask),.local_timbre(local_timbre),.local_master(local_master),.local_depth(local_depth),
        .local_rate(16'd5000),.local_brightness(local_brightness),.local_bend(local_bend),.local_display_mode(local_mode),
        .local_scene_valid(local_scene_valid),.local_scene_ready(local_scene_ready),.local_scene_id(local_scene_id),
        .scene_id(scene_id),.scene_status(scene_status),.config_revision(config_revision),.scene_busy(scene_busy),
        .challenge_locked(challenge_locked),.challenge_live_status(challenge_live_status),
        .challenge_row_valid(challenge_row_valid),.challenge_row_ready(challenge_row_ready),.challenge_row_index(challenge_row_index),
        .challenge_row_result_valid(challenge_row_result_valid),.challenge_row_data(challenge_row_data),
        .debounce_ms(debounce_ms),.display_mode(display_mode),.key_hold(key_hold),.pressure_floor(pressure_floor),.pressure_deadzone(pressure_deadzone),
        .master_gain_q15(master_gain_q15),.tempo_scale_q8(),.timbre(timbre),.brightness(brightness),.bend_cents_q8(bend_target),
        .vibrato_depth_cents_q8(depth_target),.vibrato_rate_millihz(rate_target),.cfg_valid(cfg_valid),.cfg_ready(cfg_ready),.cfg_frame(cfg_frame),
        .fx_mode(fx_mode),.reverb_preset(reverb_preset),.wet_q15(wet_q15),.feedback_q15(feedback_q15),.delay_samples(delay_samples),
        .chorus_depth_q8(chorus_depth_q8),.chorus_rate_millihz(chorus_rate_millihz),.cfg_result_valid(cfg_result_valid),.cfg_result_frame(cfg_result_frame),.cfg_status(cfg_status),
        .record_source_available(1'b1),.record_valid(record_valid),.record_sample(record_sample),.record_index(record_index),.capture_enable(capture_enable),
        .guide_valid(guide_valid),.score_state(score_state),.position_tick(position_tick),.playing(score_playing),.paused(score_paused),.score_selection(score_selection),.service_fault(service_fault));
    wire screen_valid,screen_ready;
    wire [144:0] screen_state;
    display_snapshot_u1 #(.ENABLE_UI_STATE(1)) u_display_state(.clk_audio(clk_audio),.rst_n(audio_run_rst_n),.capture_valid(guide_valid),
        .current_ui_state(ui_state),.ui_state(screen_state[144:113]),.current_keys_down(keys_down),.current_target_keys(score_state[7:0]),.current_beat_phase(score_state[15:8]),.current_score_step(score_state[31:16]),
        // D edits preview the actual applied view immediately. Other settings
        // retain the menu; practice still prioritizes the target-key guide.
        .current_display_mode(menu_active && menu_field!=2'd1 ? 3'd4 : panel_mode==2 ? 3'd0 : display_mode),.current_timbre(timbre),.current_gain_q15(gain_q15),
        .current_bend_cents_q8(bend_cents_q8),.current_vibrato_depth_cents_q8(vibrato_depth_cents_q8),.current_brightness(brightness),
        .current_status_flags(status_flags),.score_running(score_playing),.state_valid(screen_valid),.state_ready(screen_ready),
        .keys_down(screen_state[112:105]),.target_keys(screen_state[104:97]),.beat_phase(screen_state[96:89]),.score_step(screen_state[88:73]),
        .display_mode(screen_state[72:70]),.timbre(screen_state[69:66]),.gain_q15(screen_state[65:50]),.bend_cents_q8(screen_state[49:32]),
        .vibrato_depth_cents_q8(screen_state[31:16]),.brightness(screen_state[15:8]),.status_flags(screen_state[7:0]));
    visual_core_u1 #(.ENABLE_UI_STATE(1),.ENABLE_PRESETS(1),.ENABLE_CHALLENGE(1)) u_visual(.clk_audio(clk_audio),.rst_n(audio_run_rst_n),.sample_tick(sample_tick),.frame_id(frame_id),.sample_l(sample_l),.sample_r(sample_r),
        .scene_id(scene_id),.scene_busy(scene_busy),.scene_status(scene_status),
        .challenge_active(challenge_live_status[7:0]!=0),.challenge_status(challenge_live_status),
        .challenge_row_valid(challenge_row_valid),.challenge_row_ready(challenge_row_ready),.challenge_row_index(challenge_row_index),
        .challenge_row_result_valid(challenge_row_result_valid),.challenge_row_data(challenge_row_data),
        .state_valid(screen_valid),.state_ready(screen_ready),.ui_state(screen_state[144:113]),.keys_down(screen_state[112:105]),.target_keys(screen_state[104:97]),.beat_phase(screen_state[96:89]),
        .score_step(screen_state[88:73]),.display_mode(screen_state[72:70]),.timbre(screen_state[69:66]),.gain_q15(screen_state[65:50]),
        .bend_cents_q8(screen_state[49:32]),.vibrato_depth_cents_q8(screen_state[31:16]),.brightness(screen_state[15:8]),.status_flags(screen_state[7:0]),
        .hub_r1(hub_r1),.hub_g1(hub_g1),.hub_b1(hub_b1),.hub_r2(hub_r2),.hub_g2(hub_g2),.hub_b2(hub_b2),
        .hub_row(hub_row),.hub_clk(hub_clk),.hub_lat(hub_lat),.hub_oe_n(hub_oe_n));
endmodule
