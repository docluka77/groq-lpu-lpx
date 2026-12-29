# 跟着一个词元走完八芯片解码器

[English](README.md) · [中文主页](../../README.zh-CN.md) · [20 页 PDF](decoder-atlas.pdf) · [六张可编辑结构图](architecture.drawio) · [机器字与周期记录](trace.md) · [实验数据](measurements.md)

<a name="boundary"></a>
## 1. 哪些计算实际在 RTL 中执行

[![五层解码器、主机交接与独立词表投影](01-model.svg)](01-model.svg)

选取 Stories260K 的一段 16 词元输入，跟踪最后一个位置如何经过五个解码器块。[原生集群](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/rtl/groq_native_cluster.sv)把八个 INT8 LPU 实例与 Q12 向量通路相连。本文的 Q12 使用 32 位有符号数，其中 12 位为小数。主机预先提供程序、参数和词元 ID。五层执行期间，全部中间激活和注意力分数均由 RTL 计算。

第 4 层输出 16 × 64 个隐藏状态坐标。主机读回这些值，执行末端 FP32 RMSNorm，再量化打包。第二次八芯片 RTL 仿真负责词表投影。后文的 [Qwen 实验](#qwen)采用另一套可编程集群测试平台，覆盖真实模型中选定的投影。

[固定源码版本](https://github.com/docluka77/groq-lpu-lpx/tree/76c12f147dd09ace9363447ae41366991a01dcf5)定义了本项目的指令格式和定点算法。[公开架构资料](../../README.zh-CN.md#公开依据)说明设计依据。周期数均来自本设计的仿真。

<a name="schedule"></a>
## 2. 从权重文件到发射行

[![提示分词与两级编译产物](02-images.svg)](02-images.svg)

[参数编译器](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/compiler/groq_full_layer.py)核对模型维度，打包 8 位权重，为每个输出通道保留一个比例因子。[原生程序编译器](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/compiler/groq_native_layer.py)按绝对位置区间展开操作。一层需要发射数千行指令。槽 5 的阶段编号供观测器确定采样时刻。

[![外层 PC 2792 四个并行机器字与地址解码](03-machine.svg)](03-machine.svg)

读地址 `0xA1E0` 选中第 0 层、查询位置 15、向量 0 的分数。头编号来自步长字段。东侧存储器的写地址 `0xB1E0` 指向指数因子。[发射记录](trace.md#issue)列出同一行的四个 144 位机器字。槽 0、4、5、6 均为零。这里的空槽占用同一个发射行，等待期间则整行都没有发射。

[![按实际忙周期统计的五层执行时间](04-time.svg)](04-time.svg)

观测器在每个有效 PC 上逐槽比对编译映像。忙周期计数包括矩阵内核等待、程序指定的延迟和输出反压，装载映像的时间单独计算。第 0 层的区间包含词嵌入。之后相邻残差标记之间均为 16,712 个周期。最后一个残差标记到结束还需 321 个周期。

<a name="kernel"></a>
## 3. 八颗芯片如何完成一次投影

[![八颗芯片的 K 维切分与内层发射](05-kernel.svg)](05-kernel.svg)

外层槽 4 启动 [linear32](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/rtl/groq_linear32.sv)。[内层程序](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/compiler/groq_linear_vliw.py)把 K 维分成四组，每组 16 项，输出列分成两组，每组 16 列。每个位置在每颗芯片上返回三个字节平面，每个分块共提交 16 × 3 × 8 = 384 次传输。[硬件归约单元](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/rtl/groq_head_reduce.sv)拼接各平面，再沿 K 维求和。图下方是编译映像中的内层 PC，中间是外层接口实测的时刻。

[![Q 的首个坐标如何完成整数归约和缩放](06-projection.svg)](06-projection.svg)

QKV 投影使用四个分块。以 Q[15,0] 为例，图中的四个有符号部分和由打包后的输入与权重重算，RTL 返回端口读到的和为 **−3,837**。结合激活峰值与权重比例因子，得到实测 Q12 整数 −854。审核时逐个核对了所有有效的 32 通道返回向量。这里的分片求和与尺度换算在硬件中完成。

<a name="rope"></a>
## 4. RoPE 旋转 Q 和 K，保留 V

[![RoPE 四种角频率的旋转前后](07-rope.svg)](07-rope.svg)

对每个头内的相邻坐标对 j = 0…3，位置 r 对应的旋转角为 `r × 10000^(−j/4)`。两项有符号系数分别为余弦和正弦乘以 32,768 后取整。[SXM](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/rtl/groq_sxm_slice.sv)交换相邻通道，[Q12 向量单元](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/rtl/groq_vxm_q12_lane.sv)用符号相反的正弦项组合原值与交换值，再除以 32,768，按有符号数就近舍入。图中每对坐标的旋转前后使用相同刻度。

QKV 向量共 128 维。每个位置旋转 32 对 Q 和 16 对 K，全部 32 个 V 坐标保持逐位一致。第一对从 `(−854, 3280)` 变为 `(−1484, −3047)`。

<a name="attention"></a>
## 5. 位置 15 的分组查询注意力

[![八个查询头与四组 KV 的对应关系](08-groups.svg)](08-groups.svg)

查询头 h 访问第 `floor(h/2)` 组 KV。头 0 和头 1 读取同一组键和值，但两个查询向量各自选中了不同的历史位置。头 0 在位置 7 的权重最高，占 24.167%。头 1 在位置 13 的权重最高，占 48.448%。

[![八个查询头的因果注意力矩阵](09-attention.svg)](09-attention.svg)

每张热图展示第 0 层一个头的 16 次因果查询，白色三角区是被掩蔽的未来位置。图上的概率由主机使用 RTL 读出的指数因子和分母计算。硬件直接以加权和除以分母，无需实例化完整概率矩阵。

[![16 个位置的点积、指数索引和归一化](10-softmax.svg)](10-softmax.svg)

旋转后 Q0 与位置 7 的 K 做整数点积，得到本行最大值 108,370,792，对应索引 0 和指数因子 65,536。索引达到 512 时，贡献归零。[整数参考](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/uvm_tb/vcs/full_layer_vliw/check.py)根据量化参数直接求指数，独立核对硬件查找表。

[![八个上下文坐标及第一个坐标的加权和](11-context.svg)](11-context.svg)

位置 7 对第 0 通道的正贡献最大。其余位置的值足以改变结果符号。实测分子 −138,783,592 除以 271,178，舍入得到 −512。单取最后一个 V 会得到 −585。这次运行的五层中，每层末位置的全部 64 个上下文坐标均与只取自身 V 的结果不同。

<a name="cache"></a>
## 6. 保留 KV Cache 节省了哪些操作

[![四路 SECDED 存储与 KV 实值](12-cache.svg)](12-cache.svg)

[缓存条目](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/rtl/groq_native_kv.sv)存放一组旋转后的 K 和原始 V。组号选择存储体，行地址为 `16 × 层号 + 位置`。四片 128 位 SECDED 存储器并行提供 512 位数据。320 个有效条目的载荷合计 20 KiB，不含校验位和空闲容量。每次读取都回查同一地址的先前写入，并核对全部数据位。

[![完整预填和保留缓存追加的忙周期对比](13-append.svg)](13-append.svg)

种子 9711 在预填与追加之间保留缓存，主机更换程序，追加时仅位置 15 有效。第二段读取 600 个历史条目和 40 个当前条目。按层、阶段、位置和头对齐，全部采样值与一次完整预填相同。矩阵内核仍按固定的 16 行工作，所以追加一个位置也要再启动 115 个分块。对照实验中，空缓存追加触发 `KV_HISTORY`，去掉 EXP 触发 `NO_DENOM`。

<a name="ffn"></a>
## 7. 门控前馈网络的两次舍入

[![SwiGLU 的 172 个通道与两次整数舍入](14-swiglu.svg)](14-swiglu.svg)

两路投影分别产生 172 个 Gate 值和 Up 值。坐标 0 的 Gate 为 334，选中 sigmoid 索引 3，得到因子 34,303。第一次相乘舍入为 175，再与 −1,499 相乘并舍入为 −64。两次舍入均发生在 RTL 内。PC 3640 只启用最后一组的 12 条通道，另外四条不进入下一次投影。

[![Down 三段内积与残差相加](15-down.svg)](15-down.svg)

Down 投影把 172 维输入补零，分成三个 64 维片段。第 0 列在分块 17、19 和 21 分别返回 −8,319、7,125 和 5,504。累加器先求和，再统一换算成 Q12，得到 260。加回先前保留的 −26，残差输出为 **234**。

<a name="checks"></a>
## 8. 整数一致性与浮点误差

[![五层十二个阶段的 FP32 误差和整数对拍](16-layers.svg)](16-layers.svg)

每次运行与独立稠密整数参考逐项比较 102,720 个阶段值、21,120 个分母、分数及指数因子和 1,024 个最终读回坐标。浮点参考对同一输入执行 FP32 算子。余弦相似度与均方根误差基于反量化后的 RTL 值。[逐层指标](measurements.md#layers)还对同一组实测分数重新执行浮点 softmax，帮助区分指数近似误差与上游计算误差。

<a name="head"></a>
## 9. 从隐藏状态到下一个词元

[![词表投影的 512 个 logits 与首选词元](17-vocabulary.svg)](17-vocabulary.svg)

主机读取阶段 14，将整数除以 4,096，执行模型末端 RMSNorm。[打包器](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/uvm_tb/vcs/stories_head/vectors.py)按行量化激活，共享词嵌入权重使用单个比例因子。[独立词表测试](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/uvm_tb/vcs/stories_head/tb.sv)返回整数 logits 和当前最大值的词元 ID。主机与稠密整数乘积及 FP32 模型分别核对。图中的原始整数和浮点 logits 单位不同，可查看[换算至同一尺度后的比较](trace.md#logits)。

两段固定输入的 32 个位置均选中与 FP32 一致的首选词元。两个末位置分别选出 `▁She` 和 `ing`。测试没有把预测结果送回解码器生成后续词元，两次仿真之间的主机开销也未计入，因此不能将周期数相加当作端到端延迟。

<a name="qwen"></a>
## 10. Qwen2.5 的真实权重覆盖到哪里

[![六个真实模型的查询投影验证范围](18-models.svg)](18-models.svg)

[输入读取器](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/uvm_tb/vcs/layer0_inputs.py)使用原始词嵌入行和首层查询投影的选定权重。Qwen2.5-7B 的 64 个输出行覆盖全部 3,584 个输入列。实验省略输入归一化、投影偏置和后续网络。1.5B 用例只覆盖 1,536 列中的 1,024 列。

[![Qwen2.5-7B 的三个字节平面与分片读回](19-qwen.svg)](19-qwen.svg)

[可编程集群](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/rtl/groq_programmable_cluster.sv)在目标 1 连续读回三个字节平面。第 0 通道的字节为 `41 F7 FF`。对 `0xFFF741` 做符号扩展，得到 −2,239。[主机读回程序](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/uvm_tb/vcs/layer0_readback.py)重建其余部分和，与 INT64 点积逐项比较，并沿 K 维归约。上文的原生 linear32 路径由硬件完成这一步。

[![Qwen2.5-7B 四份程序分别缩放后求和](20-overlays.svg)](20-overlays.svg)

[四份程序](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/uvm_tb/vcs/llm_largemodel_3b7b/prepare.py)分别量化各自的 K 区间。先按各自的尺度换算再求和，词嵌入行 200 的第 0 个输出为 0.0038657542，FP64 参考为 0.0043208889。整体余弦相似度达到 0.999991 时，单个坐标仍有可见差异。

[实验数据与限制](measurements.md) · [机器字与周期记录](trace.md) · [回到中文主页](../../README.zh-CN.md)
