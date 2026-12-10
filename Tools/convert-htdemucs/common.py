"""Общее для convert.py и reference.py: загрузка официального чекпоинта Meta и ядро модели без STFT.

Сеть не трогается: чекпоинт скачивается заранее curl'ом с dl.fbaipublicfiles.com (см. README) и передаётся путём.
`demucs.pretrained.get_model` НЕ используется: demucs 4.1 сначала идёт на HuggingFace hub, а это запрещено.
"""
import hashlib
import math
from pathlib import Path

import torch
import torch.nn.functional as F
from demucs.htdemucs import HTDemucs
from demucs.states import load_model

CHECKPOINT_NAME = "955717e8-8726e21a.th"
CHECKPOINT_URL = "https://dl.fbaipublicfiles.com/demucs/hybrid_transformer/" + CHECKPOINT_NAME
CHECKPOINT_SHA256 = "8726e21a993978c7ba086d3872e7608d7d5bfca646ca4aca459ffda844faa8b4"

SAMPLE_RATE = 44100
SEGMENT = 343980          # int(7.8 * 44100) — `segment` htdemucs
NFFT = 4096
HOP = 1024
FRAMES = math.ceil(SEGMENT / HOP)   # 336
BINS = NFFT // 2                    # 2048 (последний бин отброшен, как в _spec)
SOURCES = ["drums", "bass", "other", "vocals"]


def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def load_official(checkpoint: Path) -> HTDemucs:
    if checkpoint.name != CHECKPOINT_NAME:
        raise SystemExit(f"ожидался {CHECKPOINT_NAME}, дан {checkpoint.name}")
    digest = sha256(checkpoint)
    if digest != CHECKPOINT_SHA256:
        raise SystemExit(f"SHA-256 чекпоинта {digest} ≠ {CHECKPOINT_SHA256}")
    pkg = torch.load(checkpoint, map_location="cpu", weights_only=False)
    model = load_model(pkg)
    model.eval()
    assert isinstance(model, HTDemucs), type(model)
    assert model.samplerate == SAMPLE_RATE and model.audio_channels == 2
    assert int(model.segment * model.samplerate) == SEGMENT
    assert model.nfft == NFFT and model.hop_length == HOP and model.cac
    assert list(model.sources) == SOURCES, model.sources
    return model


def spec_input(model: HTDemucs, mix: torch.Tensor) -> torch.Tensor:
    """mix [B, 2, SEGMENT] → CaC-спектр [B, 4, 2048, 336] (каналы: L.re, L.im, R.re, R.im) — ровно _spec + _magnitude."""
    return model._magnitude(model._spec(mix))


class Core(torch.nn.Module):
    """HTDemucs.forward без STFT/ISTFT: те же операции в том же порядке, комплексных чисел нет.

    Вход: mix [1, 2, 343980] и spec = _magnitude(_spec(mix)) [1, 4, 2048, 336].
    Выход: wave [1, 4, 2, 343980] — временная ветка (уже × stdt + meant);
           zout [1, 16, 2048, 336] — спектральная ветка (× std + mean), канал = источник·4 + канал·2 + (re|im).
    Итог источника = wave + ISTFT(zout) — ISTFT считает приложение (vDSP), как _ispec.
    """

    def __init__(self, model: HTDemucs):
        super().__init__()
        self.m = model

    def forward(self, mix: torch.Tensor, spec: torch.Tensor):
        m = self.m
        x = spec
        B, C, Fq, T = x.shape
        mean = x.mean(dim=(1, 2, 3), keepdim=True)
        std = x.std(dim=(1, 2, 3), keepdim=True)
        x = (x - mean) / (1e-5 + std)

        xt = mix
        meant = xt.mean(dim=(1, 2), keepdim=True)
        stdt = xt.std(dim=(1, 2), keepdim=True)
        xt = (xt - meant) / (1e-5 + stdt)

        saved, saved_t, lengths, lengths_t = [], [], [], []
        for idx, encode in enumerate(m.encoder):
            lengths.append(x.shape[-1])
            inject = None
            if idx < len(m.tencoder):
                lengths_t.append(xt.shape[-1])
                tenc = m.tencoder[idx]
                xt = tenc(xt)
                if not tenc.empty:
                    saved_t.append(xt)
                else:
                    inject = xt
            x = encode(x, inject)
            if idx == 0 and m.freq_emb is not None:
                frs = torch.arange(x.shape[-2], device=x.device)
                emb = m.freq_emb(frs).t()[None, :, :, None].expand_as(x)
                x = x + m.freq_emb_scale * emb
            saved.append(x)

        if m.crosstransformer:
            if m.bottom_channels:
                b, c, f, t = x.shape
                x = x.reshape(b, c, f * t)
                x = m.channel_upsampler(x)
                x = x.reshape(b, -1, f, t)
                xt = m.channel_upsampler_t(xt)
            x, xt = m.crosstransformer(x, xt)
            if m.bottom_channels:
                b, c, f, t = x.shape
                x = x.reshape(b, c, f * t)
                x = m.channel_downsampler(x)
                x = x.reshape(b, -1, f, t)
                xt = m.channel_downsampler_t(xt)

        for idx, decode in enumerate(m.decoder):
            skip = saved.pop(-1)
            x, pre = decode(x, skip, lengths.pop(-1))
            offset = m.depth - len(m.tdecoder)
            if idx >= offset:
                tdec = m.tdecoder[idx - offset]
                length_t = lengths_t.pop(-1)
                if tdec.empty:
                    pre = pre[:, :, 0]
                    xt, _ = tdec(pre, None, length_t)
                else:
                    skip = saved_t.pop(-1)
                    xt, _ = tdec(xt, skip, length_t)
        assert not saved and not saved_t and not lengths_t

        S = len(m.sources)
        x = x.view(B, S, -1, Fq, T)
        x = x * std[:, None] + mean[:, None]
        zout = x.reshape(B, S * 4, Fq, T)
        length = mix.shape[-1]
        xt = xt.view(B, S, -1, length)
        wave = xt * stdt[:, None] + meant[:, None]
        return wave, zout


def ispec_from_core(model: HTDemucs, zout: torch.Tensor, length: int) -> torch.Tensor:
    """zout [B, 16, 2048, 336] → волна спектральной ветки [B, 4, 2, length] — ровно _mask + _ispec."""
    B, _, Fq, T = zout.shape
    m = zout.view(B, 4, 4, Fq, T)
    z = model._mask(None, m)
    return model._ispec(z, length)


def pad_like_tensor_chunk(mix: torch.Tensor, offset: int, length: int, target: int) -> torch.Tensor:
    """TensorChunk(mix, offset, length).padded(target) — кусок с контекстом по центру и нулями за краями."""
    total = mix.shape[-1]
    length = min(length, total - offset)
    delta = target - length
    start = offset - delta // 2
    end = start + target
    cs, ce = max(0, start), min(total, end)
    return F.pad(mix[..., cs:ce], (cs - start, end - ce))
