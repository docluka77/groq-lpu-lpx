#!/usr/bin/env python3
"""
Groq LPU / LPX Portable Executable Binary Format (.gbin) Packer, Loader & Verifier.

Provides a production AOT (Ahead-of-Time) compiled model artifact format that
decouples the deterministic VLIW compiler from the host runtime / device driver:

  Binary Layout (Little-Endian):
    [0..3]     Magic: b"GBIN"
    [4..7]     Format version: uint32 (1)
    [8..11]    Header flags: uint32 (bit0=compressed_hw_loops, bit1=dual_mxm)
    [12..15]   Metadata JSON length (M bytes)
    [16..19]   Payload length (P bytes)
    [20..23]   CRC32 over (Metadata JSON || Payload)
    [24..24+M) UTF-8 JSON metadata (model config, overlay directory, cycle/IMEM stats)
    [24+M..)   Packed binary payload:
                 For each materialized overlay:
                   - 8 chips x 8 slices compressed 144-bit VLIW IMEM words (18 bytes/word)
                   - West & East SRAM quantized INT8 weight/activation pages (bank, row, 16B)
"""
from __future__ import annotations

import argparse
from dataclasses import dataclass
import json
from pathlib import Path
import struct
import sys
from typing import Dict, List, Tuple
import zlib
import numpy as np

REPO = Path(__file__).resolve().parents[1]
if str(REPO) not in sys.path:
    sys.path.insert(0, str(REPO))

from compiler.groq_assembler import disassemble_instr
from compiler.groq_deterministic_compiler import GroqVliwInstr
from compiler.groq_model_compiler import CompiledClusterBinary

GBIN_MAGIC = b"GBIN"
GBIN_VERSION = 1
HEADER_STRUCT = struct.Struct("<4sIIIII")


@dataclass
class GbinOverlayImage:
    name: str
    total_cycles: int
    imem_words: Dict[int, Dict[int, List[int]]]  # chip -> slice -> list[144b int]
    mem_w_pages: Dict[int, List[Tuple[int, int, bytes]]]  # chip -> [(bank, row, 16B)]
    mem_e_pages: Dict[int, List[Tuple[int, int, bytes]]]
    stats: Dict[str, object]


@dataclass
class GbinPackage:
    version: int
    flags: int
    crc32: int
    metadata: Dict[str, object]
    overlays: List[GbinOverlayImage]


def unpack144(w: int) -> GroqVliwInstr:
    """Decode a 144-bit packed VLIW integer into GroqVliwInstr matching rtl/groq_pkg.sv."""
    return GroqVliwInstr(
        target_slice=(w >> 140) & 0xF,
        icu_op=(w >> 136) & 0xF,
        mem_op=(w >> 132) & 0xF,
        sxm_op=(w >> 128) & 0xF,
        vxm_op=(w >> 124) & 0xF,
        mxm_op=(w >> 120) & 0xF,
        nim_op=(w >> 116) & 0xF,
        prec_mode=(w >> 112) & 0xF,
        src_stream_a=(w >> 107) & 0x1F,
        src_stream_b=(w >> 102) & 0x1F,
        dst_stream=(w >> 97) & 0x1F,
        dst_dir_west=(w >> 96) & 0x1,
        sync_mask=(w >> 88) & 0xFF,
        nop_delay_cnt=(w >> 72) & 0xFFFF,
        mem_base_addr=(w >> 56) & 0xFFFF,
        mem_stride=(w >> 48) & 0xFF,
        vec_length=(w >> 40) & 0xFF,
        sxm_shift_amt=(w >> 32) & 0xFF,
        imm16=(w >> 16) & 0xFFFF,
        trace_tag=w & 0xFFFF,
    )


