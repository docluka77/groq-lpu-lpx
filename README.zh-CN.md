# Groq LPU / TSP 与 NVIDIA Groq 3 LPX

[English](README.md) · [十二图技术图解](docs/atlas/README.zh-CN.md) · [PDF 图册](docs/atlas/streaming-atlas.pdf) · [可编辑图源](docs/atlas/architecture.drawio) · [快速开始](#快速开始) · [开发分支](https://github.com/docluka77/groq-lpu-lpx/tree/rgsver/uvm-regression)

**一份操作数从 SRAM 出发，编译器能否预先算准它在哪一拍到达向量单元？** 这个独立复现项目用 SystemVerilog 实现张量流处理器。你可以从一条指令开始，沿着数据流核对整数结果，再从全局布线报告中找出限制时钟频率的路径。

[![单 Superlane 缩存配置的全局布线引导密度和双角时序](docs/atlas/01-routing.png)](docs/atlas/README.zh-CN.md#route)

*图 1　OpenROAD 全局布线引导密度。暖色表示更多引导矩形覆盖同一网格。图中为预测型 ASAP7 上的单 Superlane、缩小存储配置，核心时钟目标 1,200 ps，双角建立时间仍有违例。*

| 研究问题 | 可核对的结果 | 实验范围 |
|---|---|---|
| 模型在什么硬件上运行 | [Stories260K 五个解码器块](#拆解一个注意力头)，核对 374,592 个整数值 | 八个 LPU 组成的原生集群，三次运行 |
| 仿真覆盖了什么 | [48 套回归](docs/atlas/suites.csv)，137 个正常用例通过，23 个指定故障被检出 | 多个测试平台的 VCS 归档 |
| 哪些路径限制时钟 | [九轮全局布线](#验证与时序)，保留版有 1 个转换时间违例 | 单独的芯片顶层，缩小存储 |

> **版本说明**　`main` 用于展示项目，并保留[早期源码](https://github.com/docluka77/groq-lpu-lpx/tree/f3cd4d52701f6dcc04840ee2d8d9a406255a0d89)。下方命令和硬件链接固定到开发提交 [`dcb5a37`](https://github.com/docluka77/groq-lpu-lpx/tree/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916)。模型集群与物理实验使用两个不同的顶层。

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
