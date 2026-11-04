# Tang Primer 25K 实时合成电子乐器

基于 Sipeed Tang Primer 25K 的 FPGA 实时音频合成项目。FPGA 逐样本计算八声部音频，经 I2S 输出到 PCM5102A；八个琴键、压力传感器和编码器用于演奏，HUB75E 屏显示波形、频谱和练习指引，ESP32-C3 提供网页、Android 控制和录音回传。

本目录对应 **HOLD01-VOICE8-J6** 八声部版本：FPGA **1.8**、ESP **HOLD01-20261101**、网页 **2026.11.01-r33**、Android **r33**。FPGA 源码取自该交付包实际使用的 Gowin 工程，软件取自同包冻结快照。

由 **The Professionals（专业人士分队）** 发布，原创代码采用 [MIT License](LICENSE)。第三方组件保留各自许可，见 [许可范围](LICENSE_STATUS.md) 和 [第三方声明](THIRD_PARTY_NOTICES.md)。FPGA 构建前需按 [Gowin IP 准备](docs/GOWIN_IP.md) 在本机生成 ADC 包装文件。

## 功能与参数

| 项目 | HOLD01 配置 |
|---|---|
| FPGA | `GW5A-LV25MG121NC1/I0`，器件版本 A |
| 音频核心 | 8 声部，每声部 32 个独立加法分量，共 256 分量 |
| 时钟与采样 | 音频时钟标称 76.8 MHz；I2S 标称 48 kHz、24 bit、双声道 |
| 音色与效果 | 基础波形、钢琴风格、管风琴；延迟、合唱、混响 |
| 演奏输入 | 八键选音、压力音量、编码器弯音/菜单、板载 S1/S2 |
| 按键保持 | 点按保持、再次点按释放、关闭全部释放；进入挑战自动关闭 |
| 显示 | 64×64 HUB75E，波形、频谱、XY 和练习/挑战指引 |
| 手机连接 | ESP 热点或局域网；Android BLE 控制 |
| 录音 | Wi-Fi 回传 FPGA 数字音频，导出 16 kHz、16 bit、单声道 WAV |

音频通过定点 RTL 实时生成。钢琴和管风琴是合成音色；录音功能保存实际演奏输出。WAV 采集点位于录音 FIR 后、DAC 前。

## 开始使用

1. 按 [硬件与接线](docs/HARDWARE.md) 连接开发板及外设。本版 I2S 使用 **J3-5/7/9**，编码器使用 **J6-6/8**。
2. 按 [Gowin IP 准备](docs/GOWIN_IP.md) 生成本地 ADC 文件，再按 [构建说明](docs/BUILD.md) 构建 FPGA、ESP 和 Android 软件。Gowin 工程入口为 [fpga/c_u1_full/c_u1_full.gprj](fpga/c_u1_full/c_u1_full.gprj)。
3. 按 [使用说明](docs/USAGE.md) 连接手机、选择预设、演奏或开启按键保持。
4. 复现检查入口、已有结果及测试范围见 [验证说明](docs/VALIDATION.md)。

网页运行资源随 ESP 固件和 Android APK 打包；本地打开 HTML 可查看界面，设备业务需通过 ESP 建立连接。

## 目录

| 路径 | 内容 |
|---|---|
| [fpga/](fpga/) | 最终八声部 Gowin 工程、33 个项目 Verilog 文件及 CST/SDC；另一个 ADC 文件由使用者本机生成，ROM 已展开 |
| [firmware/esp32c3/](firmware/esp32c3/) | ESP32-C3 通信、BLE、Wi-Fi 与网页服务 |
| [app/](app/) | 网页界面、曲谱与录音管理、随包第三方资源 |
| [android/](android/) | Android 原生连接及网页容器 |
| [scripts/](scripts/) | 构建和验证入口 |
| [sim/](sim/) | 与 HOLD01 相关的仿真和软件测试 |
| [docs/](docs/) | 构建、硬件、使用和验证文档 |

FPGA 的唯一构建源位于 `fpga/c_u1_full/src/`。项目使用相对路径，可整体复制到其他工作目录；工具安装和机器专用配置按构建文档设置。

冻结版本来源、文件摘要和本次构建脚本适配见 [SOURCE.md](SOURCE.md)。

## 已有验证

2026-11-04，开源发布准备已完成 MIT 与第三方声明整理，并从不含本地 ADC 和构建产物的源码副本通过按键保持及网页流程测试。ESP、Android 重新构建通过，完整第三方声明已进入两种产物；产物仅作本地验证。本次记录见 [开源准备验证](docs/evidence/opensource_release_verification.json)。

2026-11-03，本目录已独立完成 FPGA、ESP、Android 重建和八声部整机仿真。新位流与 HOLD01 冻结位流仅创建时间注释不同；本轮未重新烧录硬件。详细结果见 [本次验证记录](docs/VALIDATION.md)。

2026-11-01 的冻结工程已完成 Gowin 布局布线：目标 76.8 MHz，setup/hold 违例为 0/0，在额外 0.650 ns setup 预留后最差裕量为 +0.022 ns。整机仿真覆盖 63,641 个音频帧，无帧丢失或拒收。

后续上板记录包含八声部满载、单独释放、模式切换和挑战自动关闭保持的用户操作反馈。实际 FPGA 回传 WAV 的 MATLAB 分析检出 **256/256** 个目标分量。该结果支持数字音频中的分量容量；并行操作全覆盖、长时间运行及 DAC 模拟输出频谱仍按 [验证说明](docs/VALIDATION.md) 单独列出。

![实板回传数字音频的 256 分量频谱](docs/evidence/board_wav_spectrum.png)

图：专用验证音色在 400～5500 Hz 范围内产生间隔 20 Hz 的 256 个目标分量。采集点为录音 FIR 后、DAC 前，频率轴按 WAV 声明采样率计算。

## 授权与第三方

原创部分采用 MIT，第三方库及其嵌入副本遵循原许可。公开源码不包含 Gowin 生成的 ADC 文件、厂商仿真库、工具安装包、已有签名私钥或预编译固件。使用者在合法安装的工具中准备本地依赖；Gowin Education 版的软件使用范围仍受厂商非商业条款约束。具体见 [许可范围](LICENSE_STATUS.md)、[第三方声明](THIRD_PARTY_NOTICES.md) 和 [历史许可证核查记录](docs/research/LICENSE_REVIEW_2026-11-04.md)。
