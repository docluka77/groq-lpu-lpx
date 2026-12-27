"""Assemble a shared 256-cycle, eight-slot linear32 program (144 bits/slot)."""
from pathlib import Path
import sys

if __package__:
    from . import groq_deterministic_compiler as isa
else:
    import groq_deterministic_compiler as isa


def linear_image():
    image = [isa.GroqVliwInstr() for _ in range(256 * 8)]

    def issue(pc, slot, **fields):
        i = 8 * pc + slot
        if not image[i].is_nop():
            raise ValueError(f"slice collision at {pc}/{slot}")
        image[i] = isa.GroqVliwInstr(target_slice=slot, **fields)

    for r in range(16):
        issue(r, isa.SLICE_MEM_W, mem_op=isa.RTL_MEM_READ_EAST, dst_stream=2, mem_base_addr=r)
        issue(r + 4, isa.SLICE_MXM_W, mxm_op=isa.RTL_MXM_LOAD_WEIGHT_B0, src_stream_b=2, imm16=r)
    for i in range(48):
        row, plane = divmod(i, 3)
        t = 32 + 4 * i
        issue(t, isa.SLICE_MEM_W, mem_op=isa.RTL_MEM_READ_EAST, dst_stream=2, mem_base_addr=16 + row)
        issue(t + 3, isa.SLICE_MXM_W, mxm_op=isa.RTL_MXM_ACCUM_CLEAR)
        issue(t + 4, isa.SLICE_MXM_W, mxm_op=isa.RTL_MXM_SYSTOLIC_EXEC, src_stream_a=2,
              dst_stream=1, dst_dir_west=1)
        # PREC_ACC_BYTE transfers three bytes, sufficient for 16 signed INT8 products.
        issue(t + 7, isa.SLICE_VXM, vxm_op=isa.RTL_VXM_QUANT_CLIP, prec_mode=7,
              src_stream_a=17, dst_stream=3, dst_dir_west=1, imm16=(8 + plane) << 5)
        issue(t + 11, isa.SLICE_NIM, nim_op=isa.RTL_NIM_TX_CHIP2CHIP, src_stream_a=19, imm16=1)
        # Each epoch drains before the next one reuses the same 48 return rows.
        issue(t + 23, isa.SLICE_MEM_E, mem_op=isa.RTL_MEM_WRITE_EAST, mem_base_addr=i)
        issue(t + 24, isa.SLICE_MEM_E, mem_op=isa.RTL_MEM_READ_WEST, mem_base_addr=i,
              dst_stream=15, dst_dir_west=1)
    return image


def emit_linear(out):
    words = linear_image()
    (out / "linear.hex").write_text("".join(w.to_hex36() + "\n" for w in words))
    print("linear32 active slots", sum(not w.is_nop() for w in words))


if __name__ == "__main__":
    emit_linear(Path(sys.argv[1]))
