from pathlib import Path
from app.config import PYANNOTE_MODEL, HF_TOKEN, mps_disabled

_pipeline = None


def _get_pipeline():
    global _pipeline
    if _pipeline is None:
        if not HF_TOKEN:
            raise RuntimeError(
                "Token de HuggingFace no configurado. "
                "Agrega HF_TOKEN=tu_token al archivo .env"
            )
        try:
            import inspect
            from app.core.audio_compat import apply as _compat
            _compat()  # must run before importing pyannote (torchaudio 2.9+)
            import torch
            from pyannote.audio import Pipeline
            # pyannote 3.x uses `use_auth_token`; 4.x renamed it to `token`.
            params = inspect.signature(Pipeline.from_pretrained).parameters
            auth_kw = "token" if "token" in params else "use_auth_token"
            from app.core.audio_compat import trusted_torch_load
            with trusted_torch_load():  # torch 2.6+ weights_only default
                _pipeline = Pipeline.from_pretrained(PYANNOTE_MODEL, **{auth_kw: HF_TOKEN})
            if _pipeline is None:
                # from_pretrained returns None (instead of raising) when the
                # gated model's terms haven't been accepted.
                raise RuntimeError("403 gated: pyannote devolvió None")
            # Use Apple Silicon GPU (MPS) if available — 3-5x faster than CPU.
            # Skip it when mps_disabled() is set (some M1 configs SIGABRT in Metal);
            # CPU diarization is reliable everywhere.
            if torch.backends.mps.is_available() and not mps_disabled():
                _pipeline.to(torch.device("mps"))
            elif torch.cuda.is_available():
                _pipeline.to(torch.device("cuda"))
        except Exception as e:
            msg = str(e)
            if "401" in msg or "credentials" in msg.lower() or "token" in msg.lower():
                raise RuntimeError(
                    "Token de HuggingFace inválido o expirado. "
                    "Obtén uno nuevo en: https://huggingface.co/settings/tokens"
                ) from e
            if "terms" in msg.lower() or "403" in msg or "gated" in msg.lower():
                raise RuntimeError(
                    "Debes aceptar los términos de uso de los modelos pyannote:\n"
                    "  1. https://huggingface.co/pyannote/speaker-diarization-3.1\n"
                    "  2. https://huggingface.co/pyannote/segmentation-3.0\n"
                    "Ingresa con tu cuenta de HuggingFace y acepta en cada enlace."
                ) from e
            low = msg.lower()
            if ("connection" in low or "timed out" in low or "timeout" in low
                    or "network" in low or "resolve" in low or "ssl" in low
                    or "max retries" in low):
                raise RuntimeError(
                    "No se pudo descargar el modelo de separación de voces "
                    "(pyannote). Revisa tu conexión a internet e inténtalo de "
                    "nuevo; la primera vez requiere descargar el modelo."
                ) from e
            raise
    return _pipeline


def diarize(audio_path: str | Path) -> list[dict]:
    pipe = _get_pipeline()
    from app.core.audio_compat import load_wav_tensor
    # Pass the waveform in memory: avoids torchaudio.load/info (broken without
    # torchcodec on torchaudio 2.9+) and a second full read of the file.
    waveform, sr = load_wav_tensor(str(audio_path))
    result = pipe({"waveform": waveform, "sample_rate": sr})

    # pyannote >= 3.3 returns DiarizeOutput with .speaker_diarization (Annotation)
    # older versions return Annotation directly
    if hasattr(result, 'speaker_diarization'):
        annotation = result.speaker_diarization
    elif hasattr(result, 'diarization'):
        annotation = result.diarization
    else:
        annotation = result

    segments = []
    for turn, _, speaker in annotation.itertracks(yield_label=True):
        segments.append({
            "speaker": speaker,
            "start": round(turn.start, 3),
            "end": round(turn.end, 3),
        })

    segments.sort(key=lambda x: x["start"])
    return segments
