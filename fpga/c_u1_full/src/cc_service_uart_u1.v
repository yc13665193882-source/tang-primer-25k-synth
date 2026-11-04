`timescale 1ns/1ps
// Optional business endpoint, forked from the accepted diagnostic endpoint.
// The original cc_diag_u1 is retained unchanged for the accepted board release.
// Diagnostic/keymap commands stay local; score/parameter/record commands reach
// actual business consumers. Unwired features remain PENDING. No ACK loops.
module cc_service_uart_u1 #(
    parameter integer CLK_HZ=76800000,
    parameter integer BAUD=921600,
    parameter integer TIMEOUT_CYCLES=CLK_HZ/10,
    parameter [15:0] TX_SEQ_INITIAL=16'h4000,
    parameter integer ENABLE_KEYMAP=1,
    parameter integer ENABLE_PANEL=0,
    parameter integer FW_MINOR=4,
    parameter integer ENABLE_ENGINE_STATUS=0,
    parameter integer ENABLE_UI_STATUS=0,
    parameter integer ENABLE_CHALLENGE=0
)(
    input wire clk_audio,rst_n,
    input wire sample_tick,
    input wire [31:0] panel_state,
    output reg [55:0] keymap,
    output reg [7:0] keymap_rev,
    input wire comm_rx_i,comm_tx_ready_n_i,
    output wire comm_tx_o,comm_rx_ready_n_o,
    output reg link_up,
    output reg [31:0] rx_frames,tx_frames,replays,
    input wire [15:0] business_caps,supported_timbres,max_delay_samples,
    input wire score_loaded,
    input wire [7:0] record_state,
    input wire [31:0] score_state,
    input wire [31:0] engine_state,ui_state,
    input wire challenge_locked,
    output wire communication_overflow,
    output wire business_valid,
    input wire business_ready,
    output wire [6:0] business_type,
    output wire [15:0] business_length,
    output wire [95:0] business_head,
    input wire [8:0] business_payload_address,
    output wire [7:0] business_payload_data,
    input wire business_response_valid,
    output wire business_response_ready,
    input wire [7:0] business_status,
    input wire [6:0] business_response_type,
    input wire [4:0] business_response_length,
    input wire [127:0] business_response_head,
    input wire record_packet_valid,
    output reg record_packet_ready,
    input wire [6:0] record_packet_type,
    input wire [9:0] record_packet_length,
    output wire record_payload_read_enable,
    output wire [8:0] record_payload_address,
    input wire record_payload_valid,
    input wire [7:0] record_payload_data
);
// Included inside a module. CCITT-FALSE, byte update, MSB first.
function [15:0] cc_crc_byte;
    input [15:0] old_crc;
    input [7:0] data;
    reg [15:0] next_crc;
    integer bit_no;
    begin
        next_crc = old_crc;
        for (bit_no=7; bit_no>=0; bit_no=bit_no-1)
            next_crc = (next_crc[15] ^ data[bit_no]) ?
                       (next_crc << 1) ^ 16'h1021 : next_crc << 1;
        cc_crc_byte = next_crc;
    end
endfunction


    wire rx_byte_valid,tx_byte_ready,uart_error,cts_paused;
    wire [7:0] rx_byte;
    wire frame_valid;
    wire [7:0] frame_type;
    wire [15:0] frame_seq,frame_len,frame_crc;
    wire [95:0] frame_head;
    wire [31:0] frame_digest;
    wire [31:0] crc_errors,overflows,timeouts;
    assign communication_overflow=overflows!=0;
    reg [4:0] state;
    reg stream_busy;
    reg held_command;
    wire frame_ready=held_command && (state==3 || state==5 || state==9 || (state==1 && response_only(command_id)));
    reg [7:0] command_type;
    reg [15:0] command_seq,command_len,command_crc;
    reg [95:0] command_head;
    reg [31:0] command_digest;
    reg [71:0] keymap_reply;
    wire keymap_midi_valid = !(command_head[7] | command_head[15] |
        command_head[23] | command_head[31] | command_head[39] |
        command_head[47] | command_head[55] | command_head[63]);
    reg [15:0] last_seq,tx_seq,response_seq;
    reg have_seq;
    reg [31:0] generation,dropped,rx_bytes,flow_stalls;
    reg paused_last;
    reg [31:0] snap_bytes,snap_frames,snap_crc,snap_dropped,snap_stalls;
    reg [31:0] snap_panel;
    reg [31:0] snap_score;
    reg [31:0] snap_engine,snap_ui;
    reg snap_loaded;
    reg [7:0] snap_record;
    reg [127:0] business_reply;
    reg [6:0] second_type;
    reg [4:0] second_length;
    // Sixteen complete responses. Full U1 STATUS is 80B including framing with UI extension;
    // HELLO is a 13B ACK plus a 16B HELLO_ACK. Slot16 is scratch for
    // invalid/stale requests, so a rejected request cannot evict a cached one.
    // Slot112: 80 wire bytes + 28 metadata bytes, all in the same BSRAM.
    reg [7:0] cache_data [0:1903];
    reg [15:0] cache_valid;
    reg [3:0] next_slot,lookup;
    reg lookup_valid;
    reg [223:0] lookup_metadata;
    reg [4:0] metadata_index;
    wire [15:0] lookup_seq=lookup_metadata[15:0],lookup_crc=lookup_metadata[31:16];
    wire [6:0] lookup_length=lookup_metadata[38:32],lookup_type=lookup_metadata[46:40];
    wire [15:0] lookup_request_len=lookup_metadata[63:48];
    wire [31:0] lookup_digest=lookup_metadata[95:64],lookup_generation=lookup_metadata[223:192];
    wire [95:0] lookup_head=lookup_metadata[191:96];
    reg [4:0] active_slot;
    reg [6:0] total_length,build_total,send_index;
    reg [6:0] build_index;
    reg [7:0] response_type,reply_byte;
    reg [7:0] reply_byte_q;
    reg [6:0] response_length;
    reg [7:0] result_status;
    reg cacheable,hello_second,hello_success;
    reg [15:0] build_crc;
    reg [10:0] cache_read_addr;
    reg [7:0] cache_read_data;
    wire [15:0] forward_delta=command_seq-last_seq;
    wire [31:0] lookup_age=generation-lookup_generation;
    wire [6:0] command_id=command_type[6:0];
    // Compare the cached request in a separate cycle, in bounded chunks.
    // A single 96-bit equality was mapped to a long carry chain feeding the
    // dispatcher. All fields are still compared before any cached replay.
    reg [4:0] lookup_matches;
    wire keymap_payload_matches=&lookup_matches;
    assign business_valid=state==11;
    assign business_type=command_id;
    assign business_length=command_len;
    assign business_head=command_head;
    assign business_response_ready=state==12 && !stream_busy;
    function [10:0] slot_base;
        input [4:0] slot;
        begin slot_base={slot,6'd0}+{1'd0,slot,5'd0}+{2'd0,slot,4'd0};end
    endfunction
    wire [31:0] baud_value=BAUD;
    integer slot_no;
    reg [2:0] stream_phase;
    reg [9:0] stream_index,stream_length;
    reg [6:0] stream_type;
    reg [15:0] stream_seq,stream_crc;
    reg [7:0] stream_byte,stream_header;
    assign record_payload_read_enable=stream_busy && stream_phase==1;
    assign record_payload_address=stream_index[8:0]-9'd8;
    always @*begin
        case(stream_index)
            0:stream_header=8'ha5;1:stream_header=8'h5a;2:stream_header=1;
            3:stream_header={1'b0,stream_type};4:stream_header=stream_seq[7:0];5:stream_header=stream_seq[15:8];
            6:stream_header=stream_length[7:0];7:stream_header={6'd0,stream_length[9:8]};
            default:stream_header=stream_index==stream_length+10'd8 ? stream_crc[7:0] : stream_crc[15:8];
        endcase
    end

    cc_uart_u1 #(.CLK_HZ(CLK_HZ),.BAUD(BAUD)) u_uart (
        .clk_audio(clk_audio),.rst_n(rst_n),.rx_i(comm_rx_i),
        .tx_ready_n_i(comm_tx_ready_n_i),.tx_valid(stream_busy ? stream_phase==4 : state==7),
        .tx_data(stream_busy ? stream_byte : cache_read_data),
        .tx_ready(tx_byte_ready),.tx_o(comm_tx_o),.rx_valid(rx_byte_valid),
        .rx_data(rx_byte),.framing_error(uart_error),.cts_paused(cts_paused)
    );
    cc_frame_full_u1 #(.CLK_HZ(CLK_HZ),.TIMEOUT_CYCLES(TIMEOUT_CYCLES)) u_parser (
        .clk_audio(clk_audio),.rst_n(rst_n),.byte_valid(rx_byte_valid),.byte_data(rx_byte),
        .rx_ready_n(comm_rx_ready_n_o),.frame_valid(frame_valid),.frame_ready(frame_ready),
        .frame_type(frame_type),.frame_seq(frame_seq),.frame_len(frame_len),
        .frame_crc(frame_crc),.payload_head(frame_head),.payload_digest(frame_digest),
        .payload_address(business_payload_address),.payload_data(business_payload_data),.crc_errors(crc_errors),
        .overflows(overflows),.timeouts(timeouts)
    );

    function published_request;
        input [6:0] kind;
        begin
            case(kind)
                7'h20,7'h21,7'h23,7'h24,7'h40,7'h41,7'h42,7'h43,7'h44,
                7'h45,7'h46,7'h60,7'h70,7'h71: published_request=1;
                default: published_request=0;
            endcase
        end
    endfunction
    function response_only;
        input [6:0] kind;
        begin
            case(kind)
                7'h02,7'h03,7'h04,7'h06,7'h11,7'h12,7'h13,7'h22,7'h25,
                7'h26,7'h44,7'h47,7'h61,7'h62,7'h63,7'h64,7'h73: response_only=1;
                default: response_only=0;
            endcase
        end
    endfunction
    function [7:0] payload_byte;
        input [6:0] offset;
        begin
            payload_byte=0;
            case(response_type)
                8'h03,8'h04: case(offset)
                    0:payload_byte=command_seq[7:0];
                    1:payload_byte=command_seq[15:8];
                    2:payload_byte=result_status;
                    default:payload_byte=0;
                endcase
                8'h06: case(offset)
                    0,1,2:payload_byte=1; // FPGA, protocol1, firmware1.4
                    3:payload_byte=FW_MINOR;
                    4:payload_byte=(ENABLE_KEYMAP ? 12 : 8)|business_caps[7:0];
                    5:payload_byte=business_caps[15:8];
                    default:payload_byte=0;
                endcase
                8'h02: payload_byte=command_head[offset[1:0]*8 +: 8];
                8'h22: payload_byte=keymap_reply[offset[3:0]*8 +: 8];
                8'h11: case(offset)
                    0:payload_byte=1; 1:payload_byte=1; 2:payload_byte=link_up;
                    3:payload_byte=2; 4:payload_byte=2; 5:payload_byte=FW_MINOR; 6:payload_byte=1;
                    7:payload_byte=3; 8:payload_byte=1;
                    9:payload_byte=keymap_rev;
                    10:payload_byte=4;11:payload_byte=1;
                    12:payload_byte={7'd0,snap_loaded};
                    13:payload_byte=5;14:payload_byte=1;
                    15:payload_byte=snap_record;
                    16:payload_byte=6;17:payload_byte=4;
                    18:payload_byte=snap_dropped[7:0];19:payload_byte=snap_dropped[15:8];
                    20:payload_byte=snap_dropped[23:16];21:payload_byte=snap_dropped[31:24];
                    22:payload_byte=7;23:payload_byte=4;
                    24:payload_byte=baud_value[7:0];25:payload_byte=baud_value[15:8];
                    26:payload_byte=baud_value[23:16];27:payload_byte=baud_value[31:24];
                    28:payload_byte=8;29:payload_byte=4; // score capacity=4096
                    31:payload_byte=16;
                    34:payload_byte=9;35:payload_byte=2;
                    37:payload_byte=2;
                    38:payload_byte=10;39:payload_byte=2;
                    40:payload_byte=max_delay_samples[7:0];41:payload_byte=max_delay_samples[15:8];
                    42:payload_byte=11;43:payload_byte=2;
                    44:payload_byte=supported_timbres[7:0];45:payload_byte=supported_timbres[15:8];
                    46:payload_byte=12;47:payload_byte=4;
                    48:payload_byte=snap_panel[7:0];49:payload_byte=snap_panel[15:8];
                    50:payload_byte=snap_panel[23:16];51:payload_byte=snap_panel[31:24];
                    52:payload_byte=13;53:payload_byte=4;
                    54:payload_byte=snap_score[7:0];55:payload_byte=snap_score[15:8];
                    56:payload_byte=snap_score[23:16];57:payload_byte=snap_score[31:24];
                    58:payload_byte=14;59:payload_byte=4;
                    60:payload_byte=snap_engine[7:0];61:payload_byte=snap_engine[15:8];
                    62:payload_byte=snap_engine[23:16];63:payload_byte=snap_engine[31:24];
                    64:payload_byte=15;65:payload_byte=4;
                    66:payload_byte=snap_ui[7:0];67:payload_byte=snap_ui[15:8];
                    68:payload_byte=snap_ui[23:16];69:payload_byte=snap_ui[31:24];
                    default:payload_byte=0;
                endcase
                8'h73: begin
                    if(offset<4) payload_byte=snap_bytes[offset[1:0]*8 +: 8];
                    else if(offset<8) payload_byte=snap_frames[offset[1:0]*8 +: 8];
                    else if(offset<12) payload_byte=snap_crc[offset[1:0]*8 +: 8];
                    else if(offset<16) payload_byte=snap_dropped[offset[1:0]*8 +: 8];
                    else payload_byte=snap_stalls[offset[1:0]*8 +: 8];
                end
                8'h25,8'h26,8'h44,8'h47,8'h61:payload_byte=business_reply[offset[3:0]*8 +: 8];
                default:payload_byte=0;
            endcase
        end
    endfunction
    always @* begin
        case(build_index)
            0:reply_byte=8'ha5;1:reply_byte=8'h5a;2:reply_byte=1;
            3:reply_byte=response_type;4:reply_byte=response_seq[7:0];
            5:reply_byte=response_seq[15:8];6:reply_byte={1'b0,response_length};7:reply_byte=0;
            default: begin
                if(build_index==8+response_length) reply_byte=build_crc[7:0];
                else if(build_index==9+response_length) reply_byte=build_crc[15:8];
                else reply_byte=payload_byte(build_index-8);
            end
        endcase
    end
    // One synchronous RAM read and one byte write. No bulk memory reset.
    always @(posedge clk_audio) begin
        cache_read_data<=cache_data[cache_read_addr];
        if(state==4) cache_data[slot_base(active_slot)+{4'd0,build_total}]<=reply_byte_q;
        else if(state==15)cache_data[slot_base(active_slot)+11'd80+{6'd0,metadata_index}]<=lookup_metadata[7:0];
    end
    always @(posedge clk_audio or negedge rst_n) begin
        if(!rst_n) begin
            state<=0;link_up<=0;rx_frames<=0;tx_frames<=0;replays<=0;
            command_type<=0;command_seq<=0;command_len<=0;command_crc<=0;command_head<=0;lookup_matches<=0;
            keymap<={7'd72,7'd71,7'd69,7'd67,7'd65,7'd64,7'd62,7'd60};
            keymap_rev<=0;keymap_reply<=0;
            last_seq<=0;have_seq<=0;tx_seq<=TX_SEQ_INITIAL;response_seq<=0;
            generation<=0;dropped<=0;rx_bytes<=0;flow_stalls<=0;paused_last<=0;
            snap_bytes<=0;snap_frames<=0;snap_crc<=0;snap_dropped<=0;snap_stalls<=0;
            snap_panel<=0;
            snap_score<=0;snap_loaded<=0;snap_record<=0;business_reply<=0;second_type<=6;second_length<=6;
            snap_engine<=0;snap_ui<=0;
            command_digest<=0;held_command<=0;
            stream_busy<=0;stream_phase<=0;stream_index<=0;stream_length<=0;stream_type<=0;
            stream_seq<=0;stream_crc<=16'hffff;stream_byte<=0;record_packet_ready<=0;
            cache_valid<=0;next_slot<=0;lookup<=0;active_slot<=0;
            lookup_valid<=0;lookup_metadata<=0;metadata_index<=0;
            total_length<=0;build_total<=0;send_index<=0;build_index<=0;
            response_type<=0;response_length<=0;result_status<=0;cacheable<=0;
            hello_second<=0;hello_success<=0;build_crc<=16'hffff;cache_read_addr<=0;reply_byte_q<=0;
        end else begin
            if(rx_byte_valid) rx_bytes<=rx_bytes+1'b1;
            if(frame_ready)held_command<=0;
            paused_last<=cts_paused;
            if(cts_paused && !paused_last && state>=5 && state!=17) flow_stalls<=flow_stalls+1'b1;
            record_packet_ready<=0;
            if(stream_busy)begin
                case(stream_phase)
                    0:if(stream_index>=8 && stream_index<stream_length+10'd8)stream_phase<=1;
                      else begin
                        stream_byte<=stream_header;stream_phase<=4;
                        if(stream_index>=2 && stream_index<stream_length+10'd8)
                            stream_crc<=cc_crc_byte(stream_crc,stream_header);
                      end
                    1:stream_phase<=2;
                    2:stream_phase<=3;
                    3:if(record_payload_valid)begin
                        stream_byte<=record_payload_data;stream_crc<=cc_crc_byte(stream_crc,record_payload_data);stream_phase<=4;
                    end
                    4:if(tx_byte_ready)begin
                        if(stream_index==stream_length+10'd9)stream_phase<=5;
                        else begin stream_index<=stream_index+10'd1;stream_phase<=0;end
                    end
                    5:if(tx_byte_ready)begin stream_busy<=0;record_packet_ready<=1;tx_frames<=tx_frames+32'd1;end
                    default:stream_phase<=0;
                endcase
            end else if(record_packet_valid && !record_packet_ready && link_up &&
                ((state==0 && !frame_valid) || (state==12 && !business_response_valid)))begin
                stream_busy<=1;stream_phase<=0;stream_index<=0;stream_length<=record_packet_length;
                stream_type<=record_packet_type;stream_seq<=tx_seq;tx_seq<=tx_seq+16'd1;stream_crc<=16'hffff;
            end
            // RX/business dispatch must continue while an audio TX byte is paused.
            // In particular STOP must lower capture before CTS resumes. Response
            // construction waits, keeping the shared TX SEQ/cache writer exclusive.
            if(!stream_busy || state==0 || state==1 || state==2 ||
                state==9 || state==10 || state==11 || state==12 || state==13 || state==14 || state==16)case(state)
                0: if(frame_valid) begin
                    command_type<=frame_type;command_seq<=frame_seq;command_len<=frame_len;
                    command_crc<=frame_crc;command_head<=frame_head;lookup<=0;
                    command_digest<=frame_digest;second_type<=6;second_length<=6;
                    held_command<=1;
                    rx_frames<=rx_frames+1'b1;hello_second<=0;hello_success<=0;
                    snap_bytes<=rx_bytes;snap_frames<=rx_frames+1'b1;snap_crc<=crc_errors;
                    snap_dropped<=dropped+overflows;snap_stalls<=flow_stalls;
                    snap_panel<=panel_state;
                    snap_score<=score_state;snap_loaded<=score_loaded;snap_record<=record_state;
                    snap_engine<=engine_state;snap_ui<=ENABLE_UI_STATUS!=0 ? ui_state : 32'd0;
                    state<=10;
                end
                1: begin
                    if(response_only(command_id)) state<=0;
                    else if(lookup_valid && lookup_age<32767 && lookup_seq==command_seq &&
                            lookup_crc==command_crc && lookup_type==command_id &&
                            keymap_payload_matches) begin
                        active_slot<={1'b0,lookup};total_length<=lookup_length;send_index<=0;
                        replays<=replays+1'b1;state<=5;
                        if(command_id==5) begin
                            // A HELLO retry/restart resets communication windows only.
                            cache_valid<=16'b1<<lookup;last_seq<=command_seq;have_seq<=1;
                            hello_success<=1;link_up<=0;
                        end
                    end else if(command_id!=5 && lookup_valid && lookup_age<32767 &&
                                lookup_seq==command_seq) begin
                        result_status<=3;response_type<=4;response_length<=3;
                        cacheable<=0;active_slot<=16;build_total<=0;state<=3;
                    end else if(lookup==15) state<=2;
                    else begin lookup<=lookup+1'b1;state<=10;end
                end
                2: begin
                    build_total<=0;cacheable<=1;active_slot<={1'b0,next_slot};
                    result_status<=0;response_type<=4;response_length<=3;
                    if(command_id==5 && command_len==6 && command_head[15:8]==1 &&
                       (command_head[7:0]==2 || command_head[7:0]==3)) begin
                        cache_valid<=0;have_seq<=1;last_seq<=command_seq;link_up<=0;
                        generation<=generation+1'b1;hello_success<=1;
                        response_type<=3;response_length<=3;hello_second<=1;
                        state<=3;
                    end else if(command_id==5) begin
                        result_status<=3;cacheable<=0;active_slot<=16;state<=3;
                    end else if(have_seq && (forward_delta==0 || forward_delta[15])) begin
                        result_status<=1;cacheable<=0;active_slot<=16;state<=3;
                    end else begin
                        last_seq<=command_seq;have_seq<=1;generation<=generation+1'b1;
                        if(have_seq && forward_delta>1) dropped<=dropped+forward_delta-1'b1;
                        if(!link_up) result_status<=5;
                        else if(command_id==1) begin
                            if(command_len==4) begin response_type<=2;response_length<=4;end
                            else result_status<=3;
                        end else if(command_id==16 || command_id==114) begin
                            if(command_len!=0) result_status<=3;
                            else if(command_id==16) begin response_type<=17;response_length<=ENABLE_UI_STATUS!=0 ? 7'd70 : ENABLE_ENGINE_STATUS!=0 ? 7'd64 : 7'd58;end
                            else begin response_type<=115;response_length<=20;end
                        end else if(ENABLE_KEYMAP && command_id==7'h20) begin
                            if(command_len!=9 || !keymap_midi_valid) result_status<=3;
                            else if(ENABLE_CHALLENGE!=0 && challenge_locked)begin result_status<=6;response_type<=4;end
                            else begin response_type<=3; end
                        end else if(ENABLE_KEYMAP && command_id==7'h21) begin
                            if(command_len!=0) result_status<=3;
                            else begin
                                response_type<=8'h22;response_length<=9;
                                keymap_reply<={keymap_rev,1'b0,keymap[55:49],1'b0,keymap[48:42],
                                    1'b0,keymap[41:35],1'b0,keymap[34:28],1'b0,keymap[27:21],
                                    1'b0,keymap[20:14],1'b0,keymap[13:7],1'b0,keymap[6:0]};
                            end
                        end else if(published_request(command_id)) result_status<=5;
                        else result_status<=4;
                        if(link_up && ENABLE_KEYMAP && command_id==7'h20 &&
                           command_len==9 && keymap_midi_valid && !(ENABLE_CHALLENGE!=0 && challenge_locked)) state<=9;
                        else if(link_up && (command_id==7'h23 || command_id==7'h24 ||
                            (command_id>=7'h40 && command_id<=7'h46) || command_id==7'h60))state<=11;
                        else state<=3;
                    end
                end
                3: begin
                    build_index<=0;build_crc<=16'hffff;
                    response_seq<=tx_seq;tx_seq<=tx_seq+1'b1;state<=17;
                end
                // Register the selected byte before CRC and cache write. The
                // previous byte's CRC is committed before selecting CRC bytes.
                17: begin reply_byte_q<=reply_byte;state<=4;end
                4: begin
                    build_total<=build_total+1'b1;
                    if(build_index>=2 && build_index<8+response_length)
                        build_crc<=cc_crc_byte(build_crc,reply_byte_q);
                    if(build_index==9+response_length) begin
                        tx_frames<=tx_frames+1'b1;
                        if(hello_second) begin
                            response_type<={1'b0,second_type};response_length<={1'b0,second_length};hello_second<=0;state<=3;
                        end else begin
                            total_length<=build_total+1'b1;send_index<=0;state<=5;
                            if(cacheable) begin
                                lookup_metadata<={generation,command_head,command_digest,command_len,
                                    1'b0,command_id,1'b0,(build_total+7'd1),command_crc,command_seq};
                                metadata_index<=0;state<=15;
                            end
                        end
                    end else begin build_index<=build_index+1'b1;state<=17;end
                end
                5: begin cache_read_addr<=slot_base(active_slot)+{4'd0,send_index};state<=6;end
                6: state<=7;
                7: if(tx_byte_ready) begin
                    if(send_index+1'b1==total_length) state<=8;
                    else begin send_index<=send_index+1'b1;state<=5;end
                end
                8: if(tx_byte_ready) begin
                    if(hello_success) link_up<=1;
                    state<=0;
                end
                // Mapping is a single atomic frame-boundary register write.
                // No serial/CTS state gates sample_tick or the audio engine.
                9: if(sample_tick) begin
                    if(ENABLE_CHALLENGE!=0 && challenge_locked)begin result_status<=6;response_type<=4;end
                    else begin
                    keymap<={command_head[62:56],command_head[54:48],command_head[46:40],
                        command_head[38:32],command_head[30:24],command_head[22:16],
                        command_head[14:8],command_head[6:0]};
                    keymap_rev<=command_head[71:64];end
                    state<=3;
                end
                // Keep the wide cache mux out of the compare/response path.
                10: begin
                    lookup_valid<=cache_valid[lookup];
                    if(cache_valid[lookup])begin metadata_index<=0;cache_read_addr<=slot_base({1'b0,lookup})+11'd80;state<=13;end
                    else state<=1;
                end
                13:state<=14;
                14:begin
                    lookup_metadata<={cache_read_data,lookup_metadata[223:8]};
                    if(metadata_index==27)state<=16;
                    else begin metadata_index<=metadata_index+5'd1;cache_read_addr<=slot_base({1'b0,lookup})+11'd81+{6'd0,metadata_index};state<=13;end
                end
                16:begin
                    lookup_matches<={lookup_request_len==command_len,lookup_digest==command_digest,
                        lookup_head[95:64]==command_head[95:64],lookup_head[63:32]==command_head[63:32],
                        lookup_head[31:0]==command_head[31:0]};
                    state<=1;
                end
                15:begin
                    lookup_metadata<={8'd0,lookup_metadata[223:8]};
                    if(metadata_index==27)begin cache_valid[active_slot[3:0]]<=1;next_slot<=next_slot+4'd1;state<=5;end
                    else metadata_index<=metadata_index+5'd1;
                end
                11:if(business_ready)state<=12;
                12:if(business_response_valid && !stream_busy)begin
                    result_status<=business_status;business_reply<=business_response_head;
                    response_type<=business_response_type==7'h47 ? 8'h47 : business_response_type==7'h25 ? 8'h25 : (business_status==0 ? 8'h03 : 8'h04);
                    response_length<=business_response_type==7'h47 ? 6'd16 : business_response_type==7'h25 ? 6'd6 : 6'd3;
                    if(business_response_type!=0 && business_response_type!=7'h25 && business_response_type!=7'h47)begin
                        hello_second<=1;second_type<=business_response_type;second_length<=business_response_length;
                    end
                    state<=3;
                end
                default:state<=0;
            endcase
        end
    end
endmodule


