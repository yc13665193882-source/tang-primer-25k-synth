`timescale 1ns/1ps
// Production top and all accepted A/B modules. Only PLL and analog ADC are models.
module tb_c_u1_full;
    GSR GSR(.GSRI(1'b1));
    localparam real BIT_NS=1e9/921600.0;
    reg clk=0;always #10 clk=~clk;
    reg [7:0] pressed=0;reg [1:0] enc=0,buttons=0;
    reg rx=1,cts_n=0;
    wire tx,ready_n,bclk,lrck,din;
    wire [13:0] hub;
    top_u1 #(.PANEL_BUTTON_CYCLES(3),.PANEL_ENCODER_CYCLES(2),.PANEL_LONG_HOLD_TICKS(8)) dut(
        .clk_in(clk),.key_i(~pressed),.enc_a_i(enc[1]),.enc_b_i(enc[0]),.s1_i(buttons[0]),.s2_i(buttons[1]),
        .comm_rx_i(rx),.comm_tx_ready_n_i(cts_n),.comm_tx_o(tx),.comm_rx_ready_n_o(ready_n),
        .i2s_bclk(bclk),.i2s_lrck(lrck),.i2s_din(din),
        .hub_r1(hub[13]),.hub_g1(hub[12]),.hub_b1(hub[11]),.hub_r2(hub[10]),.hub_g2(hub[9]),.hub_b2(hub[8]),
        .hub_row(hub[7:3]),.hub_clk(hub[2]),.hub_lat(hub[1]),.hub_oe_n(hub[0]));
    `include "cc_crc_fn.vh"
    `include "score.vh"
    integer checks=0,cycles=0,ticks=0,last_tick=0,ons=0,offs=0,seq=0;
    integer count=0,base=0,start=0,length=0,kind=0,slots=0,display_updates=0,recorded=0;
    integer spectrum_count=0,spectrum_fd,record_fd,fx_cycle=0,fx_id=0,max_render=0,tick_cycle=0;
    reg spectrum_enable=0;
    reg [7:0] received[0:65535],packet[0:1023],byte_value,score_bytes[0:SCORE_BYTES-1];
    reg signed [23:0] expected_l=0,expected_r=0;
    reg [31:0] slot_word=0;
    reg old_lrck=0,slot_started=0;
    integer slot_bits=0;
    reg gain_pending=0;
    reg signed [63:0] gain_l=0,gain_r=0,product_l,product_r;
    reg [31:0] gain_frame=0;
    task check(input bit ok,input string message);
        begin checks++;if(!ok)$fatal(1,"FULL_U1: %s at tick=%0d",message,ticks);end
    endtask
    task clocks(input integer n);repeat(n)begin @(posedge dut.clk_audio);#1;end endtask
    task frames(input integer n);repeat(n)begin @(posedge dut.sample_tick);clocks(2);end endtask
    integer nonzero_frames;
    task listen(input integer n);
        begin nonzero_frames=0;repeat(n)begin frames(1);if(expected_l!=0 || expected_r!=0)nonzero_frames++;end end
    endtask
    always @(posedge dut.clk_audio)if(dut.audio_run_rst_n)begin
        cycles++;
        if(dut.sample_tick)begin
            if(last_tick)check(cycles-last_tick==1600,"48k sample tick has zero cycle jitter");
            last_tick=cycles;tick_cycle=cycles;ticks++;
            expected_l=dut.sample_l;expected_r=dut.sample_r;
            check(!dut.audio_fault && !dut.service_fault,"audio/business pipelines have no sticky faults");
        end
        if(dut.note_valid && dut.note_ready)begin if(dut.note_on)ons++;else offs++;end
        if(dut.expression_valid)begin
            if(fx_cycle)check(cycles-fx_cycle>=4,"production FX input spacing meets pipeline bound");
            fx_cycle=cycles;fx_id=dut.expression_frame;
        end
        if(dut.record_valid)begin
            $fdisplay(record_fd,"%0d,%0d",dut.record_index,$signed(dut.record_sample));recorded++;
        end
        if(dut.screen_valid && dut.screen_ready)display_updates++;
        product_l=$signed(dut.synth_l)*$signed({1'b0,dut.render_gain});
        product_r=$signed(dut.synth_r)*$signed({1'b0,dut.render_gain});
        // Compare after NBA against the preceding edge's accepted multiply.
        begin
            bit next_pending;
            reg [31:0] next_frame;
            reg signed [63:0] next_l,next_r;
            // Explicit assignment preserves the per-edge snapshot on Icarus.
            next_pending=dut.synth_valid;
            next_frame=dut.synth_frame;
            next_l=product_l>>>15;next_r=product_r>>>15;
            #1;
            check(dut.expression_valid===gain_pending,"stereo gain fixed two-stage valid delay");
            if(gain_pending)check(dut.expression_frame==gain_frame && dut.expression_l===gain_l[23:0] &&
                dut.expression_r===gain_r[23:0],"signed stereo expression and frame preserve exact products");
            gain_pending=next_pending;gain_frame=next_frame;gain_l=next_l;gain_r=next_r;
            if(dut.synth_valid)begin
                if(cycles-tick_cycle>max_render)max_render=cycles-tick_cycle;
                check(cycles-tick_cycle<=1200,"A render meets frozen per-frame deadline");
            end
            if(dut.fx_valid)check(cycles-fx_cycle==128 && dut.fx_frame==fx_id,"real B FX fixed 128-cycle latency");
        end
    end
    // Decode both physical I2S slots, including the one-bit delay and padding.
    always @(posedge bclk)if(dut.audio_run_rst_n)begin
        if(lrck!=old_lrck)begin slot_started=1;slot_bits=0;slot_word=0;end
        old_lrck=lrck;
        if(slot_started)begin
            slot_word={slot_word[30:0],din};slot_bits++;
            if(slot_bits==32)begin
                check(slot_word=={1'b0,(lrck ? expected_r : expected_l),7'd0},"physical I2S equals frame-committed stereo sample");
                slots++;
                if(!lrck && spectrum_enable && spectrum_count<9600)begin
                    $fdisplay(spectrum_fd,"%0d",$signed(slot_word[30:7]));spectrum_count++;
                end
            end
        end
    end
    initial forever begin
        @(negedge tx);#(BIT_NS/2);check(tx===0,"UART start");
        for(integer k=0;k<8;k++)begin #(BIT_NS);byte_value[k]=tx;end
        #(BIT_NS);check(tx===1,"UART stop");check(count<65536,"UART capture bounded");
        received[count]=byte_value;count++;#(BIT_NS/4);
    end
    task send_byte(input [7:0] b);
        begin wait(!ready_n);rx=0;#(BIT_NS);for(integer k=0;k<8;k++)begin rx=b[k];#(BIT_NS);end rx=1;#(BIT_NS);end
    endtask
    task request(input [7:0] command,input integer n,input [4095:0] body);
        reg [15:0] crc;
        begin
            seq++;packet[0]=8'ha5;packet[1]=8'h5a;packet[2]=1;packet[3]=command;
            packet[4]=seq;packet[5]=seq>>8;packet[6]=n;packet[7]=n>>8;
            for(integer k=0;k<n;k++)packet[k+8]=body[k*8+:8];
            crc=16'hffff;for(integer k=2;k<n+8;k++)crc=cc_crc_byte(crc,packet[k]);
            packet[n+8]=crc;packet[n+9]=crc>>8;for(integer k=0;k<n+10;k++)send_byte(packet[k]);
        end
    endtask
    task receive_any;
        reg [15:0] crc;
        begin
            wait(count>=base+8);start=base;length=received[base+6]+256*received[base+7];kind=received[base+3];
            check(length<=512,"bounded response");wait(count>=base+length+10);
            crc=16'hffff;for(integer k=2;k<length+8;k++)crc=cc_crc_byte(crc,received[base+k]);
            check(crc=={received[base+length+9],received[base+length+8]},"complete wire response CRC");
            $write("FULL_WIRE_HEX ");for(integer k=0;k<length+10;k++)$write("%02x",received[base+k]);$write("\n");
            base+=length+10;
        end
    endtask
    task response(input integer expected);
        begin
            receive_any;while(kind==8'h62 || kind==8'h63)receive_any;
            check(kind==expected,"command response order/type");
            if(kind==3 || kind==4)check({received[start+9],received[start+8]}==seq,"ACK matches request sequence");
        end
    endtask
    task set_param(input [7:0] pid,input [31:0] value,input [7:0] status);
        begin request(8'h23,5,{value,pid});response(status==0?3:4);
            check(received[start+10]==status,"SET reflects actual consumer result");response(8'h26);
            check(received[start+8]==pid && received[start+9]==status,"parameter result");end
    endtask
    task get_param(input [7:0] pid,input [31:0] value);
        begin request(8'h24,1,pid);response(8'h25);
            check(received[start+9]==0 && {received[start+13],received[start+12],received[start+11],received[start+10]}==value,"GET reads applied consumer value");end
    endtask
    task rotate;
        begin enc=1;clocks(12);enc=3;clocks(12);enc=2;clocks(12);enc=0;clocks(12);frames(2);end
    endtask
    task button(input [1:0] value,input integer hold_frames);
        begin buttons=value;frames(hold_frames);buttons=0;clocks(20);frames(2);end
    endtask
    reg [4095:0] upload_body;
    reg [15:0] challenge_token;
    initial begin
        spectrum_fd=$fopen("i2s_id6.csv","w");record_fd=$fopen("record_source.csv","w");
        $readmemh("score.hex",score_bytes);
        wait(dut.audio_run_rst_n);
        request(8'h85,6,48'h000f00010102);response(3);response(6);
        check(received[start+11]==8 && received[start+12]==127,"real FPGA1.8 with hold, preset and challenge capabilities");
        request(16,0,0);response(17);
        check(length==70 && received[start+72]==15 && received[start+73]==4 && received[start+54]==12 && received[start+60]==13 && received[start+66]==14 &&
            received[start+67]==4,"STATUS original TLVs plus actual engine diagnostic TLV");
        check(ons==0 && dut.voice_active_mask==0,"no automatic boot notes");
        wait(dut.calibrated);dut.u_adc_sensor.u_gowin_adc.voltage_code=1800;frames(300);
        pressed=15;frames(300);check(ons==4 && dut.voice_active_mask==15 && dut.active_osc_count==4,"four physical independent voices");
        set_param(5,5,0);check(dut.u_synth.timbre_r[0]==0,"timbre change leaves held voice unchanged");
        pressed=0;frames(6500);pressed=15;frames(300);
        check(ons==8 && offs==4 && dut.active_osc_count==128,"new organ notes have 128 simultaneously active partials");
        set_param(6,0,0);frames(180);listen(64);check(nonzero_frames==0 && dut.voice_active_mask==15,"remote gain zero mutes held voices");
        set_param(6,12345,0);get_param(6,12345);frames(180);
        listen(64);check(nonzero_frames>8 && ons==8,"restore held audio without retrigger");
        rotate;get_param(16,1280);check(dut.master_gain_q15==12345,"performance encoder bends without altering master");
        button(2,2);get_param(17,1280);
        button(3,10);check(dut.menu_active,"long both enters menu");rotate;get_param(8'h27,0);get_param(5,4);
        button(2,2);check(dut.menu_field==1,"menu advances to display mode");rotate;check(dut.display_mode==1,"panel display mode reaches central state");
        button(3,10);check(!dut.menu_active,"long both exits without accidental short reset");
        set_param(16,0,0);set_param(17,0,0);
        set_param(8'h22,0,0);frames(160);set_param(8'h21,16384,0);frames(160);set_param(8'h20,1,0);frames(160);
        get_param(8'h20,1);set_param(8'h23,4096,3);get_param(8'h23,2400);
        // Actual final-I2S -> B FIR -> C UART recorder while render/FFT/UI run.
        request(8'h60,1,1);response(3);response(8'h61);check(dut.capture_enable,"actual recording source enabled");
        frames(1500);cts_n=1;request(16,0,0);pressed=7;frames(960);
        check(offs==5 && dut.capture_enable,"UART pause does not block physical release or recording");
        cts_n=0;response(17);frames(240);
        request(8'h60,1,0);response(3);response(8'h61);
        check(received[start+8]==2 && !dut.capture_enable && recorded>700,"STOP drains true FIR samples including tail");
        request(8'h72,0,0);response(8'h73);
        // Upload through the physical UART; challenge observes keys but never generates sound.
        request(8'h40,12,{SCORE_EVENTS,SCORE_TEMPO,SCORE_CRC,SCORE_BYTES});response(3);
        upload_body=0;for(integer k=0;k<SCORE_BYTES;k++)upload_body[32+8*k+:8]=score_bytes[k];
        request(8'h41,SCORE_BYTES+4,upload_body);response(3);
        request(8'h42,8,{SCORE_BYTES,SCORE_CRC});response(3);response(8'h44);
        request(8'h43,5,1);response(3);response(8'h44);frames(10);
        check(dut.challenge_locked && dut.challenge_live_status[7:0]==2 && ons==8,"validated challenge countdown without automatic notes");
        request(8'h46,4,0);response(8'h47);
        check(length==16 && received[start+8]==0 && received[start+9]==0 &&
            received[start+12]==1 && received[start+13]==16,"real bounded challenge snapshot header");
        challenge_token={received[start+11],received[start+10]};
        request(8'h46,4,{challenge_token,8'd1,8'd1});response(8'h47);
        check(received[start+8]==0 && received[start+12]==2,"captured challenge state reports countdown");
        request(8'h46,4,{challenge_token,8'd5,8'd1});response(8'h47);
        check(received[start+8]==0 && received[start+9]==5,"frozen chart raster returned through shared RAM arbitration");
        request(8'h20,9,72'h014847454341403e3c);response(4);
        check(received[start+10]==6,"challenge locks keymap at real UART endpoint");
        set_param(8'h0c,256,6);set_param(1,3,6);set_param(42,1,6);get_param(42,0);set_param(42,0,0);
        request(8'h40,12,{SCORE_EVENTS,SCORE_TEMPO,SCORE_CRC,SCORE_BYTES});response(4);
        check(received[start+10]==6,"challenge locks score replacement");
        set_param(8'h27,1,0);get_param(8'h27,1);
        check(dut.challenge_locked,"scene change does not stop challenge");
        // Eight-voice ID6 uses 20Hz-spaced frequencies; capture the physical DAC wire.
        set_param(8'h20,0,0);frames(160);set_param(8'h21,0,0);frames(160);
        pressed=0;frames(6500);set_param(5,6,0);pressed=255;frames(600);
        check(dut.active_osc_count==256 && dut.voice_active_mask==255 && !dut.audio_fault,"all 256 verification oscillators active");
        spectrum_enable=1;wait(spectrum_count==9600);spectrum_enable=0;
        pressed=0;frames(6500);
        listen(64);check(nonzero_frames==0 && dut.voice_active_mask==0,"all eight ADSR releases end in exact silence");

        request(8'h43,5,3);response(3);response(8'h44);frames(8);
        check(!dut.challenge_locked,"challenge stopped for free play");
        get_param(42,0);set_param(42,2,3);get_param(42,0);
        set_param(5,5,0);set_param(42,1,0);get_param(42,1);
        for(integer k=0;k<8;k++)begin pressed=1<<k;frames(200);pressed=0;frames(200);end
        check(dut.keys_down==0 && dut.audio_keys_down==255 && dut.voice_active_mask==255 && dut.active_osc_count==256,"eight sequential taps sustain 256 organ partials, physical keys remain zero");
        pressed=1;frames(200);pressed=0;frames(6500);
        check(dut.audio_keys_down==254 && dut.voice_active_mask==254,"second tap releases one voice independently");
        set_param(42,0,0);get_param(42,0);frames(6500);
        listen(64);check(dut.voice_active_mask==0 && nonzero_frames==0,"disable releases all held voices to exact silence");
        set_param(42,1,0);pressed=2;frames(200);pressed=0;frames(200);
        check(dut.audio_keys_down==2,"hold active before challenge start");
        request(8'h43,5,1);response(3);response(8'h44);frames(8);
        check(dut.challenge_locked && !dut.key_hold && dut.audio_keys_down==0,"challenge automatically clears hold");get_param(42,0);
        frames(6500);check(dut.voice_active_mask==0,"challenge transition releases held audio");

        check(dut.frames_missed==0 && dut.frames_rejected==0 && !dut.audio_fault && !dut.service_fault,"no frame loss or protocol/audio faults");
        check(count==base && display_updates>100 && slots>10000,"all responses consumed; actual display and I2S run concurrently");
        $fclose(spectrum_fd);$fclose(record_fd);
        $display("C_U1_FULL_RESULT: PASS checks=%0d ticks=%0d slots=%0d max_render=%0d recorded=%0d",checks,ticks,slots,max_render,recorded);$finish;
    end
    initial begin #2000000000;$fatal(1,"full integration watchdog");end
endmodule
