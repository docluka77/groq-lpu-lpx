# 从一条 144 位指令到双角布线实测

[中文主页](../../README.zh-CN.md) · [English](README.md) · [图册 PDF](streaming-atlas.pdf) · [可编辑架构图](architecture.drawio) · [早期架构图解](../ARCHITECTURE.md)

图 1、2 与图 7–12 讨论单芯片、相关模块或验证边界。图 3–6 展示独立的 Stories260K 原生集群。图 9 分开列出两组证明。代码链接固定到 [`dcb5a37`](https://github.com/docluka77/groq-lpu-lpx/tree/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916)，九轮全局布线数据归档于 [`4d09eae`](https://github.com/docluka77/groq-lpu-lpx/commit/4d09eae2278012e95b084b325382de2a7ce2988d)。

[1 · 布线图对应哪一版芯片？](#route)　[2 · 操作数在哪一拍到达？](#stream)　[3 · 解码 PC 812](#word)　[4 · 原生集群的执行范围](#native)　[5 · 推导两次等待](#issue)　[6 · 复算注意力分母](#weights)　[7 · 块屏蔽如何移出逐路归约](#dot)　[8 · 广播写入的原子性](#dma)　[9 · 哪些结论已经得到证明？](#proof)　[10 · 如何读分层布线图](#layers)　[11 · 为何保留两网修复版？](#trials)　[12 · 延迟主要花在哪里？](#paths)

<a name="route"></a>

## 01　布线图对应哪一版芯片？

![单 Superlane 缩存配置的全局布线引导密度和双角时序](01-routing.png)

封面取自 `polishA/route.guide`，共 993,891 条网络记录。Die 边长 518.4 µm，左下角为原点。对每个引导矩形 [x₀,x₁) × [y₀,y₁)，在该层覆盖的每个网格计一次。对 M2–M9 求和，再以 2 × 2 网格平均值着色，色标上限为 60。亮区表示引导区域重叠较多。要判断拥塞、实际线轨或 DRC，还需要其他报告。

[实测记录](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/synth/dc_fm_openroad/ppa_measured.json)中 782,012 个标准单元对应缩小配置的原始映射网表。134,104 µm² 单元面积、9,023,010 µm 线长对应布线后的保留版本。TT 的 299.530 mW 使用无向量估算。原始引导文件保留在实验归档中，SHA-256 为 `191882a2d6a0f30732b8d9fba10c763c4fca0913ffbe8acc701b28ffa7d8f99b`。

[SVG](01-routing.svg) · [PNG](01-routing.png)

<a name="stream"></a>

## 02　操作数在哪一拍到达？

![西侧存储第 0 拍发起读，矩阵单元第 4 拍接收，向量单元第 7 拍消费](02-superlane.svg)

在无阻塞路径上，到达拍等于发射拍加生产者延迟，再加切片位置之差的绝对值。位置 1 的 MEM W 在第 0 拍发起读，第 1 拍注入，经过 SXM 和 VXM，在第 4 拍到达 MXM W。结果第 6 拍向西发出，第 7 拍到达 VXM。权重已经装好，流通道必须空闲。局部注入覆盖在途值时，下游可能读到其他数据。

参见[延迟表与流预留逻辑](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/compiler/groq_deterministic_compiler.py)、[流网络 RTL](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/rtl/groq_stream_fabric.sv)和[早期八芯片用例](../ARCHITECTURE.md#eight-chip-regression)。这个调度例子与下文原生 Q12 程序采用不同的调度约定。

[SVG](02-superlane.svg) · [FigureSpec](specs/Superlane.json) · [draw.io](architecture.drawio)

<a name="word"></a>

## 03　解码 PC 812

![第 812 行的八个槽、144 位字段宽度和 Q12 EXP 指令解码](03-instruction.svg)

稀疏镜像先写槽 0，清除未用槽，然后写非零指令。PC 812 有五条写记录，实际执行四个功能操作。地址等于 8 × PC + 槽号。`0xa060` 按 4、3、4、5 位拆开，得到文件 10（分数）、层 0、位置 3 和向量 0。`0xb060` 指向文件 11 的归一化数据。两条 MEM 指令都给出了长度 4。

[编译器](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/compiler/groq_native_layer.py) · [位域打包](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/compiler/groq_deterministic_compiler.py) · [PC 807–814 写记录](issue.csv)

| 槽 | 字地址 | 144 位字（十六进制） |
|---:|---|---|
| 0 | `0x01960` | `000000000000000000000000000000000000` |
| 1 | `0x01961` | `101000000004000000a06000040000000000` |
| 2 | `0x01962` | `200100001006000000000000000000000000` |
| 3 | `0x01963` | `300070081808000000000000000000000000` |
| 7 | `0x01967` | `703000002000000000b06000040000000000` |

[SVG](03-instruction.svg)

<a name="native"></a>

## 04　原生集群的执行范围

![外层指令、八个 LPU 的矩阵计算和因果注意力路径](04-native.svg)

[原生集群](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/rtl/groq_native_cluster.sv)复用 ICU，扩展了 16 路、每路 32 位的 Q12 向量通路。八个 LPU 承担矩阵计算。五个解码器块为每个位置产生残差向量。[测试平台](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/uvm_tb/vcs/native_layer/tb.sv)每次正向运行记录 960 个阶段向量、640 行注意力和 256 个读回字。每份轨迹共 1,856 行、124,864 个观测整数。

重新汇编[完整、前缀、追加镜像](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/native_layer_measured.json)，三份字节均与归档相同。它们依次有 20,343、18,788、1,818 行，稀疏写次数分别为 104,110、96,183、9,205。15 + 1 用例在两次调用之间保留 KV，分块发射数由 115 增至 230，输出轨迹与整段执行一致。[Qwen 与长上下文](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/COMMERCIAL_32K_7B_CHIP_EVAL.md)另有独立实验，其中主机和 RTL 的参与范围不同。

[SVG](04-native.svg) · [FigureSpec](specs/Native.json) · [draw.io](architecture.drawio)

<a name="issue"></a>

## 05　推导两次等待

![两个等待指令隔开 QK、EXP 和 VMUL](05-cycles.svg)

以 PC 807 发射第一项 Q·K 为第 0 拍。第四项在 +3 发射，+6 提交。`NOP_DELAY(1)` 占 +4、+5 两拍。EXP 在 +6 发射，+7 读取分数。`NOP_DELAY(2)` 占 +7 至 +9 三拍。分母在 +9 提交，首条 VMUL 于 +10 发射。

图中的相对拍号根据编译结果和[流水线约定](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/NATIVE_Q12.md#numeric-and-storage-details)推导。轨迹记录的是观测值，不能用作这条相对时间轴的波形证据。实测忙周期包含停顿。

[SVG](05-cycles.svg)

<a name="weights"></a>

## 06　复算注意力分母

![第 0 层因果注意力实测权重和第 3 个查询位置的四个整数因子](06-attention.svg)

类型 13 记录的前四列为层、类型、查询位置和头编号，随后依次是分母、16 个有符号分数和 16 个因子。位置 3 的有效分数为 24,310,936、−44,391,149、6,756,836 和 112,230,925。第四个因子为 65,536，占总和的 76.72%。为保留小权重的层次，矩阵色标使用平方根映射，条形长度使用线性比例。

在 `main` 仓库根目录运行下方检查，读取图中的 [16 行整数因子](factors.csv)。归档审计另外核对了种子 9710–9712 的五层全部注意力头。[轨迹摘要与变异检查](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/native_layer_measured.json)

```python
import csv
with open("docs/atlas/factors.csv", newline="") as f:
    rows = list(csv.DictReader(f))
assert len(rows) == 16
for i, row in enumerate(rows):
    factors = [int(row[f"key_{j}"]) for j in range(16)]
    assert int(row["query"]) == i
    assert not any(factors[i+1:])
    assert sum(factors) == int(row["denominator"]) > 0
print(rows[3]["denominator"])  # 85419
```

[SVG](06-attention.svg)

<a name="dot"></a>

## 07　块屏蔽如何移出逐路归约

![16 路有符号项经过六层进位保留压缩后按块屏蔽](07-dot.svg)

单项有符号数宽 25 位，16 项和的范围为 −2²⁸ 至 2²⁸ − 16。29 位树用 14 个 3:2 压缩器把 16 路缩为两路，最后一次进位传播加法得到精确和。已知的块条件在结果端生效，控制含未知值时仍保留原有四态语义。打包路径先屏蔽 32 个子通道的归约结果，再按模式执行尺度乘法。

在相同的**布局前**条件下，SS 尺度到归约和的裕量由 −1,979.9602 改善至 −1,526.3184 ps，但 SS 违例端点总数仍增加了 110 个。[DOT RTL](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/rtl/groq_mxfp8_nvfp4_dot_engine.sv) · [同条件对照](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/DOT_DMA_INTEGRATION.md#full-chip-setup-before-placement)

[SVG](07-dot.svg) · [FigureSpec](specs/DOT.json) · [draw.io](architecture.drawio)

<a name="dma"></a>

## 08　广播写入的原子性

![校验否决与两侧银行冲突共同控制 DMA 广播写](08-dma.svg)

异步 FIFO 每行从 131 位增到 147 位，存下 16 个数据字节的校验位。强制翻转数据位 37 时，字节 4 的综合征为 `0x0010`。否决信号受有效负载信号约束，以维持未知输入下的授权行为。广播要求两个银行都可写，任一侧忙时两侧都禁止写。偶数个位翻转可能逃过奇偶校验。

SS 布局前西侧授权路径改善 213.4100 ps，东侧改善 131.4773 ps。两条路径在布局和全局布线后仍有违例。[跨域桥](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/rtl/groq_axis_dma_bridge.sv) · [DMA](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/rtl/groq_pcie_c2c_dma.sv) · [归纳证明](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/formal/axis_dma_bridge/axis_bridge_equiv.sv)

[SVG](08-dma.svg) · [FigureSpec](specs/DMA.json) · [draw.io](architecture.drawio)

<a name="proof"></a>

## 09　哪些结论已经得到证明？

![DOT、DMA、跨域桥和原生集群 LPU 的等价验证范围](09-evidence.svg)

[VCS 快照](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/uvm_tb/vcs/snapshot_dot_dma.json)记录了用例、种子和日志摘要。测试清单取自 `f9de6f3`，叠加的三份 RTL 由[回归记录](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/regression_dot_dma.json)中的哈希定位。[套件统计](suites.csv)分别列出 137 个正常用例和 23 个指定故障。内核不受支持的警告触发严格检查，历史 FP32 偏差仍待解释。

[ASAP7 DOT 验证](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/DOT_DMA_INTEGRATION.md#engine-level-asap7-equivalence)以 161 个物理寄存器和三处符号位复制关系核对完整次态和输出，能够检出人为改动的次态位。原生集群 [LPU 增量验证](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/native_lpu_increment.json)新增 1,620 个已证明点后超时。剩余 9,866 点中，乘积位 6,129 个，`pe_prod16` 位 3,054 个，寄存器 680 个，端口 3 个。这组点不能与外层证明相加。

[SVG](09-evidence.svg)

<a name="layers"></a>

## 10　如何读分层布线图

![同一色标下 M2 至 M9 各组全局布线引导密度](10-metals.png)

四幅图共用 960 × 960 的网格。组合视图先对各层求和，再对每个 3 × 3 的显示分区求均值，色标上限均为 18。[各层统计](guides.csv)保留了 M1 便于核对，图中和封面都排除 M1。M2 含重复覆盖共 7,034,913 个网格，除以 921,600，平均为 7.63。

独立映射的原生集群包含 944 个预测型 SRAM 宏。其中[三个矩阵存储分区](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/NATIVE_BANKS.md#matrix-sram-partitions)代表 288 个实例。加缓冲后的指令银行满足分区检查，两种 MEM 定义都未满足时序。这组局部测量不含父层布线和跨区时钟，与本图的芯片属于不同设计。

[SVG](10-metals.svg) · [PNG](10-metals.png)

<a name="trials"></a>

## 11　为何保留两网修复版？

![九轮全芯片全局布线的建立、保持和转换时间结果](11-slack.svg)

[九轮全局布线](routes.csv)使用同一个缩小顶层，核心与主机时钟分别为 1,200 ps 和 2,400 ps。初版 SS 保持裕量为 −685.0477 ps。复位树调整使 SS 恢复时间裕量从 −208.0434 变为 +344.8857 ps。增加数据延迟改善了保持时间，也侵占了建立裕量。调整时钟叶节点后，双角保持时间均已转正。

`shortA` 和 `polishA` 都从 `leafA` 出发。`focusA` 和 `polishB` 都从 `polishA` 出发，并加入同样的六个驱动缓冲器。`focusA` 将权重位 84–87 的链长从 26 级减至 14 级，相对 `polishB`，TT/SS 建立裕量改善 44.0448/39.9609 ps。差异也包含重布线影响。相对父版本，转换时间违例从 1 个增至 11 个。[重放流程](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/DOT_DMA_INTEGRATION.md#directed-placement-and-route)

[SVG](11-slack.svg)

<a name="paths"></a>

## 12　延迟主要花在哪里？

![四条路径的分段延迟，以及按启动寄存器归类的端点数量](12-paths.svg)

SS 权重输入的到达时刻为 152.6160 ps，到末级延迟缓冲器输出为 898.9365 ps，到捕获引脚为 4,164.4912 ps。后半段历时 3,265.5547 ps。以要求到达时刻 1,940.1947 ps 减去四舍五入后的到达时刻，得到 −2,224.2965 ps，报告原值为 −2,224.2964 ps。[路径分段表](intervals.csv)用数据引脚时刻作差，段长不含建立检查和时钟偏差。

每个非正裕量端点只统计报告中最差的启动点。SS 角 DMA 重叠控制和 IMEM 行命中合计覆盖 60,868 个端点中的 43,191 个。改变驱动可能暴露其他路径，不能从端点数直接推算可恢复的裕量。[分析代码](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/synth/dc_fm_openroad/chip_routed_launches.py) · [详细结果](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/DOT_DMA_INTEGRATION.md#what-limits-the-routed-chip)

[SVG](12-paths.svg)

## 引用与复核

引用这些实验时请记录仓库、提交、图号和设计配置。SVG 中的文字和曲线可编辑，图 1 与图 10 的空间密度为嵌入的栅格图。draw.io 文件含四幅结构图，FigureSpec 保存其节点与连线。原始模型权重、仿真目录、物理数据库与 PDK 未随图册发布。

[ISCA 2020](https://doi.org/10.1109/ISCA45697.2020.00023) · [ISCA 2022](https://doi.org/10.1145/3470496.3527405) · [NVIDIA Groq 3 LPX](https://developer.nvidia.com/blog/inside-nvidia-groq-3-lpx-the-low-latency-inference-accelerator-for-the-nvidia-vera-rubin-platform/) · [MIT](../../LICENSE)
