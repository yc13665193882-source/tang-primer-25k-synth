`timescale 1ns/1ps
// POST03 bounded, frozen challenge query. Exactly one semantic reply per request.
// The core owns the captured status and grid; this module stores only metadata.
module challenge_query_u1 (
    input wire clk_audio,rst_n,
    input wire request_valid,
    output wire request_ready,
    input wire [15:0] request_length,
    input wire [31:0] request_head,
    output reg response_valid,
    input wire response_ready,
    output reg [7:0] response_status,
    output reg [127:0] response_head,
    output wire capture_valid,
    input wire capture_ready,capture_done,
    input wire [255:0] captured_status,
    input wire [31:0] frame_id,
    input wire [7:0] keymap_revision,
    input wire [1:0] score_selection,
    input wire [15:0] score_version,tempo_bpm,tempo_scale_q8,ppq,
    output wire row_valid,
    input wire row_ready,
    output wire [6:0] row_index,
    input wire row_result_valid,
    input wire [15:0] row_data
);
    reg [2:0] state;
    reg have_snapshot;
    reg [15:0] token;
    reg [7:0] page;
    reg [2:0] word_number;
    reg [6:0] row_number;
    reg [31:0] captured_frame;
    reg [95:0] metadata;
    function [6:0] first_row;
        input [7:0] page_value;
        begin case(page_value)
            5:first_row=0;6:first_row=6;7:first_row=12;8:first_row=18;
            9:first_row=24;10:first_row=30;11:first_row=36;12:first_row=42;
            13:first_row=48;14:first_row=54;15:first_row=60;
            default:first_row=64;
        endcase end
    endfunction
    assign request_ready=state==0 && !response_valid;
    assign capture_valid=state==1;
    assign row_valid=state==4 && row_number<64;
    assign row_index={1'b1,row_number[5:0]};
    always @(posedge clk_audio or negedge rst_n)begin
        if(!rst_n)begin
            state<=0;have_snapshot<=0;token<=0;page<=0;word_number<=0;row_number<=0;
            captured_frame<=0;metadata<=0;response_valid<=0;response_status<=0;response_head<=0;
        end else begin
            if(response_valid && response_ready)response_valid<=0;
            case(state)
                0:if(request_valid && request_ready)begin
                    page<=request_head[15:8];response_head<=0;response_status<=0;
                    if(request_length!=4 || request_head[7:0]>1 || request_head[15:8]>15 ||
                        (request_head[7:0]==0 && request_head[31:8]!=0))begin
                        response_valid<=1;response_status<=3;
                        response_head<={96'd0,token,request_head[15:8],8'd3};
                    end else if(request_head[7:0]==0)state<=1;
                    else if(!have_snapshot || request_head[31:16]!=token)begin
                        response_valid<=1;response_status<=1;
                        response_head<={96'd0,token,request_head[15:8],8'd1};
                    end else state<=3;
                end
                1:if(capture_ready)begin
                    // Core freezes status/front at this handshake, before RAM
                    // copy completion. Metadata must use that same instant.
                    captured_frame<=frame_id;
                    metadata<={16'd0,ppq,tempo_scale_q8,tempo_bpm,score_version,6'd0,score_selection,keymap_revision};
                    state<=2;
                end
                2:if(capture_done)begin
                    token<=token+16'd1;have_snapshot<=1;
                    state<=3;
                end
                3:begin
                    response_head[31:0]<={token,page,8'd0};
                    if(page<5)begin
                        case(page)
                            // schema, page count, session, capture frame, grid generation, rows
                            0:response_head[127:32]<={16'd64,captured_status[47:32],captured_frame,captured_status[31:16],8'd16,8'd1};
                            1:response_head[127:32]<=captured_status[95:0];
                            2:response_head[127:32]<=captured_status[191:96];
                            3:response_head[127:32]<={32'd0,captured_status[255:192]};
                            4:response_head[127:32]<=metadata;
                            default:response_head[127:32]<=0;
                        endcase
                        response_valid<=1;state<=0;
                    end else begin
                        // Six little-endian row words per page; last page has four.
                        row_number<=first_row(page);word_number<=0;state<=4;
                    end
                end
                4:if(row_number>=64)begin response_valid<=1;state<=0;end
                  else if(row_ready)state<=5;
                5:if(row_result_valid)begin
                    response_head[32+word_number*16 +: 16]<=row_data;
                    if(word_number==5)begin response_valid<=1;state<=0;end
                    else begin word_number<=word_number+1'b1;row_number<=row_number+1'b1;state<=4;end
                end
                default:state<=0;
            endcase
        end
    end
endmodule


