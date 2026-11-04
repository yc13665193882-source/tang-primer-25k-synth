# HOLD01 许可与第三方公开范围核查

> 历史核查记录：以下文字记录首次调查时的状态。随后用户授权正式开源，原创部分已采用 MIT / The Professionals；ADC 改为本地依赖，嵌套依赖许可已按实际版本补全。当前状态见 [许可范围](../../LICENSE_STATUS.md)、[Gowin IP 准备](../GOWIN_IP.md) 和 [许可补全证据](OSMD_LICENSE_COMPLETION_2026-11-04.json)。

核查日期：2026-11-04。对象为本独立目录中的 HOLD01 八声部版本；本次只进行许可研究，没有上传 GitHub，也没有替换 FPGA RTL。以下将能直接核实的事实与发布建议分开，尚未取得的再分发授权不视为已经存在。

## 原创代码的许可证建议

按当前“公开最终成果、方便复现和二次开发”的目标，**优先建议 MIT**，覆盖著作权人有权授权的 RTL、ESP 固件业务代码、网页/Android 自有代码、构建与测试脚本及项目文档。MIT 允许复制、修改、分发和商业使用，条件主要是保留版权及许可声明。它不要求接收者公开其修改，也没有 Apache-2.0 那样单列的专利授权条款。[MIT 正文](https://opensource.org/license/mit)

| 选择 | 适合的意图 | 本项目需要理解的取舍 |
|---|---|---|
| **MIT（当前首选）** | 分享成果、降低复用门槛 | 允许商业使用和闭源衍生品；接收者须按条款保留声明。 |
| Apache-2.0 | 同样允许广泛复用，希望明确贡献者的专利许可规则 | 有明确但范围有限的贡献者专利授权、专利诉讼终止条款，以及许可副本、改动标记和适用 NOTICE 的保留要求。不能借此许可 Gowin 或其他第三方的专利/代码。 |
| GPL-3.0 | 希望分发受覆盖的修改/衍生作品时继续提供相应源码 | 互惠要求主要在分发时触发，并不要求所有私人修改主动上传 GitHub；仍允许商业使用。与厂商受限组件的组合须另行评估，不作为此次默认方案。 |

比较依据：[Apache-2.0 第 3、4 条](https://www.apache.org/licenses/LICENSE-2.0)、[GPLv3 第 2、5、6 条](https://opensource.org/license/gpl-3.0)。这些建议依据项目目标作出，不代表任一许可证已经应用。若作者希望“禁止商用”，MIT、Apache 和 GPL 都不满足；OSI 的开源定义不允许排除商业用途。[OSI 开源定义第 6 项](https://opensource.org/osd)

正式采用前只需明确真实版权主体、已有贡献是否有权统一授权，以及是否接受他人商业使用/闭源衍生品等对应条件。不能因为代码放在本地目录中，就推定所有权利归单一作者。本轮没有创建 `LICENSE`、替作者填写姓名，或给源码批量加许可头。

项目级许可应明确排除第三方组件及其嵌入副本，尤其是 `app/vendor/` 中的 OSMD，以及 `firmware/esp32c3/src/cc_www_assets.c` 内对应的压缩资源；该 C 文件不能整体被解释为全是项目自有代码。Gowin 生成文件也不在项目可自行授权的范围内。[网页资源生成脚本](../../firmware/esp32c3/tools/gen_www_assets.py)、[已生成资源](../../firmware/esp32c3/src/cc_www_assets.c)

## Gowin：生成包装文件、原语库与项目输出要分开处理

### 本项目实际包含什么

| 对象 | 本次核查结果 | 建议的公开方式 |
|---|---|---|
| `fpga/c_u1_full/src/gowin_adc.v` | 文件头标明 Gowin 2014–2025 版权、保留全部权利、工具 V1.9.11.03 Education；内容是配置并例化器件 `ADC` 原语的包装模块。文件内没有 MIT、Apache 或其他再分发授权文本。 | **目前不能确认可直接公开此文件**；先取得明确授权，或在发布副本中改为使用者在本机重新生成。不要删掉版权头后改称项目原创代码。 |
| `audio_clock_gen.v` 等项目代码中的 `PLLA`、`MULTALU27X18` 等原语调用 | 调用器件原语与复制厂商原语实现是不同的事项。当前独立目录未携带 `prim_sim.v`；PLL/ADC 仿真替身是项目测试文件。 | 项目自行编写且有权授权的调用代码可纳入项目许可；仿真所需厂商库从使用者的合法工具安装中读取。不能因此给厂商原语本身另授开源许可。 |
| Gowin IDE / Programmer、授权文件、器件库、`prim_sim.v` | 作为外部工具使用，没有纳入源码发布目录。已读本机 `IDE/simlib/gw5a/prim_sim.v` 文件头，也有 Gowin 版权与保留全部权利声明。 | 继续只提供官方安装链接和路径配置，不随 Git 仓库或发布 ZIP 打包。 |
| 最终 `.fs` 位流、综合网表和构建报告 | 属于工具产生的输出，不能直接等同于工具安装包或原语库；也不能据此自动认定任何输出均获无限制再分发许可。 | 当前 `.gitignore` 已排除这些构建物。若以后发布 Release 位流，应按实际接受的工具/IP条款确认；本次不把它列为已完成授权核查。 |

本地证据：ADC 文件位于 `fpga/c_u1_full/src/gowin_adc.v`，现为 Git 忽略的本地依赖；公开参数说明见 [ADC 准备](../GOWIN_IP.md)。其余证据见 [PLL 调用](../../fpga/c_u1_full/src/audio_clock_gen.v)、[测试入口](../../scripts/test_hold01.py)、[忽略规则](../../.gitignore)。代码的版权归属不能单靠一次文本扫描证明；上表的“项目自行编写”不包括借用但尚未标注来源的内容。

### 官方条款核对结果

**Education 的用途限制可以直接确认。** Gowin 官方教育版页面明确将用途限于教育、研究等非营利非商业活动，同页提供的 Windows/Linux/Mac 软件版本正是 V1.9.11.03。该限制针对工具许可使用范围，不能由此推导原创源码自动带有“禁止商用”条款；同样也不能以项目选择 MIT/Apache 为由承诺商业工具使用已经获准。商业构建、部署计划应另核对相应工具和 IP 授权。[Gowin 教育版官方页面](https://www.gowinsemi.com.cn/software/3)

**官方旧版 EULA 不是开源许可证。** 本次从官方 CDN 读取了 2024.10 版 PDF 正文：第 2 条授予有限工具使用权；第 3 条第 (6) 项限制向他人分发软件；第 4 条保留厂商知识产权；第 5 条第 (4) 项允许协议终止后继续保留和使用先前取得的输出数据。这些条款区分软件与输出，但没有明确授予本项目 ADC 生成包装文件的公开再分发权，也没有授予将其改用 MIT/Apache 的权利。[Gowin 软件 EULA 2024.10，第 1–3 页](https://cdn.gowinsemi.com.cn/END_USER_LICENCE_AGREEMENT_FOR_GOWIN_SOFTWARE%28version%EF%BC%9A2024.10%29.pdf)

**适用版本仍有边界。** 官方教育版和商业版文档列表已列出 EULA 2026.03；当前文档下载入口要求会员登录，本次没有登录或取得该版全文。本机已安装目录未发现可直接读取、能证明安装当时接受内容的完整 EULA。因而 2024.10 是本次核实到的官方历史文本，不能擅自认定它就是本机安装适用的全部条款，也不能声称 2026.03 没有新增例外。[当前官方列表](https://www.gowinsemi.com.cn/software/3)、[英文官方协议入口](https://gowinsemi.com/en/document/chkLogin/?forward=database%2C928)

搜索结果中另有名为 `License_Agreement.pdf` 的 RISC-V for GW2A 评估协议，以及 EULA 附录中的 Arm 核条款；本项目的 GW5A ADC 不能直接套用这些不同产品的授权。

### 不携带 ADC 文件的可行方向

厂商 ADC 用户指南提供 IP Core Generator 配置和生成流程；本机随 V1.9.11.03 安装的 UG299-1.0.3E 第 4 章以 GW5A-25 为例，入口为 `Tools > IP Core Generator`。因此，可在将来的公开副本中只记录工程配置与生成步骤，让每位使用者在自己合法安装的 Gowin 软件中生成 `Gowin_ADC` 模块，再按工程相对路径放入本机。[Gowin ADC 官方用户指南入口](https://cdn.gowinsemi.com.cn/UG299E.pdf)

HOLD01 现有文件的关键参数为：`CLK_SEL=0`、`DIV_CTL=0`、`BUF_EN=12'b010000001000`、全部 `BUF_BK*_VREF_EN=0`、`CSR_ADC_MODE=1`、`CSR_VSEN_CTRL=0`、`CSR_SAMPLE_CNT_SEL=4`、`CSR_RATE_CHANGE_CTRL=5`、`CSR_FSCAL=653`、`CSR_OFFSET=0`。应按最终文件核对生成结果，不能直接采用手册版本中的默认值。[本项目参数事实](../GOWIN_IP.md)

这是减少第三方文件再分发范围的建议，**本次没有执行重新生成、移除文件或重新验证构建**。若采用该方案，仍需实际确认 GUI 配置、端口与参数一致，并重跑构建/验证；只把相同厂商代码改写进一个生成脚本，并不能解决再分发授权问题。

若希望原样保留 `gowin_adc.v` 和已构建位流，向 Gowin 确认时应给出工具版本、器件、此文件与版权头，并具体询问：能否将该生成包装文件公开放在 GitHub、接收者需要遵守什么许可、能否公开分发基于它构建的位流，以及教育版构建产物后续商业使用是否需要重新取得授权/构建。本次没有代用户发送询问。

## 第三方软件库：可以保留，但现有声明需要补全

| 实际组件 | 已核对的许可 | 源码公开条件与当前状态 |
|---|---|---|
| OpenSheetMusicDisplay 2.2.1 | BSD-3-Clause | 可再分发；保留版权、条款和免责声明，不以原作者名义背书。本地已保留顶层文本。 |
| JSZip 3.10.1 | MIT 或 GPLv3，由使用者选择 | 可按 MIT 使用；现有文件同时附 GPL 全文，不会因此强制整个项目采用 GPL。 |
| loglevel 1.9.2、typescript-collections 1.3.3、VexFlow 1.2.93 | MIT | 本地已收录对应直接依赖的文本；保留各自声明即可随项目公开。 |
| JSZip 内嵌 Pako、lie、immediate、setImmediate | 上游提供宽松许可，需按实际版本逐项匹配 | 已确认这些代码被打包，但现有合并声明没有完整覆盖。Pako 涉及 MIT 和其 zlib 来源声明；间接依赖精确版本本轮未全部锁定，不能直接套最新版本文本。 |

直接依据：[OSMD 2.2.1 LICENSE](https://raw.githubusercontent.com/opensheetmusicdisplay/opensheetmusicdisplay/2.2.1/LICENSE)、[JSZip 3.10.1 LICENSE](https://raw.githubusercontent.com/Stuk/jszip/v3.10.1/LICENSE.markdown)、[loglevel 1.9.2 LICENSE](https://raw.githubusercontent.com/pimterry/loglevel/v1.9.2/LICENSE-MIT)、[typescript-collections 1.3.3 官方包（内含 LICENSE）](https://registry.npmjs.org/typescript-collections/-/typescript-collections-1.3.3.tgz)、[VexFlow 1.2.93 LICENSE](https://raw.githubusercontent.com/0xfe/vexflow/1.2.93/LICENSE)。本地文本见 [osmd-LICENSE.txt](../../app/vendor/osmd-LICENSE.txt)。

嵌套依赖缺项并非仅根据依赖清单推测，证据为：

1. [OSMD 2.2.1 官方 source map](https://github.com/opensheetmusicdisplay/opensheetmusicdisplay/releases/download/2.2.1/opensheetmusicdisplay.min.js.map) 的 SHA-256 为 `523dfb6b784103d8000443017fb4cf5d1e9ae1fb166f648ed1d36be80ed184cd`。其中 `node_modules/jszip/dist/jszip.min.js` 与 [JSZip 3.10.1 官方包](https://registry.npmjs.org/jszip/-/jszip-3.10.1.tgz) 内同名文件一致。该包 SHA-256 为 `5117f4a2a645aeb307bf3b829c575ad58135cc97e75291e594532ab5b5b21b23`。
2. 本地 OSMD 运行库包含 `pako deflate`、`pako inflate` 标识；运行库及合并声明均缺少 Pako 的 Vitaly/Andrei 和相关 zlib 作者 Jean-loup Gailly/Mark Adler 的版权文字。现有声明只有 Pako 链接，未收录完整许可。
3. JSZip 浏览器包模块还包含 `immediate`（模块 36）、`lie`（37）、`setimmediate`（54），合并声明缺少对应作者文本。需要继续将这些实际内嵌模块与发布版本匹配。
4. JSZip 存在浏览器替代映射，不能把 `readable-stream` 的整个 Node 依赖树直接当作浏览器包内容。[该版 package.json](https://raw.githubusercontent.com/Stuk/jszip/v3.10.1/package.json)

供后续匹配使用的上游许可样本：[Pako 1.0.11 MIT](https://raw.githubusercontent.com/nodeca/pako/1.0.11/LICENSE)、[Pako 内 zlib 来源声明](https://raw.githubusercontent.com/nodeca/pako/1.0.11/lib/zlib/inflate.js)、[lie v3.3.0](https://github.com/calvinmetcalf/lie/blob/v3.3.0/license.md)、[immediate v3.0.6](https://raw.githubusercontent.com/calvinmetcalf/immediate/v3.0.6/LICENSE.txt)、[setImmediate 1.0.5](https://raw.githubusercontent.com/YuzuJS/setImmediate/1.0.5/LICENSE.txt)。**这些版本是可核查的上游样本，不是本轮确认的全部内嵌版本。**

原 [UI02 溯源 JSON](UI02_osmd_notices_provenance.json) 记录了顶层库及四个直接依赖的匹配，不能把它解释为所有间接依赖声明均已完备。本轮保留该历史记录和原许可文件的字节，没有用未经匹配的文本覆盖它们。

### 嵌入副本、SDK 和资产

- `firmware/esp32c3/src/cc_www_assets.c` 已含压缩的运行库与许可文本；[ESP 资源脚本](../../firmware/esp32c3/tools/gen_www_assets.py) 和 [Android 构建脚本](../../scripts/build_android_app.py) 都会携带这些文件。补齐许可之后，应同步重生成 C 数组并重新构建准备分发的 BIN/APK，核对包内声明，而不只修改网页目录里的文本。
- ESP-IDF 没有复制进源码候选目录。使用外部 SDK 构建与再分发 SDK/链接产物需分开处理。以后公开 ESP BIN 时，应按实际构建版本和链接组件收集 ESP-IDF、FreeRTOS、lwIP、NimBLE、C 运行库及其他实际携带组件的许可/适用 NOTICE，不能只附项目 MIT。官方也明确各文件许可头优先于总览。[ESP-IDF 官方版权说明](https://docs.espressif.com/projects/esp-idf/en/stable/esp32/COPYRIGHT.html)
- Android 源码只调用外部 SDK/API；候选中没有额外 AAR/JAR、原生库或 JDK/SDK 安装包。APK 携带网页第三方库，因此仍需保留上述网页许可。
- 没有发现独立 TTF/WOFF 字体文件；旧 VexFlow 的实际字体代码来自 Gonville。其作者对输出字体给出不附条件的使用许可，不能误套新版 VexFlow 全套字体依赖。[Gonville 作者说明](https://www.chiark.greenend.org.uk/~sgtatham/gonville/)
- [在线曲谱目录](../../app/score_catalog.js) 保留链接和元数据，没有把在线完整乐谱批量复制进源码。已核对的 [Mutopia 2238](https://www.mutopiaproject.org/cgibin/piece-info.cgi?id=2238)、[Mutopia 528](https://www.mutopiaproject.org/cgibin/piece-info.cgi?id=528) 标注 Public Domain，[OpenScore Lieder](https://raw.githubusercontent.com/OpenScore/Lieder/main/README.md) 标明 CC0。用户以后自行导入的其他曲谱不在本次授权判断中。

## 建议的发布准备顺序

1. 由真实著作权人确认原创部分采用 MIT 或其他选定许可证及署名，再添加正式 `LICENSE`，明确第三方及嵌入副本的例外。
2. 匹配并补齐 OSMD/JSZip 实际内嵌依赖的声明，刷新嵌入资源和拟发布的软件二进制。
3. 对 `gowin_adc.v` 取得明确再分发许可，或实施并验证官方工具本机生成流程；保留当前冻结原件作为本地基线。继续排除厂商工具、仿真库和授权文件。
4. 如要发布 `.fs` 或 ESP BIN/APK，再完成其适用条款和随包声明检查；源码许可完成并不自动表示全部二进制已核查。

本轮仅新增本报告、更新独立目录的 README/授权状态/第三方说明。没有应用正式许可证、补写未经核对的许可文本、修改业务代码、重生成 IP 或上传 GitHub。此记录是发布准备依据，不替代权利人的许可或专业法律意见。
