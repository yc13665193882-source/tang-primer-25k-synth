`timescale 1ns/1ps
// Central applied parameters. enabled_mask must describe consumers actually wired by C.
module remote_params_u1 #(
    parameter integer ENABLE_PRESETS=0,
    parameter integer ENABLE_CHALLENGE=0
)(
    input wire clk_audio,rst_n,sample_tick,
    input wire [31:0] frame_id,
    input wire [63:0] enabled_mask,
    input wire [15:0] supported_timbres,max_delay_samples,base_tempo_bpm,
    input wire [7:0] keys_down,keymap_rev,
    input wire request_valid,
    output wire request_ready,
    input wire request_write,
    input wire [7:0] request_id,
    input wire [31:0] request_value,
    output reg response_valid,
    input wire response_ready,
    output reg [7:0] response_id,response_status,
    output reg [31:0] response_value,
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
    input wire challenge_locked,
    output reg [7:0] scene_id,scene_status,
    output reg [15:0] config_revision,
    output wire scene_busy,
    output reg [2:0] debounce_ms,display_mode,
    output reg key_hold,
    output reg [15:0] pressure_floor,pressure_deadzone,master_gain_q15,tempo_scale_q8,
    output reg [3:0] timbre,
    output reg [7:0] brightness,
    output reg signed [17:0] bend_cents_q8,
    output reg [15:0] vibrato_depth_cents_q8,vibrato_rate_millihz,
    output reg cfg_valid,
    input wire cfg_ready,
    output reg [31:0] cfg_frame,
    output reg [1:0] fx_mode,reverb_preset,
    output reg [15:0] wet_q15,feedback_q15,delay_samples,chorus_depth_q8,chorus_rate_millihz,
    input wire cfg_result_valid,
    input wire [31:0] cfg_result_frame,
    input wire [2:0] cfg_status,
    output reg backend_fault
);
    // Parallel byte carries avoid a 32-bit ripple increment on frame tags.
    (* syn_keep = 1 *) wire [7:0] frame_add_0 = frame_id[7:0] + 8'd1;
    (* syn_keep = 1 *) wire [7:0] frame_add_1 = frame_id[15:8] + {7'd0,&frame_id[7:0]};
    (* syn_keep = 1 *) wire [7:0] frame_add_2 = frame_id[23:16] + {7'd0,&frame_id[15:0]};
    (* syn_keep = 1 *) wire [7:0] frame_add_3 = frame_id[31:24] + {7'd0,&frame_id[23:0]};
    wire [31:0] frame_add_one = {frame_add_3,frame_add_2,frame_add_1,frame_add_0};
    reg [2:0] state;
    reg scene_local;
    reg write_pending;
    reg [7:0] id;
    reg [31:0] value;
    // A legal scale is 128..512 and the product must be <=76800, hence
    // base BPM >600 can never pass. Capture that guard with the request and
    // use a 10-bit base/19-bit product without changing the two-edge pipeline.
    reg [18:0] scaled_tempo;
    reg tempo_base_valid;
    reg [12:0] tempo_p0,tempo_p1,tempo_p2;
    reg [9:0] tempo_p3;
    function [12:0] tempo_partial;
        input [9:0] base;input [2:0] digit;
        begin tempo_partial=(digit[0]?{3'd0,base}:13'd0)+(digit[1]?{2'd0,base,1'b0}:13'd0)+
            (digit[2]?{1'b0,base,2'd0}:13'd0);end
    endfunction
    reg [6:0] local_pending;
    reg [3:0] saved_timbre;
    reg [15:0] saved_master,saved_depth,saved_rate;
    reg [7:0] saved_brightness;
    reg signed [17:0] saved_bend;
    reg [2:0] saved_mode;
    reg [1:0] applied_fx_mode,applied_reverb;
    reg [15:0] applied_wet,applied_feedback,applied_delay,applied_chorus_depth,applied_chorus_rate;
    // BEGIN GENERATED PRESET TABLE (scripts/gen_presets_u1.py)
    function [3:0] scene_timbre;input [2:0] s;begin case(s)
        3'd0:scene_timbre=4'd4;
        3'd1:scene_timbre=4'd5;
        3'd2:scene_timbre=4'd4;
        3'd3:scene_timbre=4'd5;
        3'd4:scene_timbre=4'd4;
        default:scene_timbre=4'd4;endcase end endfunction
    function [1:0] scene_fx_mode;input [2:0] s;begin case(s)
        3'd0:scene_fx_mode=2'd0;
        3'd1:scene_fx_mode=2'd0;
        3'd2:scene_fx_mode=2'd3;
        3'd3:scene_fx_mode=2'd2;
        3'd4:scene_fx_mode=2'd1;
        default:scene_fx_mode=2'd0;endcase end endfunction
    function [15:0] scene_wet_q15;input [2:0] s;begin case(s)
        3'd0:scene_wet_q15=16'd0;
        3'd1:scene_wet_q15=16'd0;
        3'd2:scene_wet_q15=16'd20480;
        3'd3:scene_wet_q15=16'd8192;
        3'd4:scene_wet_q15=16'd16384;
        default:scene_wet_q15=16'd0;endcase end endfunction
    function [15:0] scene_feedback_q15;input [2:0] s;begin case(s)
        3'd0:scene_feedback_q15=16'd16384;
        3'd1:scene_feedback_q15=16'd16384;
        3'd2:scene_feedback_q15=16'd26624;
        3'd3:scene_feedback_q15=16'd0;
        3'd4:scene_feedback_q15=16'd24576;
        default:scene_feedback_q15=16'd16384;endcase end endfunction
    function [15:0] scene_delay_samples;input [2:0] s;begin case(s)
        3'd0:scene_delay_samples=16'd2400;
        3'd1:scene_delay_samples=16'd2400;
        3'd2:scene_delay_samples=16'd2400;
        3'd3:scene_delay_samples=16'd960;
        3'd4:scene_delay_samples=16'd3840;
        default:scene_delay_samples=16'd2400;endcase end endfunction
    function [15:0] scene_chorus_depth_q8;input [2:0] s;begin case(s)
        3'd0:scene_chorus_depth_q8=16'd0;
        3'd1:scene_chorus_depth_q8=16'd0;
        3'd2:scene_chorus_depth_q8=16'd0;
        3'd3:scene_chorus_depth_q8=16'd8192;
        3'd4:scene_chorus_depth_q8=16'd0;
        default:scene_chorus_depth_q8=16'd0;endcase end endfunction
    function [15:0] scene_chorus_rate_millihz;input [2:0] s;begin case(s)
        3'd0:scene_chorus_rate_millihz=16'd0;
        3'd1:scene_chorus_rate_millihz=16'd0;
        3'd2:scene_chorus_rate_millihz=16'd0;
        3'd3:scene_chorus_rate_millihz=16'd3000;
        3'd4:scene_chorus_rate_millihz=16'd0;
        default:scene_chorus_rate_millihz=16'd0;endcase end endfunction
    function [1:0] scene_reverb_preset;input [2:0] s;begin case(s)
        3'd0:scene_reverb_preset=2'd0;
        3'd1:scene_reverb_preset=2'd0;
        3'd2:scene_reverb_preset=2'd3;
        3'd3:scene_reverb_preset=2'd0;
        3'd4:scene_reverb_preset=2'd0;
        default:scene_reverb_preset=2'd0;endcase end endfunction
    // END GENERATED PRESET TABLE
    wire [6:0] local_now=local_pending|(local_valid ? local_mask : 7'd0);
    wire [3:0] next_local_timbre=local_valid && local_mask[0] ? local_timbre : saved_timbre;
    wire [15:0] next_local_master=local_valid && local_mask[1] ? local_master : saved_master;
    wire [7:0] next_local_brightness=local_valid && local_mask[2] ? local_brightness : saved_brightness;
    wire signed [17:0] next_local_bend=local_valid && local_mask[3] ? local_bend : saved_bend;
    wire [15:0] next_local_depth=local_valid && local_mask[4] ? local_depth : saved_depth;
    wire [15:0] next_local_rate=local_valid && local_mask[5] ? local_rate : saved_rate;
    wire [2:0] next_local_mode=local_valid && local_mask[6] ? local_display_mode : saved_mode;
    assign request_ready=state==0 && !response_valid;
    assign local_scene_ready=ENABLE_PRESETS!=0 && request_ready && !request_valid;
    assign scene_busy=ENABLE_PRESETS!=0 && write_pending && state!=0 && id==8'h27;
    wire scene_request=ENABLE_PRESETS!=0 && id==8'h27;
    wire scene_consumers_enabled=enabled_mask[5] && (&enabled_mask[38:32]);
    function known;input [7:0] p;begin case(p)
        1,2,3,4,5,6,12,13,16,17,18,32,33,34,35,36,37,38,42:known=1;
        39,40,41:known=ENABLE_PRESETS!=0;
        default:known=0;endcase end endfunction
    function [6:0] local_field;input [7:0] p;begin case(p)
        5:local_field=1;6:local_field=2;13:local_field=4;16:local_field=8;
        17:local_field=16;18:local_field=32;default:local_field=0;endcase end endfunction
    function [31:0] current_value;input [7:0] p;begin case(p)
        1:current_value={29'd0,debounce_ms};2:current_value={24'd0,keymap_rev};
        3:current_value={16'd0,pressure_floor};4:current_value={16'd0,pressure_deadzone};
        5:current_value=local_now[0] ? {28'd0,next_local_timbre} : {28'd0,timbre};
        6:current_value=local_now[1] ? {16'd0,next_local_master} : {16'd0,master_gain_q15};
        12:current_value={16'd0,tempo_scale_q8};
        13:current_value=local_now[2] ? {24'd0,next_local_brightness} : {24'd0,brightness};
        16:current_value=local_now[3] ? {{14{next_local_bend[17]}},next_local_bend} : {{14{bend_cents_q8[17]}},bend_cents_q8};
        17:current_value=local_now[4] ? {16'd0,next_local_depth} : {16'd0,vibrato_depth_cents_q8};
        18:current_value=local_now[5] ? {16'd0,next_local_rate} : {16'd0,vibrato_rate_millihz};
        32:current_value={30'd0,applied_fx_mode};33:current_value={16'd0,applied_wet};
        34:current_value={16'd0,applied_feedback};35:current_value={16'd0,applied_delay};
        36:current_value={16'd0,applied_chorus_depth};37:current_value={16'd0,applied_chorus_rate};
        38:current_value={30'd0,applied_reverb};39:current_value=ENABLE_PRESETS!=0 ? {24'd0,scene_id} : 32'd0;
        40:current_value=ENABLE_PRESETS!=0 ? {16'd0,config_revision} : 32'd0;
        41:current_value=ENABLE_PRESETS!=0 ? {15'd0,scene_busy,scene_status,scene_id} : 32'd0;
        42:current_value={31'd0,key_hold};
        default:current_value=0;endcase end endfunction
    reg value_ok;
    always @* begin
        value_ok=0;
        case(id)
            1:value_ok=value>=1 && value<=3;
            3:value_ok=value<=16384;
            4:value_ok=value<=512;
            5:value_ok=value<=6;
            6:value_ok=value<=32768;
            12:value_ok=value>=128 && value<=512 && tempo_base_valid && scaled_tempo>=19'd5120 && scaled_tempo<=19'd76800;
            13:value_ok=value<=255;
            16:value_ok=$signed(value)>=-32'sd51200 && $signed(value)<=32'sd51200;
            17:value_ok=value<=12800;
            18:value_ok=value<=10000;
            32,38:value_ok=value<=3;
            33:value_ok=value<=32768;
            34:value_ok=value<=31129;
            35:value_ok=value>=1 && value<={16'd0,max_delay_samples};
            36:value_ok=value<=8192;
            37:value_ok=value<=5000;
            39:value_ok=value<=4;
            42:value_ok=value<=1;
            default:value_ok=0;
        endcase
    end
    wire effect_id=id>=32 && id<=38;
    // FX/scenes have their own accepted-write guard. Challenge locking only
    // applies to debounce/tempo, so it must not feed the FX register enables.
    wire backend_offer=write_pending && enabled_mask[id[5:0]] && value_ok &&
        (effect_id || (scene_request && scene_consumers_enabled &&
         supported_timbres[scene_timbre(value[2:0])] &&
         scene_delay_samples(value[2:0])<=max_delay_samples && !local_now[0]));
    wire [7:0] backend_status=cfg_status==0 ? 8'd0 : cfg_status==1 ? 8'd3 :
        cfg_status==2 ? 8'd4 : cfg_status==3 ? 8'd6 : 8'd7;
    // Preserve the two-edge validation pipeline without consuming an audio DSP.
    always @(posedge clk_audio) scaled_tempo<={6'd0,tempo_p0}+{3'd0,tempo_p1,3'd0}+
        {tempo_p2,6'd0}+{tempo_p3,9'd0};
    always @(posedge clk_audio or negedge rst_n) begin
        if(!rst_n) begin
            state<=0;write_pending<=0;id<=0;value<=0;scene_local<=0;
            scene_id<=255;scene_status<=0;config_revision<=0;
            tempo_p0<=0;tempo_p1<=0;tempo_p2<=0;tempo_p3<=0;tempo_base_valid<=0;
            response_valid<=0;response_id<=0;response_status<=0;response_value<=0;
            local_pending<=0;saved_timbre<=0;saved_master<=32768;saved_depth<=0;saved_rate<=5000;
            saved_brightness<=32;saved_bend<=0;saved_mode<=0;
            debounce_ms<=3;display_mode<=0;key_hold<=0;pressure_floor<=2048;pressure_deadzone<=32;
            master_gain_q15<=32768;tempo_scale_q8<=256;timbre<=0;brightness<=32;
            bend_cents_q8<=0;vibrato_depth_cents_q8<=0;vibrato_rate_millihz<=5000;
            cfg_valid<=0;cfg_frame<=0;fx_mode<=0;wet_q15<=0;feedback_q15<=16384;delay_samples<=2400;
            chorus_depth_q8<=0;chorus_rate_millihz<=0;reverb_preset<=0;backend_fault<=0;
            applied_fx_mode<=0;applied_wet<=0;applied_feedback<=16384;applied_delay<=2400;
            applied_chorus_depth<=0;applied_chorus_rate<=0;applied_reverb<=0;
        end else begin
            if(response_valid && response_ready)response_valid<=0;
            if(local_valid) begin
                local_pending<=local_now;
                if(local_mask[0])saved_timbre<=local_timbre;
                if(local_mask[1])saved_master<=local_master;
                if(local_mask[2])saved_brightness<=local_brightness;
                if(local_mask[3])saved_bend<=local_bend;
                if(local_mask[4])saved_depth<=local_depth;
                if(local_mask[5])saved_rate<=local_rate;
                if(local_mask[6])saved_mode<=local_display_mode;
            end
            if(sample_tick) begin
                // A legacy local timbre edit waits behind an accepted scene;
                // it cannot turn a backend failure into a partial scene.
                local_pending<=scene_busy ? {6'd0,local_now[0]} : 7'd0;
                if(local_now[0] && !scene_busy)begin
                    timbre<=next_local_timbre;
                    if(ENABLE_PRESETS!=0)begin scene_id<=255;config_revision<=config_revision+16'd1;end
                end
                if(local_now[1])master_gain_q15<=next_local_master;
                if(local_now[2])brightness<=next_local_brightness;
                if(local_now[3])bend_cents_q8<=next_local_bend;
                if(local_now[4])vibrato_depth_cents_q8<=next_local_depth;
                if(local_now[5])vibrato_rate_millihz<=next_local_rate;
                if(local_now[6])display_mode<=next_local_mode;
            end
            // Each fixed-ID write uses its own equivalent guard. Response
            // priority stays in the transaction FSM below; unrelated local
            // edits do not feed every parameter register's clock enable.
            if(state==2 && sample_tick && write_pending)begin
                if(id==1 && enabled_mask[1] && value>=1 && value<=3 &&
                    !(ENABLE_CHALLENGE!=0 && challenge_locked) && keys_down==0)
                    debounce_ms<=value[2:0];
                if(id==3 && enabled_mask[3] && value<=16384)pressure_floor<=value[15:0];
                if(id==4 && enabled_mask[4] && value<=512)pressure_deadzone<=value[15:0];
                if(id==5 && enabled_mask[5] && value<=6 && supported_timbres[value[3:0]] && !local_now[0])timbre<=value[3:0];
                if(id==6 && enabled_mask[6] && value<=32768 && !local_now[1])master_gain_q15<=value[15:0];
                if(id==12 && enabled_mask[12] && value>=128 && value<=512 && tempo_base_valid &&
                    scaled_tempo>=19'd5120 && scaled_tempo<=19'd76800 &&
                    !(ENABLE_CHALLENGE!=0 && challenge_locked))tempo_scale_q8<=value[15:0];
                if(id==13 && enabled_mask[13] && value<=255 && !local_now[2])brightness<=value[7:0];
                if(id==16 && enabled_mask[16] && $signed(value)>=-32'sd51200 && $signed(value)<=32'sd51200 && !local_now[3])bend_cents_q8<=value[17:0];
                if(id==17 && enabled_mask[17] && value<=12800 && !local_now[4])vibrato_depth_cents_q8<=value[15:0];
                if(id==18 && enabled_mask[18] && value<=10000 && !local_now[5])vibrato_rate_millihz<=value[15:0];
                if(id==42 && enabled_mask[42] && value<=1 &&
                    !(ENABLE_CHALLENGE!=0 && challenge_locked && value[0]))key_hold<=value[0];
            end
            if(ENABLE_CHALLENGE!=0 && challenge_locked)key_hold<=0;
            if(state==2 && sample_tick && backend_offer)begin
                cfg_valid<=1;cfg_frame<=frame_add_one;
                // Do not offer a scene with an already-expired frame
                // after a long backend stall. The sole backend cannot
                // become busy until this offered cfg is accepted.
                if(scene_request)cfg_valid<=cfg_ready;
                fx_mode<=scene_request ? scene_fx_mode(value[2:0]) : id==32 ? value[1:0] : applied_fx_mode;
                wet_q15<=scene_request ? scene_wet_q15(value[2:0]) : id==33 ? value[15:0] : applied_wet;
                feedback_q15<=scene_request ? scene_feedback_q15(value[2:0]) : id==34 ? value[15:0] : applied_feedback;
                delay_samples<=scene_request ? scene_delay_samples(value[2:0]) : id==35 ? value[15:0] : applied_delay;
                chorus_depth_q8<=scene_request ? scene_chorus_depth_q8(value[2:0]) : id==36 ? value[15:0] : applied_chorus_depth;
                chorus_rate_millihz<=scene_request ? scene_chorus_rate_millihz(value[2:0]) : id==37 ? value[15:0] : applied_chorus_rate;
                reverb_preset<=scene_request ? scene_reverb_preset(value[2:0]) : id==38 ? value[1:0] : applied_reverb;
            end
            case(state)
                0:if(request_valid && request_ready)begin
                    write_pending<=request_write;id<=request_id;value<=request_value;state<=1;scene_local<=0;
                    if(ENABLE_PRESETS!=0 && request_write && request_id==8'h27)scene_status<=6;
                    tempo_base_valid<=base_tempo_bpm<=16'd600;
                    tempo_p0<=tempo_partial(base_tempo_bpm[9:0],request_value[2:0]);
                    tempo_p1<=tempo_partial(base_tempo_bpm[9:0],request_value[5:3]);
                    tempo_p2<=tempo_partial(base_tempo_bpm[9:0],request_value[8:6]);
                    tempo_p3<=request_value[9] ? base_tempo_bpm[9:0] : 10'd0;
                end else if(local_scene_valid && local_scene_ready)begin
                    write_pending<=1;id<=8'h27;value<={29'd0,local_scene_id};state<=1;scene_local<=1;scene_status<=6;
                end
                1:state<=2; // registered tempo product settled before validation
                2:if(sample_tick)begin
                    response_id<=id;response_value<=current_value(id);response_status<=0;
                    response_valid<=!scene_local;state<=0;
                    if(!known(id))response_status<=4;
                    else if(!enabled_mask[id[5:0]])begin response_status<=5;response_value<=0;if(scene_request)scene_status<=5;end
                    else if(!write_pending)begin end
                    else if(id==2 || (ENABLE_PRESETS!=0 && (id==40 || id==41)))response_status<=4;
                    else if(ENABLE_CHALLENGE!=0 && challenge_locked && (id==1 || id==12 || (id==42 && value==1)))response_status<=6;
                    else if(id==5 && (value>6 || !supported_timbres[value[3:0]]))response_status<=4;
                    else if(!value_ok)begin response_status<=3;if(scene_request)scene_status<=3;end
                    else if((local_field(id)&local_now)!=0 || (id==1 && keys_down!=0))response_status<=6;
                    else if(scene_request && !scene_consumers_enabled)begin response_status<=5;scene_status<=5;end
                    else if(scene_request && !supported_timbres[scene_timbre(value[2:0])])begin response_status<=4;scene_status<=4;end
                    else if(scene_request && scene_delay_samples(value[2:0])>max_delay_samples)begin response_status<=3;scene_status<=3;end
                    else if(scene_request && local_now[0])begin response_status<=6;scene_status<=6;end
                    else if(effect_id || scene_request)begin
                        response_valid<=0;state<=3;
                    end else begin
                        response_value<=value;
                        if(ENABLE_PRESETS!=0 && id==5)begin scene_id<=255;config_revision<=config_revision+16'd1;end

                    end
                end
                3:if(cfg_valid && cfg_ready)begin cfg_valid<=0;state<=4;end
                  else if(scene_request && !cfg_valid && cfg_ready)begin cfg_valid<=1;cfg_frame<=frame_add_one;end
                4:begin end
                default:state<=0;
            endcase
            if(cfg_result_valid && (state==4 || (state==3 && cfg_valid && cfg_ready)))begin
                    if(cfg_result_frame!=cfg_frame)backend_fault<=1;
                    else begin
                        response_valid<=!scene_local;response_id<=id;response_status<=backend_status;
                        response_value<=cfg_status==0 ? value : current_value(id);state<=0;
                        if(scene_request)scene_status<=backend_status;
                        if(cfg_status==0)begin
                            applied_fx_mode<=fx_mode;applied_wet<=wet_q15;applied_feedback<=feedback_q15;
                            applied_delay<=delay_samples;applied_chorus_depth<=chorus_depth_q8;
                            applied_chorus_rate<=chorus_rate_millihz;applied_reverb<=reverb_preset;
                            if(ENABLE_PRESETS!=0)begin
                                config_revision<=config_revision+16'd1;
                                scene_id<=scene_request ? value[7:0] : 8'd255;
                                // The input batch already captured at the ACK
                                // sample_tick belongs to the old configuration.
                                // Subsequent input batches use this new timbre;
                                // held keys retain key_events' cached timbre.
                                if(scene_request)timbre<=scene_timbre(value[2:0]);
                            end
                        end
                    end
            end
        end
    end
endmodule
