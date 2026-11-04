# 准备本机 Gowin ADC IP

公开仓库不分发厂商生成的 `fpga/c_u1_full/src/gowin_adc.v`。首次克隆后，需要使用自己的 Gowin 安装生成该文件；工程文件保留对这个相对路径的引用。本地生成文件由 Git 忽略，其 Gowin 版权声明应完整保留，不适用项目 MIT 许可证。

本地发布准备目录可能已经留有 HOLD01 的原始生成文件，可以直接核验；它不会被提交到 Git。厂商 IDE、原语仿真库与授权文件同样不随源码分发。使用工具应遵守其许可；Gowin Education 的非商业用途范围见 [官方说明](https://www.gowinsemi.com.cn/software/3)。

## 用官方 IP Core Generator 生成

以下步骤以 **Gowin IDE V1.9.11.03 Education** 为基准。官方 UG299-1.0.3E 第 3.1 节描述 GW5A-25 ADC，第 4 章说明 `Tools > IP Core Generator` 和输出文件。[官方 ADC 用户指南](https://cdn.gowinsemi.com.cn/UG299E.pdf)

1. 在自己的 Gowin IDE 中新建一个用于生成 IP 的临时工程，放到本仓库的 `build/adc_generation/` 或其他本机目录；选择 **GW5A-25A**、器件 **GW5A-LV25MG121NC1/I0**（设备标识 `gw5a25a-002`）。这样生成器无需改动正式工程文件。
2. 打开 **Tools > IP Core Generator**，在 **Hard Module > ADC** 中打开 **ADC**。
3. 设置 **Language = Verilog**、**File Name = gowin_adc**、**Module Name = Gowin_ADC**；`Create In` 使用临时工程下的目录。
4. 设置下表选项。`Voltage Bus` 用于选择当前编辑哪一路来源；先选 `glo_left` 再将其 `Source` 设为 `PAD`，同时核对其他已列出的来源。保留 VSEN 控制端口，运行时由项目代码选择 `glo_left`。
5. 点击 **OK** 生成。生成器会输出 `gowin_adc.v`、例化模板 `gowin_adc_tmp.v` 和配置文件 `gowin_adc.ipc`。只需把完整的 `gowin_adc.v` 导入本项目，另外两个文件留在本机临时目录，不加入正式工程。

| GUI 项 | HOLD01 值 |
|---|---|
| ADC Select | ADC（不是 SAR ADC、ADCULC 或 ADCLRC） |
| ADC Mode | Voltage |
| Clock Select | OSC，内部名义 2.5 MHz |
| Division Factor | 1（不分频；导出 `DIV_CTL=0`） |
| Sample Rate | **128** |
| Sample Count | **1024** |
| Fscal Value | **653** |
| Offset | **0** |
| VSEN Control | 不勾选（保留 `vsenctl` 端口） |
| Dynamic Bank Enable | 不勾选 |
| glo_left 的 Source | PAD |
| glo_right 的 Source | VCCLDO（手册称 vcc_reg） |
| vccx_buf 的 Source | VCCX |

这些值来自原工程保存的生成配置，并与冻结 HOLD01 文件中的参数一致。**不要直接使用手册截图或 Voltage 模式的默认 Fscal 值 623。** Sample Rate/Count 是 IP 内部配置；项目的测量请求频率另由 `adc_sensor.v` 控制。

## 核验并导入

在仓库根目录运行，路径替换为自己的生成结果：

```powershell
python scripts/check_gowin_ip.py --source 'C:\path\to\generated\gowin_adc.v'
python scripts/check_gowin_ip.py --source 'C:\path\to\generated\gowin_adc.v' --install
python scripts/check_gowin_ip.py
```

`--source` 只检查指定文件；`--install` 在检查通过后，将它原样复制到 `fpga/c_u1_full/src/gowin_adc.v`，替换此处已有的本机副本。脚本不会生成厂商 RTL、下载 IP、修改版权头或处理许可。若已有符合条件的本机生成文件，也可用同样命令导入。

检查通过时输出 `GOWIN_IP_RESULT: PASS`。若文件缺失、模块/端口不符或参数不同，返回非零退出码并指出问题。当前检查器针对 V1.9.11.03 生成的 Verilog/`defparam` 格式；其他版本格式被拒绝时，应比较其导出内容与下表，不要为绕过检查而删改厂商声明。

`fpga/run_all.tcl` 会先自动运行该检查器，再执行综合和布局布线。默认 Windows 使用 `python`，其他系统使用 `python3`；若解释器不在 PATH，可将 `PYTHON` 环境变量设为解释器的完整路径。直接在 IDE 中点击 Run All 不经过此 Tcl 入口，因此应先手动运行检查器。

```powershell
$env:PYTHON = 'C:\path\to\python.exe'
gw_sh.exe (Resolve-Path .\fpga\run_all.tcl).Path
```

## 导出结果的核对依据

模块名为 **Gowin_ADC**，以下是全部外部端口。选择 OSC 后没有外部 `clk` 端口，内部 ADC 原语的 `CLK` 输入接常量 0。

| 端口 | 方向 | 位宽 |
|---|---|---|
| adcrdy | output | 1 |
| adcvalue | output | 14 |
| mdrp_rdata | output | 8 |
| vsenctl | input | 3 |
| adcen、drstn、adcreqi、adcmode | input | 各 1 |
| mdrp_clk | input | 1 |
| mdrp_wdata | input | 8 |
| mdrp_a_inc | input | 1 |
| mdrp_opcode | input | 2 |

| ADC 原语参数 | HOLD01 值 |
|---|---|
| CLK_SEL | 0 |
| DIV_CTL | 0 |
| BUF_EN | `12'b010000001000`（十进制 1032） |
| BUF_BK0_VREF_EN 至 BUF_BK7_VREF_EN | 全部为 0 |
| CSR_ADC_MODE | 1 |
| CSR_VSEN_CTRL | 0 |
| CSR_SAMPLE_CNT_SEL | 4 |
| CSR_RATE_CHANGE_CTRL | 5 |
| CSR_FSCAL | 653 |
| CSR_OFFSET | 0 |

项目中的 `adc_sensor.v` 使用 `vsenctl=3'b000` 和 `adcmode=1'b1`，物理约束为 `USE_ADC_SRC bus0 IOT56;`；保持工程已有的 ADC 接线与约束，详见 [硬件说明](HARDWARE.md)。不要改成其他芯片系列的 ADC 模板。

## 本次验证范围

2026-11-04 已核对本机官方 UG299-1.0.3E、原工程保存的 `.ipc` 配置及对应生成文件，并对 HOLD01 本地文件执行参数/端口/连接检查。**本次没有重新操作 GUI 生成 ADC**；上述步骤依据官方手册与已有生成记录，尚不是从空白 GUI 工程重做的实测记录。检查器通过只说明静态配置匹配，不证明模拟测量精度，也不替代重新综合、布局布线和板上验证。

这个流程只减少公开包携带的厂商文件，不代表 Gowin 将其 IP 改为开源，也不提供 `.fs` 位流的额外再分发授权。相关背景见 [许可核查记录](research/LICENSE_REVIEW_2026-11-04.md)。
