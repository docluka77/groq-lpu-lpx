"""Export a trained ten-class INT8 program and check the two chips' output streams."""
import json
import re

import numpy as np
from sklearn.datasets import load_digits
from sklearn.linear_model import LogisticRegression
from sklearn.model_selection import train_test_split

import gen_llm_schedule_and_golden as isa


def check_outputs(out):
    expected = json.loads((out / "expected.json").read_text())
    trace = json.loads((out / "rtl_execution_trace.json").read_text())
    if [trace["chip0_halted_mask"], trace["chip1_halted_mask"]] != [255, 255]:
        raise ValueError("both chips must halt")
    observed = [[], []]
    for line in (out / "sim.log").read_text().splitlines():
        if not line.startswith("GROQ_IMAGE "):
            continue
        match = re.fullmatch(r"GROQ_IMAGE ([01]) ([a-fA-F0-9]{32})", line)
        if not match:
            raise ValueError(f"invalid or unknown score bits: {line}")
        chip, word = match.groups()
        lanes = bytes.fromhex(word)[::-1]
        observed[int(chip)].append([lane if lane < 128 else lane - 256 for lane in lanes])
    if [len(items) for items in observed] != [225, 225] or len(expected["cases"]) != 450:
        raise ValueError("each chip must emit exactly 225 image score vectors")
    exact = correct = 0
    for target, scores in zip(expected["cases"], observed[0] + observed[1]):
        exact += scores == target["scores"]
        correct += int(np.argmax(scores[:10])) == target["label"]
    summary = dict(images=450, logits_verified=4500, exact=exact, correct=correct,
                   software_correct=expected["software_correct"])
    (out / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
    print(summary)
    if exact != 450:
        raise ValueError("RTL classifier scores disagree with the quantized model")


def export_classifier(out):
    images, labels = load_digits(return_X_y=True)
    blocks = images.reshape(-1, 4, 2, 4, 2)
    features = np.rint(blocks.sum(axis=(2, 4)) / 16).astype(int).reshape(-1, 16)
    features[:, 15] = 4  # Constant bias feature
    train, test = train_test_split(np.arange(len(labels)), test_size=0.25,
                                   random_state=1701, stratify=labels)
    classifier = LogisticRegression(fit_intercept=False, solver="lbfgs",
                                    max_iter=1000, random_state=1701)
    classifier.fit(features[train], labels[train])
    weights = np.rint(classifier.coef_ * 3).astype(int).T
    scores = features[test] @ weights
    if np.max(np.abs(scores)) > 127 or np.max(np.abs(weights)) > 127:
        raise ValueError("the model exceeds the signed INT8 output range")

    def padded(values):
        return list(map(int, values)) + [0] * 6

    records = [dict(id=int(index), label=int(labels[index]), scores=padded(row))
               for index, row in zip(test, scores)]
    expected = dict(train=len(train), cases=records, weights=weights.tolist(),
                    software_correct=int(sum(scores.argmax(axis=1) == labels[test])))
    (out / "expected.json").write_text(json.dumps(expected))

    for chip in range(2):
        indices = test[chip * 225:(chip + 1) * 225]
        rom = [[isa.pack_vliw_144(target_slice=sl, trace_tag=pc) for pc in range(500)]
               for sl in range(8)]

        def emit(pc, sl, **fields):
            rom[sl][pc] = isa.pack_vliw_144(target_slice=sl, trace_tag=pc, **fields)

        for row in range(16):
            emit(1 + row, isa.SLICE_MEM_W, mem_op=isa.MEM_READ_EAST,
                 mem_base_addr=row, dst_stream=4)
            emit(5 + row, isa.SLICE_MXM_W, mxm_op=isa.MXM_LOAD_WEIGHT_B0,
                 src_stream_b=4, imm16=row)
        for sample in range(len(indices)):
            cycle = 24 + 2 * sample
            emit(cycle, isa.SLICE_MEM_W, mem_op=isa.MEM_READ_EAST,
                 mem_base_addr=32 + sample, dst_stream=0)
            emit(cycle + 3, isa.SLICE_MXM_W, mxm_op=isa.MXM_ACCUM_CLEAR)
            emit(cycle + 4, isa.SLICE_MXM_W, mxm_op=isa.MXM_SYSTOLIC_EXEC,
                 src_stream_a=0, dst_stream=1, dst_dir_west=0)
        for sl in range(8):
            emit(490, sl, icu_op=isa.ICU_HALT)
            (out / f"chip{chip}_imem_s{sl}.hex").write_text("\n".join(rom[sl]) + "\n")
        with (out / f"chip{chip}_sram_preload.txt").open("w") as stream:
            for row in range(16):
                print(0, row, isa.pack_vec128_hex(padded(weights[row])), file=stream)
            for offset, index in enumerate(indices):
                print(0, 32 + offset, isa.pack_vec128_hex(features[index]), file=stream)
