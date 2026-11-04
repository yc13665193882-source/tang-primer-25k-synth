
# C integration: PLL selection 2, exact nominal 76.8 MHz from 50 MHz.
create_clock -name clk_in -period 20 -waveform {0 10} [get_ports {clk_in}]
create_generated_clock -name clk_audio -source [get_ports {clk_in}] -multiply_by 192 -divide_by 125 [get_pins {u_audio_clock_gen/u_plla/CLKOUT0}]
# Register-to-pin budget only; external PCM5102A timing still needs measurement.
set_max_delay 10 -from [get_clocks {clk_audio}] -to [get_ports {i2s_bclk i2s_lrck i2s_din}]
# Keys are asynchronous. This excludes only the input-to-first-register paths;
# the key_sync1 -> key_sync2 path remains timed by clk_audio.
set_false_path -from [get_ports {key_i[0] key_i[1] key_i[2] key_i[3] key_i[4] key_i[5] key_i[6] key_i[7]}]


# Async UART/CTS input to first synchronizer stage only; synchronizer chains
# remain timed on clk_audio. Appended only for the C_COMM_U1 build.
set_false_path -from [get_ports {comm_rx_i comm_tx_ready_n_i}]
set_max_delay 10 -from [get_clocks {clk_audio}] -to [get_ports {comm_tx_o comm_rx_ready_n_o}]

# Only async pads -> first synchronization flops are excluded.
set_false_path -from [get_ports {enc_a_i enc_b_i}] -to [get_pins {u_panel/u_encoder_sync/sync1*/D}]
set_false_path -from [get_ports {s1_i s2_i}] -to [get_pins {u_panel/u_button_sync/sync1*/D}]

# Real HUB75E outputs are timed from the shared audio clock to pads.
set_max_delay 10 -from [get_clocks {clk_audio}] -to [get_ports {hub_r1 hub_g1 hub_b1 hub_r2 hub_g2 hub_b2 hub_row[0] hub_row[1] hub_row[2] hub_row[3] hub_row[4] hub_clk hub_lat hub_oe_n}]

# FULL-02 implementation guard band. Physical PLL remains 76.8 MHz.
# Reserve 0.65 ns of setup budget beyond the specified clock period. This
# tightens all internal audio-clock paths; it does not waive any timing path.
# 13.020833 - 0.65 = 12.370833 ns (~80.835 MHz equivalent path budget).
# Based on Gowin SUG940-2.0 section 5.2.4 (SDK-local official manual).
set_clock_uncertainty 0.65 -setup -from [get_clocks {clk_audio}]

