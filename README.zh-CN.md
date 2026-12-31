# Groq LPU / TSP 与 NVIDIA Groq 3 LPX

[English](README.md) · [物理实现图解](docs/imem/README.zh-CN.md) · [可放大版图 PDF](docs/imem/placement.pdf) · [18 页图册](docs/imem/imem-atlas.pdf) · [模型执行](docs/model/README.zh-CN.md) · [八切片架构](docs/streaming/README.zh-CN.md) · [快速开始](#快速开始)

本项目用 SystemVerilog 和编译器研究张量流处理器。下面跟踪一条 1,152 位指令行如何从八个 144 位存储槽进入指令控制单元（ICU），并对照门级回放、布线与静态时序结果。

**单槽在 2 ns 下通过 TT 和 SS 时序检查。八槽接入 ICU 后，门级回放读对了全部 262,144 个槽字，父层建立和保持时序仍有违例。** 本节采用预测型 ASAP7 工艺和全局布线估算寄生参数，尚未完成详细布线及签核。

[![八槽父层展开与ICU单元位置](docs/imem/01-parent.svg)](docs/imem/README.zh-CN.md#layout)

[放大查看全部单元与 ICU 局部版图](docs/imem/placement.pdf) · [实测表及复现方法](docs/imem/measurements.md) · [路径与门级记录](docs/imem/trace.md) · [可编辑结构图](docs/imem/architecture.drawio)

## 八槽 IMEM 与 ICU 的实际布局

单槽将 32,768 行分成 16 页，每页并联四个 2,048 × 39 宏，最后一列仅使用 27 位。八个槽共享同一份子块版图，展开后共 **512 个 SRAM 宏和 4.50 MiB 有效指令容量**。上图按实际坐标和镜像方向绘制，红点对应父层的 952 个寄存器。

<details>
<summary>查看地址译码、宏阵列、单槽路径、平铺对照、M2–M7 引导分布及父层时钟</summary>

[![18位主机地址和四列数据映射](docs/imem/02-address.svg)](docs/imem/README.zh-CN.md#organization)

[![单槽64个SRAM实际布局](docs/imem/03-array.svg)](docs/imem/README.zh-CN.md#organization)

[![选择页寄存器及输出路径](docs/imem/04-leaf.svg)](docs/imem/README.zh-CN.md#organization)

[![平铺与分层布局对照](docs/imem/05-partition.svg)](docs/imem/README.zh-CN.md#partition)

[![M2到M7引导线分布](docs/imem/06-guides.svg)](docs/imem/README.zh-CN.md#partition)

[![时钟路径及到达时间](docs/imem/07-clocks.svg)](docs/imem/README.zh-CN.md#clocks)

</details>

## 2 ns 双角时序与关键路径

父层 A 与 B 的起始布局和约束相同。B 在时钟树综合前增加一次设计修复，插入 12,707 个缓冲器。两版全局布线溢出均为零。B 的 SS 建立裕量改善 807.8183 ps，保持裕量恶化 98.9453 ps，仍有 2,721 个转换时间违例。

[![四种边界双角时序矩阵](docs/imem/09-slack.svg)](docs/imem/README.zh-CN.md#repair)

最差建立路径从槽 1 的操作码位 `data_o[138]` 到 `fault_o`。SS 下数据在 7,972.3926 ps 到达，输出要求约为 1,800 ps。橙色标出路径相关网络的全局布线引导范围。

[![槽1数据位138到故障输出](docs/imem/10-setup.svg)](docs/imem/README.zh-CN.md#setup)

<details>
<summary>查看修复步骤、使能信号到 ICU 寄存器的保持路径和电气违例分布</summary>

[![两次父层布线流程对照](docs/imem/08-repair.svg)](docs/imem/README.zh-CN.md#repair)

[![使能端到ICU寄存器的保持路径](docs/imem/11-hold.svg)](docs/imem/README.zh-CN.md#hold)

[![修复前后转换时间违例分布](docs/imem/12-electrical.svg)](docs/imem/README.zh-CN.md#hold)

</details>

## 修复前后的功耗代价

父层无向量功耗估算从 TT 的 18.0419 mW 增至 20.3063 mW，从 SS 的 14.5181 mW 增至 16.3095 mW。**父层报告不计八个槽内部的逻辑和 SRAM 功耗。** 单槽、平铺 IMEM 和分层父模块的覆盖范围见下图。

[![三种功耗边界](docs/imem/14-scope.svg)](docs/imem/README.zh-CN.md#power)

<details>
<summary>查看内部、开关、漏电功耗与双角增量</summary>

[![父层功耗分解与变化](docs/imem/13-power.svg)](docs/imem/README.zh-CN.md#power)

</details>

## 门级回放中的第一次跨页

VCS 使用 10 ns 测试时钟、默认单元延迟，未反标 SDF。第 2,047 行发出延迟指令，随后空等两拍，测试平台再安排一次停顿。第 2,048 行有效时，槽 6 返回正确的 144 位字。

[![跨页时钟采样波形](docs/imem/16-wave.svg)](docs/imem/README.zh-CN.md#gate)

<details>
<summary>比较旧版错误读数、五种回放结果以及尚待完成的签核步骤</summary>

[![门级回放对照](docs/imem/15-gates.svg)](docs/imem/README.zh-CN.md#gate)

[![槽6真实读数与历史故障逐位差异](docs/imem/17-bits.svg)](docs/imem/README.zh-CN.md#gate)

[![全局布线与签核边界](docs/imem/18-evidence.svg)](docs/imem/README.zh-CN.md#scope)

</details>

物理结果来自 [`579bc1b`](https://github.com/docluka77/groq-lpu-lpx/commit/579bc1b84f3b9eab2ee5a7623de2dfdc3bf8f8cc)，按 [`31257a8`](https://github.com/docluka77/groq-lpu-lpx/tree/31257a80bb4d1bd2ad085560130c272dd2a698b1) 的归档复核。下文的 [1,200 ps 缩存储全芯片实验](#验证与时序)和[真实模型数值验证](docs/model/measurements.md)各有独立的顶层和测试范围。

## 从真实权重到八芯片模型执行

[English](README.md) · [模型执行图解](docs/model/README.zh-CN.md) · [20 页 PDF](docs/model/decoder-atlas.pdf) · [可编辑图源](docs/model/architecture.drawio) · [实验数据](docs/model/measurements.md) · [复现实验](docs/model/measurements.md#reproduction) · [快速开始](#快速开始) · [开发分支](https://github.com/docluka77/groq-lpu-lpx/tree/rgsver/uvm-regression)

**一个真实模型能在 RTL 中执行到哪一步？** 这套独立设计的 SystemVerilog 系统用 144 位指令和八个 LPU 实例执行 Stories260K 的五个解码器块。主机接收最后一层的隐藏状态，完成归一化和打包，再交给独立的 RTL 词表投影测试。更大规模的 Qwen2.5 模型用于验证选定的查询投影。

[![五层解码器、主机交接与独立词表投影](docs/model/01-model.svg)](docs/model/README.zh-CN.md#boundary)

| 执行路径 | RTL 实测范围 | 主机工作 |
|---|---|---|
| [五层解码器](docs/model/README.zh-CN.md#boundary) | 单次预填覆盖 16 个位置、640 次注意力头计算和 44,160 次传输提交 | 分词、量化、编译、装载和参考对拍 |
| [词表投影](docs/model/README.zh-CN.md#head) | 两次运行输出 16,384 个整数 logits，32/32 个位置的首选词元与 FP32 一致 | 两次仿真之间完成末端 RMSNorm 和 INT8 打包 |
| [Qwen2.5-7B](docs/model/README.zh-CN.md#qwen) | 第 0 层 Q 投影的 64 个输出行，四份程序覆盖完整 K = 3,584 | 合并局部点积、逐份缩放并与 FP64 比较 |

本组图固定到 [`76c12f1`](https://github.com/docluka77/groq-lpu-lpx/tree/76c12f147dd09ace9363447ae41366991a01dcf5)。指令格式和周期数据属于本项目。[公开架构依据](#公开依据)和[物理时序](#验证与时序)分别列出。

<details>
<summary>展开编译、注意力、KV 追加、逐层对拍和 Qwen 投影</summary>

## 两级 144 位指令调度

外层程序在 **83,946 个忙周期内发射 20,343 行**指令。第 5,313 个忙周期，PC 2792 在槽 3 发射 `300070081808000000000000000000000000`，另三个槽同时负责读取、路由和写回。矩阵投影启动第二级程序，把一个权重块分给八个逻辑芯片实例。

[![外层 PC 2792 四个并行机器字与地址解码](docs/model/03-machine.svg)](docs/model/README.zh-CN.md#schedule)

<details>
<summary>展开两级程序、各层耗时、八芯片传输与第一个查询坐标</summary>

[![提示分词与两级编译产物](docs/model/02-images.svg)](docs/model/README.zh-CN.md#schedule)

[![按实际忙周期统计的五层执行时间](docs/model/04-time.svg)](docs/model/README.zh-CN.md#schedule)

[![八颗芯片的 K 维切分与内层发射](docs/model/05-kernel.svg)](docs/model/README.zh-CN.md#kernel)

[![Q 的首个坐标如何完成整数归约和缩放](docs/model/06-projection.svg)](docs/model/README.zh-CN.md#kernel)

</details>

## 八个查询头与四组 KV

在位置 15，第一个查询向量的前两个坐标从 `(−854, 3280)` 旋转为 `(−1484, −3047)`。第 0 和第 1 个查询头随后读取相同的键和值，注意力峰值却分别落在**位置 7 和 13**。

[![八个查询头的因果注意力矩阵](docs/model/09-attention.svg)](docs/model/README.zh-CN.md#attention)

<details>
<summary>展开 RoPE、KV 分组、分数缩放和上下文第 0 通道的 16 项贡献</summary>

[![RoPE 四种角频率的旋转前后](docs/model/07-rope.svg)](docs/model/README.zh-CN.md#rope)

[![八个查询头与四组 KV 的对应关系](docs/model/08-groups.svg)](docs/model/README.zh-CN.md#attention)

[![16 个位置的点积、指数索引和归一化](docs/model/10-softmax.svg)](docs/model/README.zh-CN.md#attention)

[![八个上下文坐标及第一个坐标的加权和](docs/model/11-context.svg)](docs/model/README.zh-CN.md#attention)

[![四路 SECDED 存储与 KV 实值](docs/model/12-cache.svg)](docs/model/README.zh-CN.md#cache)

</details>

分段运行保留了前 15 个位置的缓存。追加阶段共读缓存 640 次，其中 600 次访问历史位置。为了计算一个新位置，固定尺寸的矩阵内核仍需重新启动 115 个分块，实测追加成本为 **63,570 个忙周期**。

[![完整预填和保留缓存追加的忙周期对比](docs/model/13-append.svg)](docs/model/README.zh-CN.md#cache)

## SwiGLU 与逐层数值对拍

172 维前馈计算由 11 组 16 通道指令完成，最后一组启用 12 条通道。Down 投影先合并三个 K 分段，再统一缩放并加回残差。第 0 个坐标的三段实测部分和相加得到 4,310，缩放后为 260，加回 −26 得到 **234**。

<details>
<summary>展开 SwiGLU 的两次舍入和 Down 投影的三段部分和</summary>

[![SwiGLU 的 172 个通道与两次整数舍入](docs/model/14-swiglu.svg)](docs/model/README.zh-CN.md#ffn)

[![Down 三段内积与残差相加](docs/model/15-down.svg)](docs/model/README.zh-CN.md#ffn)

</details>

三次运行每次均有 **124,864 个整数观测值**与整数参考一致。完整预填和分段运行共用同一份提示。与独立 FP32 模型比较，提示 A、B 的最终残差余弦相似度分别为 0.9995822 和 0.9994906。

[![五层十二个阶段的 FP32 误差和整数对拍](docs/model/16-layers.svg)](docs/model/README.zh-CN.md#checks)

词表投影使用第 4 层实际读回的数据，经过主机归一化和打包。第一段输入以“Lily.”结尾，RTL 选出的下一个词元是 **338，即“She”**。第二段以“look”结尾，RTL 选出 **299，即“ing”**。两次测试都验证固定输入各位置的单步预测。

[![词表投影的 512 个 logits 与首选词元](docs/model/17-vocabulary.svg)](docs/model/README.zh-CN.md#head)

## Qwen2.5 的八芯片投影实测

四份程序覆盖 Qwen2.5-7B 选定查询权重的完整输入宽度，合计 **2,892 个执行周期**，不含装载和主机归约。47.11 dB 的 SQNR 对应原始词嵌入行得到的 256 个投影值。

<details>
<summary>展开六个模型的覆盖范围与 Qwen2.5-7B 首组三字节读回</summary>

[![六个真实模型的查询投影验证范围](docs/model/18-models.svg)](docs/model/README.zh-CN.md#qwen)

[![Qwen2.5-7B 的三个字节平面与分片读回](docs/model/19-qwen.svg)](docs/model/README.zh-CN.md#qwen)

</details>

[![Qwen2.5-7B 四份程序分别缩放后求和](docs/model/20-overlays.svg)](docs/model/README.zh-CN.md#qwen)

[机器字与周期记录](docs/model/trace.md) · [逐层指标与实验条件](docs/model/measurements.md) · [模型执行详解](docs/model/README.zh-CN.md)

</details>

## 八切片架构与流程序

[架构与执行图解](docs/streaming/README.zh-CN.md) · [18 页 PDF](docs/streaming/stream-program.pdf) · [可编辑图源](docs/streaming/architecture.drawio) · [全部 273 拍](docs/streaming/trace.md)

**一列有符号点积如何从本地 SRAM 抵达另一颗芯片？** 这套独立实现的 SystemVerilog 系统沿八个空间位置执行编译器生成的程序。跟随 VCS 记录的一份 128 位数据，可以从第 19 拍的本地读请求一直追到第 45 拍的对端读回。

[![八切片次序与双向流网络](docs/streaming/01-spatial.svg)](docs/streaming/README.zh-CN.md#spatial)

这里的 **144 位指令集**与时序都属于本项目。[此前六个集群用例](docs/streaming/measurements.md)固定到 [`8566f04`](https://github.com/docluka77/groq-lpu-lpx/tree/8566f0448f83d63ff3b850439c67c897e73e0e3b)。[物理实现与模型图册](docs/atlas/README.zh-CN.md)另行记录注意力计算、历史回归和尚未闭合的 1,200 ps 时序目标。

<details>
<summary>沿西向通道追踪三个字节平面、片间传输和门级功耗</summary>

## 从机器码算到有符号整数

西侧 MXM 在 PC 4 发射 `400004001003000000000000000000000017`。这条指令从东向通道 2 取数，把各列的低字节送回西向通道 1。末尾四个十六进制数字是轨迹标签 `0x0017`，即十进制 23。

[![按位解码六个 144 位指令字](docs/streaming/03-decode.svg)](docs/streaming/README.zh-CN.md#schedule)

<details>
<summary>展开编译调度、八路 PC、双权重银行和 16×16 矩阵实值</summary>

[![从静态调度到 64 份指令镜像](docs/streaming/02-compiler.svg)](docs/streaming/README.zh-CN.md#schedule)

[![八路 PC 在 273 拍内的有效发射](docs/streaming/04-issue.svg)](docs/streaming/README.zh-CN.md#schedule)

[![双权重银行和乘积寄存器](docs/streaming/05-banks.svg)](docs/streaming/README.zh-CN.md#matrix)

[![16×16 权重、激活和第一列乘积](docs/streaming/06-matrix.svg)](docs/streaming/README.zh-CN.md#matrix)

</details>

第一列有 16 对有符号字节。第 1 行的乘法是 −20 × 33 = −660，乘积寄存器保存 `0xFD6C`。四层加法归约后，第 0 列得到 **−619**，在 32 位累加器中写作 `0xFFFFFD95`。

[![有符号归约树与累加器二进制值](docs/streaming/07-reduction.svg)](docs/streaming/README.zh-CN.md#matrix)

VXM 从快照中依次取出第 0 通道的 `95`、`FD`、`FF`，三个字节平面已经保留符号。换到 SwiGLU 用例，同一单元的字节端口输出 **−128** 时，宽端口仍保留 **−222**。

<details>
<summary>展开十六条通道的字节选择、舍入到偶数和 SwiGLU 计算</summary>

[![VXM 快照与连续三个字节平面](docs/streaming/08-vector.svg)](docs/streaming/README.zh-CN.md#vector)

[![六个恰好位于中点的量化样本](docs/streaming/17-rounding.svg)](docs/streaming/README.zh-CN.md#vector)

[![SwiGLU 十六条通道的定点运算](docs/streaming/18-swiglu.svg)](docs/streaming/README.zh-CN.md#vector)

</details>

## 从本地 W3 到对端 W15

第 30 拍，NIM 在 W3 看到第一个字节平面。第 45 拍，芯片 1 在 W15 读回相同的 128 位。该程序让八个源端同时发送。另一次故障注入运行利用空闲发送槽恢复了 64 个错误帧。

[![从本地读请求到对端读回的逐拍依赖](docs/streaming/14-flight.svg)](docs/streaming/README.zh-CN.md#fabric)

<details>
<summary>展开双向流逐跳轨迹、八芯片路由、162 位链路帧和 CRC 恢复</summary>

[![双向流的每个寄存跳点](docs/streaming/09-fabric.svg)](docs/streaming/README.zh-CN.md#fabric)

[![八芯片路由矩阵与首批载荷](docs/streaming/10-cluster.svg)](docs/streaming/README.zh-CN.md#fabric)

[![162 位链路帧、CRC 与扰码](docs/streaming/11-frame.svg)](docs/streaming/README.zh-CN.md#link)

[![单比特翻转、否认应答和重传](docs/streaming/12-recovery.svg)](docs/streaming/README.zh-CN.md#link)

</details>

首个输出对应的四个有符号分片相加得到 **−619 + 875 − 7,990 + 14,360 = 6,626**。RTL 负责分片计算和跨芯片读回，主机负责按字节重建并求和。四次运行每次各有 1,280 个整数与 PyTorch 逐项一致。

[![主机重建首个 QKV 输出](docs/streaming/13-reconstruct.svg)](docs/streaming/README.zh-CN.md#result)

## 同一工作负载的周期与能耗

三份调度使用相同的 Stories260K 投影输入。在双 MXM 配置下，字节平面的发射间隔从两拍缩至一拍，配合 920 次双银行操作，程序从 **366 拍缩至 273 拍**。计入突发间隙后，八芯片集群平均每拍读回 **3.516 个 128 位字**。

[![同一工作负载的三份调度](docs/streaming/15-throughput.svg)](docs/streaming/README.zh-CN.md#rate)

更短的程序让芯片 0 西侧 MXM 的平均功耗估算从 **4.398 mW 升至 5.703 mW**，整段能量估算却从 **16.096 nJ 降至 15.569 nJ**。图中采用实测开关活动、预测型 ASAP7 标准单元模型和 10 ns 测试台周期，未计入布线及芯片其余模块。

[![西侧 MXM 与 VXM 的平均功耗和整段能量](docs/streaming/16-energy.svg)](docs/streaming/README.zh-CN.md#power)

[功耗分项与回放检查](docs/streaming/measurements.md#gate) · [逐周期记录](docs/streaming/trace.md) · [物理图册 PDF](docs/atlas/streaming-atlas.pdf) · [物理图源](docs/atlas/architecture.drawio)

</details>

## 物理实现与模型实验归档

[![单 Superlane 缩存配置的全局布线引导密度和双角时序](docs/atlas/01-routing.png)](docs/atlas/README.zh-CN.md#route)

*图 1　OpenROAD 全局布线引导密度。暖色表示更多引导矩形覆盖同一网格。图中为预测型 ASAP7 上的单 Superlane、缩小存储配置，核心时钟目标 1,200 ps，双角建立时间仍有违例。*

| 研究问题 | 可核对的结果 | 实验范围 |
|---|---|---|
| 模型在什么硬件上运行 | [Stories260K 五个解码器块](#拆解一个注意力头)，核对 374,592 个整数值 | 八个 LPU 组成的原生集群，三次运行 |
| 仿真覆盖了什么 | [48 套回归](docs/atlas/suites.csv)，137 个正常用例通过，23 个指定故障被检出 | 多个测试平台的 VCS 归档 |
| 哪些路径限制时钟 | [九轮全局布线](#验证与时序)，保留版有 1 个转换时间违例 | 单独的芯片顶层，缩小存储 |

> **版本说明**　`main` 用于展示项目，并保留[早期源码](https://github.com/docluka77/groq-lpu-lpx/tree/f3cd4d52701f6dcc04840ee2d8d9a406255a0d89)。本归档的命令和硬件链接固定到开发提交 [`dcb5a37`](https://github.com/docluka77/groq-lpu-lpx/tree/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916)。模型集群与物理实验使用两个不同的顶层。

## 跟踪一个操作数

每条 Superlane 有八个功能切片，向东和向西各有 16 条 128 位流。数据每拍前进一站，切片可以沿途读取。假设权重已经驻留，所需的流通道空闲，西侧 SRAM 在第 0 拍发起读，数据在第 4 拍到达西侧矩阵单元。计算两拍后，结果向西走一跳，第 7 拍可供向量单元使用。

[![西侧存储第 0 拍发起读，矩阵单元第 4 拍接收，向量单元第 7 拍消费](docs/atlas/02-superlane.svg)](docs/atlas/README.zh-CN.md#stream)

*图 2　按[编译器延迟表](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/compiler/groq_deterministic_compiler.py)推导的无冲突调度。例子停在 VXM 输入端，下一次结果何时可用还取决于 VXM 的流水线配置。*

[芯片结构图](docs/ARCHITECTURE.md#one-chip) · [流网络](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/rtl/groq_stream_fabric.sv) · [指令控制](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/rtl/groq_icu_slice.sv) · [INT8 矩阵流水线](docs/ARCHITECTURE.md#matrix-slice) · [芯片接口](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/rtl/groq_lpu_chip_top.sv)

## 快速开始

在新的 Linux 目录中使用 Python 3 和 NumPy。这个例子直接调用项目编译器，无需权重、PDK 或商业 EDA。

```bash
git clone --branch rgsver/uvm-regression https://github.com/docluka77/groq-lpu-lpx.git
cd groq-lpu-lpx
git switch --detach dcb5a3799f81e9ad3220cc0bab0c62c3d5933916
python3 -B - <<'PY'
from compiler.groq_deterministic_compiler import GroqVliwInstr, StreamReservationTable

arrival = StreamReservationTable.compute_arrival_cycle
mxm = arrival(0, 1, 4)
vxm = arrival(mxm, 4, 3)
word = "300070081808000000000000000000000000"
op = GroqVliwInstr.unpack144(int(word, 16))
assert op.to_hex36() == word
assert (mxm, vxm) == (4, 7)
print(mxm, vxm)
print(op.target_slice, op.vxm_op, op.prec_mode, op.src_stream_a, op.dst_stream)
PY
```

第一行输出 `4 7`，对应两次到达的拍号。第二行输出 `3 7 8 3 4`，依次表示 VXM 槽 3、EXP 操作码 7、Q12 精度编码 8、源流 3 和目标流 4。

<details>
<summary>运行 22 项参考模型测试及双 CDC 配置检查</summary>

在上述检出目录执行。测试可能会重新生成 `arch_model/vectors/` 中的文件。

```bash
python3 -B -m unittest discover -s arch_model -p 'test_*.py' -v
```

若环境中已配置 Verilator，可在 Bash 中运行以下命令。两个配置均使用 Verilator 5.054 检查过。

```bash
set -euo pipefail
mapfile -t rtl < <(grep -E '^(rtl|sram_ip)/.*\.sv$' uvm_tb/vcs/chip_commercial/sources.f)
for cdc in 0 1; do
  verilator --lint-only -Wall -Irtl -Isram_ip "-GP_ENABLE_AXIS_CDC=1'b$cdc" \
    --top-module groq_lpu_chip_top "${rtl[@]}"
done
```

[商业工具环境](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/WSL_RECOVERY.md) · [完整 VCS 回归流程](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/REGRESSION_4AB2E8C.md#rebuild-from-frozen-inputs) · [合并版回归输入](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/DOT_DMA_INTEGRATION.md#complete-regression-and-numerical-checks) · [Formality 和物理实现](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/DOT_DMA_INTEGRATION.md#replay-the-checks)

</details>

## 拆解一个注意力头

[原生编译器](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/compiler/groq_native_layer.py)把每行指令分成八个 144 位槽。在 PC 812，读存储、流转发、向量指数运算和写目标描述共同处理一行因果注意力。下图的 VXM 指令位于稀疏镜像地址 `0x01963`。

[![第 812 行的八个槽、144 位字段宽度和 Q12 EXP 指令解码](docs/atlas/03-instruction.svg)](docs/atlas/README.zh-CN.md#word)

*图 3　从 20,343 行 [Stories260K 程序](docs/atlas/README.zh-CN.md#word)中取出一条指令。可下载 [PC 807–814 的 46 条稀疏写记录](docs/atlas/issue.csv)，逐位核对。*

第 0 层、第 0 个头中，位置 3 从零开始计数，只能访问前四个键。VCS 记录的四个整数因子相加得到分母 **10,369 + 2,387 + 7,127 + 65,536 = 85,419**，其余十二项被掩蔽。三次运行的 1,920 条注意力记录均通过分母和因果掩码检查。

[![第 0 层因果注意力实测权重和第 3 个查询位置的四个整数因子](docs/atlas/06-attention.svg)](docs/atlas/README.zh-CN.md#weights)

*图 4　每个色块表示该位置的因子除以本行分母。图中数据来自种子 9710 的[整数因子表](docs/atlas/factors.csv)。*

<details>
<summary>展开逐拍调度、八个 LPU 的计算路径与三次实测</summary>

[![两个等待指令隔开 QK、EXP 和 VMUL](docs/atlas/05-cycles.svg)](docs/atlas/README.zh-CN.md#issue)

PC 811 的等待指令占两拍，PC 813 的等待指令占三拍。[相对时序推导](docs/atlas/README.zh-CN.md#issue)假设期间没有额外停顿。

[![外层指令、八个 LPU 的矩阵计算和因果注意力路径](docs/atlas/04-native.svg)](docs/atlas/README.zh-CN.md#native)

| 种子 | 输入 | 发射行数 | 矩阵分块 | 忙周期 |
|---|---|---:|---:|---:|
| 9710 | 文本 A，完整 16 个位置 | 20,343 | 115 | 83,946 |
| 9711 | 文本 A，15 个位置后追加 1 个 | 20,606 | 230 | 145,856 |
| 9712 | 文本 B，完整 16 个位置 | 20,343 | 115 | 83,946 |

保留 KV 后追加一个位置，得到的 1,856 行记录与文本 A 一次执行完全相同。145,856 拍涵盖前缀和追加两次调用。测试在解码器残差输出处结束，不能由此推算完整自回归生成速度。

[原生执行路径](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/NATIVE_Q12.md) · [轨迹摘要](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/native_layer_measured.json) · [独立参考模型](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/STORIES_FULL_VLIW.md) · [测试平台](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/uvm_tb/vcs/native_layer/tb.sv)

</details>

## 算术与数据搬移

[DOT 引擎](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/rtl/groq_mxfp8_nvfp4_dot_engine.sv)使用 14 个进位保留压缩器归约 16 路有符号项。将已知的块屏蔽条件移到归约末端后，依然保持**两拍延迟，每拍可接收一个新操作**。打包 NVFP4 路径在可选的 E4M3 尺度乘法之前屏蔽子通道总和。

[![16 路有符号项经过六层进位保留压缩后按块屏蔽](docs/atlas/07-dot.svg)](docs/atlas/README.zh-CN.md#dot)

*图 5　29 位归约树保留完整的有符号和，独立的零值计数器仍然统计被跳过的通道。*

<details>
<summary>展开 DMA 广播保护逻辑和等价证明范围</summary>

[![校验否决与两侧银行冲突共同控制 DMA 广播写](docs/atlas/08-dma.svg)](docs/atlas/README.zh-CN.md#dma)

[异步桥](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/rtl/groq_axis_dma_bridge.sv)将 16 个逐字节校验位随数据写入 FIFO。[DMA](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/rtl/groq_pcie_c2c_dma.sv)在判断两侧银行冲突的同时检查校验位。有效负载的校验出错时，东西两侧都禁止广播写入。8 行 FIFO 共增加 128 个存储位。

[![DOT、DMA、跨域桥和原生集群 LPU 的等价验证范围](docs/atlas/09-evidence.svg)](docs/atlas/README.zh-CN.md#proof)

在示例库上，DC/Formality 直接证明 DOT 全部 269 点。ASAP7 网表的独立 ABC 检查覆盖 164 个次态位和 105 个输出位，同一网表的 Formality 验证仍有 34 点未决。[原生集群的 LPU](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/NATIVE_BANKS.md#incremental-result)有独立的证明边界。

</details>

## 验证与时序

[逐例回归快照](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/uvm_tb/vcs/snapshot_dot_dma.json)中，160 个用例的结果都符合预期。另有两项严格检查尚未通过。工具诊断触发了零警告检查，历史 FP32 统计中有 345/420 项与本次重算不同，最大绝对差为 3.8147 × 10⁻⁶。两套当前实现的重算统计彼此一致。[回归审计记录](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/regression_dot_dma.json)

[![九轮全芯片全局布线的建立、保持和转换时间结果](docs/atlas/11-slack.svg)](docs/atlas/README.zh-CN.md#trials)

*图 6　在满足双角保持时间的版本中，两网修复版 `polishA` 的转换时间违例最少。定向缩短四条 DOT 输入链后，建立裕量略有改善，但转换时间违例从 1 个增至 11 个。*

| 保留版本 | 最差建立裕量 | 最差保持裕量 | 非正建立裕量端点 |
|---|---:|---:|---:|
| TT · 0.70 V · 25 °C | −1,137.3966 ps | +24.6836 ps | 43,945 |
| SS · 0.63 V · 100 °C | −2,224.2964 ps | +31.2221 ps | 60,868 |

SS 最差路径从 DOT 权重位 86 发出，经过最后一个输入延迟缓冲器后，到寄存器还需 **3,265.55 ps**。从端点数量看，**26,723** 个 SS 端点的最差路径由 DMA 重叠控制寄存器启动。前者揭示了最慢的计算路径，后者说明控制信号影响的范围。

<details>
<summary>展开分金属层布线图和实测路径分段</summary>

[![同一色标下 M2 至 M9 各组全局布线引导密度](docs/atlas/10-metals.png)](docs/atlas/README.zh-CN.md#layers)

[![四条路径的分段延迟，以及按启动寄存器归类的端点数量](docs/atlas/12-paths.svg)](docs/atlas/README.zh-CN.md#paths)

[各层统计](docs/atlas/guides.csv) · [引脚间延迟](docs/atlas/intervals.csv) · [九轮原始数值](docs/atlas/routes.csv) · [分析工具](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/synth/dc_fm_openroad/chip_routed_launches.py)

</details>

保留版使用传播时钟和全局布线估算寄生，TT 无向量功耗估计为 299.530 mW。详细布线、寄生提取后的时序、生产 DRC 和全芯片 RTL 到门级等价验证仍待完成。[实现与复现报告](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/DOT_DMA_INTEGRATION.md) · [实测 JSON](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/synth/dc_fm_openroad/ppa_measured.json)

## 继续阅读

- **软件**　[汇编器](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/compiler/groq_assembler.py) · [模型编译器](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/compiler/groq_model_compiler.py) · [GBIN](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/sw/groq_gbin.py) · [驱动](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/sw/groq_driver.py) · [服务](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/sw/groq_server.py)
- **硬件**　[存储与 ECC](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/sram_ip/README.md) · [集群存储](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/NATIVE_BANKS.md) · [采样器](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/SAMPLER_PIPELINE.md) · [互连与重传](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/pcs_and_switch_review.md)
- **模型**　[算子测试](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/LLM_OPERATOR_BENCHMARKS.md) · [Qwen 和 32K 上下文实验](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/COMMERCIAL_32K_7B_CHIP_EVAL.md)。后者分别记录了 RTL 工作负载和 GPU 模型评测。
- **历次设计**　[原版五页图册](docs/figures/architecture.pdf) · [历史全局布线 e5565ee](docs/ARCHITECTURE.md#timing) · [文档目录](docs/README.md) · [商业化差距审计](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/COMMERCIAL_READINESS_AUDIT.md)

### 公开依据

[Abts 等，ISCA 2020](https://doi.org/10.1109/ISCA45697.2020.00023) 介绍功能切片，[ISCA 2022](https://doi.org/10.1145/3470496.3527405) 讨论软件调度的片间通信。[NVIDIA 的 Groq 3 LPX 介绍](https://developer.nvidia.com/blog/inside-nvidia-groq-3-lpx-the-low-latency-inference-accelerator-for-the-nvidia-vera-rubin-platform/)提供机架层面的背景。本项目自行设计八切片布局、144 位编码、Q12 扩展和 RTL，尚未验证厂商二进制兼容性。

项目独立开发，与 Groq 或 NVIDIA 无隶属关系。仓库代码采用 [MIT 许可证](LICENSE)，第三方材料遵循其各自授权。

## 引用 RTL 与编译器

请使用[本项目引用信息](CITATION.cff)，并注明提交号、工作负载和所用的检查点或合成输入生成器。架构论文、模型及 ASAP7 单元的来源见[第三方声明](THIRD_PARTY_NOTICES.md)。
