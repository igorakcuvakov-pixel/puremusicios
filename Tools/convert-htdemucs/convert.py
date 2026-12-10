"""Своя конвертация официального HTDemucs v4 (Meta) в Core ML — без STFT/ISTFT внутри (их считает приложение, vDSP).

    python -I convert.py --checkpoint <dir>/955717e8-8726e21a.th --out <dir> [--precision fp32|fp16]

Пишет <out>/htdemucs.mlpackage и <out>/conversion.json. Сеть не нужна.
"""
import argparse
import json
import platform
import sys
import time
from pathlib import Path

import numpy as np
import torch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import common  # noqa: E402


def snr_db(ref: np.ndarray, out: np.ndarray) -> float:
    err = float(np.sum((ref.astype(np.float64) - out.astype(np.float64)) ** 2))
    sig = float(np.sum(ref.astype(np.float64) ** 2))
    return float("inf") if err == 0 else 10 * np.log10(sig / err)


def fp16_weights(ml, ct):
    """Веса ≥ 2048 элементов → fp16 + constexpr_cast в fp32: файл вдвое меньше, счёт остаётся fp32."""
    from coremltools.converters.mil import Builder as mb
    from coremltools.converters.mil.mil import types

    prog = ml._mil_program
    replaced = 0
    for func in prog.functions.values():
        block = func
        func._essential_scope_sources = []   # новые constexpr_cast без torch-scope (их нет у вставленных опов)
        for op in list(block.operations):
            out = op.outputs[0] if op.outputs else None
            if op.op_type != "const" or out is None or out.dtype != types.fp32 or out.val is None:
                continue
            val = np.asarray(out.val)
            if val.size < 2048:
                continue
            with block:
                new = mb.constexpr_cast(source_val=val.astype(np.float16), output_dtype="fp32",
                                        before_op=op, name=op.name + "_fp16w")
            block.replace_uses_of_var_after_op(anchor_op=op, old_var=out, new_var=new, no_check_var_types=True)
            block.remove_ops([op])
            replaced += 1
    print(f"fp16w: {replaced} весов в fp16")
    spec_inputs = [ct.TensorType(name="mix", shape=(1, 2, common.SEGMENT), dtype=np.float32),
                   ct.TensorType(name="spec", shape=(1, 4, common.BINS, common.FRAMES), dtype=np.float32)]
    return ct.convert(prog, convert_to="mlprogram", inputs=spec_inputs,
                      compute_precision=ct.precision.FLOAT32, minimum_deployment_target=ct.target.iOS18,
                      pass_pipeline=ct.PassPipeline.EMPTY)


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--checkpoint", type=Path, required=True)
    ap.add_argument("--out", type=Path, required=True)
    ap.add_argument("--precision", choices=["fp32", "fp16", "fp16w"], default="fp32",
                    help="fp32; fp16 — всё в fp16; fp16w — веса хранятся в fp16, счёт в fp32 (constexpr_cast)")
    ap.add_argument("--name", default="htdemucs")
    args = ap.parse_args()

    import coremltools as ct
    import demucs

    torch.backends.mha.set_fastpath_enabled(False)   # fast-path MHA не конвертируется
    model = common.load_official(args.checkpoint)
    core = common.Core(model).eval()

    torch.manual_seed(0)
    mix = 0.3 * torch.randn(1, 2, common.SEGMENT)
    spec = common.spec_input(model, mix)
    with torch.no_grad():
        full = model(mix)
        wave, zout = core(mix, spec)
        split = wave + common.ispec_from_core(model, zout, common.SEGMENT)
    eq = snr_db(full.numpy(), split.numpy())
    print(f"Core+ISTFT против HTDemucs.forward: {eq:.1f} dB")
    assert eq > 100, eq

    t0 = time.time()
    with torch.no_grad():
        traced = torch.jit.trace(core, (mix, spec), check_trace=False)
    print(f"trace {time.time() - t0:.1f} s")

    precision = ct.precision.FLOAT16 if args.precision == "fp16" else ct.precision.FLOAT32
    t0 = time.time()
    ml = ct.convert(
        traced,
        convert_to="mlprogram",
        inputs=[ct.TensorType(name="mix", shape=(1, 2, common.SEGMENT), dtype=np.float32),
                ct.TensorType(name="spec", shape=(1, 4, common.BINS, common.FRAMES), dtype=np.float32)],
        outputs=[ct.TensorType(name="wave", dtype=np.float32), ct.TensorType(name="zout", dtype=np.float32)],
        compute_precision=precision,
        minimum_deployment_target=ct.target.iOS18,
    )
    print(f"convert {time.time() - t0:.1f} s")
    if args.precision == "fp16w":
        ml = fp16_weights(ml, ct)
    ml.short_description = "HTDemucs v4 (Meta, 955717e8) без STFT: mix+spec → wave+zout"
    ml.author = "Meta (веса, MIT); своя конвертация Пластинки"
    ml.license = "MIT"
    ml.user_defined_metadata["checkpoint_sha256"] = common.CHECKPOINT_SHA256
    ml.user_defined_metadata["segment"] = str(common.SEGMENT)
    ml.user_defined_metadata["sources"] = ",".join(common.SOURCES)

    args.out.mkdir(parents=True, exist_ok=True)
    pkg = args.out / f"{args.name}.mlpackage"
    ml.save(str(pkg))

    # Сверка Core ML с PyTorch — на стороне Swift (S-M1): в coremltools 9.0 + Python 3.12 `predict` роняет процесс
    # (PyEval_SaveThread без GIL), а приложению всё равно нужна своя обвязка STFT/ISTFT.

    meta = {
        "checkpoint": {"url": common.CHECKPOINT_URL, "sha256": common.CHECKPOINT_SHA256},
        "precision": args.precision,
        "segment": common.SEGMENT, "nfft": common.NFFT, "hop": common.HOP,
        "inputs": {"mix": [1, 2, common.SEGMENT], "spec": [1, 4, common.BINS, common.FRAMES]},
        "outputs": {"wave": [1, 4, 2, common.SEGMENT], "zout": [1, 16, common.BINS, common.FRAMES]},
        "sources": common.SOURCES,
        "versions": {"python": platform.python_version(), "torch": torch.__version__,
                     "demucs": demucs.__version__, "coremltools": ct.__version__},
    }
    (args.out / f"{args.name}.conversion.json").write_text(json.dumps(meta, indent=2, ensure_ascii=False))
    print(json.dumps(meta, indent=2, ensure_ascii=False))


if __name__ == "__main__":
    main()
