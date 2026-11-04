`timescale 1ns/1ps
// Nonblocking 16kHz recorder. FIFO has 2048 18-bit words: samples or index markers.
// Source valid spacing >=4 clocks (real B:4800). Packet RAM read latency: two clocks.
module record_packet_u1 (
    input wire clk_audio,rst_n,sample_tick,source_available,
    input wire control_valid,
    output wire control_ready,
    input wire [1:0] control_cmd, // STOP=0, START=1, INFO=2, RESET=3
    output reg result_valid,
    input wire result_ready,
    output reg [7:0] result_status,
    output reg capture_enable,
    input wire record_valid,
    input wire signed [15:0] record_sample,
    input wire [31:0] record_index,
    output reg [1:0] record_state,
    output reg [31:0] produced_samples,dropped_samples,
    output reg [31:0] overflow_events,
    output reg source_fault,
    output reg packet_valid,
    input wire packet_ready,
    output reg [6:0] packet_type,
    output reg [9:0] packet_length,
    input wire payload_read_enable,
    input wire [8:0] payload_address,
    output reg payload_valid,
    output reg [7:0] payload_data
);
    reg [17:0] fifo[0:2047];
    reg [10:0] write_ptr,read_ptr,scan_address;
    reg [11:0] used;
    reg [17:0] ram_q;
    reg [1:0] writer_state;
    reg [31:0] saved_index,write_expected,observed_next;
    reg [15:0] saved_sample;
    reg seen_any,control_pending,stopping,dropping;
    reg [1:0] pending_cmd;
    reg [7:0] tail_clocks;
    reg [2:0] scan_state;
    // A packet ends on the 250th sample; the retained scan count is 0..249.
    reg [7:0] scan_samples;
    reg [15:0] gap_low;
    reg [31:0] read_expected,block_index,packet_first,packet_block,packet_next,packet_gap;
    reg [7:0] packet_samples;
    reg [7:0] packet_words;
    wire accept_window=capture_enable || (stopping && tail_clocks!=0);
    wire [31:0] observed_delta=record_index-observed_next;
    wire ordered=!seen_any || !observed_delta[31];
    wire incoming=record_valid && accept_window && ordered;
    wire needs_marker=record_index!=write_expected;
    wire accept_sample=incoming && writer_state==0 && used <= (needs_marker ? 12'd2045 : 12'd2047);
    wire write_enable=writer_state!=0 || accept_sample;
    wire [17:0] write_word=writer_state==1 ? {2'b10,saved_index[31:16]} :
        writer_state==2 ? {2'b00,saved_sample} :
        needs_marker ? {2'b01,record_index[15:0]} : {2'b00,record_sample};
    wire pop_packet=packet_valid && packet_ready;
    wire [11:0] pop_words=pop_packet ? {4'd0,packet_words} : 12'd0;
    wire [11:0] payload_offset={3'd0,payload_address}-12'd8;
    wire [10:0] payload_word_address=read_ptr+payload_offset[11:1];
    wire read_request=payload_read_enable && packet_valid && {1'b0,payload_address}<packet_length;
    wire sample_read=read_request && packet_type==7'h62 && payload_address>=8;
    reg read_pending,read_was_sample,read_was_high;
    reg [7:0] header_q;
    reg [7:0] header_byte;
    assign control_ready=!control_pending && !stopping && !result_valid;
    wire header_audio=packet_type==7'h62;
    wire [31:0] header_word=(header_audio==payload_address[2]) ? packet_first :
        header_audio ? packet_block : packet_gap;
    always @* begin
        header_byte=payload_address<8 ? header_word[payload_address[1:0]*8 +:8] : 8'd0;
    end
    always @(posedge clk_audio)begin
        if(write_enable)fifo[write_ptr]<=write_word;
        ram_q<=fifo[sample_read ? payload_word_address : scan_address];
    end
    wire [31:0] marker_index={ram_q[15:0],gap_low};
    wire tail_done=stopping && tail_clocks==0;
    wire [8:0] audio_count=scan_state==2 && ram_q[17:16]==0 ? scan_samples+9'd1 : scan_samples;
    wire [31:0] audio_next=read_expected+{23'd0,audio_count};
    wire [31:0] gap_destination=scan_state==4 ? marker_index : observed_next;
    wire [31:0] gap_count=gap_destination-read_expected;
    // Share arithmetic before the state-specific register enables.
    task make_audio;
        begin packet_valid<=1;packet_type<=7'h62;
            packet_length<=10'd8+{audio_count,1'b0};packet_words<=audio_count[7:0];
            packet_samples<=audio_count[7:0];packet_first<=read_expected;packet_block<=block_index;
            packet_next<=audio_next;scan_state<=0;
        end
    endtask
    always @(posedge clk_audio or negedge rst_n)begin
        if(!rst_n)begin
            write_ptr<=0;read_ptr<=0;scan_address<=0;used<=0;writer_state<=0;
            saved_index<=0;saved_sample<=0;write_expected<=0;observed_next<=0;seen_any<=0;
            control_pending<=0;pending_cmd<=0;stopping<=0;tail_clocks<=0;
            result_valid<=0;result_status<=0;capture_enable<=0;record_state<=0;
            produced_samples<=0;dropped_samples<=0;overflow_events<=0;dropping<=0;source_fault<=0;
            scan_state<=0;scan_samples<=0;gap_low<=0;read_expected<=0;block_index<=0;
            packet_valid<=0;packet_type<=0;packet_length<=0;packet_first<=0;packet_block<=0;
            packet_next<=0;packet_gap<=0;packet_words<=0;packet_samples<=0;
            read_pending<=0;read_was_sample<=0;read_was_high<=0;header_q<=0;
            payload_valid<=0;payload_data<=0;
        end else begin
            payload_valid<=read_pending;
            if(read_pending)payload_data<=read_was_sample ?
                (read_was_high ? ram_q[15:8] : ram_q[7:0]) : header_q;
            read_pending<=read_request;read_was_sample<=sample_read;
            read_was_high<=payload_address[0];header_q<=header_byte;
            used<=used+{11'd0,write_enable}-pop_words;
            if(write_enable)write_ptr<=write_ptr+11'd1;
            if(pop_packet)begin
                read_ptr<=read_ptr+{3'd0,packet_words};read_expected<=packet_next;
                if(packet_type==7'h62)block_index<=block_index+32'd1;
                packet_valid<=0;scan_state<=0;
            end
            if(writer_state==1)writer_state<=2;
            else if(writer_state==2)writer_state<=0;
            if(record_valid && accept_window)begin
                produced_samples<=produced_samples+32'd1;
                if(ordered)begin observed_next<=record_index+32'd1;seen_any<=1;end
                else source_fault<=1;
                if(accept_sample)begin
                    dropping<=0;
                    write_expected<=record_index+32'd1;
                    if(needs_marker)begin
                        saved_index<=record_index;saved_sample<=record_sample;writer_state<=1;
                    end
                end else begin
                    dropped_samples<=dropped_samples+32'd1;record_state<=3;
                    dropping<=1;
                    if(!dropping)overflow_events<=overflow_events+32'd1;
                    if(writer_state!=0)source_fault<=1;
                end
            end else if(record_valid && !accept_window)source_fault<=1;
            if(stopping && tail_clocks!=0)tail_clocks<=tail_clocks-8'd1;
            if(result_valid && result_ready)result_valid<=0;
            if(control_valid && control_ready)begin control_pending<=1;pending_cmd<=control_cmd;end
            if(control_pending && sample_tick)begin
                control_pending<=0;result_valid<=1;result_status<=0;
                case(pending_cmd)
                    0:if(capture_enable)begin
                        capture_enable<=0;stopping<=1;tail_clocks<=128;result_valid<=0;
                    end
                    1:if(!source_available)result_status<=5;
                      else if(capture_enable || used!=0 || packet_valid || writer_state!=0)result_status<=6;
                      else begin
                        capture_enable<=1;record_state<=1;write_ptr<=0;read_ptr<=0;used<=0;
                        write_expected<=0;read_expected<=0;observed_next<=0;seen_any<=0;
                        block_index<=0;produced_samples<=0;dropped_samples<=0;overflow_events<=0;dropping<=0;source_fault<=0;
                        scan_state<=0;packet_valid<=0;writer_state<=0;
                    end
                    2:begin end
                    3:if(capture_enable || used!=0 || packet_valid || writer_state!=0)result_status<=6;
                      else begin
                        record_state<=0;produced_samples<=0;dropped_samples<=0;overflow_events<=0;dropping<=0;source_fault<=0;
                        block_index<=0;write_expected<=0;read_expected<=0;observed_next<=0;seen_any<=0;
                    end
                endcase
            end
            if(tail_done && used==0 && writer_state==0 && !packet_valid &&
               scan_state==0 && read_expected==observed_next)begin
                stopping<=0;record_state<=2;result_valid<=1;result_status<=0;
            end
            if(!packet_valid)case(scan_state)
                0:if(used!=0)begin scan_address<=read_ptr;scan_samples<=0;scan_state<=1;end
                  else if(tail_done && writer_state==0 && read_expected!=observed_next)begin
                    packet_valid<=1;packet_type<=7'h63;packet_length<=8;packet_words<=0;
                    packet_first<=read_expected;packet_gap<=gap_count;
                    packet_next<=observed_next;
                  end
                1:scan_state<=2;
                2:if(ram_q[17:16]==0)begin
                    if(scan_samples==249)make_audio;
                    else begin
                        scan_samples<=scan_samples+9'd1;
                        if({4'd0,scan_samples}+12'd1>=used)begin
                            if(tail_done && writer_state==0)make_audio;
                            else scan_state<=5;
                        end else begin scan_address<=scan_address+11'd1;scan_state<=1;end
                    end
                end else if(ram_q[17:16]==1)begin
                    if(scan_samples!=0)make_audio;
                    else if(used>=2)begin gap_low<=ram_q[15:0];scan_address<=read_ptr+11'd1;scan_state<=3;end
                end else source_fault<=1;
                3:scan_state<=4;
                4:begin
                    if(ram_q[17:16]!=2)source_fault<=1;
                    packet_valid<=1;packet_type<=7'h63;packet_length<=8;packet_words<=2;
                    packet_first<=read_expected;packet_gap<=gap_count;
                    packet_next<=marker_index;scan_state<=0;
                end
                5:if(used>{4'd0,scan_samples})begin
                    scan_address<=read_ptr+{3'd0,scan_samples};scan_state<=1;
                end else if(tail_done && writer_state==0 && scan_samples!=0)make_audio;
                default:scan_state<=0;
            endcase
        end
    end
endmodule