def _pack_overlay(compiled: CompiledClusterBinary) -> Tuple[Dict[str, object], bytes]:
    buf = bytearray()
    imem_dir: Dict[str, List[int]] = {}
    for c in range(compiled.num_chips):
        slice_lens = []
        for s in range(8):
            words = [ins.pack144() for ins in compiled.compressed_imem[c][s]]
            slice_lens.append(len(words))
            buf.extend(struct.pack("<H", len(words)))
            for w in words:
                buf.extend(w.to_bytes(18, byteorder="little", signed=False))
        imem_dir[str(c)] = slice_lens

    w_counts = []
    e_counts = []
    for c in range(compiled.num_chips):
        w_items = sorted(compiled.mem_w_init.get(c, {}).items())
        e_items = sorted(compiled.mem_e_init.get(c, {}).items())
        w_counts.append(len(w_items))
        e_counts.append(len(e_items))
        buf.extend(struct.pack("<II", len(w_items), len(e_items)))
        for (bank, row), vec in w_items:
            raw = np.asarray(vec, dtype=np.int8).tobytes()
            if len(raw) != 16:
                raise ValueError(f"Expected 16-byte SRAM row, got {len(raw)}")
            buf.extend(struct.pack("<BH", int(bank), int(row)))
            buf.extend(raw)
        for (bank, row), vec in e_items:
            raw = np.asarray(vec, dtype=np.int8).tobytes()
            if len(raw) != 16:
                raise ValueError(f"Expected 16-byte SRAM row, got {len(raw)}")
            buf.extend(struct.pack("<BH", int(bank), int(row)))
            buf.extend(raw)

    ov_meta = dict(
        name=compiled.name,
        num_chips=compiled.num_chips,
        total_cycles=compiled.total_cycles,
        payload_bytes=len(buf),
        slice_imem_depths=imem_dir,
        mem_w_row_counts=w_counts,
        mem_e_row_counts=e_counts,
        stats=compiled.stats,
    )
    return ov_meta, bytes(buf)


def pack_gbin(
    out_path: Path,
    model_meta: Dict[str, object],
    overlays: List[CompiledClusterBinary],
    flags: int = 0x3,
) -> Dict[str, object]:
    """Pack one or more compiled 8-chip VLIW overlays into a CRC32-protected .gbin file."""
    ov_metas: List[Dict[str, object]] = []
    payload_parts: List[bytes] = []
    offset = 0
    for ov in overlays:
        om, blob = _pack_overlay(ov)
        om["payload_offset"] = offset
        offset += len(blob)
        ov_metas.append(om)
        payload_parts.append(blob)

    full_meta = dict(
        format="groq-lpu-gbin-v1",
        model=model_meta,
        num_overlays=len(overlays),
        overlays=ov_metas,
    )
    meta_bytes = json.dumps(full_meta, separators=(",", ":"), sort_keys=True).encode("utf-8")
    payload_bytes = b"".join(payload_parts)
    crc = zlib.crc32(meta_bytes)
    crc = zlib.crc32(payload_bytes, crc) & 0xFFFFFFFF

    header = HEADER_STRUCT.pack(GBIN_MAGIC, GBIN_VERSION, flags, len(meta_bytes), len(payload_bytes), crc)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_bytes(header + meta_bytes + payload_bytes)
    return dict(
        path=str(out_path),
        total_bytes=len(header) + len(meta_bytes) + len(payload_bytes),
        metadata_bytes=len(meta_bytes),
        payload_bytes=len(payload_bytes),
        crc32=f"0x{crc:08x}",
        num_overlays=len(overlays),
    )


