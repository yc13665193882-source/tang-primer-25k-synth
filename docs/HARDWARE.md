# 硬件与接线

适用版本：HOLD01-VOICE8-J6，FPGA 1.8。数字端口与电气配置以 [board.cst](../fpga/c_u1_full/src/board.cst) 为准，时序约束见 [board.sdc](../fpga/c_u1_full/src/board.sdc)。

表中的 **Dock 接口**是开发板连接器和针号，例如 `J6-6`；**FPGA 球位**是芯片封装引脚，例如 `J5`。两者含义不同。

## 硬件组成

| 部件 | 用途 |
|---|---|
| Tang Primer 25K 核心板与 Dock | FPGA 主板；目标器件 `GW5A-LV25MG121NC1/I0`，版本 A |
| PCM5102A I2S DAC 模块 | 双声道音频输出，连接有源音响或带线路输入的功放 |
| ST034 八键模块 | K1～K8，按下低有效 |
| 压力传感器及模拟输出模块 | 连续控制音量；原样机使用 RFP602 配套模块 |
| A/B 增量式旋转编码器 | 弯音、菜单调节和选曲 |
| 64×64 HUB75E LED 屏 | 波形、频谱和练习显示 |
| ESP32-C3 | UART 桥接、Wi-Fi 网页和录音、BLE 控制 |
| Android 手机或带浏览器的设备 | 参数控制、练习和录音管理 |

本目录提供已验证工程的接线定义，不包含可编辑 PCB 制造工程。

## 供电和共地

- 数字信号按 CST 使用 3.3 V 电平。Dock 与 ESP 分别供电时仍需连接 GND。
- HUB75E 屏使用独立的合适电源，并与 Dock 共地。
- Dock **J3-11 是 5 V，J3-12 是 GND**；J3 没有 3.3 V 电源针。J4/J5/J6 的 1/2 脚为 3.3 V，3/4 脚为 GND。
- PCM5102A 模块的供电端定义随模块版本变化。原样机使用的芯路城模块 VIN 接 5 V，A3V3 输出端留空；其他模块按其供电规格连接。
- 压力输入采用 ADC 单端 0～1 V 配置。接入前测量模拟输出范围；不能把 3.3 V 数字输出直接接到 ADC 正端。

## I2S 音频

| FPGA 信号 | Dock 接口 | FPGA 球位 | PCM5102A |
|---|---|---|---|
| `i2s_bclk` | J3-5 | K4 | BCLK |
| `i2s_lrck` | J3-7 | G1 | LRCK / LCK |
| `i2s_din` | J3-9 | L3 | DIN |
| GND | Dock GND | — | GND |

设计使用标准 I2S：标称 LRCK 48 kHz、BCLK 3.072 MHz，每声道 32 bit 时隙，24 bit 有效音频。该工程不输出 MCLK。

## 八个琴键

| 琴键 | RTL 信号 | Dock 接口 | FPGA 球位 |
|---|---|---|---|
| K1 | `key_i[0]` | J3-23 | H4 |
| K2 | `key_i[1]` | J3-24 | G4 |
| K3 | `key_i[2]` | J3-25 | H2 |
| K4 | `key_i[3]` | J3-26 | H1 |
| K5 | `key_i[4]` | J3-27 | J7 |
| K6 | `key_i[5]` | J3-28 | K7 |
| K7 | `key_i[6]` | J3-29 | L8 |
| K8 | `key_i[7]` | J3-30 | L7 |

八键使用内部上拉，按下为低、松开为高。板载 S1/S2 是另外两个控制按钮，不属于这八个琴键。

## 编码器与板载按钮

| 信号 | 接法 | FPGA 球位 |
|---|---|---|
| 编码器 A / `enc_a_i` | J6-6 | J5 |
| 编码器 B / `enc_b_i` | J6-8 | H7 |
| 编码器公共端 C | J6-3 或 J6-4 GND | — |
| 板载 S1 / `s1_i` | 使用 Dock 自带按钮 | H11 |
| 板载 S2 / `s2_i` | 使用 Dock 自带按钮 | H10 |

编码器输入上拉，公共端接地。S1/S2 按下高有效、内部下拉。**本版编码器接 J6-6/8；旧 J3-6/8 编码器接法已弃用。**

## 压力 ADC

| 模拟信号 | Dock 接口 | FPGA 球位 |
|---|---|---|
| 压力模块 AO，ADC 正端 | J3-36 | J8 / IOT56A |
| ADC 负端接 GND | J3-35 | K8 / IOT56B |

ADC 使用片内模拟输入，由 CST 的 `USE_ADC_SRC bus0 IOT56` 绑定。J8/K8 是球位，不能按普通数字 GPIO 使用。原样机直接接入 AO 的前提是已实测其电压处于 0～1 V 范围。

## ESP32-C3 四线 UART

| FPGA 信号 | Dock 接口 / 球位 | ESP32-C3 | 方向 |
|---|---|---|---|
| `comm_tx_o` | J3-1 / K2 | GPIO4 RX | FPGA → ESP |
| `comm_rx_i` | J3-2 / K1 | GPIO5 TX | ESP → FPGA |
| `comm_rx_ready_n_o` | J3-3 / L1 | GPIO6 CTS | FPGA 允许 ESP 发送，低有效 |
| `comm_tx_ready_n_i` | J3-4 / L2 | GPIO7 RTS | ESP 允许 FPGA 发送，低有效 |
| GND | Dock GND | GND | 共地 |

固件 UART1 默认波特率 921600。ESP 的 USB 烧录/日志接口与上述 FPGA 业务 UART 分开，串口日志为 115200。

## HUB75E 屏

| 屏信号 | RTL 信号 | Dock 接口 | FPGA 球位 |
|---|---|---|---|
| R1 | `hub_r1` | J4-12 | G10 |
| G1 | `hub_g1` | J4-11 | G11 |
| B1 | `hub_b1` | J4-10 | D10 |
| R2 | `hub_r2` | J4-8 | B10 |
| G2 | `hub_g2` | J4-7 | B11 |
| B2 | `hub_b2` | J4-6 | C10 |
| A | `hub_row[0]` | J5-12 | A10 |
| B | `hub_row[1]` | J5-11 | A11 |
| C | `hub_row[2]` | J5-10 | E10 |
| D | `hub_row[3]` | J5-9 | E11 |
| E | `hub_row[4]` | J4-5 | C11 |
| CLK | `hub_clk` | J5-8 | L11 |
| LAT / STB | `hub_lat` | J5-7 | K11 |
| OE | `hub_oe_n` | J5-6 | K5 |

屏的逻辑地与 Dock 共地；屏电源使用独立供电线。这里按信号名列出接线，转接线与屏接口的针脚朝向需对应。

## 上电前核对

1. 确认编译器件为 25K 版本 A，下载的是本目录八声部工程生成的位流。
2. 核对 I2S 在 J3、编码器在 J6；J4/J5 保留给 HUB75E。
3. 核对供电、共地、八键极性与压力 AO 电压范围。
4. 将音响音量调低，先验证单键和音量控制，再进行满载测试。
