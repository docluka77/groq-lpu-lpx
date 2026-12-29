# From one instruction to one prediction

[English guide](README.md) · [中文图解](README.zh-CN.md) · [PDF](decoder-atlas.pdf) · [Pinned design](https://github.com/docluka77/groq-lpu-lpx/tree/76c12f147dd09ace9363447ae41366991a01dcf5) · [Measurement tables](measurements.md)

The default example is Stories260K, sequence A, seed 9710, block 0, position 15, head 0. Position and channel indices start at zero. Integers below come from RTL observations unless marked as recomputed. The [testbench](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/uvm_tb/vcs/native_layer/tb.sv) records tensor values. A passive observer added to the simulation records issue, return, KV and vector events without driving the DUT.

<a name="issue"></a>
## Outer issue

The time column counts busy cycles from 1. At the rising edge, before nonblocking updates, the observer samples `pc` and `slots` when the controller is running, error-free and all fire bits are asserted. Slot s occupies bits `144s + 143 : 144s`. Each word has 36 hexadecimal digits, most significant first. This is an excerpt. PC 2792 includes all nonzero slots.

| Busy cycle | Outer PC | Slot | Observed 144 bits |
|---|---|---|---|
| 362 | 327 | 1 | `101000000004000000900000000000000000` |
| 362 | 327 | 4 | `400004001008000000000000000000000000` |
| 362 | 327 | 7 | `703000002000000000200000000000000000` |
| 893 | 328 | 4 | `400004001008000000000000000000000000` |
| 5295 | 2775 | 1 | `10100000000400000031E000080000000000` |
| 5295 | 2775 | 3 | `3000E0081808000000000000000000000000` |
| 5302 | 2782 | 1 | `10100000000400000031E700080000000000` |
| 5302 | 2782 | 3 | `3000E0081808000000000000000000000000` |
| 5311 | 2791 | 0 | `010000000000000001000000000000000000` |
| 5313 | 2792 | 1 | `101000000004000000A1E000100000000000` |
| 5313 | 2792 | 2 | `200100001006000000000000000000000000` |
| 5313 | 2792 | 3 | `300070081808000000000000000000000000` |
| 5313 | 2792 | 7 | `703000002000000000B1E000100000000000` |
| 5314 | 2793 | 0 | `010000000000000002000000000000000000` |
| 5317 | 2794 | 1 | `101000000004000000B1E000100000000000` |
| 5317 | 2794 | 3 | `300020081808000000000000000000000000` |
| 13145 | 3640 | 1 | `10100000000400000041EA000C0000000000` |
| 13145 | 3640 | 3 | `300080081808000000000000000000000000` |

The two control rows shown at PCs 2791 and 2793 specify delays. Unlike the EXP row, they have a control word in every slot. Cycles 5312, 5315 and 5316 have no outer issue. The next table follows the first projection from the outer launch into the eight-chip data path. Fire and commit count set bits across the chip interfaces.

| Event | First busy cycle | Last busy cycle | Count |
|---|---|---|---|
| Chip fire | 676 | 864 | 384 |
| Chip commit | 702 | 890 | 384 |
| 32-dot return | 711 | 891 | 16 |

## Inner program

These are selected words in the compiled `linear.hex`, indexed by `8 × local PC + slot`. The local PCs are addresses, independent of the outer busy counter. See the [linear kernel compiler](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/compiler/groq_linear_vliw.py) and [linear32 controller](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/rtl/groq_linear32.sv).

| Local PC | Slot | Compiled 144 bits |
|---|---|---|
| 32 | 1 | `101000000004000000001000000000000000` |
| 35 | 4 | `400006000000000000000000000000000000` |
| 36 | 4 | `400004001003000000000000000000000000` |
| 39 | 3 | `300090078807000000000000000001000000` |
| 43 | 0 | `000000109800000000000000000000010000` |
| 55 | 7 | `703000000000000000000000000000000000` |
| 56 | 7 | `70200000001F000000000000000000000000` |

## Five blocks at position 15

Each row gives an outer marker and the first two signed Q12 entries of its stage tensor. The marker is a synchronization point for reading state. It is distinct from the first cycle of that operation. The layer 0 QKV row below is the source for the rotation example.

| Block | Stage | Tensor | PC | Busy cycle | x[0] | x[1] |
|---|---|---|---|---|---|---|
| 0 | 1 | `rms_attention` | 196 | 219 | -1039 | -4818 |
| 0 | 2 | `qkv` | 331 | 2489 | -854 | 3280 |
| 0 | 3 | `rope_qkv` | 429 | 2589 | -1484 | -3047 |
| 0 | 4 | `kv` | 494 | 2654 | -62 | -12545 |
| 0 | 5 | `attention` | 2992 | 5546 | -512 | 277 |
| 0 | 6 | `o` | 3125 | 6753 | 212 | 445 |
| 0 | 7 | `skip` | 3191 | 6821 | -26 | -1143 |
| 0 | 8 | `rms_ffn` | 3322 | 6972 | -56 | -1839 |
| 0 | 9 | `gate_up` | 3464 | 12969 | 334 | -4899 |
| 0 | 10 | `swiglu` | 3642 | 13149 | -64 | 252 |
| 0 | 11 | `down` | 4003 | 16709 | 260 | -150 |
| 0 | 12 | `residual` | 4069 | 16777 | 234 | -1293 |
| 1 | 1 | `rms_attention` | 4200 | 16928 | 792 | -2607 |
| 1 | 2 | `qkv` | 4335 | 19201 | 1729 | -608 |
| 1 | 3 | `rope_qkv` | 4433 | 19301 | -918 | 1586 |
| 1 | 4 | `kv` | 4498 | 19366 | -1294 | -1069 |
| 1 | 5 | `attention` | 6996 | 22258 | -777 | 2161 |
| 1 | 6 | `o` | 7129 | 23465 | 1373 | 48 |
| 1 | 7 | `skip` | 7195 | 23533 | 1607 | -1245 |
| 1 | 8 | `rms_ffn` | 7326 | 23684 | 2954 | -1716 |
| 1 | 9 | `gate_up` | 7468 | 29681 | -432 | -582 |
| 1 | 10 | `swiglu` | 7646 | 29861 | -181 | -119 |
| 1 | 11 | `down` | 8007 | 33421 | 24 | 739 |
| 1 | 12 | `residual` | 8073 | 33489 | 1631 | -506 |
| 2 | 1 | `rms_attention` | 8204 | 33640 | 4412 | -840 |
| 2 | 2 | `qkv` | 8339 | 35913 | -1110 | -1448 |
| 2 | 3 | `rope_qkv` | 8437 | 36013 | 1785 | 378 |
| 2 | 4 | `kv` | 8502 | 36078 | 6720 | -224 |
| 2 | 5 | `attention` | 11000 | 38970 | -14 | 473 |
| 2 | 6 | `o` | 11133 | 40177 | 163 | -629 |
| 2 | 7 | `skip` | 11199 | 40245 | 1794 | -1135 |
| 2 | 8 | `rms_ffn` | 11330 | 40396 | 2552 | -1238 |
| 2 | 9 | `gate_up` | 11472 | 46393 | 3446 | -2742 |
| 2 | 10 | `swiglu` | 11650 | 46573 | -3889 | -665 |
| 2 | 11 | `down` | 12011 | 50133 | -807 | 711 |
| 2 | 12 | `residual` | 12077 | 50201 | 987 | -424 |
| 3 | 1 | `rms_attention` | 12208 | 50352 | 1707 | -562 |
| 3 | 2 | `qkv` | 12343 | 52625 | 1130 | -370 |
| 3 | 3 | `rope_qkv` | 12441 | 52725 | -618 | 1016 |
| 3 | 4 | `kv` | 12506 | 52790 | 1953 | -1282 |
| 3 | 5 | `attention` | 15004 | 55682 | -368 | -1211 |
| 3 | 6 | `o` | 15137 | 56889 | -110 | 1380 |
| 3 | 7 | `skip` | 15203 | 56957 | 877 | 956 |
| 3 | 8 | `rms_ffn` | 15334 | 57108 | 885 | 936 |
| 3 | 9 | `gate_up` | 15476 | 63105 | -2623 | 11516 |
| 3 | 10 | `swiglu` | 15654 | 63285 | 835 | 3607 |
| 3 | 11 | `down` | 16015 | 66845 | 513 | 711 |
| 3 | 12 | `residual` | 16081 | 66913 | 1390 | 1667 |
| 4 | 1 | `rms_attention` | 16212 | 67064 | 1876 | 1868 |
| 4 | 2 | `qkv` | 16347 | 69337 | -266 | 2050 |
| 4 | 3 | `rope_qkv` | 16445 | 69437 | -1131 | -1730 |
| 4 | 4 | `kv` | 16510 | 69502 | -25 | 1663 |
| 4 | 5 | `attention` | 19008 | 72394 | -461 | -1411 |
| 4 | 6 | `o` | 19141 | 73601 | -1749 | -1611 |
| 4 | 7 | `skip` | 19207 | 73669 | -359 | 56 |
| 4 | 8 | `rms_ffn` | 19338 | 73820 | -352 | 49 |
| 4 | 9 | `gate_up` | 19480 | 79817 | 1453 | -4079 |
| 4 | 10 | `swiglu` | 19658 | 79997 | -281 | 632 |
| 4 | 11 | `down` | 20019 | 83557 | 612 | -678 |
| 4 | 12 | `residual` | 20085 | 83625 | 253 | -622 |

## Query projection and rotation

Let R(n,d) round n/d to the nearest integer, with ties away from zero. Recomputing the four 16-term INT8 products for Q[15,0] gives the partials below. The sum and the scaled output are read back at two distinct interfaces. The scale numerator is stored in units of 2⁻²⁴.

`(7736) + (-8400) + (244) + (-3417) = -3837`

`R(-3837 × 11703 × 40545, 127 × 2²⁴) = -854`

For each pair, x = R(u·c − v·s, 32768) and y = R(u·s + v·c, 32768). The two coefficients are recomputed from the position. The output pair matches stage 3.

| Pair | u | v | c | s | x | y |
|---|---|---|---|---|---|---|
| 0 | -854 | 3280 | -24893 | 21309 | -1484 | -3047 |
| 1 | 5745 | -5999 | 2318 | 32686 | 6390 | 5306 |
| 2 | -1433 | -15259 | 32400 | 4897 | 863 | -15302 |
| 3 | -6673 | 19507 | 32764 | 492 | -6965 | 19404 |

## One head, all keys

The query is `-1484 -3047 6390 5306 863 -15302 -6965 19404`. K and V use bank 0. The dot product uses all eight Q and K lanes. The score gap maps to `b = R((max − score) × 11585, 2³⁴)`. A factor equals the nearest integer to `65536 × exp(−b/32)` for b < 512 and zero otherwise. Bin indices and terms below are recomputed. The scores, factors and denominator match stage 13. Each read is checked against a previous 512-bit write.

| Key | Write t | Read t | K[0] | Score | Bin | Factor | V[0] | Term for lane 0 |
|---|---|---|---|---|---|---|---|---|
| 0 | 2590 | 5296 | -1219 | 60765419 | 32 | 24109 | -1582 | -38140438 |
| 1 | 2594 | 5297 | 1246 | -25846179 | 91 | 3815 | -3348 | -12772620 |
| 2 | 2598 | 5298 | -1904 | -19119154 | 86 | 4460 | -2010 | -8964600 |
| 3 | 2602 | 5299 | 713 | -92409534 | 135 | 964 | -2757 | -2657748 |
| 4 | 2606 | 5300 | 4634 | -40623544 | 100 | 2879 | -814 | -2343506 |
| 5 | 2610 | 5301 | 11924 | -98211961 | 139 | 851 | -1838 | -1564138 |
| 6 | 2614 | 5302 | 2587 | -737306 | 74 | 6489 | -2286 | -14833854 |
| 7 | 2618 | 5303 | 858 | 108370792 | 0 | 65536 | 1030 | 67502080 |
| 8 | 2622 | 5304 | -3647 | -19655448 | 86 | 4460 | -2757 | -12296220 |
| 9 | 2626 | 5305 | 611 | 40590220 | 46 | 15566 | -482 | -7502812 |
| 10 | 2630 | 5306 | 7014 | 27388603 | 55 | 11750 | 2004 | 23547000 |
| 11 | 2634 | 5307 | 890 | 20099206 | 60 | 10050 | 1888 | 18974400 |
| 12 | 2638 | 5308 | 470 | -29816697 | 93 | 3584 | 591 | 2118144 |
| 13 | 2642 | 5309 | -149 | 77459625 | 21 | 34000 | -2940 | -99960000 |
| 14 | 2646 | 5310 | -5848 | 71196465 | 25 | 30005 | -636 | -19083180 |
| 15 | 2650 | 5311 | -62 | 98280008 | 7 | 52660 | -585 | -30806100 |

The denominator is **271178**. The eight context coordinates below use the same denominator.

| Lane | Weighted sum | Rounded context |
|---|---|---|
| 0 | -138783592 | -512 |
| 1 | 75212373 | 277 |
| 2 | -351226271 | -1295 |
| 3 | 170634082 | 629 |
| 4 | 25274241 | 93 |
| 5 | -268930208 | -992 |
| 6 | -682627541 | -2517 |
| 7 | -152123080 | -561 |

## SwiGLU and residual

For gate g and up u, select `b = R(g,128)`. Within the table range the factor is the nearest integer to `65536 / (1 + exp(−b/32))`. Values outside [−256,256] saturate to an endpoint. Then calculate `SiLU = R(g × factor,65536)` and `out = R(SiLU × u,4096)`. The intermediate columns are recomputed from stage 9. The last column matches stage 10. The excerpts straddle the last partial vector.

| Lane | Gate | Up | Bin | Factor | SiLU | Out |
|---|---|---|---|---|---|---|
| 0 | 334 | -1499 | 3 | 34303 | 175 | -64 |
| 1 | -4899 | -900 | -38 | 15316 | -1145 | 252 |
| 2 | 2864 | 1618 | 22 | 43608 | 1906 | 753 |
| 3 | -660 | -2865 | -5 | 30213 | -304 | 213 |
| 158 | 531 | 156 | 4 | 34813 | 282 | 11 |
| 159 | 132 | -2564 | 1 | 33280 | 67 | -42 |
| 160 | 499 | -937 | 4 | 34813 | 265 | -61 |
| 161 | 117 | -2004 | 1 | 33280 | 59 | -29 |
| 162 | -2758 | 3511 | -22 | 21928 | -923 | -791 |
| 163 | 56 | -4934 | 0 | 32768 | 28 | -34 |
| 164 | -2751 | -541 | -21 | 22386 | -940 | 124 |
| 165 | -6991 | -3779 | -55 | 9964 | -1063 | 981 |
| 166 | 566 | 3106 | 4 | 34813 | 301 | 228 |
| 167 | -3660 | 2082 | -29 | 18859 | -1053 | -535 |
| 168 | -4853 | 551 | -38 | 15316 | -1134 | -153 |
| 169 | -363 | -2264 | -3 | 31233 | -173 | 96 |
| 170 | 733 | 2055 | 6 | 35831 | 401 | 201 |
| 171 | -6173 | 2697 | -48 | 11955 | -1126 | -741 |

Down column 0 returns `-8319 7125 5504`. Accumulate before rescaling. `R(4310 × 3454 × 37203, 127 × 2²⁴) = 260`. The final addition is `−26 + 260 = 234`.

<a name="logits"></a>
## Two fixed inputs and the vocabulary head

The stage 14 readout crosses a host RMSNorm and INT8 pack step before the second RTL simulation. Each prediction applies to the prefix ending at that position. The following input still comes from the fixed prompt. The leading `▁` marks a piece boundary.

| Position | A input | A piece | A RTL | A FP32 | B input | B piece | B RTL | B FP32 |
|---|---|---|---|---|---|---|---|---|
| 0 | 1 | `<s>` | 403 | 403 | 1 | `<s>` | 403 | 403 |
| 1 | 403 | `▁Once` | 407 | 407 | 410 | `▁` | 447 | 447 |
| 2 | 407 | `▁upon` | 261 | 261 | 447 | `A` | 416 | 416 |
| 3 | 261 | `▁a` | 378 | 378 | 262 | `▁s` | 423 | 423 |
| 4 | 378 | `▁time` | 432 | 432 | 423 | `m` | 388 | 388 |
| 5 | 432 | `,` | 383 | 383 | 388 | `all` | 268 | 268 |
| 6 | 383 | `▁there` | 286 | 286 | 268 | `▁b` | 414 | 414 |
| 7 | 286 | `▁was` | 261 | 261 | 420 | `r` | 309 | 309 |
| 8 | 261 | `▁a` | 376 | 376 | 327 | `ow` | 416 | 416 |
| 9 | 376 | `▁little` | 298 | 298 | 416 | `n` | 400 | 400 |
| 10 | 298 | `▁g` | 315 | 315 | 400 | `▁do` | 428 | 428 |
| 11 | 315 | `ir` | 421 | 421 | 428 | `g` | 395 | 395 |
| 12 | 421 | `l` | 395 | 395 | 286 | `▁was` | 261 | 261 |
| 13 | 395 | `▁named` | 317 | 317 | 278 | `▁l` | 347 | 347 |
| 14 | 317 | `▁Lily` | 426 | 426 | 347 | `oo` | 433 | 433 |
| 15 | 426 | `.` | 338 | 338 | 433 | `k` | 299 | 299 |

At the last position these are the six highest RTL logits, compared at the same vocabulary indices. Dequantization multiplies the signed dot product by the row and embedding scales.

| Input | ID | Piece | Integer logit | Dequantized | FP32 | Difference |
|---|---|---|---|---|---|---|
| A | 338 | `▁She` | 20802 | 17.6212063 | 17.4565201 | +0.1646862 |
| A | 385 | `▁One` | 17555 | 14.8706989 | 14.7380667 | +0.1326323 |
| A | 317 | `▁Lily` | 16404 | 13.8956957 | 13.8855963 | +0.0100994 |
| A | 342 | `▁They` | 13971 | 11.8347206 | 11.7849979 | +0.0497227 |
| A | 405 | `▁Timmy` | 13365 | 11.3213844 | 11.2950344 | +0.0263500 |
| A | 359 | `▁I` | 13169 | 11.1553535 | 11.1632204 | -0.0078669 |
| B | 299 | `ing` | 27370 | 17.8648338 | 17.7522812 | +0.1125526 |
| B | 417 | `i` | 13907 | 9.0773201 | 9.1571903 | -0.0798702 |
| B | 302 | `en` | 13584 | 8.8664923 | 8.9005499 | -0.0340576 |
| B | 387 | `▁for` | 12709 | 8.2953663 | 8.4081631 | -0.1127968 |
| B | 261 | `▁a` | 12572 | 8.2059441 | 8.1645517 | +0.0413923 |
| B | 426 | `.` | 11965 | 7.8097458 | 7.7932281 | +0.0165176 |

## Qwen2.5-7B readback

The projection fixture processes raw embedding row 200 and output channel 0 as one of 256 pairs. Each row below is a 128-bit RTL transfer, with lane 0 at the right. For seed 9973 join bytes `41 F7 FF` in low-to-high order. The signed result is `0xFFF741 − 2²⁴ = −2239`. This is a single 16-term dot.

| Seed | Local cycle | Destination | 128-bit word | Lane 0 |
|---|---|---|---|---|
| 9973 | 45 | 1 | `03F116BA03E58D2A0EF9926F09C91B41` | `41` |
| 9973 | 46 | 1 | `F1F20C13E4CDE21EF4FC00DA0C0AECF7` | `F7` |
| 9973 | 47 | 1 | `FFFF0000FFFFFF00FFFF00FF0000FFFF` | `FF` |
| 9974 | 45 | 1 | `0BA40601BE2DC31016E18EA39E3DCC50` | `50` |
| 9974 | 46 | 1 | `FFF11B081A0BF008F32203150711190C` | `0C` |
| 9974 | 47 | 1 | `FFFF00000000FF00FF00000000000000` | `00` |
| 9975 | 45 | 1 | `0AA9FDA7974D97DC3AE09BFA5C5E2E84` | `84` |
| 9975 | 46 | 1 | `03081410F905E7120E110B1402060C00` | `00` |
| 9975 | 47 | 1 | `00000000FF00FF000000000000000000` | `00` |
| 9976 | 45 | 1 | `A3ED839E2CB5B85A06DDA7D815D55B21` | `21` |
| 9976 | 46 | 1 | `1010FFC61EE011BAF2C5F0E1DDE0D107` | `07` |
| 9976 | 47 | 1 | `0000FFFF00FF00FFFFFFFFFFFFFFFF00` | `00` |

The host sign-extends each partial and accumulates over the entire K interval in INT64. The first four partials per interval are shown for orientation. The integer total includes the remaining groups. Multiply that total by both scales for that interval before summing.

| Seed | First four dots | Full interval sum | Activation scale | Weight scale | Contribution | FP64 |
|---|---|---|---|---|---|---|
| 9973 | `-2239 9883 -1829 -6318` | 36266 | 0.0004209984006 | 0.0003152682087 | 0.0048134923 | 0.0050117342 |
| 9974 | `3152 3346 754 249` | -14058 | 0.0004959707185 | 0.0003344918799 | -0.0023321966 | -0.0021714152 |
| 9975 | `132 -3262 10108 -279` | 21562 | 0.0004459891732 | 0.0003344918799 | 0.0032166139 | 0.0033036593 |
| 9976 | `1825 -4246 -7237 9089` | -15374 | 0.0004459891732 | 0.0002672090305 | -0.0018321555 | -0.0018230893 |

Sum of scaled contributions **0.0038657542**. FP64 reference **0.0043208889**. The last few digits of a hand calculation can vary with the printed scale precision.

[Measurements and reproduction](measurements.md) · [Decoder walkthrough](README.md) · [中文图解](README.zh-CN.md)