def load_gbin(path: Path, verify_crc: bool = True) -> GbinPackage:
    """Load and verify a .gbin executable package."""
    raw = path.read_bytes()
    if len(raw) < HEADER_STRUCT.size:
        raise ValueError(f"Truncated .gbin file: {len(raw)} bytes")
    magic, version, flags, meta_len, payload_len, stored_crc = HEADER_STRUCT.unpack_from(raw, 0)
    if magic != GBIN_MAGIC:
        raise ValueError(f"Bad .gbin magic: {magic!r}")
    if version != GBIN_VERSION:
        raise ValueError(f"Unsupported .gbin version: {version}")
    expected_size = HEADER_STRUCT.size + meta_len + payload_len
    if len(raw) != expected_size:
        raise ValueError(f"Size mismatch: file={len(raw)}, expected={expected_size}")

    meta_bytes = raw[HEADER_STRUCT.size : HEADER_STRUCT.size + meta_len]
    payload = raw[HEADER_STRUCT.size + meta_len :]
    calc_crc = zlib.crc32(payload, zlib.crc32(meta_bytes)) & 0xFFFFFFFF
    if verify_crc and calc_crc != stored_crc:
        raise ValueError(f"CRC32 mismatch: stored=0x{stored_crc:08x} calc=0x{calc_crc:08x}")

    meta = json.loads(meta_bytes.decode("utf-8"))
    overlays: List[GbinOverlayImage] = []
    for om in meta["overlays"]:
        pos = int(om["payload_offset"])
        n_chips = int(om["num_chips"])
        imem_words: Dict[int, Dict[int, List[int]]] = {}
        for c in range(n_chips):
            imem_words[c] = {}
            for s in range(8):
                (n_words,) = struct.unpack_from("<H", payload, pos)
                pos += 2
                words = []
                for _ in range(n_words):
                    words.append(int.from_bytes(payload[pos : pos + 18], "little", signed=False))
                    pos += 18
                imem_words[c][s] = words
        mem_w_pages: Dict[int, List[Tuple[int, int, bytes]]] = {}
        mem_e_pages: Dict[int, List[Tuple[int, int, bytes]]] = {}
        for c in range(n_chips):
            w_cnt, e_cnt = struct.unpack_from("<II", payload, pos)
            pos += 8
            w_list = []
            for _ in range(w_cnt):
                bank, row = struct.unpack_from("<BH", payload, pos)
                pos += 3
                w_list.append((bank, row, payload[pos : pos + 16]))
                pos += 16
            e_list = []
            for _ in range(e_cnt):
                bank, row = struct.unpack_from("<BH", payload, pos)
                pos += 3
                e_list.append((bank, row, payload[pos : pos + 16]))
                pos += 16
            mem_w_pages[c] = w_list
            mem_e_pages[c] = e_list
        overlays.append(
            GbinOverlayImage(
                name=str(om["name"]),
                total_cycles=int(om["total_cycles"]),
                imem_words=imem_words,
                mem_w_pages=mem_w_pages,
                mem_e_pages=mem_e_pages,
                stats=dict(om.get("stats", {})),
            )
        )
    return GbinPackage(version=version, flags=flags, crc32=stored_crc, metadata=meta, overlays=overlays)


def main() -> None:
    ap = argparse.ArgumentParser(description="Inspect and verify Groq .gbin executable packages")
    ap.add_argument("gbin", type=Path, help="Path to .gbin file")
    ap.add_argument("--disasm", action="store_true", help="Disassemble first 12 instructions of chip0 slice1")
    args = ap.parse_args()
    pkg = load_gbin(args.gbin, verify_crc=True)
    summary = dict(
        file=str(args.gbin),
        version=pkg.version,
        crc32=f"0x{pkg.crc32:08x}",
        crc_verified=True,
        model=pkg.metadata.get("model", {}),
        num_overlays=len(pkg.overlays),
        overlays=[
            dict(
                name=ov.name,
                total_cycles=ov.total_cycles,
                max_imem_depth=max(len(w) for c in ov.imem_words.values() for w in c.values()),
                total_sram_rows=sum(len(v) for v in ov.mem_w_pages.values()) + sum(len(v) for v in ov.mem_e_pages.values()),
            )
            for ov in pkg.overlays
        ],
    )
    print(json.dumps(summary, indent=2))
    if args.disasm and pkg.overlays:
        print("\n--- Chip 0 Slice 1 (MEM_W) Disassembly Preview ---")
        for pc, w in enumerate(pkg.overlays[0].imem_words[0][1][:12]):
            print(f"  PC={pc:03d}: {disassemble_instr(unpack144(w))}")


if __name__ == "__main__":
    main()
