from pathlib import Path
from typing import Optional, Callable
from app.config import (
    WHISPER_MODEL, WHISPER_COMPUTE_TYPE, WHISPER_DEVICE, MLX_WHISPER_REPO,
    mlx_disabled, TRANSCRIBE_PROMPT, VOCAB_FIXES,
)

_model = None
_backend = None  # "mlx" or "faster_whisper"
stage_hook = None  # set by heavy_worker: stage_hook("texto") → shown in the UI


def _t(msg: str):
    """Append a timestamped line to the shared startup trace log (fsync'd so it
    survives a fatal C-extension abort)."""
    try:
        import datetime, os
        log_dir = Path.home() / "Library" / "Logs" / "VozMeet"
        log_dir.mkdir(parents=True, exist_ok=True)
        with open(str(log_dir / "startup.log"), "a") as f:
            f.write(f"[{datetime.datetime.now().strftime('%H:%M:%S.%f')}] transcriber: {msg}\n")
            f.flush()
            os.fsync(f.fileno())
    except Exception:
        pass


def is_loaded() -> bool:
    return _model is not None


def _get_model():
    global _model, _backend
    if _model is None:
        # mlx is skipped when config.mlx_disabled() is true — set by the installer
        # (or the heavy-stage CPU fallback) when mlx's Metal init/compute crashes
        # on this machine (e.g. some M1 configs). A Metal SIGABRT can't be caught
        # in-process, so we avoid it entirely and use faster-whisper, which works
        # on every Mac.
        if not mlx_disabled():
            try:
                _t("import mlx_whisper")
                import mlx_whisper  # noqa: F401
                _t("import mlx.core (initialises Metal)")
                import mlx.core  # confirm mlx itself is available
                _t("mlx backend ready")
                _backend = "mlx"
                # mlx_whisper loads lazily on first transcribe call; store sentinel
                _model = {"backend": "mlx", "repo": MLX_WHISPER_REPO}
            except Exception as e:
                _t("mlx unavailable (" + repr(e) + "), falling back to faster_whisper")
        else:
            _t("mlx disabled for this machine — using faster_whisper directly")

        if _model is None:
            import os
            _t("import faster_whisper")
            from faster_whisper import WhisperModel
            device = WHISPER_DEVICE
            if device == "auto":
                # Any failure importing torch (missing, numpy-2 ABI break, or an
                # x86_64 build on arm64 raising OSError on dlopen) must fall back
                # to CPU — faster-whisper uses ctranslate2, not torch, so it works
                # regardless. Catch broadly, not just ImportError.
                try:
                    import torch
                    device = "cuda" if torch.cuda.is_available() else "cpu"
                except Exception:
                    device = "cpu"
            # Use every CPU core so the int8 model runs as fast as the machine allows.
            cpu_threads = os.cpu_count() or 4
            _t("creating WhisperModel device=" + device + " cpu_threads=" + str(cpu_threads))
            _model = WhisperModel(
                WHISPER_MODEL, device=device,
                compute_type=WHISPER_COMPUTE_TYPE, cpu_threads=cpu_threads,
            )
            _backend = "faster_whisper"
        _t("backend selected: " + str(_backend))
    return _model


def transcribe(
    audio_path: str | Path,
    language: Optional[str] = None,
    progress_cb: Optional[Callable[[float], None]] = None,
) -> dict:
    model = _get_model()
    audio_path = str(audio_path)

    if _backend == "mlx":
        return _transcribe_mlx(audio_path, language, progress_cb, model["repo"])
    else:
        return _transcribe_faster_whisper(audio_path, language, progress_cb, model)


