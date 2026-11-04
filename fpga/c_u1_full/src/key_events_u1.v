`timescale 1ns/1ps
// Batch at sample_tick; serialize releases first, then presses into a FIFO.
module key_events_u1 #(
    parameter integer FIFO_DEPTH=32
)(
    input wire clk_audio,rst_n,sample_tick,
    input wire [31:0] frame_id,
    input wire [7:0] keys_down,
    input wire [55:0] keymap,
    input wire [3:0] timbre,
    output wire note_valid,
    input wire note_ready,
    output wire note_on,
    output wire [1:0] note_source,
    output wire [15:0] note_id,
    output wire [6:0] note_pitch,note_velocity,
    output wire [3:0] note_timbre,
    output wire [31:0] note_frame,
    output wire [3:0] panic_source_mask,
    output reg event_fault
);
    // Parallel byte carries avoid a 32-bit ripple increment on frame tags.
    (* syn_keep = 1 *) wire [7:0] frame_add_0 = frame_id[7:0] + 8'd1;
    (* syn_keep = 1 *) wire [7:0] frame_add_1 = frame_id[15:8] + {7'd0,&frame_id[7:0]};
    (* syn_keep = 1 *) wire [7:0] frame_add_2 = frame_id[23:16] + {7'd0,&frame_id[15:0]};
    (* syn_keep = 1 *) wire [7:0] frame_add_3 = frame_id[31:24] + {7'd0,&frame_id[23:0]};
    wire [31:0] frame_add_one = {frame_add_3,frame_add_2,frame_add_1,frame_add_0};
    function integer bits;
        input integer n;
        begin n=n-1; bits=1; while(n>1) begin bits=bits+1; n=n>>1; end end
    endfunction
    localparam integer PW=bits(FIFO_DEPTH), CW=bits(FIFO_DEPTH+1);
    (* syn_ramstyle="block_ram" *) reg [68:0] fifo[0:FIFO_DEPTH-1];
    reg [68:0] ram_q,head;
    reg head_valid,head_pending;
    reg [PW-1:0] rd_ptr,wr_ptr;
    reg [CW-1:0] count;
    wire [PW:0] rd_increment=rd_ptr+1'b1;
    wire [PW:0] wr_increment=wr_ptr+1'b1;
    reg [7:0] previous_keys,off_mask,on_mask;
    reg [12:0] generation[0:7];
    reg [15:0] cached_id[0:7];
    reg [6:0] cached_pitch[0:7];
    reg [3:0] cached_timbre[0:7];
    reg [31:0] batch_frame;
    reg recovering;
    wire [7:0] rises=keys_down & ~previous_keys;
    wire [7:0] falls=previous_keys & ~keys_down;
    wire pop=note_valid && note_ready;
    // Synchronous RAM plus a held head. Queue capacity includes this head;
    // never fetch a just-written empty slot or change a backpressured event.
    always @(posedge clk_audio)ram_q<=fifo[rd_ptr];
    assign note_valid=head_valid && count!=0;
    assign {note_on,note_source,note_id,note_pitch,note_velocity,note_timbre,note_frame}=note_valid ? head : 69'd0;
    assign panic_source_mask=recovering ? 4'b0001 : 4'b0000;
    integer i,j,selected;
    reg [4:0] needed;
    reg [CW:0] remaining;
    reg selected_on;
    always @* begin
        selected=-1; selected_on=0;
        for(j=7;j>=0;j=j-1) begin
            if(on_mask[j]) begin selected=j; selected_on=1; end
        end
        for(j=7;j>=0;j=j-1) begin
            if(off_mask[j]) begin selected=j; selected_on=0; end
        end
        needed=0;
        for(j=0;j<8;j=j+1) needed=needed+rises[j]+falls[j];
    end
    always @(posedge clk_audio or negedge rst_n) begin
        if(!rst_n) begin
            rd_ptr<=0;wr_ptr<=0;count<=0;
            head<=0;head_valid<=0;head_pending<=0;
            previous_keys<=0;off_mask<=0;on_mask<=0;batch_frame<=0;
            recovering<=0;event_fault<=0;
            for(i=0;i<8;i=i+1) begin
                generation[i]<=0;cached_id[i]<=0;
                cached_pitch[i]<=0;cached_timbre[i]<=0;
            end
        end else begin
            if(pop)begin head_valid<=0;head_pending<=0;end
            else if(!head_valid && count!=0)begin
                head_pending<=1;
                if(head_pending)begin head<=ram_q;head_valid<=1;head_pending<=0;end
            end
            remaining=count;
            if(pop) begin
                rd_ptr<=rd_ptr==FIFO_DEPTH-1 ? {PW{1'b0}} : rd_increment[PW-1:0];
                remaining=remaining-1;
            end
            if(recovering) begin
                // Keep the held head unchanged; drain under source panic.
                off_mask<=0;on_mask<=0;
                if(sample_tick && remaining==0) begin
                    recovering<=0; previous_keys<=0;
                end
            end else if(sample_tick) begin
                if(off_mask!=0 || on_mask!=0 || needed>FIFO_DEPTH-remaining) begin
                    recovering<=1;event_fault<=1;
                    off_mask<=0;on_mask<=0;
                end else begin
                    previous_keys<=keys_down;
                    off_mask<=falls;on_mask<=rises;
                    batch_frame<=frame_add_one;
                    for(i=0;i<8;i=i+1) if(rises[i]) begin
                        generation[i]<=generation[i]+13'd1;
                        cached_id[i]<={generation[i]+13'd1,i[2:0]};
                        cached_pitch[i]<=keymap[i*7 +: 7];
                        cached_timbre[i]<=timbre;
                    end
                end
            end else if(selected>=0) begin
                fifo[wr_ptr]<={selected_on,2'd0,cached_id[selected],
                    cached_pitch[selected],selected_on ? 7'd100 : 7'd0,
                    cached_timbre[selected],batch_frame};
                wr_ptr<=wr_ptr==FIFO_DEPTH-1 ? {PW{1'b0}} : wr_increment[PW-1:0];
                remaining=remaining+1;
                if(selected_on) on_mask[selected]<=0;
                else off_mask[selected]<=0;
            end
            count<=remaining[CW-1:0];
        end
    end
endmodule


