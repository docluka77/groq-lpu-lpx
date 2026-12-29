"""Lower Stories260K into eight lockstep ICU slots. No layer command interpreter."""
import argparse
import json
import os
from pathlib import Path

import sentencepiece as sp
from hashlib import sha256

if __package__:
    from . import groq_deterministic_compiler as isa
    from .groq_full_layer import parameters, TOKENIZER_SHA, PROMPT
    from .groq_linear_vliw import emit_linear
else:
    import groq_deterministic_compiler as isa
    from groq_full_layer import parameters, TOKENIZER_SHA, PROMPT
    from groq_linear_vliw import emit_linear

# MEM row = file:4 | layer:3 | token:4 | vector index:5.
X, A, QKV, KV, FF, DOWN, EMB, SCALE, PEAK, PACKED, SCORES, MASS, CTX, DOTS, ZERO, SUM = range(16)
Q12 = isa.RTL_PREC_Q12


def address(file, layer=0, token=0, vec=0):
    if not (0 <= file < 16 and 0 <= layer < 5 and 0 <= token < 16 and 0 <= vec < 32):
        raise ValueError((file, layer, token, vec))
    return (file << 12) | (layer << 9) | (token << 5) | vec


def word(slot, **fields):
    return isa.GroqVliwInstr(target_slice=slot, **fields)


