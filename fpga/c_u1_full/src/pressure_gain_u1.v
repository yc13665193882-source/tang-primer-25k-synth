`timescale 1ns/1ps
// C gain-only control: no audio arithmetic here; stereo sample multiply is downstream.
module pressure_gain_u1 #(
    parameter integer GAIN_PER_CODE=50,
    parameter integer SLEW_PER_FRAME=256
)(
    input wire clk_audio,rst_n,
    input wire [11:0] adc_data,
    input wire adc_valid,sample_tick,
    input wire [15:0] minimum_gain_q15,master_gain_q15,
    input wire [11:0] deadzone_codes,
    output reg calibrated,
    output reg [11:0] baseline,
    output reg [15:0] target_gain_q15,gain_q15
);
    reg [4:0] warm_count;
    reg [5:0] calibration_count;
    reg [17:0] calibration_sum;
    wire [17:0] next_sum=calibration_sum+{6'd0,adc_data};
    wire [11:0] delta=adc_data>baseline ? adc_data-baseline : 12'd0;
    reg [11:0] delta_d1,delta_d2,filtered_delta;
    wire [11:0] median_delta=delta>delta_d1 ?
        (delta_d1>delta_d2 ? delta_d1 : (delta>delta_d2 ? delta_d2 : delta)) :
        (delta>delta_d2 ? delta : (delta_d1>delta_d2 ? delta_d2 : delta_d1));
    // Register each control arithmetic step. Deadzone subtraction, constant
    // scaling and floor addition otherwise formed one long path from UART
    // parameter registers. The three extra clocks are <40ns at 76.8MHz.
    reg [11:0] force_code;
    reg [15:0] floor_d1,floor_d2;
    reg [31:0] scaled_force,mapped_gain;
    reg [15:0] pressure_target;
    wire [15:0] master=master_gain_q15>32768 ? 16'd32768 : master_gain_q15;
    // Control-rate exact product, serial over 16 clocks (<0.23us per update).
    // Audio is multiplied only by the separate stereo pipeline.
    reg [31:0] multiplicand,accumulator;
    reg [15:0] multiplier;
    reg [4:0] math_left;
    wire [31:0] product_sum=accumulator+(multiplier[0] ? multiplicand : 32'd0);
    always @(posedge clk_audio or negedge rst_n)begin
        if(!rst_n)begin
            warm_count<=0;calibration_count<=0;calibration_sum<=0;calibrated<=0;baseline<=0;
            delta_d1<=0;delta_d2<=0;filtered_delta<=0;pressure_target<=2048;
            force_code<=0;floor_d1<=2048;floor_d2<=2048;scaled_force<=0;mapped_gain<=2048;
            multiplicand<=0;accumulator<=0;multiplier<=0;math_left<=0;
            target_gain_q15<=2048;gain_q15<=2048;
        end else begin
            if(adc_valid)begin
                if(warm_count<16)warm_count<=warm_count+1'b1;
                else if(!calibrated)begin
                    calibration_sum<=next_sum;
                    if(calibration_count==63)begin baseline<=next_sum[17:6];calibrated<=1;end
                    else calibration_count<=calibration_count+1'b1;
                end else begin delta_d2<=delta_d1;delta_d1<=delta;filtered_delta<=median_delta;end
            end
            force_code<=filtered_delta>deadzone_codes ? filtered_delta-deadzone_codes : 12'd0;
            floor_d1<=minimum_gain_q15;
            scaled_force<=force_code*GAIN_PER_CODE;floor_d2<=floor_d1;
            mapped_gain<={16'd0,floor_d2}+scaled_force;
            pressure_target<=mapped_gain>=32768 ? 16'd32768 : mapped_gain[15:0];
            if(math_left==0)begin
                multiplicand<={16'd0,pressure_target};multiplier<=master;accumulator<=0;math_left<=16;
            end else begin
                accumulator<=product_sum;multiplicand<=multiplicand<<1;multiplier<=multiplier>>1;math_left<=math_left-5'd1;
                if(math_left==1)target_gain_q15<=product_sum[30:15];
            end
            if(sample_tick)begin
                if(gain_q15<target_gain_q15)gain_q15<=target_gain_q15-gain_q15<=SLEW_PER_FRAME ? target_gain_q15 : gain_q15+SLEW_PER_FRAME;
                else if(gain_q15>target_gain_q15)gain_q15<=gain_q15-target_gain_q15<=SLEW_PER_FRAME ? target_gain_q15 : gain_q15-SLEW_PER_FRAME;
            end
        end
    end
endmodule


