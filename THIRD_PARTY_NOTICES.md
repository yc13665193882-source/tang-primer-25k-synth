# 第三方组件与工具

本文件列出随源码保留的第三方组件及外部构建工具。原创部分采用 MIT，范围见 [LICENSE_STATUS.md](LICENSE_STATUS.md)。2026-11-04 已补齐下列内嵌依赖声明，并将未确认再分发授权的 Gowin ADC 包装文件改为 Git 忽略的本地依赖；历史调查见 [许可证核查记录](docs/research/LICENSE_REVIEW_2026-11-04.md)。

| 组件 | 本目录位置 | 保留的声明 / 处理方式 |
|---|---|---|
| OpenSheetMusicDisplay 2.2.1 | `app/vendor/` 及 ESP 内嵌网页资源 | BSD-3-Clause；允许附带原版权、条款与免责声明再分发，不得借作者名义背书。已保留顶层声明 |
| JSZip 3.10.1、loglevel 1.9.2、typescript-collections 1.3.3、VexFlow 1.2.93 | OSMD 打包依赖及其嵌入副本 | JSZip 可选择 MIT（另有 GPLv3 选项）；其余为 MIT。已保留这些直接依赖声明 |
| Pako（源码匹配 1.0.5）、lie（3.3.0）、immediate（3.0.6）、setImmediate（1.0.5） | JSZip 浏览器包内部，随 OSMD 嵌入 | 已按匹配源码补齐 MIT、zlib 及原作者声明；19 个内嵌模块核对记录见下方补全证据 |
| Gowin ADC IP | 本地 `fpga/c_u1_full/src/gowin_adc.v`，不在公开 Git 文件中 | 保留本机生成文件的 Gowin 版权头；使用者按 [生成与检查流程](docs/GOWIN_IP.md) 准备。项目 MIT 不授权该文件 |
| Gowin 原语库与 FPGA 工具 | 外部安装 | 不打包 IDE、Programmer、授权文件或厂商仿真库。V1.9.11.03 Education 的工具用途限于教育、研究等非商业用途；项目许可不能代替工具许可 |
| ESP-IDF / Espressif 工具链 | PlatformIO 下载 | `espressif32@7.1.3`；不复制 SDK 缓存。未来分发 ESP BIN 时须另附实际链接组件的许可和适用 NOTICE |
| JDK / Android SDK | 外部安装 | 用户提供工具链路径；不打包 SDK、JDK 或已有 APK 签名私钥 |

随包许可文本见 [osmd-LICENSE.txt](app/vendor/osmd-LICENSE.txt)，包括顶层、直接和上述嵌套依赖，以及源码中保留的其他作者声明。运行库版本、来源和许可补全说明见 [vendor README](app/vendor/README.md)、[历史直接依赖溯源](docs/research/UI02_osmd_notices_provenance.json) 和 [本次嵌套依赖匹配/补全证据](docs/research/OSMD_LICENSE_COMPLETION_2026-11-04.json)。JSZip 在本项目中选择 MIT 选项；保留上游同时提供的 GPL 文本不改变这一选择。

ESP 网页与 Android APK 构建会携带运行库及声明。`firmware/esp32c3/src/cc_www_assets.c` 也包含它们的压缩副本，已随新增声明重生成；项目 MIT 的第三方例外覆盖这些副本。OSMD 运行库字节未变，原许可文本保留并追加补全内容。未来改动第三方资源时，应同步更新声明、重生成嵌入资源，并核对拟发布软件包中的副本。

FPGA 工程调用的 PLLA、ADC 等器件原语由安装的 Gowin 工具提供。`sim/` 中的时钟和 ADC 替身仅用于逻辑仿真，不用于生成位流。