def _load_wav_f32(path: str):
    """Load a 16 kHz mono PCM WAV (what audio_extractor always produces) into a
    float32 numpy array in [-1, 1]. Returns None for unexpected formats so the
    caller can fall back to letting mlx decode via ffmpeg."""
    import wave
    import numpy as np
    try:
        with wave.open(path, "rb") as wf:
            ch, sw, sr, n = (wf.getnchannels(), wf.getsampwidth(),
                             wf.getframerate(), wf.getnframes())
            raw = wf.readframes(n)
        if sr != 16000:
            return None
        if sw == 2:
            a = np.frombuffer(raw, np.int16).astype(np.float32) / 32768.0
        elif sw == 4:
            a = np.frombuffer(raw, np.int32).astype(np.float32) / 2147483648.0
        elif sw == 1:
            a = (np.frombuffer(raw, np.uint8).astype(np.float32) - 128.0) / 128.0
        else:
            return None
        if ch > 1:
            a = a.reshape(-1, ch).mean(axis=1)
        return np.ascontiguousarray(a, dtype=np.float32)
    except Exception:
        return None


def speech_clips(audio, min_gap_s: float = 1.0) -> list:
    """Silero VAD (bundled with faster-whisper) → [start, end, start, end, ...]
    in seconds, covering only the parts with voice. Whisper invents text in
    silence ("¿Qué?" ×40, "." ×4000), so it never sees the silent parts."""
    from faster_whisper.vad import get_speech_timestamps, VadOptions
    ts = get_speech_timestamps(
        audio, VadOptions(min_silence_duration_ms=700, speech_pad_ms=300))
    clips = []
    for t in ts:
        start, end = t["start"] / 16000.0, t["end"] / 16000.0
        if clips and start - clips[-1][1] < min_gap_s:
            clips[-1][1] = end          # merge tiny gaps: fewer cut words
        else:
            clips.append([start, end])
    return [round(x, 2) for c in clips for x in c]


