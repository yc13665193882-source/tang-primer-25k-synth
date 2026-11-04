# 验证结果与复现范围

本页区分 **2026-11-01 HOLD01 冻结与上板证据**、**本次独立目录整理验证**。历史记录的 PASS 不代表在整理过程中重新完成了该项测试。

## 冻结工程证据

| 对象 | 已有结果 | 证据范围 |
|---|---|---|
| Gowin 完整布局布线 | 76.8 MHz 目标；setup/hold 违例 0/0；额外 0.650 ns setup 预留后最差 +0.022 ns；报告 Fmax 76.930 MHz | HOLD01 实际工程的历史实现结果 |
| 整机仿真 | 63,641 音频帧，无丢帧/拒收；键盘场景最坏渲染 857 周期 | 覆盖八键保持、单独释放、全部释放、挑战自动释放及保持关闭流程 |
| I2S 仿真输出 | 检出 256 个目标频率峰 | 数字引脚仿真，不是 DAC 模拟输出采集 |
| 录音链路仿真 | 1,007 个回传样本与 FIR 输出逐值一致 | 整机数字链路核对 |
| ESP/FPGA 实板握手 | FPGA 1.8，能力字 `0x007F` | 真实串口启动与握手记录 |
| 实板满载与释放 | 8 声部/256 分量 → 7/224 → 0/0，无丢音残音反馈 | 用户回报 App 读数与听感，未独立归档原始状态帧 |

冻结报告见 [HOLD01 验证摘要](evidence/hold01_verification.json) 和 [STA 摘要](evidence/hold01_sta_summary.json)。报告中的冻结时“未上板”字段保留历史含义；后续上板结果按下节说明。

## 后续上板覆盖

2026-11-01 的上板记录确认了以下操作行为：

- 保持关闭时正常按下发声、松开释放。
- 单键点按保持、再次点按释放、关闭保持释放全部。
- 八键满载 8/256、单独释放 7/224、全部释放归零。
- 按住琴键时切换保持，松开重按后行为正常。
- 挑战自动释放保持音，挑战运行/暂停时保持开关禁用，停止后恢复可用。

压力、编码器、音色、显示、录音等在保持期间的全部并行组合，以及满载长时间运行，尚未完成该版本的专项实物验收。上电默认关闭由实现与数字验证覆盖，上板记录未单独签收这一初始状态。

## 256 分量实板数字音频

实际 FPGA 回传 WAV 经 MATLAB R2025a 分析得到：

| 项目 | 结果 |
|---|---|
| 输入 | 16 kHz、16 bit、单声道，95,995 样本，约 6 秒 |
| 目标频率 | `400 + 20k Hz`，`k = 0…255` |
| 全段 Hann 窗 | 256/256 目标峰 |
| Blackman–Harris 窗复核 | 256/256 |
| 八个声部频带 | 每组 32 个目标分量 |
| 六个约 1 秒片段 | 每段均检出 256 个目标分量 |
| 全段最大峰位偏差 | 约 0.08334 Hz |

机器可读历史结果见 [board_wav_analysis.json](evidence/board_wav_analysis.json)。该采集点位于 **录音 FIR 后、DAC 前**，频率轴按 WAV 声明的 16 kHz 计算。它证明实际数字音频包含目标分量，不等同于独立测量 FPGA 时钟或 DAC 模拟输出频谱。

随目录提供 [原始 WAV](evidence/board_wav_original.wav)、[256 项频点明细](evidence/board_wav_tones256.csv) 和 [频谱图](evidence/board_wav_spectrum.png)，便于独立分析。

验证使用专用验证音色。普通管风琴的谐波可能重合，不能简单以可见 FFT 峰数量推断独立分量数量。

## 独立目录中的验证

2026-11-03 已在本目录完成以下重新构建和测试，机器可读汇总为 [preparation_verification.json](evidence/preparation_verification.json)：

| 检查 | 本次结果 |
|---|---|
| FPGA 源码来源 | 40 个工程、源码、约束和配置文件与 HOLD01 一致；其中 34 个为 Verilog |
| Gowin Run All | 完整综合、布局布线、位流生成通过；setup/hold 违例 0/0，额外 0.650 ns 预留后最差 +0.022 ns，报告 Fmax 76.930 MHz |
| 位流对照 | 与冻结 `.fs` 只相差一行创建时间注释；其余内容一致，整文件 SHA-256 因该注释不同 |
| ESP 构建 | PlatformIO 构建通过；版本元数据固定为 HOLD01-20261101；最终 BIN 的 13 个网页资产核对通过 |
| Android 构建 | r33 / versionCode 133 构建通过；17 个打包资产一致；使用新本地开发签名 |
| Icarus 快测 | 按键保持 16 项检查及 HOLD01 网页工作流通过 |
| Icarus 整机编译 | 包含外部 Gowin DSP 仿真库，编译通过；该项单独不代表完整运行 |
| ModelSim 整机运行 | 102,345,544 项检查、63,641 帧通过，最坏渲染 857 周期 |
| 整机数字输出 | 9,600 个 I2S 样本中的 256 个目标频率峰通过，1,007 个 FIR/UART 录音样本逐值一致 |
| 发布文件检查 | 必要 HTML/JSON/工程配置可被 Git 纳入；编译产物与本地密钥被忽略；本地 Markdown 链接有效 |

