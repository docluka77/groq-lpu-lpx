"""Compile the two-chip model once, run two embeddings, and compare every recorded tensor."""
import argparse
import json
import os
from pathlib import Path
import subprocess

from gen_llm_schedule_and_golden import build_model_tensors, export_all

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]


def compile_model(out, extra=()):
    manifest = REPO / "uvm_tb/vcs/groq_pc_program/sources.f"
    sources = []
    for line in manifest.read_text().splitlines():
        if line.startswith("+incdir+"):
            sources.append("+incdir+" + str(REPO / line[len("+incdir+"):]))
        elif line.startswith(("rtl/", "sram_ip/")):
            sources.append(str(REPO / line))
    command = ["vcs", "-full64", "-sverilog", "-timescale=1ns/1ps", "-cc",
               os.environ.get("VCS_CC", "gcc"), "-cpp", os.environ.get("VCS_CXX", "g++"),
               *extra, *sources, str(HERE / "tb_llm_inference_cluster.sv"),
               str(HERE / "tb_vcs_model_driver.sv"), "-top", "model_driver", "-o", "simv"]
    with (out / "compile.log").open("w") as log:
        subprocess.run(command, cwd=out, stdout=log, stderr=subprocess.STDOUT,
                       check=True, timeout=240)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", required=True, type=Path, help="unused run directory")
    parser.add_argument("--digits", action="store_true", help="run the trained ten-class UCI digits model (requires scikit-learn)")
    args = parser.parse_args()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=False)
    compile_model(out, ["+define+GROQ_DIGITS"] if args.digits else [])
    if args.digits:
        from digits_classifier import export_classifier, check_outputs
        export_classifier(out)
        with (out / "sim.log").open("w") as log:
            subprocess.run([str(out / "simv")], cwd=out, stdout=log,
                           stderr=subprocess.STDOUT, check=True, timeout=120)
        check_outputs(out)
        return
    finals = []
    for name in ("original", "changed"):
        case = out / name
        model = build_model_tensors()
        if name == "changed":
            model["x_embed"] = [-2,3,-1,2,0,2,-2,1,3,1,-3,2,1,-2,1,3]
        export_all(str(case), model)
        with (case / "sim.log").open("w") as log:
            subprocess.run([str(out / "simv")], cwd=case, stdout=log,
                           stderr=subprocess.STDOUT, check=True, timeout=120)
        trace = json.loads((case / "rtl_execution_trace.json").read_text())
        expected = json.loads((case / "golden_reference.json").read_text())["expected_hex"]
        final = expected["y_final_allreduce"]
        expected.update(chip1_y_final_mem_e=final, ecc_dut_y_final_mem_e=final)
        actual = trace["rtl_hex"]
        bad = [key for key in sorted(set(expected) | set(actual))
               if actual.get(key) != expected.get(key)]
        if bad or len(expected) != 21:
            raise ValueError(f"{name} has mismatched tensors: {bad}")
        if (trace["chip0_halted_mask"] != 255 or trace["chip1_halted_mask"] != 255
                or min(trace["chip0_c2c_flits_tx"], trace["chip1_c2c_flits_tx"],
                       trace["ecc_single_bit_corrected_reads"]) < 1
                or any(trace[k] for k in ("cluster_collision_fault", "cluster_c2c_crc_err",
                                          "ecc_double_bit_errors", "stream_mismatch_vs_ecc_dut"))):
            raise ValueError(f"{name} did not complete cleanly")
        finals.append(final)
        print(f"{name} passed {len(expected)} tensor comparisons in {trace['total_exec_cycles']} cycles", flush=True)
    if finals[0] == finals[1]:
        raise ValueError("changed embedding must change the output")


if __name__ == "__main__":
    main()
