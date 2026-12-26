# Groq LPU / TSP 与 NVIDIA Groq 3 LPX
**一个基于公开资料、从指令调度到 RTL 和物理实现的独立复现项目。** 从一次 SRAM 读取出发，可以追到编译器如何排拍、乘积在哪一级寄存、计算结果何时到达向量单元，以及哪条路径限制了芯片频率。

[English](README.md)　·　[架构图解](docs/ARCHITECTURE.md)　·　[五页矢量图册](docs/figures/architecture.pdf)　·　[快速开始](#快速开始)　·　[验证与时序](#验证与时序)　·　[MIT](LICENSE)

> [开发分支](https://github.com/docluka77/groq-lpu-lpx/tree/rgsver/uvm-regression) · 架构核对至 [`e814578`](https://github.com/docluka77/groq-lpu-lpx/commit/e8145786375322e40d6320ca93dbc0385de10b1a)。图 3 单独展示 `e5565ee` 的历史全局布线。
> `main` 保留[较早的源码与说明](https://github.com/docluka77/groq-lpu-lpx/blob/f3cd4d52701f6dcc04840ee2d8d9a406255a0d89/README.md)。复现请按下方命令克隆开发分支。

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
| 模型如何变成指令和存储页 | [模型编译器](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/compiler/groq_model_compiler.py) · [汇编器](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/compiler/groq_assembler.py) · [GBIN 打包](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/sw/groq_gbin.py) |
| 切片如何发射、转发和检测冲突 | [指令定义](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/rtl/groq_pkg.sv) · [ICU](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/rtl/groq_icu_slice.sv) · [双向流网络](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/rtl/groq_stream_fabric.sv) |
| 二级流水如何实现每拍发射 | [乘法树和时序图](docs/ARCHITECTURE.md#matrix-slice) · [MXM RTL](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/rtl/groq_mxm_slice.sv) |
| 主机如何控制芯片和装载指令 | [芯片顶层](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/rtl/groq_lpu_chip_top.sv) · [CSR](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/rtl/groq_csr_ctrl.sv) · [DMA](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/rtl/groq_pcie_c2c_dma.sv) |
| 八芯片仿真与单芯片物理实现有哪些区别 | [集群结构图](docs/ARCHITECTURE.md#eight-chip-regression) · [VCS 测试平台](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/uvm_tb/vcs/prog_cluster/tb.sv) |

## 快速开始

从 Linux 的新目录开始。Python 参考模型需要 NumPy，可以独立于商业 EDA 和 PDK 运行。部分测试会重新生成 `arch_model/vectors/` 下的文件。

```bash
git clone --branch rgsver/uvm-regression https://github.com/docluka77/groq-lpu-lpx.git
cd groq-lpu-lpx
python3 -B -m unittest discover -s arch_model -p 'test_*.py' -v
```

- 查看 [Verilator 双 CDC 配置、VCS/UVM 与软件自测命令](README.md#quick-start)。商业回归需事先配置好授权工具和 Stories260K 资源，详见[环境准备](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/docs/WSL_RECOVERY.md)。
- [重跑两套集群配置与 Formality](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/docs/MXM_CTRL_RETIME.md#replay)。对比默认精度与 INT8 专用配置下生成的程序、初始化文件和读回结果。

## 验证与时序

以下结果归档至 [`e5565ee`](https://github.com/docluka77/groq-lpu-lpx/commit/e5565ee5e1851ae487cbaf5dc396ef1a470c6253)。各行对应不同测试平台和硬件范围。

| 验证对象 | 归档结果 | 证据 |
|---|---|---|
| 单芯片集成 | VCS/UVM 6/6，通过 1、2、4 条 superlane 的 RUN 与 MBIST 同时置位用例 | [功能验证](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/docs/MXM_CTRL_RETIME.md) |
| 八芯片可编程集群 | 两种配置各 6/6。用例 9106 从 Stories260K 裁剪权重，使用合成的历史 KV，**569 周期**核对 3 项读回。完整模型精度未由此用例验证 | [程序与用例](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/docs/MXM_CTRL_RETIME.md) |
| INT8 MXM 流水 | 新旧 RTL 与独立标量模型逐拍比较，共 12,288 个采样沿 | [对拍脚本](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/synth/dc_fm_openroad/run_mxm_retime.sh) |
| 模块级等价性 | DC 五项共 14,228 点，ASAP7 五项共 13,956 点。后者部分使用经过 SAT 检查的算术归一化参考 | [LEC 覆盖范围](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/docs/MXM_CTRL_RETIME.md#cross-tool-equivalence-on-predictive-asap7) |

[后续布局前分析](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/docs/MEM_ADDRESS_PRESELECT.md)使用 `a5fd3c1` 的单条 superlane、缩小的触发器存储和理想时钟。最差路径从 `csr_dot_mode[2]` 到低精度 DOT 加法树，核心 setup 为 TT −955.0883 ps、SS −2048.9241 ps。下面的旧版布线含估算线延迟，两组结果不能直接比较。

### 历史全局布线 · e5565ee

本次顶层配置使用一条 superlane，每个存储切片 4 个 bank、3 位行地址，每个切片 8 条指令空间。启用了东西两侧 INT8 MXM、流水化 VXM 和采样器、LPX 引擎和 AXI 跨时钟桥。**核心时钟目标为 1,200 ps，双角 setup 仍有违例。** 两角 hold、最大转换时间和最大电容均通过。

| ASAP7 工艺角 | 核心 setup | 核心 hold | 主机 setup | 主机 hold |
|---|---:|---:|---:|---:|
| TT · 0.70 V · 25 °C | −2,306.94 ps | +24.61 ps | +1,465.54 ps | +43.95 ps |
| SS · 0.63 V · 100 °C | −3,702.11 ps | +32.08 ps | +1,076.30 ps | +63.61 ps |

[![PC 检查经 MXM 输入选择和零值计数到 APB 读数据的最差路径，以及四组定向时序检查](https://cdn.jsdelivr.net/gh/docluka77/groq-lpu-lpx@14349315f8f464a122587445eba8a2fff5743ffd/docs/figures/timing.png)](docs/ARCHITECTURE.md#timing)

*图 3　旧版本的最差路径经过 PC 范围检查、东侧 MXM 操作数选择和零值计数，终点是 APB 读数据。后续 INT8 实现改成先对候选流计数，再选择计数结果。*

[双角路由报告](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/docs/CHIP_ASAP7_DUAL_CORNER.md#pc-and-activation-fanout) · [实测 JSON](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/synth/dc_fm_openroad/ppa_measured.json) · [量产差距审计](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/docs/COMMERCIAL_READINESS_AUDIT.md)

以上使用预测型 ASAP7 的 M2–M9 全局布线估算寄生。全局布线溢出为零，详细布线 DRC、提取后时序、代工签核和完整顶层 RTL 到门级网表的等价性仍待完成。

## 继续阅读

- [存储与 ECC](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/sram_ip/README.md) · [采样器流水](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/docs/SAMPLER_PIPELINE.md) · [链路重传](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/docs/pcs_and_switch_review.md)
- [算子回归](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/docs/LLM_OPERATOR_BENCHMARKS.md) · [Qwen 与 32K 长上下文](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/docs/COMMERCIAL_32K_7B_CHIP_EVAL.md)。历史报告包含 RTL 用例和 GPU 评测，两者分开解读。569 周期不能直接换算成完整模型的每秒生成量。
- [工程文档目录](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/docs/README.md) · [架构差距审计](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/docs/GROQ_ARCH_GAP_AUDIT.md) · [原版模块目录和测试矩阵](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/README.md)

本项目独立开发，与 Groq 或 NVIDIA 无隶属关系。项目代码使用 [MIT 许可证](LICENSE)，外部权重、PDK、工具及引用资料遵循各自授权。
