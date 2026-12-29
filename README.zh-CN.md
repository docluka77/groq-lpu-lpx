# Groq LPU / TSP 与 NVIDIA Groq 3 LPX
**一个基于公开资料、从指令调度到 RTL 和物理实现的独立复现项目。** 从一次 SRAM 读取出发，可以追到编译器如何排拍、乘积在哪一级寄存、计算结果何时到达向量单元，以及哪条路径限制了芯片频率。

[English](README.md)　·　[架构图解](docs/ARCHITECTURE.md)　·　[五页矢量图册](docs/figures/architecture.pdf)　·　[快速开始](#快速开始)　·　[完整五层](docs/NATIVE_Q12.md)　·　[验证与时序](#验证与时序)　·　[MIT](LICENSE)

> [开发分支](https://github.com/docluka77/groq-lpu-lpx/tree/rgsver/uvm-regression) · 架构核对至 [`e814578`](https://github.com/docluka77/groq-lpu-lpx/commit/e8145786375322e40d6320ca93dbc0385de10b1a)。图 3 单独展示 `e5565ee` 的历史全局布线。

[无图阅读与证据核对](docs/ARCHITECTURE.md#evidence-map) · [仓库原图](docs/figures/README.md) · [PDF 备用地址](https://cdn.jsdelivr.net/gh/docluka77/groq-lpu-lpx@14349315f8f464a122587445eba8a2fff5743ffd/docs/figures/architecture.pdf)

[![单芯片接口、八个切片和方向相反的两组流寄存器](https://cdn.jsdelivr.net/gh/docluka77/groq-lpu-lpx@14349315f8f464a122587445eba8a2fff5743ffd/docs/figures/soc.png)](docs/ARCHITECTURE.md#one-chip)

*图 1　图中打开了可选的 AXI 跨时钟桥。每条 superlane 在两个方向各有 16 条 128 位流，每拍前进一站。切片读取后，数据仍可继续转发。*

**切片顺序**　`0 NIM ⇄ 1 MEM_W ⇄ 2 SXM ⇄ 3 VXM ⇄ 4 MXM_W ⇄ 5 ICU ⇄ 6 MXM_E ⇄ 7 MEM_E`

设计依据包括 Groq 的 [ISCA 2020 单芯片论文](https://groq.humain.ai/wp-content/uploads/2024/02/2020-Isca.pdf)、[ISCA 2022 互连论文](https://groq.humain.ai/wp-content/uploads/2023/05/GroqISCAPaper2022_ASoftwareDefinedTensorStreamingMultiprocessorForLargeScaleMachineLearning-1.pdf) 和 [NVIDIA 对 Groq 3 LPX 机架的介绍](https://developer.nvidia.com/blog/inside-nvidia-groq-3-lpx-the-low-latency-inference-accelerator-for-the-nvidia-vera-rubin-platform/)。本仓库自行设计了 144 位指令编码、八个切片的位置和对应 RTL。厂商二进制兼容性未经验证。仓库的时序数字来自预测型 PDK。

## 跟踪一个操作数

假设权重已装好，西侧存储切片在第 0 拍发出读操作，第 1 拍向东注入数据。操作数走过三跳，第 4 拍抵达西侧矩阵单元。MXM 用两拍完成乘加并注入结果，再向西走一跳，第 7 拍向量单元即可使用。

[![单切片 144 位指令的字段划分，以及第 0 拍读、第 4 拍乘加、第 7 拍消费的调度示例](https://cdn.jsdelivr.net/gh/docluka77/groq-lpu-lpx@14349315f8f464a122587445eba8a2fff5743ffd/docs/figures/schedule.png)](docs/ARCHITECTURE.md#scheduling)

*图 2　每个切片有自己的 PC 和 144 位指令字。这是按编译器延迟表推演的例子，未使用仿真波形，横轴表示时间，纵轴表示切片位置。*

| 想核对的问题 | 从这里开始 |
|---|---|
| 模型如何变成指令和存储页 | [模型编译器](compiler/groq_model_compiler.py) · [汇编器](compiler/groq_assembler.py) · [GBIN 打包](sw/groq_gbin.py) |
| 切片如何发射、转发和检测冲突 | [指令定义](rtl/groq_pkg.sv) · [ICU](rtl/groq_icu_slice.sv) · [双向流网络](rtl/groq_stream_fabric.sv) |
| 二级流水如何实现每拍发射 | [乘法树和时序图](docs/ARCHITECTURE.md#matrix-slice) · [MXM RTL](rtl/groq_mxm_slice.sv) |
| 主机如何控制芯片和装载指令 | [芯片顶层](rtl/groq_lpu_chip_top.sv) · [CSR](rtl/groq_csr_ctrl.sv) · [DMA](rtl/groq_pcie_c2c_dma.sv) |
| 八芯片仿真与单芯片物理实现有哪些区别 | [集群结构图](docs/ARCHITECTURE.md#eight-chip-regression) · [VCS 测试平台](uvm_tb/vcs/prog_cluster/tb.sv) |

## 快速开始

从 Linux 的新目录开始。Python 参考模型需要 NumPy，可以独立于商业 EDA 和 PDK 运行。部分测试会重新生成 `arch_model/vectors/` 下的文件。

```bash
git clone --branch rgsver/uvm-regression https://github.com/docluka77/groq-lpu-lpx.git
cd groq-lpu-lpx
python3 -B -m unittest discover -s arch_model -p 'test_*.py' -v
```

- 查看 [Verilator 双 CDC 配置、VCS/UVM 与软件自测命令](README.md#quick-start)。商业回归需事先配置好授权工具和 Stories260K 资源，详见[环境准备](docs/WSL_RECOVERY.md)。
- [重跑两套集群配置与 Formality](docs/MXM_CTRL_RETIME.md#replay)。对比默认精度与 INT8 专用配置下生成的程序、初始化文件和读回结果。

## 八芯片执行 Stories260K 五层

[原生八槽程序和复测方法](docs/NATIVE_Q12.md)从真实 token ID 开始，执行五个完整宽度的解码器层，输出第五层残差。原 ICU 发射 144 位切片指令，Q12 VXM 扩展、32 位 SXM 和四条 SECDED MEM 通路负责非线性算子和 KV。原生构建已移除旧层解释器依赖。三次运行共 374,592 个定点值与独立 PyTorch 对拍一致。整段 16 个 token 在同步 SRAM 版本用时 83,946 个忙周期，基线 `5f0cd8c` 用时 84,093 个忙周期，原控制器用时 64,318 个忙周期。单片物理实现使用另一套顶层。

| 测试 | 实测结果 | 证据 |
|---|---|---|
| 原生切片指令 | 1,024 个点积全部匹配，768 次发出和提交。删去 NIM 发送指令后触发预期故障 | [矩阵程序](uvm_tb/vcs/linear_vliw/) |
| 两段文本 | 每次 124,864 个定点值与独立 PyTorch 逐项相同。第五层残差与 FP32 的余弦相似度分别为 0.999582 和 0.999491 | [逐层误差](docs/STORIES_FULL_VLIW.md) |
| 历史 KV | 先输入 15 个 token，再只输入第 16 个。与一次性输入 16 个 token 的 1,856 条记录逐项相同 | [原生实测数据](docs/native_layer_measured.json) |
| 原生集群结构检查 | 原参数表的 105 个逻辑读口已拆为 8 个同步分银行和 16 份查找表。两级指令存储都按 8 槽分银行 | [端口统计与复测](docs/NATIVE_Q12.md#storage-visible-after-rtl-lowering) |
| 原生集群 DC 互连修复 | 已恢复全部 8 条 LPU 到 PCS 的有效信号和数据连接，复核 2,304 个有效位和 768 个回放寄存器 | [新版网表和失效基线](docs/NATIVE_BANKS.md#rebuilt-dc-interconnect) |
| 矩阵上层等价验证 | 修复互连后，Formality 通过 46,333 个比较点。8 个 LPU 接口与 32 个程序 SRAM 为验证边界 | [覆盖范围与排除项](docs/NATIVE_BANKS.md#matrix-shell-equivalence) |
| 集群外层 LEC | 93,933/93,933 通过，含 1,024 位矩阵写回来源和 6,144 个乘除法切点。LPU 内部已单独通过 | [范围与复现](docs/NATIVE_BANKS.md#arithmetic-cutpoint-proof) |
| 集群分层等价 | LPU 51,183/51,183 通过，零未匹配，无算术切点。10 个证明边界覆盖 class.db 逻辑，944 个 SRAM 实例按黑盒处理 | [组合核对与限制](docs/NATIVE_BANKS.md#hierarchical-logic-equivalence) |
| rgsver 冻结回归 | 48 套，137 个正例通过，23 个负例命中预期。两个超时套件用相同向量重跑通过。原生层 374,592 项零差异 | [记录与范围](docs/NATIVE_BANKS.md#frozen-server-regression) |
| DMA 改动后的原生复验 | 579bc1b 的 374,592 项定点值全部一致。集群实际使用的 10 位地址 DMA 经 Formality 比较，847/847 通过 | [复验和反例](docs/NATIVE_BANKS.md#native-replay-after-the-dma-change) |
| 完整集群 ASAP7 门级映射 | 18 组网表组装出 192 个逻辑模块定义，按实例展开为 15,323,298 个标准单元和 944 个预测 SRAM 宏 | [实测计数、检查和复现步骤](docs/NATIVE_BANKS.md#complete-asap7-gate-map) |
| 完整深度 IMEM 布图 | OpenROAD 已安放全部 512 个 IMEM 宏，核实 1,536 个独立补零驱动。完整集群导入触及 20 GiB 上限 | [布图检查及导入限制](docs/NATIVE_BANKS.md#hierarchical-storage-floorplans) |
| IMEM 全局布线 | 512 个宏、1,496 个时钟接收端，溢出 0/0/0。2 ns 下 SS 的 setup 和 hold 裕量为 −4,623.54 和 −2,272.33 ps，时序未收敛 | [双角数据及合法化方法](docs/NATIVE_BANKS.md#compact-imem-global-route) |
| 初版整体 IMEM 门级验证 | 单位延迟下 262,144 个槽全部一致。默认延迟在第 2,048 行第 6 槽失败。未加 SDF | [跨页诊断](docs/NATIVE_BANKS.md#imem-gate-replay) |
| 指令槽物理实现 | 单槽 64 宏在 2 ns 下双角建立、保持均通过。八份槽布线网表接回原映射 ICU，VCS 默认延迟下 262,144 个槽位全部一致 | [范围与验收](docs/NATIVE_BANKS.md#physical-instruction-slot) |
| 外层指令存储与 ICU | 8 槽及父层布线网表在 VCS 默认延迟下通过 262,144 次读取。全局布线零溢出，双角均未满足 2 ns | [时序与失败对照](docs/NATIVE_BANKS.md#routed-imem-with-icu) |
| KV 布线后门级验证 | 恢复 512 个断连输入，VCS 读回 786,432 位全对。64 个 SRAM，全局布线零溢出，608 个寄存器端点仍无约束 | [导入故障与双角数据](docs/NATIVE_BANKS.md#kv-global-route-and-gate-replay) |
| 集群网表导入 | VCS 发现两个悬空校验位。修正后 OpenDB 独立导入 13 组探针，944 颗 SRAM 的网表含 5,192 个输入缓冲和 5,143 个输出缓冲 | [引脚检查与范围](docs/NATIVE_BANKS.md#output-aliases-at-sram-boundaries) |
| 矩阵存储分区 | 3 种设计对应 288 颗宏。缓冲后的指令银行双角时序及电气检查通过。两种 MEM 的门级 ECC 测试通过，时序仍有违例 | [分区实测](docs/NATIVE_BANKS.md#matrix-sram-partitions) |
| CFG 配对布局与全局布线 | 80 宏，2 ns。SS 建立 +100.90 ps、保持 +186.67 ps。双角时序通过，转换时间、电容违例和溢出均为零。VCS 门级回放通过 | [实测数据](docs/NATIVE_BANKS.md#paired-cfg-route) |
| 集群映射前清单 | DC 和 Yosys 均确认 944 个 SRAM 实例，另有 218 个逻辑数组。首轮映射触及进程内存上限 | [逐实例检查与原始告警](docs/NATIVE_BANKS.md#full-pre-map-inventory) |
| 参数与取指存储 | DC 保留 80 个参数宏和 512 个外层指令宏。Formality 分别通过 5,784 和 29,235 个比对点。宏内部行为另用 VCS 模型验证 | [地址映射、实测与边界](docs/NATIVE_BANKS.md) |
| 分银行回归 | 共 18 次仿真。两组四套回归各通过 8 个正例和 5 个指定故障用例，兼容性测试共用同一次运行 | [逐例结果与哈希](docs/NATIVE_Q12.md#banked-replay-and-compatibility-tests) |
| IHP SG13G2 整层功能仿真 | 每例实测 616 个数据宏和 160 个 ECC 宏。三组正例共 374,592 项定点值零差异，两组负例均触发指定故障 | [宏计数、模型与轨迹指纹](docs/NATIVE_BANKS.md#whole-layer-ihp-functional-replay) |
| 早期独立平坦参数块布线 | 80 个 ASAP7 预测宏，2 ns 下全局布线溢出 0/0/0。SS 建立余量 −795.75 ps、保持余量 −1,223.97 ps，时序尚未收敛 | [双角诊断与模型限制](docs/NATIVE_BANKS.md#parameter-block-physical-diagnostic) |
| `5f0cd8c` 的九个执行模块 | DC 与 Formality 基于 class.db 的 94,629 个比较点全部通过。完整集群通过 DC 源码分析 | [逐模块结果及遗留诊断](docs/NATIVE_Q12_LEC.md) |

## 验证与时序

[DOT 尺度控制与 DMA 奇偶校验整合](docs/DOT_DMA_INTEGRATION.md)保持 DOT 两周期延迟和 II=1。
[48 套回归](uvm_tb/vcs/snapshot_dot_dma.json)包含 137 个正常通过和 23 个预期失败。
DC/Formality 通过 269 点，独立 ABC 证明覆盖 ASAP7 网表的 164 个次态位和 105 个输出位。
双角全局布线后的 hold 已转正。两条网络修复版的 TT/SS setup WNS 仍为
−1137.3966/−2224.2964 ps，有 1 个转换时间违例。后续单网对照产生 25 个违例，
保留两网修复版作为后续起点。[布线路径审计](docs/DOT_DMA_INTEGRATION.md#what-limits-the-routed-chip)
给出了 DOT、FIFO 分段延迟和 DMA、IMEM 控制寄存器对应的端点数量。历史 FP32 精确比对仍未通过。

[DOT 与 FIFO 路径实测](docs/CHIP_DOT_DMA_PROBES.md)按固定起点分别追踪
两侧 SRAM 写授权和奇偶校验错误路径。新版审计逐位核对 FIFO 的写入与保持逻辑，
并在归档 B 网表上核清全部 88,290 个端点。

[12 个存储体地址控制负载优化](docs/CHIP_BANK_ADDRESS_TIMING.md)叠加 IMEM 并列抽头后，默认 DOT 缩存储全芯片的 TT/SS 违例从 F 版 11,161/33,938 个降至 6,617/33,920 个。归约树实验版的最差裕量更好，违例端点更多。两版均为预测型 ASAP7 布局前结果，1200 ps 尚未闭合。

[DOT 与存储控制组合实验](docs/DOT_CSA_MEMORY.md)在归约树试验网表上优化两处 FIFO 负载，TT 全局减少 1,000 个违例。后续 IMEM 抽头在固定起点下消除 5,877 个 TT 违例，但全局违例数未降。两角仍未闭合。

[IMEM 行命中到 DMA 存储控制的缓冲优化](docs/IMEM_GRANT_TIMING.md)在使用默认 DOT 的 F 网表上消除了 1,353 个 TT、18 个 SS 违例，两角均无新增违例。各有 18 个端点裕量下降。1200 ps 布局前仍有 9,808/33,920 个违例端点，与下方 DOT 实验分开计量。

[16 路 DOT 进位保存归约实验](docs/DOT_CSA_TIMING.md)通过独立引擎 RTL 到 DC 门级直接等价 269/269 点及 5 套专项回归。缩存储全芯片在 1200 ps 布局前的 TT/SS setup WNS 为 −777.6227/−1715.8754 ps。相对先前 FIFO 方案，两角总负裕量与违例数仍有回退，默认 RTL 保持不变。

[`4ab2e8c` 全量 VCS 回归](docs/REGRESSION_4AB2E8C.md)在同一版 RTL 上跑完 **48 套、160 个用例**。137 项正例通过，23 项故障注入均按预期触发，未出现非预期结果。[逐案记录](uvm_tb/vcs/snapshot_4ab2e8c.json)包含种子、判据及日志哈希。三组五层整数轨迹逐字节一致。单独的零编译警告检查和历史 FP32 统计值严格比对仍未通过。

[模式 5 尺度修复](docs/DOT_E4M3.md)同步更正了 DOT 硬件与两套 DPI 的 E4M3 非正规数指数。相同 262,144 个 VCS 向量从 22,428 个不符降至零。5 项有界 SAT、双 CDC 原始 -Wall、芯片 7/7 及两种程序集群各 6/6 均通过。硬件仍按 32 个乘积共享一对尺度。下列累计覆盖与时序数据各自对应修复前的版本。

[KV 和 AXI 时序实验](docs/INGRESS_TRIALS.md)以独立补丁归档。提前存储校验位使 FIFO 读指针指定位的最差裕量在 TT/SS 改善 96.5320 / 145.6347 ps，但芯片整体 setup 裕量损失 10.5683 / 12.0476 ps，生产 RTL 保留原实现。

[FIFO 读指针时序实验](docs/CHIP_FIFO_TIMING.md)在 9 个 DOT 引脚直连的基础上，再将一个反相器输入接回原始驱动。1200 ps 布局前 TT 角消除 661 个 setup 违例，TT/SS 负裕量合计的绝对值分别下降 40.47% 和 8.31%。两角仍有 11,161/33,938 个违例端点，WNS 为 −943.3392/−2025.0275 ps。另一个独立 DOT 方案略微改善了最差裕量，但 SS 总负裕量恶化。

[DOT 关键负载直连](docs/CHIP_DOT_LOADS.md)在 `4ab2e8c` 新映射的单 Superlane 缩小存储全芯片上，分两轮将 9 个数据引脚接回原始驱动。1200 ps 布局前 TT/SS setup WNS 改善 20.0082/41.2752 ps，仍为 −943.3392/−2025.0275 ps。hold 和电气检查通过，11,822/33,938 个 setup 违例端点均未消除。

[DMA 分侧写授权](docs/DMA_LOCAL_GRANTS.md)将 1200 ps 布局前核心 setup 最差裕量改善到 TT −963.3474 ps、SS −2066.3027 ps。两角总负裕量均有改善，违例端点分别减少 677、8 个。FIFO 读指针路径退化，整芯片 setup 仍未闭合。

[DMA 改动前的修正版全芯片](docs/DOT_SCALE_TIMING.md)在 1200 ps 下的 TT、SS 最差 setup 裕量为 −986.5133、−2114.5181 ps，hold 为正。Formality 的 584,360 个比较点只覆盖插入的缓冲树。该结果使用预测型 ASAP7、布局前理想时钟和零线网 RC。

[独立 16 路 DOT 门级复测](docs/DOT_GATE.md)逐拍核对全部 105 位输出，8,192 拍无差异，模式 5 的 262,144 个数值向量全部通过。Formality 匹配了全部 269 个比较点，验证阶段超时，直接等价仍待完成。

[FP4 块掩码后移实验](docs/DOT_MASK_TRIAL.md)使布局前 TT、SS 最差 setup 裕量改善 332.8950、580.8194 ps。两个角的违例端点均增加，总负裕量恶化。保留两级复验补丁，生产 RTL 仍采用修正版基线。

[DOT 直接等价验证](docs/DOT_GATE.md#rebalanced-direct-proof)在原 RTL 重新综合的 DC 示例库网表上通过 **269/269** 个比较点，包含原先未决的 31 个求和位。保留全部寄存器位、仅对 64 个符号转换减法器设置验证优先级，逻辑深度从 138 级降至 58 级，示例库面积增加 4,100 单位。旧网表仍为 238/269，ASAP7 网表和全芯片直接等价仍待完成。

[解码调度复测](docs/DECODE_REPLAY.md)核对了 8 颗芯片的 2,842,176 次传输，904 次预测与对应的滚动调度逐项一致。尾部预加载的 456 次预测按槽位和换入代次对齐后全部一致。16 用户长测的 8,192 次预测也全部匹配参考。[全长网络解码](docs/DECODE_REPLAY.md#full-length-network-decode)的 284 次预测与驻留式执行逐项相同，其中包含 256 个生成 token。按尺度修复前 `b7ebf96` 的清单逐案核实，累计覆盖 44/44 套，129 项通过、18 项预期失败。此后分支已扩展到 48 套，旧版统计不能代表当前 RTL 的全量回归。固定 16 用户的配对用例中，屏障调度与启用提前发射、II=2 的滚动调度在同一退休窗口定义下分别达到每百万仿真周期 445.185 和 735.730 个反馈 token。

[Stories260K 输入与反馈核查](docs/TURBO_POOL_INPUTS.md)完成后，同版生产 RTL 累计覆盖 38/44 套 VCS 回归，114 项通过、18 项预期失败。64 槽三案共退休 2,336 次请求。64 用户同时活跃的 9262 用例首 token 延迟中位数为 500,858 拍，共同解码窗口内吞吐为 1,914.57 token/百万拍。统计已排除最后一个用户完成预填充前的反馈。这些数据来自解码池子系统仿真。

[DOT 预选实验和 APB 回归](docs/DOT_PRESELECT.md)新增芯片测试 9507。该阶段同版生产 RTL 累计覆盖 37/44 套 VCS 回归，111 项通过、18 项预期失败。试验补丁使布局前全芯片 setup 裕量在 TT 和 SS 分别退化 87.8634 ps 和 85.7444 ps，主线保留 MEM 地址预选版。第二次试验的独立模块时序改善，但全芯片 SS 裕量退化 171.3030 ps。第三次试验将符号处理前移至左移之前，TT 和 SS 的最差裕量分别改善 207.7719 和 376.2986 ps，违例端点却分别增加 8 和 33 个，两个角的总负裕量也都变差，因此保留为实验补丁。候选通过分段 SAT 和 Formality 切点比较，未切分的直接 RTL 比较超时。

[LPX 交叉验证](docs/LPX_DPI_RECOVERY.md)新增 DOT、PCS 和 DMA 的 VCS 清单。正常运行通过 10,800 次比较，故障注入在三个模块都被检出。修正后的 DPI 通过 655,360 次算术核对。计入新增套件和 turbo_replay 后，当时同版芯片 RTL 累计覆盖 30/44 套，87 项通过、18 项预期失败。

[MEM 地址预选与全芯片端点核查](docs/MEM_ADDRESS_PRESELECT.md)使 SS 角 ICU 和 MBIST 裕量分别改善 26.1583 ps 和 70.1517 ps。缩小存储配置下，1200 ps 布局前核心 setup 仍为 TT −955.0883 ps、SS −2048.9241 ps，TT 退化 0.8869 ps。两角最差路径都进入低精度 DOT 引擎。新旧精简配置 LPU RTL 直接等价通过 100,681 点。本版快照覆盖 VCS 28/43 套，84 项通过、17 项预期失败。下文旧版回归和布线数据只适用于各自的 RTL。

[宽乘积 Split-KV 调度](docs/SPLIT_KV_WIDE.md)沿用 144 位指令。固定 32K 样例的 RTL 实际读回与 FP64 参考余弦从 0.584197 提升至 0.792598，执行从 34,898 拍降至 34,094 拍。两段仍由主机转交状态，原调度及二进制保持兼容。

[真实权重首层投影与解码](docs/LAYER0_READBACK.md)增加了 10 个投影程序和 5 套 Stories260K 解码测试。芯片 RTL 保持不变，跨编译器和启动脚本版本的结果按清单去重，累计覆盖 31/43 套，94 项通过、17 项预期失败、0 项意外失败。Qwen 投影仍由主机完成 K 维归约和反量化。

[8 行 SRAM 写译码试验](docs/SRAM_WRITE_DECODE.md)通过了全状态 SAT、四态读写和模块门级等价检查。全芯片 SS 角 ICU 与 MBIST 裕量分别退化 37.0825 ps 和 35.1974 ps。主线保留原 SRAM 实现，候选补丁和验证脚本单独归档。

[编译器与回归修复](docs/REGRESSION_REPAIRS.md)已覆盖当前 43 套 VCS 清单中的 24 套，72 项通过、16 项预期失败、0 项意外失败。修复了 4 个短上下文 Split-KV 程序的越界读取。32K 用例通过主机转交第一段 RTL 的实际输出，独立的 Qwen2.5 采样器归档重放通过 64 步、384 个字段的核对。

[NIM 预选后的全芯片映射分析](docs/NIM_PRESELECT.md#chip-timing-after-nim-preselection)显示，SS 角 ICU 使能路径改善 93.8465 ps，仍为 −740.9033 ps。乘积输入仍有 6,157/8,192 个端点违反 setup。该结果使用布局前理想时钟。

[NIM 操作数预选](docs/NIM_PRESELECT.md)把流选择和路由计算提前到指令发射前。
INT8 流水配置的新旧 LPU RTL 直接等价通过 100,681 个比较点。
NIM 模块在两套门级流程中各通过 1,209 点。[上一版 KV 全芯片映射](docs/KV_CHIP_TIMING.md)
加缓冲后，两个握手输出的 8 项检查均通过。SS 角的 ICU 使能与归约路径仍分别差 834.75 和 782.42 ps。

[KV 输入](docs/KV_INGRESS.md)新增 **kv_in_ready_o** 和 **kv_pending_o**。
发送端应保持输入直到握手，复用 SRAM 前需等待写入完成。1、2、4 个 Superlane 在推断存储
与外部 SRAM 模型上的 KV 和 DMA 测试均通过。[上一版 MEM 的布局前测量](docs/MEM_CHIP_TIMING.md)
显示乘积输入 setup 裕量为 TT +28.58 ps、SS −569.65 ps，SS 的 ICU 使能路径仍差 847.50 ps。

[MEM 并发写修复](docs/MEM_HOST_WRITES.md)保留了主机与 VLIW 同拍写入不同 bank 的两个全字。
旧版出现 10 次读回错误和 2 次冲突漏报。修复后，推断存储与外部 ASAP7 模型的独立
读回检查均通过，两种配置的芯片与集群 VCS/UVM 回归各通过 18 项。
[修复前的 ICU 重映射基准](docs/ICU_ROW_TIMING.md#remap-after-tying-off-disabled-outputs)在布局前
仍有 1,197.91 ps 的 SS 使能路径缺口。

[寄存行选与缓冲树实测](docs/ICU_ROW_TIMING.md)使用 `d9d2b81` 的缩小存储配置和
ASAP7 预测型工艺，核心周期保持 1,200 ps。SS 遥测读路径由 −752.51 改善至
−228.91 ps。乘积输入 setup 违例在 TT 从 2,701 降至 0，在 SS 从 7,824 降至 6,450。
新增行选输入仍有 39 个 SS 违例，ICU 使能路径在 SS 退化至 −1,190.69 ps。
这些数字仅覆盖布局前的定向检查。

[八行指令存储的寄存行选](docs/ICU_REGISTERED_ROW.md) 保持 144 位发射时序。
启用行选的芯片通过 6/6 个 VCS 种子，两种集群配置各通过 6/6。ICU 与 IMEM
启用模式通过模块级等价检查。关闭模式直接输出常零后，原有 64 个
未匹配点全部消除。ICU 两种模式均通过 DC、ASAP7 模块级比较。全芯片映射数据
对应修复前的启用版源码快照。

在同一份 ASAP7 寄存器存储网表上，[全芯片扇出对照](docs/CHIP_FANOUT.md)中两个权重银行选择寄存器到全部 8,192 个乘积端点的最差 setup 裕量为 TT +420.65 ps、SS +24.03 ps。放开起点后，TT 仍有 2,701 个端点违例，SS 有 7,824 个。Formality 通过新增缓冲网络的 230,991 个比较点。这组数据来自布局前分析，未计入布线寄生。

四版布局前网表中，每个 [MXM 权重银行选择信号](docs/MXM_CTRL_RETIME.md#weight-bank-select-loads-before-placement)的反相和正相网络分别驱动 2,184 和 2,181 个引脚。两角最差乘积输入路径均从东侧选择寄存器发出。

[ASAP7 SRAM 掩码修复](docs/ASAP7_SRAM_MASKS.md)后，通用 72 位接口的主行和备用行各通过 512 种掩码。芯片顶层固定全字写，每个子字继续使用两个宏。推断存储和外部模型各通过 18 个 VCS 用例。归档 SRAM 库只有 TT 时序表。

[全芯片 March 对照](docs/SRAM_MARCH_RETENTION.md#full-chip-comparison-before-placement)中，`c0a1398` 的映射标准单元降至 768,238 个。布局前 SS 下，MBIST 建立裕量改善 3,470.1 ps 至 −6,126.8 ps，乘积输入没有改善，归约退化 10.4 ps。两角均未收敛。

[SRAM March 修复](docs/SRAM_MARCH_RETENTION.md)解决读后睡眠导致的漏报和误报。8×72 推断存储通过四项 SAT、DC 810 点和 ASAP7 814 点等价检查。[同源复跑](docs/SRAM_MARCH_RETENTION.md#mapping-repeatability)得到两种映射，独立模块的 SS 裕量均为负，变化方向受映射影响。

[全芯片 IMEM 对照](docs/IMEM_PREDECODE.md#full-chip-comparison-before-placement)中，`164467d` 映射单元减少 11,873 个。布局前 SS 下，MXM 所有 PC 位到 APB 的最差建立裕量从 −10,765.5 ps 改善到 −1,253.2 ps。单看 PC[101] 则退化 237.1 ps，成为新的最差位。两角的七组定向检查都仍有违例。

[八行 IMEM 预译码](docs/IMEM_PREDECODE.md)使该模块的映射面积降低 10.50%。独立取指路径的 SS 建立时间裕量为 +21.85 ps。新旧 RTL、DC 原生 SVF 和 ASAP7 跨工具等价检查各通过 10,376 个比较点。

[全芯片布局前对照](docs/MXM_ZERO_TELEMETRY.md#full-chip-comparison-before-placement)显示，SS 下 PC[101] 到 APB 的建立时间裕量从 −3103.1 ps 改善到 −1016.2 ps。映射标准单元增加 0.84%。覆盖全部 MXM PC 位的检查仍未通过，TT 下 MBIST 裕量下降 125.1 ps。新版尚未布线。

[INT8 遥测](docs/MXM_ZERO_TELEMETRY.md)现在先统计各候选流的零字节，再选择 5 位结果。新旧 RTL 的 APB 定向测试均读到运行时 7、停发时 32，新增模块通过 DC 和 ASAP7 两套直接等价检查。下方布线数据仍对应旧设计。

[WSL 复跑记录](docs/WSL_RECOVERY.md)覆盖双 CDC 严格 lint、18 项 VCS 专项、软件自测、CSR 与 ICU 属性、MXM 对拍和 5 项 DC 分层等价检查。均已通过。另见[按公开资料核对的架构差距](docs/GROQ_PPA_AND_GAP_ANALYSIS.md#4-architecture-gaps-by-generation)。

[独立列进位选择实验](docs/MXM_CTRL_RETIME.md#west-column-carry-selection-experiment)在 SS 下改善了 75.99 ps，但未达到 1,200 ps 目标。全芯片 RTL 仍使用原累加器。

以下结果归档至 [`e5565ee`](https://github.com/docluka77/groq-lpu-lpx/commit/e5565ee5e1851ae487cbaf5dc396ef1a470c6253)。各行对应不同测试平台和硬件范围。

| 验证对象 | 归档结果 | 证据 |
|---|---|---|
| 单芯片集成 | VCS/UVM 6/6，通过 1、2、4 条 superlane 的 RUN 与 MBIST 同时置位用例 | [功能验证](docs/MXM_CTRL_RETIME.md) |
| 八芯片可编程集群 | 两种配置各 6/6。用例 9106 从 Stories260K 裁剪权重，使用合成的历史 KV，**569 周期**核对 3 项读回。完整模型精度未由此用例验证 | [程序与用例](docs/MXM_CTRL_RETIME.md) |
| INT8 MXM 流水 | 新旧 RTL 与独立标量模型逐拍比较，共 12,288 个采样沿 | [对拍脚本](synth/dc_fm_openroad/run_mxm_retime.sh) |
| 模块级等价性 | DC 五项共 14,228 点，ASAP7 五项共 13,956 点。后者部分使用经过 SAT 检查的算术归一化参考 | [LEC 覆盖范围](docs/MXM_CTRL_RETIME.md#cross-tool-equivalence-on-predictive-asap7) |

[后续布局前分析](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/docs/MEM_ADDRESS_PRESELECT.md)使用 `a5fd3c1` 的单条 superlane、缩小的触发器存储和理想时钟。最差路径从 `csr_dot_mode[2]` 到低精度 DOT 加法树，核心 setup 为 TT −955.0883 ps、SS −2048.9241 ps。下面的旧版布线含估算线延迟，两组结果不能直接比较。

### 历史全局布线 · e5565ee

本次顶层配置使用一条 superlane，每个存储切片 4 个 bank、3 位行地址，每个切片 8 条指令空间。启用了东西两侧 INT8 MXM、流水化 VXM 和采样器、LPX 引擎和 AXI 跨时钟桥。**核心时钟目标为 1,200 ps，双角 setup 仍有违例。** 两角 hold、最大转换时间和最大电容均通过。

| ASAP7 工艺角 | 核心 setup | 核心 hold | 主机 setup | 主机 hold |
|---|---:|---:|---:|---:|
| TT · 0.70 V · 25 °C | −2,306.94 ps | +24.61 ps | +1,465.54 ps | +43.95 ps |
| SS · 0.63 V · 100 °C | −3,702.11 ps | +32.08 ps | +1,076.30 ps | +63.61 ps |

[![PC 检查经 MXM 输入选择和零值计数到 APB 读数据的最差路径，以及四组定向时序检查](https://cdn.jsdelivr.net/gh/docluka77/groq-lpu-lpx@14349315f8f464a122587445eba8a2fff5743ffd/docs/figures/timing.png)](docs/ARCHITECTURE.md#timing)

*图 3　旧版本的最差路径经过 PC 范围检查、东侧 MXM 操作数选择和零值计数，终点是 APB 读数据。后续 INT8 实现改成先对候选流计数，再选择计数结果。*

[双角路由报告](docs/CHIP_ASAP7_DUAL_CORNER.md#pc-and-activation-fanout) · [实测 JSON](synth/dc_fm_openroad/ppa_measured.json) · [量产差距审计](docs/COMMERCIAL_READINESS_AUDIT.md)

以上使用预测型 ASAP7 的 M2–M9 全局布线估算寄生。全局布线溢出为零，详细布线 DRC、提取后时序、代工签核和完整顶层 RTL 到门级网表的等价性仍待完成。

## 继续阅读

- [存储与 ECC](sram_ip/README.md) · [采样器流水](docs/SAMPLER_PIPELINE.md) · [链路重传](docs/pcs_and_switch_review.md)
- [算子回归](docs/LLM_OPERATOR_BENCHMARKS.md) · [Qwen 与 32K 长上下文](docs/COMMERCIAL_32K_7B_CHIP_EVAL.md)。历史报告包含 RTL 用例和 GPU 评测，两者分开解读。569 周期不能直接换算成完整模型的每秒生成量。
- [工程文档目录](docs/README.md) · [架构差距审计](docs/GROQ_ARCH_GAP_AUDIT.md) · [原版模块目录和测试矩阵](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/README.md)

本项目独立开发，与 Groq 或 NVIDIA 无隶属关系。项目代码使用 [MIT 许可证](LICENSE)，外部权重、PDK、工具及引用资料遵循各自授权。