本轮没有下载硬件或安装 APK。重新构建的固件和 APK 不是新的实物验收结果。原开发项目的 Git 工作区状态保持不变，新增内容位于独立目录中。

本机测试使用 Python 3.13.13、Node.js 24.20.0、Icarus 12.0 devel、ModelSim SE-64 10.7 和 Gowin IDE V1.9.11.03 Education。软件工具链版本见 [软件构建说明](BUILD_SOFTWARE.md)。完整日志与新产物保存在被忽略的 `build/` 和 `fpga/c_u1_full/impl/` 中。

构建所需工具与命令见 [构建说明](BUILD.md)。HOLD01 的测试入口为 [scripts/test_hold01.py](../scripts/test_hold01.py)，从仓库根目录运行；测试输出写入 `build/tests/`，不连接或烧录硬件。

```powershell
python scripts/test_hold01.py --help
python scripts/test_hold01.py --suite quick
python scripts/test_hold01.py --suite integration --compile-only --gowin-simlib "D:/tools/Gowin/IDE/simlib/gw5a/prim_sim.v"
python scripts/test_hold01.py --suite integration --gowin-simlib "D:/tools/Gowin/IDE/simlib/gw5a/prim_sim.v"
```

默认 `--suite quick` 检查按键保持 RTL 与网页状态流程；`--suite integration` 运行 63,641 帧整机仿真及频谱/FIR 检查，`--compile-only` 只做整机编译；`--suite all` 运行两类测试。整机使用本目录最终八声部 RTL，PLL 和 ADC 在数字仿真中使用模型，不以此验证实际时钟精度或模拟 ADC 特性。

快测依赖 Python、Node.js 和 Icarus Verilog，无额外 Python 包。整机使用 Gowin DSP 原语，因此还需通过 `--gowin-simlib` 指定本机 Gowin IDE 的 `simlib/gw5a/prim_sim.v`；该厂商仿真库不随源码分发。

工具不在 PATH 时，通过 `--iverilog`、`--vvp`、`--node` 指定可执行文件路径。例如：

```powershell
python scripts/test_hold01.py --suite quick --iverilog "D:/tools/iverilog/bin/iverilog.exe" --vvp "D:/tools/iverilog/bin/vvp.exe"
```

示例中的工具路径需替换为本机安装位置。

整机也支持 ModelSim：使用 `--simulator modelsim --vsim "D:/tools/ModelSim/win64/vsim.exe"`，并保留 `--gowin-simlib` 参数。脚本默认从 ModelSim 安装根目录读取 `modelsim.ini`，也可使用 `--modelsim-ini` 显式指定。

软件侧的网页资产一致性、Android 构建和 ESP 构建方法见 [软件构建说明](BUILD_SOFTWARE.md)。从新目录通过这些检查，能够验证源码与构建入口的依赖闭合；设备接线、物理时序和实物行为仍需要对应工具或硬件测试。

## 2026-11-04 开源发布准备

在独立目录中加入 MIT 许可证、补齐第三方声明，并为公开仓库排除厂商生成的 ADC 文件后，完成了以下检查。机器可读结果见 [opensource_release_verification.json](evidence/opensource_release_verification.json)。

| 检查 | 结果 |
|---|---|
| HOLD01 文件对照 | 38 个公开工程文件与冻结摘要一致，其中包括全部 33 个公开 RTL；另有 `run_all.tcl` 增加本地 ADC 检查，厂商 ADC 不在公开树中 |
| 干净源码副本 | 从 Git 暂存区导出，不含本地 ADC、工具或构建产物；ModelSim 按键保持 16 项检查及 Node.js 网页流程通过 |
| ADC 前置检查 | 缺少本地 ADC 时明确报错并指向生成说明；已有文件核验通过，错误 Fscal 参数会被拒绝；Tcl 在缺少文件时先于打开工程停止 |
| ESP 重建 | 构建成功，最终 BIN 中 13 个网页资产逐个核对通过，包含完整第三方声明 |
| Android 重建 | r33 / versionCode 133 构建成功，17 个资产一致，原生资产策略 21 项检查通过；使用本地开发签名 |
| OSMD | 运行库字节保持不变；补全 Pako 等嵌入依赖声明，更新后的声明文件同时进入 ESP 与 Android |

本轮未重新执行 FPGA 完整综合、布局布线或八声部整机长仿真；这些结果沿用上节 2026-11-03 的同源验证。Tcl 的前置检查以替代综合命令验证控制流程，不计为新的 FPGA 构建。也未进行硬件下载或 APK 安装，构建产物与签名密钥不随源码发布。

## 性能数字的解释

八声部 × 32 分量 × 标称 48 kHz = **12.288M 分量采样/秒**。这里将一个分量在一个输出采样点的贡献计为一次，不重复计算左右声道，也不将其称为 DSP MAC/s。

周期预算、静态时序、频谱和操作反馈分别覆盖不同问题。重建后应查看新的工具报告；使用历史相同源码并不意味着任何工具版本和布局选项都会得到完全相同的时序裕量。