def _transcribe_mlx(audio_path, language, progress_cb, repo):
    import mlx_whisper

    # Anti-hallucination setup (v1.8) — long meetings used to collapse into
    # repetition loops or a wrong language:
    #  * condition_on_previous_text=False: one bad window can't seed the next.
    #  * fixed language (es/en): no 30-second guess for a 2-hour file.
    #  * VAD clips: only speech is transcribed.
    #  * threshold-based temperature fallback stays on (mlx defaults).
    kwargs = {
        "path_or_hf_repo": repo,
        "word_timestamps": False,
        "verbose": False,
        "condition_on_previous_text": False,
        "compression_ratio_threshold": 2.4,
        "logprob_threshold": -1.0,
        "no_speech_threshold": 0.6,
    }
    if language:
        kwargs["language"] = language
        prompt = TRANSCRIBE_PROMPT.get(language)
        if prompt:
            kwargs["initial_prompt"] = prompt

    # Feed mlx a preloaded float32 array instead of the path (no ffmpeg on
    # PATH inside the .app, and no redundant decode).
    audio_input = _load_wav_f32(audio_path)
    clips = []
    if audio_input is None:
        audio_input = audio_path
    else:
        try:
            clips = speech_clips(audio_input)
            if clips:
                kwargs["clip_timestamps"] = clips
            else:
                # No speech at all — nothing to transcribe.
                if progress_cb:
                    progress_cb(1.0)
                return {"segments": [], "language": language or "es",
                        "language_display": _lang_display(language or "es"),
                        "duration": round(len(audio_input) / 16000.0, 2),
                        "quality": {"raw_segments": 0, "removed": 0,
                                    "repeat_ratio": 0.0, "warning": None}}
        except Exception as e:
            _t("VAD unavailable, transcribing whole file: " + repr(e))

    # Real progress: forward mlx_whisper's tqdm updates to progress_cb.
    # importlib, not `import mlx_whisper.transcribe as _mt`: the package
    # re-exports a *function* named `transcribe` that shadows the submodule.
    import importlib
    _mt = importlib.import_module("mlx_whisper.transcribe")
    _orig_tqdm = _mt.tqdm
    if progress_cb:
        class _Bar:
            def __init__(self, total=None, **_):
                self.total = float(total or 1)
                self.n = 0.0
            def update(self, n=1):
                self.n += n
                try:
                    progress_cb(min(self.n / self.total, 1.0))
                except Exception:
                    pass
            def __enter__(self):
                return self
            def __exit__(self, *a):
                return False
            def close(self):
                pass

        class _TqdmShim:
            tqdm = _Bar
        _mt.tqdm = _TqdmShim
    try:
        result = mlx_whisper.transcribe(audio_input, **kwargs)
    finally:
        _mt.tqdm = _orig_tqdm

    raw_segments = result.get("segments", [])
    lang = result.get("language", language or "es")
    total_duration = (len(audio_input) / 16000.0 if not isinstance(audio_input, str)
                      else (raw_segments[-1]["end"] if raw_segments else 1.0))

    segments = [_seg_dict(seg) for seg in raw_segments]

    # ── Gap repair (v1.8) ────────────────────────────────────────────────────
    # Whisper skips a 30 s window when it *thinks* it's silence (no_speech
    # check) or when every temperature fails — in a test, turbo dropped ~25 s
    # of real speech. VAD tells us where people actually talk: any speech
    # stretch ≥ 4 s with no text gets a second pass with the silence-skip
    # disabled (VAD already guarantees it's speech).
    speech = list(zip(clips[::2], clips[1::2])) if clips else []
    gaps = _uncovered(speech, segments, min_len=4.0)
    filled = 0
    if gaps:
        _t(f"gap repair: {len(gaps)} gaps, {sum(e - s for s, e in gaps):.0f}s of speech without text")
        if stage_hook:
            stage_hook(f"Revisando {len(gaps)} tramos con voz sin texto…")
        retry = dict(kwargs)
        retry["no_speech_threshold"] = None
        retry["clip_timestamps"] = [round(x, 2) for g in gaps for x in (max(0.0, g[0] - 0.3), g[1] + 0.3)]
        retry.pop("initial_prompt", None)
        try:
            r2 = mlx_whisper.transcribe(audio_input, **retry)
            extra = [_seg_dict(sg, recovered=True) for sg in r2.get("segments", [])
                     if any(sg["end"] > a and sg["start"] < b for a, b in gaps)]
            filled = len(extra)
            segments = sorted(segments + extra, key=lambda x: x["start"])
        except Exception as e:
            _t("gap repair failed: " + repr(e))
    remaining = _uncovered(speech, segments, min_len=4.0)
    speech_s = sum(e - s for s, e in speech)
    uncovered_s = sum(e - s for s, e in remaining)

    if progress_cb:
        progress_cb(1.0)

    segments, quality = clean_segments(segments, expected_language=language, detected_language=lang)
    quality.update({
        "speech_seconds": round(speech_s, 1),
        "gaps_found": len(gaps), "gap_lines_recovered": filled,
        "uncovered_speech_seconds": round(uncovered_s, 1),
        "uncovered_spans": [[round(a, 1), round(b, 1)] for a, b in remaining[:20]],
    })
    if speech_s and uncovered_s > max(30.0, 0.03 * speech_s) and not quality["warning"]:
        quality["warning"] = (f"Quedaron {round(uncovered_s)} s de voz sin transcribir "
                              f"({len(remaining)} tramos). Revisa esas partes.")
    return {
        "segments": segments,
        "language": lang,
        "language_display": _lang_display(lang),
        "duration": round(total_duration, 2),
        "quality": quality,
    }


def _seg_dict(seg, recovered: bool = False) -> dict:
    d = {
        "start": round(float(seg["start"]), 3),
        "end": round(float(seg["end"]), 3),
        "text": seg["text"].strip(),
        "confidence": round(float(seg.get("avg_logprob", 0.0)), 4),
        "no_speech_prob": float(seg.get("no_speech_prob", 0.0)),
    }
    if recovered:
        d["recovered"] = True
    return d


