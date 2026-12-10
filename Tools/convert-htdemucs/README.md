# convert-htdemucs — своя конвертация HTDemucs v4 в Core ML

План 17, часть 1 (спека миксапов §3.4, решение пользователя §10.1-1). Здесь только скрипты: ни весов, ни окружения
Python в git нет.

## Что разрешено скачивать

| Что | Откуда | Размер | SHA-256 |
|---|---|---|---|
| Официальный чекпоинт Meta `955717e8-8726e21a.th` | https://dl.fbaipublicfiles.com/demucs/hybrid_transformer/955717e8-8726e21a.th | 84 141 911 Б | `8726e21a993978c7ba086d3872e7608d7d5bfca646ca4aca459ffda844faa8b4` |
| Временное окружение: `torch==2.7.0`, `torchaudio==2.7.0`, `demucs`, `coremltools`, `numpy==2.2.6` | PyPI | ≈ 0,6 ГБ | — |

Больше ничего: ни готовых Core ML-сборок (HuggingFace), ни MUSDB18, ни других моделей.

**Внимание:** `demucs.pretrained.get_model("htdemucs")` в demucs 4.1 сначала идёт на HuggingFace hub. Скрипты его
не вызывают: чекпоинт скачивается curl'ом с адреса выше, проверяется SHA-256 и грузится `demucs.states.load_model`.

## Как пересобрать модель

```sh
S=$TMPDIR/htdemucs                       # всё временное — вне репозитория
python3.12 -m venv $S/py
$S/py/bin/pip install --no-cache-dir coremltools "torch==2.7.0" "torchaudio==2.7.0" demucs "numpy==2.2.6"
mkdir -p $S/dl && curl -o $S/dl/955717e8-8726e21a.th \
  https://dl.fbaipublicfiles.com/demucs/hybrid_transformer/955717e8-8726e21a.th
HF_HUB_OFFLINE=1 $S/py/bin/python -I convert.py --checkpoint $S/dl/955717e8-8726e21a.th --out $S/model/fp32 --precision fp32
HF_HUB_OFFLINE=1 $S/py/bin/python -I reference.py --checkpoint $S/dl/955717e8-8726e21a.th --out $S/ref
# сверка (S-M1): Packages/Separation, swift test --filter SeparationSmokeTests
#   PLASTINKA_HTDEMUCS_DIR=$S/model PLASTINKA_HTDEMUCS_REF=$S/ref
rm -rf $S                                # окружение, чекпоинт и эталон удаляются
```

`numpy==2.2.6`: с numpy 2.5 coremltools 9.0 падает на `int(array)` при конвертации.
`coremltools.MLModel.predict` в связке coremltools 9.0 + Python 3.12 роняет процесс (GIL), поэтому Core ML
сверяется со стороны Swift, той же обвязкой, что в приложении.

## Точность: почему FP32 (S-M1 на Mac, 2026-12-06)

Худший стем против `apply_model` на 2 синтетических клипах (20 с и 13,3 с):

| Модель | `.cpuAndGPU` | `.cpuOnly` | `.all` (ANE) | Размер `.mlpackage` |
|---|---|---|---|---|
| `fp32` | 94,6 dB, пик 0,86 ГБ | 63,6 dB, пик 0,60 ГБ | — | 200 МБ |
| `fp16` (счёт в fp16) | 37,8 dB | 6,6 dB | −27,7 dB | 100 МБ |
| `fp16w` (веса fp16, счёт fp32) | 70,4 dB, пик **2,86 ГБ** | 65,7 dB, пик 0,67 ГБ | — | 101 МБ |

В приложении — `fp32` (`App/Resources/Models/htdemucs.mlpackage`). `fp16w` вдвое меньше и точен, но на GPU держит
в 3 раза больше памяти; к нему можно вернуться по замерам на iPhone.

## Контракт модели (STFT снаружи)

`convert.py` трассирует `common.Core` — это `HTDemucs.forward` без `_spec`/`_ispec` (комплексных чисел Core ML не
умеет). STFT/ISTFT считает `Packages/Separation` (`DemucsSTFT`, vDSP), один в один с `torch.stft/istft`.

| | Имя | Форма | Смысл |
|---|---|---|---|
| вход | `mix` | `[1, 2, 343980]` | кусок 7,8 с, 44,1 кГц, после нормализации demucs.api |
| вход | `spec` | `[1, 4, 2048, 336]` | `_magnitude(_spec(mix))`: L.re, L.im, R.re, R.im; nfft 4096, hop 1024 |
| выход | `wave` | `[1, 4, 2, 343980]` | временная ветка: drums, bass, other, vocals |
| выход | `zout` | `[1, 16, 2048, 336]` | спектральная ветка; канал = стем·4 + канал·2 + (re, im) |

Стем = `wave + ISTFT(zout)`; куски склеиваются как `apply_model(shifts=0, split=True, overlap=0.25)`.

## Файлы

- `common.py` — загрузка чекпоинта с проверкой SHA-256, `Core` (ядро без STFT), помощники `_spec`/`_ispec`.
- `convert.py` — трассировка и `coremltools.convert` → `htdemucs.mlpackage` + `htdemucs.conversion.json`.
- `reference.py` — синтетические клипы (свой генератор), эталон `apply_model`, сырые входы/выходы первого куска,
  маленький эталон STFT для юнит-тестов (`Packages/Separation/Tests/SeparationTests/Fixtures/stft-demucs-64.json`).
