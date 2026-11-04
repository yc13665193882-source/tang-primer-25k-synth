`timescale 1ns/1ps
// Eight-lane raster observer. Only two current and two prefetched row words;
// no framebuffer, multiplier, or connection to the live audio event path.
module challenge_display_u1 (
    input wire clk_audio,rst_n,
    input wire [4:0] scan_row,
    input wire prefetch_next,
    input wire [5:0] column,
    input wire [7:0] keys_down,
    input wire [255:0] status,
    output wire row_valid,
    input wire row_ready,
    output wire [6:0] row_index,
    input wire row_result_valid,
    input wire [15:0] row_data,
    output wire [7:0] pixel_top,pixel_bottom
);
    reg [2:0] fetch_state;
    reg [4:0] fetch_row,visible_row,loaded_row;
    reg loaded_valid,visible_valid;
    reg [15:0] pending_top,pending_bottom,visible_top,visible_bottom;
    assign row_valid=fetch_state==1 || fetch_state==3;
    assign row_index={1'b0,(fetch_state==3),fetch_row};
    always @(posedge clk_audio or negedge rst_n)begin
        if(!rst_n)begin
            fetch_state<=0;fetch_row<=0;visible_row<=0;loaded_row<=0;
            loaded_valid<=0;visible_valid<=0;pending_top<=0;pending_bottom<=0;visible_top<=0;visible_bottom<=0;
        end else begin
            if(fetch_state==0)begin
                if(!visible_valid || scan_row!=visible_row)begin
                    if(loaded_valid && loaded_row==scan_row)begin
                        visible_row<=scan_row;visible_top<=pending_top;visible_bottom<=pending_bottom;
                        visible_valid<=1;loaded_valid<=0;
                    end else begin fetch_row<=scan_row;fetch_state<=1;end
                end else if(prefetch_next)begin fetch_row<=scan_row+5'd1;fetch_state<=1;end
            end
            if(fetch_state==1 && row_ready)fetch_state<=2;
            if(fetch_state==2 && row_result_valid)begin pending_top<=row_data;fetch_state<=3;end
            if(fetch_state==3 && row_ready)fetch_state<=4;
            if(fetch_state==4 && row_result_valid)begin
                pending_bottom<=row_data;loaded_row<=fetch_row;loaded_valid<=1;fetch_state<=0;
                if(fetch_row==scan_row)begin
                    visible_row<=fetch_row;visible_top<=pending_top;visible_bottom<=row_data;
                    visible_valid<=1;loaded_valid<=0;
                end
            end
        end
    end
    // Small serial percentage division; raw score remains device-owned. This
    // is display formatting only and runs when settled points/count changes.
    // <=512 notes and <=512000 raw points; divisor starts at notes*10*64.
    // One extended subtract supplies both borrow/comparison and remainder.
    reg [18:0] observed_points,remainder;
    reg [9:0] observed_notes;
    reg [18:0] divisor;
    reg [6:0] quotient;
    reg [2:0] divide_bit;
    reg [1:0] divide_state;
    reg [6:0] percent_work;
    reg [3:0] hundreds,tens,units,tens_work;
    wire [18:0] denominator=({9'd0,status[241:232]}<<3)+({9'd0,status[241:232]}<<1);
    wire [19:0] divide_difference={1'b0,remainder}-{1'b0,divisor};
    wire take_bit=!divide_difference[19];
    wire [6:0] quotient_next={quotient[5:0],take_bit};
    always @(posedge clk_audio or negedge rst_n)begin
        if(!rst_n)begin
            observed_points<=0;observed_notes<=0;remainder<=0;divisor<=0;quotient<=0;divide_bit<=0;
            divide_state<=0;percent_work<=0;hundreds<=0;tens<=0;units<=0;tens_work<=0;
        end else case(divide_state)
            0:if(observed_points!=status[226:208] || observed_notes!=status[241:232])begin
                observed_points<=status[226:208];observed_notes<=status[241:232];
                remainder<=status[226:208];divisor<=denominator<<6;quotient<=0;divide_bit<=6;
                if(status[241:232]!=0)divide_state<=1;
                else begin hundreds<=0;tens<=0;units<=0;end
            end
            1:begin
                if(take_bit)remainder<=divide_difference[18:0];
                quotient<=quotient_next;divisor<=divisor>>1;divide_bit<=divide_bit-1'b1;
                if(divide_bit==0)begin
                    percent_work<=quotient_next>=100 ? quotient_next-7'd100 : quotient_next;
                    hundreds<=quotient_next>=100 ? 4'd1 : 4'd0;tens_work<=0;divide_state<=2;
                end
            end
            2:if(percent_work>=10)begin percent_work<=percent_work-7'd10;tens_work<=tens_work+1'b1;end
              else begin tens<=tens_work;units<=percent_work[3:0];divide_state<=0;end
            default:divide_state<=0;
        endcase
    end
    function [14:0] digit;
        input [3:0] n;
        begin case(n)
            0:digit=15'b111_101_101_101_111;1:digit=15'b010_110_010_010_111;
            2:digit=15'b110_001_010_100_111;3:digit=15'b110_001_010_001_110;
            4:digit=15'b101_101_111_001_001;5:digit=15'b111_100_110_001_110;
            6:digit=15'b011_100_111_101_111;7:digit=15'b111_001_010_010_010;
            8:digit=15'b111_101_111_101_111;9:digit=15'b111_101_111_001_110;
            default:digit=0;
        endcase end
    endfunction
    function glyph_dot;
        input [14:0] glyph;
        input [2:0] y,x;
        reg [2:0] row;
        begin
            case(y)
                0:row=glyph[14:12];1:row=glyph[11:9];2:row=glyph[8:6];
                3:row=glyph[5:3];default:row=glyph[2:0];
            endcase
            case(x)
                0:glyph_dot=row[2];1:glyph_dot=row[1];2:glyph_dot=row[0];
                default:glyph_dot=1'b0;
            endcase
        end
    endfunction
    // Coordinates are local and settle before the remote countdown value.
    // Select the ten candidate digit dots first, then the late reason digit.
    function countdown_dot;
        input [3:0] n;
        input [2:0] y,x;
        reg [9:0] dots;
        begin
            case({y,x})
                6'd0:dots=10'b1110111101;
                6'd1:dots=10'b1111101111;
                6'd2:dots=10'b1111110001;
                6'd8:dots=10'b1101110011;
                6'd9:dots=10'b0000000010;
                6'd10:dots=10'b1110011101;
                6'd16:dots=10'b1101110001;
                6'd17:dots=10'b1111111110;
                6'd18:dots=10'b1101010001;
                6'd24:dots=10'b0101000101;
                6'd25:dots=10'b0010000010;
                6'd26:dots=10'b1101111001;
                6'd32:dots=10'b1101101111;
                6'd33:dots=10'b1111101111;
                6'd34:dots=10'b0101010111;
                default:dots=0;
            endcase
            countdown_dot=n<10 ? dots[n] : 1'b0;
        end
    endfunction
    function [7:0] paint;
        input [5:0] y,x;
        input [15:0] masks;
        input [7:0] keys;
        input [7:0] phase,reason;
        input [2:0] grade;
        input [3:0] h,t,u;
        reg [7:0] p;
        reg center_dot;
        reg [14:0] glyph;
        reg [3:0] numeric_digit;
        reg [2:0] gx,gy;
        reg [5:0] glyph_x,glyph_y;
        begin
            p=0;center_dot=0;glyph=0;gx=0;gy=0;glyph_x=0;glyph_y=0;numeric_digit=reason[3:0];
            if(y<5)case(x[5:2])
                2:numeric_digit=h;3:numeric_digit=t;default:numeric_digit=u;
            endcase
            // Full screen time mapping: row63 is now, row0 is +1968.75 ms.
            if(x[2:0]==0)p={3'd3,5'd3};
            if(masks[8+x[5:3]] && x[2:0]>=3 && x[2:0]<=4)p={3'd3,5'd22};
            if(masks[x[5:3]] && x[2:0]>=1 && x[2:0]<=6)p={3'd6,5'd31};
            if(y==63)p=keys[x[5:3]] ? {3'd2,5'd31} : {3'd1,5'd12};
            // A small header overlays distant preview only, leaving judgement
            // line and all eight current lanes visible. Score is 000..100%.
            if(y<5)begin
                p=0;gy=y[2:0];gx={1'b0,x[1:0]};
                case(x[5:2])
                    0:glyph=15'b111_100_100_100_111; // C
                    2,3,4:glyph=digit(numeric_digit);
                    6:glyph=15'b101_001_010_100_101; // percent
                    default:glyph=0;
                endcase
                if(gx<3 && glyph_dot(glyph,gy,gx))p={3'd1,5'd31};
                if(x>=48)p=grade==1 ? {3'd2,5'd31} : grade==2 ? {3'd5,5'd31} :
                    grade>=3 ? {3'd4,5'd31} : 8'd0;
            end
            if(y>=25 && y<35 && x>=28 && x<34 && phase!=3)begin
                glyph_y=y-6'd25;glyph_x=x-6'd28;gy=glyph_y[3:1];gx=glyph_x[3:1];
                case(phase)
                    1:center_dot=glyph_dot(15'b111_100_110_100_111,gy,gx);
                    2:center_dot=countdown_dot(reason[3:0],gy,gx);
                    4:center_dot=glyph_dot(15'b110_101_110_100_100,gy,gx);
                    5:center_dot=glyph_dot(15'b111_100_110_100_100,gy,gx);
                    6:center_dot=glyph_dot(15'b101_101_010_101_101,gy,gx);
                    default:center_dot=0;
                endcase
                if(center_dot)p={phase==6 ? 3'd4 : 3'd1,5'd31};
            end
            paint=p;
        end
    endfunction
    wire [15:0] top_mask=visible_valid && visible_row==scan_row ? visible_top : 16'd0;
    wire [15:0] bottom_mask=visible_valid && visible_row==scan_row ? visible_bottom : 16'd0;
    assign pixel_top=paint({1'b0,scan_row},column,top_mask,keys_down,status[7:0],status[15:8],status[251:249],hundreds,tens,units);
    assign pixel_bottom=paint({1'b1,scan_row},column,bottom_mask,keys_down,status[7:0],status[15:8],status[251:249],hundreds,tens,units);
endmodule