def _uncovered(speech, segments, min_len: float = 4.0, tol: float = 0.5) -> list:
    """Parts of the VAD speech intervals not covered by any text segment."""
    spans = sorted((s["start"] - tol, s["end"] + tol) for s in segments if s["text"].strip())
    out = []
    for a, b in speech:
        cur = a
        for s, e in spans:
            if e <= cur or s >= b:
                continue
            if s > cur:
                if s - cur >= min_len:
                    out.append((cur, s))
            cur = max(cur, e)
            if cur >= b:
                break
        if b - cur >= min_len:
            out.append((cur, b))
    return out


_PUNCT_ONLY = None


def clean_segments(segments: list, expected_language=None, detected_language=None):
    """Safety net after Whisper: drop punctuation-only / likely-silence lines,
    collapse identical consecutive lines, apply VOCAB_FIXES. Returns
    (segments, quality) where quality["warning"] flags a suspicious result."""
    import re
    global _PUNCT_ONLY
    if _PUNCT_ONLY is None:
        _PUNCT_ONLY = re.compile(r"^[\W_]*$", re.UNICODE)
    fixes = [(re.compile(r"\b" + k + r"\b", re.IGNORECASE), v) for k, v in VOCAB_FIXES.items()]

    raw = len(segments)
    norm = lambda t: re.sub(r"\W+", " ", t.lower()).strip()
    repeats = sum(1 for i in range(1, raw)
                  if norm(segments[i]["text"]) and norm(segments[i]["text"]) == norm(segments[i - 1]["text"]))

    out = []
    for seg in segments:
        text = seg["text"].strip()
        if not text or _PUNCT_ONLY.match(text):
            continue
        # Whisper's own "this was silence" signal + low confidence → drop.
        if (not seg.get("recovered") and seg.get("no_speech_prob", 0.0) > 0.6
                and seg.get("confidence", 0.0) < -1.0):
            continue
        for rx, rep in fixes:
            text = rx.sub(rep, text)
        if out and norm(out[-1]["text"]) == norm(text):
            out[-1]["end"] = seg["end"]      # same line again: extend, don't repeat
            continue
        seg = dict(seg, text=text)
        seg.pop("no_speech_prob", None)
        seg.pop("recovered", None)
        out.append(seg)

    repeat_ratio = repeats / raw if raw else 0.0
    warning = None
    if raw >= 20 and repeat_ratio > 0.2:
        warning = (f"Posible transcripción defectuosa: {round(repeat_ratio * 100)}% de "
                   "líneas repetidas antes de limpiar. Revisa el texto.")
    if expected_language and detected_language and detected_language != expected_language:
        warning = (f"El idioma detectado ({_lang_display(detected_language)}) no coincide "
                   f"con el elegido ({_lang_display(expected_language)}).")
    return out, {"raw_segments": raw, "removed": raw - len(out),
                 "repeat_ratio": round(repeat_ratio, 3), "warning": warning}


def _transcribe_faster_whisper(audio_path, language, progress_cb, model):
    segments_iter, info = model.transcribe(
        audio_path,
        language=language,
        initial_prompt=TRANSCRIBE_PROMPT.get(language) if language else None,
        beam_size=1,
        word_timestamps=False,
        vad_filter=True,
        vad_parameters={"min_silence_duration_ms": 500},
        condition_on_previous_text=False,
        temperature=0,
    )

    total_duration = info.duration or 1.0
    segments = []
    for seg in segments_iter:
        segments.append({
            "start": round(seg.start, 3),
            "end": round(seg.end, 3),
            "text": seg.text.strip(),
            "confidence": round(getattr(seg, "avg_logprob", 0.0), 4),
        })
        if progress_cb:
            progress_cb(min(seg.end / total_duration, 1.0))

    lang = info.language
    segments, quality = clean_segments(segments, expected_language=language, detected_language=lang)
    return {
        "segments": segments,
        "language": lang,
        "language_display": _lang_display(lang),
        "duration": round(info.duration, 2),
        "quality": quality,
    }


def _lang_display(code: str) -> str:
    mapping = {
        "es": "Español",
        "en": "Inglés",
        "fr": "Francés",
        "pt": "Portugués",
        "de": "Alemán",
        "it": "Italiano",
    }
    return mapping.get(code, code.upper())
