`timescale 1ns/1ps
// Full performance panel; all edit bases come from actual centrally applied values.
module panel_performance_remote_u1 #(
    parameter integer BUTTON_CYCLES=230400,ENCODER_CYCLES=3840,LONG_HOLD_TICKS=48000,
    parameter integer ENABLE_PRACTICE=0,ENABLE_PRESETS=0
)(
    input wire clk_audio,rst_n,sample_tick,
    input wire enc_a_i,enc_b_i,s1_i,s2_i,
    input wire [3:0] applied_timbre,
    input wire [15:0] applied_master,applied_depth,
    input wire signed [17:0] applied_bend,
    input wire [7:0] applied_brightness,
    input wire [2:0] applied_mode,
    input wire [7:0] applied_scene_id,
    output reg local_scene_valid,
    input wire local_scene_ready,
    output reg [2:0] local_scene_id,
    input wire [1:0] score_selection,
    input wire score_playing,score_paused,
    output reg local_score_valid,
    input wire local_score_ready,
    output reg [7:0] local_score_cmd,
    output reg [31:0] local_score_arg,
    input wire local_score_result_valid,
    output wire local_score_result_ready,
    input wire [7:0] local_score_result_status,
    output wire local_score_busy,
    output reg [7:0] last_score_status,
    output reg [1:0] panel_mode,
    output wire local_valid,
    output wire [6:0] local_mask,
    output reg [3:0] local_timbre,
    output reg [15:0] local_master,local_depth,
    output reg signed [17:0] local_bend,
    output reg [7:0] local_brightness,
    output reg [2:0] local_mode,
    output wire menu_active,
    output reg [1:0] menu_field,
    output reg encoder_fault
);
    wire [1:0] phase,buttons;
    sync_debounce_u1 #(.WIDTH(2),.STABLE_CYCLES(ENCODER_CYCLES)) u_encoder_sync(
        .clk_audio(clk_audio),.rst_n(rst_n),.async_i({enc_a_i,enc_b_i}),.level(phase));
    sync_debounce_u1 #(.WIDTH(2),.STABLE_CYCLES(BUTTON_CYCLES)) u_button_sync(
        .clk_audio(clk_audio),.rst_n(rst_n),.async_i({s2_i,s1_i}),.level(buttons));
    reg [1:0] old_phase,gesture;
    reg signed [3:0] quarter;
    reg signed [1:0] delta;
    reg armed,long_fired;
    integer settle_count,hold_ticks;
    reg [6:0] pending,edit_mask;
    reg [3:0] wanted_timbre;
    reg [15:0] wanted_master,wanted_depth;
    reg signed [17:0] wanted_bend;
    reg [7:0] wanted_brightness;
    reg [2:0] wanted_mode;
    wire [3:0] base_timbre=pending[0] ? wanted_timbre : applied_timbre;
    wire [15:0] base_master=pending[1] ? wanted_master : applied_master;
    wire [7:0] base_brightness=pending[2] ? wanted_brightness : applied_brightness;
    wire signed [17:0] base_bend=pending[3] ? wanted_bend : applied_bend;
    wire [15:0] base_depth=pending[4] ? wanted_depth : applied_depth;
    wire [2:0] base_mode=pending[6] ? wanted_mode : applied_mode;
    always @*case({old_phase,phase})
        4'b0001,4'b0111,4'b1110,4'b1000:delta=2'sd1;
        4'b0010,4'b1011,4'b1101,4'b0100:delta=-2'sd1;
        default:delta=0;
    endcase
    wire up=armed && phase!=old_phase && delta==1 && quarter==3;
    wire down=armed && phase!=old_phase && delta==-1 && quarter==-3;
    wire step=up || down;
    reg score_inflight;
    wire released=buttons==0 && gesture!=0 && !long_fired;
    assign menu_active=panel_mode==1;
    assign local_score_busy=local_score_valid || score_inflight;
    assign local_score_result_ready=ENABLE_PRACTICE!=0 && score_inflight;
    always @*begin
        edit_mask=0;local_timbre=base_timbre;local_master=base_master;
        local_brightness=base_brightness;local_bend=base_bend;local_depth=base_depth;local_mode=base_mode;
        if(step)begin
            if(panel_mode==0)begin
                edit_mask[3]=1;
                if(up)local_bend=base_bend>18'sd49920 ? 18'sd51200 : base_bend+18'sd1280;
                else local_bend=base_bend< -18'sd49920 ? -18'sd51200 : base_bend-18'sd1280;
            end else if(menu_active)case(menu_field)
                0:if(ENABLE_PRESETS==0)begin edit_mask[0]=1;local_timbre=up ? (base_timbre>=6 ? 4'd0 : base_timbre+4'd1) : (base_timbre==0 ? 4'd6 : base_timbre-4'd1);end
                1:begin edit_mask[6]=1;local_mode=up ? (base_mode>=3 ? 3'd0 : base_mode+3'd1) : (base_mode==0 ? 3'd3 : base_mode-3'd1);end
                2:begin edit_mask[2]=1;local_brightness=up ? (base_brightness>247 ? 8'd255 : base_brightness+8'd8) : (base_brightness<8 ? 8'd0 : base_brightness-8'd8);end
                3:begin edit_mask[1]=1;local_master=up ? (base_master>31744 ? 16'd32768 : base_master+16'd1024) : (base_master<1024 ? 16'd0 : base_master-16'd1024);end
            endcase
        end
        if(buttons==0 && gesture!=0 && !long_fired)begin
            if(gesture==3)begin edit_mask[3]=1;local_bend=0;end
            else if(panel_mode==0)begin
                edit_mask[4]=1;
                if(gesture==1)local_depth=base_depth<1280 ? 16'd0 : base_depth-16'd1280;
                else local_depth=base_depth>11520 ? 16'd12800 : base_depth+16'd1280;
            end
        end
    end
    assign local_mask=pending | edit_mask;
    assign local_valid=local_mask!=0;
    always @(posedge clk_audio or negedge rst_n)begin
        if(!rst_n)begin
            old_phase<=0;quarter<=0;armed<=0;settle_count<=0;gesture<=0;long_fired<=0;hold_ticks<=0;
            panel_mode<=0;menu_field<=0;encoder_fault<=0;pending<=0;
            local_score_valid<=0;score_inflight<=0;local_score_cmd<=0;local_score_arg<=0;last_score_status<=0;
            local_scene_valid<=0;local_scene_id<=0;
            wanted_timbre<=0;wanted_master<=32768;wanted_bend<=0;wanted_depth<=0;wanted_brightness<=32;wanted_mode<=0;
        end else begin
            if(local_scene_valid && local_scene_ready)local_scene_valid<=0;
            // No hidden rotation queue while a scene is applying. Once offered,
            // the valid payload remains stable until the controller accepts it.
            if(ENABLE_PRESETS!=0 && menu_active && menu_field==0 && step && !local_scene_valid && local_scene_ready)begin
                local_scene_valid<=1;
                local_scene_id<=up ? (applied_scene_id>=4 ? 3'd0 : applied_scene_id[2:0]+3'd1) :
                    (applied_scene_id==0 || applied_scene_id>4 ? 3'd4 : applied_scene_id[2:0]-3'd1);
            end
            if(local_score_valid && local_score_ready)begin local_score_valid<=0;score_inflight<=1;end
            if(local_score_result_valid && local_score_result_ready)begin
                score_inflight<=0;last_score_status<=local_score_result_status;
            end
            // Actual player state is authoritative; pending edits never update
            // the selected song or play indicator optimistically.
            if(ENABLE_PRACTICE!=0 && panel_mode==2 && !local_score_busy)begin
                if(released)begin
                    local_score_valid<=1;local_score_arg<=0;
                    local_score_cmd<=gesture==1 ? (score_playing && !score_paused ? 8'd2 : 8'd1) : 8'd3;
                end else if(step && !score_playing && !score_paused)begin
                    local_score_valid<=1;local_score_cmd<=0;
                    local_score_arg<=up ? (score_selection>=2 ? 32'd0 : {30'd0,score_selection}+32'd1) :
                        (score_selection==0 ? 32'd2 : {30'd0,score_selection}-32'd1);
                end
            end
            old_phase<=phase;
            if(!armed)begin quarter<=0;if(settle_count>=ENCODER_CYCLES*2+4)armed<=1;else settle_count<=settle_count+1;end
            else if(phase!=old_phase)begin
                if(delta==0)begin quarter<=0;encoder_fault<=1;end
                else if(step)quarter<=0;else quarter<=quarter+delta;
            end
            pending<=sample_tick ? 7'd0 : local_mask;
            if(edit_mask[0])wanted_timbre<=local_timbre;
            if(edit_mask[1])wanted_master<=local_master;
            if(edit_mask[2])wanted_brightness<=local_brightness;
            if(edit_mask[3])wanted_bend<=local_bend;
            if(edit_mask[4])wanted_depth<=local_depth;
            if(edit_mask[6])wanted_mode<=local_mode;
            if(buttons!=0)gesture<=gesture | buttons;
            else if(gesture!=0)begin
                if(!long_fired && gesture!=3 && menu_active)menu_field<=gesture==1 ? menu_field-2'd1 : menu_field+2'd1;
                gesture<=0;long_fired<=0;
            end
            if(buttons!=3)hold_ticks<=0;
            else if(sample_tick && !long_fired)begin
                if(hold_ticks>=LONG_HOLD_TICKS-1)begin
                    panel_mode<=panel_mode==(ENABLE_PRACTICE!=0 ? 2'd2 : 2'd1) ? 2'd0 : panel_mode+2'd1;
                    long_fired<=1;
                end
                else hold_ticks<=hold_ticks+1;
            end
        end
    end
endmodule


