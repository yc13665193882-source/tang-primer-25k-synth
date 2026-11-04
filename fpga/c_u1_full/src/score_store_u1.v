`timescale 1ns/1ps
// Dual-buffer raw FSC1 store. Calls are made only after the enclosing UART CRC passes.
module score_store_u1 (
    input wire clk_audio,rst_n,sample_tick,
    input wire cmd_valid,
    output wire cmd_ready,
    input wire [1:0] cmd, // BEGIN=0, END=1, ABORT=2
    input wire [31:0] cmd_total_len,cmd_crc32,
    input wire [15:0] cmd_tempo,
    input wire [7:0] cmd_count,cmd_flags,
    input wire chunk_valid,
    output wire chunk_ready,
    input wire [31:0] chunk_offset,
    input wire [9:0] chunk_length,
    input wire data_valid,
    output wire data_ready,
    input wire [7:0] data_byte,
    output reg result_valid,
    input wire result_ready,
    output reg [7:0] result_status,
    output reg uploading,
    output reg [12:0] received_bytes,
    output reg active_valid,
    output reg [12:0] active_size,
    output reg [9:0] active_events,
    output reg [15:0] active_tempo,active_ppq,active_version,
    output reg [5:0] active_name_length,
    output reg [31:0] active_end_tick,
    input wire read_enable,
    input wire [11:0] read_address,
    output reg read_valid,
    output wire [7:0] read_data,
    output wire [15:0] read_word_data,
    output reg [15:0] read_version
);
    reg [7:0] bank0_lo[0:2047],bank0_hi[0:2047],bank1_lo[0:2047],bank1_hi[0:2047];
    reg active_bank,read_bank,read_high;
    reg [15:0] bank0_q,bank1_q;
    reg [3:0] state;
    localparam IDLE=0,RX=1,REQUEST=2,WAIT_RAM=3,PARSE=4,CHECK_HEADER=5,CHECK_FILE=6,COMMIT=7;
    reg [12:0] total_size;
    reg [31:0] expected_crc,crc_state;
    reg [15:0] declared_tempo;
    reg [7:0] declared_count;
    reg [9:0] remaining;
    reg [11:0] validate_address;
    reg [111:0] header;
    reg [9:0] parsed_count,event_number;
    reg [15:0] parsed_tempo,parsed_ppq,event_delta;
    reg [5:0] parsed_name_length;
    reg [6:0] event_data_start;
    reg [2:0] event_byte;
    reg [7:0] duration_low;
    reg [31:0] event_start,max_end;
    reg file_bad,body_started;
    reg [2:0] utf_remaining;
    reg [7:0] utf_min,utf_max;
    wire [15:0] validation_word=active_bank ? bank0_q : bank1_q;
    wire [7:0] validation_byte=validate_address[0] ? validation_word[15:8] : validation_word[7:0];
    wire write_byte=state==RX && data_valid && data_ready;
    assign cmd_ready=state==IDLE && !result_valid;
    assign chunk_ready=state==IDLE && !result_valid && !cmd_valid;
    assign data_ready=state==RX;
    assign read_word_data=read_bank ? bank1_q : bank0_q;
    assign read_data=read_high ? read_word_data[15:8] : read_word_data[7:0];
    function [31:0] crc32_byte;
        input [31:0] previous;input [7:0] value;
        reg [31:0] c;integer bit_no;
        begin
            c=previous^{24'd0,value};
            for(bit_no=0;bit_no<8;bit_no=bit_no+1)c=c[0] ? (c>>1)^32'hedb88320 : c>>1;
            crc32_byte=c;
        end
    endfunction
    // Each bank has one synchronous read and one write, never reset contents.
    always @(posedge clk_audio) begin
        if(write_byte) begin
            if(active_bank)begin
                if(received_bytes[0])bank0_hi[received_bytes[11:1]]<=data_byte;
                else bank0_lo[received_bytes[11:1]]<=data_byte;
            end else begin
                if(received_bytes[0])bank1_hi[received_bytes[11:1]]<=data_byte;
                else bank1_lo[received_bytes[11:1]]<=data_byte;
            end
        end
        bank0_q<={bank0_hi[active_bank ? validate_address[11:1] : read_address[11:1]],
                  bank0_lo[active_bank ? validate_address[11:1] : read_address[11:1]]};
        bank1_q<={bank1_hi[active_bank ? read_address[11:1] : validate_address[11:1]],
                  bank1_lo[active_bank ? read_address[11:1] : validate_address[11:1]]};
    end
    wire [31:0] this_end=event_start+{16'd0,validation_byte,duration_low};
    wire [31:0] computed_size=32'd14+{26'd0,parsed_name_length}+
        ({22'd0,parsed_count}<<2)+({22'd0,parsed_count}<<1);
    wire [15:0] header_count=header[95:80];
    wire [7:0] expected_count_byte=header_count>=255 ? 8'hff : header_count[7:0];
    always @(posedge clk_audio or negedge rst_n) begin
        if(!rst_n) begin
            state<=IDLE;active_bank<=0;read_bank<=0;read_high<=0;read_valid<=0;read_version<=0;
            result_valid<=0;result_status<=0;uploading<=0;received_bytes<=0;
            active_valid<=0;active_size<=0;active_events<=0;active_tempo<=0;active_ppq<=0;
            active_version<=0;active_name_length<=0;active_end_tick<=0;
            total_size<=0;expected_crc<=0;crc_state<=32'hffffffff;
            declared_tempo<=0;declared_count<=0;remaining<=0;validate_address<=0;
            header<=0;parsed_count<=0;parsed_tempo<=0;parsed_ppq<=0;parsed_name_length<=0;event_data_start<=7'd14;
            event_number<=0;event_byte<=0;duration_low<=0;event_delta<=0;event_start<=0;max_end<=0;
            file_bad<=0;body_started<=0;utf_remaining<=0;utf_min<=8'h80;utf_max<=8'hbf;
        end else begin
            read_valid<=read_enable && active_valid && {1'b0,read_address}<active_size;
            if(read_enable) begin read_bank<=active_bank;read_high<=read_address[0];read_version<=active_version;end
            if(result_valid && result_ready) result_valid<=0;
            case(state)
                IDLE: if(cmd_valid && cmd_ready) begin
                    result_status<=0;
                    case(cmd)
                        0: begin
                            result_valid<=1;
                            if(cmd_total_len<14 || cmd_total_len>4096 || cmd_tempo<20 ||
                               cmd_tempo>300 || cmd_flags!=0) result_status<=3;
                            else begin
                                uploading<=1;received_bytes<=0;total_size<=cmd_total_len[12:0];
                                expected_crc<=cmd_crc32;declared_tempo<=cmd_tempo;declared_count<=cmd_count;
                                crc_state<=32'hffffffff;
                            end
                        end
                        1: if(!uploading || cmd_total_len!={19'd0,total_size} ||
                              cmd_crc32!=expected_crc || received_bytes!=total_size ||
                              (crc_state^32'hffffffff)!=expected_crc) begin
                            result_status<=3;result_valid<=1;
                        end else begin
                            state<=REQUEST;validate_address<=0;header<=0;file_bad<=0;body_started<=0;
                            event_number<=0;event_byte<=0;event_start<=0;max_end<=0;
                            utf_remaining<=0;utf_min<=8'h80;utf_max<=8'hbf;
                        end
                        2: begin uploading<=0;received_bytes<=0;result_valid<=1;end
                        default: begin result_valid<=1;result_status<=4;end
                    endcase
                end else if(chunk_valid && chunk_ready) begin
                    if(!uploading || chunk_offset!={19'd0,received_bytes} || chunk_length==0 ||
                       chunk_length>508 || {19'd0,received_bytes}+{22'd0,chunk_length}>{19'd0,total_size}) begin
                        result_valid<=1;result_status<=3;
                    end else begin remaining<=chunk_length;state<=RX;end
                end
                RX: if(write_byte) begin
                    received_bytes<=received_bytes+13'd1;crc_state<=crc32_byte(crc_state,data_byte);
                    remaining<=remaining-10'd1;
                    if(remaining==1) begin result_status<=0;result_valid<=1;state<=IDLE;end
                end
                REQUEST: state<=WAIT_RAM;
                WAIT_RAM: state<=PARSE;
                PARSE: begin
                    if(validate_address<14) begin
                        // Exactly fourteen sequential bytes precede CHECK_HEADER.
                        header<={validation_byte,header[111:8]};
                        if(validate_address==13) state<=CHECK_HEADER;
                        else begin validate_address<=validate_address+12'd1;state<=REQUEST;end
                    end else begin
                        if(validate_address<event_data_start) begin
                            // Strict UTF-8 including overlong/surrogate/U+10FFFF bounds.
                            if(utf_remaining!=0) begin
                                if(validation_byte<utf_min || validation_byte>utf_max)file_bad<=1;
                                utf_remaining<=utf_remaining-3'd1;utf_min<=8'h80;utf_max<=8'hbf;
                            end else if(validation_byte<8'h80) begin end
                            else if(validation_byte>=8'hc2 && validation_byte<=8'hdf)utf_remaining<=1;
                            else if(validation_byte>=8'he0 && validation_byte<=8'hef) begin
                                utf_remaining<=2;
                                if(validation_byte==8'he0)utf_min<=8'ha0;
                                if(validation_byte==8'hed)utf_max<=8'h9f;
                            end else if(validation_byte>=8'hf0 && validation_byte<=8'hf4) begin
                                utf_remaining<=3;
                                if(validation_byte==8'hf0)utf_min<=8'h90;
                                if(validation_byte==8'hf4)utf_max<=8'h8f;
                            end else file_bad<=1;
                        end else begin
                            if(utf_remaining!=0)file_bad<=1;
                            case(event_byte)
                                0:event_delta[7:0]<=validation_byte;
                                1:begin event_delta[15:8]<=validation_byte;
                                    event_start<=event_start+{16'd0,validation_byte,event_delta[7:0]};end
                                2,3:if(validation_byte[7])file_bad<=1;
                                4:duration_low<=validation_byte;
                                5:begin
                                    if(this_end>max_end)max_end<=this_end;
                                    event_number<=event_number+10'd1;
                                end
                                default:begin end
                            endcase
                            event_byte<=event_byte==5 ? 3'd0 : event_byte+3'd1;
                        end
                        if({1'b0,validate_address}+13'd1==total_size)state<=CHECK_FILE;
                        else begin validate_address<=validate_address+12'd1;state<=REQUEST;end
                    end
                end
                CHECK_HEADER: begin
                    parsed_count<=header_count[9:0];parsed_tempo<=header[63:48];
                    parsed_ppq<=header[79:64];parsed_name_length<=header[101:96];
                    event_data_start<=7'd14+{1'b0,header[101:96]};
                    if(header[31:0]!=32'h31435346 || header[39:32]!=1 || header[47:40]!=0 ||
                       header[111:104]!=0 || header[103:96]>47 || header_count>512 ||
                       header[63:48]<20 || header[63:48]>300 || header[63:48]!=declared_tempo ||
                       header[79:64]<24 || header[79:64]>960 || expected_count_byte!=declared_count) begin
                        result_valid<=1;result_status<=3;state<=IDLE;
                    end else begin validate_address<=14;state<=CHECK_FILE;end
                end
                CHECK_FILE: begin
                    if(computed_size!={19'd0,total_size} || file_bad || utf_remaining!=0 ||
                       (body_started && (event_byte!=0 || event_number!=parsed_count))) begin
                        result_valid<=1;result_status<=3;state<=IDLE;
                    end else if(!body_started && total_size>14)begin body_started<=1;state<=REQUEST;end
                    else state<=COMMIT;
                end
                COMMIT: if(sample_tick) begin
                    active_bank<=!active_bank;active_valid<=1;active_size<=total_size;
                    active_events<=parsed_count;active_tempo<=parsed_tempo;active_ppq<=parsed_ppq;
                    active_name_length<=parsed_name_length;active_end_tick<=max_end;
                    active_version<=active_version+16'd1;uploading<=0;
                    result_valid<=1;result_status<=0;state<=IDLE;
                end
                default:state<=IDLE;
            endcase
        end
    end
endmodule


