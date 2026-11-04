# 许可证与适用范围

自 2026-11-04 起，本项目由 **The Professionals（专业人士分队）** 以 [MIT License](LICENSE) 授权原创部分，包括自有 RTL、ESP 固件业务代码、网页与 Android 自有代码、构建/测试脚本及原创文档。MIT 允许商业使用、修改和再分发，也允许闭源衍生作品；须遵守保留版权和许可声明等条款。

第三方代码与资源继续适用各自许可证，不因仓库根目录的 MIT 而被重新授权。适用例外包括：

- `app/vendor/` 中的 OpenSheetMusicDisplay 和打包依赖，以及它们在 `firmware/esp32c3/src/cc_www_assets.c`、ESP 固件、Android APK 中的嵌入/生成副本。
- 本地 Gowin 软件生成的 `fpga/c_u1_full/src/gowin_adc.v`。该文件被 `.gitignore` 排除，不属于公开 Git 源码；使用者按 [Gowin IP 准备](docs/GOWIN_IP.md) 在本机生成，继续遵守厂商条款。
- Gowin 工具、原语仿真库、ESP-IDF、JDK、Android SDK 等外部依赖，各自适用原许可。

详见 [第三方声明](THIRD_PARTY_NOTICES.md)。2026-11-04 初次调查保存在 [许可核查记录](docs/research/LICENSE_REVIEW_2026-11-04.md)，其“尚未选择许可证”等段落是正式采用前的历史状态，当前授权以本文件和根 `LICENSE` 为准。

Gowin Education 版的非商业工具使用范围不因本项目 MIT 授权而改变；有商业构建需求时，应自行取得适用工具/IP 授权。项目源码公开也不代表厂商 IP、工具库或全部预编译位流均已获公开分发许可。
