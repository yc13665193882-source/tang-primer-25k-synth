`timescale 1ns/1ps
// Fractional clock enables: 76.8MHz / 921600 = 83 1/3 clocks per bit.
// CTS is active low and sampled only before starting a byte. Once started,
// all ten bits complete even if CTS rises. RX/CTS each have two synchronizers.
module cc_uart_u1 #(
    parameter integer CLK_HZ=76800000,
    parameter integer BAUD=921600
)(
    input wire clk_audio, rst_n,
    input wire rx_i, tx_ready_n_i,
    input wire tx_valid,
    input wire [7:0] tx_data,
    output wire tx_ready,
    output reg tx_o,
    output reg rx_valid,
    output reg [7:0] rx_data,
    output reg framing_error,
    output wire cts_paused
);
    reg rx_meta, rx_sync, cts_meta, cts_sync;
    reg [31:0] tx_phase, rx_phase;
    reg [3:0] tx_bit, rx_bit;
    reg tx_busy, rx_busy;
    reg [9:0] tx_shift;
    reg [7:0] rx_shift;
    assign cts_paused=cts_sync;
    assign tx_ready=!tx_busy && !cts_sync;
    always @(posedge clk_audio or negedge rst_n) begin
        if(!rst_n) begin
            rx_meta<=1;rx_sync<=1;cts_meta<=1;cts_sync<=1;
            tx_phase<=0;rx_phase<=0;tx_bit<=0;rx_bit<=0;
            tx_busy<=0;rx_busy<=0;tx_shift<=10'h3ff;rx_shift<=0;
            tx_o<=1;rx_valid<=0;rx_data<=0;framing_error<=0;
        end else begin
            rx_meta<=rx_i;rx_sync<=rx_meta;
            cts_meta<=tx_ready_n_i;cts_sync<=cts_meta;
            rx_valid<=0;framing_error<=0;
            if(!tx_busy) begin
                tx_o<=1;
                if(tx_valid && !cts_sync) begin
                    tx_shift<={1'b1,tx_data,1'b0};tx_o<=0;
                    tx_phase<=0;tx_bit<=0;tx_busy<=1;
                end
            end else if(tx_phase >= CLK_HZ-BAUD) begin
                tx_phase<=tx_phase-(CLK_HZ-BAUD);
                if(tx_bit==9) begin tx_busy<=0;tx_o<=1;end
                else begin tx_shift<={1'b1,tx_shift[9:1]};tx_o<=tx_shift[1];tx_bit<=tx_bit+1'b1;end
            end else tx_phase<=tx_phase+BAUD;

            if(!rx_busy) begin
                if(!rx_sync) begin rx_busy<=1;rx_phase<=CLK_HZ/2;rx_bit<=0;end
            end else if(rx_phase >= CLK_HZ-BAUD) begin
                rx_phase<=rx_phase-(CLK_HZ-BAUD);
                if(rx_bit==0) begin
                    if(rx_sync) rx_busy<=0; // reject a short start glitch
                    else rx_bit<=1;
                end else if(rx_bit<=8) begin
                    rx_shift[rx_bit-1'b1]<=rx_sync;rx_bit<=rx_bit+1'b1;
                end else begin
                    rx_busy<=0;
                    if(rx_sync) begin rx_data<=rx_shift;rx_valid<=1;end
                    else framing_error<=1;
                end
            end else rx_phase<=rx_phase+BAUD;
        end
    end
endmodule


