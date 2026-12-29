# Model execution measurements

[English guide](README.md) · [中文图解](README.zh-CN.md) · [PDF](decoder-atlas.pdf) · [Pinned design](https://github.com/docluka77/groq-lpu-lpx/tree/76c12f147dd09ace9363447ae41366991a01dcf5) · [Instruction and tensor samples](trace.md)

These runs exercise this repository’s RTL at [`76c12f1`](https://github.com/docluka77/groq-lpu-lpx/tree/76c12f147dd09ace9363447ae41366991a01dcf5). They use real checkpoint data and simulated interfaces. No cycle figure below includes compiler time, model loading, host logic between tests or a board measurement. An eight-chip test instantiates eight logical chips. No measured silicon frequency, power, tokens/s or production sign-off follows from these counts.

## Scope and setup

VCS X-2025.06-SP1 (64-bit), UVM 1.2, Ubuntu 24.04 on WSL 2. CPU only, one logical CPU (13), one worker and one thread per numerical library. VCS warned that the WSL kernel was unsupported. The completed simulations below were checked against their test verdicts and readbacks. These targeted cases do not cover the full project regression.

* **Native core** — three successful executions and two deliberate fault cases. The five blocks run in one native invocation for each full sequence. In the split test a second program runs after the prefix with KV contents preserved. [Manifest](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/uvm_tb/vcs/native_layer/tests.tsv) · [RTL](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/rtl/groq_native_cluster.sv) · [Dense oracle](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/uvm_tb/vcs/full_layer_vliw/check.py)
* **Vocabulary head** — two separate eight-chip simulations with actual native outputs and a host normalization step. Each returns 16 × 512 signed logits. The same test seed sets backpressure in both cases. [Head test](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/uvm_tb/vcs/stories_head/tb.sv)
* **Layer 0 projections** — ten programmable-cluster runs spanning six checkpoints. An INT8-only build option applies to these runs. The host reconstructs dot products, reduces K and compares with FP64. [Input layout](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/uvm_tb/vcs/layer0_inputs.py) · [Readback checks](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/uvm_tb/vcs/layer0_readback.py)

The separate program and readback unit suites also passed 12 tests. All counts below refer to positive simulations unless explicitly labeled.

## Native runs

| Seed | Sequence | Commands | Tiles | Head queries | Fires | Commits | Output words | Stalls | Busy cycles | KV reads | KV writes |
|---|---|---|---|---|---|---|---|---|---|---|---|
| 9710 | A | 20343 | 115 | 640 | 44160 | 44160 | 256 | 63 | 83946 | 5440 | 320 |
| 9711 | A split | 20606 | 230 | 640 | 88320 | 88320 | 256 | 64 | 145856 | 5440 | 320 |
| 9712 | B | 20343 | 115 | 640 | 44160 | 44160 | 256 | 63 | 83946 | 5440 | 320 |

The host stages input IDs, parameters and program images. The [testbench](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/uvm_tb/vcs/native_layer/tb.sv) holds output ready low every fifth busy cycle. A transfer here is one chip handshake. The 256 output words are 128 bits each. The first table counts busy time through completion. The next table uses the observed first and last issued instructions inside each interval. A program’s final busy cycle can fall after its last instruction.

| A program | Rows | Sparse words | First issue | Last issue | Busy cycles | Reads | Writes | Prefix reads in append |
|---|---|---|---|---|---|---|---|---|
| full | 20343 | 104110 | 1 | 83945 | 83946 | 5440 | 320 | — |
| prefix | 18788 | 96183 | 1 | 82285 | 82286 | 4800 | 300 | — |
| append | 1818 | 9205 | 82287 | 145855 | 63570 | 640 | 20 | 600 |

For a full pass, 5 × 8 × (1 + … + 16) = 5,440 reads. Append reads 5 × 8 × 16 = 640 entries, of which 600 come from earlier positions. Only 20 entries are written. The 115 fixed-size tiles in the append still issue 44,160 chip transfers. This experiment shows KV reuse and its current cost. It does not compare a stream of arbitrary-length decodes.

The cold append (9713) produced the expected `KV_HISTORY` failure. Removing EXP (9714) produced `NO_DENOM`. These controls test rejection and are excluded from all accuracy statistics.

<a name="layers"></a>
## Layer comparisons

The dense integer oracle constructs Q12 tensors directly, without the RTL tile layout. Each positive run matches 5 × 16 × 1,284 = 102,720 stage coordinates, 5 × 16 × 8 × 33 = 21,120 attention fields (including masked zeros), and 16 × 64 = 1,024 output coordinates. The total **374,592** across three runs includes the repeat of A and the separate readout check. It does not count independent prompts. The A traces match by (block, stage, position, part) even though the file order differs.

Additional event checks per run compare all issued slots against the compiled image, 1,840 active 32-wide returns against packed W8 products, 5,440 KV reads against earlier writes, 3,840 rotary pairs, 640 head states and 13,760 SwiGLU coordinates. These checks overlap tensor comparisons. In the split run the matrix check excludes inactive row returns.

For stages 1–12, divide signed RTL values by 4096. Flatten each tensor over all 16 positions. Cosine is the normalized inner product, RMSE is the square root of mean squared error and max is the largest absolute error. The teacher uses FP32 operators and original weights. Values for the two prompts are reported separately.

| Block | A residual cosine | B residual cosine | A history lanes / 64 | B history lanes / 64 | A changed by Down / 1024 | B changed by Down / 1024 |
|---|---|---|---|---|---|---|
| 0 | 0.99984733 | 0.99982719 | 64 | 64 | 1024 | 1022 |
| 1 | 0.99982725 | 0.99981505 | 64 | 64 | 1024 | 1023 |
| 2 | 0.99981100 | 0.99978606 | 64 | 64 | 1024 | 1024 |
| 3 | 0.99978947 | 0.99973600 | 64 | 64 | 1024 | 1024 |
| 4 | 0.99958221 | 0.99949063 | 64 | 64 | 1024 | 1024 |

History lanes compare position 15 against using only its own V. The Down count compares the final residual with the earlier attention skip at every position. The `probability` rows compare RTL factors divided by the denominator to the FP32 teacher. For `softmax_same_scores` only, the reference uses the captured integer scores divided by 2²⁴√8 with the causal mask reapplied, followed by FP64 softmax. This local comparison excludes upstream projection error.

### Block 0

| Stage or diagnostic | A cosine | A RMSE | A max | B cosine | B RMSE | B max |
|---|---|---|---|---|---|---|
| `rms_attention` | 0.999999925 | 0.0007640607 | 0.004280567 | 0.999999924 | 0.0008200433 | 0.004162312 |
| `qkv` | 0.999992086 | 0.015512 | 0.127305 | 0.999992506 | 0.01673119 | 0.1390328 |
| `rope_qkv` | 0.999992088 | 0.01551034 | 0.1273623 | 0.999992509 | 0.01672821 | 0.1387675 |
| `kv` | 0.999995483 | 0.0113743 | 0.07890797 | 0.999994500 | 0.01233552 | 0.1140709 |
| `attention` | 0.999911391 | 0.004556936 | 0.03287059 | 0.999880459 | 0.005171096 | 0.02858461 |
| `o` | 0.999871707 | 0.002852936 | 0.01565009 | 0.999865548 | 0.002945145 | 0.01472223 |
| `skip` | 0.999966600 | 0.00285244 | 0.01575255 | 0.999962695 | 0.002947639 | 0.01483545 |
| `rms_ffn` | 0.999966570 | 0.004515537 | 0.01931918 | 0.999964222 | 0.004730917 | 0.02103031 |
| `gate_up` | 0.999951430 | 0.006073052 | 0.03169036 | 0.999957481 | 0.006372688 | 0.03923189 |
| `swiglu` | 0.999933509 | 0.00250768 | 0.04998374 | 0.999932269 | 0.002719217 | 0.03756332 |
| `down` | 0.999521968 | 0.009435708 | 0.05877236 | 0.999514144 | 0.01001076 | 0.05877236 |
| `residual` | 0.999847329 | 0.009672679 | 0.05661261 | 0.999827186 | 0.01017229 | 0.05915785 |
| `probability` | 0.999918578 | 0.002231315 | 0.02247709 | 0.999912958 | 0.002489538 | 0.03256673 |
| `softmax_same_scores` | 0.999994991 | 0.0005528787 | 0.003809605 | 0.999996264 | 0.0005148316 | 0.00399211 |

### Block 1

| Stage or diagnostic | A cosine | A RMSE | A max | B cosine | B RMSE | B max |
|---|---|---|---|---|---|---|
| `rms_attention` | 0.999859196 | 0.021173 | 0.1343248 | 0.999881340 | 0.02107798 | 0.1091723 |
| `qkv` | 0.999944707 | 0.05559038 | 0.321291 | 0.999958597 | 0.053396 | 0.3780918 |
| `rope_qkv` | 0.999944732 | 0.05557789 | 0.3211994 | 0.999958594 | 0.05339735 | 0.3780079 |
| `kv` | 0.999952382 | 0.0479596 | 0.3211994 | 0.999971288 | 0.0409307 | 0.3249149 |
| `attention` | 0.999661430 | 0.009316363 | 0.03635681 | 0.999489279 | 0.01123417 | 0.05252534 |
| `o` | 0.999676013 | 0.004583356 | 0.01727351 | 0.999540803 | 0.005399205 | 0.02464628 |
| `skip` | 0.999856094 | 0.01068275 | 0.06368464 | 0.999828176 | 0.01124491 | 0.06368464 |
| `rms_ffn` | 0.999865246 | 0.01170929 | 0.04029429 | 0.999849625 | 0.01241955 | 0.04449886 |
| `gate_up` | 0.999808676 | 0.01382716 | 0.07239234 | 0.999814973 | 0.0141894 | 0.06099084 |
| `swiglu` | 0.999620810 | 0.006475647 | 0.04535353 | 0.999600773 | 0.007181168 | 0.06118619 |
| `down` | 0.999405025 | 0.01061466 | 0.04335544 | 0.999485218 | 0.01072264 | 0.04461867 |
| `residual` | 0.999827251 | 0.01415687 | 0.0666759 | 0.999815047 | 0.01472567 | 0.06987017 |
| `probability` | 0.999682359 | 0.004626289 | 0.0412079 | 0.999808888 | 0.004009612 | 0.04491661 |
| `softmax_same_scores` | 0.999995315 | 0.0005614377 | 0.003714429 | 0.999997731 | 0.0004367387 | 0.003352552 |

### Block 2

| Stage or diagnostic | A cosine | A RMSE | A max | B cosine | B RMSE | B max |
|---|---|---|---|---|---|---|
| `rms_attention` | 0.999838471 | 0.02242803 | 0.1069659 | 0.999842061 | 0.02282909 | 0.1010011 |
| `qkv` | 0.999962650 | 0.03378693 | 0.2664795 | 0.999944870 | 0.03948165 | 0.3257504 |
| `rope_qkv` | 0.999962661 | 0.03378204 | 0.2667274 | 0.999944864 | 0.03948371 | 0.3258753 |
| `kv` | 0.999971143 | 0.02655387 | 0.2667274 | 0.999949540 | 0.03077991 | 0.2786856 |
| `attention` | 0.999565879 | 0.01111818 | 0.08671659 | 0.999270624 | 0.01201203 | 0.06225148 |
| `o` | 0.999589490 | 0.00622109 | 0.02488422 | 0.999304590 | 0.006850978 | 0.02759281 |
| `skip` | 0.999835122 | 0.01558031 | 0.07753319 | 0.999802469 | 0.01644599 | 0.07753319 |
| `rms_ffn` | 0.999827272 | 0.01433327 | 0.06097648 | 0.999794843 | 0.01541674 | 0.05843195 |
| `gate_up` | 0.999777156 | 0.01575256 | 0.08274436 | 0.999763110 | 0.01662939 | 0.07568134 |
| `swiglu` | 0.999547345 | 0.008884938 | 0.1322551 | 0.999543824 | 0.009076272 | 0.09462643 |
| `down` | 0.999238030 | 0.01568023 | 0.08487487 | 0.999143814 | 0.01530937 | 0.07822776 |
| `residual` | 0.999810995 | 0.01965761 | 0.09702873 | 0.999786059 | 0.01998461 | 0.09702873 |
| `probability` | 0.999657054 | 0.004346279 | 0.04915211 | 0.999611260 | 0.004727359 | 0.04628111 |
| `softmax_same_scores` | 0.999994002 | 0.0005748327 | 0.003722314 | 0.999993988 | 0.0005879144 | 0.003876004 |

### Block 3

| Stage or diagnostic | A cosine | A RMSE | A max | B cosine | B RMSE | B max |
|---|---|---|---|---|---|---|
| `rms_attention` | 0.999836159 | 0.0231749 | 0.1039064 | 0.999816995 | 0.02501867 | 0.104599 |
| `qkv` | 0.999970176 | 0.03544018 | 0.2339935 | 0.999936130 | 0.05258313 | 0.4445648 |
| `rope_qkv` | 0.999970173 | 0.03544195 | 0.2337494 | 0.999936127 | 0.0525841 | 0.4444447 |
| `kv` | 0.999974229 | 0.02902072 | 0.2044349 | 0.999934935 | 0.04028319 | 0.3163414 |
| `attention` | 0.999725545 | 0.01247588 | 0.05523133 | 0.999511289 | 0.01453274 | 0.1286221 |
| `o` | 0.999667455 | 0.009115463 | 0.04236633 | 0.999545293 | 0.01037061 | 0.05779433 |
| `skip` | 0.999841885 | 0.02151242 | 0.1171345 | 0.999799289 | 0.02262305 | 0.1171345 |
| `rms_ffn` | 0.999829869 | 0.0161826 | 0.06051475 | 0.999770268 | 0.01828726 | 0.08494997 |
| `gate_up` | 0.999794097 | 0.01781977 | 0.09580487 | 0.999747665 | 0.01981472 | 0.0966531 |
| `swiglu` | 0.999521498 | 0.01221545 | 0.1145545 | 0.999331750 | 0.01355376 | 0.1241441 |
| `down` | 0.999252418 | 0.02002335 | 0.0873245 | 0.998964517 | 0.02161696 | 0.1081809 |
| `residual` | 0.999789472 | 0.02894719 | 0.1173857 | 0.999735996 | 0.02912293 | 0.1339979 |
| `probability` | 0.999742962 | 0.003606521 | 0.04107527 | 0.999651665 | 0.004718039 | 0.06245694 |
| `softmax_same_scores` | 0.999993508 | 0.0005727063 | 0.003917714 | 0.999995467 | 0.0005382155 | 0.003429873 |

### Block 4

| Stage or diagnostic | A cosine | A RMSE | A max | B cosine | B RMSE | B max |
|---|---|---|---|---|---|---|
| `rms_attention` | 0.999802212 | 0.02411262 | 0.08934486 | 0.999752299 | 0.0271875 | 0.1154994 |
| `qkv` | 0.999961507 | 0.02809719 | 0.2034812 | 0.999937978 | 0.03411056 | 0.2832279 |
| `rope_qkv` | 0.999961510 | 0.0280963 | 0.2036905 | 0.999937978 | 0.03410972 | 0.2833014 |
| `kv` | 0.999958044 | 0.025633 | 0.2036905 | 0.999926251 | 0.03011243 | 0.2023487 |
| `attention` | 0.999159899 | 0.0153666 | 0.06897491 | 0.998643494 | 0.01961848 | 0.1341903 |
| `o` | 0.998933138 | 0.0166445 | 0.09662992 | 0.998178559 | 0.02130308 | 0.09662992 |
| `skip` | 0.999716617 | 0.03436879 | 0.1363205 | 0.999620957 | 0.03736762 | 0.134762 |
| `rms_ffn` | 0.999728564 | 0.02328014 | 0.08719507 | 0.999608413 | 0.0271981 | 0.08817247 |
| `gate_up` | 0.999680709 | 0.02561957 | 0.1143063 | 0.999583816 | 0.0293659 | 0.1189758 |
| `swiglu` | 0.999398429 | 0.02039959 | 0.1866825 | 0.999007737 | 0.02534981 | 0.2399178 |
| `down` | 0.999076452 | 0.03716954 | 0.2310615 | 0.998778511 | 0.04052842 | 0.1672741 |
| `residual` | 0.999582209 | 0.04938663 | 0.2241249 | 0.999490627 | 0.0533618 | 0.2145562 |
| `probability` | 0.999685032 | 0.003687009 | 0.03400859 | 0.999691909 | 0.004172536 | 0.04503823 |
| `softmax_same_scores` | 0.999991132 | 0.0006107683 | 0.003555305 | 0.999995123 | 0.000524435 | 0.003155284 |

## From the native output to the head

The host concatenates the 16 groups of four coordinates recorded at stage 14 for each position, checks them against stage 12 of block 4 and runs final RMSNorm. The head uses a tied embedding table. It applies one shared weight scale and a separate activation scale per row. The integer check compares every hardware logit against dense INT64 multiplication. The FP32 comparison below includes all 8,192 dequantized values per input. Top ID agreement is measured against FP32 predictions on fixed prefixes. It is neither corpus accuracy nor a perplexity estimate.

| Input | Source seed | Head seed | Logits | Transfers | Replays | Stalls | Head cycles | Top IDs | Cosine | RMSE | Max |
|---|---|---|---|---|---|---|---|---|---|---|---|
| A | 9710 | 8890 | 8192 | 6144 | 512 | 1537 | 10123 | 16/16 | 0.999916531 | 0.134893 | 0.5314515 |
| B | 9712 | 8890 | 8192 | 6144 | 512 | 1537 | 10123 | 16/16 | 0.999912214 | 0.1591752 | 0.5958785 |

On each accepted head transfer (`valid && take`), a passive monitor recorded tile, row, running best ID and 1,024 packed logit bits. Signed lane j occupies bits `32j+31 : 32j`, vocabulary ID `32 × tile + j`. The check verifies 256 unique (tile, row) pairs per run and recomputes the prefix argmax after each transfer. See the [predictions and logits](trace.md#logits).

## Layer 0 projection scope

Each fixture multiplies four raw embedding rows by the transpose of selected query-weight rows. Intervals below are inclusive. Original matrix dimensions are output rows × K. The floating reference uses the same selected columns. None of the six fixtures applies input RMSNorm, projection bias or the remaining layers. Metrics use all selected outputs after per-image rescaling. SQNR is 10 log₁₀ of the ratio of reference energy to squared error.

| Checkpoint | Original matrix | Rows × K tested | Embedding rows | Images | Cycles | Cosine | SQNR dB | Max error |
|---|---|---|---|---|---|---|---|---|
| stories15M.bin | 288 × 288 | 128 × 288 | 0…3 | 1 | 523 | 0.999866141 | 35.60655 | 0.002408681 |
| stories110M.bin | 768 × 768 | 64 × 768 | 0…3 | 1 | 623 | 0.999840570 | 34.80654 | 0.01775741 |
| qwen2.5-0.5b | 896 × 896 | 64 × 896 | 100…103 | 1 | 723 | 0.999975933 | 43.05975 | 0.001378113 |
| qwen2.5-1.5b | 1536 × 1536 | 64 × 1024 | 100…103 | 1 | 823 | 0.999952889 | 40.19625 | 0.002210686 |
| qwen2.5-3b | 2048 × 2048 | 64 × 2048 | 200…203 | 2 | 1646 | 0.999924062 | 38.14502 | 0.001443334 |
| qwen2.5-7b | 3584 × 3584 | 64 × 3584 | 200…203 | 4 | 2892 | 0.999990526 | 47.10545 | 0.0005496694 |

The ten runs return 26,880 words. Every three words encode sixteen signed 24-bit dots, giving 143,360 verified partials including padding. The host produces 2,816 interval sums and 1,792 outputs after merging intervals. First and last refer to the readback cycles inside each program. Total cycles include the rest of that program, excluding loading and host reduction.

| Checkpoint | Seed | K interval | Cycles | First | Last | Words | Partial dots | INT64 sums |
|---|---|---|---|---|---|---|---|---|
| stories15M.bin | 9901 | 0…287 | 523 | 45 | 518 | 1920 | 10240 | 512 |
| stories110M.bin | 9902 | 0…767 | 623 | 45 | 618 | 2304 | 12288 | 256 |
| qwen2.5-0.5b | 9903 | 0…895 | 723 | 45 | 718 | 2688 | 14336 | 256 |
| qwen2.5-1.5b | 9904 | 0…1023 | 823 | 45 | 818 | 3072 | 16384 | 256 |
| qwen2.5-3b | 9971 | 0…1023 | 823 | 45 | 818 | 3072 | 16384 | 256 |
| qwen2.5-3b | 9972 | 1024…2047 | 823 | 45 | 818 | 3072 | 16384 | 256 |
| qwen2.5-7b | 9973 | 0…1023 | 823 | 45 | 818 | 3072 | 16384 | 256 |
| qwen2.5-7b | 9974 | 1024…2047 | 823 | 45 | 818 | 3072 | 16384 | 256 |
| qwen2.5-7b | 9975 | 2048…3071 | 823 | 45 | 818 | 3072 | 16384 | 256 |
| qwen2.5-7b | 9976 | 3072…3583 | 423 | 45 | 418 | 1536 | 8192 | 256 |

## Reproduction

Use a clean checkout of the pinned source, a licensed VCS environment and Python with PyTorch, NumPy and SentencePiece. Use fresh output directories. Set `STORIES_MODEL` to the directory with the two checked checkpoint files. Set `GROQ_L0_INPUTS` to the local archive from [layer0_inputs.py](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/uvm_tb/vcs/layer0_inputs.py) and `GROQ_L0_SHA256` to its independently verified digest. The archive contains weight data and stays outside Git. The following commands run the standard native and projection checks.

```bash
export OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
python3 -B -m unittest uvm_tb.vcs.native_layer.test_program uvm_tb.vcs.test_layer0_readback
python3 -B uvm_tb/vcs/run.py native_layer --jobs 1 --out native-proof
python3 -B uvm_tb/vcs/run.py llm_largemodel_vcs llm_largemodel_3b7b     --mxm-int8-only --jobs 1 --out projection-proof
python3 -B uvm_tb/vcs/layer0_readback.py "$GROQ_L0_INPUTS" "$GROQ_L0_SHA256"     projection-proof/llm_largemodel_vcs projection-proof/llm_largemodel_3b7b
```

The native measurement added a passive observer to the [source list](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/uvm_tb/vcs/native_layer/sources.f) for the [issue ledger](trace.md#issue). The standard suite produces tensor traces. Its successful trace files matched the instrumented run byte for byte. The extra event logs and the bridge described below are experiment artifacts kept outside the repository.

The standalone [head generator](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/uvm_tb/vcs/stories_head/vectors.py) normally starts with a host prefill. For the measured bridge, use the following extraction instead. It uses the same [normalization helper](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/uvm_tb/vcs/full_layer_vliw/check.py) with ε = 10⁻⁵. Run from the checkout after the native checks.

```bash
PYTHONPATH="uvm_tb/vcs:${PYTHONPATH:-}" python3 -B - <<'PY'
from pathlib import Path
import json, os, torch
from stories_head.vectors import emit, read_assets
from full_layer_vliw.check import norm, parse
base = Path("native-proof/native_layer")
w, tokenizer = read_assets(Path(os.environ["STORIES_MODEL"]))
result = json.loads((base / "comparison.json").read_text())
for seed in ("9710", "9712"):
    trace = parse(next(base.glob("*_full_test_" + seed + "/trace.txt")))
    x = torch.tensor([[n for j in range(16) for n in trace[4,14,r,j]] for r in range(16)])
    assert all(x[r].tolist() == trace[4,12,r,0] for r in range(16))
    out = Path("head-" + seed)
    out.mkdir()
    emit(out, w, norm(x.float() / 4096, w["norm"], False), result[seed]["ids"])
PY
```

Compile top `tb_head` using [stories_head/sources.f](https://github.com/docluka77/groq-lpu-lpx/blob/76c12f147dd09ace9363447ae41366991a01dcf5/uvm_tb/vcs/stories_head/sources.f), VCS `-full64 -sverilog -timescale=1ns/1ps -ntb_opts uvm-1.2` and a distinct build directory. For each extracted image run its executable in a fresh directory with `+UVM_TESTNAME=head_test +ntb_random_seed=8890` and `+HEAD=` followed by the absolute path to its `head.hex`. Capturing the full logit matrix additionally requires the accepted-transfer observation described above. Host time between these simulations is unmeasured.

## SHA-256 receipts

Digests identify the exact inputs and observed files. Reordering records changes the trace digest even when the keyed values agree.

| Object | SHA-256 |
|---|---|
| stories260K.bin | `b0a507e7ad0f626624f17112325e66691f9076d622e1d3274d103d00299f2696` |
| tok512.model | `dfff07d929db979913f166ec94a6f5ecad4c70cfed8eb5c9cbe7e464455e46f5` |
| Six-model archive | `96d9c4dd565b62d229f82582eb5abb9a0eac8869793e0557ecfc5cf4b771c036` |
| 9710 native trace | `0d5e0ad50ff033bb25d1e3509a270fcd841ad9ba4ff0f7c7d262bce0e0493fbd` |
| 9711 native trace | `fe2026f92f38f04454ed71582b7a0574c3a17efadf0f24ea40d6fbbbb8977004` |
| 9712 native trace | `cc064715f48c12f37393597ea18748b4a0ae0b70e1f0a692f26a62a494954d63` |
| 9710 head.hex | `f58cfa044d0031753410169ee593e0c56b4c4da35ad9349db4cc6900696512c2` |
| 9710 head.logits | `8aecbe5d4db7ae0df3d34e925c7c13f58ccd1a4f0ae38af4def945ce5d1bb00c` |
| 9712 head.hex | `b167f054c7a06e2f8319b11efb0b79df20559952f054e59c434051c6b90e531b` |
| 9712 head.logits | `da897b3d07417510872b6975839562ddcaafb605f235e1722da9e5cb75f08c2a` |

### Program images

| Input | File | SHA-256 |
|---|---|---|
| A | `full.hex` | `66eedd1ba77b4048792b31f879861c0015fea616b7d7fa1ebd41f0ace3c416fb` |
| A | `prefix.hex` | `6e405b82fe9c2e3f4889a2ecdd1450f975667914d2f7515bb0731473c7ed8fe2` |
| A | `append.hex` | `ddfc86bb15d68f131bbacfa432ac2636dbbf4882cbe5056afe0e4d3e5e1f3bbb` |
| A | `linear.hex` | `2d73084c863e9a465e7e35129e89766dd00a9c460504b6ac3ad182932fcf8b57` |
| A | `parameters.hex` | `21aa6552579686e41fcd9378344b15a716d751ddba75c8d506b84804de3fd6ab` |
| A | `banked.hex` | `e1c896805f432367bb9152af7eab877336153ed221835105de3370479e02768d` |
| A | `tokens.hex` | `a6102c98db5594801c2787f7a8c1a0afc9d83215099317f623f1287bd80b3d18` |
| B | `full.hex` | `66eedd1ba77b4048792b31f879861c0015fea616b7d7fa1ebd41f0ace3c416fb` |
| B | `prefix.hex` | `6e405b82fe9c2e3f4889a2ecdd1450f975667914d2f7515bb0731473c7ed8fe2` |
| B | `append.hex` | `ddfc86bb15d68f131bbacfa432ac2636dbbf4882cbe5056afe0e4d3e5e1f3bbb` |
| B | `linear.hex` | `2d73084c863e9a465e7e35129e89766dd00a9c460504b6ac3ad182932fcf8b57` |
| B | `parameters.hex` | `21aa6552579686e41fcd9378344b15a716d751ddba75c8d506b84804de3fd6ab` |
| B | `banked.hex` | `e1c896805f432367bb9152af7eab877336153ed221835105de3370479e02768d` |
| B | `tokens.hex` | `031e1bfab691e67a79aed6926c200209d74c4b5f01f5fd9682da0f3aaa15e5a1` |

### Projection readback

| Seed | Interval sums in INT64, SHA-256 |
|---|---|
| 9901 | `dae90e9d2eb184334305146721f47a770259f97051b64f02e05f4ac4c2c37f53` |
| 9902 | `1f82bd1ea27fe4eafb4db77232883b8d46652db6084e9a889c099bc160b061d5` |
| 9903 | `f95a2af549eed19195176aa310db26ba18f92f1f7d49ee454dc029e7429d8cb5` |
| 9904 | `aa8c4a381338b5413b407a93f7c9136811a88f8dcbd1771f1150b7b95a3c1641` |
| 9971 | `aaa8afcab694af9c999f350f4fcd28e12f3d3654ceade9b8fcf9f49438c5a0ac` |
| 9972 | `cb6ea604db83eaa4b82cf2fb1c49677578f47f405a971ea2a6d9a52adb131db4` |
| 9973 | `16b1c5d1f78036c7e0c8555fadbee9d049aca8e146a02aa872daa64875646480` |
| 9974 | `f5a4b269db38f650a4e0b7a2e0f9ab14b5550acafa6622932c4a24390f05397d` |
| 9975 | `72a9225c4ad1ea3edacf62e2a8e8d47aa87b7b651819ead6bd714c3402d29cae` |
| 9976 | `60ef9dcaf70486ba3907f31cedd80463f5c234bca27817f93abdb955c4421090` |

| Checkpoint | Merged FP64 outputs, SHA-256 |
|---|---|
| stories15M.bin | `136fec1b20717ae146b80439a326a1b8b5511a12b1cad8865059c2c6d6989316` |
| stories110M.bin | `7240e830142be30f3f7e4dfad7912dc10e8fed5c717450ad50435de6094a7bbd` |
| qwen2.5-0.5b | `78d2f280f2cb3f8f4d3f25e72c1e3a25addae7b094ce8dcf038d960089b166fa` |
| qwen2.5-1.5b | `17b8ebc67004560ab83a369077ea4829ae9c8106e1efcb8185cc7eef999fee9a` |
| qwen2.5-3b | `59f82585f5f1a1c3ace6664ddd6534d03fb1da57c670cc4f8a1eed7fd1931857` |
| qwen2.5-7b | `a61d38622a5350ef8759fbe15065624f2b27d2ac4f504677d4a0e68168094872` |

[Back to the trace](trace.md) · [English guide](README.md) · [中文图解](README.zh-CN.md)
