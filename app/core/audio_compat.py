"""
Compatibility layer for torchaudio >= 2.9.

Also: huggingface_hub >= 1.0 removed `use_auth_token` (see apply()).

torchaudio 2.9+ removed list_audio_backends(), info(), AudioMetaData and the
soundfile/sox backends; load() now requires the separate `torchcodec` package.
pyannote.audio 3.x and speechbrain 1.x still reference those names, which made
`import pyannote.audio` fail (diarization silently skipped) and
`torchaudio.load` fail (speaker embeddings skipped).

VozMeet always works on a 16 kHz mono WAV it produced itself, so we:
  * load audio ourselves with the stdlib `wave` module (no torchcodec), and
  * pass waveforms in memory to pyannote / speechbrain;
  * install small shims so third-party imports don't crash.

apply() must be called BEFORE importing pyannote.audio or speechbrain.
"""
import wave
from dataclasses import dataclass
from functools import lru_cache
from contextlib import contextmanager

_applied = False


@dataclass
class _AudioMetaData:
    sample_rate: int
    num_frames: int
    num_channels: int
    bits_per_sample: int = 16
    encoding: str = "PCM_S"


def _wav_numpy(path: str):
    """Read a PCM WAV into float32 numpy (channels, frames) + sample rate."""
    import numpy as np
    with wave.open(str(path), "rb") as wf:
        ch, sw, sr, n = (wf.getnchannels(), wf.getsampwidth(),
                         wf.getframerate(), wf.getnframes())
        raw = wf.readframes(n)
    if sw == 2:
        a = np.frombuffer(raw, np.int16).astype(np.float32) / 32768.0
    elif sw == 4:
        a = np.frombuffer(raw, np.int32).astype(np.float32) / 2147483648.0
    elif sw == 1:
        a = (np.frombuffer(raw, np.uint8).astype(np.float32) - 128.0) / 128.0
    else:
        raise RuntimeError(f"WAV con {sw * 8} bits no soportado")
    a = a.reshape(-1, ch).T  # (channels, frames)
    return np.ascontiguousarray(a, dtype=np.float32), sr


def apply():
    global _applied
    if _applied:
        return
    import torchaudio

    if not hasattr(torchaudio, "list_audio_backends"):
        torchaudio.list_audio_backends = lambda: ["soundfile"]
    if not hasattr(torchaudio, "set_audio_backend"):
        torchaudio.set_audio_backend = lambda *a, **k: None
    if not hasattr(torchaudio, "AudioMetaData"):
        torchaudio.AudioMetaData = _AudioMetaData
    if not hasattr(torchaudio, "info"):
        def _info(path, *a, **k):
            with wave.open(str(path), "rb") as wf:
                return _AudioMetaData(wf.getframerate(), wf.getnframes(),
                                      wf.getnchannels(), wf.getsampwidth() * 8)
        torchaudio.info = _info

    # torchaudio.load needs torchcodec on 2.9+. Fall back to our WAV reader.
    try:
        import torchcodec  # noqa: F401
    except Exception:
        _orig_load = torchaudio.load

        def _load(path, *a, **k):
            try:
                import torch
                arr, sr = _wav_numpy(path)
                return torch.from_numpy(arr), sr
            except Exception:
                return _orig_load(path, *a, **k)
        torchaudio.load = _load

    # huggingface_hub >= 1.0 dropped `use_auth_token`; pyannote 3.x still
    # passes it to hf_hub_download. Translate it to `token`. Must be patched on
    # the module before pyannote does `from huggingface_hub import ...`.
    try:
        import functools
        import huggingface_hub
        _orig_dl = huggingface_hub.hf_hub_download
        if not getattr(_orig_dl, "_vozmeet_shim", False):
            @functools.wraps(_orig_dl)
            def _dl(*a, use_auth_token=None, **k):
                if use_auth_token is not None and "token" not in k:
                    k["token"] = use_auth_token
                return _orig_dl(*a, **k)
            _dl._vozmeet_shim = True
            huggingface_hub.hf_hub_download = _dl
    except Exception:
        pass

    _applied = True


@lru_cache(maxsize=1)
def load_wav_tensor(path: str):
    """(waveform tensor (1, frames), sample_rate), mono. Cached so the pipeline
    reads the WAV once instead of once per speaker."""
    import torch
    arr, sr = _wav_numpy(path)
    if arr.shape[0] > 1:
        arr = arr.mean(axis=0, keepdims=True)
    return torch.from_numpy(arr), sr


@contextmanager
def trusted_torch_load():
    """torch >= 2.6 defaults torch.load(weights_only=True), which rejects the
    pyannote checkpoints (they pickle TorchVersion, task specs, etc.).
    Inside this block, calls that did not choose weights_only explicitly load
    with weights_only=False. Use it ONLY around loading the official pyannote
    models from HuggingFace (a trusted source) — never for user files."""
    import torch
    orig = torch.load

    def _load(*a, **k):
        if k.get("weights_only") is None:
            k["weights_only"] = False
        return orig(*a, **k)

    torch.load = _load
    try:
        yield
    finally:
        torch.load = orig
