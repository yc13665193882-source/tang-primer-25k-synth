# 源码来源与整理范围

本目录以 **HOLD01-VOICE8-J6（2026-11-01）** 为基线，于 2026-11-03 整理。FPGA 版本为 1.8，ESP 功能版本为 HOLD01-20261101，网页为 2026.11.01-r33，Android versionCode 为 133。

## FPGA

`fpga/c_u1_full/` 直接取自 HOLD01 交付包的同名工程，而不是开发仓库根目录的四声部 RTL。最初整理保留了 34 个 Verilog 文件、CST、SDC、Gowin 工程和两份实现选项。正式公开时发布其中 33 个项目 RTL；厂商生成的 `gowin_adc.v` 保留在本地、由 Git 忽略，新使用者按 [Gowin IP 准备](docs/GOWIN_IP.md) 自行生成。

初次整理时的文件 SHA-256 记录在 [fpga_source_manifest.json](docs/evidence/fpga_source_manifest.json)。其中 `source` 字段是冻结包内的相对路径，`path` 字段是候选目录中的相对路径；这是历史基线清单，包含未公开的 ADC 文件和后来适配前的 Tcl，并不是当前公开文件清单。原有 36 份 RTL/约束的摘要与交付包自己的 [source_hashes](docs/evidence/hold01_source_hashes.json) 一致。

正式发布的 `fpga/run_all.tcl` 在原构建步骤前增加 `scripts/check_gowin_ip.py` 核验，缺少本地 ADC 或参数不符合 HOLD01 时明确报错。该变化不改综合配置和业务 RTL。`.gitattributes` 保留源文件原始行尾字节，避免 Git 自动转换破坏历史摘要比对。

ROM 已展开在最终 Verilog 中，不需要从旧版 `mem/` 重新生成。保持控制、八声部核心、最终管脚和时序约束均以这个工程为准。

## 网页、ESP 与 Android

`app/`、`firmware/esp32c3/`、`android/` 和原有 Android 构建脚本来自 HOLD01 包内的 `source.zip`。该 ZIP 的 SHA-256 为：

```text
fc8abde55c743d880a031697050b2da1640293f383ac6e891bfece810d257781
```

本目录不再依赖或附带该 ZIP，软件资源已展开。网页、原生 Android 代码和固件业务代码保留冻结版本。为独立构建做了以下调整：

- ESP 的 `CMakeLists.txt` 显式设置 `PROJECT_VER` 为 HOLD01-20261101，避免构建工具从父目录的其他 Git 仓库推导版本号。
- 新增 `scripts/configure_android.py`，从参数或环境变量获取使用者的 JDK/SDK 位置。机器专用路径写入被忽略的 `build/android_toolchain/paths.json`。
- Android 构建脚本补充配置错误提示、可执行文件名处理和输出目录创建；使用本地生成的开发签名，不复制原项目私钥。
- 正式开源准备补齐 OSMD/JSZip 内嵌依赖的许可文本，并同步更新 ESP 的 `cc_www_assets.c` / `.h`。运行库、网页业务代码、原生 Android 和固件业务逻辑不因许可整理改变；许可来源与匹配证据见 [补全记录](docs/research/OSMD_LICENSE_COMPLETION_2026-11-04.json)。

## 测试与证据

测试入口只收集与 HOLD01 有关的按键保持、网页行为和整机验证。最终整机 testbench 来自 HOLD01 的 `evidence/integration/tb.sv`，所需曲谱、CRC 和仿真替身来自其原有依赖。测试侧的路径和仿真器兼容改动不改变待测 RTL。

历史验证 JSON 取自 HOLD01 交付包。实板回传 WAV、MATLAB 结果和频谱图取自同一工程的后续 256 分量验证记录。来源和证据边界见 [证据目录说明](docs/evidence/README.md)，具体结果见 [验证说明](docs/VALIDATION.md)。

原开发仓库的历史发布包、失败优化候选、全量实验、工作对话和工具安装目录未纳入本目录。Gowin、PlatformIO、Android SDK、JDK 及仿真器是外部工具依赖，安装方式见 [构建说明](docs/BUILD.md)。

## 许可证

原创部分由 The Professionals（专业人士分队）采用 [MIT License](LICENSE) 发布。第三方文件及其嵌入副本保留各自许可；详见 [许可范围](LICENSE_STATUS.md) 和 [第三方声明](THIRD_PARTY_NOTICES.md)。公开 Git 仓库从这个独立目录建立，不携带原开发仓库历史、厂商 ADC 文件或本地构建/签名产物。发布准备没有操作开发板。
