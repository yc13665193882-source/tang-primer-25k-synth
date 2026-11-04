# 随源码保留的证据

本目录只保留与最终 HOLD01 八声部版本直接相关的少量证据，便于核对版本、时序和 256 分量输出。历史结果与本次源码整理后的重新构建结果分别记录。

| 文件 | 来源和用途 |
|---|---|
| `fpga_source_manifest.json` | 本次整理时记录的 FPGA 文件来源路径与 SHA-256 |
| `hold01_source_hashes.json` | HOLD01 原始 RTL/CST/SDC 摘要，路径仍是冻结包内路径 |
| `hold01_verification.json` | 2026-11-01 冻结包的交付前验证汇总；保留原文 |
| `hold01_sta_summary.json` | 同次 Gowin 实现的静态时序、资源占用和额外 setup 预留 |
| `board_wav_original.wav` | 后续由 App 导出的实板 FPGA 数字音频，95,995 个 signed16 单声道样本 |
| `board_wav_analysis.json` | MATLAB R2025a 的历史分析结论；仅把本机绝对 `wav_path` 改为本目录文件名，并增加整理说明，数值保持不变 |
| `board_wav_tones256.csv` | MATLAB 检出的 256 个目标频点明细 |
| `board_wav_spectrum.png` | 同次 MATLAB 频谱图，供 README 展示 |
| `preparation_verification.json` | 2026-11-03 独立目录的 FPGA/ESP/Android 重建、整机仿真和发布文件检查汇总 |
| `opensource_release_verification.json` | 2026-11-04 开源准备：公开源码对照、干净副本快测、本地 ADC 前置检查及补齐第三方声明后的 ESP/Android 重建 |

`hold01_verification.json` 的 `hardware_programmed: false` 和 `hardware_tests: pending` 描述冻结包生成时的状态。后续上板操作、设备读数和 WAV 采集记录见 [验证说明](../VALIDATION.md)，不通过改写旧 JSON 把后续结果混入历史记录。

WAV SHA-256：

```text
df6d06b4684c068eb33ddf36b1e48de3aca039e44aa0a4585d64742b4fa1ecf8
```

WAV 是录音 FIR 抽取后、DAC 前的数据，频率轴基于 WAV 头的 16 kHz 声明采样率。它不等同于 DAC 模拟输出采集，也不单独证明真实采样时钟精度或通信长时间无丢包。

Matlab 处理步骤：去直流，乘周期 Hann 窗，直接 FFT（不补零或重采样），在 `400 + 20k Hz, k = 0…255` 的目标附近检峰；以 Blackman–Harris 窗及六个约一秒片段复核。完整数值条件保存在 JSON 中，目标频点结果保存在 CSV 中。
