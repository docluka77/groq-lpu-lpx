# Tracing a decoder across eight LPUs

[简体中文](README.zh-CN.md) · [Home](../../README.md) · [20-page PDF](decoder-atlas.pdf) · [Six editable diagrams](architecture.drawio) · [Machine words and cycles](trace.md) · [Run data](measurements.md)

<a name="boundary"></a>
## 1. Where the computation runs

[![From a checkpoint to 512 vocabulary logits](01-model.svg)](01-model.svg)

We follow the last of 16 input positions in a five-block Stories260K prefill. The [native cluster](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/rtl/groq_native_cluster.sv) combines eight INT8 LPUs with a Q12 vector path. Here Q12 means signed 32-bit state with 12 fractional bits. The host prepares the program, parameters and token IDs. It supplies no intermediate activations or attention scores during the five blocks.

The last stage emits 16 × 64 hidden-state coordinates. A separate host step runs the final FP32 RMSNorm and quantizes the head inputs. Another eight-chip RTL test computes the vocabulary projection. This separation matters when interpreting the last prediction. The [Qwen experiments](#qwen) use a separate programmable-cluster fixture and cover selected real projections.

The [pinned source](https://github.com/docluka77/groq-lpu-lpx/tree/76c12f147dd09ace9363447ae41366991a01dcf5) defines this project's ISA and fixed-point arithmetic. The [public architecture references](../../README.md#research-context) describe the inspiration. The cycle measurements apply to the simulated design.

<a name="schedule"></a>
## 2. From checkpoint to issue row

[![Two instruction images drive different levels](02-images.svg)](02-images.svg)

The [parameter compiler](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/compiler/groq_full_layer.py) checks checkpoint geometry, packs W8 weights and stores one scale per output channel. The [native compiler](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/compiler/groq_native_layer.py) emits all operations for the requested absolute position range. Issuing an entire decoder layer takes thousands of rows. Stage numbers in slot 5 only tell the observer when to sample.

[![Four words issue together at outer PC 2792](03-machine.svg)](03-machine.svg)

The MEM address `0xA1E0` selects scores, block 0, query 15 and vector 0. The head index comes from the stride field. The companion MEM E address `0xB1E0` targets the factors. The [trace ledger](trace.md#issue) lists the four 144-bit words. Slots 0, 4, 5 and 6 are zero on this row. A zero slot in a scheduled row differs from an intervening cycle without issue.

[![Five blocks occupy 83,946 busy cycles with I/O](04-time.svg)](04-time.svg)

The observer compares all eight slots with the image at every valid PC. The counter advances through kernel waits, programmed delays and output backpressure. Loading the images takes place outside this counter. Block 0 includes the embedding interval. Later blocks each span 16,712 cycles between residual markers. The last 321 cycles cover the interval after the last residual marker up to completion.

<a name="kernel"></a>
## 3. A projection on eight chips

[![Eight chips split one 64 × 32 weight tile](05-kernel.svg)](05-kernel.svg)

Outer slot 4 launches [linear32](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/rtl/groq_linear32.sv). The [local program](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/compiler/groq_linear_vliw.py) splits K into four groups of 16 and output columns into two groups of 16. Every LPU returns three byte planes per position. One tile therefore generates 16 × 3 × 8 = 384 accepted transfers. The [hardware reducer](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/rtl/groq_head_reduce.sv) joins the planes and sums along K. The local PCs at the bottom of the figure belong to the compiled kernel. The ticks in the middle come from the measured outer interface.

[![Reconstructing one query coordinate on chip](06-projection.svg)](06-projection.svg)

The QKV matrix uses four tiles. For Q[15,0], the four signed fragment values in the diagram are recomputed from the packed operands. Their sum **−3,837** is present on the RTL return port. Applying the activation peak and weight scale gives the observed Q12 integer −854. The audit checks every active 32-wide return against the input and weight arrays. In this native workload the hardware performs the shard sum and scale conversion.

<a name="rope"></a>
## 4. RoPE preserves V

[![Four frequencies rotate the eight lanes of Q0](07-rope.svg)](07-rope.svg)

At position r, pair j uses angle `r × 10000^(−j/4)` for j = 0…3 within each head. The two signed coefficients represent cosine and sine multiplied by 32,768. [SXM](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/rtl/groq_sxm_slice.sv) exchanges neighbors. The [Q12 lanes](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/rtl/groq_vxm_q12_lane.sv) combine the original and exchanged values with opposite sine signs, then divide by 32,768 with signed nearest rounding. The plots use a common scale within each pair.

The raw QKV width is 128. Rotation touches 32 Q pairs and 16 K pairs per position. All 32 V entries match before and after. For the first pair the integer input is `(−854, 3280)` and the output is `(−1484, −3047)`.

<a name="attention"></a>
## 5. Grouped-query attention at position 15

[![Eight query heads share four key–value banks](08-groups.svg)](08-groups.svg)

Head h reads group `floor(h/2)`. Heads 0 and 1 share stored K and V, yet their different queries select different history. At the last position head 0 peaks on key 7 with 24.167% of its mass. Head 1 peaks on key 13 with 48.448%.

[![Every attention head, every visible position](09-attention.svg)](09-attention.svg)

Each panel contains all 16 causal queries for one head in block 0. The white triangle contains forbidden future keys. The plotted fractions are calculated on the host from the factors and denominator captured in RTL. The hardware directly divides each weighted sum by the denominator. It does not need to materialize a dense probability matrix.

[![A 16-key softmax in integer arithmetic](10-softmax.svg)](10-softmax.svg)

The integer dot product of rotated Q0 and K7 is 108,370,792. This is the largest score, so bin 0 receives a factor of 65,536. Bins at or above 512 contribute zero. The [integer oracle](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/uvm_tb/vcs/full_layer_vliw/check.py) evaluates exponentials at the quantized arguments independently of the hardware lookup table.

[![How one context lane becomes −512](11-context.svg)](11-context.svg)

The largest single positive contribution in lane 0 comes from key 7. Other values can reverse the sign of the result. The measured numerator −138,783,592 divided by 271,178 rounds to −512. Attending only to the last V would give −585. All 64 final-position context coordinates differ from that shortcut in each of the five blocks of this run.

<a name="cache"></a>
## 6. What the cache saves

[![A cache read returns eight K and eight V lanes](12-cache.svg)](12-cache.svg)

A [KV entry](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/rtl/groq_native_kv.sv) holds one rotated key group and the original value group. The bank is the group index, and the row address is `16 × layer + position`. Four parallel 128-bit SECDED slices supply the 512 data bits. The 320 populated entries occupy 20 KiB of payload, excluding ECC and unused capacity. For every read, the observer checks that a matching earlier write supplied the same bits.

[![Appending one token still launches 115 tiles](13-append.svg)](13-append.svg)

In seed 9711 the host loads a new program between prefix and append. Only token 15 is valid for the append. Cache state persists. The second pass reads 600 prefix entries and 40 current entries. All sampled tensors agree with the full pass when keyed by layer, stage, position and head. Matrix work still uses fixed 16-row tiles and launches another 115 of them. A cold append fails with `KV_HISTORY`. Suppressing EXP fails with `NO_DENOM`.

<a name="ffn"></a>
## 7. The gated feed-forward block

[![SwiGLU processes 172 coordinates in eleven groups](14-swiglu.svg)](14-swiglu.svg)

The two input projections produce 172 gate and 172 up values. At coordinate 0, gate 334 maps to sigmoid bin 3 and factor 34,303. Rounding the first product gives 175. Multiplying by −1,499 and rounding again gives −64. Both rounding steps occur in RTL. The final group at PC 3640 has span 12, so the unused four lanes cannot feed the next projection.

[![Three inner products, one conversion to Q12](15-down.svg)](15-down.svg)

The down projection extends 172 inputs to three 64-wide chunks with zeros. For column 0, tiles 17, 19 and 21 give −8,319, 7,125 and 5,504. The accumulator converts their sum to Q12 once. Adding the resulting 260 to the earlier skip value −26 yields **234**.

<a name="checks"></a>
## 8. What matched exactly

[![Exact integer agreement and FP32 drift](16-layers.svg)](16-layers.svg)

Each run compares 102,720 stage entries, 21,120 denominator/score/factor values and 1,024 final readout coordinates against a dense integer oracle. The FP32 teacher follows the same prompt with floating-point operators. RMSE and cosine use dequantized RTL values. [Layer measurements](measurements.md#layers) also compare the hardware factors with a softmax of the same observed scores, separating local approximation from errors introduced upstream.

<a name="head"></a>
## 9. From the final hidden state to the next piece

[![A separate RTL test ranks all 512 token IDs](17-vocabulary.svg)](17-vocabulary.svg)

The host reads stage 14, divides by 4,096 and applies the checkpoint’s final RMSNorm. The [head packer](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/uvm_tb/vcs/stories_head/vectors.py) quantizes activations by row and uses one weight scale for the tied embedding table. The [separate head fixture](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/uvm_tb/vcs/stories_head/tb.sv) returns signed integer logits and a running top ID. The host compares them with dense integer products and the FP32 teacher. The diagram lists raw and floating-point logits in different units. See the [matched scale comparison](trace.md#logits).

All 32 top IDs agree across two fixed sequences. The last predicted pieces are `▁She` and `ing`. The tests do not feed predictions into a new native pass. Their cycle counters exclude the host bridge, so their sum would not measure end-to-end latency.

<a name="qwen"></a>
## 10. Real Qwen weights at a different scale

[![Six checkpoints, one projection per checkpoint](18-models.svg)](18-models.svg)

The [model input reader](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/uvm_tb/vcs/layer0_inputs.py) takes raw embedding rows and selected rows of the first query matrix. For Qwen2.5-7B, the program covers all 3,584 input columns of 64 output rows. It omits input normalization, projection bias and the remaining transformer. The 1.5B case covers only 1,024 of 1,536 inputs.

[![Three readbacks recover a 16-term dot product](19-qwen.svg)](19-qwen.svg)

In the [programmable cluster](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/rtl/groq_programmable_cluster.sv) three destination-1 readbacks have lane-0 bytes `41 F7 FF`. Sign-extending `0xFFF741` gives −2,239. The [host reader](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/uvm_tb/vcs/layer0_readback.py) reconstructs the other partials, checks them against INT64 dot products, and reduces K. This host reduction differs from the native linear32 path above.

[![Four K ranges reconstruct one output coordinate](20-overlays.svg)](20-overlays.svg)

The [four-image compiler flow](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/uvm_tb/vcs/llm_largemodel_3b7b/prepare.py) quantizes each K range separately. Applying each pair of scales before summation gives 0.0038657542 for embedding 200, output 0. The FP64 reference gives 0.0043208889. This single coordinate illustrates why an aggregate cosine of 0.999991 does not guarantee identical values.

[Measurements and limitations](measurements.md) · [Machine words and cycles](trace.md) · [Back to the project](../../README.md)
