# HOLD01 仿真与网页回归

从仓库根目录运行；测试结果写入 `build/tests/`。Python 使用标准库，网页测试需要 Node.js。RTL 支持 Icarus Verilog 或 ModelSim，均需要自行安装。整机测试还需要 Gowin IDE 的 `simlib/gw5a/prim_sim.v`，用于真实设计中的 `MULTALU27X18` DSP 原语；该厂商仿真库不随本仓库分发。

## 快速测试

工具在 PATH 中时：

```powershell
python scripts/test_hold01.py --suite quick
```

也可以用 `--iverilog <编译器路径> --vvp <运行器路径> --node <Node路径>` 指定位置。快速测试包含按键保持 RTL 的 16 项检查，以及冻结 App 的旧固件能力、参数回读、保持开关、挑战互锁、NACK、八声部显示和断线恢复场景。

使用 ModelSim：

```powershell
python scripts/test_hold01.py --suite quick --simulator modelsim --vsim "D:/tools/modelsim/win64/vsim.exe"
```

这里的路径是示例，需要替换为本机安装位置。脚本默认读取 ModelSim 安装根目录的 `modelsim.ini`，也可用 `--modelsim-ini` 指定配置文件；仅在输出目录生成工作库。

## 完整整机测试

```powershell
python scripts/test_hold01.py --suite integration --simulator modelsim --vsim "D:/tools/modelsim/win64/vsim.exe" --gowin-simlib "D:/tools/Gowin/IDE/simlib/gw5a/prim_sim.v"
```

Icarus 用户去掉 `--simulator modelsim --vsim ...`，按需传入 `--iverilog`、`--vvp`。用 `--suite all` 连续运行快速和整机测试；用 `--suite integration --compile-only` 只检查整机编译，不执行仿真或频谱检查。`--timeout` 设置每条命令的秒数上限，默认 3600 秒。

整机直接使用 `fpga/c_u1_full/src/` 的八声部 RTL，仅替换 PLL 与模拟 ADC 为行为模型。测试涵盖 UART 参数与曲谱、挑战、逐键保持八声部、独立释放、全部释放、帧期限、真实 I2S 串行数据和录音 FIR。仿真完成后，`check_output.py` 对 9600 个 I2S 样本检查 256 个指定频率分量，并将 UART 录音样本与实际 FIR 输出逐值比较。

PLL 模型按标称 76.8 MHz 产生时钟。这套测试不测量板上时钟精度，也不代替 ADC 模拟电路、DAC 模拟输出或布局布线验证。仿真中的 I2S 指的是 RTL 引脚信号。

## 输入来源与整理改动

| 文件 | 来源 |
|---|---|
| `c_control/tb_key_hold.sv` | HOLD01 `source.zip` 同路径，内容未改 |
| `c_comm/test_hold01_workflows.mjs`、`app_fixture.mjs` | HOLD01 `source.zip` 同路径，内容未改 |
| `integration/tb.sv` | HOLD01 `evidence/integration/tb.sv` |
| `integration/audio_clock_gen_mock.v`、`gowin_adc_mock.v`、`score.hex`、`score.vh` | HOLD01 原测试脚本引用的 THR03-VOICE8-01 `sim/integration/` |
| `integration/cc_crc_fn.vh` | THR03-VOICE8-01 `sim/common/` |
| `integration/check_output.py` | THR03-VOICE8-01 `sim/integration/check_output.py`，按 HOLD01 原测试脚本改为 FPGA 1.8 版本检查 |

整机 testbench 的三处 `automatic` 局部变量初始化改为同一时钟边沿的显式赋值，以支持 Icarus；信号取样时机和断言保持一致。时钟模型的注释改为说明两种仿真器均采用行为模型。检查器删除了未使用的原工程路径推导。上述整理不修改被测 RTL。

`scripts/test_hold01.py` 是本次新增的运行入口，不再引用原项目的 `experiments/`、`deliverables/` 或本机固定工具路径。
