`timescale 1ns/1ps
// A 1024-byte ring retains an incomplete candidate AND subsequent good frames.
// The read port is synchronous; no 1024-way combinational RAM mux. No payload
// byte, including A5 5A, commits a command before the final CRC has passed.
module cc_frame_full_u1 #(
    parameter integer CLK_HZ=76800000,
    parameter integer TIMEOUT_CYCLES=CLK_HZ/10
)(
    input wire clk_audio,rst_n,
    input wire byte_valid,
    input wire [7:0] byte_data,
    output reg rx_ready_n,
    output reg frame_valid,
    input wire frame_ready,
    output reg [7:0] frame_type,
    output reg [15:0] frame_seq,frame_len,frame_crc,
    output reg [95:0] payload_head,
    output reg [31:0] payload_digest,
    input wire [8:0] payload_address,
    output wire [7:0] payload_data,
    output reg [31:0] crc_errors,overflows,timeouts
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


    reg [7:0] memory [0:1023];
    reg [10:0] write_ptr,base_ptr;
    wire [10:0] used=write_ptr-base_ptr;
    reg [9:0] read_addr;
    reg [7:0] read_data;
    reg [9:0] index;
    reg [15:0] length,crc;
    reg [7:0] crc_low;
    reg [31:0] payload_crc;
    assign payload_data=read_data;
    function [31:0] digest_byte;
        input [31:0] old;input [7:0] value;
        reg [31:0] c;integer i;
        begin c=old^{24'd0,value};for(i=0;i<8;i=i+1)c=c[0] ? (c>>1)^32'hedb88320 : c>>1;digest_byte=c;end
    endfunction
    reg [1:0] state;
    reg [31:0] incomplete_cycles;
    wire blocked=used>=11'd896;
    // RAM contents do not need reset; valid pointer range defines readable data.
    always @(posedge clk_audio) begin
        if(byte_valid && used<1024) memory[write_ptr[9:0]]<=byte_data;
        read_data<=memory[frame_valid ? base_ptr[9:0]+10'd8+{1'b0,payload_address} : read_addr];
    end
    always @(posedge clk_audio or negedge rst_n) begin
        if(!rst_n) begin
            write_ptr<=0;base_ptr<=0;read_addr<=0;index<=0;state<=0;
            frame_valid<=0;frame_type<=0;frame_seq<=0;frame_len<=0;frame_crc<=0;
            payload_head<=0;length<=0;crc<=16'hffff;crc_low<=0;
            crc_errors<=0;overflows<=0;timeouts<=0;incomplete_cycles<=0;
            rx_ready_n<=1;payload_digest<=0;payload_crc<=32'hffffffff;
        end else begin
            // Register the pad output; 128 spare byte slots cover this one
            // clock delay and any byte already started by the peer.
            rx_ready_n<=blocked;
            if(byte_valid) begin
                if(used<1024) write_ptr<=write_ptr+1'b1;
                else overflows<=overflows+1'b1;
            end
            if(frame_valid) begin
                incomplete_cycles<=0;
                if(frame_ready) begin
                    base_ptr<=base_ptr+frame_len+11'd10;frame_valid<=0;state<=0;index<=0;
                end
            end else if(index!=0 && used<=index && !blocked &&
                        incomplete_cycles>=TIMEOUT_CYCLES-1) begin
                // Abandon just the failed SOF; keep the ring's remaining bytes.
                base_ptr<=base_ptr+(used>=2 ? 11'd2 : 11'd1);index<=0;state<=0;
                incomplete_cycles<=0;timeouts<=timeouts+1'b1;
            end else begin
                if(index!=0 && !blocked) incomplete_cycles<=incomplete_cycles+1'b1;
                else if(index==0) incomplete_cycles<=0;
                case(state)
                    0: if(used>index) begin read_addr<=base_ptr[9:0]+index;state<=1;end
                    1: state<=2;
                    2: begin
                        state<=0;
                        if(index==0) begin
                            crc<=16'hffff;length<=0;payload_head<=0;payload_crc<=32'hffffffff;
                            if(read_data==8'ha5) index<=1;
                            else base_ptr<=base_ptr+1'b1;
                        end else if(index==1) begin
                            if(read_data==8'h5a) index<=2;
                            else begin base_ptr<=base_ptr+1'b1;index<=0;end
                        end else if(index==2 && read_data!=1) begin
                            base_ptr<=base_ptr+11'd2;index<=0;
                        end else if(index==7 && (read_data>2 || (read_data==2 && length[7:0]!=0))) begin
                            base_ptr<=base_ptr+11'd2;index<=0;
                        end else if(index==9+length) begin
                            if({read_data,crc_low}==crc) begin
                                frame_valid<=1;frame_len<=length;frame_crc<=crc;
                                payload_digest<=payload_crc^32'hffffffff;
                            end else begin
                                crc_errors<=crc_errors+1'b1;base_ptr<=base_ptr+11'd2;
                            end
                            index<=0;incomplete_cycles<=0;
                        end else begin
                            if(index>=2 && index<8+length) crc<=cc_crc_byte(crc,read_data);
                            // Header bytes count before LEN is known as well.
                            if(index>=2 && index<=7) crc<=cc_crc_byte(crc,read_data);
                            case(index)
                                3: frame_type<=read_data;
                                4: frame_seq[7:0]<=read_data;
                                5: frame_seq[15:8]<=read_data;
                                6: length[7:0]<=read_data;
                                7: length[15:8]<=read_data;
                                default: begin end
                            endcase
                            if(index>=8 && index<8+length)payload_crc<=digest_byte(payload_crc,read_data);
                            if(index>=8 && index<20 && index<8+length)
                                payload_head[(index-8)*8 +: 8]<=read_data;
                            if(index==8+length) crc_low<=read_data;
                            index<=index+1'b1;
                        end
                    end
                    default: state<=0;
                endcase
            end
        end
    end
endmodule


