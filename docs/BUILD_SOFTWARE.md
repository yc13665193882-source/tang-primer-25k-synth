# 网页、ESP32-C3 与 Android 构建

本目录的软件来自 HOLD01 冻结快照：ESP 功能版本 `HOLD01-20261101`，网页 `2026.11.01-r33`，Android `1.33-candidate` / versionCode `133`。三端配合 FPGA 1.8 使用。以下命令在仓库根目录运行，示例终端为 Windows PowerShell。

## 工具版本

| 用途 | 本次使用的版本 |
| --- | --- |
| 资产生成、Android 构建脚本 | Python 3.13；脚本要求 Python 3.10 或更新版本 |
| ESP 构建入口 | PlatformIO Core 6.1.19 |
| PlatformIO 平台 | `espressif32@7.1.3`，已固定在 `platformio.ini` |
| ESP 框架 | 上述平台解析的 ESP-IDF 6.1.0 |
| ESP 目标 | `esp32-c3-devkitm-1`，4 MB Flash |
| Android Java 编译器 | OpenJDK 17 |
| Android SDK Platform | Android 35（`android-35/android.jar`） |
| Android SDK Build Tools | 35.0.0 |
| Android 最低系统 | API 26 / Android 8.0 |

工具链由使用者自行安装；首次 PlatformIO 构建需要下载对应平台和框架。代码包不携带 SDK、JDK 或原作者的签名私钥。

## 网页资源

网页位于 `app/`，使用普通 HTML、JavaScript 和 CSS，无 npm 打包步骤。OSMD 2.2.1 及许可证已经随 `app/vendor/` 保存。

ESP 的 HTTP 服务和 Android APK 都打包同一套网页资源。ESP 中的 C 数组由脚本生成，修改网页后执行：

```powershell
python firmware/esp32c3/tools/gen_www_assets.py
python firmware/esp32c3/tools/gen_www_assets.py --check
```

第二条命令只检查输入与生成文件是否一致。PlatformIO 编译前也会自动执行生成步骤；生成文件为 `firmware/esp32c3/src/cc_www_assets.c` 和 `.h`。修改网页时一并更新它们，保证检出的源码可以直接检查。

网页在 ESP 上使用时由固件提供 HTTP/WebSocket 接口，直接双击 `app/index.html` 不能替代完整的设备通信环境。

## 编译 ESP32-C3

安装 PlatformIO Core 后，确认所用 Python 可以调用它：

```powershell
python -m pip install platformio==6.1.19
python -m platformio --version
python -m platformio run -d firmware/esp32c3 -e esp32c3
```

已有 PlatformIO 虚拟环境时，使用该环境的 Python 或等价的 `pio` 命令，无须再次安装。普通固件环境是 `esp32c3`；`esp32c3-loopback` 供 UART 硬件回环调试使用，不是整机发布固件。

构建产物位于：

```text
build/communication/pio/esp32c3/
├── bootloader.bin
├── partitions.bin
├── firmware.bin
└── firmware.elf
```

可以检查最终 BIN 是否确实包含本目录的 13 个压缩网页资源：

```powershell
python firmware/esp32c3/tools/gen_www_assets.py --verify-image build/communication/pio/esp32c3/firmware.bin --report build/esp_assets_verification.json
```

`firmware/esp32c3/platformio.ini` 保存串口引脚与热点默认设置，`partitions.csv` 保存分区表。默认热点名 `FPGA-Instrument`、密码 `instrument1234` 是公开的设备初始配置，不是个人网络凭据。设备连接方法见 [使用说明](USAGE.md)。

`CMakeLists.txt` 将 ESP-IDF 的构建版本固定为 `HOLD01-20261101`，避免工具从外层开发仓库的 Git 标签推断成旧版本；这项调整不改变固件业务代码。

### 首次烧录与更新

下列命令用于使用者实际连接开发板后操作，本次目录整理没有执行烧录。

全新设备应使用同一次构建的 bootloader、分区表和应用。PlatformIO 会按目标芯片与构建配置处理各文件偏移：

```powershell
python -m platformio run -d firmware/esp32c3 -e esp32c3 -t upload --upload-port COMx
python -m platformio device monitor -d firmware/esp32c3 -e esp32c3 -p COMx -b 115200
```

将 `COMx` 替换成设备管理器确认的 ESP USB 串口。启动日志应显示 `HOLD01-20261101`；与配套 FPGA 通信成功时应读到 FPGA 1.8。

对于已经使用相同 bootloader、相同 4 MB Flash 配置及相同分区表的 HOLD01/r32 设备，可以仅更新位于 `0x10000` 的应用分区。新设备或分区表不同的设备不能只写 `firmware.bin`。本分区表包含 NVS (`0x9000`)、PHY (`0xf000`) 和 3 MB factory 应用 (`0x10000`)；升级时保留 NVS，不需要执行整片擦除。

## 编译 Android APK

此项目直接调用 JDK 和 Android SDK 命令行工具，不使用 Gradle。安装 JDK 17、Android SDK Platform 35 和 Build Tools 35.0.0 后，为当前终端设置各自的安装位置：

```powershell
$env:JAVA_HOME = 'D:\Tools\jdk-17'
$env:ANDROID_SDK_ROOT = 'D:\Tools\AndroidSdk'
python scripts/configure_android.py
python scripts/build_android_app.py
```

示例中的 `D:\Tools\...` 需替换成自己的安装路径。`ANDROID_HOME` 也受支持。标准 SDK 目录应含有 `platforms/android-35/android.jar` 和 `build-tools/35.0.0/`。需要从 SDK 命令行工具安装组件时，组件名是 `platforms;android-35` 与 `build-tools;35.0.0`。

若工具是分别解压安装，可显式指定目录和文件：

```powershell
python scripts/configure_android.py --java-home 'D:\Tools\jdk-17' --build-tools 'D:\Tools\android-build-tools-35' --android-jar 'D:\Tools\android-35\android.jar'
```

配置脚本检查 Java、javac、keytool、aapt2、zipalign、D8、apksigner 和 android.jar，并在 `build/android_toolchain/paths.json` 保存本机路径。它不下载工具，也不生成签名。

构建脚本会依次检查原生资源访问策略、编译 Java、生成 DEX、打包网页与中文曲谱、对齐 APK、签名，并逐项核对最终包内资源。输出为：

```text
build/android_app/TangInstrument-r33-candidate.apk
build/android_app/verification.json
build/android_assets/packaged_verification.json
```

第一次构建会在 `build/android_app/development.keystore` 生成本地开发签名；后续构建复用这份密钥。它不属于公开源码，也不等同于 HOLD01 原始 APK 的签名。新生成的 APK 因签名不同，无法直接覆盖安装原作者签名的同包名 APK；需要先备份所需录音等数据，再卸载旧包后安装，或由维护者使用原签名构建升级包。

`build/` 整体不应提交，其中含工具路径、生成文件和本地签名。重新构建的 APK 与冻结交付包不要求 SHA-256 相同，尤其是签名证书会不同；网页版本、原生代码和打包资产由构建脚本逐项校验。

## 本次目录整理中的验证

构建与检查结果汇总在 [验证说明](VALIDATION.md)。新构建产物保存在本地 `build/`，不会作为源码文件发布；本次没有向设备烧录，也没有安装 APK。
