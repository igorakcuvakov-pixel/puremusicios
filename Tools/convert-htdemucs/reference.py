"""Эталон для S-M1: официальная PyTorch-модель на тех же входах, что получит Swift.

    python -I reference.py --checkpoint <dir>/955717e8-8726e21a.th --out <dir> [--stft-fixture <file.json>]

Пишет в <out>:
  clipA.wav, clipB.wav                     — синтетика (свой генератор, не датасет), float32 стерео 44,1 кГц;
  clipX.ref.<stem>.wav                     — apply_model(shifts=0, split, overlap=0,25) с нормализацией demucs.api;
  clipA.chunk0.{mix,spec,wave,zout}.f32    — первый кусок: вход и выход ядра (сырые float32 LE) для разбора;
--stft-fixture: маленький эталон torch.stft/istft c логикой _spec/_ispec (nfft 64, hop 16) для юнит-тестов Swift.
"""
import argparse
import json
import math
import struct
import sys
from pathlib import Path

import numpy as np
import torch
import torch.nn.functional as F

sys.path.insert(0, str(Path(__file__).resolve().parent))
import common  # noqa: E402

SR = common.SAMPLE_RATE


def write_wav_f32(path: Path, data: np.ndarray) -> None:
    """data [channels, frames] → WAV IEEE float32."""
    data = np.ascontiguousarray(data.T.astype("<f4"))
    ch = data.shape[1]
    payload = data.tobytes()
    fmt = struct.pack("<HHIIHH", 3, ch, SR, SR * ch * 4, ch * 4, 32)
    with open(path, "wb") as f:
        f.write(b"RIFF" + struct.pack("<I", 4 + 8 + len(fmt) + 8 + len(payload)) + b"WAVE")
        f.write(b"fmt " + struct.pack("<I", len(fmt)) + fmt)
        f.write(b"data" + struct.pack("<I", len(payload)) + payload)


def synth(seconds: float, bpm: float, root_hz: float, seed: int) -> np.ndarray:
    """Грубая «песня»: бочка, хэт, бас, аккорды, «голос» (гармоники с вибрато). Только числа, без записей."""
    rng = np.random.default_rng(seed)
    n = int(seconds * SR)
    t = np.arange(n) / SR
    beat = 60.0 / bpm
    out = np.zeros((2, n))
    # бочка: свип 150 → 45 Гц на каждой доле
    for k in range(int(seconds / beat) + 1):
        s = int(k * beat * SR)
        m = min(n - s, int(0.35 * SR))
        if m <= 0:
            break
        tt = np.arange(m) / SR
        f = 45 + 105 * np.exp(-tt * 30)
        kick = np.sin(2 * np.pi * np.cumsum(f) / SR) * np.exp(-tt * 9)
        out[:, s:s + m] += 0.8 * kick
    # хэт: шум с ФВЧ (разность) на восьмых
    for k in range(int(seconds / (beat / 2)) + 1):
        s = int((k * beat / 2 + beat / 4) * SR)
        m = min(n - s, int(0.06 * SR))
        if m <= 0:
            break
        noise = np.diff(rng.standard_normal(m + 1)) * np.exp(-np.arange(m) / SR * 60)
        out[0, s:s + m] += 0.12 * noise
        out[1, s:s + m] += 0.10 * noise
    # бас: пила по корню, смена ноты каждый такт
    notes = [0, 0, 5, 7, 3, 5, 7, 0]
    bar = 4 * beat
    f_bass = root_hz / 2 * 2 ** (np.array([notes[int(x / bar) % len(notes)] for x in t]) / 12)
    ph = np.cumsum(f_bass) / SR
    saw = 2 * (ph - np.floor(ph + 0.5))
    out += 0.25 * saw * (0.6 + 0.4 * np.cos(2 * np.pi * t / beat) ** 2)
    # аккорды: трезвучия, стерео-разнос
    chord = np.zeros(n)
    for semis in (0, 4, 7):
        fc = root_hz * 2 * 2 ** ((np.array([notes[int(x / bar) % len(notes)] for x in t]) + semis) / 12)
        chord += np.sin(2 * np.pi * np.cumsum(fc) / SR)
    out[0] += 0.08 * chord
    out[1] += 0.06 * chord
    # «голос»: 12 гармоник с вибрато 5,5 Гц и формантной огибающей, фразы по 2 такта через 1
    f0 = root_hz * 4 * 2 ** (np.round(4 * np.sin(2 * np.pi * t / (2 * bar))) / 12) * (1 + 0.01 * np.sin(2 * np.pi * 5.5 * t))
    phv = np.cumsum(f0) / SR
    voice = np.zeros(n)
    for h in range(1, 13):
        fh = f0 * h
        amp = np.exp(-((fh - 700) / 400) ** 2) + 0.6 * np.exp(-((fh - 1200) / 500) ** 2) + 0.2 / h
        voice += amp * np.sin(2 * np.pi * h * phv)
    gate = ((t / bar) % 3 < 2).astype(float)
    gate = np.convolve(gate, np.ones(441) / 441, mode="same")
    out += 0.12 * voice * gate
    out *= 10 ** (-3 / 20) / np.max(np.abs(out))
    return out.astype(np.float32)


