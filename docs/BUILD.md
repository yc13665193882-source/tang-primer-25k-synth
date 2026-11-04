# 构建 HOLD01 八声部版本

所有命令均从本目录的根目录运行，即同时含有 `fpga/`、`app/`、`firmware/` 的目录。无需原开发仓库、历史发布包或 `source.zip`。新克隆的公开源码不带 Gowin 的 ADC 生成文件，首次 FPGA 构建前须按 [Gowin IP 准备](GOWIN_IP.md) 在本机生成并检查。

## 工具

| 用途 | 工具 / 版本 |
|---|---|
| FPGA 综合、布局布线 | Gowin IDE V1.9.11.03 Education，器件 GW5A-LV25MG121NC1/I0 |
| ESP32-C3 | PlatformIO Core；工程固定 `espressif32@7.1.3`，ESP-IDF 框架 |
| Android | JDK 17、Android SDK Platform 35、Build Tools 35.0.0；无需 Gradle |
| 构建辅助与仿真入口 | Python 3.10 或更新版本 |
| RTL 仿真 | Icarus Verilog（`iverilog` 和 `vvp`），或 ModelSim；整机另需 Gowin `simlib/gw5a/prim_sim.v` |
| 网页逻辑测试 | Node.js（支持 ES modules 与 `node:assert/strict`） |

上表的 FPGA 版本来自冻结包；Android 实际工具版本和详细命令见 [软件构建说明](BUILD_SOFTWARE.md)。首次安装依赖需要联网，正常构建不连接开发板。

## FPGA：Gowin IDE

1. 完成 [Gowin IP 准备](GOWIN_IP.md) 并运行 `python scripts/check_gowin_ip.py`，然后打开 `fpga/c_u1_full/c_u1_full.gprj`。
2. 核对器件为 `GW5A-LV25MG121NC1/I0`、顶层为 `top_u1`。
3. 核对配置：76.8 MHz、Place 2 / Route 2、CPU 和 SSPI 复用为 GPIO、`Convert_SDP32_36_to_SDP16_18 = false`。
4. 执行 **Run All**，检查综合、布局布线及静态时序报告。

工程引用 34 个 Verilog 文件及 CST/SDC 的相对路径；其中 33 个项目 RTL 随源码公开，`gowin_adc.v` 由使用者本机生成并被 Git 忽略。波表和曲谱 ROM 已在源码展开，不依赖原仓库的 `mem/`。引脚采用 HOLD01 的 J6 编码器版本，详见 [硬件接线](HARDWARE.md)。

`fpga/c_u1_full/impl/` 内的 `c_u1_full_process_config.json` 和 `_process_config.json` 是冻结构建选项，**属于源码包的一部分**。`.gitignore` 仅保留这两份 JSON，忽略其余实现产物。清理编译输出时保留这两份文件；如被 IDE 修改或删除，可从本目录保存的源码版本恢复。不要用其他工程的默认配置替代它们。

## FPGA：命令行

将 Gowin IDE 的 `bin` 目录加入 PATH 后，在 PowerShell 中运行：

```powershell
gw_sh.exe (Resolve-Path .\fpga\run_all.tcl).Path
```

也可以使用工具的完整安装路径；下面的路径是填写示例：

```powershell
$gwSh = 'C:\Tools\Gowin\IDE\bin\gw_sh.exe'
& $gwSh (Resolve-Path .\fpga\run_all.tcl).Path
```

Tcl 脚本根据自身位置打开工程，执行 `run all` 并关闭工程。主要输出：

```text
fpga/c_u1_full/impl/pnr/c_u1_full.fs
fpga/c_u1_full/impl/pnr/
fpga/c_u1_full/impl/gwsynthesis/
```

静态时序应按工程自带 SDC 检查。该 SDC 保留了 0.650 ns 的额外 setup 预留；不要为了得到 PASS 删除这项约束。历史 HOLD01 的 setup/hold 违例为 0/0、最差 setup 裕量 +0.022 ns。这是冻结版本的历史结果，新工具版本或新配置下需查看本次报告，不能由源码一致推定时序一定相同。

## ESP32-C3 与 Android

见 [软件构建说明](BUILD_SOFTWARE.md)，包括：

- ESP 网页资源生成与检查、固定 PlatformIO 平台、产物路径。
- 全新设备烧录和已有设备仅更新应用分区的区别。
- Android 工具路径配置、本地开发签名、APK 及资产检查。

网页源码在 `app/`，会分别嵌入 ESP 固件和 Android APK。修改页面后应重新构建相应软件，避免网页和设备协议版本混用。网页通常由 ESP HTTP 服务提供，不以双击 `index.html` 作为完整通信功能的运行方式。

## 仿真和软件回归

验证命令与已知结果见 [验证说明](VALIDATION.md)。便携入口为：

```powershell
python scripts/test_hold01.py --help
```

测试输出位于 `build/tests/`。逻辑仿真使用 ADC 和 PLL 替身，因此不证明模拟 ADC 行为、真实时钟精度或 DAC 输出质量。

## 产物和源码的关系

源码目录保留构建所需的配置、HTML、JSON 和必要测试数据。`build/`、Gowin 生成目录、`.fs`、`.bin`、APK、日志及本地签名密钥由 `.gitignore` 排除。

本目录不携带历史烧录文件。将来发布二进制附件时，应附上与之匹配的源码版本、工具版本、接线说明和 SHA-256。当前本地重建 APK 使用新开发签名，不是原冻结 APK 的签名。