def assemble(first, stop):
    if not 0 <= first < stop <= 16:
        raise ValueError("invalid absolute KV window")
    rows = range(first, stop)
    code = []
    layer = 0

    def emit(*ops):
        bundle = [isa.GroqVliwInstr() for _ in range(8)]
        for op in ops:
            if bundle[op.target_slice].pack144():
                raise ValueError("two writes to the same slice slot")
            bundle[op.target_slice] = op
        code.append(bundle)

    # The producer issues once. Its ICU field delays only the following row.
    def wait_ticks(ticks):
        if not ticks:
            return
        if not code or not 1 <= ticks <= 65535:
            raise ValueError("delay outside 16-bit interval")
        for slot, op in enumerate(code[-1]):
            if op.icu_op or op.nop_delay_cnt:
                raise ValueError("occupied ICU field")
            op.target_slice = slot
            op.icu_op = isa.RTL_ICU_NOP_DELAY
            op.nop_delay_cnt = ticks

    def mark(stage):
        # Passive UVM trace annotation. Hardware never interprets stage tags.
        emit(word(5, trace_tag=(layer << 8) | stage))

    def vector(op, r, src, dest, i, n=16, aux=0, swap=False):
        emit(word(1, mem_op=isa.RTL_MEM_READ_EAST, mem_base_addr=address(src, layer, r, i),
                  mem_stride=aux, vec_length=n, dst_stream=2),
             word(2, sxm_op=isa.RTL_SXM_BUTTERFLY_SWAP if swap else isa.RTL_SXM_PASSTHROUGH, src_stream_a=2, dst_stream=3, sxm_shift_amt=int(swap)),
             word(3, vxm_op=op, prec_mode=Q12, src_stream_a=3, dst_stream=4),
             word(7, mem_op=isa.RTL_MEM_WRITE_EAST, src_stream_a=4,
                  mem_base_addr=address(dest, layer, r, i), mem_stride=aux, vec_length=n))

    def rms(second):
        for r in rows:
            for i in range(4):
                vector(isa.RTL_VXM_REDUCE_SUM, r, X, SUM, i)
        # Root writes at +11. The first divide samples at +3 after
        # issue. Each additional token hides four clocks of this gap.
        wait_ticks(max(0, 12 - 4 * len(rows)))
        for r in rows:
            for i in range(4):
                vector(isa.RTL_VXM_RMSNORM_RED, r, X, A, i, aux=int(second))
        wait_ticks(11)
        mark(8 if second else 1)

    def project(start, dst, cols, width=64):
        for op, dest in [(isa.RTL_VXM_MAX_ELEM, PEAK), (isa.RTL_VXM_QUANT_CLIP, PACKED)]:
            for r in rows:
                for k in range(0, width, 16):
                    vector(op, r, A, dest, k//16, min(16, width-k))
            # Peak is read at the divider input (+3), not at CLIP issue.
            # Even a single row gets a full cycle after its last MAX write.
            if dest == PACKED:
                wait_ticks(11)
        for part in range((width+63)//64):
            for col in range(cols):
                tile = start + part*cols + col
                emit(word(1, mem_op=isa.RTL_MEM_READ_EAST, mem_base_addr=address(PACKED,layer,0,tile),
                          mem_stride=part, dst_stream=2),
                     word(4, mxm_op=isa.RTL_MXM_SYSTOLIC_EXEC, src_stream_a=2, dst_stream=4),
                     word(7, mem_op=isa.RTL_MEM_WRITE_EAST, mem_base_addr=address(dst,layer,0,col), src_stream_a=4))

    def add(src, marker):
        for r in rows:
            for i in range(4):
                vector(isa.RTL_VXM_VADD, r, src, X, i)
        wait_ticks(3)
        mark(marker)

    emit(word(1, mem_op=isa.RTL_MEM_STRIDE_CFG, mem_base_addr=first, vec_length=stop))
    for r in rows:
        for i in range(4):
            vector(isa.RTL_VXM_VADD, r, EMB, X, i)
    # Four independent vectors per token hide the embedding writeback.
    for layer in range(5):
        rms(False)
        project(0, QKV, 4)
        mark(2)
        for r in rows:
            for i in range(6):
                vector(isa.RTL_VXM_VFMA, r, QKV, QKV, i, swap=True)
        wait_ticks(3)
        mark(3)
        for r in rows:
            for h in range(4):
                emit(word(1, mem_op=isa.RTL_MEM_READ_EAST, mem_base_addr=address(QKV,layer,r,h), dst_stream=2),
                     word(7, mem_op=isa.RTL_MEM_WRITE_EAST, mem_base_addr=address(KV,layer,r,h), src_stream_a=2))
        mark(4)
        for r in rows:
            for h in range(8):
                for t in range(r+1):
                    vector(isa.RTL_VXM_REDUCE_SUM, r, KV, SCORES, t, 8, h)
                # Two wait ticks precede EXP. The last score
                # commits at +3. EXP consumes it after SXM, at issue +1.
                wait_ticks(2)
                vector(isa.RTL_VXM_SOFTMAX_EXP, r, SCORES, MASS, 0, r+1, h)
                # Mass commits at +3 and VMUL samples it at issue.
                wait_ticks(3)
                for lane in range(8):
                    vector(isa.RTL_VXM_VMUL, r, MASS, CTX, lane, r+1, h)
                # The final VMUL has captured V. Its denominator is read
                # at +3, before the next head can write new mass. Tagged
                # quotients can retire concurrently with the next QK.
        wait_ticks(11)  # Drain only before reading the complete context.
        mark(5)
        project(4, A, 2)
        mark(6)
        add(A, 7)
        rms(True)
        project(6, FF, 11)
        mark(9)
        for r in rows:
            for k in range(0, 172, 16):
                vector(isa.RTL_VXM_SWIGLU, r, FF, A, k//16, min(16, 172-k))
        wait_ticks(3)
        mark(10)
        project(17, DOWN, 2, 172)
        mark(11)
        add(DOWN, 12)
    for r in rows:
        for i in range(16):
            emit(word(7, mem_op=isa.RTL_MEM_READ_WEST, mem_base_addr=address(X,4,r,i),
                      dst_stream=15, dst_dir_west=1))
    emit(*(word(s, icu_op=isa.RTL_ICU_HALT) for s in range(8)))
    if len(code) > 32768:
        raise ValueError("IMEM depth exceeded")
    return code


def banked_image(words):
    """CFG v2. Keep 128-bit words intact except for the two replicated LUTs."""
    if len(words) != 25437:
        raise ValueError("expected five complete layers and 512 embeddings")
    layers = [words[i*3449:(i+1)*3449] for i in range(5)]
    table = layers[0][3192:]
    if any(layer[3192:] != table for layer in layers):
        raise ValueError("per-layer nonlinear tables cannot share SRAM")
    image = [word for start, end in ((0,2944),(2944,3128),(3128,3160),(3160,3192))
             for layer in layers for word in layer[start:end]]
    image.extend(words[17245:])
    image.extend(["0"*32]*(24576-len(image)))
    entries = [(int(word,16) >> shift) & 0xffffffff for word in table for shift in range(0,128,32)]
    if any(entries[1025:]):
        raise ValueError("nonzero sigmoid padding")
    image.extend(f"{value:032x}" for value in entries[:1025])
    return image


def compile_native(out, model, text=PROMPT):
    out.mkdir(exist_ok=True, parents=True)
    path = model / "tok512.model"
    if sha256(path.read_bytes()).hexdigest() != TOKENIZER_SHA:
        raise ValueError("unexpected tokenizer")
    tokenizer = sp.SentencePieceProcessor(model_file=str(path))
    ids = [tokenizer.bos_id()] + tokenizer.encode(text)
    if len(ids) < 16:
        raise ValueError("need BOS plus at least 15 tokens")
    (out/"tokens.hex").write_text("".join(f"{x:03x}\n" for x in ids[:16]))
    original = list(parameters(model/"stories260K.bin"))
    (out/"parameters.hex").write_text("\n".join(original)+"\n")
    (out/"banked.hex").write_text("\n".join(banked_image(original))+"\n")
    emit_linear(out)
    sizes = {}
    for name, first, stop in (("full",0,16), ("prefix",0,15), ("append",15,16)):
        code = assemble(first, stop)
        # Each cycle starts with a slot-0 write (also clears unused slots).
        count = 0
        with (out/f"{name}.hex").open("w") as stream:
            for pc, bundle in enumerate(code):
                for s, op in enumerate(bundle):
                    if s == 0 or op.pack144():
                        print(f"{8*pc+s:05x} {op.to_hex36()}",file=stream)
                        count += 1
        sizes[name] = [len(code), count]
    (out/"programs.json").write_text(json.dumps(sizes,indent=2)+"\n")
    print("native IMEM [rows, slot writes]",sizes)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("out",type=Path)
    parser.add_argument("--model",type=Path,default=os.getenv("STORIES_MODEL"),required="STORIES_MODEL" not in os.environ)
    parser.add_argument("--text",default=PROMPT)
    args=parser.parse_args()
    compile_native(args.out,args.model,args.text)
