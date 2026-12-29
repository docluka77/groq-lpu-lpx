# 从 144 位机器字到另一颗芯片

[English](README.md) · [项目主页](../../README.zh-CN.md) · [18 页 PDF](stream-program.pdf) · [八页可编辑图源](architecture.drawio) · [逐周期记录](trace.md) · [运行与功耗数据](measurements.md)

用首个 QKV 投影输出追踪这套独立设计的处理器。主例固定在 [`8566f04`](https://github.com/docluka77/groq-lpu-lpx/tree/8566f0448f83d63ff3b850439c67c897e73e0e3b) 的[种子 9103](https://github.com/docluka77/groq-lpu-lpx/blob/8566f0448f83d63ff3b850439c67c897e73e0e3b/uvm_tb/vcs/prog_cluster/tests.tsv)。144 位编码、操作码和周期数据均来自本项目。关于真实产品公开披露的架构，请参阅[公开依据](../../README.zh-CN.md#公开依据)。

<a name="spatial"></a>
## 1. 空间位置与依赖次序

[![八切片次序与双向流网络](01-spatial.svg)](01-spatial.svg)

上排沿 RTL 中的切片顺序排列，下排沿一份数据的依赖次序排列。八个位置从各自的指令存储器取指。即使 SXM 或 ICU 没有发射数据操作，令牌仍能经过该位置。本程序中这两个位置各自只有两个有效字，分别是起始延时和末尾停机。

[切片编号](https://github.com/docluka77/groq-lpu-lpx/blob/8566f0448f83d63ff3b850439c67c897e73e0e3b/rtl/groq_pkg.sv) · [顶层连接](https://github.com/docluka77/groq-lpu-lpx/blob/8566f0448f83d63ff3b850439c67c897e73e0e3b/rtl/groq_lpu_top.sv) · [逐跳寄存器](https://github.com/docluka77/groq-lpu-lpx/blob/8566f0448f83d63ff3b850439c67c897e73e0e3b/rtl/groq_stream_fabric.sv)

<a name="schedule"></a>
## 2. 从调度表到机器字

[![从静态调度到 64 份指令镜像](02-compiler.svg)](02-compiler.svg)

[工作负载生成器](https://github.com/docluka77/groq-lpu-lpx/blob/8566f0448f83d63ff3b850439c67c897e73e0e3b/uvm_tb/vcs/prog_cluster/prepare.py)把同一份 4×64 量化激活分别乘以 Stories260K 第 0 层的三组权重，覆盖 QKV 的 128 行、输出投影的 64 行，以及 gate/up 拼接矩阵的前 128 行。复用输入便于比较调度。这三次投影彼此独立，尚未串成自回归推理。

[编译器](https://github.com/docluka77/groq-lpu-lpx/blob/8566f0448f83d63ff3b850439c67c897e73e0e3b/compiler/groq_model_compiler.py)先检查流是否及时到达、目的芯片是否冲突、SRAM 银行能否同时访问。展开后的 17,472 个时空槽位中有 6,408 个非空项。编码循环和延时指令后，[汇编器](https://github.com/docluka77/groq-lpu-lpx/blob/8566f0448f83d63ff3b850439c67c897e73e0e3b/compiler/groq_assembler.py)对 6,592 个压缩机器字逐一往返比较。64 份程序中最深的一份占 215 个字。西侧 MXM 的 PC 2 重复发射时，权重行指针从 0 递增至 15，因此循环中的轨迹标签可能与实际周期不同。

[![按位解码六个 144 位指令字](03-decode.svg)](03-decode.svg)

第 30 拍的 NIM 指令中，`src_stream_a = 10011₂`，高位选择西向，低四位选择通道 3。片间目的芯片写在 `imm16`。本地流目的方向有独立的方向位。图中的第 42 和 43 拍来自芯片 1。[记录表](trace.md#words)提供可直接复制的六个 36 位十六进制字。

[![八路 PC 在 273 拍内的有效发射](04-issue.svg)](04-issue.svg)

彩色标记表示该拍指令有效，包含控制字。芯片 0 共观察到 **884** 次有效发射。两个被观测芯片上的每个有效 PC 都从装载镜像中选出完全相同的 144 位。[完整 273 拍记录](trace.md#cycles)同时标出发射空隙。

<a name="matrix"></a>
## 3. 双银行与矩阵归约

[![双权重银行和乘积寄存器](05-banks.svg)](05-banks.svg)

这次采用[纯 INT8 配置](https://github.com/docluka77/groq-lpu-lpx/blob/8566f0448f83d63ff3b850439c67c897e73e0e3b/rtl/groq_mxm_slice.sv)。东西两个引擎分别保存两组 16 行权重。西侧在第 23 拍使用 B0，随后第 24 拍开始写 B1。第 71 拍切换，第 73 拍从 B1 执行。矩阵流水线可以每拍接收一次操作，但本程序前四次西侧执行相隔六拍。字节平面发射间隔与矩阵操作间隔需要分别阅读。

[![16×16 权重、激活和第一列乘积](06-matrix.svg)](06-matrix.svg)

激活来自西侧存储银行 1 的第 0 行，权重来自银行 0 的第 0 至 15 行。热图在每个格子内标出有符号字节。顺着一列向下看即可找到一个输出对应的权重。第 9 行贡献 `23 × (−121) = −2,783`，第 14 行贡献 `(−52) × (−63) = 3,276`。

[![有符号归约树与累加器二进制值](07-reduction.svg)](07-reduction.svg)

第 24 拍，乘积寄存器保存 16 个有符号 16 位数。先做符号扩展，再进行四层 20 位加法。图中间各层按 RTL 次序复算，树根与采样的增量核对。此前的清零操作使旧累加值为零。第 25 拍得到 `0xFFFFFD95`。若只读取低字节，按 INT8 解释会得到 −107，无法还原 −619。

<a name="vector"></a>
## 4. 向量通道的三种运算

[![VXM 快照与连续三个字节平面](08-vector.svg)](08-vector.svg)

[向量单元](https://github.com/docluka77/groq-lpu-lpx/blob/8566f0448f83d63ff3b850439c67c897e73e0e3b/rtl/groq_vxm_slice.sv)接收选中的 512 位快照。操作码 9 在 ACC_BYTE 模式下从各累加器中选择一个字节。第一次请求还要求 W1 有效，随后只读快照便可复用该值。立即数第 10、9、8 位依次控制只读快照、东西选择和累加器使能。本例由第 6 至 5 位选择字节。第 29 拍切到东侧引擎。

[![六个恰好位于中点的量化样本](17-rounding.svg)](17-rounding.svg)

精度码为 3 时，同一操作码执行缩放和舍入。9105 与 9106 中共有 13 条这样的指令，208 个通道值中恰好有 6 个位于中点。−272 算术右移五位得到 −9，余数为 16。商为奇数，向上修正为 −8。字节输出随后限制在 INT8 范围内，累加器通路保留量化前输入。

[![SwiGLU 十六条通道的定点运算](18-swiglu.svg)](18-swiglu.svg)

9105 第 77 拍，第 6 通道输入 126 和 −128。对幅值 m，SiLU 校正项取 `m / (1 + exp(m/64))` 的最近整数。126 减去 15 得到 111，乘以 −128 再算术右移六位得到 −222。第 78 拍的字节输出为 `0x80`，宽端口输出为 `0xFFFFFF22`。

<a name="fabric"></a>
## 5. 两个方向与一次片间传输

[![双向流的每个寄存跳点](09-fabric.svg)](09-fabric.svg)

源编号 0 至 15 表示东向通道，16 至 31 表示西向通道。第 t 拍注入的数据在下一拍出现在相邻位置。第 26 拍 W1 抵达 S3，第 27 拍从 S3 注入新的 W3。两者携带相同的第一个字节平面。第 30 拍 NIM 指令明确读取 W3。

[![八芯片路由矩阵与首批载荷](10-cluster.svg)](10-cluster.svg)

[集群](https://github.com/docluka77/groq-lpu-lpx/blob/8566f0448f83d63ff3b850439c67c897e73e0e3b/rtl/groq_dragonfly_8chip_cluster.sv)为每个目的端选择有效发送者。本程序将 c 映射到 (c + 1) mod 8。这个环形排列描述交换网络上的通信关系，不能用来推断物理拓扑。测试台模拟了 PCS 帧与时间戳旁带，未测量实际串行物理链路带宽。

[![从本地读请求到对端读回的逐拍依赖](14-flight.svg)](14-flight.svg)

周期从执行使能后的 t0 开始，在**时钟上升沿状态更新前**采样。第 30 拍发射 SEND，第 31 拍看到帧，第 34 拍[去偏斜逻辑](https://github.com/docluka77/groq-lpu-lpx/blob/8566f0448f83d63ff3b850439c67c897e73e0e3b/rtl/groq_nim_realsync.sv)释放数据。第 42 拍 E0 到达 S7。第 43 拍写银行 1 第 1 行，同时读银行 0 第 0 行。第 45 拍，监测器在 S6 的 W15 观察到后者。这里仅借用东侧 MXM 所在位置观察流，无需再做一次乘法。

<a name="link"></a>
## 6. 帧校验与重传

[![162 位链路帧、CRC 与扰码](11-frame.svg)](11-frame.svg)

[PCS](https://github.com/docluka77/groq-lpu-lpx/blob/8566f0448f83d63ff3b850439c67c897e73e0e3b/rtl/groq_c2c_serdes_pcs.sv)按通道顺序取 16 个原始数据字节，再取元数据低、高字节。使用初值 `FFFF` 和多项式 `1021`，在首个载荷后附加 `40 10` 得到校验值 `FB02`。时间戳通过旁带传递。图中扰码掩码由原始载荷与线上载荷异或还原。

[![单比特翻转、否认应答和重传](12-recovery.svg)](12-recovery.svg)

9102 在 II=2 的调度里注入故障。第 168 拍线上最后一个字节从 `6B` 变成 `6A`，接收端拒收。第 169 拍重传成功，第 171 拍去偏斜后释放，第 182 拍按原计划读回。八个注入时刻之后都有空闲槽，不能把这组时延推广到持续满载的链路。

<a name="result"></a>
## 7. RTL 与主机的计算分工

[![主机重建首个 QKV 输出](13-reconstruct.svg)](13-reconstruct.svg)

16 项 INT8 点积一定能放入有符号 24 位整数。主机先按通道拼接三个字节、扩展符号，再把沿 K 维划分的四个分片相加。首个输出为 `−619 + 875 − 7990 + 14360 = 6626`。[仓库检查器](https://github.com/docluka77/groq-lpu-lpx/blob/8566f0448f83d63ff3b850439c67c897e73e0e3b/uvm_tb/vcs/prog_cluster/check.py)和直接从端口记录重建的结果，都与每次运行的 1,280 个 PyTorch int64 参考值一致。四次检查复用相同输入，改变调度或故障条件。

<a name="rate"></a>
## 8. 周期和吞吐率

[![同一工作负载的三份调度](15-throughput.svg)](15-throughput.svg)

II=1 的程序有五段突发，每段连续读回 24 拍，每个有效周期贡献八个 128 位字。包括启动和间隙在内，平均每拍读回 `960 / 273 = 3.516` 个字。双 MXM 的 II=2 调度需要 366 拍。两份调度在银行复用和重叠方式上也有差异，节省的 93 拍是整体调度收益，不能换算成已实现的时钟或生成速度。

<a name="power"></a>
## 9. 相同工作量下的能量

[![西侧 MXM 与 VXM 的平均功耗和整段能量](16-energy.svg)](16-energy.svg)

两个独立网表分别回放芯片 0 对应模块的输入，每拍 10 ns。双 MXM 的较短调度提高了西侧 MXM 的平均功耗，但持续时间缩短，整段能量下降。[功耗分项](measurements.md#gate)列出内部、开关、漏电功耗和验证边界。此前的[全局布线 299.530 mW 无向量估算](../atlas/README.zh-CN.md#route)采用不同顶层和方法。两组数据都没有经过硅片实测。

[实验记录](measurements.md) · [查询逐周期表](trace.md) · [回到项目](../../README.zh-CN.md)