def reference(model, wav: np.ndarray) -> np.ndarray:
    from demucs.apply import apply_model
    x = torch.from_numpy(wav)
    ref = x.mean(0)
    mean = ref.mean()
    std = ref.std() + 1e-8
    x = (x - mean) / std
    with torch.no_grad():
        out = apply_model(model, x[None], shifts=0, split=True, overlap=0.25, progress=False, device="cpu")[0]
    out = out * std + mean
    return out.numpy()


def stft_fixture(path: Path) -> None:
    """Логика HTDemucs._spec/_ispec при nfft 64, hop 16 — эталон для юнит-тестов STFT в Swift."""
    from demucs.hdemucs import pad1d
    from demucs.spec import ispectro, spectro
    nfft, hl, length = 64, 16, 300
    g = torch.Generator().manual_seed(7)
    x = torch.randn(length, generator=g)
    le = int(math.ceil(length / hl))
    pad = hl // 2 * 3
    xp = pad1d(x[None], (pad, pad + le * hl - length), mode="reflect")
    z = spectro(xp, nfft, hl)[..., :-1, :][..., 2:2 + le][0]          # [32, le]
    zr = torch.complex(torch.randn(nfft // 2, le, generator=g), torch.randn(nfft // 2, le, generator=g))
    zz = F.pad(zr[None], (0, 0, 0, 1))
    zz = F.pad(zz, (2, 2))
    lle = hl * int(math.ceil(length / hl)) + 2 * pad
    y = ispectro(zz, hl, length=lle)[..., pad:pad + length][0]
    doc = {
        "nfft": nfft, "hop": hl, "length": length,
        "x": x.tolist(),
        "spec_re": z.real.flatten().tolist(), "spec_im": z.imag.flatten().tolist(),
        "ispec_in_re": zr.real.flatten().tolist(), "ispec_in_im": zr.imag.flatten().tolist(),
        "ispec_out": y.tolist(),
        "layout": "spec_*: [bin][frame] row-major, bins = nfft/2, frames = ceil(length/hop)",
    }
    path.write_text(json.dumps(doc))


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--checkpoint", type=Path, required=True)
    ap.add_argument("--out", type=Path, required=True)
    ap.add_argument("--stft-fixture", type=Path)
    args = ap.parse_args()
    torch.backends.mha.set_fastpath_enabled(False)
    if args.stft_fixture:
        stft_fixture(args.stft_fixture)
    model = common.load_official(args.checkpoint)
    args.out.mkdir(parents=True, exist_ok=True)

    clips = {"clipA": synth(20.0, 100, 110.0, 1), "clipB": synth(13.3, 128, 146.83, 2)}
    for name, wav in clips.items():
        write_wav_f32(args.out / f"{name}.wav", wav)
        out = reference(model, wav)
        for i, stem in enumerate(common.SOURCES):
            write_wav_f32(args.out / f"{name}.ref.{stem}.wav", out[i])
        print(name, wav.shape, "ok")

    # Первый кусок clipA: вход/выход ядра — для разбора расхождений по слоям обвязки.
    wav = torch.from_numpy(clips["clipA"])
    ref = wav.mean(0)
    x = (wav - ref.mean()) / (ref.std() + 1e-8)
    chunk = common.pad_like_tensor_chunk(x[None], 0, common.SEGMENT, common.SEGMENT)
    spec = common.spec_input(model, chunk)
    with torch.no_grad():
        w, z = common.Core(model).eval()(chunk, spec)
    for nm, arr in [("mix", chunk), ("spec", spec), ("wave", w), ("zout", z)]:
        arr.numpy().astype("<f4").tofile(args.out / f"clipA.chunk0.{nm}.f32")
    print("chunk0 ok")


if __name__ == "__main__":
    main()
